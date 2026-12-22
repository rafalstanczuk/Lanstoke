# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Settings and paths: lsk.local.conf, the peer, the SDK, the folders under ~/lsk, errors.log."""
import hashlib
import os
import re
import socket
import sys
import time
import traceback
from pathlib import Path


HOST = socket.gethostname()
HOME = Path.home()
HERE = Path(__file__).resolve().parent.parent      # server/

ERRLOG_MAX = 5 * 2**20                     # logs/errors.log moves to errors.log.1 past this size


def elog(kind, msg, detail=""):
    """One entry in logs/errors.log: every refusal, failure and crash, with the caller and the job's words,
    so the SERVER's user can find and fix it later; id=<job-id> once the request has a job record (M-12: errors
    names it to its CLIENT; the job's words hold its session's label, owner=<label>, as the CLIENT sent them). Never
    raises."""
    try:
        logs = globals().get("LOGS") or Path(os.environ.get("LSK_HOME") or HOME / "lsk") / "logs"
        f = Path(logs) / "errors.log"
        if f.exists() and f.stat().st_size > ERRLOG_MAX:
            os.replace(f, f.with_name("errors.log.1"))
        peer, who = os.environ.get("LSK_PEER", "local"), os.environ.get("LSK_WHO", "")
        jid = getattr(sys.modules.get(f"{__package__}.jobio"), "JOB_ID", None)
        # an env=NAME=value word keeps its name only (S-8): a value may be a secret
        shown_argv = [f"env={w[4:].partition('=')[0]}=…" if w.startswith("env=") else w for w in sys.argv[1:]]
        with open(f, "a") as fh:
            fh.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} lsk-job {kind} peer={peer} who={who} "
                     + (f"id={jid} " if isinstance(jid, str) and jid else "")
                     + f"job={' '.join(shown_argv)[:300]!r}: {' | '.join(str(msg).splitlines())}\n"
                     + "".join(f"    {line}\n" for line in str(detail).splitlines()[-60:]))
    except OSError:
        pass


def crashed(kind, exc, tb):
    """sys.excepthook: a crash anywhere (also while lsk-job starts) is logged with its traceback."""
    if issubclass(kind, KeyboardInterrupt):
        return sys.__excepthook__(kind, exc, tb)
    elog("ERROR", f"lsk-job crashed: {exc!r}", "".join(traceback.format_exception(kind, exc, tb)))
    sys.stderr.write(f"ERROR lsk-job crashed: {exc!r}; the traceback is logged in logs/errors.log on {HOST}\n")


sys.excepthook = crashed


def read_conf(path):
    """KEY=VALUE lines, never executed; '#' lines are ignored; a leading ~/ is this account's home.
    Keys in any case (lsk_remote_update is LSK_REMOTE_UPDATE); when one is set twice, the last line wins."""
    out = {}
    try:
        for line in Path(path).read_text().splitlines():
            k, sep, v = line.partition("=")
            k, v = k.strip(), v.strip()
            if sep and re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", k):
                out[k.upper()] = str(Path.home() / v[2:]) if v.startswith("~/") else v
    except OSError:
        pass
    return out


# Settings: <repo>/lsk.local.conf (this machine's setup, written by server/install.sh);
# LSK_HOME and ANDROID_HOME in the environment win over it.
LOCAL = read_conf(os.environ.get("LSK_CONF") or HERE.parent / "lsk.local.conf")
LSK = Path(os.environ.get("LSK_HOME") or LOCAL.get("LSK_HOME") or HOME / "lsk")


def conf():
    c = {"ANDROID_AVD_HOME": "", "LSK_MAX_EMUS": "2", "LSK_EMU_IDLE_MIN": "60",
         # avd keep <avd> for=<min> (M-11): a CLIENT holds its AVD up to this many minutes beyond the idle limit; 0: no
         # for= (avd keep alone still counts as a use)
         "LSK_EMU_KEEP_MAX_MIN": "120",
         "LSK_BOX_IDLE_MIN": "30", "LSK_GRADLE_MAX_MIN": "45", "LSK_QUEUE_MIN": "20",
         "LSK_SANDBOX": "1", "LSK_GRADLE_WORKERS": "3", "LSK_EMU_MIN_MB": "3000",
         # an emulator's memory beyond its guest's RAM (qemu, the GPU emulation, its images' page cache): an AVD is
         # counted at its RAM as the emulator gives it (avds.avd_ram) + this, at least LSK_EMU_MIN_MB (L-33)
         "LSK_EMU_OVERHEAD_MB": "2048",
         # CPUs counted for each running AVD and each build beside one; another AVD, or a build beside an AVD, starts
         # only while they and the load leave as many free (overview.cpu_room, L-29); 0: not counted
         "LSK_CPUS_PER_AVD": "2",
         # avd start answers booted once the host's 1-min load is below its CPUs and the launcher has the focus, or
         # says why not after this many seconds and goes on (emu.settle, L-31); 0: no wait
         "LSK_EMU_SETTLE_S": "180",
         "LSK_MAX_GRADLE": "1", "LSK_GRADLE_MIN_MB": "4000",
         "LSK_BOX_TMP_ROOT": "/tmp",
         # the JDK Gradle's launcher runs on in the box (server/install.sh saves it: JAVA_HOME's, /usr/bin/java's
         # or one in /usr/lib/jvm); empty = the one /usr/bin/java belongs to. Outside /usr and /opt the box
         # mounts that one folder read-only
         "LSK_JAVA_HOME": "",
         # AVDs a CLIENT may change for good, names comma- or blank-separated; none unless the owner lists them:
         # avd wipe (reset the data) and avd uninstall (remove an app from the stored data)
         "LSK_WIPE_AVDS": "", "LSK_UNINSTALL_AVDS": "",
         # avd create: on (default) lets a CLIENT make an AVD here (its system image is downloaded when
         # missing); off writes the order into setup-requests.txt for the owner. At most MAX such AVDs at a
         # time, and never below MIN_FREE_GB free where the SDK and the AVDs live
         "LSK_AVD_CREATE": "on", "LSK_AVD_CREATE_MAX": "4", "LSK_AVD_MIN_FREE_GB": "20",
         # a build that fails for an SDK platform or build-tools package this SDK lacks: on (default) installs
         # it here with the SDK's android tool (outside the box, under the sdk lock) and builds once more;
         # off only names the package (a CLIENT can still ask for it: sdk install)
         "LSK_SDK_AUTO_INSTALL": "on",
         # the SDK's android tool (sdk install, sdk list, avd create's image download, avd images) is stopped
         # after this many minutes in which nothing moved: no new output (a line drawn again unchanged is none), no
         # new bytes in its folders, under 64 KB written to disk by it between two measures (a measure it cannot
         # read is never quiet). A list stops after 2 minutes in which nothing moved (sdk.SDK_LIST_STALL_S; this
         # setting when it is shorter), and after 5 minutes regardless (sdk.SDK_LIST_MAX_S)
         "LSK_SDK_STALL_MIN": "5",
         # ... and an install or a download after this many minutes in all, moving or not (a backstop: a tool that
         # only redraws a spinner never stalls)
         "LSK_SDK_MAX_MIN": "120",
         # update: on lets a CLIENT bring this host's Lanstoke code up to what is pushed (git fetch, merge --ff-only
         # of the branch its clone tracks; lsk-server restarts when it changed); off (default): only this
         # host's user updates it (server/install.sh update)
         "LSK_REMOTE_UPDATE": "off",
         # network: own (default) gives each box and each AVD Lanstoke starts a network namespace of its own: only
         # public IPv4 addresses, through lsk-netd's filter (never this host's loopback, its adb server, or the
         # LAN), and each AVD its own adb server (S-1, S-3); it needs the sandbox on. shared: as before, both
         # use this host's network
         "LSK_NETWORK": "own",
         # an AVD in a network of its own: off (default) turns the guest's mobile data off after each boot, as its
         # cellular network carries no HTTPS through lsk-netd's filter and Android may drop Wi-Fi for it (L-28); on
         # leaves it (an app that tests cellular behaviour, with that limit)
         "LSK_AVD_MOBILE_DATA": "off",
         # the most, in MB, that a job's answer, a job's log, a box's log or a network log holds (S-7): past that only
         # its first part and its last part are kept, with a line that says how many bytes were dropped
         "LSK_LOG_MAX_MB": "64",
         # a job's watcher (W-1): warn (default) says once when nothing of a running job moved for LSK_WATCH_QUIET_MIN
         # minutes (no new output, CPU, disk writes, network, files) and once more when it moves again; off says
         # nothing. Either way jobs/<id>.progress keeps what moved, for state; it never stops a job
         "LSK_WATCH": "warn", "LSK_WATCH_QUIET_MIN": "10",
         # queue (M-9): off (default, S-8) shows another CLIENT's jobs in the queue answer as another CLIENT, with only
         # their times; on (this host's user's choice) names it CLIENT <name>. Never its project, words, job ids or label
         "LSK_QUEUE_NAMES": "off",
         # AVD windows (M-10, reserve emus): note (default) keeps them as announcements, shown in queue and state, and an
         # AVD start of another owner says a note: line and goes on; slot keeps a window's AVD slots for its owner while
         # it is open (another owner's start is refused, or waits in line with queue=); off takes no reservation
         "LSK_RESERVE": "note",
         # the holders tool: local Claude sessions' holders + emulators/Gradle running here
         "LSK_HOLD": str(HOME / ".claude" / "tools" / "holders" / "hold"),
         "ANDROID_HOME": str(HOME / "Android" / "Sdk")}
    # on/off in any case: LSK_REMOTE_UPDATE=ON is on
    c.update({k: (v.strip().lower() if v.strip().lower() in ("on", "off") else v) for k, v in LOCAL.items() if k in c})
    # the sandbox is off only when its owner says so (0 or off, any case): LSK_SANDBOX=on or a typo keeps it on
    c["LSK_SANDBOX"] = "0" if c["LSK_SANDBOX"].strip().lower() in ("0", "off") else "1"
    # likewise the network: shared only when written so; a typo keeps a network of their own
    c["LSK_NETWORK"] = "shared" if c["LSK_NETWORK"].strip().lower() == "shared" else "own"
    # the watcher is silent only when written so; a typo keeps it warning
    c["LSK_WATCH"] = "off" if c["LSK_WATCH"].strip().lower() == "off" else "warn"
    # the guest's mobile data stays on only when written on: a typo turns it off
    c["LSK_AVD_MOBILE_DATA"] = "on" if c["LSK_AVD_MOBILE_DATA"].strip().lower() == "on" else "off"
    # the names stay hidden unless written on: a typo shows none
    c["LSK_QUEUE_NAMES"] = "on" if c["LSK_QUEUE_NAMES"].strip().lower() == "on" else "off"
    # a window binds a slot only when written slot, and is refused only when written off: a typo keeps the default
    c["LSK_RESERVE"] = c["LSK_RESERVE"].strip().lower() if c["LSK_RESERVE"].strip().lower() in ("off", "slot") else "note"
    return c


CONF = conf()
SDK = Path(os.environ.get("ANDROID_HOME") or CONF["ANDROID_HOME"])
ADB = str(SDK / "platform-tools" / "adb")
EMULATOR = str(SDK / "emulator" / "emulator")
ANDROID_CLI = str(SDK / "cmdline-tools" / "latest" / "bin" / "android")
PEER = os.environ.get("LSK_PEER", "local")
WHO = os.environ.get("LSK_WHO", f"local:{os.environ.get('USER', '?')}")
WORD = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
# M-8: the label of the CLIENT's session that sent this request (its word owner=<label>, which dispatch.run takes out);
# '' for none. What the CLIENT says it is: it keeps honest sessions of one CLIENT apart, it is no permission (the key is)
OWNER = ""
if not re.match(r"^_?[A-Za-z0-9][A-Za-z0-9._-]{0,31}$", PEER):
    print("REFUSE bad peer name"); sys.exit(2)
# M-16: state as the SERVER user's view of every CLIENT (lsk-server.sh state and top, lsk-server's stop). Only this
# host's own user has it: lsk-server.py and lsk-ssh-gate drop the variable, so no CLIENT's request carries it; a run
# for any other peer that has it is refused
SERVER_VIEW = os.environ.get("LSK_SERVER_VIEW", "") != ""
if SERVER_VIEW and (PEER != "local" or os.environ["LSK_SERVER_VIEW"] != "1"):
    print("REFUSE LSK_SERVER_VIEW is lsk-server.sh state's, for this host's own user only"); sys.exit(2)

WS = LSK / "ws" / PEER
OUT = WS / "_out"
PUSHED = LSK / "pushed" / PEER          # <project>: when its last push ended (written by lsk-ssh-gate)
BOX = LSK / "box" / PEER
# The box's /tmp: a host dir, so builds that move their output off an encrypted
# home into /tmp (java.io.tmpdir) leave it where collect() can read it.
BOX_TMP = Path(CONF["LSK_BOX_TMP_ROOT"]) / f"lsk-box-{PEER}"
JOBS = LSK / "jobs"
EMUS = LSK / "emus"
LOCKS = LSK / "locks"
LOGS = LSK / "logs"
for d in (JOBS, EMUS, LOCKS, LOGS) + (() if PEER.startswith("_") else (WS, OUT, BOX / "home")):
    d.mkdir(parents=True, exist_ok=True)

# S-10: what Lanstoke starts outside a box (adb, avdmanager, the SDK tools, the hold tool, git, an AVD on this host's
# network) gets an environment from this list, never lsk-job's whole one: no ssh or gpg agent, session bus, display
# or X authority of the SERVER user's session reaches it. A proxy stays (the SDK tools download through it)
ENV_KEEP = ("HOME", "USER", "LOGNAME", "LANG", "LANGUAGE", "TZ", "TMPDIR", "JAVA_HOME",
            "http_proxy", "https_proxy", "no_proxy", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "all_proxy", "ALL_PROXY")
ENV_KEEP_PREFIX = ("LC_", "ANDROID_")
env_base = {k: v for k, v in os.environ.items() if k in ENV_KEEP or k.startswith(ENV_KEEP_PREFIX)}
env_base.update(ANDROID_HOME=str(SDK), ANDROID_SDK_ROOT=str(SDK),
                PATH=f"{SDK}/platform-tools:{SDK}/emulator:/usr/bin:/bin")
if CONF["ANDROID_AVD_HOME"]:
    env_base["ANDROID_AVD_HOME"] = CONF["ANDROID_AVD_HOME"]


def announcement():
    """What ping's answer and help's last line end with (ROADMAP Step 2d): ' protocol=<n> accepts=<n> features=<list>',
    this SERVER's number, the lowest number of a CLIENT's it serves and what it took on after protocol 1, from PROTOCOL
    (read now, as the gate reads it for its check); '' when that cannot be read: a CLIENT then takes this SERVER for
    Lanstoke from before the handshake, and sends it no protocol word."""
    p = read_conf(HERE.parent / "PROTOCOL")
    n, low, feats = p.get("SERVER_PROTOCOL", ""), p.get("SERVER_ACCEPTS_MIN", ""), p.get("SERVER_FEATURES", "")
    if not (re.match(r"^[0-9]{1,6}$", n) and re.match(r"^[0-9]{1,6}$", low) and re.match(r"^[a-z0-9,-]{0,200}$", feats)):
        return ""
    return f" protocol={n} accepts={low} features={feats}"


def code_md5():
    """md5 of the code that runs: lsk-job and every module of lsk_job/ (help and status print it)."""
    h = hashlib.md5()
    for f in [HERE / "lsk-job", *sorted((HERE / "lsk_job").glob("*.py"))]:
        h.update(f.name.encode())
        h.update(f.read_bytes())
    return h.hexdigest()
