# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""Settings and paths: lna.local.conf, the peer, the SDK, the folders under ~/lna, errors.log."""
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
    so the SERVER's user can find and fix it later. Never raises."""
    try:
        logs = globals().get("LOGS") or Path(os.environ.get("LNA_HOME") or HOME / "lna") / "logs"
        f = Path(logs) / "errors.log"
        if f.exists() and f.stat().st_size > ERRLOG_MAX:
            os.replace(f, f.with_name("errors.log.1"))
        peer, who = os.environ.get("LNA_PEER", "local"), os.environ.get("LNA_WHO", "")
        with open(f, "a") as fh:
            fh.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} lna-job {kind} peer={peer} who={who} "
                     f"job={' '.join(sys.argv[1:])[:300]!r}: {' | '.join(str(msg).splitlines())}\n"
                     + "".join(f"    {line}\n" for line in str(detail).splitlines()[-60:]))
    except OSError:
        pass


def crashed(kind, exc, tb):
    """sys.excepthook: a crash anywhere (also while lna-job starts) is logged with its traceback."""
    if issubclass(kind, KeyboardInterrupt):
        return sys.__excepthook__(kind, exc, tb)
    elog("ERROR", f"lna-job crashed: {exc!r}", "".join(traceback.format_exception(kind, exc, tb)))
    sys.stderr.write(f"ERROR lna-job crashed: {exc!r}; the traceback is logged in logs/errors.log on {HOST}\n")


sys.excepthook = crashed


def read_conf(path):
    """KEY=VALUE lines, never executed; '#' lines are ignored; a leading ~/ is this account's home.
    Keys in any case (lna_remote_update is LNA_REMOTE_UPDATE); when one is set twice, the last line wins."""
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


# Settings: <repo>/lna.local.conf (this machine's setup, written by server/install.sh);
# LNA_HOME and ANDROID_HOME in the environment win over it.
LOCAL = read_conf(os.environ.get("LNA_CONF") or HERE.parent / "lna.local.conf")
LNA = Path(os.environ.get("LNA_HOME") or LOCAL.get("LNA_HOME") or HOME / "lna")


def conf():
    c = {"ANDROID_AVD_HOME": "", "LNA_MAX_EMUS": "2", "LNA_EMU_IDLE_MIN": "60",
         "LNA_BOX_IDLE_MIN": "30", "LNA_GRADLE_MAX_MIN": "45", "LNA_QUEUE_MIN": "20",
         "LNA_SANDBOX": "1", "LNA_GRADLE_WORKERS": "3", "LNA_EMU_MIN_MB": "3000",
         "LNA_MAX_GRADLE": "1", "LNA_GRADLE_MIN_MB": "4000",
         "LNA_BOX_TMP_ROOT": "/tmp",
         # the JDK Gradle's launcher runs on in the box (server/install.sh saves it: JAVA_HOME's, /usr/bin/java's
         # or one in /usr/lib/jvm); empty = the one /usr/bin/java belongs to. Outside /usr and /opt the box
         # mounts that one folder read-only
         "LNA_JAVA_HOME": "",
         # AVDs a CLIENT may change for good, names comma- or blank-separated; none unless the owner lists them:
         # avd wipe (reset the data) and avd uninstall (remove an app from the stored data)
         "LNA_WIPE_AVDS": "", "LNA_UNINSTALL_AVDS": "",
         # avd create: on (default) lets a CLIENT make an AVD here (its system image is downloaded when
         # missing); off writes the order into setup-requests.txt for the owner. At most MAX such AVDs at a
         # time, and never below MIN_FREE_GB free where the SDK and the AVDs live
         "LNA_AVD_CREATE": "on", "LNA_AVD_CREATE_MAX": "4", "LNA_AVD_MIN_FREE_GB": "20",
         # a build that fails for an SDK platform or build-tools package this SDK lacks: on (default) installs
         # it here with the SDK's android tool (outside the box, under the sdk lock) and builds once more;
         # off only names the package (a CLIENT can still ask for it: sdk install)
         "LNA_SDK_AUTO_INSTALL": "on",
         # update: on lets a CLIENT bring this host's lna code up to what is pushed (git fetch, merge --ff-only
         # of the branch its clone tracks; lna-server restarts when it changed); off (default): only this
         # host's user updates it (server/install.sh update)
         "LNA_REMOTE_UPDATE": "off",
         # network: own (default) gives each box and each AVD lna starts a network namespace of its own: only
         # public IPv4 addresses, through lna-netd's filter (never this host's loopback, its adb server, or the
         # LAN), and each AVD its own adb server (S-1, S-3); it needs the sandbox on. shared: as before, both
         # use this host's network
         "LNA_NETWORK": "own",
         # the holders tool: local Claude sessions' holders + emulators/Gradle running here
         "LNA_HOLD": str(HOME / ".claude" / "tools" / "holders" / "hold"),
         "ANDROID_HOME": str(HOME / "Android" / "Sdk")}
    # on/off in any case: LNA_REMOTE_UPDATE=ON is on
    c.update({k: (v.strip().lower() if v.strip().lower() in ("on", "off") else v) for k, v in LOCAL.items() if k in c})
    # the sandbox is off only when its owner says so (0 or off, any case): LNA_SANDBOX=on or a typo keeps it on
    c["LNA_SANDBOX"] = "0" if c["LNA_SANDBOX"].strip().lower() in ("0", "off") else "1"
    # likewise the network: shared only when written so; a typo keeps a network of their own
    c["LNA_NETWORK"] = "shared" if c["LNA_NETWORK"].strip().lower() == "shared" else "own"
    return c


CONF = conf()
SDK = Path(os.environ.get("ANDROID_HOME") or CONF["ANDROID_HOME"])
ADB = str(SDK / "platform-tools" / "adb")
EMULATOR = str(SDK / "emulator" / "emulator")
ANDROID_CLI = str(SDK / "cmdline-tools" / "latest" / "bin" / "android")
PEER = os.environ.get("LNA_PEER", "local")
WHO = os.environ.get("LNA_WHO", f"local:{os.environ.get('USER', '?')}")
WORD = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
if not re.match(r"^_?[A-Za-z0-9][A-Za-z0-9._-]{0,31}$", PEER):
    print("REFUSE bad peer name"); sys.exit(2)

WS = LNA / "ws" / PEER
OUT = WS / "_out"
PUSHED = LNA / "pushed" / PEER          # <project>: when its last push ended (written by lna-ssh-gate)
BOX = LNA / "box" / PEER
# The box's /tmp: a host dir, so builds that move their output off an encrypted
# home into /tmp (java.io.tmpdir) leave it where collect() can read it.
BOX_TMP = Path(CONF["LNA_BOX_TMP_ROOT"]) / f"lna-box-{PEER}"
JOBS = LNA / "jobs"
EMUS = LNA / "emus"
LOCKS = LNA / "locks"
LOGS = LNA / "logs"
for d in (JOBS, EMUS, LOCKS, LOGS) + (() if PEER.startswith("_") else (WS, OUT, BOX / "home")):
    d.mkdir(parents=True, exist_ok=True)

env_base = dict(os.environ)
env_base.update(ANDROID_HOME=str(SDK), ANDROID_SDK_ROOT=str(SDK),
                PATH=f"{SDK}/platform-tools:{SDK}/emulator:/usr/bin:/bin")
if CONF["ANDROID_AVD_HOME"]:
    env_base["ANDROID_AVD_HOME"] = CONF["ANDROID_AVD_HOME"]


def code_md5():
    """md5 of the code that runs: lna-job and every module of lna_job/ (help and status print it)."""
    h = hashlib.md5()
    for f in [HERE / "lna-job", *sorted((HERE / "lna_job").glob("*.py"))]:
        h.update(f.name.encode())
        h.update(f.read_bytes())
    return h.hexdigest()
