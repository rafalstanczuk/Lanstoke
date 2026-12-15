# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""The one entry and allowlist: HELP and main() map words to jobs; run() reports the end."""
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import traceback

from . import settings, avds, box, devices, emu, gradle, jobio, jobs, locks, overview, sdk, update


HELP = """jobs on this host (plain words only):
  ping | status | help | jobs | log <job-id> [lines] | cancel <job-id>
  events <stream-id> [from=<byte>]          the rest of a command's answer after a dropped connection (lna-client.sh
                                            does it by itself; served by lna-server, kept 3 days)
  projects                                  your pushed projects, when each push ended (lna-client.sh push <dir> <name>)
  gradle <project> <tasks/flags...>         e.g. gradle myapp :app:assembleDebug --offline -Pkey=val --tests a.B*
                                            env=<NAME>=<value>: an environment variable for the build and its JVM
                                            tests (logged like every word: never a secret)
  test <project> <avd> [install=replace] [tasks/flags...]
                                            start/reuse the avd, default task connectedDebugAndroidTest (env= as for gradle);
                                            install=replace: an app on the AVD signed with another key is uninstalled for
                                            this session and the test run once more
  avd list | avd start <avd> [gpu=swiftshader_indirect|swiftshader] | avd stop <avd> | avd log <avd> [lines]
                                            (list: emulator version, each AVD's system image; log: the emulator's own log)
  avd wipe <avd>                            reset a stopped AVD's data for good (Device Manager's Wipe Data), boot it
                                            once to check it, stop it; only AVDs this host's user lists (avd list)
  avd uninstall <avd> <package>             remove an app from a stopped AVD's stored data for good (a writable boot,
                                            adb uninstall, stop); only AVDs this host's user lists (avd list).
                                            device <avd> uninstall <pkg>: for the running session only
  avd images [filter]                       system images installed here, ones avd create would download, device
                                            profiles; disk free and whether avd create is on
  avd create <name> <system-image> [device=<profile>] [ram=MB] [heap=MB] [data=MB] [cores=N] [sdcard=MB]
             [keyboard=yes|no]              a new AVD for your tests (reuse one from avd list first: an AVD with the
                                            same image, device and settings is refused). Only where this host's user
                                            has not turned it off (LNA_AVD_CREATE), within its disk limits;
                                            else written down for that user
  avd delete <name>                         delete an AVD you made with avd create (stopped)
  device <avd> install <workspace.apk> [queryable] [replace] | uninstall|clear|stop-app <pkg> | launch <pkg>[/<act>]
               screenshot | ui-dump | logcat [n] [main|system|crash|events|all] [Tag:P ...] | logcat-clear | tap x y | swipe x1 y1 x2 y2 [ms] | text <w> | key <KEYCODE>
               instrument <test-pkg>/<runner> [key=value ...]   (am instrument -w -r; e.g. class=a.B#m)
               orchestrate <test-pkg>/<runner> [key=value ...]  (the same through the AndroidX Test Orchestrator;
                            install its two APKs first with: install <ws.apk> queryable)
               shell <am|cmd|dumpsys|getprop|setprop|input|locksettings|pm|settings|svc|wm|...> [words]
               finger <1-10> (emulator fingerprint touch and lift) | reboot | pull </sdcard/...|/data/local/tmp/...>
               logcat-size <64K..256M> (logcat -G) | clear-outputs (removes /sdcard/googletest/test_outputfiles)
  clean <project>                           delete build dirs of a project (and the stopped box's /tmp)
  remove <project> | _out [<job-id>] | _in  delete from your workspace here: a pushed project with its builds
                                            (refused while it builds), results of your finished jobs, uploads
  box stop                                  stop your sandbox + warm Gradle daemon (frees RAM); answers once it exited
  sdk list [filter] | sdk install <platforms/android-N | build-tools/X.Y.Z | ndk/X | cmake/X>
                                            (list: under "Installed packages:" and "Available packages:")
                                            (a build that lacks a platform or build-tools package gets it installed
                                            here and runs once more, unless this host's user turned that off)
  update                                    take what is pushed to the branch this host's clone tracks (git
                                            fetch, merge --ff-only; lna-server restarts when it changed); only
                                            where this host's user set LNA_REMOTE_UPDATE=on; refused while a job
                                            runs (lna-client.sh update: this CLIENT's clone, then this host)
every job's results: workspace _out/<job-id>/   (lna-client.sh pull _out/<job-id> <dir>)"""


PROJECT = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")      # lna-ssh-gate's project names


def tree_mb(d):
    n = 0
    for root, _, files in os.walk(d):          # never follows a symlink
        for f in files:
            try:
                n += os.lstat(os.path.join(root, f)).st_size
            except OSError:
                pass
    return n / 1e6


def drop(p):
    """Delete one entry of the peer's workspace: a symlink itself (never what it points at), a file, a tree."""
    if p.is_symlink() or not p.is_dir():
        p.unlink(missing_ok=True)
    else:
        shutil.rmtree(p)


def remove(a):
    """remove <project> | _out [<job-id>] | _in: delete from the peer's own workspace on this host."""
    usage = "usage: remove <project> | _out [<job-id>] | _in"
    what = a[0]
    if len(a) > (2 if what == "_out" else 1):
        raise jobio.Refuse(usage)
    if what in ("_out", "_in") and (settings.WS / what).is_symlink():
        # a build in the box can write the workspace: never delete through a link it made
        raise jobio.Refuse(f"your workspace's {what} is a symlink on {settings.HOST}; nothing removed")
    if what == "_out":
        keep = jobs.running_ids(settings.PEER)
        out = settings.WS / "_out"
        if len(a) == 2:
            d = jobs.job_for_me(a[1])
            if d["id"] in keep:
                raise jobio.Refuse(f"job {d['id']} is running; cancel it or let it end first")
            targets = [out / d["id"]] if (out / d["id"]).exists() or (out / d["id"]).is_symlink() else []
        else:
            targets = [p for p in out.glob("*") if p.name not in keep] if out.is_dir() else []
        mb = sum(tree_mb(p) for p in targets if p.is_dir() and not p.is_symlink())
        for p in targets:
            drop(p)
        jobio.say(f"removed {len(targets)} result folder(s) from _out/ ({mb:.0f} MB)"
                  + (f"; kept those of your running jobs: {' '.join(sorted(keep))}" if keep and len(a) == 1 else ""))
        return
    if what == "_in":
        d = settings.WS / "_in"
        targets = list(d.glob("*")) if d.is_dir() and not d.is_symlink() else []
        mb = sum(tree_mb(p) for p in targets if p.is_dir() and not p.is_symlink()) + \
            sum(p.lstat().st_size for p in targets if not p.is_dir() or p.is_symlink()) / 1e6
        for p in targets:
            drop(p)
        jobio.say(f"removed {len(targets)} upload(s) from _in/ ({mb:.0f} MB)")
        return
    if not PROJECT.match(what):
        raise jobio.Refuse(usage)
    d = settings.WS / what
    if d.is_symlink():
        d.unlink()
        jobio.say(f"removed the link {what} from your workspace on {settings.HOST}")
        return
    if not d.is_dir():
        raise jobio.Refuse(f"no project '{what}' in your workspace on {settings.HOST} (projects lists them)")
    with locks.Lock(f"proj@{settings.PEER}@{what}", wait_s=0):   # refused while one of your jobs builds in it
        mb = tree_mb(d)
        shutil.rmtree(d)
    (settings.PUSHED / what).unlink(missing_ok=True)
    jobio.say(f"removed project {what} from your workspace on {settings.HOST} ({mb:.0f} MB)")


def git_commit():
    """The commit this checkout runs, for a peer to compare with its own `git log -1`."""
    try:
        r = subprocess.run(["git", "-C", str(settings.HERE), "describe", "--always", "--dirty", "--abbrev=7"],
                           capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return "unknown (no git)"
    return r.stdout.strip() if r.returncode == 0 and r.stdout.strip() else "unknown (not a git checkout)"


def main(w):
    if not w:
        raise jobio.Refuse("no job given. " + HELP)
    j, a = w[0], w[1:]
    if j == "ping":
        jobio.say(f"PONG {settings.HOST} {time.strftime('%Y-%m-%dT%H:%M:%S%z')} peer={settings.PEER}")
    elif j == "help":
        jobio.say(HELP)
        jobio.say(f"lna-job md5 {settings.code_md5()}")
        jobio.say(f"lna-server commit {git_commit()}")
    elif j == "status":
        overview.status()
    elif j == "projects":
        for p in sorted(settings.WS.iterdir()):
            if (p / "gradlew").exists():
                stamp = settings.PUSHED / p.name
                jobio.say(f"{p.name}  (pushed {time.strftime('%Y-%m-%d %H:%M', time.localtime(stamp.stat().st_mtime))})"
                    if stamp.is_file() else f"{p.name}  (push time unknown: not pushed since the server dated pushes)")
    elif j == "gradle" and len(a) >= 2:
        return 0 if gradle.do_gradle(a[0], a[1:]) == 0 else 1
    elif j == "test" and len(a) >= 2:
        jobio.project_dir(a[0])
        serial = emu.emu_start(a[1])
        if anr := emu.close_anr(serial):                  # a dialog over the screen fails screen tests (L-15)
            jobio.say(anr)
        words = a[2:]
        replace = "install=replace" in words                     # lna's word, never Gradle's (L-18)
        words = [w for w in words if w != "install=replace"]
        if not any(not w.startswith("env=") for w in words):     # env= words alone keep the default task
            words = [*words, "connectedDebugAndroidTest"]
        rc = gradle.do_gradle(a[0], words, serial=serial, kind="test", replace=replace)
        emu.emu_touch(a[1])
        return 0 if rc == 0 else 1
    elif j == "avd" and a[:1] == ["list"]:
        jobio.say(f"emulator {emu.emulator_version()}")
        for n in emu.avd_names():
            d = emu.emu_state(n)
            img = emu.avd_image(n)
            jobio.say(f"{n}  " + (f"running {d['serial']} peer={d['peer']} gpu={d.get('gpu', emu.GPU_MODES[0])}"
                            + (f" changing (avd {d['change']})" if d.get("change") else "") if d else "stopped")
                + (f"  image {img}" if img else "") + f"  {avds.avd_summary(n)}"
                + (f"  made by {avds.created_by(n)} (avd create)" if n in avds.created_avds() else "")
                + ("  wipe allowed" if avds.wipe_allowed(n) else "")
                + ("  uninstall allowed" if n in avds.change_list("uninstall") else ""))
        jobio.say(avds.avd_create_line())
    elif j == "avd" and len(a) in (2, 3) and a[0] == "start":
        gpu = None
        if len(a) == 3:
            k, _, gpu = a[2].partition("=")
            if k != "gpu" or gpu not in emu.GPU_MODES:
                raise jobio.Refuse(f"usage: avd start <avd> [gpu={'|'.join(emu.GPU_MODES)}]")
        emu.emu_start(a[1], gpu=gpu)
    elif j == "avd" and len(a) in (2, 3) and a[0] == "log":
        emu.check_avd(a[1])
        d = emu.emu_state(a[1])
        if d and d["peer"] != settings.PEER and settings.PEER != "local":
            raise jobio.Refuse(f"avd {a[1]} is running for {d['peer']}")
        n = int(a[2]) if len(a) == 3 and devices.INT.match(a[2]) else 200
        f = settings.LOGS / f"emu-{a[1]}.log"
        jobio.say("\n".join(f.read_text(errors="replace").splitlines()[-n:]) if f.exists() else "(no emulator log)")
    elif j == "avd" and len(a) == 2 and a[0] == "wipe":
        avds.avd_wipe(a[1])
    elif j == "avd" and len(a) == 3 and a[0] == "uninstall":
        avds.avd_uninstall(a[1], a[2])
    elif j == "avd" and len(a) in (1, 2) and a[0] == "images":
        avds.avd_images(a[1] if len(a) == 2 and settings.WORD.match(a[1].replace("/", "-")) else "")
    elif j == "avd" and 3 <= len(a) <= 11 and a[0] == "create":
        avds.avd_create(a[1], a[2], a[3:])
    elif j == "avd" and len(a) == 2 and a[0] == "delete":
        avds.avd_delete(a[1])
    elif j == "avd" and len(a) == 2 and a[0] == "stop":
        emu.check_avd(a[1])
        jobio.say(f"stopped {a[1]}" if emu.emu_stop(a[1], why=f"avd stop by {emu.who_stops()}") else f"{a[1]} was not running")
    elif j == "device" and len(a) >= 2:
        return devices.device(a[0], a[1], a[2:]) or 0
    elif j == "jobs":
        jobs.jobs_list()
    elif j == "log" and a:
        d = jobs.job_for_me(a[0])
        n = int(a[1]) if len(a) > 1 and devices.INT.match(a[1]) else 200
        f = settings.LOGS / f"{d['id']}.log"
        jobio.say("\n".join(f.read_text(errors="replace").splitlines()[-n:]) if f.exists() else "(no log)")
    elif j == "cancel" and len(a) == 1:
        d = jobs.job_for_me(a[0])
        if d["status"] != "running":
            raise jobio.Refuse(f"job is {d['status']}")
        os.kill(d["pid"], signal.SIGTERM)
        jobio.say(f"cancel sent to {d['id']}")
    elif j == "clean" and len(a) == 1:
        proj = jobio.project_dir(a[0])
        n = 0
        for b in list(proj.glob("**/build")) + list(proj.glob("**/.gradle")) + list(proj.glob("**/.kotlin")):
            if b.is_dir() and not b.is_symlink():
                shutil.rmtree(b, ignore_errors=True)
                n += 1
        jobio.say(f"removed {n} build dirs in {a[0]}")
        if box.box_alive():
            jobio.say(f"kept the box's /tmp ({settings.BOX_TMP}): your box is running; 'box stop' first to clear it too")
        elif settings.BOX_TMP.is_dir() and not settings.BOX_TMP.is_symlink():
            shutil.rmtree(settings.BOX_TMP, ignore_errors=True)
            jobio.say(f"cleared the box's /tmp ({settings.BOX_TMP}), shared by all your projects")
    elif j == "sdk" and a[:1] == ["list"]:
        avds.need_cmdline_tools("sdk list")
        jobio.say(sdk.sdk_list(a[1] if len(a) > 1 and settings.WORD.match(a[1]) else ""))
    elif j == "remove" and a:
        remove(a)
    elif j == "update":
        return update.update(a)
    elif j == "sdk" and len(a) == 2 and a[0] == "install":
        if not sdk.SDK_PKG.match(a[1]):
            raise jobio.Refuse("sdk install allows platforms/android-N, build-tools/X.Y.Z, ndk/X, cmake/X "
                         "(system images: avd create downloads the one it needs)")
        avds.need_cmdline_tools("sdk install")
        ok = sdk.sdk_install(a[1])
        jobio.say(f"RESULT sdk install {a[1]} {'pass' if ok else 'fail'}")
        return 0 if ok else 1
    elif j == "box" and a == ["stop"]:
        r = box.box_stop()
        jobio.say("box stopped (Gradle daemons ended)" if r else "box was not running" if r is False else
            f"box stop sent; the box is still exiting after {box.BOX_EXIT_WAIT_S}s (see status)")
    elif j == "reap" and settings.PEER in ("_system", "local"):
        jobs.reap()
    else:
        raise jobio.Refuse(f"unknown or incomplete job '{' '.join(w)[:80]}'. Try: help")
    return 0


def run(argv):
    """lna-job <words...>: run one job, report how it ended (exit 0 pass, 1 fail, 2 refused, 130 cancelled)."""
    try:
        rc = main(argv) or 0
    except jobio.Refuse as e:
        jobio.say(f"REFUSE {e}")
        if jobio.JOB_ID:
            jobio.job_end("aborted", f"refused: {e}")
        if not getattr(e, "quiet", False):     # a setting that is off is no error to look into
            settings.elog("REFUSE", str(e))
        sys.exit(2)
    except KeyboardInterrupt:
        if jobio.JOB_ID:
            jobio.job_end("aborted", "cancelled")
        settings.elog("CANCEL", "cancelled (lna-client.sh cancel, a stop, or the connection ended)",
             f"job {jobio.JOB_ID}" if jobio.JOB_ID else "")
        sys.exit(130)
    except Exception as e:  # noqa: BLE001 - every crash is logged with its traceback, then reported
        settings.elog("ERROR", f"lna-job failed: {e!r}", traceback.format_exc())
        jobio.say(f"ERROR lna-job failed: {e!r}; the traceback is logged in {settings.LOGS}/errors.log on {settings.HOST}")
        if jobio.JOB_ID:
            try:
                jobio.job_end("aborted", f"error: {e!r}")
            except Exception:  # noqa: BLE001
                pass
        sys.exit(1)
    if rc:
        settings.elog("FAIL", f"exit {rc}" + (f"; job log {settings.LOGS}/{jobio.JOB_ID}.log" if jobio.JOB_ID else ""), "\n".join(jobio.SAID))
    sys.exit(rc)
