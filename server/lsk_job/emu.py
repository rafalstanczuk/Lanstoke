# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Emulators: the AVDs here, their state, start and stop (cold, -read-only), the peer's own."""
import glob
import os
import re
import secrets
import shutil
import signal
import socket
import stat
import subprocess
import time
from pathlib import Path

from . import settings, avds, box, host, jobio, locks, overview, reach, reserve, tickets


# ----------------------------------------------------------------- emulators
def avd_tool_missing():
    """'' when the SDK's AVD tool (its emulator binary) can run here; else the line that says it is missing, as status,
    avd list and a job naming an AVD say it (no AVD can be listed or started without it)."""
    if os.access(settings.EMULATOR, os.X_OK):
        return ""
    return (f"the SDK's AVD tool is missing: no emulator binary at {settings.EMULATOR}; no AVD can be listed or "
            f"started until {settings.HOST}'s user installs the SDK's emulator package")


def avd_names():
    """The AVDs the SDK's AVD tool lists; none when it is missing (avd_tool_missing says so) or cannot run."""
    if avd_tool_missing():
        return []
    try:
        r = jobio.run([settings.EMULATOR, "-list-avds"])
    except OSError:              # gone between the look and the run, or not runnable after all
        return []
    return [l.strip() for l in r.stdout.splitlines() if l.strip() and not l.startswith("INFO")]


def stamp_old(avd, d):
    """A state written before S-5 (a pid, no boot or start time) with its stamp, when /proc shows that pid is that AVD's
    emulator (its command line holds -avd <avd>: the emulator, or the lsk-netd it runs under) and that it started no
    later than the state was written (one second for /proc's rounding); else None: the pid is another process's."""
    pid = d.get("pid")
    if not isinstance(pid, int) or pid <= 0 or not isinstance(d.get("started"), (int, float)):
        return None
    st = jobio.proc_stat(pid)
    try:
        args = Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0")
    except OSError:
        return None
    if not st or st[0] == "Z" or jobio.proc_stat(pid) != st \
            or not any(a == b"-avd" and b == avd.encode() for a, b in zip(args, args[1:])):
        return None
    t = jobio.started_at(st[3])
    if t is None or t > d["started"] + 1:
        return None
    return {**d, "boot_id": jobio.boot_id(), "ticks": st[3]}


def state_file(avd):
    """emus/<avd>.json, an AVD's state while Lanstoke runs it; a name outside the AVD-name rule is refused."""
    return settings.EMUS / f"{jobio.avd_word(avd)}.json"


def lsk_avd_names():
    """The AVDs emus/ holds a state for (running, or gone and not yet seen gone): a file whose name keeps to the
    AVD-name rule only, so a stray file there never stops status, avd list or the reaper."""
    return sorted(f.stem for f in settings.EMUS.glob("*.json") if settings.WORD.match(f.stem))


def emu_state(avd):
    """The state of an AVD Lanstoke runs, or None. A state whose process is gone (by its boot and start time, S-5:
    one from before the host last started too) is removed here, and why it ended is written. One written before S-5
    gets its stamp here while its emulator runs (stamp_old); else its pid is another process's: gone."""
    f = state_file(avd)
    d = jobio.read_record(f)                  # a broken record is moved aside and logged once (S-9)
    if d is None:
        return None
    if not jobio.stamped(d) and (new := stamp_old(avd, d)):
        emu_save(avd, new)
        d = new
    if jobio.stamped(d) and jobio.rec_alive(d):
        return d
    try:
        f.unlink()
    except FileNotFoundError:
        return None                 # another job saw it go first, and wrote why
    last = last_stop(avd)
    if not last or last.get("time", 0) < d.get("started", 0):     # no stop from Lanstoke: it ended by itself
        why = ("it ran when this host last started: the host started again since" if jobio.stamped(d)
               and d.get("boot_id") != jobio.boot_id() else exited_why(avd, d))
        note_stop(avd, d, why)
        settings.elog("AVD", f"avd {avd} ({d.get('serial')}, {d.get('peer')}) {why}")
    if d.get("adb"):
        clear_run_dir(avd)          # its namespace is gone: lsk-emud's folder (read-only) with it
    return None


# ----------------------------------------------------------------- why an AVD stopped (L-19)
def stops_dir():
    """emus/stopped/<avd>.json: why each AVD last stopped. A folder of its own: emus/*.json are running AVDs."""
    d = settings.EMUS / "stopped"
    d.mkdir(mode=0o700, exist_ok=True)
    return d


def note_stop(avd, d, why, by=None, by_owner=""):
    """Write why an AVD of Lanstoke stops, before it goes (tmp + rename); a later refusal for it quotes this (stop_text).
    by: who stopped it (a peer: a CLIENT, local, _system for Lanstoke), kept apart from why so that the text can be
    made for each caller (S-8); none when it ended by itself. M-8: by_owner, the label of the session that stopped it,
    and owner, the label of the one that started it (from its state), where they had one."""
    jobio.avd_word(avd)
    jobio.write_record(stops_dir() / f"{avd}.json", {"avd": avd, "serial": d.get("serial"), "peer": d.get("peer"),
                                                     "started": d.get("started"), "time": time.time(), "why": why,
                                                     **({"by": by} if by else {}),
                                                     **({"by_owner": by_owner} if by_owner else {}),
                                                     **({"owner": d["owner"]} if d.get("owner") else {})})


def last_stop(avd=None, serial=None):
    """The newest stop record of an AVD, or of whichever AVD last ran as a serial; None (an AVD name outside the
    AVD-name rule has none)."""
    if avd and not settings.WORD.match(avd):
        return None
    recs = []
    for f in ([stops_dir() / f"{avd}.json"] if avd else stops_dir().glob("*.json")):
        r = jobio.read_record(f)                      # a broken one (valid JSON, not an object too): skipped (S-9)
        if r is None:
            continue
        if avd or r.get("serial") == serial:
            recs.append(r)
    return max(recs, key=lambda r: r.get("time", 0), default=None)


def stopper(by, by_owner=""):
    """Who stopped an AVD, as this caller may see it (S-8): a CLIENT of its own with its session's label (M-8)."""
    return ({"_system": "Lanstoke", "local": f"{settings.HOST}'s user"}.get(by)
            or (f"CLIENT {by}{jobio.owner_field(by_owner)}" if jobio.sees(by) else "another CLIENT"))


def stop_text(r):
    """'avd <avd> stopped at <time> by <who>: <why>' for a refusal, as this caller may see it (S-8): of a run that was
    another CLIENT's only that it stopped and when, never the AVD, who stopped it or why (its errors are its own).
    M-8: '(started by owner=<label>)' after the AVD when another session started it than the one that stopped it."""
    when = time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(r.get("time", 0)))
    if not jobio.sees(r.get("peer")):
        return f"its last run, {jobio.shown_peer(r.get('peer'))}'s, stopped at {when}"
    o = r.get("owner") if isinstance(r.get("owner"), str) else ""
    started = f" (started by{jobio.owner_field(o)})" if o and o != r.get("by_owner") else ""
    return f"avd {r['avd']}{started} stopped at {when}" \
        + (f" by {stopper(r['by'], r.get('by_owner'))}" if r.get("by") else "") + f": {r['why']}"


EXIT_LINE = re.compile(r"lsk-emud: the emulator exited (-?[0-9]+)")


def exited_why(avd, d):
    """Why an emulator Lanstoke started ended with no stop from Lanstoke: its exit code (lsk-emud's line, for an AVD of its
    own network) and its last ERROR and FATAL lines since this start."""
    # this start's part (a state from before: the tail), also when the log was moved to .1 meanwhile
    text = jobio.log_since(settings.LOGS / f"emu-{jobio.avd_word(avd)}.log", d.get("log_from"), d.get("log_ino"))
    code = EXIT_LINE.findall(text)
    errs = []
    for line in text.splitlines():
        m = re.match(r"^\s*(?:ERROR|FATAL)\s*\|\s*(.+)$", line)
        if m and m.group(1).strip() not in errs:
            errs.append(m.group(1).strip())
    return ("the emulator exited without a stop from Lanstoke (no avd stop, idle stop or refusal)"
            + (f", exit code {code[-1]}" if code else ", exit code not known")
            + (f"; its last errors: {'; '.join(errs[-3:])[-300:]}" if errs else "")
            + f"; its log: avd log {avd}")


def port_busy(port):
    """True when something on this host already listens on 127.0.0.1:<port>."""
    with socket.socket() as s:
        s.settimeout(0.3)
        return s.connect_ex(("127.0.0.1", port)) == 0


def emu_save(avd, d):
    jobio.write_record(state_file(avd), d)         # whole: a reader never sees half of it (S-9)


def emu_touch(avd):
    d = emu_state(avd)
    if d and not d.get("stage"):             # a boot's job is its record's only writer until it ends (M-6); a stage
        d["last_used"] = time.time()         # whose job ended goes only when a job takes that boot over (take_over)
        if jobio.JOB_ID:
            d["last_job"] = jobio.JOB_ID          # M-8: an owner refusal names it
        emu_save(avd, d)


# ----------------------------------------------------------------- a boot's stages (M-6)
# What a boot waits for, as start_once sees it at each look: launched (adb lists no such device yet), adb-offline,
# adb-unauthorized (refused at AUTH_WAIT_S), adb-device (adb has it; its boot property not read), booting (Android
# starts: sys.boot_completed not 1), settling (booted: the launcher, the guest's network, a dialog; L-31, L-28, L-15).
# The stage goes into the AVD's state record at each change (state shows it), and a line is said the first time a
# boot reaches a stage, so at most one a stage (launched has none: the starting line says it).
STAGES = ("launched", "adb-offline", "adb-unauthorized", "adb-device", "booting", "settling")
BOOT_LIMIT_S = 600          # a boot that has not booted by then is stopped and refused
WAIT_MARGIN_S = 120         # a job waiting for another job's boot: its limit and settling, and this much more


class NoSlot(jobio.Refuse):
    """No AVD slot now: LSK_MAX_EMUS reached, no CPU room or memory for another AVD, or AVD starts waiting in line
    before this one: what avd start queue=<min> waits for (M-9), refused at once otherwise."""


class BootElsewhere(jobio.Refuse):
    """start_once found the AVD booting under another job of this CLIENT: emu_start waits for that boot outside the
    emus lock (a refusal where nothing catches it)."""

    def __init__(self, avd, d):
        super().__init__(f"avd {avd} is booting under another job of yours: try again once it runs")
        self.d = d


def boot_elsewhere(d):
    """The stage of a boot another lsk-job runs on this AVD now (M-6), or None."""
    s = boot_stage(d)
    return s if s and s["by"].get("pid") != os.getpid() else None


def wait_boot(avd, d):
    """Another job of this CLIENT boots avd (M-6): a test, a device job or another avd start waits for that boot
    (within its own limit and settling, plus WAIT_MARGIN_S) after one stage line, and gets the AVD's state once it
    booted; a boot that ends otherwise refuses with how it ended (the AVD's last stop). None when the boot's job ended
    before its boot did: the caller takes that boot over (take_over), as a job that comes only then does."""
    s = boot_elsewhere(d) or {}
    started = d.get("started") if isinstance(d.get("started"), (int, float)) else time.time()
    jobio.say(f"avd {avd} stage={s.get('name', '?')} t={time.time() - started:.0f}s: another job of yours boots it"
              + (f" ({s['job']})" if isinstance(s.get("job"), str) else "") + "; waiting for that boot")
    limit = started + BOOT_LIMIT_S + int(settings.CONF["LSK_EMU_SETTLE_S"]) + WAIT_MARGIN_S
    while time.time() < limit:
        time.sleep(1)
        now = emu_state(avd)
        if not now or now.get("pid") != d.get("pid") or now.get("started") != d.get("started"):
            last = last_stop(avd)
            raise jobio.Refuse(f"avd {avd}: the boot this job waited for ended without it running"
                               + (f"; {stop_text(last)}" if last and last.get("time", 0) >= started else ""))
        if not boot_elsewhere(now):
            return None if orphan_stage(now) else now
    raise jobio.Refuse(f"avd {avd}: the boot this job waited for did not end within its own limit "
                       f"({BOOT_LIMIT_S + int(settings.CONF['LSK_EMU_SETTLE_S'])} s and {WAIT_MARGIN_S} s more)")


def boot_stage(d):
    """The boot stage of an AVD's state d ({"name", "since", "refuse_at"}), while the lsk-job that boots it runs; None
    once its boot ended, or its job did (a stage that job left: no boot to wait for)."""
    s = d.get("stage")
    if not isinstance(s, dict) or s.get("name") not in STAGES or not isinstance(s.get("by"), dict):
        return None
    return s if jobio.stamped(s["by"]) and jobio.rec_alive(s["by"]) else None


def orphan_stage(d):
    """The stage a boot's lsk-job left when it ended before its boot did (killed): a boot no one finishes, or None."""
    s = d.get("stage")
    return s if isinstance(s, dict) and not boot_stage(d) else None


class TakeOver(Exception):
    """start_once found its AVD's boot left by a job that ended first, and made it this job's (adopt): emu_start
    finishes it (take_over) outside the emus lock."""

    def __init__(self, d):
        super().__init__("a boot to take over")
        self.d = d


def adopt(avd, d):
    """Under the emus lock: d's boot, whose job ended before it did, becomes this job's (its stage stamped with this
    process), so another job that finds it now waits for this one (boot_elsewhere). d, as saved."""
    s = d["stage"]
    d["stage"] = {**s, "by": jobio.proc_stamp(os.getpid()), "job": jobio.JOB_ID,
                  "taken": s.get("job") if isinstance(s.get("job"), str) else None}
    emu_save(avd, d)
    return d


def adopt_boot(avd):
    """adopt() under the emus lock, for a job that finds the boot outside it (my_emu): None when it is gone, booted,
    or another job took it over first."""
    with locks.Lock("emus", wait_s=60):
        d = emu_state(avd)
        if d and not d.get("change") and (d.get("peer") == settings.PEER or settings.PEER == "local") and orphan_stage(d):
            return adopt(avd, d)
    return None


def take_over(avd, d):
    """Finish a boot whose job ended before it did (M-6; before, the next job used the guest as it was, booting or not
    settled): watched as a boot of this job's own, within BOOT_LIMIT_S of its launch, then settled, its stage taken
    out; refused, the AVD stopped, if it never boots (one left longer than that is looked at once). Its serial."""
    s = d["stage"]
    started = d.get("started") if isinstance(d.get("started"), (int, float)) else time.time()
    name = s.get("name") if s.get("name") in STAGES else "launched"
    refuse_at = s.get("refuse_at") if isinstance(s.get("refuse_at"), (int, float)) else None
    jobio.say(f"avd {avd} stage={name} t={time.time() - started:.0f}s: the job that booted it"
              + (f" ({s['taken']})" if isinstance(s.get("taken"), str) else "")
              + " ended before its boot did; this job takes that boot over")
    # its stage is said again at the first look (a brief answer keeps that line, not this one, for a boot then refused)
    serial = boot(avd, d["serial"], Stages(avd, d.get("pid"), started), started,
                  lambda: None if pid_alive(d) else "code unknown", d.get("change"), d.get("net") == "own",
                  d.get("log_from"), d.get("log_ino"),
                  unauth_since=refuse_at - AUTH_WAIT_S if name == "adb-unauthorized" and refuse_at else None)
    emu_touch(avd)
    return serial


class Stages:
    """A boot's stages (M-6): enter() writes each change into the AVD's state record (its own run, by pid: one
    started again meanwhile is left alone) and says a stage's line once, again only when its refuse-at moved
    (unauthorized, offline, unauthorized again: a new 2 min), at most AGAIN_MAX times a boot (a guest that flaps
    between the two would say one every few seconds); end() takes the stage out."""
    AGAIN_MAX = 2

    def __init__(self, avd, pid, t0):
        self.avd, self.pid, self.t0, self.cur, self.refuse_at, self.said = avd, pid, t0, "launched", None, {}
        self.again = 0

    def enter(self, name, refuse_at=None):
        if name == self.cur and refuse_at == self.refuse_at:
            return
        self.cur, self.refuse_at = name, refuse_at
        self.mark({"name": name, "since": time.time(), "refuse_at": refuse_at, "by": jobio.proc_stamp(os.getpid()),
                   "job": jobio.JOB_ID})
        at = f" refuse-at={refuse_at - self.t0:.0f}s" if refuse_at else ""
        if self.said.get(name) != at and (name not in self.said or self.again < self.AGAIN_MAX):
            self.again += name in self.said
            self.said[name] = at
            jobio.say(f"avd {self.avd} stage={name} t={time.time() - self.t0:.0f}s{at}")

    def end(self):
        self.mark(None)

    def mark(self, stage):
        d = emu_state(self.avd)
        if d and d.get("pid") == self.pid:
            if stage:
                d["stage"] = stage
            else:
                d.pop("stage", None)
            emu_save(self.avd, d)


GPU_MODES = ("swiftshader_indirect", "swiftshader")    # software rendering only: no host GPU or window here


def props(path):
    """KEY=VALUE lines of a .properties or .ini file, {} when it cannot be read. A link is not followed: an AVD's
    folder is writable in its view (S-10), and a config.ini put there as a link must not show lsk-job another file."""
    out = {}
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
        with open(fd, encoding="utf-8", errors="replace") as f:
            text = f.read()
        for line in text.splitlines():
            k, sep, v = line.partition("=")
            if sep:
                out[k.strip()] = v.strip()
    except OSError:
        pass
    return out


def emulator_version():
    return props(settings.SDK / "emulator" / "source.properties").get("Pkg.Revision", "unknown")


def avd_home():
    return Path(settings.CONF["ANDROID_AVD_HOME"] or os.environ.get("ANDROID_AVD_HOME")
                or Path(os.environ.get("ANDROID_USER_HOME") or settings.HOME / ".android") / "avd")


def avd_dir(avd):
    """The AVD's folder: its .ini's path= when that is a folder, else <AVD home>/<avd>.avd. A name with a / is refused:
    the emulator lists file names, so none of its AVDs has one, and a CLIENT's name has passed check_avd."""
    if "/" in avd or "\0" in avd:
        raise jobio.Refuse("bad avd name")
    ini = props(avd_home() / f"{avd}.ini")
    return Path(ini["path"]) if ini.get("path") and Path(ini["path"]).is_dir() else avd_home() / f"{avd}.avd"


def avd_image(avd):
    """'<api>/<tag>/<abi> r<revision>' of the AVD's system image (its .ini, config.ini and the image's
    source.properties), or '' when they cannot be read."""
    d = avd_dir(avd)
    sysdir = props(d / "config.ini").get("image.sysdir.1", "").strip("/")
    if not sysdir or ".." in sysdir.split("/"):
        return ""
    rev = props(settings.SDK / sysdir / "source.properties").get("Pkg.Revision", "?")
    return f"{sysdir.removeprefix('system-images/')} r{rev}"


def check_avd(avd):
    if not settings.WORD.match(avd):
        raise jobio.Refuse("bad avd name")
    if avd not in avd_names():
        raise jobio.Refuse(avd_tool_missing() or f"avd '{avd}' not on {settings.HOST} (see: avd list)")


PROC = Path("/proc")


def avd_emulator_pid(avd):
    """The pid of an emulator process running <avd>, whoever started it (Android Studio, a terminal, a Flatpak, Lanstoke
    on this host's network), or ''. Read from /proc, so it holds without the holders tool. One in a PID namespace
    Lanstoke recorded for a box or an AVD of its own network is Lanstoke's (S-6): a box can name a process like an
    emulator, so it is never taken for one."""
    for p in PROC.iterdir():
        if not p.name.isdigit():
            continue
        try:
            argv = [a.decode(errors="replace") for a in (p / "cmdline").read_bytes().split(b"\0")]
        except OSError:
            continue
        if not argv or not (os.path.basename(argv[0]).startswith("qemu-system") or os.path.basename(argv[0]) == "emulator"):
            continue
        if (f"@{avd}" in argv or any(a == "-avd" and b == avd for a, b in zip(argv, argv[1:]))) \
                and not jobio.lanstoke_pidns(p.name):
            return p.name
    return ""


def ensure_emu_memory(avd=None, extra_mb=0):
    """An emulator needs what avds.avd_run_mb counts for its AVD available (its RAM as the emulator gives it, plus
    LSK_EMU_OVERHEAD_MB, at least LSK_EMU_MIN_MB), and extra_mb beside it (a test's AVD: the build first in line for
    a Gradle slot, M-9). This peer's idle box (warm Gradle + Kotlin daemons) is stopped to make room; a box that is
    building right now is left alone, and the start refused."""
    need = (avds.avd_run_mb(avd) if avd else avds.least_run_mb()) + extra_mb
    if host.mem_avail_mb() >= need:
        return
    building = settings.PEER in locks.building_peers()
    if not building and box.box_stop() is not False:   # None: still exiting; the wait below covers it
        for _ in range(15):
            time.sleep(1)
            if host.mem_avail_mb() >= need:
                break
        jobio.say(f"stopped your idle box to free memory for the emulator ({host.mem_avail_mb()} MB available now)")
    if host.mem_avail_mb() < need:
        raise NoSlot(f"low memory on {settings.HOST}: {host.mem_avail_mb()} MB available, an emulator "
                     + (f"of avd {avd} needs {avds.need_text(avd)}" if avd else f"needs {need - extra_mb} MB")
                     + (f", and the build first in line for a Gradle slot {extra_mb} MB (LSK_GRADLE_MIN_MB)"
                        if extra_mb else ""))


AUTH_WAIT_S = 120        # a device "unauthorized" this long never accepts this host's adb key


# ----------------------------------------------------------------- an AVD's network of its own (S-3)
ADB_FD, CTL_FD = 10, 11      # the listening adb.sock and ctl.sock, as lsk-netd passes them to lsk-emud (S-10)
SEAL_WAIT_S = 10


def new_run_dir(avd):
    """A run folder for one start of an AVD in a network of its own: lsk-netd's sockets net.sock and dns.sock, and the
    listening adb.sock (the AVD's own adb server) and ctl.sock (lsk-emud's console words) it passes into the view;
    then it seals the folder (0500). Read-only in the AVD's view (S-10); <dir>.tmp, writable there, holds the adb
    server's log and the view's /tmp. Its name is new at each start (<avd>@<random>.d; @ is in no AVD name): what
    knew an earlier start's folder never meets this one, still writable before lsk-netd seals it."""
    return settings.EMUS / f"{jobio.avd_word(avd)}@{secrets.token_hex(8)}.d"


def run_dirs(avd):
    """Every run folder of an AVD, with its <dir>.tmp: each start's, and <avd>.d of a version before."""
    esc = glob.escape(jobio.avd_word(avd))
    return sorted(set(settings.EMUS.glob(f"{esc}@*.d")) | set(settings.EMUS.glob(f"{esc}@*.d.tmp"))
                  | {settings.EMUS / f"{avd}.d", settings.EMUS / f"{avd}.d.tmp"})


def clear_run_dir(avd):
    """Every run folder of the AVD and its <dir>.tmp go: first moved aside (so no adb client ever finds a writable
    folder at a run folder's path, where it would start a server of its own), then made writable and removed."""
    for d in run_dirs(avd):
        if not os.path.lexists(d):
            continue
        aside = settings.EMUS / f".gone-{d.name}-{os.getpid()}-{time.time_ns()}"
        try:
            os.rename(d, aside)
        except OSError:
            aside = d
        if aside.is_symlink() or not aside.is_dir():
            aside.unlink(missing_ok=True)
            continue
        os.chmod(aside, 0o700)
        shutil.rmtree(aside, ignore_errors=True)


def own_sock(d, key):
    """An AVD's own socket (key: adb or ctl) of its state d, opened as an O_PATH descriptor, when it is still the one
    lsk-netd made at its start: its run folder a folder of this user, sealed (0500), no link; the socket no link, and
    the device and inode recorded at the start (S-10). Else None. A descriptor, so what is checked is what is used."""
    ident, path = d.get(f"{key}_id"), d.get(key)
    if not (isinstance(ident, list) and len(ident) == 2 and isinstance(path, str) and os.path.isabs(path)):
        return None
    try:
        dfd = os.open(os.path.dirname(path), os.O_PATH | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError:
        return None
    try:
        ds = os.fstat(dfd)
        if ds.st_uid != os.getuid() or stat.S_IMODE(ds.st_mode) != 0o500:
            return None
        fd = os.open(os.path.basename(path), os.O_PATH | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=dfd)
    except OSError:
        return None
    finally:
        os.close(dfd)
    s = os.fstat(fd)
    if stat.S_ISSOCK(s.st_mode) and [s.st_dev, s.st_ino] == ident:
        return fd
    os.close(fd)
    return None


def own_connect(d, key, timeout=10):
    """A connection to an AVD's own socket, through own_sock's descriptor: never a path a view could have changed. It
    keeps timeout for what follows: a caller that holds it open as a stream (the box's adb bridge) sets None."""
    fd = own_sock(d, key)
    if fd is None:
        raise OSError(f"{key}.sock is not the one Lanstoke made at the AVD's start")
    try:
        s = socket.socket(socket.AF_UNIX)
        s.settimeout(timeout)
        try:
            s.connect(f"/proc/self/fd/{fd}")
        except OSError:
            s.close()
            raise
        return s
    finally:
        os.close(fd)


def sealed_ids(rd, wait_s=SEAL_WAIT_S):
    """Once lsk-netd sealed rd with adb.sock and ctl.sock in it: their [device, inode], as the AVD's state keeps them
    (own_sock checks each use against them). None when that did not happen in wait_s."""
    t0 = time.time()
    while time.time() - t0 < wait_s:
        try:
            if stat.S_IMODE(os.lstat(rd).st_mode) == 0o500:
                ids = {}
                for key in ("adb", "ctl"):
                    s = os.lstat(rd / f"{key}.sock")
                    if not stat.S_ISSOCK(s.st_mode):
                        return None
                    ids[f"{key}_id"] = [s.st_dev, s.st_ino]
                return ids
        except OSError:
            pass
        time.sleep(0.05)
    return None


def state_of_serial(serial):
    for n in lsk_avd_names():
        d = emu_state(n)
        if d and d.get("serial") == serial:
            return d
    return None


FAIL_LINE = re.compile(r"^(?:(?:ERROR|FATAL)\s*\|\s*(.+)|(bwrap: .+)|(?:\S+ \S+ )?(lsk-emud: .+))$")


def start_failure(avd, log_from, log_ino=None):
    """Why an emulator exited while avd start waited for it, from its log since this start (log_from, log_ino:
    jobio.log_mark's): the emulator's ERROR and FATAL lines, bwrap's and lsk-emud's own (BACKLOG L-13), and for a
    cause Lanstoke knows, who fixes it and how. '' when the log says nothing."""
    text = jobio.log_since(settings.LOGS / f"emu-{jobio.avd_word(avd)}.log", log_from, log_ino, 2_000_000)
    found = []
    for line in text.splitlines():
        m = FAIL_LINE.match(line.strip())
        why = m and next(g for g in m.groups() if g)
        if why and "relays up; starting the emulator" not in why and "the emulator exited" not in why \
                and why not in found:
            found.append(why)
    out = f": {'; '.join(found)[-400:]}" if found else ""
    if m := re.search(r"unknown skin name '([^']*)'", text):
        # an AVD made in Android Studio names a skin folder (its SDK's skins/<name>); a headless AVD needs it too
        name, path = m.group(1), props(avd_dir(avd) / "config.ini").get("skin.path", "")
        ours = settings.SDK / "skins" / name
        out += (f". Its config.ini names the skin {name}" + (f" at {path}, which is not on {settings.HOST}" if path else "")
                + (f" ({ours} is: set skin.path to it in that config.ini)" if ours.is_dir() and str(ours) != path else "")
                + f". Only {settings.HOST}'s user can fix that AVD: in Android Studio's Device Manager, edit it, pick a"
                f" skin or none, save; or correct skin.path in its config.ini. Meanwhile use another AVD from avd list")
    return out


# ----------------------------------------------------------------- locks an emulator left in its AVD's folder (L-14)
PENDING = "is pending and timeout has expired"          # the emulator's FATAL when its AVD's lock looks held
LOCK_PID = re.compile(rb"^[0-9]{1,10}\0?\n?$")


class StaleLock(jobio.Refuse):
    """avd start: the emulator exited waiting for a lock in its AVD's folder (BACKLOG L-14)."""


def avd_pid_locks(avd):
    """The emulator's own lock files directly in the AVD's folder: <file>.lock holding its owner's pid (the
    emulator's filelock, e.g. hardware-qemu.ini.lock). Read without following links. [(name, pid, mtime)]."""
    try:
        dfd = os.open(avd_dir(avd), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return []
    found = []
    try:
        for name in sorted(os.listdir(dfd)):
            if not name.endswith(".lock"):
                continue
            try:
                st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
                if not stat.S_ISREG(st.st_mode) or not 0 < st.st_size <= 16:
                    continue                    # empty ones (multiinstance.lock) are flock files: nothing left in them
                fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
                try:
                    data = os.read(fd, 32)
                finally:
                    os.close(fd)
            except OSError:
                continue
            if LOCK_PID.match(data):
                found.append((name, int(data.strip(b"\0\n")), st.st_mtime))
    finally:
        os.close(dfd)
    return found


def locks_text(found):
    return ", ".join(f"{n} (pid {p}, {time.strftime('%Y-%m-%d %H:%M', time.localtime(t))})" for n, p, t in found)


def clear_stale_locks(avd, why):
    """Remove the emulator's pid locks from an AVD's folder, only while nothing runs that AVD: no Lanstoke state, no
    emulator process on this host (/proc), no local use. An emulator in a network of its own runs in a PID namespace
    of its own: a lock it could not remove (killed) holds a pid that the next start's namespace may give to another
    process, so the emulator takes the lock for held and gives up. The caller holds the emus lock. Logged in
    logs/avd-changes.log first. Returns (names removed, why nothing was removed)."""
    if emu_state(avd):
        return [], "Lanstoke runs that AVD"
    ns = jobio.read_record(jobio.PIDNS / f"avd-{avd}.json")
    if ns and jobio.stamped(ns) and jobio.rec_alive(ns):
        # an AVD of its own network: its emulator runs in that namespace, which avd_emulator_pid does not look into,
        # and one still dying after a kill holds its locks until the namespace's first process is gone
        return [], "its PID namespace still runs (an emulator in it may still hold its locks)"
    if pid := avd_emulator_pid(avd):
        return [], f"an emulator runs that AVD outside Lanstoke (pid {pid}): its lock is not stale"
    try:
        if who := locks.local_user(f"avd:{avd}"):
            return [], f"that AVD is in local use: {who}"
    except jobio.Refuse as e:
        return [], str(e)
    found = avd_pid_locks(avd)
    if not found:
        return [], "its folder holds no lock with a pid in it"
    avds.change_log(avd, f"stale emulator locks removed ({why}): {locks_text(found)}")
    removed = []
    try:
        dfd = os.open(avd_dir(avd), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return [], "its folder could not be opened"
    try:
        for name, _, _ in found:
            try:
                os.unlink(name, dir_fd=dfd)
                removed.append(name)
            except OSError:
                pass
    finally:
        os.close(dfd)
    return removed, ""


def lock_refusal(avd, msg, tried):
    """The refusal for an AVD whose emulator found its lock held: what Lanstoke saw, and who can go further."""
    left = avd_pid_locks(avd)
    return (f"{msg}. The emulator found a lock in that AVD's folder held (L-14): {tried}"
            + (f"; its lock files now: {locks_text(left)}" if left else "")
            + f". Only {settings.HOST}'s user can look further (the AVD's folder: {avd_dir(avd)}); meanwhile use another "
            f"AVD from avd list, or avd create one")


def own_ready(d):
    """An AVD's own adb server may be used: adb.sock is still the one lsk-netd made, in its sealed folder (own_sock),
    and the server answers there now. An adb client given a path that a view changed, or one with nothing behind it in
    a writable folder, would reach another socket of this host, or start a server of its own outside the namespace
    that sees every device of this host (S-10). A state from before Lanstoke recorded the sockets has no record: not
    ready, until the AVD is stopped and started again."""
    try:
        with own_connect(d, "adb", timeout=3) as s:
            s.sendall(b"000chost:version")
            return s.recv(4) == b"OKAY"
    except OSError:
        return False


_ADB_FDS = {}                # an AVD's own adb.sock, as own_sock opened and checked it: kept while lsk-job runs


def own_adb_spec(d):
    """adb's -L for one of lsk-job's adb clients on an AVD's own server: localfilesystem:/proc/self/fd/N, N own_sock's
    descriptor, which the client gets (jobio.fds_named), never the run folder's path. Given a path, a client that meets
    nothing behind it in a writable folder (a run folder before lsk-netd seals it) starts a server of its own there,
    outside any namespace, that sees every device of this host; given the descriptor of a socket nobody serves any
    more, it starts none. None when the socket is not the one recorded."""
    key = (d.get("adb"), repr(d.get("adb_id")))
    if key not in _ADB_FDS:
        fd = own_sock(d, "adb")
        if fd is None:
            return None
        _ADB_FDS[key] = fd
    return f"localfilesystem:/proc/self/fd/{_ADB_FDS[key]}"


def adb_argv(serial, *a):
    """adb for one of Lanstoke's emulators: its own adb server when it runs in a network of its own, else this
    host's (one started before LSK_NETWORK=own). Refused when no AVD of Lanstoke runs as that serial any more:
    an AVD of its own network leaves its port free on this host, where another emulator (the SERVER user's)
    may take the same serial. Refused too while its own server is not ready (see own_ready)."""
    d = state_of_serial(serial)
    if not d:
        last = last_stop(serial=serial)
        raise jobio.Refuse(f"no AVD of Lanstoke runs as {serial} (any more): "
                           + (f"{stop_text(last)}; avd start {last['avd']} again" if last and jobio.sees(last.get("peer"))
                              else stop_text(last) if last else "it stopped; avd start it again"))
    if d.get("adb"):
        if not own_ready(d) or not (spec := own_adb_spec(d)):
            raise jobio.Refuse(f"avd {d['avd']}: its own adb server is not ready, or gone (or it started before {settings.HOST} "
                               f"checked its sockets); avd stop {d['avd']}, then avd start {d['avd']}")
        return [settings.ADB, "-L", spec, "-s", serial, *a]
    return [settings.ADB, "-s", serial, *a]


def console(serial, word):
    """A console word (kill, finger touch N, finger remove): through lsk-emud's ctl.sock for an AVD in a network
    of its own (adb emu reaches the console from the client's side, which cannot get in), else adb emu.
    Returns (rc, reply)."""
    d = state_of_serial(serial)
    if not d:
        return 1, f"KO: no AVD of Lanstoke runs as {serial}"
    if d.get("ctl"):
        try:
            with own_connect(d, "ctl", timeout=30) as s:          # the one lsk-netd made, checked (S-10)
                s.sendall((word + "\n").encode())
                out = s.makefile().readline().strip()
            return (0 if out.startswith("OK") else 1), out
        except OSError as e:
            return 1, f"KO: {e}"
    r = jobio.run([settings.ADB, "-s", serial, "emu", *word.split()], timeout=20)
    return r.returncode, (r.stdout + r.stderr).strip()


def adb_state(serial):
    """The serial's state in `adb devices` (device, offline, unauthorized, ...), or '' when it is not listed
    (an AVD of its own network: also while its own adb server is not ready)."""
    d = state_of_serial(serial)
    if not d:
        return ""
    if d.get("adb"):
        if not own_ready(d) or not (spec := own_adb_spec(d)):
            return ""
        argv = [settings.ADB, "-L", spec, "devices"]
    else:
        argv = [settings.ADB, "devices"]
    try:
        r = jobio.run(argv, timeout=15)
    except subprocess.TimeoutExpired:
        return ""
    for line in r.stdout.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[0] == serial:
            return parts[1]
    return ""


BOOTED_HERE = set()        # the AVDs this job booted (start_once, once booted), never one it found running


def gradle_slot_free():
    """True while a Gradle slot is free: fewer builds hold one (running, or booked by a queue=no test whose AVD boots)
    than LSK_MAX_GRADLE (M-9: only then may the line's first build start beside a test's AVD before a build ends)."""
    return len(locks.gradle_slots()) > overview.builds_running() + len(locks.booked_slots())


def test_refusal(msg, avd):
    """A test's refusal for want of an AVD slot, CPU room or memory for its AVD: a test waits in no line of AVD
    starts, avd start <avd> queue=<min> does (M-9), so the line says that, within jobio.REFUSAL_MAX bytes with its
    REFUSE by construction: past that the AVD not named (it may be 64 characters), then msg cut (' ...'), never the
    hint."""
    for tail in (f": avd start {avd} queue=<min> first, then test", ": avd start <avd> queue=<min> first, then test"):
        if len(f"REFUSE {msg}{tail}".encode()) <= jobio.REFUSAL_MAX:
            return msg + tail
    room = jobio.REFUSAL_MAX - len("REFUSE ") - len(" ...") - len(tail.encode())
    return msg.encode()[:room].decode(errors="ignore") + " ..." + tail


def never_fits(avd):
    """Why avd can never start here, whatever stops ('' when it may fit; M-9: such a start is refused at once, never
    in line, where it would hold the first place to no end): no AVD slot at all (LSK_MAX_EMUS=0), or a memory need
    above what this host would have with every AVD, box and job of Lanstoke's stopped (what is available now and what
    they hold, overview.lanstoke_mb). Never the CPUs: a first AVD is never held back by them (overview.cpu_room)."""
    if int(settings.CONF["LSK_MAX_EMUS"]) <= 0:
        return f"{settings.HOST} runs no AVD for a CLIENT (LSK_MAX_EMUS=0)"
    most = host.mem_avail_mb() + overview.lanstoke_mb()
    if avds.avd_run_mb(avd) > most:
        return (f"avd {avd} needs {avds.need_text(avd)}, more than the {most} MB {settings.HOST} would have with every "
                f"AVD and build of Lanstoke's stopped")
    return ""


def emu_start(avd, quiet=False, gpu=None, change=None, no_queue=False, kind="avd", queue_s=0):
    """start_any; queue_s (avd start queue=<min>, M-9): where no AVD slot is free (NoSlot), this job stands in the line
    of AVD starts for up to queue_s seconds, and starts when it is the first in line and a slot is free; refused after
    queue_s. Its first try comes before the line: an AVD it runs already, or one in use by another CLIENT, is answered
    at once; one that can never fit (never_fits) is refused then, never in line. A start sent again goes to the back:
    each ticket is stamped as it comes. Without queue_s, refused at once (as before), also while starts wait in line.
    Once its turn is taken (tickets.take_turn: launched, or its AVD runs or boots under another job), its retries pass
    the line, and a slot gone meanwhile refuses it: never a wait outside the line."""
    tickets.TURN.discard("emus")                 # this start's own turn, none yet
    if not queue_s or not jobio.JOB_ID:
        return start_any(avd, quiet, gpu, change, no_queue, kind)
    try:
        return start_any(avd, quiet, gpu, change, no_queue, kind)   # one already running, or a slot free, no line
    except NoSlot as e:
        if "emus" in tickets.TURN:
            raise
        if never := never_fits(avd):
            raise jobio.Refuse(f"{e}; it never fits: {never}, so it waits in no line (queue=)") from None
        why = str(e)
    line = tickets.Line("emus", queue_s, phase=True)
    try:
        line.join()
        # M-10: the slots windows keep from it count as running (one released or ended: it tries at once); inside its
        # own window, only the starts that came before the window opened are before it
        tried, running, was_first = tickets.line_clock(), len(overview.emus_running()) + reserve.kept_slots(), True
        while True:
            pos, now_running = reserve.place(line), len(overview.emus_running()) + reserve.kept_slots()
            # the first in line tries the start (its emus lock, its look at local use) when it became the first, when
            # an AVD stopped since its last try, and every EMU_RETRY_S: never at each look at its place
            if pos == 1 and (not was_first or now_running < running
                             or tickets.line_clock() - tried >= tickets.EMU_RETRY_S):
                tried, running = tickets.line_clock(), now_running
                try:
                    return start_any(avd, quiet, gpu, change, no_queue, kind)
                except NoSlot as e:
                    if "emus" in tickets.TURN:
                        raise
                    why = str(e)
            was_first = pos == 1
            line.wait(pos, why if pos == 1 else None)
    finally:
        line.leave()


def start_any(avd, quiet=False, gpu=None, change=None, no_queue=False, kind="avd"):
    """Start (or reuse) an emulator for this peer; return its serial. gpu: a mode from GPU_MODES that the
    caller asked for (None: the default for a new start, anything for a running one). change: a new start
    that changes the AVD for good, only for an AVD its setting in CHANGES lists and no emulator runs:
    'wipe' boots -read-only with -wipe-data after removing the snapshots (avd wipe); 'uninstall' boots
    writable, without -read-only, for avd_uninstall to remove an app from the stored data.
    An emulator that exits finding its AVD's lock held, with nothing running that AVD: its stale locks are
    removed and it starts once more (L-14). no_queue (a test's queue=no, L-22): another AVD's start in progress
    refuses at once. kind: "test" for a test's AVD, whose build's CPU room is checked with it and reserved while it
    boots (L-29); "avd" for any other start."""
    try:
        for attempt in range(3):
            try:
                return start_or_take(avd, quiet, gpu, change, no_queue, kind)
            except BootElsewhere as b:           # M-6: another job of this CLIENT boots it: its boot first
                if no_queue:                     # L-22: refused where it would wait
                    raise jobio.Refuse(f"busy (queue=no): {settings.HOST}/avd:{avd} is booting under another job of "
                                       f"yours") from None
                if attempt == 2:                 # its boot went from job to job meanwhile
                    raise
                wait_boot(avd, b.d)              # booted; or its job ended first: then this job takes it over
    except StaleLock as e:
        with locks.Lock("emus", wait_s=60, no_queue=no_queue):
            removed, why_not = clear_stale_locks(avd, "avd start: the emulator found its lock held")
        if not removed:
            raise jobio.Refuse(lock_refusal(avd, str(e), f"Lanstoke removed nothing, since {why_not}")) from None
        jobio.say(f"avd {avd}: the emulator found a lock that an earlier emulator of it left (it was stopped hard); "
                  f"nothing runs that AVD, so Lanstoke removed {', '.join(removed)} (logged in avd-changes.log) and starts "
                  f"it once more")
        try:
            return start_or_take(avd, quiet, gpu, change, no_queue, kind)
        except StaleLock as e2:
            raise jobio.Refuse(lock_refusal(avd, str(e2), f"Lanstoke had removed {', '.join(removed)}, and it still "
                                                          "did not start")) from None


def start_or_take(avd, quiet=False, gpu=None, change=None, no_queue=False, kind="avd"):
    """start_once, or the boot it found left by a job that ended first, finished by this one (M-6)."""
    try:
        return start_once(avd, quiet, gpu, change, no_queue, kind)
    except TakeOver as t:
        return take_over(avd, t.d)


def start_once(avd, quiet=False, gpu=None, change=None, no_queue=False, kind="avd"):
    """emu_start's one try."""
    check_avd(avd)
    if change and avd in avds.created_avds() and avds.created_by(avd) not in (settings.PEER, "") and settings.PEER != "local" \
            and avd not in [n for n in re.split(r"[\s,]+", settings.CONF[avds.CHANGES[change]]) if n]:
        raise jobio.Refuse(f"avd {avd} was made for {jobio.shown_peer(avds.created_by(avd))} (avd create): only that CLIENT "
                           f"changes it for good")
    if change and avd not in avds.change_list(change):
        raise jobio.Refuse(f"avd {avd} may not be changed by avd {change} from a CLIENT: {settings.HOST}'s user lists the AVDs "
                     f"that may in {avds.CHANGES[change]} (lsk.local.conf)" + ("; none are listed" if not avds.change_list(change) else ""))
    with locks.Lock("emus", wait_s=60, no_queue=no_queue):
        d = emu_state(avd)
        if d and d.get("change"):
            raise jobio.Refuse(f"busy: {settings.HOST}/avd:{avd} is being changed for good (avd {d['change']}, asked by "
                         f"{jobio.shown_peer(d['peer'])}); it stops when that ends")
        if d and change:
            raise jobio.Refuse(f"avd {avd} is running for you: avd stop {avd} first, then avd {change} {avd}" if d["peer"] == settings.PEER
                         else f"busy: {settings.HOST}/avd:{avd} in use by {jobio.shown_peer(d['peer'])}")
        if d:
            if "emus" in tickets.MINE:           # M-9: it runs, or boots under another job: no slot needed, out of line
                tickets.take_turn("emus")
            if d["peer"] != settings.PEER:
                raise jobio.Refuse(f"busy: {settings.HOST}/avd:{avd} in use by {jobio.shown_peer(d['peer'])}")
            if boot_elsewhere(d):                # never "already running" for a guest another job still boots (M-6)
                raise BootElsewhere(avd, d)
            if gpu and d.get("gpu", GPU_MODES[0]) != gpu:
                raise jobio.Refuse(f"avd {avd} runs with gpu={d.get('gpu', GPU_MODES[0])}; avd stop {avd} first, "
                             f"then avd start {avd} gpu={gpu}")
            if orphan_stage(d):                  # M-6: a boot whose job ended before it did: this job finishes it
                raise TakeOver(adopt(avd, d))
            emu_touch(avd)
            if not quiet:
                jobio.say(f"avd {avd} already running as {d['serial']}")
            return d["serial"]
        who = locks.local_user(f"avd:{avd}")       # Lanstoke does not run this AVD, so any use is local
        if who:
            raise jobio.Refuse(f"busy: {settings.HOST}/avd:{avd} in local use: {who}")
        if change and (pid := avd_emulator_pid(avd)):
            raise jobio.Refuse(f"busy: {settings.HOST}/avd:{avd} runs outside Lanstoke (emulator pid {pid}); an AVD is never changed "
                         f"for good under a running emulator")
        running = [r for r in (emu_state(n) for n in lsk_avd_names()) if r]
        up = reserve.runs(running)
        own = reserve.own_window(up)               # M-10 (LSK_RESERVE=slot): this owner's open window, a slot left
        if n := (reserve.ahead(own) if own else tickets.ahead_of("emus")):          # M-9: a free slot is the line's first
            raise NoSlot(f"busy: {settings.HOST}: {n} AVD start(s) wait in line for a slot"
                         + (f": avd start {avd} queue=<min> first, then test" if kind == "test"
                            else " (avd start <avd> queue=<min>)"))
        # M-9: a slot of a start in line whose emulator exited on a stale lock stays its own until its retry (L-14)
        held = tickets.held_slots("emus", set(up))
        kept, window = reserve.kept(up)            # M-10: what other owners' open windows keep from this start
        if window and len(running) + held < int(settings.CONF["LSK_MAX_EMUS"]) <= len(running) + held + kept:
            if kind == "test":
                raise NoSlot(test_refusal(reserve.kept_refusal(kept, window, reserve.TEST_HINT), avd))
            raise NoSlot(reserve.kept_refusal(kept, window, reserve.AVD_HINT) + reserve.AVD_HINT)
        if len(running) + held >= int(settings.CONF["LSK_MAX_EMUS"]):
            others = sum(not jobio.sees(r.get("peer")) for r in running)      # another CLIENT's: counted (S-8)
            msg = (f"busy: {settings.HOST} already runs {len(running)} emulator(s) (max {settings.CONF['LSK_MAX_EMUS']}): "
                   + ", ".join([f"{r['avd']}({r['peer']})" for r in running if jobio.sees(r.get("peer"))]
                               + ([f"{others} of other CLIENTs"] if others else [])
                               + ([f"{held} start(s) of the line launching again"] if held else [])))
            raise NoSlot(test_refusal(msg, avd) if kind == "test" else msg)
        # L-29: at once, as for memory (another AVD's tests are timing-bound), and here, under the emus lock: two AVD
        # starts never both take the room left for one; a test's build keeps its room reserved while its AVD boots.
        # M-9: with builds waiting in line while a Gradle slot is free, a test's AVD needs room for the first of them
        # too (CPUs, and memory where that build is asked for it): its reserved build never keeps the line's first out
        # of a slot. With every slot taken that build starts only as a running one ends, whose room it takes over
        # (counted already). The builds in line before this admission go before its build (locks.GradleSlot.why_not),
        # the later after it
        admitted = time.monotonic_ns()
        first_in_line = 1 if kind == "test" and tickets.others("gradle") and gradle_slot_free() else 0
        if why := overview.cpu_room(kind, line=first_in_line):
            raise NoSlot(test_refusal(f"busy: {settings.HOST} has {why}", avd) if kind == "test"
                         else f"busy: {settings.HOST} has {why}")
        if kind == "test":
            # queue=no (L-22): its Gradle slot too, checked now and reserved with the room: never a boot for a build
            # that then waits
            if no_queue and (why := locks.recheck(locks.GradleSlot(0, own_avd=avd).why_not)):
                raise jobio.Refuse(f"busy (queue=no): {settings.HOST}/gradle {why}")
            locks.reserve_build(avd, slot=no_queue, since_ns=admitted)
        # the memory the first in line is asked for as it takes a slot: LSK_GRADLE_MIN_MB, only beside another build
        # (running, or booked by a queue=no test: locks.GradleSlot.why_not), so never with one Gradle slot
        line_mb = (int(settings.CONF["LSK_GRADLE_MIN_MB"]) if first_in_line and len(locks.gradle_slots()) > 1
                   and (overview.builds_running() or locks.booked_slots()) else 0)
        try:
            ensure_emu_memory(avd, extra_mb=line_mb)
        except NoSlot as e:                        # a test waits in no line: it says what does (M-9)
            if kind != "test":
                raise
            raise NoSlot(test_refusal(str(e), avd)) from None
        if not change and (note := reserve.start_note(up)):      # M-10: another owner's window, now or to come
            jobio.say(note)
        used = {r["port"] for r in running}
        # skip ports Lanstoke's own emulators use, and any a local emulator listens on (console or adb port)
        port = next((p for p in range(5554, 5586, 2)
                     if p not in used and not port_busy(p) and not port_busy(p + 1)), None)
        if port is None:
            raise jobio.Refuse(f"busy: {settings.HOST} has no free emulator port (5554-5584)")
        own = box.net_own()
        if not own:
            # adb writes this host's key (~/.android/adbkey) on its first start: have it before the AVD boots
            # (an AVD's own adb server, with the same HOME, does that itself)
            jobio.run([settings.ADB, "start-server"], timeout=30)
        if change == "wipe":
            # Device Manager's Wipe Data: the snapshots go, then the emulator's -wipe-data resets the data,
            # cache and encryption key images (it does so even together with -read-only)
            avds.change_log(avd, "wipe")
            avds.remove_snapshots(avd)
            jobio.CHANGED[:] = ["snapshots removed"]   # what a cancel's RESULT names from here on (M-6)
        log_path = settings.LOGS / f"emu-{avd}.log"
        log_from, log_ino = jobio.log_mark(log_path)     # this start's lines begin here, in this file
        log = open(log_path, "a")
        argv = ([settings.EMULATOR, "-avd", avd, "-port", str(port), "-no-window", "-no-audio",
                 "-no-boot-anim", "-gpu", gpu or GPU_MODES[0]]
                + ([] if change == "uninstall" else ["-read-only"])
                # cold: a -read-only AVD failed to load its snapshot on both machines tried,
                # and each failed load is written into the snapshot's own snapshot.pb
                + ["-no-snapshot-save", "-no-snapshot-load"] + (["-wipe-data"] if change == "wipe" else []))
        net = {}
        if own:
            # S-3: a network namespace of its own (lsk-emud inside: its own adb server, relays), the guest's
            # TCP through -http-proxy and its DNS to lsk-netd outside: public addresses only, never this host's
            # loopback (10.0.2.2), its adb server or the LAN
            # config.ini, read-only in a -read-only boot's view, must have no other name: a writable boot (avd uninstall)
            # could have made one in the AVD's folder, through which a later boot would write it
            cfg = avd_dir(avd) / "config.ini"
            try:
                cst = os.lstat(cfg)
            except FileNotFoundError:
                cst = None
            if cst and (not stat.S_ISREG(cst.st_mode) or cst.st_nlink > 1):
                settings.elog("AVD", f"avd {avd}: {cfg} is " + (f"a file with {cst.st_nlink} names (hard links)"
                                                                 if stat.S_ISREG(cst.st_mode) else "not a plain file (a link?)")
                              + ": not started")
                raise jobio.Refuse(f"avd {avd} was not started: its config.ini is a link, or has another name in "
                                   f"{settings.HOST}'s files, through which a boot could change it; {settings.HOST}'s user "
                                   f"looks at it (errors.log, AVD)")
            clear_run_dir(avd)
            rd = new_run_dir(avd)
            rd.mkdir(mode=0o700, parents=True)
            rtmp = Path(f"{rd}.tmp")                 # the adb server's log, and the namespace's own /tmp (its tmp/)
            (rtmp / "tmp").mkdir(mode=0o700, parents=True)
            # S-10, the reach barrier: a view of this host with only what the chain needs (reach.avd_view), audited
            # in that very view before it starts; nothing of the SERVER user's session reaches in
            reach.ensure_adb_key(f"avd {avd}")
            view = reach.avd_view(avd, ini=avd_home() / f"{avd}.ini", avd_dir=avd_dir(avd), rd=rd, rtmp=rtmp,
                                  avd_home=avd_home(), config_ro=change is None)
            try:
                reach.audit(view, f"avd {avd}")
            except jobio.Refuse:
                clear_run_dir(avd)
                raise
            # lsk-netd, outside the view, binds the run folder's sockets (adb.sock and ctl.sock passed in as
            # descriptors), seals it, and holds them as long as the AVD runs; the view gets it read-only. It sets up the
            # namespace from outside too (--setup-ns): port 53 unprivileged (lsk-emud's DNS), and fd00::1 on lo (the
            # emulator's modem) only with LSK_AVD_MOBILE_DATA=on (--lo6, the view's lo6; see MODEM_GONE); nothing in
            # the view holds any capability
            argv = ["/usr/bin/python3", "-I", str(settings.HERE / "lsk-netd"), str(rd / "net.sock"),
                    str(settings.LOGS / f"net-avd-{avd}.log"), f"avd {avd} ({settings.PEER})", "--dns", str(rd / "dns.sock"),
                    "--log-max", str(jobio.log_max()), "--listen", f"{ADB_FD}={rd / 'adb.sock'}",
                    "--listen", f"{CTL_FD}={rd / 'ctl.sock'}", "--seal", str(rd), "--setup-ns", *(["--lo6"] if view.get("lo6") else []),
                    "--", "bwrap", *view["argv"],
                    "/usr/bin/python3", "-I", str(settings.HERE / "lsk-emud"), str(rd), settings.ADB,
                    "--adb-fd", str(ADB_FD), "--ctl-fd", str(CTL_FD), "--",
                    *argv, "-http-proxy", box.PROXY_URL, "-dns-server", "127.0.0.53"]
            # S-7, S-10: the chain writes its log only through a pipe that lsk-logcap reads outside the view, at most
            # LSK_LOG_MAX_MB. Given the log file itself, a process in the view could reopen it through /proc/self/fd/1:
            # read an earlier run's lines (another CLIENT's), truncate it, or fill the disk
            argv = ["/usr/bin/python3", "-I", str(settings.HERE / "lsk-logcap"), str(log_path), str(jobio.log_max()),
                    "--", *argv]
            net = {"net": "own", "adb": str(rd / "adb.sock"), "ctl": str(rd / "ctl.sock")}
        p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                             env=view["popen_env"] if own else settings.env_base, start_new_session=True)
        if change == "wipe":
            jobio.CHANGED[:] = ["wiped at launch"]
        started = jobio.proc_stamp(p.pid)
        if own:
            # the sockets' device and inode, once sealed: each use is checked against them (own_sock). Its PID namespace
            # (bwrap's child): what runs there is Lanstoke's, never local use (S-6). Without either, never an AVD:
            # stopped (its session, then bwrap's --die-with-parent), refused. A chain that already ended is said below,
            # with what its log tells
            ids = sealed_ids(rd)
            failed = ("its run folder was not sealed with its sockets" if ids is None else
                      "its PID namespace could not be recorded" if not jobio.record_pidns(f"avd-{avd}", p.pid) else "")
            if failed and p.poll() is None:
                jobio.signal_recorded(started, signal.SIGKILL, group=True)
                try:
                    p.wait(timeout=box.BOX_GONE_WAIT_S)
                except subprocess.TimeoutExpired:
                    pass
                clear_run_dir(avd)
                settings.elog("AVD", f"avd {avd}: {failed} (/proc/{p.pid} and its children): stopped it")
                raise jobio.Refuse(f"avd {avd} started, but {settings.HOST}: {failed}, so it was stopped; see errors.log "
                                   f"(AVD) on {settings.HOST}")
            net.update(ids or {})
        serial = f"emulator-{port}"
        # its pid with this boot and its start time: a stop signals only that process (S-5)
        emu_save(avd, {"avd": avd, "peer": settings.PEER, **started, "port": port, "serial": serial,
                       "gpu": gpu or GPU_MODES[0], "started": time.time(), "last_used": time.time(), "log_from": log_from,
                       "log_ino": log_ino, **net,
                       "stage": {"name": "launched", "since": time.time(), "refuse_at": None,
                                 "by": jobio.proc_stamp(os.getpid()), "job": jobio.JOB_ID},
                       **({"change": change} if change else {}),
                       # M-8: the label of the session that started it, and the job (a test's has none yet)
                       **({"owner": settings.OWNER} if settings.OWNER else {}),
                       **({"last_job": jobio.JOB_ID} if jobio.JOB_ID else {})})
        tickets.launched("emus", avd)            # M-9: it runs now (counted as running): its turn taken, its ticket
                                                 # marked, holding its slot for a retry (a stale lock: L-14)
        if not change:
            reserve.launched(avd, up)            # M-10: inside its owner's window: the window's, now its AVD's line
    wiped = f" ({avd}'s data was wiped at its launch)" if change == "wipe" else ""
    jobio.say(f"wiping avd {avd}: its snapshots are removed, its data reset at launch; booting it once as {serial} to "
        f"check it ..." if change == "wipe" else
        f"booting avd {avd} writable, once, as {serial}: what changes in it now stays ..." if change == "uninstall" else
        f"starting avd {avd} as {serial} (headless, -read-only, cold: its disk images and snapshots stay "
        f"unchanged) ..." + ("" if not own else " In a network of its own: the app reaches public addresses only "
                             "(through Lanstoke's filter), never this host or its LAN."))
    t0 = time.time()
    return boot(avd, serial, Stages(avd, started["pid"], t0), t0,
                lambda: None if p.poll() is None else f"code {p.returncode}", change, own, log_from, log_ino, here=True)


def boot(avd, serial, stages, t0, exited, change=None, own=False, log_from=None, log_ino=None, here=False,
         unauth_since=None):
    """A boot from its launch at t0 until booted (BOOT_LIMIT_S from t0) and settled; its serial. exited(): None while
    the emulator runs, else how it ended ('code <n>'). here: this job launched it (BOOTED_HERE). start_once's own
    boot, and one a job takes over (take_over)."""
    wiped = f" ({avd}'s data was wiped at its launch)" if change == "wipe" else ""
    log_path = settings.LOGS / f"emu-{avd}.log"
    # each look's stage (M-6) into the AVD's state record, its line once a stage; taken out once booted. A boot that
    # ends otherwise ends its job (a refusal, a cancel); a stage whose job ended is a boot the next job takes over
    looks = 0
    while not looks or time.time() - t0 < BOOT_LIMIT_S:       # one look at least: a boot taken over late may be booted
        looks += 1
        if (code := exited()) is not None:
            note_stop(avd, {"serial": serial, "peer": settings.PEER, "started": t0},
                      f"the emulator exited at avd start ({code}); its log: avd log {avd}")
            state_file(avd).unlink(missing_ok=True)
            if own:
                clear_run_dir(avd)          # lsk-emud's folder (read-only) with its namespace
            why = start_failure(avd, log_from, log_ino)
            raise (StaleLock if PENDING in why else jobio.Refuse)(
                f"avd {avd} did not start: the emulator exited ({code}){wiped}" + why
                + f"; log: {settings.LOGS}/emu-{avd}.log on {settings.HOST}")
        state = adb_state(serial)
        # Booted = sys.boot_completed read through an authorised adb. A guest that does not accept this
        # host's adb key stays "unauthorized" for good (nobody can tap Allow on a headless AVD).
        if state == "unauthorized":
            unauth_since = unauth_since or time.time()
            if time.time() - unauth_since >= AUTH_WAIT_S:
                emu_stop(avd, why=f"it stayed 'device unauthorized' for {AUTH_WAIT_S // 60} min at avd start", by="_system")
                if change == "wipe":
                    raise jobio.Refuse(f"avd {avd} stayed 'device unauthorized' for {AUTH_WAIT_S // 60} min{wiped}: not "
                                 f"expected after a wipe; stopped it; details: avd log {avd}")
                # -skip-adb-auth does not help here: run for real (emulator 37.1.11, a Google Play AVD first booted
                # with another key), the guest stayed unauthorized; it only doubled the time to this refusal
                fix = (f"You may wipe it: avd wipe {avd} (erases its data; then it accepts {settings.HOST}'s key)"
                       if avds.wipe_allowed(avd) else
                       f"The SERVER's user makes the AVD on this host, or wipes its data once (server/README.md, Jobs)")
                raise jobio.Refuse(f"avd {avd} stayed 'device unauthorized' for {AUTH_WAIT_S // 60} min"
                             f": the AVD does not accept {settings.HOST}'s adb key (seen with a Google Play image whose data "
                             f"was booted on another machine: it trusts only that machine's key); stopped it. {fix}; "
                             f"details: avd log {avd}")
            stages.enter("adb-unauthorized", refuse_at=unauth_since + AUTH_WAIT_S)
        else:
            unauth_since = None
        if state == "offline":
            stages.enter("adb-offline")
        if state == "device":
            try:
                r = jobio.run(adb_argv(serial, "shell", "getprop", "sys.boot_completed"), timeout=15)
                if r.stdout.strip() == "1":
                    break
                stages.enter("booting" if r.returncode == 0 else "adb-device")
            except subprocess.TimeoutExpired:
                stages.enter("adb-device")
        time.sleep(5)
    else:
        emu_stop(avd, why="it did not boot in 10 min at avd start", by="_system")
        raise jobio.Refuse(f"emulator {avd} did not boot in 10 min{wiped}")
    if here:
        BOOTED_HERE.add(avd)    # this job booted it: a queue=no test refused later stops it (L-22); never set for a start
    #                             that exited, as its retry may find another job's run of that AVD, nor a boot taken over
    avds.keep_measured_ram(avd, log_path, log_from, log_ino)  # the RAM the emulator really gave it, for the next count (L-33)
    for k in ("window_animation_scale", "transition_animation_scale", "animator_duration_scale"):
        jobio.run(adb_argv(serial, "shell", "settings", "put", "global", k, "0"))
    jobio.run(adb_argv(serial, "shell", "input", "keyevent", "82"))
    booted_s = time.time() - t0                  # the boot alone: settling and the network check are said apart
    # Not in a change boot, which is stopped again at once and no test uses. L-31: settled first (a "not responding"
    # dialog met meanwhile is closed, the lock screen dismissed). L-28: in a network of its own, then the guest's mobile
    # data turned off (wifi_first: its cellular network carries no HTTPS through the filter, and Android, which found it
    # first, may drop Wi-Fi for it), Wi-Fi turned off and on once when it is not the default network after that; then
    # the guest's network and modem, said in the
    # booted line. L-15: then a "not responding" dialog that came up while the check waited is closed, whichever app's.
    # No system app is disabled or stopped for it (L-28): the guest's Wi-Fi deletes every network that an app disabled
    # for the user created, and the image's setup app creates the AVD's only Wi-Fi network at boot
    words, notes, settled = [], [], ""
    if not change:
        stages.enter("settling")
        settled = settle(serial, notes)
        if own:
            wifi_first(avd, serial)
        net = network_check(serial)
        words.append(f"network={net}")
        if net != "ok":
            # D-4 (the maintainer's): warn and go on, since offline tests still run; a refusal stops the AVD here
            settings.elog("AVD", f"avd {avd} ({serial}, {settings.PEER}) booted with "
                                 + (f"no network: {net}" if net.startswith("none") else f"network={net}") + " (L-28)")
        # said, not fixed here (L-28; see MODEM_GONE); in a network of its own only with LSK_AVD_MOBILE_DATA=on, as
        # with it off no modem is wanted (its namespace has no fd00::1 for it)
        if (not own or settings.CONF["LSK_AVD_MOBILE_DATA"] == "on") and (modem := modem_gone(avd, log_from, log_ino)):
            words.append("modem=none")         # short in the booted line; errors.log says what it means
            settings.elog("AVD", f"avd {avd} ({serial}, {settings.PEER}) {MODEM_NOTE}, so no cellular network, "
                                 f"unless a retry connected it later: {modem[:300]} (L-28)")
        if (note := close_anr(serial)) and note not in notes:
            notes.append(note)
    if d := emu_state(avd):                      # L-37: read once per boot
        keep_versions(avd, d.get("pid"), read_versions(serial))
    stages.end()
    jobio.say(f"avd {avd} booted as {serial} in {booted_s:.0f}s{settled}" + (f"; {' '.join(words)}" if words else "")
              + (f"; {'; '.join(notes)} (this session only: the AVD's data is unchanged)" if notes else ""))
    return serial


# ----------------------------------------------------------------- booted means settled (L-31)
# Seen for real: the first instrumented job after a cold boot met a launcher "not responding" dialog while the host was
# still busy from the boot (and from another AVD's), and passed on a retry. So avd start answers once the host's load
# is below its CPUs + SETTLE_LOAD_SLACK and the launcher has the focus, or says why not after LSK_EMU_SETTLE_S, and goes
# on. The slack: the 1-minute load trails the boot's own work by about a minute, so on a small host (4 CPUs) it can stay
# at the CPUs for a while after a boot that is over; one more is busy, not overrun.
SETTLE_EVERY_S, SETTLE_LOAD_SLACK = 5, 1
FOCUS_PKG = re.compile(r"mCurrentFocus=Window\{\S+ \S+ ([A-Za-z0-9_.]{1,120})/")
# the lock screen (Android 11 on: in the NotificationShade window; before: StatusBar), no app window: dismissed while
# settling (wm dismiss-keyguard, this session only), as a test needs the screen unlocked
KEYGUARD_FOCUS = re.compile(r"mCurrentFocus=Window\{\S+ \S+ (NotificationShade|StatusBar|Keyguard[A-Za-z]*)\}")
KEYGUARD_NOTE = "the lock screen had the focus: dismissed (wm dismiss-keyguard)"
HOME_PKG = re.compile(r"^([A-Za-z0-9_.]{1,120})/\S+$")


def home_package(serial):
    """The launcher's package: what HOME resolves to in the guest (its component, the answer's last line), or None."""
    rc, out = adb_text(serial, "shell", "cmd", "package", "resolve-activity", "--brief", "-a",
                       "android.intent.action.MAIN", "-c", "android.intent.category.HOME")
    lines = out.split()
    m = HOME_PKG.match(lines[-1]) if rc == 0 and lines else None
    return m.group(1) if m and m.group(1) != "android" else None       # android: a chooser, no launcher set


def unsettled(serial, notes):
    """(why the AVD is not settled yet, '' when it is; what was read): the host's 1-minute load at or over its CPUs +
    SETTLE_LOAD_SLACK, or a window other than the launcher in front (a 'not responding' dialog there is closed, the lock
    screen dismissed, and the note added)."""
    load, cpus = host.load1(), host.cpus()
    if load is None:
        return "the host's load could not be read", ""
    if load >= cpus + SETTLE_LOAD_SLACK:
        return f"load {load:.1f} on {cpus} cpus", ""
    _, win = adb_text(serial, "shell", "dumpsys", "window")
    if ANR_FOCUS.search(win):
        if (note := close_anr(serial)) and note not in notes:
            notes.append(note)
        return "a 'not responding' dialog had the focus", ""
    if KEYGUARD_FOCUS.search(win):
        adb_text(serial, "shell", "wm", "dismiss-keyguard")
        if KEYGUARD_NOTE not in notes:
            notes.append(KEYGUARD_NOTE)
        return "the lock screen has the focus", ""
    if not (focus := FOCUS_PKG.search(win)):
        return "no window has the focus", ""
    home = home_package(serial)
    if home and focus.group(1) != home:
        return f"the launcher is not in front (focus: {focus.group(1)})", ""
    return "", f"load {load:.1f} on {cpus} cpus, " + ("the launcher" if home else focus.group(1)) + " in front"


def settle(serial, notes):
    """Wait, after a boot, until unsettled() says nothing, polling every SETTLE_EVERY_S up to LSK_EMU_SETTLE_S (0: no
    wait). The booted line's clause: ', settled after N s (…)' or ', not settled after N s: <why>; going on'."""
    limit = int(settings.CONF["LSK_EMU_SETTLE_S"])
    if limit <= 0:
        return ""
    t0, last = time.monotonic(), limit // SETTLE_EVERY_S
    for i in range(last + 1):
        why, seen = unsettled(serial, notes)
        waited = time.monotonic() - t0
        if not why:
            return f", settled after {waited:.0f} s ({seen})"
        if i == last or waited + SETTLE_EVERY_S > limit:
            return f", not settled after {waited:.0f} s: {why}; going on"
        time.sleep(SETTLE_EVERY_S)


# ----------------------------------------------------------------- the guest's network after a boot (L-28)
# avd start waits this long for a default network; then, once ping could not show the network wrong, at most
# NET_VALID_S more for Android to validate it (within NET_WAIT_S, counted from the start of the check); and for ping
# (its lookup, then one echo of -W 1). The name is one Android itself looks up to validate a network
NET_WAIT_S = 30
NET_VALID_S = 10
NET_PING_S = 20
NET_NAME = "connectivitycheck.gstatic.com"
NET_DEFAULT = re.compile(r"^Active default network: (\S+)", re.M)       # dumpsys connectivity, API 26 to 36
# ping's first line once the name resolved: iputils' "PING <name> (<address>) ...", toybox's "Ping <name> (<address>)"
NET_LOOKUP = re.compile(r"^PING \S+ \([0-9a-f.:]+\)", re.M | re.I)
# a lookup that failed: iputils' "unknown host", or a resolver's own words (bionic's gai_strerror)
NET_NO_NAME = re.compile(r"unknown host|name or service not known|nor servname|no address associated|name resolution"
                         r"|bad address", re.I)
NET_NO_ROUTE = re.compile(r"network is unreachable|no route to host", re.I)
NET_NO_PING = re.compile(r"ping: (?:inaccessible or )?not found", re.I)


def network_check(serial):
    """'ok' when the guest has a default network (dumpsys connectivity, waited for up to NET_WAIT_S), a public name
    resolves through it, and Android VALIDATED it (its own check reached the internet); 'ok (not validated)' when the
    name resolves but VALIDATED was not seen within NET_VALID_S more (at once when dumpsys has no line for that
    network: no wait would show it); 'none (<what is missing>)' when it has no network; 'unknown (<why>)' when ping
    could not tell (a VALIDATED network is 'ok' even so). Lanstoke's fixed words only."""
    t0 = time.time()
    while True:
        _, out = adb_text(serial, "shell", "dumpsys", "connectivity", timeout=20)
        m = NET_DEFAULT.search(out)
        net = m.group(1) if m else None           # None: a dumpsys that does not say (the lookup decides)
        if net != "none" or time.time() - t0 >= NET_WAIT_S:
            break
        time.sleep(2)
    if net == "none":
        # Asked only now, at the deadline: a Wi-Fi network saved during the wait (the setup app saves it at a first
        # boot) is waited for like any default network; "No networks" now means none came. Android 11+ lists the saved
        # networks; older ones cannot
        _, nets = adb_text(serial, "shell", "cmd", "wifi", "list-networks")
        return "none (no saved Wi-Fi network)" if nets.strip() == "No networks" else "none (no default network)"
    said = ping_check(serial)
    if said != "ok" and not said.startswith("unknown"):
        return said                               # none: VALIDATED changes nothing
    # A network is the default before Android validates it: at most NET_VALID_S more for that, within NET_WAIT_S, so
    # an AVD whose network Android never validates (an own network, maybe) costs that much per start, no more
    valid, t1 = net_validated(out, net) if net else None, time.time()
    while valid is False and time.time() - t1 < NET_VALID_S and time.time() - t0 < NET_WAIT_S:
        time.sleep(2)
        _, out = adb_text(serial, "shell", "dumpsys", "connectivity", timeout=20)
        m = NET_DEFAULT.search(out)
        valid = net_validated(out, m.group(1)) if m and m.group(1) != "none" else False
    if said == "ok" and valid is not True:     # plain ok only for a VALIDATED seen: a dump read wrong is no proof
        return "ok (not validated)"
    return "ok" if valid and said.startswith("unknown") else said


# L-28, seen on a SERVER: in a network of its own the guest also has a cellular network (radio0), up about 25 s before
# Wi-Fi. Through it only port 80 reaches lsk-netd; HTTPS fails at once, so Android never validates it, and in about 3
# boots of 5 it then dropped Wi-Fi as unwanted, leaving only that path. Turning mobile data off, then Wi-Fi off and on
# when Wi-Fi is not the default network, gave a validated Wi-Fi. WIFI_WAIT_S: how long Wi-Fi may take to be the
# default after mobile data went off, looked at every WIFI_EVERY_S; WIFI_CYCLE_S: Wi-Fi's pause between off and on
WIFI_WAIT_S, WIFI_EVERY_S, WIFI_CYCLE_S = 6, 2, 2
WIFI_NET = re.compile(r"(?:ni\{|Transports: (?:[A-Z_]+\|)*)WIFI(?![A-Za-z_])")


def default_net_kind(dump):
    """What the default network of a dumpsys connectivity is: 'wifi', 'none' (no default network), or 'other' (its
    own line names no Wi-Fi, or it has none)."""
    m = NET_DEFAULT.search(dump)
    if not m or m.group(1) == "none":
        return "none"
    line = next((ln for ln in dump.splitlines() if "NetworkAgentInfo" in ln and f"network{{{m.group(1)}}}" in ln), None)
    return "wifi" if line and WIFI_NET.search(line) else "other"


def wifi_first(avd, serial):
    """After the boot of an AVD in a network of its own (never a change boot), unless LSK_AVD_MOBILE_DATA=on: the
    guest's mobile data off (svc data disable), then, when Wi-Fi is not its default network within WIFI_WAIT_S, Wi-Fi
    off and on once (svc wifi), logged. lsk-job's own fixed adb calls, never a CLIENT's words; network_check then waits
    for the default network as for any boot."""
    if settings.CONF["LSK_AVD_MOBILE_DATA"] == "on":
        return
    adb_text(serial, "shell", "svc", "data", "disable")
    t0 = time.monotonic()
    while True:
        _, out = adb_text(serial, "shell", "dumpsys", "connectivity", timeout=20)
        if (kind := default_net_kind(out)) == "wifi":
            return
        if time.monotonic() - t0 + WIFI_EVERY_S > WIFI_WAIT_S:
            break
        time.sleep(WIFI_EVERY_S)
    adb_text(serial, "shell", "svc", "wifi", "disable")
    time.sleep(WIFI_CYCLE_S)
    adb_text(serial, "shell", "svc", "wifi", "enable")
    settings.elog("AVD", f"avd {avd} ({serial}, {settings.PEER}): with its mobile data off, its default network was "
                         + ("none" if kind == "none" else "not Wi-Fi") + f" after {WIFI_WAIT_S} s: Wi-Fi turned off "
                         "and on again (L-28)")


# the capability as nc{...} lists it ("...&NOT_VPN&VALIDATED&..."); the same line's lastValidated and acceptUnvalidated
# are no match
NET_VALIDATED = re.compile(r"(?<![A-Za-z_])VALIDATED(?![A-Za-z_])")


def net_validated(dump, net):
    """Whether dumpsys connectivity's own line of network <net> (NetworkAgentInfo{... network{<net>} ...}, API 26 to
    36) lists the capability VALIDATED; None when it has no such line."""
    line = next((ln for ln in dump.splitlines() if "NetworkAgentInfo" in ln and f"network{{{net}}}" in ln), None)
    return None if line is None else bool(NET_VALIDATED.search(line))


def ping_check(serial):
    """What one ping of NET_NAME says of the guest's network: 'ok' once its first line names the address (the echo
    may well get no reply through Lanstoke's filter, and needs none); 'none (name lookup failed)' only for a lookup
    that failed, 'none (no route out)'; 'unknown (<why>)' for a ping that did not run or end. Its exit code, stdout and
    stderr (one text: an older guest's adb merges them)."""
    for opts in (["-n"], []):           # -n: no reverse lookup of a reply; toybox's ping has no -n: then once without
        rc, out, err = adb_out(serial, "shell", "ping", *opts, "-c", "1", "-W", "1", NET_NAME, timeout=NET_PING_S)
        text = f"{out}\n{err}"
        if not (opts and re.search(r"(?:unknown|invalid) option", text, re.I)):
            break
    if NET_LOOKUP.search(text):
        return "ok"
    if NET_NO_NAME.search(text):
        return "none (name lookup failed)"
    if NET_NO_ROUTE.search(text):
        return "none (no route out)"
    if rc is None:
        return f"unknown (ping did not end in {NET_PING_S} s)"
    if rc == 127 or NET_NO_PING.search(text):
        return "unknown (no ping in the guest)"
    first = next((re.sub(r"[^\w .:,'/-]", "", ln).strip() for ln in (err.strip() or out).splitlines() if ln.strip()),
                 "")
    why = f"ping exited {rc}" + (f": {first}" if first else "")
    return f"unknown ({why[:40].rstrip()})"     # at most 40 characters: the booted line stays short


# The emulator's QEMU says this once when it cannot connect the guest's modem (a socket chardev); it retries every 10 s
# (reconnect=10) and logs no line when a retry connects (chardev/char-socket.c: connect_err_reported is reset in
# silence), so its log cannot show a later connection: modem=none means only that it did not connect at start.
# The cause seen: QEMU resolves ::1 with AF_INET6 and AI_ADDRCONFIG, which fails where lo has no address but ::1 (an
# AVD's own network namespace). With LSK_AVD_MOBILE_DATA=on that namespace's setup gives lo fd00::1 (lsk-netd
# --setup-ns --lo6), so the modem connects there; only then, since with that address the emulator's proxy carried
# nothing but port 80 for an older image (seen on an API 30 one: its HTTPS failed at once, Android validated no
# network, Wi-Fi too). With it off (the default) the modem is not wanted (wifi_first turns mobile data off too), so
# in a network of its own its line is not said; on this host's network, and with it on, this check says it
MODEM_GONE = "Unable to connect character device modem"
MODEM_NOTE = "the emulator's modem did not connect at start"


def modem_gone(avd, log_from, log_ino=None):
    """The line of the emulator's log since this start (log_from, log_ino: jobio.log_mark's) that says it could not
    connect the guest's modem: the guest then has no cellular network. '' when there is none."""
    text = jobio.log_since(settings.LOGS / f"emu-{avd}.log", log_from, log_ino, 8 * 2**20)
    return next((line.strip() for line in text.splitlines() if MODEM_GONE in line), "")


# ----------------------------------------------------------------- a dialog over the screen after a boot (L-15)
ANR_FOCUS = re.compile(r"mCurrentFocus=Window\{\S+ \S+ Application Not Responding: ([A-Za-z0-9_.]+)\}")


def adb_text(serial, *a, timeout=30):
    """(exit code, stdout) of one adb call; (1, '') when it times out."""
    try:
        r = jobio.run(adb_argv(serial, *a), timeout=timeout)
        return r.returncode, r.stdout
    except subprocess.TimeoutExpired:
        return 1, ""


def adb_out(serial, *a, timeout=30):
    """(exit code, stdout, stderr) of one adb call: the guest's exit code through adb's shell protocol; (None, '', '')
    when it times out."""
    try:
        r = jobio.run(adb_argv(serial, *a), timeout=timeout)
        return r.returncode, r.stdout, r.stderr
    except subprocess.TimeoutExpired:
        return None, "", ""


# ----------------------------------------------------------------- the versions inside an AVD (L-37)
# The WebView and Google Play services a test ran against: an app's behaviour depends on them, and the image's
# revision does not say which (they update apart from it). Read once per boot, kept in the AVD's state.
VERSION_PKGS = (("webview", ("com.google.android.webview", "com.android.webview")), ("gms", ("com.google.android.gms",)))
VERSION_NAME = re.compile(r"^[A-Za-z0-9._+-]{1,40}$")
# dumpsys webviewupdate: the WebView provider in use, which on older Play images is Chrome
WEBVIEW_IN_USE = re.compile(r"Current WebView package \(name, version\): \(([A-Za-z0-9._]+), ([^)\s]+)\)")


def pkg_version(serial, pkg):
    """The versionName of pkg in the AVD: the one in use (an updated system app's dumpsys names its factory version
    again, under "Hidden system packages:"); None when it is not there, '?' when adb does not say or the value
    is no plain version."""
    try:
        rc, out = adb_text(serial, "shell", "dumpsys", "package", pkg)
    except (jobio.Refuse, OSError):
        return "?"
    if rc != 0:
        return "?"
    cur = out.split("Hidden system packages:", 1)[0]
    at = cur.find(f"Package [{pkg}]")
    if at < 0:
        return None
    nxt = cur.find("Package [", at + 1)
    m = re.search(r"\bversionName=(\S+)", cur[at:nxt if nxt > 0 else None])
    return m.group(1) if m and VERSION_NAME.match(m.group(1)) else "?"


def webview_in_use(serial):
    """The version of the WebView provider the AVD uses, from dumpsys webviewupdate (Chrome's on older Play images);
    None when it does not say."""
    try:
        rc, out = adb_text(serial, "shell", "dumpsys", "webviewupdate")
    except (jobio.Refuse, OSError):
        return None
    m = WEBVIEW_IN_USE.search(out) if rc == 0 else None
    return m.group(2) if m and VERSION_NAME.match(m.group(2)) else None


def read_versions(serial):
    """{'webview': ..., 'gms': ...}: the WebView in use (webview_in_use), else, as for gms, the first package of
    each that the AVD has; 'none' when it has none."""
    found = {}
    for key, pkgs in VERSION_PKGS:
        v = webview_in_use(serial) if key == "webview" else None
        for pkg in () if v else pkgs:
            v = pkg_version(serial, pkg)
            if v:
                break
        found[key] = v or "none"
    return found


def keep_versions(avd, pid, v):
    """Keep v as the versions of avd's boot whose emulator is pid: its state read again now, only `versions` set
    (a last_used written meanwhile stays), nothing kept when the AVD was started again meanwhile or adb did not
    say (a '?': read again next time)."""
    if "?" in v.values():
        return
    d = emu_state(avd)
    if d and d.get("pid") == pid:
        d["versions"] = v
        emu_save(avd, d)


def versions_text(v):
    return f"webview={v.get('webview', '?')} gms={v.get('gms', '?')}" if v else ""


def avd_versions(avd, serial):
    """'webview=<v> gms=<v>' of a running AVD of Lanstoke's: from its state, or read now (and kept) for one that
    booted before Lanstoke read them at boot. Only for the caller's own run: avd list shows what is kept, never
    asks another CLIENT's AVD."""
    d = emu_state(avd)
    if not d:
        return ""
    v = d.get("versions")
    if not v or "?" in v.values():
        v = read_versions(serial)
        keep_versions(avd, d.get("pid"), v)          # for the next run of this boot
    return versions_text(v)


def close_anr(serial):
    """A "not responding" dialog that has the focus, over the app under test: closed with CLOSE_SYSTEM_DIALOGS
    (BACK does not close it: seen for real on a System UI one), then HOME. What was done, or ''."""
    _, out = adb_text(serial, "shell", "dumpsys", "window")
    m = ANR_FOCUS.search(out)
    if not m:
        return ""
    adb_text(serial, "shell", "am", "broadcast", "-a", "android.intent.action.CLOSE_SYSTEM_DIALOGS")
    adb_text(serial, "shell", "input", "keyevent", "KEYCODE_HOME")
    time.sleep(1)
    _, out = adb_text(serial, "shell", "dumpsys", "window")
    still = ANR_FOCUS.search(out)
    return (f"a 'not responding' dialog of {m.group(1)} had the focus: "
            + (f"still there after CLOSE_SYSTEM_DIALOGS (of {still.group(1)}): screens may show it" if still
               else "closed (CLOSE_SYSTEM_DIALOGS, HOME)"))


def pid_alive(d):
    """True while the process an AVD's state names runs (its boot and start time checked, S-5). A child of this
    process that ended is reaped here (avd wipe and avd uninstall stop the emulator they started)."""
    try:
        if isinstance(d.get("pid"), int) and os.waitpid(d["pid"], os.WNOHANG)[0] == d["pid"]:
            return False
    except ChildProcessError:
        pass
    return jobio.rec_alive(d)


NS_GONE_WAIT_S = 15         # after a kill: how long an AVD's namespace may take to end before its locks are cleared


def emu_stop(avd, by_reaper=False, wait_s=20, why=None, by=None):
    """Ask the emulator to quit (adb emu kill) and wait up to wait_s for it; kill it only after that.
    why: the reason, written before it goes (L-19), with by (who stops it: this caller unless said, then with its
    session's label, M-8); a refusal for that AVD later quotes it. Another label's AVD of this CLIENT is refused before,
    by the job avd stop alone (dispatch): Lanstoke's own stops never ask.
    Returns False if it was not running, "killed" if it had to be killed, else True."""
    d = emu_state(avd)
    if not d:
        return False
    if not by_reaper and d["peer"] != settings.PEER and settings.PEER != "local":
        raise jobio.Refuse(f"avd {avd} belongs to {jobio.shown_peer(d['peer'])}")
    before = jobio.read_record(stops_dir() / f"{avd}.json")
    ns = jobio.read_record(jobio.PIDNS / f"avd-{avd}.json") if d.get("adb") else None    # its own PID namespace
    note_stop(avd, d, why or "avd stop", by=by or settings.PEER, by_owner="" if by else settings.OWNER)
    if d.get("ctl") and not d.get("ctl_id"):
        # started before Lanstoke recorded its sockets (S-10): its ctl.sock is never used; killed, checked, at once
        wait_s = 0
    else:
        try:
            console(d["serial"], "kill")
        except subprocess.TimeoutExpired:
            pass
    killed = False
    for _ in range(wait_s):
        if not pid_alive(d):
            break
        time.sleep(1)
    else:
        # its process group and session, each process checked by its start time, through pidfds: never a bare pid,
        # which an earlier boot's record, or one whose emulator ended meanwhile, may give to another process (S-5)
        n, why = jobio.signal_recorded(d, signal.SIGKILL, group=True)
        killed = n > 0
        if not n and pid_alive(d):
            # never a state removed while its process may run: kept, and the stop written before is taken back
            if before:
                jobio.write_record(stops_dir() / f"{avd}.json", before)
            else:
                (stops_dir() / f"{avd}.json").unlink(missing_ok=True)
            if d.get("not_stopped") != why:          # once per reason, not at each pass of the reaper
                settings.elog("AVD", f"avd {avd} ({d.get('serial')}, {d.get('peer')}): not stopped after {wait_s}s, "
                                     f"its state kept: {why}")
                emu_save(avd, {**d, "not_stopped": why})
            raise jobio.Refuse(f"avd {avd} was not stopped: it did not quit in {wait_s}s and could not be killed "
                               f"({why}); it still runs as {d.get('serial')}")
    state_file(avd).unlink(missing_ok=True)
    if d.get("adb"):
        clear_run_dir(avd)
    if killed:
        # a killed emulator leaves its pid locks in the AVD's folder; in a PID namespace of its own (an AVD of its own
        # network) the next start may take one for held (L-14): removed once its processes are gone (those of its
        # group in that namespace too, which avd_emulator_pid leaves out)
        for _ in range(10):
            if not avd_emulator_pid(avd) and not jobio.signal_recorded(d, 0, group=True)[0]:
                break
            time.sleep(1)
        # in a namespace of its own, a dying emulator shows nowhere above: its namespace's first process goes last
        # (the kernel ends the rest first), so its locks are cleared only once that one is gone
        if ns and jobio.stamped(ns) and not jobio.wait_gone(ns, NS_GONE_WAIT_S):
            settings.elog("AVD", f"avd {avd}: killed, but its PID namespace still ran after {NS_GONE_WAIT_S}s: its "
                                 f"locks are left for the next start to report")
            return "killed"
        try:
            with locks.Lock("emus", wait_s=60):
                clear_stale_locks(avd, "Lanstoke killed its emulator, which had no time to remove them")
        except jobio.Refuse:
            pass
    return "killed" if killed else True


def running_mine(avd):
    """The state of the caller's running AVD (my_emu, avd keep), refused when it is not running (why it stopped, L-19),
    changed for good, or another CLIENT's."""
    check_avd(avd)
    d = emu_state(avd)
    if not d:
        last = last_stop(avd)
        raise jobio.Refuse(f"avd {avd} is not running (avd start {avd})" + (f"; {stop_text(last)}" if last else ""))
    if d.get("change"):
        raise jobio.Refuse(f"avd {avd} is being changed for good (avd {d['change']}); it stops when that ends")
    if d["peer"] != settings.PEER and settings.PEER != "local":
        raise jobio.Refuse(f"avd {avd} belongs to {jobio.shown_peer(d['peer'])}")
    return d


def my_emu(avd):
    d = running_mine(avd)
    for _ in range(3):
        if boot_elsewhere(d):                    # another job boots it: its boot first (M-6)
            if (now := wait_boot(avd, d)) is not None:
                jobio.say(f"avd {avd} already running as {now['serial']}")
                emu_touch(avd)
                return now["serial"]
        elif orphan_stage(d):                    # M-6: a boot whose job ended before it did: this job finishes it
            if (t := adopt_boot(avd)) is not None:
                return take_over(avd, t)
        else:
            emu_touch(avd)
            return d["serial"]
        d = emu_state(avd)                       # its boot's job ended, or another job took it over first
        if not d:
            raise jobio.Refuse(f"avd {avd} is not running (avd start {avd})")
    raise jobio.Refuse(f"avd {avd}: its boot went from job to job while this one waited; try again")


# ----------------------------------------------------------------- the idle stop, said before it comes (M-11)
# The reaper keeps a note on each running AVD, emus/warned/<avd>.json: when it will stop that AVD as idle, for the idle
# period it saw (its boot, last use and keep: a use or a keep starts another), with the limits then. lsk-server reads
# it for follow owner=<label> idle (watch mine): the warning within the lead, and at the follow's end, how long the
# label's AVDs still run. The first build of the AVD's CLIENT in the lead or past the stop holds both (held: build);
# once it ended, the warning comes and the stop a lead later (grace), so an AVD never stops unwarned right after a
# build. One grace an idle period: after it, as before M-11, a build running at the reaper's pass holds a due stop and
# the AVD stops at the first pass with none (a use or a keep starts a new period).
WARN_S = 600        # the lead: the warning this long before the stop; half the idle limit when that is less, so a short
                    # limit never warns right after each use


def warn_lead():
    return min(WARN_S, int(settings.CONF["LSK_EMU_IDLE_MIN"]) * 30)


def keep_max():
    """LSK_EMU_KEEP_MAX_MIN: the most minutes avd keep for= holds an AVD beyond its idle limit; 0, and any value that is
    no number of minutes (off, no, -1): no for=."""
    v = str(settings.CONF["LSK_EMU_KEEP_MAX_MIN"]).strip()
    return int(v) if re.match(r"^[0-9]{1,6}$", v) else 0


def num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


PERIOD = ("started", "last_used", "kept_until")


def idle_note(avd, d):
    """The reaper's note on avd (state d) for its idle period now, or None (none yet, another boot's, or one from
    before a use or a keep since)."""
    w = jobio.read_record(warned_dir() / f"{jobio.avd_word(avd)}.json") if settings.WORD.match(avd) else None
    return w if w and all(w.get(k) == d.get(k) for k in PERIOD) else None


def base_stop(d):
    """LSK_EMU_IDLE_MIN after the AVD's last use, or after the time avd keep for= held its idle time to (kept_until),
    whichever is later."""
    used = d.get("last_used") if num(d.get("last_used")) else 0
    return max(used, d.get("kept_until") if num(d.get("kept_until")) else 0) + int(settings.CONF["LSK_EMU_IDLE_MIN"]) * 60


def idle_stop(d, now=None, building=None):
    """When the reaper stops the running AVD of state d as idle, or None while a build of its CLIENT holds it: the
    period's first build in the lead or past the stop (the warning and the stop a lead after its end: its one grace),
    or after that grace, a build running while the stop is due (the stop at the reaper's first pass with none)."""
    now = time.time() if now is None else now
    base, w = base_stop(d), idle_note(d.get("avd", ""), d)
    held = (w or {}).get("held") == "build"
    grace = w["grace"] if w and num(w.get("grace")) else None
    if building is None:
        building = d.get("peer") in locks.building_peers()
    if grace is None and building and (now >= base - warn_lead() or held):
        return None
    if grace is None and held:                         # the build ended; the reaper's next pass gives the grace
        grace = max(base, now + warn_lead())
    at = max(base, grace) if grace is not None else base
    return None if building and now >= at else at


def stops_in(d, now=None):
    """'stops-in=<n>m': the whole minutes, rounded up, to the running AVD's idle stop (0m once due); 'stops-in=after-build'
    while a build of its CLIENT holds it. One text for state, avd list, status and queue."""
    now = time.time() if now is None else now
    at = idle_stop(d, now)
    return "stops-in=after-build" if at is None else f"stops-in={max(0, int(-(-(at - now) // 60)))}m"


def keep(avd, mins=None):
    """avd keep <avd> [for=<min>]: a use of the caller's running AVD, as a device action's; with mins, its idle time
    starts only that many minutes from now (kept_until; a later keep for= sets it anew, a keep without it leaves it).
    The caller checked the AVD (running_mine), its label and mins. Refused while a job boots it (its record's only
    writer then); a boot whose job ended (M-6's orphan stage) is none: kept, its stage left for a job to take over,
    under the emus lock as that takeover is (adopt_boot). Its state, as saved."""
    d = emu_state(avd)
    if d and d.get("stage"):
        if boot_stage(d):
            raise jobio.Refuse(f"avd {avd} is still booting: nothing to keep until it runs")
        with locks.Lock("emus", wait_s=60):
            return keep_save(avd, emu_state(avd), mins)
    return keep_save(avd, d, mins)


def keep_save(avd, d, mins):
    if d and boot_stage(d):                          # a job took the boot over meanwhile
        raise jobio.Refuse(f"avd {avd} is still booting: nothing to keep until it runs")
    if not d:
        raise jobio.Refuse(f"avd {avd} is not running (avd start {avd}): it stopped meanwhile")
    d["last_used"] = time.time()
    if jobio.JOB_ID:
        d["last_job"] = jobio.JOB_ID                  # M-8: an owner refusal names it
    if mins:
        d["kept_until"], d["kept_for"] = time.time() + mins * 60, mins
    emu_save(avd, d)
    return d


def warned_dir():
    """emus/warned/: the reaper's notes on the running AVDs (<avd>.json) and the limits it ran with (_limits)."""
    w = settings.EMUS / "warned"
    w.mkdir(mode=0o700, exist_ok=True)
    return w


def note_idle(avd, d, at, held=None, grace=None):
    """The reaper's note on avd (state d): its stop at at, held (build) or after a build's grace; written only when
    it changed. lsk-server's follow owner=<label> idle says, once, 'avd <avd> idle=<n>m stops-in=<n>m (avd keep <avd>)'
    within the lead of at (none while held), and nothing of a note its AVD's state no longer fits."""
    f = warned_dir() / f"{jobio.avd_word(avd)}.json"
    new = {"avd": avd, "peer": d.get("peer"), "owner": d.get("owner") if isinstance(d.get("owner"), str) else "",
           **{k: d.get(k) for k in PERIOD}, "stop_at": at, "held": held, "grace": grace,
           "limit_s": int(settings.CONF["LSK_EMU_IDLE_MIN"]) * 60, "lead_s": warn_lead()}
    old = jobio.read_record(f)
    if not old or any(old.get(k) != v for k, v in new.items()):
        jobio.write_record(f, {**new, "time": time.time()})


def note_limits():
    """emus/warned/_limits: the idle limit and the lead the reaper runs with, for an AVD it has no note on yet."""
    f, new = warned_dir() / "_limits", {"limit_s": int(settings.CONF["LSK_EMU_IDLE_MIN"]) * 60, "lead_s": warn_lead()}
    old = jobio.read_record(f)
    if not old or any(old.get(k) != v for k, v in new.items()):
        jobio.write_record(f, new)


def prune_warnings():
    """The reaper: a note of an AVD that stopped or started again since goes, a broken one too."""
    for f in [*warned_dir().glob("*.json"), *warned_dir().glob("*.broken")]:
        d = emu_state(f.stem) if f.suffix == ".json" and settings.WORD.match(f.stem) else None
        w = jobio.read_record(f) if d else None
        if not d or not w or w.get("started") != d.get("started"):
            f.unlink(missing_ok=True)
