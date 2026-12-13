# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""Device actions on a running AVD (install, screenshot, instrument, logcat, ...)."""
import os
import re
import signal
import subprocess
import threading
import time

from . import settings, emu, jobio


def device_logs_start(serial):
    try:
        jobio.run(emu.adb_argv(serial, "logcat", "-c"), timeout=30)
        jobio.run(emu.adb_argv(serial, "logcat", "-b", "crash", "-c"), timeout=30)
    except jobio.Refuse as e:                    # the AVD stopped: the build finds no device and says so
        jobio.say(f"device logs: none ({e})")


def device_logs_save(serial):
    """Save the device's logcat and crash buffer since device_logs_start into _out/<id>/; print the crashes."""
    dest = settings.OUT / jobio.JOB_ID
    for name, extra in (("logcat.txt", []), ("crash.txt", ["-b", "crash"])):
        try:
            r = jobio.run(emu.adb_argv(serial, "logcat", *extra, "-d", "-v", "threadtime"), timeout=120)
            (dest / name).write_text(r.stdout)
        except subprocess.TimeoutExpired:
            jobio.say(f"device logs: {name} timed out")
        except jobio.Refuse as e:               # the AVD stopped during the job: its verdict stands, no logs
            jobio.say(f"device logs: none ({e})")
            return
    crash = (dest / "crash.txt").read_text() if (dest / "crash.txt").exists() else ""
    lines = [l for l in crash.splitlines() if l.strip() and not l.startswith("---------")]
    if lines:
        jobio.say(f"device crashes ({len(lines)} lines, all in _out/{jobio.JOB_ID}/crash.txt):")
        jobio.say("\n".join(lines[:40]))
    jobio.say(f"device logs: _out/{jobio.JOB_ID}/logcat.txt, crash.txt")


# ----------------------------------------------------------------- device actions
PKG = re.compile(r"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$")
COMP = re.compile(r"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+/[A-Za-z0-9_.$]+$")
INT = re.compile(r"^[0-9]{1,5}$")
DEVICE_HELP = ("device actions: install <workspace.apk> [queryable] | orchestrate <test-pkg>/<runner> [key=value ...] | uninstall|clear|stop-app <pkg> | launch <pkg>[/<activity>] | "
               "screenshot | ui-dump | logcat [lines] | tap x y | swipe x1 y1 x2 y2 [ms] | text <word> | key <KEYCODE_X> | "
               "instrument <test-pkg>/<runner> [key=value ...] | shell <cmd> [words ...] | finger <1-10> | reboot | "
               "pull <device-path> | logcat [lines] [buffer] [Tag:P ...] | logcat-clear | logcat-size <N>K|<N>M | "
               "clear-outputs")
# Guest-side commands only: the emulator runs -read-only, so nothing here reaches the host or the AVD's images.
SHELL_CMDS = {"am", "cmd", "dumpsys", "getprop", "setprop", "input", "locksettings", "pm", "settings", "svc", "wm",
              "content", "appops", "ls", "cat", "stat", "date", "uptime", "id", "ps", "pidof", "run-as"}
# Words reach the guest's sh joined by spaces: no blanks, no $ * ? ; & | quotes or redirections, no leading #.
SHELL_WORD = re.compile(r"^[A-Za-z0-9._,:/=@+%-][A-Za-z0-9._,:/=@+%#-]{0,199}$")
EXTRA_KEY = re.compile(r"^[A-Za-z][A-Za-z0-9_.]{0,63}$")
LOG_BUFFERS = {"main", "system", "crash", "events", "radio", "all"}
LOG_FILTER = re.compile(r"^([A-Za-z0-9._-]{1,64}|\*):[VDIWEFS]$")
TEST_OUTPUTS = "/sdcard/googletest/test_outputfiles"   # AndroidX TestStorage's output tree, cleared by clear-outputs
LOGCAT_SIZE = re.compile(r"^([0-9]{1,6})([KM])$")


def logcat_size_ok(word):
    """64K..256M, the sizes logcat -G takes."""
    m = LOGCAT_SIZE.match(word)
    return bool(m) and 64 * 1024 <= int(m.group(1)) * (1024 if m.group(2) == "K" else 1024 * 1024) <= 256 * 1024 * 1024


DEV_PATH = re.compile(r"^/(sdcard|storage/emulated/0|data/local/tmp)(/[A-Za-z0-9._-]{1,100}){1,8}$")


# AndroidX Test Orchestrator (developer.android.com/training/testing/junit-runner, "Enable from command line")
ORCH_PKG, SERVICES_PKG = "androidx.test.orchestrator", "androidx.test.services"
ORCH_RUNNER = "androidx.test.orchestrator/.AndroidTestOrchestrator"
SHELL_MAIN = "androidx.test.services.shellexecutor.ShellMain"
APK_PATH = re.compile(r"^/data/app/[A-Za-z0-9._~=+/-]{1,300}/base\.apk$")


def adb(serial, *a, timeout=120):
    r = jobio.run(emu.adb_argv(serial, *a), timeout=timeout)
    return r.returncode, (r.stdout + r.stderr).strip()


def api_level(serial):
    rc, out = adb(serial, "shell", "getprop", "ro.build.version.sdk", timeout=30)
    return int(out) if rc == 0 and out.isdigit() else 0


def pkg_path(serial, pkg):
    """The installed package's base.apk path on the device, checked against APK_PATH (it goes into the
    guest's shell), or None."""
    rc, out = adb(serial, "shell", "pm", "path", pkg, timeout=30)
    for line in out.splitlines():
        p = line.strip().removeprefix("package:")
        if rc == 0 and line.startswith("package:") and APK_PATH.match(p) and ".." not in p.split("/"):
            return p
    return None


def wait_booted(serial, limit_s=600):
    t0 = time.time()
    while time.time() - t0 < limit_s:
        try:
            if jobio.run(emu.adb_argv(serial, "shell", "getprop", "sys.boot_completed"), timeout=15).stdout.strip() == "1":
                return True
        except subprocess.TimeoutExpired:
            pass
        time.sleep(5)
    return False


def stream_job(argv, limit_s, save_as):
    """Run argv (outside the box), tee its output to the job log and _out/<id>/<save_as>; return (rc, text)."""
    p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         env=settings.env_base, start_new_session=True)
    def kill():
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
    timer = threading.Timer(limit_s, kill)
    timer.start()
    chunks = []
    try:
        for line in p.stdout:
            chunks.append(line)
            jobio.tee(line)
        rc = p.wait()
    finally:
        timer.cancel()
    text = b"".join(chunks).decode(errors="replace")
    (settings.OUT / jobio.JOB_ID / save_as).write_text(text)
    return (124 if rc == -signal.SIGKILL else rc), text


def instrument_summary(text):
    """Counts from `am instrument -r` status codes: 0 ok, -1 error, -2 failure, -3 ignored, -4 assumption."""
    ok = failed = skipped = 0
    names, cls, test = [], "", ""
    for line in text.splitlines():
        if line.startswith("INSTRUMENTATION_STATUS: class="):
            cls = line.split("=", 1)[1]
        elif line.startswith("INSTRUMENTATION_STATUS: test="):
            test = line.split("=", 1)[1]
        elif line.startswith("INSTRUMENTATION_STATUS_CODE:"):
            code = line.split(":", 1)[1].strip()
            if code == "0":
                ok += 1
            elif code in ("-1", "-2"):
                failed += 1
                names.append(f"{cls}#{test}")
            elif code in ("-3", "-4"):
                skipped += 1
    finished = "INSTRUMENTATION_CODE: -1" in text and "INSTRUMENTATION_FAILED" not in text
    return ok + failed + skipped, failed, skipped, names[:20], finished


def device(avd, action, args):
    serial = emu.my_emu(avd)
    if action == "install":
        if not 1 <= len(args) <= 2 or args[1:] not in ([], ["queryable"]):
            raise jobio.Refuse("usage: device <avd> install <workspace-path.apk> [queryable]")
        apk = jobio.ws_file(args[0])
        if apk.suffix != ".apk":
            raise jobio.Refuse("not an .apk")
        # queryable: visible to every app (the Orchestrator's two APKs need it from API 30)
        opts = ["--force-queryable"] if args[1:] and api_level(serial) >= 30 else []
        rc, out = adb(serial, "install", *opts, "-r", "-t", "-g", str(apk), timeout=300)
    elif action in ("uninstall", "clear", "stop-app"):
        if len(args) != 1 or not PKG.match(args[0]):
            raise jobio.Refuse(f"usage: device <avd> {action} <package>")
        cmd = {"uninstall": ["uninstall", args[0]], "clear": ["shell", "pm", "clear", args[0]],
               "stop-app": ["shell", "am", "force-stop", args[0]]}[action]
        rc, out = adb(serial, *cmd)
    elif action == "launch":
        if len(args) != 1 or not (PKG.match(args[0]) or COMP.match(args[0])):
            raise jobio.Refuse("usage: device <avd> launch <package> | <package>/<activity>")
        if "/" in args[0]:
            rc, out = adb(serial, "shell", "am", "start", "-W", "-n", args[0])
        else:
            rc, out = adb(serial, "shell", "monkey", "-p", args[0], "-c", "android.intent.category.LAUNCHER", "1")
    elif action in ("screenshot", "ui-dump", "logcat"):
        jid = jobio.job_start(action, ["device", avd, action, *args])
        dest = settings.OUT / jid
        if action == "screenshot":
            r = subprocess.run(emu.adb_argv(serial, "exec-out", "screencap", "-p"), capture_output=True,
                               timeout=60, env=settings.env_base)
            (dest / "screen.png").write_bytes(r.stdout)
            rc, out = r.returncode, f"saved _out/{jid}/screen.png ({len(r.stdout)} bytes)"
        elif action == "ui-dump":
            adb(serial, "shell", "uiautomator", "dump", "/sdcard/lna-ui.xml")
            rc, xml = adb(serial, "exec-out", "cat", "/sdcard/lna-ui.xml")
            (dest / "ui.xml").write_text(xml)
            out = f"saved _out/{jid}/ui.xml ({len(xml)} chars)"
        else:
            rest = list(args)
            n = rest.pop(0) if rest and INT.match(rest[0]) else "500"
            buf = ["-b", rest.pop(0)] if rest and rest[0] in LOG_BUFFERS else []
            if not all(LOG_FILTER.match(f) for f in rest):
                raise jobio.Refuse("usage: device <avd> logcat [lines] [main|system|crash|events|all] [Tag:V|D|I|W|E|F|S ...]")
            rc, log = adb(serial, "logcat", *buf, "-d", "-v", "threadtime", "-t", n, *rest, timeout=120)
            (dest / "logcat.txt").write_text(log)
            out = f"saved _out/{jid}/logcat.txt; last lines:\n" + "\n".join(log.splitlines()[-40:])
        jobio.say(out)
        jobio.job_end("pass" if rc == 0 else "fail", f"exit={rc}")
        return 0 if rc == 0 else 1
    elif action in ("instrument", "orchestrate"):
        if not args or not COMP.match(args[0]):
            raise jobio.Refuse(f"usage: device <avd> {action} <test-pkg>/<runner> [key=value ...]")
        extras = []
        for kv in args[1:]:
            k, eq, v = kv.partition("=")
            if not (eq and EXTRA_KEY.match(k) and SHELL_WORD.match(v)) or k == "targetInstrumentation":
                raise jobio.Refuse(f"bad instrumentation argument: {kv} (key=value, plain words)")
            extras += ["-e", k, v]
        if action == "instrument":
            argv = ["am", "instrument", "-w", "-r", *extras, args[0]]
        else:
            # the Orchestrator runs each test in its own process; started through test-services' shell
            # executor. lna-job reads its path itself: no $(...) reaches the guest's shell.
            services = pkg_path(serial, SERVICES_PKG)
            if not services or not pkg_path(serial, ORCH_PKG):
                raise jobio.Refuse(f"orchestrate needs {ORCH_PKG} and {SERVICES_PKG} on the AVD: lna-client.sh install "
                             f"<avd> queryable orchestrator-<v>.apk test-services-<v>.apk (from androidx.test)")
            argv = [f"CLASSPATH={services}", "app_process", "/", SHELL_MAIN, "am", "instrument", "-r", "-w",
                    *extras, "-e", "targetInstrumentation", args[0], ORCH_RUNNER]
        jid = jobio.job_start(action, ["device", avd, action, *args])
        jobio.say(f"ACK {jid} {'am instrument' if action == 'instrument' else 'orchestrated am instrument'} "
            f"{' '.join(args)} on {serial}")
        device_logs_start(serial)
        rc, text = stream_job(emu.adb_argv(serial, "shell", *argv),
                              int(settings.CONF["LNA_GRADLE_MAX_MIN"]) * 60, f"{action}.txt")
        emu.emu_touch(avd)
        device_logs_save(serial)
        n, failed, skipped, names, finished = instrument_summary(text)
        if failed:
            jobio.say(f"tests: {n} run, {failed} failed: " + ", ".join(names))
        verdict = "pass" if rc == 0 and finished and not failed else ("aborted" if rc == 124 else "fail")
        jobio.job_end(verdict, f"exit={rc} tests={n} failed={failed} skipped={skipped}")
        return 0 if verdict == "pass" else 1
    elif action == "shell":
        if not args or args[0] not in SHELL_CMDS or not all(SHELL_WORD.match(a) for a in args):
            raise jobio.Refuse(f"usage: device <avd> shell <cmd> [words ...]; cmd one of: {' '.join(sorted(SHELL_CMDS))}; "
                         "plain words only")
        jid = jobio.job_start("shell", ["device", avd, action, *args])
        rc, text = stream_job(emu.adb_argv(serial, "shell", *args), 300, "shell.txt")
        jobio.job_end("pass" if rc == 0 else "fail", f"exit={rc}")
        return 0 if rc == 0 else 1
    elif action == "logcat-clear" and not args:
        rc, out = adb(serial, "logcat", "-b", "all", "-c")
    elif action == "logcat-size":
        if len(args) != 1 or not logcat_size_ok(args[0]):
            raise jobio.Refuse("usage: device <avd> logcat-size <N>K|<N>M, 64K..256M (logcat -G), e.g. 16M")
        rc, out = adb(serial, "logcat", "-G", args[0])
    elif action == "clear-outputs" and not args:
        rc, out = adb(serial, "shell", "rm", "-rf", TEST_OUTPUTS)
        out = out or f"removed {TEST_OUTPUTS}"
    elif action == "finger" and len(args) == 1 and re.match(r"^([1-9]|10)$", args[0]):
        rc, out = emu.console(serial, f"finger touch {args[0]}")   # a touch, then the lift enrolment waits for
        time.sleep(0.6)
        rc2, out2 = emu.console(serial, "finger remove")
        rc, out = rc or rc2, f"{out} {out2}".strip()
    elif action == "reboot" and not args:
        rc, out = adb(serial, "reboot", timeout=60)
        if rc == 0:
            jobio.run(emu.adb_argv(serial, "wait-for-device"), timeout=300)
            if not wait_booted(serial, 600):
                raise jobio.Refuse(f"{avd} did not finish booting within 10 min after the reboot")
            jobio.run(emu.adb_argv(serial, "shell", "input", "keyevent", "82"))
            out = f"{avd} rebooted and booted"
        emu.emu_touch(avd)
    elif action == "pull" and len(args) == 1 and DEV_PATH.match(args[0]) and ".." not in args[0].split("/"):
        jid = jobio.job_start("pull", ["device", avd, action, *args])
        (settings.OUT / jid / "pulled").mkdir()
        rc, out = adb(serial, "pull", args[0], str(settings.OUT / jid / "pulled") + "/", timeout=600)
        jobio.say(out)
        jobio.job_end("pass" if rc == 0 else "fail", f"exit={rc} -> _out/{jid}/pulled/")
        return 0 if rc == 0 else 1
    elif action == "tap" and len(args) == 2 and all(INT.match(a) for a in args):
        rc, out = adb(serial, "shell", "input", "tap", *args)
    elif action == "swipe" and len(args) in (4, 5) and all(INT.match(a) for a in args):
        rc, out = adb(serial, "shell", "input", "swipe", *args)
    elif action == "text" and len(args) == 1 and re.match(r"^[A-Za-z0-9._@-]{1,100}$", args[0]):
        rc, out = adb(serial, "shell", "input", "text", args[0])
    elif action == "key" and len(args) == 1 and re.match(r"^(KEYCODE_[A-Z0-9_]{1,40}|[0-9]{1,3})$", args[0]):
        rc, out = adb(serial, "shell", "input", "keyevent", args[0])
    else:
        raise jobio.Refuse(DEVICE_HELP)
    jobio.say(out or "ok")
    # no job id: quick actions keep no record; the client reads this line's pass|fail
    jobio.say(f"RESULT device {action} {'pass' if rc == 0 else 'fail'} exit={rc}")
    return 0 if rc == 0 else 1
