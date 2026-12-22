# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""status: capacity, SDK, JDKs, AVDs, emulators, the box, locks; errors (a CLIENT's own entries of errors.log)."""
import ast
import os
import re
import shutil
import time
from pathlib import Path

from . import settings, avds, box, emu, host, jdk, jobio, jobs, locks, reserve, sdk, reach, watch


# ----------------------------------------------------------------- the host's load over a job (L-36)
LOAD_EVERY_S = 10      # a sample this often, and one at the start and at the end of the job's run


def avds_up():
    """The names of Lanstoke's AVDs running now, read only (emu_state would remove a gone one's state and note why)."""
    return [d.get("avd") for f in settings.EMUS.glob("*.json") if (d := jobio.read_record(f)) and jobio.rec_alive(d)]


def avds_alive():
    return len(avds_up())


def builds_running():
    """Lanstoke's Gradle jobs running now, read only: a Gradle slot whose owner names a job whose process lives (no
    flock test, which would hold a free slot for a moment)."""
    n = 0
    for slot in locks.gradle_slots():
        try:
            jid = (settings.LOCKS / f"{slot}.owner").read_text().split()[2]
        except (OSError, IndexError):
            continue
        d = jobio.read_record(settings.JOBS / f"{jid}.json") if "/" not in jid else None
        if d and d.get("status") == "running" and jobio.rec_alive(d):
            n += 1
    return n


class LoadWatch(watch.Ticker):
    """The host's load while a job runs (L-36): the 1-minute load average, and the most AVDs and builds of
    Lanstoke's that ran at once, sampled every LOAD_EVERY_S (a watch.Ticker: also at the start and the end, so a
    short run has those two). line(): what the answer says before RESULT. The SERVER is shared: a figure of time from
    a job says little; this line says how busy the host was meanwhile."""

    def __init__(self):
        super().__init__()
        self.loads, self.avds, self.builds = [], 0, 0

    def interval(self):
        return LOAD_EVERY_S

    def sample(self):
        la = host.load1()
        if la is not None:
            self.loads.append(la)
        self.avds, self.builds = max(self.avds, avds_alive()), max(self.builds, builds_running())

    def figures(self):
        """The load line's text after 'load: ' (callers say the 'load: ' themselves, so a brief answer keeps the
        line by its text: client/answer-lines.tsv), or '' with nothing read."""
        if not self.loads:
            return ""
        many = lambda n, what: f"{n} {what}{'s' if n != 1 else ''}"
        return (f"avg {sum(self.loads) / len(self.loads):.1f}, max {max(self.loads):.1f} with {host.cpus()} "
                f"cpus over {self.secs:.0f}s; at most {many(self.avds, 'AVD')} and {many(self.builds, 'build')} of "
                f"Lanstoke at once")

    def line(self):
        return f"load: {f}" if (f := self.figures()) else ""


def emus_running():
    return [d for d in (emu.emu_state(n) for n in emu.lsk_avd_names()) if d]


# ----------------------------------------------------------------- the CPUs an AVD or a build beside one takes (L-29)
# Seen for real: one AVD running timing-bound tests, a second AVD and a build beside it admitted for memory alone; the
# host's load reached 10-23 on 4 CPUs and nearly every test of both AVDs missed its start-up gate.
def cpus_per_avd():
    return max(0, int(settings.CONF["LSK_CPUS_PER_AVD"]))


def many(n, what):
    return f"{n} {what}{'s' if n != 1 else ''}"


def cpu_fit(n_avds, n_builds, more, load, cpus, per, needs="one more needs"):
    """'' when `more` AVDs or builds fit beside n_avds AVDs and n_builds builds of Lanstoke's: each takes `per` CPUs of
    `cpus`, and the load (None: not read) leaves `per` free for each new one; else why not."""
    taken = (n_avds + n_builds) * per
    if taken + more * per > cpus:
        return (f"no CPU room: Lanstoke runs {many(n_avds, 'AVD')} and {many(n_builds, 'build')}, {taken} of {cpus} cpus "
                f"at {per} each, and {needs} {more * per} (LSK_CPUS_PER_AVD)")
    if load is not None and load + more * per > cpus:
        return f"no CPU room: the load is {load:.1f} on {cpus} cpus, and {needs} {more * per} free (LSK_CPUS_PER_AVD)"
    return ""


def builds_counted():
    """The builds the CPU rule counts: those running, and those a test whose AVD boots reserved (locks.reserve_build)."""
    return builds_running() + len(locks.reserved_builds())


def cpu_room(kind, own_avd=None, line=0):
    """'' when this host has the CPUs for one more build (kind "build"), or one more AVD and a build beside it (kind
    "avd"; "test": a test's AVD and its own build, so its AVD never boots for a build that would then wait); else why
    not (L-29). An AVD is admitted only with room for a build beside it, so the AVDs never take every CPU and leave
    each build waiting. Counted only beside other work: an AVD beside a running AVD of Lanstoke's, a build beside an
    AVD other than its own test's. A first AVD is never held back by CPUs, whatever builds run: a test's build then
    waits for its slot; but line (kind "test", M-9: 1 while builds wait in line and a Gradle slot is free) counts the
    first in line beside a test's AVD and its build, a first AVD too, so their reserved room never keeps it out of a
    slot.
    Each running AVD and build (a reserved one too) takes LSK_CPUS_PER_AVD CPUs, and the 1-minute load, which counts
    this host's own user's work too, must leave as many free. LSK_CPUS_PER_AVD=0: not counted."""
    per = cpus_per_avd()
    if not per:
        return ""
    names = avds_up()
    if (kind != "build" and not names and not line) or (kind == "build" and not [n for n in names if n != own_avd]):
        return ""
    if kind == "build":
        return cpu_fit(len(names), builds_counted(), 1, host.load1(), host.cpus(), per)
    return cpu_fit(len(names), builds_counted(), 2 + line, host.load1(), host.cpus(), per,
                   needs=("an AVD, its build and the first build in line need" if line else
                          "an AVD and its build need") if kind == "test" else "an AVD and a build beside it need")


def lanstoke_mb():
    """What Lanstoke's own work holds now, in MB: the resident memory of the processes of its AVDs, its boxes and its
    running jobs but this one, each process counted once (pages they share, more than once: the most that stopping
    them all could give back). M-9's never-fits check (emu.never_fits)."""
    roots = [(d.get("pid"), d.get("ticks")) for d in emus_running()]
    roots += [(r.get("pid"), r.get("ticks")) for r in (jobio.read_record(f) for f in jobio.PIDNS.glob("box-*.json"))
              if r and jobio.stamped(r) and jobio.rec_alive(r)]
    roots += [(r.get("pid"), r.get("ticks")) for r in jobs.recent_records()
              if r.get("status") == "running" and r.get("pid") != os.getpid() and jobio.stamped(r) and jobio.rec_alive(r)]
    pids = {p for pid, ticks in roots if isinstance(pid, int) for p, _ in watch.tree_procs(pid, ticks)} - {os.getpid()}
    kb = 0
    for p in pids:
        try:
            with open(f"/proc/{p}/status") as f:
                kb += next((int(l.split()[1]) for l in f if l.startswith("VmRSS:")), 0)
        except (OSError, ValueError, IndexError):
            continue
    return kb // 1024


def emu_need_mb(running):
    """What a new emulator needs, for can start now: the least that an AVD here which Lanstoke does not run needs
    (avds.avd_run_mb; each AVD has its own figure, which avd list names), else what any AVD needs at least."""
    names = {d.get("avd") for d in running}
    return min((avds.avd_run_mb(n) for n in emu.avd_names() if n not in names), default=avds.least_run_mb())


def can_start_now(avail):
    """How many Gradle jobs and how many emulators would start now, without QUEUED, each with the reason
    that limits it ('' when only the free slots do), and what a new emulator needs. Counted as the jobs count it: a
    build beside a running one needs LSK_GRADLE_MIN_MB available, and every build is counted as taking that much; an
    emulator needs what the cheapest AVD that is not running needs (emu_need_mb); a Gradle job waits while this
    host's own Gradle runs. Both figures are counted from the same available memory, and another CLIENT may take a
    slot first."""
    held = len(locks.building_peers()) + len(locks.booked_slots())        # a queue=no test's reserved slot counts
    free = max(0, len(locks.gradle_slots()) - held)
    need = max(1, int(settings.CONF["LSK_GRADLE_MIN_MB"]))
    g, left = 0, avail
    while g < free and (held + g == 0 or left >= need):    # the first build of an idle host needs no margin
        g, left = g + 1, left - need
    # CPUs (cpu_room): a build beside a running AVD, an AVD beside a running AVD or build
    per, load, cpus, n_avds, n_builds = cpus_per_avd(), host.load1(), host.cpus(), len(avds_up()), builds_counted()
    gc = 0
    while gc < free and (not per or not n_avds or not cpu_fit(n_avds, n_builds, gc + 1, load, cpus, per)):
        gc += 1
    gwhy = "slots full" if not free else "memory" if g < free and g <= gc else "cpus" if gc < g else ""
    g = min(g, gc)
    if g:
        try:
            if locks.local_user("gradle"):
                g, gwhy = 0, "local use"
        except jobio.Refuse:
            g, gwhy = 0, "local use not checked"
    running = emus_running()
    kept = reserve.kept(reserve.runs(running))[0]      # M-10 (LSK_RESERVE=slot): what other owners' windows keep
    efree = max(0, int(settings.CONF["LSK_MAX_EMUS"]) - len(running) - kept)
    eneed = emu_need_mb(running)
    e = min(efree, avail // max(1, eneed))
    ec = 0
    while ec < efree and (not per or not (n_avds or ec) or not cpu_fit(n_avds, n_builds, ec + 2, load, cpus, per)):
        ec += 1
    ewhy = ("reserved" if kept and len(running) < int(settings.CONF["LSK_MAX_EMUS"]) else "slots full") if not efree \
        else "memory" if e < efree and e <= ec else "cpus" if ec < e else ""
    e = min(e, ec)
    return g, gwhy, e, ewhy, eneed


def capacity():
    """One line for a CLIENT to read before it sends work: what runs, what a new job can get, and how many
    jobs of each kind would start now (can start now: ...)."""
    la, cpus, avail = host.load1() or 0.0, host.cpus(), host.mem_avail_mb()
    g, gwhy, e, ewhy, eneed = can_start_now(avail)
    per = cpus_per_avd()
    return (f"capacity: cpus {cpus}" + (f" ({per} for each AVD, and for a build beside one)" if per else "")
            + f"  load {la:.1f}  memory available {avail} MB  "
            f"gradle jobs {len(locks.building_peers())}/{len(locks.gradle_slots())} running (a build beside another needs "
            f"{settings.CONF['LSK_GRADLE_MIN_MB']} MB)  "
            f"emulators {len(emus_running())}/{settings.CONF['LSK_MAX_EMUS']} running (a new one needs {eneed} MB or more: "
            f"avd list)  "
            f"can start now: gradle {g}{f' ({gwhy})' if gwhy else ''}, emulators {e}{f' ({ewhy})' if ewhy else ''}")


def server_line():
    """When lsk-server started (its pid file, checked against /proc): a CLIENT sees that an update restarted it."""
    try:
        pid = int((settings.LSK / "server.pid").read_text().split()[0])
        ticks = int(Path(f"/proc/{pid}/stat").read_text().rpartition(")")[2].split()[19])
        btime = next(int(l.split()[1]) for l in Path("/proc/stat").read_text().splitlines() if l.startswith("btime "))
        since = btime + ticks / os.sysconf("SC_CLK_TCK")
        return f"lsk-server: running since {time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(since))} (pid {pid})"
    except (OSError, ValueError, IndexError, StopIteration):
        return "lsk-server: no running server found in its pid file (a request on this host itself?)"


def status():
    la = os.getloadavg()
    mem = {l.split(":")[0]: int(l.split()[1]) for l in open("/proc/meminfo") if ":" in l}
    du = shutil.disk_usage(settings.LSK)
    mb = lambda k: mem.get(k, 0) // 1024
    cache = mb("Cached") + mb("Buffers") + mb("SReclaimable")
    used = mb("MemTotal") - mb("MemFree") - cache           # what htop shows as "used"
    jobio.say(f"host: {settings.HOST}  cpus: {os.cpu_count()}  load: {la[0]:.1f} {la[1]:.1f}  disk free: {du.free // 2**30} GB")
    zfs = host.zfs_cache_mb()
    jobio.say(f"mem MB: total {mb('MemTotal')}  used {used} (htop's used)  cache {cache} (of it tmpfs/shm {mb('Shmem')})  "
        f"available {mb('MemAvailable')}" + (f" + {zfs} ZFS cache that can be freed" if zfs else "")
        + f"  swap used {mb('SwapTotal') - mb('SwapFree')}")
    jobio.say(capacity())
    jobio.say(f"box /tmp: {settings.BOX_TMP} on {host.fs_type(settings.BOX_TMP.parent)}" + ("  (tmpfs = in RAM: set LSK_BOX_TMP_ROOT to a disk dir "
        "that is not eCryptfs, e.g. /var/tmp)" if host.fs_type(settings.BOX_TMP.parent) == "tmpfs" else ""))
    jobio.say(f"lsk-job: {settings.HERE / 'lsk-job'}  md5 {settings.code_md5()}")
    jobio.say(jdk.java_line())
    jobio.say(f"jdks the box sees (Gradle toolchains and daemon JVM criteria pick from these): {jdk.jdks_text()}")
    jobio.say("sdk: " + "  ".join(f"{d}: {' '.join(sorted(p.name for p in (settings.SDK / d).glob('*') if sdk.sdk_pkg_state(f'{d}/{p.name}') == 'ok')) or '-'}"
                            for d in ("platforms", "build-tools", "ndk", "cmake")))
    if sdk.sdk_half_line():
        jobio.say(sdk.sdk_half_line())
    jobio.say(f"sdk auto install: {settings.CONF['LSK_SDK_AUTO_INSTALL']} (a build that lacks an SDK platform or build-tools "
        f"package {'installs it here and builds again' if settings.CONF['LSK_SDK_AUTO_INSTALL'] == 'on' else 'only names it'})")
    jobio.say(avds.cmdline_tools_line())
    jobio.say(server_line())
    jobio.say(f"update from CLIENTs: {settings.CONF['LSK_REMOTE_UPDATE']} ("
        + ("lsk-client.sh update takes what is pushed" if settings.CONF["LSK_REMOTE_UPDATE"] == "on" else
           f"only {settings.HOST}'s user updates Lanstoke here: server/install.sh update; LSK_REMOTE_UPDATE=on lets CLIENTs ask")
        + ")")
    sandbox = ("on (bubblewrap box per peer; " + ("no namespaces of its own inside it" if box.userns_off() else
               "this bubblewrap cannot keep namespaces out of it: no --disable-userns") + ")")
    jobio.say(f"sandbox: {sandbox if settings.CONF['LSK_SANDBOX'] == '1' else 'OFF'}  "
        f"your box: " + (("running (warm, " + ("a network of its own" if box.box_net_mode() == "own" else
                           "this host's network") + (f", {stops}" if (stops := box.box_stops_in()) else "") + ")")
                         if box.box_alive() else "stopped"))
    probe = box.net_isolation_probe()
    if box.net_own():
        jobio.say("network: own (LSK_NETWORK): each box and AVD started from now on has a network of its own: public "
                  "IPv4 addresses only, through Lanstoke's filter, never this host, its adb server or its LAN; each AVD has "
                  f"an adb server of its own; possible here: {probe}"
                  + ("" if probe.startswith("box yes, AVD yes") else
                     "; NOT all possible: boxes or AVDs will not start (LSK_NETWORK=shared accepts this host's network)"))
    else:
        jobio.say("network: shared with this host ("
                  + ("LSK_NETWORK=shared" if settings.CONF["LSK_NETWORK"] == "shared" else "the sandbox is off")
                  + "): a build or an app reaches this host's adb server, every device on it, and its LAN; "
                  f"a network of their own possible here: {probe}")
    jobio.say(reach.status_line())
    jobio.say(f"avds: {' '.join(emu.avd_names()) or '(none)'}{f' ({emu.avd_tool_missing()})' if emu.avd_tool_missing() else ''}   max emulators: {settings.CONF['LSK_MAX_EMUS']}   "
        f"a CLIENT may wipe (avd wipe): {' '.join(avds.wipe_list()) or 'none'}   "
        f"uninstall from (avd uninstall): {' '.join(avds.change_list('uninstall')) or 'none'}")
    jobio.say(avds.avd_create_line())
    jobio.say(errors_line())
    jobio.say(f"emulator: {emu.emulator_version()}; AVDs start headless and cold, -read-only -no-snapshot-save -no-snapshot-load, "
        f"-gpu {emu.GPU_MODES[0]} (avd start <avd> gpu={'|'.join(emu.GPU_MODES)})")
    tool = locks.hold_tool()
    jobio.say("local use (this host's own emulators, Gradle, Claude holders): " + (
        f"checked with {tool}" if tool else "NOT checked (LSK_HOLD=off)" if settings.CONF["LSK_HOLD"] == "off"
        else f"NOT checked: no holders tool at {settings.CONF['LSK_HOLD']}"))
    other_avds = other_locks = 0                 # another CLIENT's AVDs and locks: counted only (S-8)
    for n in emu.lsk_avd_names():
        d = emu.emu_state(n)
        if d and not jobio.sees(d.get("peer")):
            other_avds += 1
        elif d:
            jobio.say(f"emulator: {d['avd']} {d['serial']} peer={d['peer']} gpu={d.get('gpu', emu.GPU_MODES[0])} "
                f"idle={int((time.time() - d['last_used']) / 60)}m"
                + ("" if emu.boot_stage(d) else f" {emu.stops_in(d)}") + " network="
                + ("own" if d.get("adb") else "this-host" + (" (started before LSK_NETWORK=own took effect)"
                                                             if box.net_own() else "")))
    for o in sorted(settings.LOCKS.glob("*.owner")):
        # host-wide locks, and this peer's own project and box locks ('@' is in no peer or project name):
        # another peer's project names stay its own
        name = o.stem
        if (name.startswith("gradle") or name in ("emus", "sdk") or name.startswith((f"proj@{settings.PEER}@", f"box@{settings.PEER}"))) \
                and locks.lock_held(name):
            peer = locks.holder(name)[0]
            if peer and peer not in ("local", "_system") and not jobio.sees(peer):
                other_locks += 1
            else:
                jobio.say(f"lock {name}: held by {locks.holder_text(name)}")
    if settings.PEER not in ("local", "_system"):
        jobio.say(f"other CLIENTs: {other_avds} AVD{'s' if other_avds != 1 else ''} running, {other_locks} "
                  f"lock{'s' if other_locks != 1 else ''} held (what they run is theirs to see)")
    jobio.say(f"your projects: {' '.join(p.name for p in sorted(settings.WS.iterdir()) if not p.is_symlink() and (p / 'gradlew').exists()) or '(none)'}")


# ----------------------------------------------------------------- errors.log, as its CLIENT may read it (M-12)
ERRORS_WORDS = ("mine", "client", "since=")     # errors mine|client [<n>] [since=<hours>] (skill-coverage reads them)
# the kinds a CLIENT reads: under its peer, its request's refusal, failure or crash (dispatch.run, the excepthook) and
# its job's watcher's error (watch.py); the index's REFUSE and ERROR are the reaper's (peer=_system). The other entries
# (AVD, BOX, REACH, ADB, RECORD) are about this host, or about an AVD a request came upon, another CLIENT's too: the
# SERVER user's (lsk-server.sh errors), as are lsk-server's, the gate's and Lanstoke's own (peer=_system)
ERRORS_KINDS = ("ERROR", "FAIL", "REFUSE")
ERRORS_N, ERRORS_N_MAX = 10, 30                 # entries errors lists: by default, at most
ERRORS_H, ERRORS_H_MAX = 24, 720                # hours it looks back: by default, at most
ERRORS_LINE_MAX = 200                           # bytes of an entry's line, its newline counted: 10 within M-1's 2,000
ERRORS_WORDS_MAX, ERRORS_MSG_MAX = 60, 120      # characters of the job's words and of its message, within that
ERRORS_ARG = re.compile(r"^(since=)?([0-9]{1,4})$")
ERRORS_READ_MAX = 10 * 2**20                    # bytes of errors.log and errors.log.1 (its last, rotated) read at most
# an entry as settings.elog writes it, read from its line's start: the peer lsk-job wrote (never text from the job),
# the job's id, its words (a string literal) and the message, its lines joined by ' | '
ERR_ENTRY = re.compile(r"^([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}) lsk-job ([A-Z]{1,12}) "
                       r"peer=([A-Za-z0-9._-]{1,64}) who=[^ ]* (?:id=([0-9]{8}-[0-9]{6}-[a-z-]{1,24}-[0-9]{1,10}) )?"
                       r"job=('[^'\\]*(?:\\.[^'\\]*)*'|\"[^\"\\]*(?:\\.[^\"\\]*)*\"): (.*)$")
FAIL_LOG = re.compile(r"/logs/([0-9]{8}-[0-9]{6}-[a-z-]{1,24}-[0-9]{1,10})\.log\b")    # a FAIL's job log names its id
UNSHOWN = re.compile("[\x00-\x1f\x7f-\x9f\u2028\u2029]")    # a character that moves the cursor or ends a line


def log_tail(path, n):
    """(the last n bytes of a file, from a line's start; whether it was there; whether more of it was left unread)."""
    try:
        with open(path, "rb") as f:
            size = f.seek(0, os.SEEK_END)
            f.seek(max(size - n, 0))
            data = f.read(n)
    except OSError:
        return b"", False, False
    if size <= n:
        return data, True, False
    return (data[data.find(b"\n") + 1:] if b"\n" in data else b""), True, True


def error_entries(since):
    """Each entry lsk-job wrote into logs/errors.log since that time (and before it, as read), oldest first: (time,
    kind, peer, label, job id, words, message); and, when older entries may have been there and were not read while
    what was read does not reach back to since, (the time of the oldest entry read, why: "cut" when ERRORS_READ_MAX
    stopped the read, "rotated" when the log was rotated and older logs are gone), else None. errors.log.1, where settings.elog moves the log past ERRLOG_MAX, is read too when
    errors.log does not reach back to since; the two ERRORS_READ_MAX bytes at most, their ends. A line ends at a newline alone (never at another break a message might
    hold) and is read from its start: an indented line (a traceback, a job's last lines) and another writer's entry
    are none. label: the words' second, owner=<label>, as dispatch.take_owner took it (not in jobs, whose owner= is
    its own word); the words are shown without it."""
    out, room, why = [], ERRORS_READ_MAX, None
    for name in ("errors.log", "errors.log.1"):
        data, there, cut = log_tail(settings.LOGS / name, room)
        room -= len(data)
        out = parse_entries(data) + out
        # the read stopped at ERRORS_READ_MAX; or a log rotated: an older one may have gone before it
        why = "cut" if cut else "rotated" if name == "errors.log.1" and there else None
        if (out and out[0][0] <= since) or cut:
            break
    return out, ((out[0][0], why) if out and why and out[0][0] > since else None)


def parse_entries(data):
    """The entries of errors.log's bytes (error_entries)."""
    out = []
    for raw in data.split(b"\n"):
        m = ERR_ENTRY.match(raw.decode(errors="replace"))
        if not m:
            continue
        try:
            words = str(ast.literal_eval(m.group(5)))
        except (ValueError, SyntaxError, MemoryError, RecursionError):
            words = ""
        w, label = words.split(" "), ""
        if len(w) >= 2 and w[0] != "jobs" and (o := jobio.OWNER_WORD.match(w[1])):
            label, w = o.group(1), [w[0], *w[2:]]
        jid = m.group(4) or ((f := FAIL_LOG.search(m.group(6))) and f.group(1)) or ""
        out.append((m.group(1), m.group(2), m.group(3), label, jid, " ".join(w), m.group(6)))
    return out


def plain(text):
    """Text of errors.log as a CLIENT may read it: cut where a path under this host's home or Lanstoke's home (as written
    and resolved) or a traceback starts; a character that moves the cursor or ends a line as '?'."""
    marks = {"Traceback (most recent call last)"}
    for p in (settings.HOME, settings.LSK):
        marks |= {q.rstrip("/") for q in (str(p), os.path.realpath(p)) if len(q.rstrip("/")) > 1}
    cut = min([i for i in (text.find(k) for k in marks) if i >= 0] + [len(text)])
    return UNSHOWN.sub("?", text[:cut]).rstrip()


def clip(text, n):
    """text cut to at most n bytes of UTF-8, never inside a character."""
    return text.encode()[:max(n, 0)].decode(errors="ignore")


def error_line(e):
    """An entry as errors shows it: '<MM-DD HH:MM> <KIND> <words> | <the message's first line>[ job=<job-id>]', at most
    ERRORS_LINE_MAX bytes with its newline (M-1): the message keeps the room it needs first, the words a third of it."""
    t, kind, _, _, jid, words, msg = e
    head, tail = f"{t[5:16]} {kind} ", f" job={jid}" if jid else ""
    words, msg = plain(words)[:ERRORS_WORDS_MAX], plain(msg.split(" | ", 1)[0])[:ERRORS_MSG_MAX]
    room = ERRORS_LINE_MAX - 1 - len(f"{head} | {tail}".encode())
    wb, mb = len(words.encode()), len(msg.encode())
    if wb + mb > room:
        words = clip(words, max(room - mb, min(wb, room // 3)))
        msg = clip(msg, room - len(words.encode()))
    return f"{head}{words} | {msg}{tail}"


def errors_view(a):
    """errors mine|client [<n>] [since=<hours>] (M-12): the caller's own refusals, failures and crashes in errors.log, the
    newest first, one line each (error_line). mine: those of its session's label (the request's owner=<label>, which
    lsk-client.sh sends with errors mine); client: all of this CLIENT's. By the peer lsk-job wrote, never by text from a
    job: never another CLIENT's entry, one without a CLIENT, a traceback or a path under this host's home."""
    usage = (f"usage: errors mine|client [<n>: 1 to {ERRORS_N_MAX}, {ERRORS_N}] "
             f"[since=<hours>: 1 to {ERRORS_H_MAX}, {ERRORS_H}]")
    if not a or a[0] not in ERRORS_WORDS[:2] or len(a) > 3:
        raise jobio.Refuse(usage)
    got = {}
    for w in a[1:]:
        m = ERRORS_ARG.match(w)
        key = "h" if m and m.group(1) else "n"
        if not m or key in got or not 1 <= int(m.group(2)) <= (ERRORS_H_MAX if key == "h" else ERRORS_N_MAX):
            raise jobio.Refuse(usage)
        got[key] = int(m.group(2))
    n, hours = got.get("n", ERRORS_N), got.get("h", ERRORS_H)
    if a[0] == "mine" and not settings.OWNER:
        raise jobio.Refuse("errors mine: no label came with it (lsk-client.sh sends this session's: LSK_OWNER); "
                           "errors client: all of this CLIENT's")
    since = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(time.time() - hours * 3600))
    rows, (entries, short) = [], error_entries(since)
    for e in reversed(entries):
        if e[1] in ERRORS_KINDS and e[2] == settings.PEER and e[0] >= since and (a[0] == "client" or e[3] == settings.OWNER):
            rows.append(error_line(e))
            if len(rows) == n:
                break
    # what was read does not reach back that far, and older entries may have gone (rotated) or were not read (beyond
    # ERRORS_READ_MAX): said, never "none in the last <hours> h" for what was not read
    when, why = short or ("", None)
    older = f"older entries not read ({ERRORS_READ_MAX >> 20} MB)" if why == "cut" else "errors.log keeps nothing older"
    if rows and short and len(rows) < n:
        rows.append(f"(errors.log reaches back to {when[5:16]} only)" if why == "rotated" else
                    f"(errors.log read back to {when[5:16]} only: {older})")
    jobio.say("\n".join(rows) or f"no errors of {'owner=' + settings.OWNER if a[0] == 'mine' else 'yours'} "
                                  + (f"since {when[5:16]} ({older})" if short else f"in the last {hours} h"))


def errors_line():
    """status's line (M-12): the refusals, failures and crashes of the last 24 h, by kind: the caller's, and all CLIENTs'
    (never this host's own user's or Lanstoke's own); errors lists the caller's."""
    since = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(time.time() - 24 * 3600))
    yours, every = dict.fromkeys(ERRORS_KINDS, 0), dict.fromkeys(ERRORS_KINDS, 0)
    for t, kind, peer, *_ in error_entries(since)[0]:
        if t >= since and kind in ERRORS_KINDS:
            yours[kind] += peer == settings.PEER
            every[kind] += peer not in ("local", "_system")
    return (f"errors 24h: yours {' '.join(f'{k} {yours[k]}' for k in ERRORS_KINDS)}; "
            f"all CLIENTs {' '.join(f'{k} {every[k]}' for k in ERRORS_KINDS)} (errors mine|client)")
