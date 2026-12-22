# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""The one entry and allowlist: HELP and main() map words to jobs; run() reports the end."""
import contextlib
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import traceback

from . import (settings, avds, box, devices, emu, gradle, jobio, jobs, locks, overview, reserve, sdk, setups, tickets, update,
               watch)


# Lanstoke's own words in a gradle or test job, taken out before Gradle sees the rest (skill-coverage reads them)
GRADLE_WORDS = ("queue=no",)                    # L-22: start now or refuse, never QUEUED
TEST_WORDS = ("install=replace", "queue=no")    # L-18: an app signed with another key goes for this session
# M-8's words (a session's label: jobio.OWNER_WORD): avd stop, box stop and cancel of another label's AVD, box or job
# anyway; jobs of one label, or running
OWNER_WORDS = ("any-owner", "running", "owner=")      # (skill-coverage reads them: jobio.ANY_OWNER is the first)

HELP = """jobs on this host (plain words only):
  ping | status | help | log <job-id> [lines] | cancel <job-id> [any-owner]
  jobs [running] [owner=<label>] [kind=<kind>[,<kind>...]]
                                            your recent jobs; running: only those that run; owner=: only that label's
                                            (lsk-client.sh jobs mine: this session's), the newest 10; kind=: only
                                            those kinds (gradle test instrument orchestrate screenshot ...), each
                                            row ending in project=<name> (- for none)
  owner=<label>                             after a command's job word (lsk-client.sh adds it): your session's label,
                                            kept with its jobs, AVDs, locks and box use. avd stop, box stop and cancel
                                            of what another label of yours started are refused; any-owner: anyway.
                                            The label is what your CLIENT says it is: it keeps sessions apart, it is
                                            no permission
  state [<job-id>] [after=<cursor>]         your running and recent jobs (each running one: moving, quiet, starved or
                                            unknown, its phase, quiet time, an ETA from your past runs), AVDs, box;
                                            other CLIENTs as counts; after=: only what changed after state's cursor
  errors mine|client [<n>] [since=<hours>]  your refusals, failures and crashes logged here, newest first (n: 10, at
                                            most 30; since: 24 h, at most 720): mine, your session's (lsk-client.sh
                                            sends its label); client, all of yours. Never another CLIENT's entry, a
                                            traceback or a path under this host's home
  events <stream-id> [from=<byte>]          the rest of a command's answer after a dropped connection (lsk-client.sh
                                            does it by itself; served by lsk-server, kept 3 days)
  follow <job-id> [from=<byte>] [fid=<id>] | follow owner=<label> [from=<job-id>:<byte>]... [idle] [fid=<id>]
                                            what changes in your running job (owner=: in each of that label's builds,
                                            tests, AVD starts, SDK installs) as it changes: its phase, each tenth of
                                            its tasks, each fifth of its tests, a failed test, a stall, late, its AVD's
                                            stage, at most 18 lines a job; then its RESULT line, once its results are
                                            in _out. First FOLLOWING, then nothing while nothing changes but an empty
                                            line a minute; at most 4 at once; fid=: the follower's own id (its resume
                                            takes its place) (lsk-client.sh watch and wait use it; served by lsk-server).
                                            owner=<label> ... idle: also, once, 10 min before an idle stop of an AVD
                                            that label started: avd <avd> idle=<n>m stops-in=<n>m (avd keep <avd>);
                                            at its end, one line of such AVDs still up, the first to stop: avd <avd>
                                            runs, stops-in=<n>m[, +<k> more] (...)
  projects                                  your pushed projects, when each push ended (lsk-client.sh push <dir> <name>)
  gradle <project> [queue=no] <tasks/flags...>
                                            e.g. gradle myapp :app:assembleDebug --offline -Pkey=val --tests a.B*
                                            env=<NAME>=<value>: an environment variable for the build and its JVM
                                            tests (logged like every word: never a secret)
                                            queue=no: refused at once (busy (queue=no): why) where it would wait (QUEUED)
  test <project> <avd> [install=replace] [queue=no] [tasks/flags...]
                                            start/reuse the avd, default task connectedDebugAndroidTest (env= as for gradle);
                                            install=replace: an app on the AVD signed with another key is uninstalled for
                                            this session and the test run once more; queue=no as for gradle, checked
                                            before the AVD starts
  avd list | avd start <avd> [gpu=swiftshader_indirect|swiftshader] [setup=<name>] [queue=<min>]
  avd stop <avd> [any-owner] | avd log <avd> [lines]
                                            (list: emulator version, each AVD's system image; log: the emulator's own log)
                                            setup=<name>: start or reuse it, then run your saved setup in this job
                                            queue=<min>: no AVD slot free: wait in line up to that long (1 to this
                                            host's LSK_QUEUE_MIN), not refused at once
  queue                                     the Gradle slots and AVD slots: what runs (yours: job, label, time, ETA),
                                            what waits in line and when it may start; another CLIENT's only as
                                            another CLIENT with its times (QUEUED <job-id> pos=<n>/<of>: a job's own
                                            place)
  reserve emus <count> for=<min> [in=<min>] [note=<word>] | reserve list | reserve release r<n> [any-owner]
                                            an AVD window: <count> AVD slots for <min> (1 to 30), from now or in <min>
                                            (0 to 120), times as HH:MM on this host's clock; shown in queue (another
                                            CLIENT sees reserved 14:30-14:50 and emus=<n> alone) and, this CLIENT's,
                                            short, in state; one open window an owner label, 2 a CLIENT; a label
                                            whose window ended unused reserves again 30 min after. It ends at its end,
                                            when released, when the AVDs started in it run no more, and 5 min after
                                            its start for each slot no AVD of its owner started in. This host's
                                            LSK_RESERVE: note (an announcement: another owner's avd start says a
                                            note: line and goes on), slot (while it is open its slots are kept:
                                            another owner's avd start is refused, or waits with queue=<min>; starts
                                            already in line when it opened go first), off
  avd setup save <name> <workspace-file>    save a setup: one device action a line, as after device <avd> (install
                                            <ws.apk> [queryable] [replace], shell appops|settings|pm ..., clear <pkg>,
                                            ...), each checked as device checks it; an APK installed already is skipped
  avd wipe <avd>                            reset a stopped AVD's data for good (Device Manager's Wipe Data), boot it
                                            once to check it, stop it; only AVDs this host's user lists (avd list)
  avd uninstall <avd> <package>             remove an app from a stopped AVD's stored data for good (a writable boot,
                                            adb uninstall, stop); only AVDs this host's user lists (avd list).
                                            device <avd> uninstall <pkg>: for the running session only
  avd keep <avd> [for=<min>] [any-owner]    a use of your running AVD, as a device action: its idle stop comes
                                            LSK_EMU_IDLE_MIN from now (stops-in= in state, avd list, status, queue;
                                            follow owner= idle says it 10 min before); for=: its idle time starts that
                                            much later (at most this host's LSK_EMU_KEEP_MAX_MIN); any-owner: another
                                            label's
  avd images [filter]                       system images installed here, ones avd create would download, device
                                            profiles; disk free and whether avd create is on
  avd create <name> <system-image> [device=<profile>] [ram=MB] [heap=MB] [data=MB] [cores=N] [sdcard=MB]
             [keyboard=yes|no]              a new AVD for your tests (reuse one from avd list first: an AVD with the
                                            same image, device and settings is refused). Only where this host's user
                                            has not turned it off (LSK_AVD_CREATE), within its disk limits;
                                            else written down for that user
  avd delete <name>                         delete an AVD you made with avd create (stopped)
  device <avd> install <workspace.apk> [queryable] [replace] | uninstall|clear|stop-app <pkg> | launch <pkg>[/<act>]
               screenshot | ui-dump | logcat [n] [main|system|crash|events|radio|all] [Tag:P ...] | logcat-clear | tap x y | swipe x1 y1 x2 y2 [ms] | text <w> | key <KEYCODE>
               instrument <test-pkg>/<runner> [key=value ...] [root]   (am instrument -w -r; e.g. class=a.B#m)
               orchestrate <test-pkg>/<runner> [key=value ...] [root]  (the same through the AndroidX Test Orchestrator;
                            install its two APKs first with: install <ws.apk> queryable)
                            root: adb root for this run only (not on a Play Store image), adbd back to non-root after
               dismiss-dialogs (taps Wait on a system "isn't responding" dialog over the app, names it)
               shell <am|cmd|dumpsys|getprop|setprop|input|locksettings|pm|settings|svc|wm|...> [words]
               finger <1-10> (emulator fingerprint touch and lift) | reboot | pull </sdcard/...|/storage/emulated/0/...|/data/local/tmp/...>
               logcat-size <64K..256M> (logcat -G) | clear-outputs (removes /sdcard/googletest/test_outputfiles)
  clean <project>                           delete build dirs of a project (and the stopped box's /tmp)
  remove <project> | _out [<job-id>] | _in  delete from your workspace here: a pushed project with its builds
                                            (refused while it builds), results of your finished jobs, uploads
  box stop [any-owner]                      stop your sandbox + warm Gradle daemon (frees RAM); answers once it exited
  sdk list [filter] | sdk install <platforms/android-N | build-tools/X.Y.Z | ndk/X | cmake/X>
                                            (list: under "Installed packages:" and "Available packages:")
                                            (a build that lacks a platform or build-tools package gets it installed
                                            here and runs once more, unless this host's user turned that off)
  update                                    take what is pushed to the branch this host's clone tracks (git
                                            fetch, merge --ff-only; lsk-server restarts when it changed); only
                                            where this host's user set LSK_REMOTE_UPDATE=on; refused while a job
                                            runs (lsk-client.sh update: this CLIENT's clone, then this host)
every job's results: workspace _out/<job-id>/   (lsk-client.sh pull _out/<job-id> <dir>)"""


PROJECT = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")      # lsk-ssh-gate's project names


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
                           capture_output=True, text=True, timeout=10, env=settings.env_base)
    except (OSError, subprocess.SubprocessError):
        return "unknown (no git)"
    return r.stdout.strip() if r.returncode == 0 and r.stdout.strip() else "unknown (not a git checkout)"


def stop_booted(a, e):
    """A queue=no test (L-22) refused after it booted its AVD: that AVD is stopped again, never left running for a
    build that does not come (one the test found running is never stopped). The test gets a job record if it had none
    yet, so the boot and its stop are on record; the refusal says so."""
    if not jobio.JOB_ID:
        jobio.job_start("test", ["test", *a], avd=a[1])
    try:
        emu.emu_stop(a[1], by="_system", why=f"the queue=no test that booted it (job {jobio.JOB_ID}) was refused: {e}")
    except jobio.Refuse as e2:
        return f"{e}; avd {a[1]}, which this test booted, could not be stopped again: {e2}"
    return f"{e}; avd {a[1]}, which this test booted, was stopped again (job {jobio.JOB_ID})"


def main(w):
    if not w:
        raise jobio.Refuse("no job given. " + HELP)
    j, a = w[0], w[1:]
    if j == "ping":
        # the announcement (ROADMAP Step 2d) at the end of the line: a CLIENT from before reads only what comes first
        jobio.say(f"PONG {settings.HOST} {time.strftime('%Y-%m-%dT%H:%M:%S%z')} peer={settings.PEER}"
                  + settings.announcement())
    elif j == "help":
        jobio.say(HELP)
        jobio.say(f"lsk-job md5 {settings.code_md5()}")
        jobio.say(f"lsk-server commit {git_commit()}{settings.announcement()}")
    elif j == "status":
        overview.status()
    elif j == "projects":
        for p in sorted(settings.WS.iterdir()):
            if not p.is_symlink() and (p / "gradlew").exists():
                stamp = settings.PUSHED / p.name
                jobio.say(f"{p.name}  (pushed {time.strftime('%Y-%m-%d %H:%M', time.localtime(stamp.stat().st_mtime))})"
                    if stamp.is_file() else f"{p.name}  (push time unknown: not pushed since the server dated pushes)")
    elif j == "gradle" and len(a) >= 2 and [w for w in a[1:] if w not in GRADLE_WORDS]:
        return 0 if gradle.do_gradle(a[0], [w for w in a[1:] if w not in GRADLE_WORDS],
                                     no_queue="queue=no" in a[1:]) == 0 else 1
    elif j == "test" and len(a) >= 2:
        jobio.project_dir(a[0])
        emu.check_avd(a[1])                               # before any path is built from its name
        if any(w.startswith("queue=") and w != "queue=no" for w in a[2:]):    # M-9: a test waits in no AVD line
            raise jobio.Refuse(f"test takes no queue=<min> (only queue=no): avd start {a[1]} queue=<min> first, then test")
        devices.root_guard(a[1])                          # never beside a run with root on that AVD (D-13)
        replace, no_queue = "install=replace" in a[2:], "queue=no" in a[2:]   # Lanstoke's words, never Gradle's
        words = [w for w in a[2:] if w not in TEST_WORDS]
        with contextlib.ExitStack() as held:
            proj_lock = None
            if no_queue:
                gradle.queue_check(a[0], a[1])            # before the AVD boots: refused now, never after its boot
                # L-22: its project, held from before its AVD boots through its build, so no other job of this
                # CLIENT takes it meanwhile
                proj_lock = held.enter_context(locks.Lock(f"proj@{settings.PEER}@{a[0]}", no_queue=True))
            held.callback(locks.unreserve)
            # L-29: its AVD only with CPU room for its build too, checked under the emus lock; that room (with
            # queue=no its Gradle slot too) stays reserved while the AVD boots, until the build holds its slot
            serial = emu.emu_start(a[1], no_queue=no_queue, kind="test")
            try:
                if anr := emu.close_anr(serial):          # a dialog over the screen fails screen tests (L-15)
                    jobio.say(anr)
                if not any(not w.startswith("env=") for w in words):     # env= words alone keep the default task
                    words = [*words, "connectedDebugAndroidTest"]
                rc = gradle.do_gradle(a[0], words, serial=serial, kind="test", replace=replace, no_queue=no_queue,
                                      proj_lock=proj_lock)
            except jobio.Refuse as e:
                if no_queue and a[1] in emu.BOOTED_HERE:
                    raise jobio.Refuse(stop_booted(a, e)) from None
                raise
        emu.emu_touch(a[1])
        return 0 if rc == 0 else 1
    elif j == "avd" and a[:1] == ["list"]:
        jobio.say(f"emulator {emu.emulator_version()}")
        if emu.avd_tool_missing():
            jobio.say(emu.avd_tool_missing())
        for n in emu.avd_names():
            d = emu.emu_state(n) if settings.WORD.match(n) else None     # another name: never started by Lanstoke
            img = emu.avd_image(n)
            mine = bool(d) and jobio.sees(d.get("peer"))       # another CLIENT's run: only that it runs (S-8)
            jobio.say(f"{n}  " + ((f"running {d['serial']} peer={d['peer']} gpu={d.get('gpu', emu.GPU_MODES[0])}"
                                   + jobio.owner_field(d.get("owner"))          # M-8: yours only, as all of this
                                   + (f" changing (avd {d['change']})" if d.get("change") else
                                      "" if emu.boot_stage(d) else f" {emu.stops_in(d)}")) if mine else
                                  f"running for {jobio.shown_peer(d.get('peer'))}" if d else "stopped")
                + (f"  image {img}" if img else "") + f"  {avds.avd_summary(n)}"
                + (f"  made by {jobio.shown_peer(avds.created_by(n))} (avd create)" if n in avds.created_avds() else "")
                + ("  wipe allowed" if avds.wipe_allowed(n) else "")
                + ("  uninstall allowed" if n in avds.change_list("uninstall") else "")
                + (f"  {emu.versions_text(d['versions'])}" if mine and d.get("versions") else ""))   # L-37: as kept at boot
        jobio.say(avds.avd_create_line())
        if line := setups.list_line():
            jobio.say(line)
    elif j == "avd" and 2 <= len(a) <= 5 and a[0] == "start":
        opts, most = {}, int(settings.CONF["LSK_QUEUE_MIN"])
        for w in a[2:]:
            k, eq, v = w.partition("=")
            if not eq or k not in ("gpu", "setup", "queue") or k in opts or (k == "gpu" and v not in emu.GPU_MODES) \
                    or (k == "queue" and not (devices.INT.match(v) and 1 <= int(v) <= most)):
                raise jobio.Refuse(f"usage: avd start <avd> [gpu={'|'.join(emu.GPU_MODES)}] [setup=<name>] "
                                   f"[queue=<minutes, 1 to {most}>]")
            opts[k] = v
        steps = setups.load(opts["setup"]) if "setup" in opts else None     # refused before any boot
        devices.root_guard(a[1])
        # a job record (W-2): jobs, state and the reaper see a boot; the AVD's processes are its progress. Its ACK
        # (M-6): --detach returns there, wait <job-id> reads its RESULT
        jid = jobio.job_start("avd-start", ["avd", *a], avd=a[1])
        jobio.say(f"ACK {jid} starting avd {a[1]}")
        with watch.phase("boot", procs=lambda: watch.avd_procs(a[1]), output=False):
            serial = emu.emu_start(a[1], gpu=opts.get("gpu"), queue_s=int(opts.get("queue", 0)) * 60)
        rc = setups.run(a[1], serial, opts["setup"], steps) if steps is not None else 0
        jobio.job_end("pass" if rc == 0 else "fail", f"avd start {a[1]} as {serial}"
                      + (f" setup {opts['setup']}" if steps is not None else ""))
        return rc
    elif j == "avd" and len(a) == 4 and a[:2] == ["setup", "save"]:
        setups.save(a[2], a[3])
    elif j == "avd" and len(a) in (2, 3) and a[0] == "log":
        emu.check_avd(a[1])
        d = emu.emu_state(a[1])
        if d and not jobio.sees(d.get("peer")):
            raise jobio.Refuse(f"avd {a[1]} is running for {jobio.shown_peer(d['peer'])}")
        n = int(a[2]) if len(a) == 3 and devices.INT.match(a[2]) else 200
        f = settings.LOGS / f"emu-{a[1]}.log"
        jobio.say("\n".join(f.read_text(errors="replace").splitlines()[-n:]) if f.exists() else "(no emulator log)")
    elif j == "avd" and len(a) == 2 and a[0] == "wipe":
        emu.check_avd(a[1])
        # a job record (M-6): jobs, state and wait see it; a refusal from here on is its aborted RESULT
        jobio.job_start("avd-wipe", ["avd", *a], avd=a[1])
        with watch.phase("boot", procs=lambda: watch.avd_procs(a[1]), output=False):
            avds.avd_wipe(a[1])
        jobio.job_end("pass", f"avd wipe {a[1]}")
    elif j == "avd" and len(a) == 3 and a[0] == "uninstall":
        if not devices.PKG.match(a[2]):
            raise jobio.Refuse("usage: avd uninstall <avd> <package>")
        emu.check_avd(a[1])
        jobio.job_start("avd-uninstall", ["avd", *a], avd=a[1])                      # as avd wipe (M-6)
        with watch.phase("boot", procs=lambda: watch.avd_procs(a[1]), output=False):
            avds.avd_uninstall(a[1], a[2])
        jobio.job_end("pass", f"avd uninstall {a[1]} {a[2]}")
    elif j == "avd" and len(a) in (1, 2) and a[0] == "images":
        avds.avd_images(a[1] if len(a) == 2 and settings.WORD.match(a[1].replace("/", "-")) else "")
    elif j == "avd" and 3 <= len(a) <= 11 and a[0] == "create":
        if not settings.WORD.match(a[1]) or not avds.IMAGE.match(a[2]):
            raise jobio.Refuse(avds.create_usage())
        jobio.job_start("avd-create", ["avd", *a])                         # as avd wipe (M-6)
        avds.avd_create(a[1], a[2], a[3:])
        jobio.job_end("pass", f"avd create {a[1]} {a[2]}")
    elif j == "avd" and len(a) == 2 and a[0] == "delete":
        avds.avd_delete(a[1])
    elif j == "avd" and len(a) in (2, 3) and a[0] == "stop" and a[2:] in ([], [jobio.ANY_OWNER]):
        emu.check_avd(a[1])
        why, anyway = "avd stop", a[2:] == [jobio.ANY_OWNER]
        # M-8: an AVD a job of another label of this CLIENT runs on, or one another label started, is refused unless
        # any-owner; then the jobs it ends say so in their records, and its stop record names both labels
        users, d = jobs.others_running(avd=a[1]), emu.emu_state(a[1])
        o = jobio.other_label(d.get("owner"), d.get("peer")) if d else ""
        if users and not anyway:
            u = users[-1]
            start = u.get("start") if isinstance(u.get("start"), (int, float)) else time.time()
            raise jobio.owner_refusal(f"avd {a[1]} is in use by", u["owner"], f"job {u['id']} running, started "
                                      f"{watch.span(time.time() - start)} ago", "stop", f"avd stop {a[1]}")
        if o and not anyway:
            used = d.get("last_used") if isinstance(d.get("last_used"), (int, float)) else time.time()
            raise jobio.owner_refusal(f"avd {a[1]} was started by", o, f"idle {watch.span(time.time() - used)}"
                                      + (f", last job {d['last_job']}" if isinstance(d.get("last_job"), str) else ""),
                                      "stop", f"avd stop {a[1]}")
        if users or o:
            why = f"avd stop {jobio.ANY_OWNER}"
        stopped = emu.emu_stop(a[1], why=why)
        if stopped:
            jobs.note_any_owner(users, "avd stop")                 # the jobs on it it ended say who, once it stopped
        jobio.say(f"stopped {a[1]}" if stopped else f"{a[1]} was not running")
        if stopped and (released := reserve.avd_stopped(a[1], d)):    # M-10: an AVD started in a window ends it
            jobio.say(released)
    elif j == "avd" and len(a) >= 2 and a[0] == "keep":
        # M-11: a use of the caller's running AVD, as a device action's; for=<min>: its idle time starts that much later.
        # The name first (no word is echoed unchecked); for= takes at most 5 digits
        emu.check_avd(a[1])
        opts = {}
        for w in a[2:] if len(a) <= 4 else ["(too many words)"]:
            k, eq, v = w.partition("=")
            if w == jobio.ANY_OWNER and w not in opts:
                opts[w] = True
            elif k == "for" and eq and k not in opts and devices.INT.match(v) and int(v) > 0:
                opts[k] = int(v)
            else:
                raise jobio.Refuse(f"usage: avd keep <avd> [for=<min>] [{jobio.ANY_OWNER}]")
        most, mins = emu.keep_max(), opts.get("for")
        if mins and not most:
            raise jobio.Refuse(f"avd keep for= is off on {settings.HOST} (LSK_EMU_KEEP_MAX_MIN 0 or no number): avd keep {a[1]} "
                               f"alone keeps it {settings.CONF['LSK_EMU_IDLE_MIN']} min from now")
        if mins and mins > most:
            raise jobio.Refuse(f"avd keep for={mins}: at most for={most} on {settings.HOST} (LSK_EMU_KEEP_MAX_MIN)")
        d = emu.running_mine(a[1])
        # M-8: an AVD another label of this CLIENT started: kept only with any-owner
        if (o := jobio.other_label(d.get("owner"), d.get("peer"))) and jobio.ANY_OWNER not in opts:
            used = d.get("last_used") if isinstance(d.get("last_used"), (int, float)) else time.time()
            raise jobio.owner_refusal(f"avd {a[1]} was started by", o, f"idle {watch.span(time.time() - used)}"
                                      + (f", last job {d['last_job']}" if isinstance(d.get("last_job"), str) else ""),
                                      "keep", f"avd keep {a[1]}" + (f" for={mins}" if mins else ""))
        jobio.say(f"avd {a[1]} kept, {emu.stops_in(emu.keep(a[1], mins))}")
    elif j == "device" and len(a) >= 2:
        return devices.device(a[0], a[1], a[2:]) or 0
    elif j == "jobs":
        jobs.jobs_list(a)
    elif j == "state" and settings.SERVER_VIEW:              # M-16: lsk-server.sh state, this host's own user only
        jobs.server_view(a)
    elif j == "state" and len(a) <= 2:
        jobs.state_view(a)
    elif j == "errors":
        overview.errors_view(a)
    elif j == "queue" and not a:
        tickets.show()
    elif j == "reserve" and a[:1] == ["emus"]:                # M-10: an AVD window
        reserve.make(a[1:])
    elif j == "reserve" and a[:1] == ["list"] and len(a) == 1:
        reserve.show_list()
    elif j == "reserve" and a[:1] == ["release"]:
        reserve.release(a[1:])
    elif j == "reserve":
        raise jobio.Refuse(reserve.USAGE)
    elif j == "log" and a:
        d = jobs.job_for_me(a[0])
        n = int(a[1]) if len(a) > 1 and devices.INT.match(a[1]) else 200
        f = settings.LOGS / f"{d['id']}.log"
        jobio.say("\n".join(f.read_text(errors="replace").splitlines()[-n:]) if f.exists() else "(no log)")
    elif j == "cancel" and len(a) in (1, 2) and a[1:] in ([], [jobio.ANY_OWNER]):
        d = jobs.job_for_me(a[0])
        if d["status"] != "running":
            raise jobio.Refuse(f"job is {d['status']}")
        # M-8: a job another label of this CLIENT started is refused, unless any-owner
        if a[1:] != [jobio.ANY_OWNER] and (o := jobio.other_label(d.get("owner"), d.get("peer"))):
            start = d.get("start") if isinstance(d.get("start"), (int, float)) else time.time()
            raise jobio.owner_refusal(f"job {d['id']} was started by", o, f"running {watch.span(time.time() - start)}",
                                      "cancel", f"cancel {d['id']}")
        if not jobio.stamped(d) and (new := jobs.stamp_old_job(d)):     # a job of the version before an update
            jobio.write_record(settings.JOBS / f"{d['id']}.json", new)
            d = new
        n, why = jobio.signal_recorded(d, signal.SIGTERM)      # through a pidfd, its boot and start time checked (S-5)
        if not n:
            raise jobio.Refuse(f"job {d['id']} was not cancelled: {why}")
        if jobio.other_label(d.get("owner"), d.get("peer")):
            jobs.note_any_owner([d], "cancel")                 # any-owner, the signal delivered: the job says who
        jobio.say(f"cancel sent to {d['id']}")
    elif j == "clean" and len(a) == 1:
        proj = jobio.project_dir(a[0])
        n = 0
        for b in list(proj.glob("**/build")) + list(proj.glob("**/.gradle")) + list(proj.glob("**/.kotlin")):
            if b.is_dir() and not b.is_symlink() and jobio.remove_under(b):     # its path walked following no link
                n += 1
        jobio.say(f"removed {n} build dirs in {a[0]}")
        if box.box_alive():
            jobio.say(f"kept the box's /tmp ({settings.BOX_TMP}): your box is running; 'box stop' first to clear it too")
        elif settings.BOX_TMP.is_dir() and not settings.BOX_TMP.is_symlink():
            shutil.rmtree(settings.BOX_TMP, ignore_errors=True)
            jobio.say(f"cleared the box's /tmp ({settings.BOX_TMP}), shared by all your projects")
    elif j == "sdk" and a[:1] == ["list"]:
        avds.need_cmdline_tools("sdk list")
        txt, stalled = sdk.sdk_list(a[1] if len(a) > 1 and settings.WORD.match(a[1]) else "")
        jobio.say(txt)
        if stalled:
            jobio.say(f"RESULT sdk list fail {stalled}")
            return 1
    elif j == "remove" and a:
        remove(a)
    elif j == "update":
        return update.update(a)
    elif j == "sdk" and len(a) == 2 and a[0] == "install":
        if not sdk.SDK_PKG.match(a[1]):
            raise jobio.Refuse("sdk install allows platforms/android-N, build-tools/X.Y.Z, ndk/X, cmake/X "
                         "(system images: avd create downloads the one it needs)")
        avds.need_cmdline_tools("sdk install")
        jobio.job_start("sdk-install", ["sdk", *a])        # a job record (W-2), its RESULT line the job's
        ok, note = sdk.sdk_install(a[1])
        why, _, rest = note.partition(" ")                  # Lanstoke stopped the SDK tool: stalled or too-long
        jobio.job_end("pass" if ok else "aborted" if why in ("stalled", "too-long") else "fail",
                      f"{why}: sdk install {a[1]} {rest}" if why in ("stalled", "too-long") else
                      f"sdk install {a[1]}" + (f" {note}" if note else ""))
        return 0 if ok else 1
    elif j == "box" and a[:1] == ["stop"] and a[1:] in ([], [jobio.ANY_OWNER]):
        # M-8: refused while a job of another label of this CLIENT runs in the box, or ran within BOX_OTHER_S
        if a[1:] != [jobio.ANY_OWNER] and box.box_alive() and (refusal := jobs.box_other_owner()):
            raise refusal
        # any-owner: the builds of other labels whose commands run in the box now (jobs.in_box) say who, once it stopped
        ended = jobs.in_box(jobs.others_running(kinds=jobs.BOX_KINDS)) if a[1:] == [jobio.ANY_OWNER] else []
        r = box.box_stop()
        if r is not False:
            jobs.note_any_owner(ended, "box stop")
        jobio.say("box stopped (Gradle daemons ended)" if r else "box was not running" if r is False else
            f"box stop sent; the box is still exiting after {box.BOX_EXIT_WAIT_S}s (see status)")
    elif j == "reap" and settings.PEER in ("_system", "local"):
        jobs.reap()
    else:
        raise jobio.Refuse(f"unknown or incomplete job '{' '.join(w)[:80]}'. Try: help")
    return 0


def take_owner(w):
    """M-8: a request's second word owner=<label> (lsk-client.sh puts it right after a command's job word, only for a
    SERVER that announces owner) is the caller's session label: taken out before the job reads its words, as
    install=replace, into settings.OWNER. Not in jobs, a query, whose owner=<label> is its own word (that label's jobs)."""
    if len(w) >= 2 and w[0] != "jobs" and w[1].startswith("owner="):
        m = jobio.OWNER_WORD.match(w[1])
        if not m:
            raise jobio.Refuse(f"bad label: {w[1][:60]} (owner=<label>: 1 to 32 of A-Z a-z 0-9 . _ -)")
        settings.OWNER = m.group(1)
        return [w[0], *w[2:]]
    return w


END_RC = {"pass": 0, "fail": 1}        # a job that ended before a cancel came: its verdict's exit (else 2)


def ended_rc(what):
    """A cancel or an error after the job's record said its end (jobio.ENDED): its verdict stands. Logged; its RESULT
    said where its end was cut before it; its verdict's exit."""
    e = jobio.ENDED
    settings.elog("CANCEL" if what == "a cancel" else "ERROR", f"{what} after the job ended: its verdict stands",
                  f"job {jobio.JOB_ID}")
    if not e.get("told"):
        try:
            jobio.say(f"RESULT {jobio.JOB_ID} {e['verdict']} {e['summary']}")
        except Exception:  # noqa: BLE001 - nothing to tell it to
            pass
    return END_RC.get(e["verdict"], 2)


def run(argv):
    """lsk-job <words...>: run one job, report how it ended (exit 0 pass, 1 fail, 2 refused, 130 cancelled; a cancel
    or an error that comes after its record said its end: its verdict's)."""
    try:
        rc = main(take_owner(argv)) or 0
    except jobio.Refuse as e:
        jobio.say(f"REFUSE {e}")
        if jobio.JOB_ID:
            jobio.job_end("aborted", f"refused: {e}")
        if not getattr(e, "quiet", False):     # a setting that is off is no error to look into
            settings.elog("REFUSE", str(e))
        sys.exit(2)
    except KeyboardInterrupt:
        if jobio.JOB_ID and jobio.ENDED.get("id") == jobio.JOB_ID:   # a cancel after the job's end: its verdict stands
            sys.exit(ended_rc("a cancel"))
        if jobio.JOB_ID:
            with jobio.term_held(jobio.END_HOLD_S, act=False):     # a second cancel never cuts the record's end short
                jobio.job_end("aborted", "cancelled" + jobio.changed_note())   # what it changed for good already (M-6)
            if jobio.ENDED.get("from_record"):                     # its end was cut just after its record said it
                sys.exit(ended_rc("a cancel"))
        settings.elog("CANCEL", "cancelled (lsk-client.sh cancel, a stop, or the connection ended)",
             f"job {jobio.JOB_ID}" if jobio.JOB_ID else "")
        sys.exit(130)
    except Exception as e:  # noqa: BLE001 - every crash is logged with its traceback, then reported
        if jobio.JOB_ID and jobio.ENDED.get("id") == jobio.JOB_ID:   # after the job's end: its verdict stands
            settings.elog("ERROR", f"lsk-job failed after job {jobio.JOB_ID} ended: {e!r}", traceback.format_exc())
            sys.exit(ended_rc("an error"))
        settings.elog("ERROR", f"lsk-job failed: {e!r}", traceback.format_exc())
        jobio.say(f"ERROR lsk-job failed: {e!r}; the traceback is logged in {settings.LOGS}/errors.log on {settings.HOST}")
        if jobio.JOB_ID:
            try:
                jobio.job_end("aborted", f"error: {e!r}" + jobio.changed_note())
            except Exception:  # noqa: BLE001
                pass
            if jobio.ENDED.get("from_record"):                     # its end was cut just after its record said it
                sys.exit(ended_rc("an error"))
        sys.exit(1)
    if rc:
        settings.elog("FAIL", f"exit {rc}" + (f"; job log {settings.LOGS}/{jobio.JOB_ID}.log" if jobio.JOB_ID else ""), "\n".join(jobio.SAID))
    sys.exit(rc)
