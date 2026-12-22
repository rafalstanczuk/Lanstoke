# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Device actions on a running AVD (install, screenshot, instrument, logcat, ...)."""
import contextlib
import hashlib
import html
import json
import os
import re
import shutil
import signal
import subprocess
import threading
import time
from pathlib import Path

from . import settings, emu, jobio, jobs, locks, overview, watch


def device_logs_start(serial):
    try:
        jobio.run(emu.adb_argv(serial, "logcat", "-c"), timeout=30)
        jobio.run(emu.adb_argv(serial, "logcat", "-b", "crash", "-c"), timeout=30)
    except jobio.Refuse as e:                    # the AVD stopped: the build finds no device and says so
        jobio.say(f"device logs: none ({e})")


# L-32: the platform's own line when UiAutomation.takeScreenshot() returns null, as logcat -v threadtime prints it.
# The capture runs in am instrument's shell process (UiAutomationConnection), which waits 1 s for it
# (SCREENSHOT_WAIT_TIME_S): a guest busy enough (CPU pressure, a cold first capture) runs out of it. Only this
# line counts, never a test's own text about a null.
NULL_SHOT = re.compile(r"^[0-9-]+ [0-9:.]+ +[0-9]+ +[0-9]+ E UiAutomation *: "
                       r"mUiAutomationConnection\.takeScreenshot\(\) returned null for display [0-9]+[ \t\r]*$", re.M)


def device_logs_save(serial):
    """Save the device's logcat and crash buffer since device_logs_start into _out/<id>/; print the crashes, and how
    many screenshots came back null (L-32)."""
    crash, logcat = "", ""
    for name, extra in (("logcat.txt", []), ("crash.txt", ["-b", "crash"])):
        try:
            r = jobio.run(emu.adb_argv(serial, "logcat", *extra, "-d", "-v", "threadtime"), timeout=120)
            jobio.out_write(name, r.stdout)
            crash = r.stdout if name == "crash.txt" else crash        # never read back from _out (S-4)
            logcat = r.stdout if name == "logcat.txt" else logcat
        except subprocess.TimeoutExpired:
            jobio.say(f"device logs: {name} timed out")
        except jobio.Refuse as e:               # the AVD stopped during the job: its verdict stands, no logs
            jobio.say(f"device logs: none ({e})")
            return
    lines = [l for l in crash.splitlines() if l.strip() and not l.startswith("---------")]
    if lines:
        jobio.say(f"device crashes ({len(lines)} lines, all in _out/{jobio.JOB_ID}/crash.txt):")
        jobio.say("\n".join(lines[:40]))
    if nulls := len(NULL_SHOT.findall(logcat)):           # nothing when none: never "0 null"
        jobio.say(f"screenshots: {nulls} null (busy)")
    jobio.say(f"device logs: _out/{jobio.JOB_ID}/logcat.txt, crash.txt")


# ----------------------------------------------------------------- device actions
PKG = re.compile(r"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$")
COMP = re.compile(r"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+/[A-Za-z0-9_.$]+$")
INT = re.compile(r"^[0-9]{1,5}$")
DEVICE_HELP = ("device actions: install <workspace.apk> [queryable] [replace] | orchestrate <test-pkg>/<runner> [key=value ...] [root] | uninstall|clear|stop-app <pkg> | launch <pkg>[/<activity>] | "
               "screenshot | ui-dump | logcat [lines] | tap x y | swipe x1 y1 x2 y2 [ms] | text <word> | key <KEYCODE_X> | "
               "instrument <test-pkg>/<runner> [key=value ...] [root] | shell <cmd> [words ...] | finger <1-10> | reboot | "
               "pull <device-path> | logcat [lines] [buffer] [Tag:P ...] | logcat-clear | logcat-size <N>K|<N>M | "
               "clear-outputs | dismiss-dialogs")
# Guest-side commands only: the emulator runs -read-only, so nothing here reaches the host or the AVD's images.
SHELL_CMDS = {"am", "cmd", "dumpsys", "getprop", "setprop", "input", "locksettings", "pm", "settings", "svc", "wm",
              "content", "appops", "ls", "cat", "stat", "date", "uptime", "id", "ps", "pidof", "run-as"}
# Words reach the guest's sh joined by spaces: no blanks, no $ * ? ; & | quotes or redirections, no leading #; and
# none naming a descriptor of this host (adb's localfilesystem:, /proc/self/fd), which the guest has no use for
SHELL_WORD = re.compile(r"^(?!.*(?:localfilesystem:|/proc/self/fd))[A-Za-z0-9._,:/=@+%-][A-Za-z0-9._,:/=@+%#-]{0,199}$")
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


INSTRUMENTATION = re.compile(r"^instrumentation:([A-Za-z0-9_.]+)/\S+ \(target=([A-Za-z0-9_.]+)\)")
SHA_LINE = re.compile(r"^([0-9a-f]{64})\s+(\S+)$")


def host_sha256(serial, path, limit_s=120):
    """sha256 of a file on the device, read with exec-out cat and hashed here: (hex, size), or (None, 0)."""
    argv = emu.adb_argv(serial, "exec-out", "cat", path)
    p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                         env=settings.env_base, start_new_session=True, pass_fds=jobio.fds_named(argv))
    rec = jobio.proc_stamp(p.pid)                    # its group is signalled through pidfds, by start time (S-5)
    timer = threading.Timer(limit_s, lambda: jobio.signal_recorded(rec, signal.SIGKILL, group=True))
    timer.start()
    h, n = hashlib.sha256(), 0
    try:
        while chunk := p.stdout.read(1 << 20):
            h.update(chunk)
            n += len(chunk)
        rc = p.wait()
    finally:
        timer.cancel()
    return (h.hexdigest(), n) if rc == 0 and n else (None, 0)


def guest_hashes(serial, have):
    """{path: (sha256, size)} of files on the device, each path checked against APK_PATH: hashed in the guest
    (sha256sum), else each one here (host_sha256). A path that could not be read is left out."""
    got = {}
    if have:
        t0 = time.monotonic()
        rc, out = adb(serial, "shell", "sha256sum", *have, timeout=120)
        _, sizes = adb(serial, "shell", "stat", "-c", "%s", *have, timeout=30)
        sizes = [int(x) for x in sizes.split() if x.isdigit()]
        for line in out.splitlines():
            m = SHA_LINE.match(line.strip())
            if m and m.group(2) in have:
                got[m.group(2)] = (m.group(1), sizes[have.index(m.group(2))] if len(sizes) == len(have) else 0)
        jobio.hashed(sum(n for _, n in got.values()), time.monotonic() - t0, files=len(got))
    for path in have:
        if path not in got:                                  # no sha256sum in this guest: hashed here
            t0 = time.monotonic()
            hexd, n = host_sha256(serial, path)
            if hexd:
                jobio.hashed(n, time.monotonic() - t0)
                got[path] = (hexd, n)
    return got


def installed_builds(serial, comp):
    """The APKs an instrumentation runs, read before it runs: its target app's and its own test package's
    installed base.apk, hashed in the guest (sha256sum), else here. [(pkg, sha256 or None, size, note)]"""
    test_pkg = comp.split("/")[0]
    rc, out = adb(serial, "shell", "pm", "list", "instrumentation", timeout=30)
    target = next((m.group(2) for m in map(INSTRUMENTATION.match, out.splitlines() if rc == 0 else [])
                   if m and m.group(1) == test_pkg and PKG.match(m.group(2))), None)
    pkgs = list(dict.fromkeys(p for p in (target, test_pkg) if p))
    paths = {pkg: pkg_path(serial, pkg) for pkg in pkgs}
    got = guest_hashes(serial, [p for p in paths.values() if p])
    found = []
    for pkg in pkgs:
        path = paths[pkg]
        if not path:
            found.append((pkg, None, 0, "not installed"))
            continue
        hexd, n = got.get(path, (None, 0))
        found.append((pkg, hexd, n, "" if hexd else "could not be read"))
    return found


def installed_hashes(serial):
    """The sha256 of every app installed in the AVD outside its system image, read from the guest now (pm list
    packages -3 -f: each one's base.apk, which is the file adb installed), never from a record of what Lanstoke
    installed: an uninstall or a test's clearPackageData would make a record lie. A path or package name that
    is not plain is left out (it goes into the guest's shell)."""
    rc, out = adb(serial, "shell", "pm", "list", "packages", "-3", "-f", timeout=60)
    paths = []
    for line in out.splitlines() if rc == 0 else []:
        path, _, pkg = line.strip().removeprefix("package:").rpartition("=")
        if line.startswith("package:") and APK_PATH.match(path) and ".." not in path.split("/") and PKG.match(pkg):
            paths.append(path)
    return {hexd for hexd, _ in guest_hashes(serial, list(dict.fromkeys(paths))).values()}


# an app installed over one signed with another key (L-18); Android words it two ways
INCOMPATIBLE = re.compile(r"INSTALL_FAILED_UPDATE_INCOMPATIBLE: (?:Existing package|Package) ([A-Za-z][A-Za-z0-9_.]*) "
                          r"signatures do not match")


def incompatible_pkg(text):
    """The package an install found signed with another key, or None."""
    m = INCOMPATIBLE.search(text)
    return m.group(1) if m and PKG.match(m.group(1)) else None


def not_installed(serial, pkg):
    """True only when the AVD answers and does not list the package (an AVD that does not answer is no 'not
    installed')."""
    rc, out = adb(serial, "shell", "pm", "list", "packages", pkg, timeout=30)
    return rc == 0 and f"package:{pkg}" not in [l.strip() for l in out.splitlines()]


def replace_uninstall(serial, pkg, avd):
    """replace (L-18): uninstall the app signed with another key for this session. Returns (gone, note). The app may be
    gone already: on the SERVER, after a failed test run, adb answered DELETE_FAILED_INTERNAL_ERROR (its answer for a
    package that is not there), and the next run installed. pm decides: gone is no failure."""
    rc, out = adb(serial, "uninstall", pkg)
    head = f"replace: {pkg} on {avd} was signed with another key"
    if rc == 0:
        return True, (f"{head}; uninstalled it for this session (the AVD boots -read-only: an app stored in it is "
                      f"back after avd stop): {out or 'ok'}")
    if not_installed(serial, pkg):
        return True, f"{head} and is no longer installed: nothing to uninstall"
    return False, f"{head}; uninstalling it failed: {out or f'exit {rc}'}"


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


def stream_job(argv, limit_s, save_as, phase=None, on_line=None):
    """Run argv (outside the box), tee its output to the job log and _out/<id>/<save_as>; return (rc, text). phase:
    the name the job's watcher gives the run (its session and output; adb's side only, never the AVD's CPU, which
    runs whether a test moves or not). on_line: called with each line once it is teed (a test run's progress)."""
    p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         env=settings.env_base, start_new_session=True, pass_fds=jobio.fds_named(argv))
    rec = jobio.proc_stamp(p.pid)                    # its group is signalled through pidfds, by start time (S-5)
    timer = threading.Timer(limit_s, lambda: jobio.signal_recorded(rec, signal.SIGKILL, group=True))
    timer.start()
    chunks = []
    seen = watch.phase(phase, procs=[("session", p.pid)]).begin() if phase else None
    try:
        line_failed = False
        for line in p.stdout:
            chunks.append(line)
            jobio.tee(line)
            if on_line and not line_failed:
                try:
                    on_line(line)
                except Exception as e:                   # noqa: BLE001  a progress that fails is none, never the run's end
                    line_failed = True
                    settings.elog("ERROR", f"{save_as}: reading its progress failed ({e!r}); the run goes on")
        rc = p.wait()
    finally:
        timer.cancel()
        if seen:
            seen.end()
    text = b"".join(chunks).decode(errors="replace")
    jobio.out_write(save_as, text)
    return (124 if rc == -signal.SIGKILL else rc), text


class TestRun:
    """am instrument -r's status lines read as they come (M-5): the tests done, failed and skipped, the one running
    now and since when, into the job's progress file (state); a line at each tenth of the tests (at least 10 apart,
    never at done == total: 11 tests give a line at 10/11; PROGRESS_MAX at most), and each failure at once with its
    stack's first line (FAILED_MAX; the rest are counted in one line after the run). numtests is taken as the total only
    above 1 and while the count stays within it: the Orchestrator runs each test alone, with numtests=1, so its run
    shows tests=<done> without a total; without one, lines at 10, 20, 40, 80 ... tests. Guest text is printable only
    and cut to a fixed length."""
    PROGRESS_MAX, FAILED_MAX = 10, 5

    def __init__(self):
        self.done = self.failed = self.skipped = self.total = self.lines = self.said_at = 0
        self.cls = self.test = self.stack = self.now = ""
        self.t0 = self.now_mono = self.moved_mono = time.monotonic()

    def feed(self, raw):
        line = raw.decode(errors="replace").rstrip("\r\n")
        if line.startswith("INSTRUMENTATION_STATUS: "):
            k, _, v = line[24:].partition("=")
            if k == "class":
                self.cls = v
            elif k == "test":
                self.test = v
            elif k == "numtests" and v.isascii() and v.isdigit() and len(v) <= 7 and int(v) > 1:
                self.total = max(self.total, int(v))       # 1: the Orchestrator's, each test alone: no total
            elif k == "stack":
                self.stack = v                     # its first line; the rest follow as lines of their own
        elif line.startswith("INSTRUMENTATION_STATUS_CODE: "):
            self.code(line[29:].strip())

    def code(self, code):
        name = printable(f"{self.cls}#{self.test}", 120)
        if code == "1":                                    # a test starts
            self.now, self.now_mono, self.stack = name, time.monotonic(), ""
            watch.tests(self.counts())
            return
        if code not in ("0", "-1", "-2", "-3", "-4"):
            return
        self.done += 1
        self.now, self.moved_mono = "", time.monotonic()
        news = False
        if code in ("-1", "-2"):
            self.failed += 1
            news = self.failed <= self.FAILED_MAX           # after them, state after= lists the run at each tenth only
            if self.failed <= self.FAILED_MAX:
                jobio.say(f"FAILED {name}" + (f": {printable(self.stack, 160)}" if self.stack.strip() else ""))
        elif code in ("-3", "-4"):
            self.skipped += 1
        if self.milestone() and self.lines < self.PROGRESS_MAX:
            self.lines, self.said_at, news = self.lines + 1, self.done, True
            total = self.total if self.done <= self.total else 0
            jobio.say(f"tests={self.done}" + (f"/{total}" if total else "") + f" failed={self.failed} "
                      f"t={watch.span(time.monotonic() - self.t0)}")
        self.stack = ""
        watch.tests(self.counts(), news)

    def milestone(self):
        """Whether done reached the next line: another tenth of a known total (at least 10 tests apart; never at
        done == total, the run's end says it), else 10, 20, 40, 80 ... tests."""
        if self.done <= self.total:
            step = max(10, -(-self.total // 10))
            return self.done < self.total and self.done // step > self.said_at // step
        return self.done >= max(10, 2 * self.said_at)

    def end(self):
        """The run ended (its output did): no test runs now."""
        self.now = ""
        watch.tests(self.counts())

    def counts(self):
        return {"done": self.done, "total": self.total if self.done <= self.total else 0, "failed": self.failed,
                "skipped": self.skipped, "now": self.now, "now_mono": self.now_mono, "moved_mono": self.moved_mono}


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


def shell_uid(serial):
    """Which shell the tests have (L-26): 'shell uid=2000' (adb's shell user, as on a phone), 'shell uid=0 root'
    (adbd runs as root: a test may then do what it could not on a phone), 'shell uid=?' when adb does not say."""
    try:
        rc, out = adb(serial, "shell", "id", "-u", timeout=30)
    except (jobio.Refuse, subprocess.TimeoutExpired, OSError):
        return "shell uid=?"
    uid = out.strip()
    if rc != 0 or not re.fullmatch(r"[0-9]{1,10}", uid):
        return "shell uid=?"
    return f"shell uid={uid}" + (" root" if uid == "0" else "")


def printable(text, n=120):
    """Guest text for an answer line: one line of printable characters, at most n (an XML dump's entities read)."""
    return "".join(c if c.isprintable() else " " for c in " ".join(html.unescape(text).split()))[:n]


def install_file(serial, avd, apk, words):
    """adb install of a file of Lanstoke's, with queryable and replace (L-18): (exit code, adb's last answer, notes
    on what replace did). Says nothing: device install and a saved setup's steps say it each their own way."""
    # queryable: visible to every app (the Orchestrator's two APKs need it from API 30)
    opts = ["--force-queryable"] if "queryable" in words and api_level(serial) >= 30 else []
    rc, out = adb(serial, "install", *opts, "-r", "-t", "-g", str(apk), timeout=300)
    notes = []
    # replace (L-18): the same package signed with another key goes for this session, then one more install
    if rc != 0 and "replace" in words and (pkg := incompatible_pkg(out)):
        notes.append(out)
        gone, note = replace_uninstall(serial, pkg, avd)
        notes.append(note)
        if gone:
            rc, out = adb(serial, "install", *opts, "-r", "-t", "-g", str(apk), timeout=300)
        else:
            out = "not installed again"
    return rc, out, notes


def install_apk(serial, avd, apk, words, hexd):
    """device install, once the APK is a file of Lanstoke's: adb install, replace (L-18), the RESULT line."""
    rc, out, notes = install_file(serial, avd, apk, words)
    for note in notes:
        jobio.say(note)
    jobio.say(out or "ok")
    if rc != 0 and "replace" not in words and (pkg := incompatible_pkg(out)):
        jobio.say(f"hint: {pkg} on {avd} is signed with another key: add replace to uninstall it for this session "
                  f"and install once more")
    jobio.say(jobio.hashes_line())
    jobio.say(f"RESULT device install {'pass' if rc == 0 else 'fail'} exit={rc} sha256={hexd}")
    return 0 if rc == 0 else 1


# ----------------------------------------------------------------- a dialog over the app: dismiss-dialogs (L-35, D-7)
# The system's "<app> isn't responding" dialog (AOSP app_anr_dialog.xml: buttons aerr_close "Close app", aerr_wait
# "Wait"), read from the guest's own UI. Only nodes of the system's own package "android" count: an app under test
# may show any title and any button.
ANR_TITLE = re.compile(r"(?:isn['\u2019]t|is not|not) responding", re.I)
ANR_BUTTONS = (("android:id/aerr_wait", "Wait"), ("android:id/aerr_close", "Close app"))
UI_NODE = re.compile(r"<node\b([^>]*)>")
UI_ATTR = re.compile(r'([A-Za-z-]+)="([^"]*)"')
BOUNDS = re.compile(r"^\[([0-9]{1,5}),([0-9]{1,5})\]\[([0-9]{1,5}),([0-9]{1,5})\]$")
DIALOG_DUMP = "/sdcard/lsk-dialogs.xml"


def screen_nodes(serial):
    """([attributes of each node], '') of the guest's screen as uiautomator dumps it, or (None, why) when the dump
    failed: it waits for an idle UI, which a loaded AVD may not give. The dump is the guest's text: read as data,
    at most 4 MB, no XML parser."""
    adb(serial, "shell", "rm", "-f", DIALOG_DUMP, timeout=30)           # never an earlier dump read as this one
    rc, said = adb(serial, "shell", "uiautomator", "dump", DIALOG_DUMP, timeout=90)
    rc2, xml = adb(serial, "exec-out", "cat", DIALOG_DUMP, timeout=30)
    if rc2 != 0 or "<hierarchy" not in xml[:4096]:
        return None, " ".join((said or f"exit {rc}").split())[:160]
    return [dict(UI_ATTR.findall(m.group(1))) for m in UI_NODE.finditer(xml[:4_000_000])], ""


def anr_dialog(nodes):
    """(its title, the button to tap, x, y) of a system 'not responding' dialog on the screen, or None. Wait first:
    it kills nothing (Close app would kill the app it names, which may be the one under test)."""
    system = [n for n in nodes if n.get("package") == "android"]
    title = next((n["text"] for n in system if ANR_TITLE.search(html.unescape(n.get("text", "")))), None)
    if title is None:
        return None
    for rid, label in ANR_BUTTONS:
        for n in system:
            if n.get("resource-id") == rid or html.unescape(n.get("text", "")) == label:
                if m := BOUNDS.match(n.get("bounds", "")):
                    x1, y1, x2, y2 = map(int, m.groups())
                    return printable(title), label, (x1 + x2) // 2, (y1 + y2) // 2
    return printable(title), None, 0, 0


def dismiss_dialogs(serial, avd):
    """device <avd> dismiss-dialogs: close each system 'not responding' dialog on the screen with its own Wait
    button (a tap where the dump puts it), at most 3, and name each. When the dump fails, the window with the
    focus (dumpsys window) says whether one is up; such a one gets the CLOSE_SYSTEM_DIALOGS broadcast and HOME
    (close_anr). (exit code, what was done)."""
    closed = []
    for _ in range(4):
        nodes, why = screen_nodes(serial)
        if nodes is None:
            _, win = emu.adb_text(serial, "shell", "dumpsys", "window")
            if not (m := emu.ANR_FOCUS.search(win)):
                return 0, ((f"dismissed: {'; '.join(closed)}; " if closed else "")
                           + f"no 'not responding' dialog has the focus on {avd} (no screen dump: {why})")
            emu.close_anr(serial)
            _, win = emu.adb_text(serial, "shell", "dumpsys", "window")
            if still := emu.ANR_FOCUS.search(win):
                return 1, (f"still there: a 'not responding' dialog of {still.group(1)} (no screen dump: {why}; "
                           f"CLOSE_SYSTEM_DIALOGS and HOME did not close it)")
            closed.append(f"a 'not responding' dialog of {m.group(1)} (no screen dump: {why}; CLOSE_SYSTEM_DIALOGS, HOME)")
            continue
        found = anr_dialog(nodes)
        if not found:
            return 0, ("dismissed: " + "; ".join(closed)) if closed else f"no 'not responding' dialog on {avd}"
        title, label, x, y = found
        if not label:
            return 1, f"still there: {title} (no Wait or Close app button found on it)"
        if len(closed) == 3:
            return 1, f"still there after 3 taps: {title} (tapped: {'; '.join(closed)})"
        adb(serial, "shell", "input", "tap", str(x), str(y))
        closed.append(f"{title} (tapped {label})")
        time.sleep(1)
    return 1, f"still there after 3 tries: {'; '.join(closed)}"


# ----------------------------------------------------------------- a run with root (L-26, D-13)
def root_mark(avd):
    """emus/<avd>.root: adbd of that AVD was put to root by a run with root, until it is put back (the emulator's pid,
    the job). It outlives a job that is killed (SIGKILL), so the next job on that AVD puts adbd back first."""
    return settings.EMUS / f"{jobio.avd_word(avd)}.root"


def adbd_uid(serial):
    """The uid a shell of adbd gets (id -u), or None when the AVD does not answer with one."""
    try:
        rc, out = adb(serial, "shell", "id", "-u", timeout=15)
    except (subprocess.TimeoutExpired, OSError):
        return None
    uid = out.strip()
    return uid if rc == 0 and re.fullmatch(r"[0-9]{1,10}", uid) else None


def wait_uid(serial, root, limit_s=20):
    """adbd's uid once it is (root) or is not (not root) 0, within limit_s: adb root and unroot restart adbd, which
    is gone for a moment. The last uid read (None: no answer) when it never was."""
    t0 = time.monotonic()
    while True:
        uid = adbd_uid(serial)
        if uid is not None and (uid == "0") == root or time.monotonic() - t0 >= limit_s:
            return uid
        time.sleep(1)


def root_off(avd, serial):
    """adbd back to non-root: adb unroot, then a shell uid that is not 0. Where that is not seen, the AVD is stopped
    (a cold boot starts adbd as non-root). The mark goes. A cancel waits until this ends. The line that says which."""
    old = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM})
    try:
        uid = None
        try:
            adb(serial, "unroot", timeout=60)
            uid = wait_uid(serial, root=False)
        except (jobio.Refuse, subprocess.TimeoutExpired, OSError):
            pass
        if uid is not None and uid != "0":
            line = f"adbd on {avd} back to non-root (shell uid={uid})"
        elif not emu.emu_state(avd):
            line = f"{avd} is not running any more; its next boot starts adbd as non-root"
        else:
            try:
                emu.emu_stop(avd, by_reaper=True, by="_system", why="adbd did not go back to non-root after adb unroot "
                                                                     "at the end of a run with root")
                line = (f"adbd on {avd} did not go back to non-root after adb unroot; Lanstoke stopped {avd} (a boot "
                        f"starts adbd as non-root)")
            except jobio.Refuse as e:
                line = f"adbd on {avd} did not go back to non-root after adb unroot, and {avd} could not be stopped: {e}"
        root_mark(avd).unlink(missing_ok=True)
        return line
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, old)


def root_guard(avd):
    """No other job uses an AVD whose adbd runs as root for a run with root (its lock root@<avd> is held): device
    actions, test, avd start and a setup are refused until it ends. A mark whose run ended without putting adbd back
    (it was killed) is dealt with now: adbd back, or the AVD stopped."""
    f = root_mark(avd)                            # a name outside the AVD-name rule: refused there
    if not f.exists():
        return
    try:
        mark = json.loads(f.read_text())
    except (OSError, ValueError):
        mark = {}
    d = emu.emu_state(avd)
    if not d or d.get("pid") != mark.get("emu_pid"):
        f.unlink(missing_ok=True)                 # that emulator is gone: a boot starts adbd as non-root
        return
    if d["peer"] != settings.PEER and settings.PEER != "local":
        return                                    # not the caller's AVD: my_emu or emu_start refuses it
    if locks.lock_held(f"root@{avd}"):
        raise jobio.Refuse(f"busy: avd {avd} runs tests with root (job {mark.get('job') or '?'}); no other job uses it "
                           f"until that run ends")
    jobio.say(f"root: {root_off(avd, d['serial'])} (a run with root had ended without putting it back)")


def jobs_on(avd, serial):
    """The other running jobs that use the AVD: device jobs on it, and tests whose ACK line names its serial."""
    found = []
    for jid in sorted(jobs.running_ids() - {jobio.JOB_ID}):
        try:
            cmd = json.loads((settings.JOBS / f"{jid}.json").read_text()).get("cmd") or []
            head = (settings.LOGS / f"{jid}.log").read_text(errors="replace")[:4000] if cmd[:1] == ["test"] else ""
        except (OSError, ValueError, AttributeError):
            continue
        if cmd[:2] == ["device", avd] or re.search(rf"^ACK .* on {re.escape(serial)}$", head, re.M):
            found.append(jid)
    return found


class RootRun:
    """A run of instrument or orchestrate with root (D-13): adbd as root on the AVD for this run only, and back to
    non-root at its end whatever ends it (the run, a refusal, a cancel, a crash; a kill leaves the mark, see
    root_guard). Only where the image allows it: never a Play Store image (its adbd never runs as root), and adb
    root must give a shell uid 0, whatever adb says. Refused while another job uses the AVD."""

    def __init__(self, avd, serial):
        self.avd, self.serial, self.lock, self.marked, self.done = avd, serial, None, False, False

    def __enter__(self):
        image = emu.avd_image(self.avd)
        if "playstore" in (image.split("/") + ["", ""])[1]:
            raise jobio.Refuse(f"root: avd {self.avd} has a Google Play image ({image}), whose adbd never runs as root; "
                               f"pick a google_apis image from avd list")
        if others := jobs_on(self.avd, self.serial):
            raise jobio.Refuse(f"root: job {others[0]} uses avd {self.avd}; a run with root needs it alone (wait for it, "
                               f"or cancel it)")
        self.lock = locks.Lock(f"root@{self.avd}", wait_s=0)
        self.lock.__enter__()
        try:
            if adbd_uid(self.serial) == "0":
                return self                       # this image's adbd runs as root already: nothing to put back
            d = emu.emu_state(self.avd) or {}
            f = root_mark(self.avd)
            tmp = f.with_name(f".{f.name}.{os.getpid()}.tmp")
            tmp.write_text(json.dumps({"emu_pid": d.get("pid"), "peer": settings.PEER, "job": jobio.JOB_ID, "time": time.time()}))
            os.replace(tmp, f)
            self.marked = True
            _, said = adb(self.serial, "root", timeout=60)
            # the verdict is the shell's uid; adb's own refusal only shortens the wait for it
            uid = wait_uid(self.serial, root=True, limit_s=3 if "cannot run as root" in said else 20)
            if uid != "0":
                back = self.end()                 # never left half way: adbd back to non-root all the same
                raise jobio.Refuse(f"root: adbd on {self.avd} does not run as root after adb root (shell uid={uid or '?'}; "
                                   f"adb said: {printable(said or 'nothing')}): its image does not allow it (a google_apis "
                                   f"image does)" + (f"; root: {back}" if "stopped" in back else ""))
        except BaseException:                     # a cancel or an adb that hung: adbd back all the same
            try:
                if self.marked and not self.done:
                    jobio.say(f"root: {self.end()}")
            finally:
                self.lock.__exit__()
            raise
        return self

    def end(self):
        """adbd back to non-root, once: the line that says how it ended."""
        if self.done:
            return ""
        self.done = True
        if not self.marked:
            return f"adbd on {self.avd} ran as root before this run (its image starts it so): left as it was"
        return root_off(self.avd, self.serial)

    def __exit__(self, *exc):
        try:
            if line := self.end():
                jobio.say(f"root: {line}")
        finally:
            self.lock.__exit__()


# ----------------------------------------------------------------- the words of each action, checked before any adb call
def instrument_args(action, args):
    """instrument's and orchestrate's words: (their -e pairs, root). root (D-13) at most once; the rest key=value."""
    if not args or not COMP.match(args[0]):
        raise jobio.Refuse(f"usage: device <avd> {action} <test-pkg>/<runner> [key=value ...] [root]")
    extras, root = [], False
    for kv in args[1:]:
        if kv == "root" and not root:
            root = True
            continue
        k, eq, v = kv.partition("=")
        if not (eq and EXTRA_KEY.match(k) and SHELL_WORD.match(v)) or k == "targetInstrumentation":
            raise jobio.Refuse(f"bad instrumentation argument: {kv} (key=value, plain words)")
        extras += ["-e", k, v]
    return extras, root


def logcat_args(args):
    """logcat's words: (lines, ['-b', buffer] or [], filters)."""
    rest = list(args)
    n = rest.pop(0) if rest and INT.match(rest[0]) else "500"
    buf = ["-b", rest.pop(0)] if rest and rest[0] in LOG_BUFFERS else []
    if not all(LOG_FILTER.match(f) for f in rest):
        raise jobio.Refuse("usage: device <avd> logcat [lines] [main|system|crash|events|radio|all] [Tag:V|D|I|W|E|F|S ...]")
    return n, buf, rest


def check_action(action, args):
    """Refuse a device action's words, before any adb call, as device() runs them. device() calls it, and so does
    every line of a saved setup (setups.py): a setup holds only what device itself takes."""
    if action == "install":
        words = args[1:]
        if not args or len(set(words)) != len(words) or any(w not in ("queryable", "replace") for w in words):
            raise jobio.Refuse("usage: device <avd> install <workspace-path.apk> [queryable] [replace]")
        if not jobio.ws_rel(args[0]).endswith(".apk"):
            raise jobio.Refuse("not an .apk")
    elif action in ("uninstall", "clear", "stop-app"):
        if len(args) != 1 or not PKG.match(args[0]):
            raise jobio.Refuse(f"usage: device <avd> {action} <package>")
    elif action == "launch":
        if len(args) != 1 or not (PKG.match(args[0]) or COMP.match(args[0])):
            raise jobio.Refuse("usage: device <avd> launch <package> | <package>/<activity>")
    elif action == "logcat":
        logcat_args(args)
    elif action in ("instrument", "orchestrate"):
        instrument_args(action, args)
    elif action == "shell":
        if not args or args[0] not in SHELL_CMDS or not all(SHELL_WORD.match(a) for a in args):
            raise jobio.Refuse(f"usage: device <avd> shell <cmd> [words ...]; cmd one of: {' '.join(sorted(SHELL_CMDS))}; "
                               "plain words only")
    elif action == "logcat-size":
        if len(args) != 1 or not logcat_size_ok(args[0]):
            raise jobio.Refuse("usage: device <avd> logcat-size <N>K|<N>M, 64K..256M (logcat -G), e.g. 16M")
    elif action in ("screenshot", "ui-dump"):
        pass                                      # no words of their own; any given are left unused
    elif not (action in ("logcat-clear", "clear-outputs", "reboot", "dismiss-dialogs") and not args
              or action == "finger" and len(args) == 1 and re.match(r"^([1-9]|10)$", args[0])
              or action == "pull" and len(args) == 1 and DEV_PATH.match(args[0]) and ".." not in args[0].split("/")
              or action == "tap" and len(args) == 2 and all(INT.match(a) for a in args)
              or action == "swipe" and len(args) in (4, 5) and all(INT.match(a) for a in args)
              or action == "text" and len(args) == 1 and re.match(r"^[A-Za-z0-9._@-]{1,100}$", args[0])
              or action == "key" and len(args) == 1 and re.match(r"^(KEYCODE_[A-Z0-9_]{1,40}|[0-9]{1,3})$", args[0])):
        raise jobio.Refuse(DEVICE_HELP)


def quick_action(serial, avd, action, args):
    """(exit code, what it said) of a quick device action, its words checked by check_action: no job record, no file,
    nothing said. device() says it with its RESULT line; a saved setup runs its steps through here."""
    if action in ("uninstall", "clear", "stop-app"):
        cmd = {"uninstall": ["uninstall", args[0]], "clear": ["shell", "pm", "clear", args[0]],
               "stop-app": ["shell", "am", "force-stop", args[0]]}[action]
        rc, out = adb(serial, *cmd)
        if action == "uninstall" and rc != 0 and not_installed(serial, args[0]):
            # what adb said (L-18): nothing was there to remove
            rc, out = 0, "\n".join(x for x in (out, f"{args[0]} is not installed on {avd}: nothing to remove") if x)
        return rc, out
    if action == "launch":
        if "/" in args[0]:
            return adb(serial, "shell", "am", "start", "-W", "-n", args[0])
        return adb(serial, "shell", "monkey", "-p", args[0], "-c", "android.intent.category.LAUNCHER", "1")
    if action == "logcat-clear":
        return adb(serial, "logcat", "-b", "all", "-c")
    if action == "logcat-size":
        return adb(serial, "logcat", "-G", args[0])
    if action == "clear-outputs":
        rc, out = adb(serial, "shell", "rm", "-rf", TEST_OUTPUTS)
        return rc, out or f"removed {TEST_OUTPUTS}"
    if action == "finger":
        rc, out = emu.console(serial, f"finger touch {args[0]}")   # a touch, then the lift enrolment waits for
        time.sleep(0.6)
        rc2, out2 = emu.console(serial, "finger remove")
        return rc or rc2, f"{out} {out2}".strip()
    if action == "dismiss-dialogs":
        return dismiss_dialogs(serial, avd)
    argv = {"tap": ["input", "tap"], "swipe": ["input", "swipe"], "text": ["input", "text"], "key": ["input", "keyevent"]}
    return adb(serial, "shell", *argv[action], *args)


def run_tests(avd, serial, action, args):
    """instrument and orchestrate: the run, the builds it tests, its logs and its verdict; with root (D-13), adbd as
    root for this run only (RootRun)."""
    extras, root = instrument_args(action, args)
    if action == "instrument":
        argv = ["am", "instrument", "-w", "-r", *extras, args[0]]
    else:
        # the Orchestrator runs each test in its own process; started through test-services' shell
        # executor. lsk-job reads its path itself: no $(...) reaches the guest's shell.
        services = pkg_path(serial, SERVICES_PKG)
        if not services or not pkg_path(serial, ORCH_PKG):
            raise jobio.Refuse(f"orchestrate needs {ORCH_PKG} and {SERVICES_PKG} on the AVD: lsk-client.sh install "
                         f"<avd> queryable orchestrator-<v>.apk test-services-<v>.apk (from androidx.test)")
        argv = [f"CLASSPATH={services}", "app_process", "/", SHELL_MAIN, "am", "instrument", "-r", "-w",
                *extras, "-e", "targetInstrumentation", args[0], ORCH_RUNNER]
    jid = jobio.job_start(action, ["device", avd, action, *args], avd=avd)
    versions = emu.avd_versions(avd, serial)       # L-37: the WebView and Play services the tests run against
    jobio.say(f"ACK {jid} {'am instrument' if action == 'instrument' else 'orchestrated am instrument'} "
        f"{' '.join(args)} on {serial}" + (f" {versions}" if versions else ""))
    # root before the tested builds line, which then reads the shell's uid 0
    with (RootRun(avd, serial) if root else contextlib.nullcontext()) as rooted:
        if anr := emu.close_anr(serial):                  # one that came up after the boot (L-15)
            jobio.say(anr)
        builds = installed_builds(serial, args[0])
        jobio.say(f"tested builds, installed on {avd}: " + "; ".join(
            f"{pkg} " + (f"({jobio.mb(n)}) sha256={hexd}" if hexd else note) for pkg, hexd, n, note in builds)
            + f"; {shell_uid(serial)}")
        device_logs_start(serial)
        loadw = overview.LoadWatch().start()             # the host's load over the run (L-36)
        run = TestRun()                                   # M-5: its progress while it runs
        rc, text = stream_job(emu.adb_argv(serial, "shell", *argv),
                              int(settings.CONF["LSK_GRADLE_MAX_MIN"]) * 60, f"{action}.txt", phase="test",
                              on_line=run.feed)
        run.end()
        loadw.end()
        if run.failed > run.FAILED_MAX:                  # more failed than were said one by one
            jobio.say(f"+{run.failed - run.FAILED_MAX} more failed: _out/{jid}/{action}.txt")
        emu.emu_touch(avd)
        device_logs_save(serial)
        if rooted:
            if line := rooted.end():
                jobio.say(f"root: {line}")
        n, failed, skipped, names, finished = instrument_summary(text)
        if failed:
            jobio.say(f"tests: {n} run, {failed} failed: " + ", ".join(names))
        verdict = "pass" if rc == 0 and finished and not failed else ("aborted" if rc == 124 else "fail")
        if load := loadw.figures():
            jobio.say(f"load: {load}")
        if jobio.HASHED["files"]:
            jobio.say(jobio.hashes_line())
        # adb's own exit code, not the tests': am instrument ends 0 when tests fail too (L-20)
        jobio.job_end(verdict, f"adb_exit={rc} tests={n} failed={failed} skipped={skipped}"
                      + jobio.sha_field([hexd for _, hexd, _, _ in builds if hexd]))
        return 0 if verdict == "pass" else 1


PNG_SIG = b"\x89PNG\r\n\x1a\n"


def screenshot(serial, jid):
    """device <avd> screenshot: adb's screencap -p, saved as _out/<id>/screen.png only when what came back is a PNG
    (its 8-byte signature, then more). One that is not is taken again at once, and the answer says so; when the
    second is not one either, the job fails and saves no file. The pixels are never judged: an all-black PNG (a
    FLAG_SECURE window) is a screenshot. Returns (rc, the answer's last line)."""
    for again in (False, True):
        argv = emu.adb_argv(serial, "exec-out", "screencap", "-p")
        r = subprocess.run(argv, capture_output=True, timeout=60, env=settings.env_base, pass_fds=jobio.fds_named(argv))
        if len(r.stdout) > len(PNG_SIG) and r.stdout.startswith(PNG_SIG):
            jobio.out_write("screen.png", r.stdout)
            return r.returncode, f"saved _out/{jid}/screen.png ({len(r.stdout)} bytes)"
        if not again:
            jobio.say("screenshot: the first capture was not an image; taken again")
    said = (r.stderr or r.stdout).decode(errors="replace").strip().splitlines()
    said = "".join(c if c.isprintable() else "?" for c in said[0][:160]) if said else ""
    return r.returncode or 1, (f"screenshot: the second capture was not an image either ({len(r.stdout)} bytes, adb exit "
                               f"{r.returncode}{': ' + said if said else ''}); no screen.png saved")


def device(avd, action, args):
    serial = emu.my_emu(avd)
    check_action(action, args)
    root_guard(avd)
    if action == "install":
        rel = args[0]
        # adb reads a copy in a folder of Lanstoke's, made from the workspace following no link (S-4): the file
        # installed is the one hashed, never one the box swapped in or a link it put there
        tmp = settings.LSK / "tmp" / f"install-{os.getpid()}"
        shutil.rmtree(tmp, ignore_errors=True)
        tmp.mkdir(mode=0o700, parents=True)
        try:
            apk = tmp / Path(rel).name
            got = jobio.copy_under(settings.WS / rel, apk)
            if not got:
                raise jobio.Refuse(f"no such file in your workspace: {rel} (or a link, or no regular file)")
            hexd = got[0]
            return install_apk(serial, avd, apk, args[1:], hexd)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    elif action in ("screenshot", "ui-dump", "logcat"):
        jid = jobio.job_start(action, ["device", avd, action, *args], avd=avd)
        if action == "screenshot":
            rc, out = screenshot(serial, jid)
        elif action == "ui-dump":
            adb(serial, "shell", "uiautomator", "dump", "/sdcard/lsk-ui.xml")
            rc, xml = adb(serial, "exec-out", "cat", "/sdcard/lsk-ui.xml")
            jobio.out_write("ui.xml", xml)
            out = f"saved _out/{jid}/ui.xml ({len(xml)} chars)"
        else:
            n, buf, rest = logcat_args(args)
            rc, log = adb(serial, "logcat", *buf, "-d", "-v", "threadtime", "-t", n, *rest, timeout=120)
            jobio.out_write("logcat.txt", log)
            out = f"saved _out/{jid}/logcat.txt; last lines:\n" + "\n".join(log.splitlines()[-40:])
        jobio.say(out)
        jobio.job_end("pass" if rc == 0 else "fail", f"exit={rc}")
        return 0 if rc == 0 else 1
    elif action in ("instrument", "orchestrate"):
        return run_tests(avd, serial, action, args)
    elif action == "shell":
        jid = jobio.job_start("shell", ["device", avd, action, *args], avd=avd)
        rc, text = stream_job(emu.adb_argv(serial, "shell", *args), 300, "shell.txt", phase="shell")
        jobio.job_end("pass" if rc == 0 else "fail", f"exit={rc}")
        return 0 if rc == 0 else 1
    elif action == "reboot":
        rc, out = adb(serial, "reboot", timeout=60)
        if rc == 0:
            jobio.run(emu.adb_argv(serial, "wait-for-device"), timeout=300)
            if not wait_booted(serial, 600):
                raise jobio.Refuse(f"{avd} did not finish booting within 10 min after the reboot")
            jobio.run(emu.adb_argv(serial, "shell", "input", "keyevent", "82"))
            out = f"{avd} rebooted and booted"
        emu.emu_touch(avd)
    elif action == "pull":
        jid = jobio.job_start("pull", ["device", avd, action, *args], avd=avd)
        # adb writes into a folder of Lanstoke's, out of the box's reach; each file then goes to _out/<id>/pulled/
        # following no link there (S-4)
        os.close(jobio.walk_dirs(jobio.out_fd(), ["pulled"]))
        tmp = settings.LSK / "tmp" / jid
        tmp.mkdir(mode=0o700, parents=True)
        try:
            rc, out = adb(serial, "pull", args[0], str(tmp) + "/", timeout=600)
            for root, _, files in os.walk(tmp):                     # never follows a link
                for f in files:
                    jobio.out_move(Path(root) / f, Path("pulled") / Path(root).relative_to(tmp) / f)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
        jobio.say(out)
        jobio.job_end("pass" if rc == 0 else "fail", f"exit={rc} -> _out/{jid}/pulled/")
        return 0 if rc == 0 else 1
    elif action in ("uninstall", "clear", "stop-app", "launch", "logcat-clear", "logcat-size", "clear-outputs", "finger",
                    "tap", "swipe", "text", "key", "dismiss-dialogs"):
        rc, out = quick_action(serial, avd, action, args)
    else:
        raise jobio.Refuse(DEVICE_HELP)
    jobio.say(out or "ok")
    # no job id: quick actions keep no record; the client reads this line's pass|fail
    jobio.say(f"RESULT device {action} {'pass' if rc == 0 else 'fail'} exit={rc}")
    return 0 if rc == 0 else 1
