# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""What moves while a job runs (W-1, W-2): the progress measures (the SDK tool's runner uses them too), a thread in
each job that reads them (Watch), its progress file jobs/<id>.progress, and the quiet lines (LSK_WATCH)."""
import json
import os
import re
import threading
import time
from pathlib import Path

from . import settings, jobio, changes


# ----------------------------------------------------------------- progress measures
# Each on its own, holding no job's state: the caller keeps what it read last and compares. A count that cannot be
# read is unknown (None), never quiet. Processes are keyed by (pid, start ticks): a reused pid is a new process.
CLK_TCK = os.sysconf("SC_CLK_TCK")


def tree_bytes(paths):
    """(bytes, files, newest mtime) under the folders paths (a path that is a file: its own size), following no link:
    what a download wrote so far."""
    n = files = 0
    newest = 0.0
    for top in paths:
        try:
            st = os.lstat(top)
            if not os.path.isdir(top) or os.path.islink(top):
                if os.path.isfile(top) and not os.path.islink(top):
                    n, files, newest = n + st.st_size, files + 1, max(newest, st.st_mtime)
                continue
        except OSError:
            continue
        for root, _, names in os.walk(top):                  # never follows a link below top
            for name in names:
                try:
                    st = os.lstat(os.path.join(root, name))
                except OSError:
                    continue
                n, files, newest = n + st.st_size, files + 1, max(newest, st.st_mtime)
    return n, files, newest


def stat_fields(pid):
    """The fields of /proc/<pid>/stat after the name (fields[0] is field 3 of proc(5)), or None when it is gone."""
    try:
        with open(f"/proc/{int(pid)}/stat", "rb") as f:
            s = f.read()
        return s[s.rindex(b")") + 2:].split()
    except (OSError, ValueError):
        return None


def session_procs(sid):
    """[(pid, start time in clock ticks)] of the processes of session sid: a tool started with start_new_session and
    all it started that kept the session. The start time tells a reused pid from the process it had before."""
    found = []
    for d in os.listdir("/proc"):
        if not d.isdigit():
            continue
        x = stat_fields(d)
        try:
            if x and int(x[3]) == sid:
                found.append((int(d), int(x[19])))
        except (ValueError, IndexError):
            continue
    return found


def tree_procs(pid, ticks=None):
    """[(pid, start ticks)] of a process and every process below it (the children files of each of its threads): what
    a box's or an AVD's first process runs, also across a PID namespace (bwrap) and a session of its own. Empty when
    pid is gone, or (ticks) is another process now."""
    x = stat_fields(pid)
    try:
        if not x or (ticks is not None and int(x[19]) != ticks):
            return []
        found, todo, seen = [], [int(pid)], set()
    except (ValueError, IndexError):
        return []
    while todo and len(seen) < 4096:
        p = todo.pop()
        if p in seen:
            continue
        seen.add(p)
        f = stat_fields(p)
        if not f:
            continue
        try:
            found.append((p, int(f[19])))
        except (ValueError, IndexError):
            continue
        todo += jobio.child_pids(p)
    return found


def session_writes(sid):
    """{(pid, start ticks): (write_bytes, parent pid)} of each process of session sid whose /proc/<pid>/io can be read:
    the bytes it sent toward storage (a reaped child's count goes to its parent). Pipes, sockets and reads are not in
    it: a tool that redraws its progress line or polls /proc writes none. None when no process's count could be read:
    unknown, never quiet."""
    return proc_writes(session_procs(sid))


def proc_writes(procs):
    """{(pid, start ticks): (write_bytes, parent pid)} of those of procs whose /proc/<pid>/io can be read, and that are
    still the process of that start time once read (a pid taken again is another process); None for none."""
    got = {}
    for pid, start in procs:
        try:
            with open(f"/proc/{pid}/io") as f:
                wb = next(int(v) for k, _, v in (line.partition(":") for line in f) if k == "write_bytes")
        except (OSError, ValueError, StopIteration):
            continue
        x = stat_fields(pid)
        try:
            if x and int(x[19]) == start:
                got[(pid, start)] = (wb, int(x[1]))
        except (ValueError, IndexError):
            continue
    return got or None


def writes_delta(before, after):
    """Bytes written between two session_writes counts: each process's growth (one new since before: all it wrote),
    a count that fell as 0. A process gone since before was reaped, and its count moved to its parent's: when that
    parent is in both counts, what the child had then (counted already) is taken off the parent's growth."""
    growth = {k: max(0, v[0] - before[k][0]) if k in before else v[0] for k, v in after.items()}
    key_of = {k[0]: k for k in before}
    for k, (wb, ppid) in before.items():
        parent = key_of.get(ppid)
        if k not in after and parent in growth:
            growth[parent] = max(0, growth[parent] - wb)
    return sum(growth.values())


def shown(text, nbytes):
    """Text for a state line: printable characters only (ESC, U+0085 and U+2028 become spaces), at most nbytes of
    UTF-8, cut at a character's end (a cut by characters let 120 of them be 480 bytes)."""
    return "".join(c if c.isprintable() else " " for c in str(text)).encode()[:nbytes].decode(errors="ignore")


def shown_words(text, nbytes):
    """shown(text, nbytes), but a text too long ends at a whole word, with "…" (3 bytes) after it: never a word cut in
    two (seen: "... and an AVD and a bui)")."""
    whole = shown(text, len(str(text).encode()))
    if len(whole.encode()) <= nbytes:
        return whole
    cut = shown(whole, max(0, nbytes - 3))
    if " " in cut and not whole.encode()[len(cut.encode()):].startswith(b" "):
        cut = cut.rsplit(" ", 1)[0]
    return cut.rstrip(" ,;:(") + "…"


def new_output(seen, chunk):
    """(the last segment of chunk's output, whether any segment differs from the one before): a progress bar drawn
    again with \r unchanged is no news. seen: the last segment the caller saw."""
    moved = False
    for s in (x.strip() for x in re.split(rb"[\r\n]", chunk)):
        if s and s != seen:
            seen, moved = s, True
    return seen, moved


def cpu_ticks(procs):
    """{(pid, start ticks): CPU clock ticks} of procs, each its own (utime + stime), for those still there with the same
    start ticks. Never its reaped children's (cutime, cstime): a child seen running was counted then, and would count
    again once reaped. A child that lives only between two measures is not counted; its writes are (its parent's)."""
    got = {}
    for pid, start in procs:
        x = stat_fields(pid)
        try:
            if x and int(x[19]) == start:
                got[(pid, start)] = int(x[11]) + int(x[12])
        except (ValueError, IndexError):
            continue
    return got


def starved(procs):
    """(why procs cannot move now, or ''; their threads' run-queue waits): one waits for a disk or the like (state D).
    The waits (/proc/<pid>/task/<tid>/schedstat, ns), compared with the last measure's (wait_delta), tell a job that
    waited for a CPU for at least WAIT_MIN of the time. Such a job is starved by the host, not quiet."""
    waits = {}
    for pid, start in procs:
        x = stat_fields(pid)
        if not x or x[19] != str(start).encode():
            continue
        if x[0] == b"D":
            return "waiting for the disk (state D)", {}
        try:
            for tid in os.listdir(f"/proc/{pid}/task"):
                with open(f"/proc/{pid}/task/{tid}/schedstat") as f:
                    waits[(pid, start, tid)] = int(f.read().split()[1])
        except (OSError, ValueError, IndexError):
            continue
    return "", waits


def wait_delta(before, after):
    return sum(max(0, v - before.get(k, v)) for k, v in after.items()) / 1e9


OWN_NETNS = None


def netns(pid):
    try:
        return os.stat(f"/proc/{int(pid)}/ns/net").st_ino
    except (OSError, ValueError):
        return None


def net_bytes(procs):
    """{(network namespace, pid, start ticks): IP bytes in and out} of the namespaces of procs that are not lsk-job's own
    (a box's or an AVD's network of its own, LSK_NETWORK=own): their IpExt InOctets + OutOctets, loopback included,
    read through the first process of each that is still the process of its start time once read (the key holds it:
    a namespace's inode taken again by another counts from there). A process on this host's network is not counted
    (its bytes are every program's)."""
    global OWN_NETNS
    if OWN_NETNS is None:
        OWN_NETNS = netns(os.getpid())
    got, done = {}, set()
    for pid, start in procs:
        ns = netns(pid)
        if ns is None or ns == OWN_NETNS or ns in done:
            continue
        try:
            lines = Path(f"/proc/{pid}/net/netstat").read_text().splitlines()
            n = None
            for head, vals in zip(lines[::2], lines[1::2]):
                if head.startswith("IpExt:"):
                    d = dict(zip(head.split()[1:], vals.split()[1:]))
                    n = int(d["InOctets"]) + int(d["OutOctets"])
            x = stat_fields(pid)
            if n is None or not x or int(x[19]) != start:
                continue
        except (OSError, ValueError, KeyError, IndexError):
            continue
        done.add(ns)
        got[(ns, pid, start)] = n
    return got


# ----------------------------------------------------------------- a job's watcher
WATCH_EVERY_S = 10        # measured this often (a quarter of the quiet limit when that is shorter); the progress file too
CPU_MIN = 0.05            # CPU, as a share of one core over a measure, that counts as moving
WRITE_MIN = 64 * 1024     # bytes written toward storage between two measures that count
NET_MIN = 64 * 1024       # IP bytes of the job's own network namespace between two measures that count
WAIT_MIN = 0.5            # a run-queue wait of this share of a measure, in all: starved
LAST_MAX = 160            # bytes of the last output line kept (printable characters only)
TESTS_EVERY_S = 15        # a Gradle build's TEST-*.xml are counted this often (M-5)
FAILED_NEWS = 5           # failures that are news to state after=<cursor> each (M-5); after them, each tenth only
# AGP's own line while connected tests run (Gradle's plain console), one a device: "<device> Tests 26/209 completed.
# (3 skipped) (0 failed)" (read in real job logs: printed as the count moves, not at every test)
AGP_TESTS = re.compile(rb"^(.{0,120}?) ?Tests ([0-9]{1,7})/([0-9]{1,7}) completed\. \(([0-9]{1,7}) skipped\) "
                       rb"\(([0-9]{1,7}) failed\)")


class AgpFold:
    """AGP's count lines in a Gradle run's answer (M-5). AGP may print one at every test (a real run of 209 tests
    printed 36): the answer shows a device's first, the first in each further fifth of its total (4 at most), and its
    last, held until that device's run ends (Gradle's `Finished N tests on <device>` or `Tests on <device> failed`, or
    a line of another run on it: another total, a lower count) or the Gradle run does: 6 lines a device's run at most,
    for 16 devices; more devices, and every other line, pass as they are. The job's log, and so job.log and the
    watcher's count, keep every line. Whole lines only: a chunk's unfinished line waits for the next chunk (or a line
    lsk-job says, or the run's end); one longer than 256 bytes passes."""
    PARTS, DEVICES, WAIT_MAX = 5, 16, 256

    def __init__(self):
        self.tail, self.devs, self.lone_lf = b"", {}, False

    def feed(self, data):
        buf = self.tail + data
        cut = max(buf.rfind(b"\n"), buf.rfind(b"\r"))
        whole, self.tail = buf[:cut + 1], buf[cut + 1:]
        if len(self.tail) > self.WAIT_MAX:
            whole, self.tail = buf, b""
        return b"".join(self.line(x) for x in whole.splitlines(keepends=True))

    def unfinished(self):
        """The unfinished line held back, now (a line lsk-job says comes after it, as in the log)."""
        rest, self.tail = self.tail, b""
        return rest

    def end(self):
        """The run ended: each device's last count line held, then an unfinished line."""
        rest = b"".join(d["held"] for d in self.devs.values()) + self.tail
        self.devs, self.tail = {}, b""
        return rest

    def part(self, done, total):
        return min(done * self.PARTS // total, self.PARTS - 1) if total else 0

    def line(self, raw):
        if self.lone_lf:                               # the end of a held line whose \r came in the chunk before
            self.lone_lf = False
            if raw == b"\n":
                return b""
        text = raw.strip()
        m = AGP_TESTS.match(text)
        if not m:
            if text.startswith((b"Finished ", b"Tests on ")):     # a device's run ended: its last count line first
                ended = [k for k in self.devs if k and k in text]
                return b"".join(self.devs.pop(k)["held"] for k in ended) + raw
            return raw
        dev, done, total = m.group(1), int(m.group(2)), int(m.group(3))
        d = self.devs.get(dev)
        if d is not None and (total != d["total"] or done < d["done"]):     # another run on it, its end not seen
            held = self.devs.pop(dev)["held"]
            return held + self.line(raw)
        if d is None:
            if len(self.devs) >= self.DEVICES:
                return raw
            self.devs[dev] = {"part": self.part(done, total), "held": b"", "total": total, "done": done}
            return raw                                 # its first
        d["done"] = done
        if self.part(done, total) > d["part"]:
            d["part"], d["held"] = self.part(done, total), b""
            return raw
        d["held"] = text + b"\n"
        self.lone_lf = raw.endswith(b"\r")
        return b""


def quiet_s():
    """LSK_WATCH_QUIET_MIN in seconds: at least 1 minute (a value that is no number above 0: 10 minutes). A test setup
    sets seconds instead, LSK_WATCH_QUIET_S, in the environment only (lsk-server's, which its jobs get): never read
    from lsk.local.conf, so no CLIENT's words and no file can make the watcher say quiet within seconds."""
    try:
        t = float(os.environ.get("LSK_WATCH_QUIET_S", ""))
        if 0 < t < 1e8:
            return t
    except ValueError:
        pass
    try:
        v = float(settings.CONF["LSK_WATCH_QUIET_MIN"])
    except ValueError:
        v = 0
    return (max(1.0, v) if 0 < v < 1e6 else 10.0) * 60


def span(secs):
    """5m10s, 42s, 1h03m."""
    s = int(secs)
    return f"{s // 3600}h{s % 3600 // 60:02d}m" if s >= 3600 else f"{s // 60}m{s % 60}s" if s >= 60 else f"{s}s"


def progress_path(jid):
    return settings.JOBS / f"{jid}.progress"


class Ticker:
    """A thread that calls sample() every interval() seconds, and once at start() and at end() (a short run has those
    two). A sample that fails is no sample, never the job's failure: neither the thread's nor those two."""
    every_s = 10

    def __init__(self):
        self.stop, self.thread, self.t0, self.secs = threading.Event(), None, 0.0, 0.0

    def interval(self):
        return self.every_s

    def sample(self):
        pass

    def run(self):
        while not self.stop.wait(self.interval()):
            self.safe_sample()

    def safe_sample(self):
        try:
            self.sample()
        except Exception as e:                        # noqa: BLE001
            if not getattr(self, "logged", False):    # once: a fault that stays would log every measure
                self.logged = True
                settings.elog("ERROR", f"{type(self).__name__}: a sample failed ({e!r}); the run goes on (logged once)")

    def start(self):
        self.t0 = time.monotonic()
        self.safe_sample()
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.thread.start()
        return self

    def end(self):
        """The last sample (once; nothing when it never started)."""
        if not self.thread or self.stop.is_set():
            return
        self.stop.set()
        self.thread.join(timeout=5)
        self.safe_sample()
        self.secs = time.monotonic() - self.t0


class Phase:
    def __init__(self, name, watched, procs, folders, output, probe=None):
        self.name, self.watched, self.procs, self.folders, self.output = name, watched, procs, list(folders), output
        self.probe = probe            # a function that returns the phase's test counts, called every TESTS_EVERY_S
        self.t0 = time.monotonic()


def unmoved(ph):
    """What a quiet phase showed none of: no new output, CPU, disk writes or network."""
    seen = ["new output"] * ph.output + ["CPU", "disk writes", "network"] + ["files"] * bool(ph.folders)
    return f"no {', '.join(seen[:-1])} or {seen[-1]}"


class Watch(Ticker):
    """A job's watcher: in each watched phase, whether anything of it moved since the last measure: a new distinct
    output segment, CPU, bytes written toward storage, IP bytes of its own network, bytes under its folders. A process
    in state D, or waiting for a CPU, is starved, not quiet; a phase whose processes cannot be found is unknown, never
    quiet. Nothing moving for LSK_WATCH_QUIET_MIN: one line (quiet: ...), and one more when it moves again
    (LSK_WATCH=warn, the default); never a stop. Writes jobs/<id>.progress whole at each measure; finish() returns
    the phases (seconds, longest quiet gap) for the job's record and removes the file."""

    def __init__(self, jid, kind):
        super().__init__()
        self.jid, self.kind, self.lock, self.wlock = jid, kind, threading.RLock(), threading.Lock()
        self.cur = Phase("start", False, None, (), False)
        self.phases = {}                       # name -> {"s": seconds in it, "quiet": its longest quiet gap}
        self.seg, self.out_at, self.outs, self.last = b"", 0.0, 0, ""
        self.moved_at, self.moved_why, self.mstate, self.why = time.monotonic(), "start", "waiting", ""
        self.warned, self.quiets, self.changed = False, 0, time.monotonic()
        self.prev, self.tick_at = None, time.monotonic()
        self.totals = {"cpu_s": 0.0, "write_mb": 0.0, "net_mb": 0.0, "disk_mb": 0.0}
        self.tests, self.partial, self.agp, self.probed_at = None, b"", {}, 0.0      # M-5: the run's tests so far
        self.queue = None                                  # M-9: its place in a line while it stands in one
        self.task, self.agp_key, self.xml = b"", None, None     # the last Gradle task named; AGP's latest; TEST-*.xml
        self.probe_failed = False

    def interval(self):
        return max(0.05, min(WATCH_EVERY_S, quiet_s() / 4))

    # ---- what the job tells it
    def saw(self, chunk):
        with self.lock:
            seg, moved = new_output(self.seg, chunk)
            if moved:
                self.seg, self.out_at, self.outs = seg, time.monotonic(), self.outs + 1
                self.last = shown(seg.decode(errors="replace"), LAST_MAX)
            if self.cur.probe:                     # a Gradle build's phase only, never a guest's own output
                self.agp_lines(chunk)

    def agp_lines(self, chunk):
        """AGP's count lines in Gradle's output (M-5), whole lines only (a chunk may end inside one). Each run of
        connected tests counts apart, by the Gradle task named last (> Task) and the device: a second module's run on
        the same device never replaces the first's. A line that names another task than its run's (--parallel prints
        tasks between) continues the open run of its device with the same total, at that count or below; a device's
        runs close at Gradle's Finished N tests on <device> or Tests on <device> failed."""
        data = self.partial + chunk
        cut = max(data.rfind(b"\n"), data.rfind(b"\r"))
        whole, self.partial = data[:cut + 1], data[cut + 1:][-4096:]
        if b"> Task " not in whole and b" completed. (" not in whole and b" tests on " not in whole \
                and b"Tests on " not in whole:
            return
        now, seen = time.monotonic(), False
        for line in re.split(rb"[\r\n]", whole):
            line = line.strip()
            if line.startswith(b"> Task :"):
                self.task = line.split()[2][:200]
            elif line.startswith((b"Finished ", b"Tests on ")):
                for e in self.agp.values():
                    if e["open"] and e["dev"] and e["dev"] in line:
                        e["open"] = False
            elif m := AGP_TESTS.match(line):
                dev, c = m.group(1), [int(x) for x in m.group(2, 3, 4, 5)]
                k = self.agp_run(dev, c[0], c[1])
                if k is None:
                    continue
                e = self.agp[k]
                if e["c"][0] != c[0] or e["c"][3] != c[3]:
                    e["mono"] = now
                e["c"], self.agp_key, seen = c, k, True
        if seen:
            self.compose(now)

    def agp_run(self, dev, done, total):
        """The key (task, device, n) of the run a count line belongs to; a new run (64 at most, else None)."""
        open_runs = [k for k, e in self.agp.items() if e["open"] and k[1] == dev and e["c"][1] == total
                     and e["c"][0] <= done]
        if mine := [k for k in open_runs if k[0] == self.task]:
            return mine[-1]
        if open_runs:
            return max(open_runs, key=lambda k: self.agp[k]["mono"])
        if len(self.agp) >= 64:
            return None
        n = 1 + max((k[2] for k in self.agp if k[:2] == (self.task, dev)), default=0)
        self.agp[(self.task, dev, n)] = {"dev": dev, "open": True, "c": [0, total, 0, 0], "mono": time.monotonic()}
        return (self.task, dev, n)

    def compose(self, now):
        """The tests state shows (lock held): the counts of the task whose AGP line came last (its devices' latest
        runs, summed), with failed_all, every failure so far (each run's, the TEST-*.xml's) when more; with no AGP
        line, the TEST-*.xml's counts."""
        old = self.tests or {}
        if not self.agp:
            if self.xml:
                self.tests = dict(self.xml, moved_mono=now if old.get("done") != self.xml.get("done")
                                  else old.get("moved_mono", now))
            return
        task, latest = self.agp_key[0], {}
        for k in sorted(self.agp):
            if k[0] == task:
                latest[k[1]] = self.agp[k]                 # a device's latest run of that task
        done, total, skipped, failed = (sum(e["c"][i] for e in latest.values()) for i in range(4))
        failed_all = sum(e["c"][3] for e in self.agp.values()) + ((self.xml or {}).get("failed") or 0)
        self.tests = {"done": done, "total": total, "skipped": skipped, "failed": failed,
                      "moved_mono": max(e["mono"] for e in latest.values()),
                      **({"failed_all": failed_all} if failed_all > failed else {})}
        was_all = old.get("failed_all", old.get("failed", 0))
        if failed_all != was_all and failed_all <= FAILED_NEWS or old.get("total") != total \
                or tenth(old.get("done", 0), total) != tenth(done, total):
            self.changed = now                             # news for state after=: a failure, another tenth, a run

    def set_tests(self, counts, news=False):
        """The run's test counts as its job reads them (am instrument's status lines): into the progress file at its
        next write; news (a failure, another tenth): a change state after=<cursor> lists."""
        with self.lock:
            self.tests = dict(counts)
            if news:
                self.changed = time.monotonic()

    def set_queue(self, info):
        """Its place in a line ({kind, pos, of}; None once out of it): a change state after=<cursor> lists."""
        with self.lock:
            if info == self.queue:
                return
            self.queue, self.changed = (dict(info) if info else None), time.monotonic()
        self.write()

    def enter(self, ph):
        """Make ph the current phase (said lines and the phase's change stay apart: under the say lock); returns the
        phase it replaced."""
        with jobio.SAY_LOCK, self.lock:
            old = self.close_phase()
            self.cur, self.prev, self.warned = ph, None, False
            self.moved_at = self.tick_at = ph.t0 = time.monotonic()
            self.mstate = "moving" if ph.watched else "waiting"
            self.changed = ph.t0
        self.write()
        return old

    def close_phase(self):
        """Count the current phase's time (its longest quiet gap was counted at each measure)."""
        ph = self.cur
        d = self.phases.setdefault(ph.name, {"s": 0.0, "quiet": 0.0})
        d["s"] = round(d["s"] + time.monotonic() - ph.t0, 1)
        if ph.watched:
            d["watched"] = True
            d["quiet"] = round(max(d["quiet"], time.monotonic() - self.moved_at), 1)
        return ph

    # ---- each measure
    def procs_of(self, ph):
        """The phase's processes now ((pid, start ticks)), or None when it names none."""
        if ph.procs is None:
            return None
        found = set()
        for spec in (ph.procs() if callable(ph.procs) else ph.procs):
            how, pid, ticks = (spec + (None,))[:3]
            found.update(session_procs(pid) if how == "session" else tree_procs(pid, ticks))
        return sorted(found)

    def sample(self):
        now = time.monotonic()
        with self.lock:
            ph = self.cur
        if ph.watched:
            self.measure(ph, now)
        if ph.probe and now - self.probed_at >= TESTS_EVERY_S:
            self.probed_at = now
            try:
                counts = ph.probe()                         # TEST-*.xml so far (M-5); AGP's own lines come first
            except Exception as e:                          # noqa: BLE001  a count that fails is none, never a lost write
                counts = None
                if not self.probe_failed:
                    self.probe_failed = True
                    settings.elog("ERROR", f"{type(self).__name__}: a test count failed ({e!r}); the run goes on "
                                           "(logged once)")
            with self.lock:
                if counts and self.cur is ph:              # kept apart from AGP's counts: its failures count in all
                    self.xml = dict(counts)
                    self.compose(now)
        self.write()

    def measure(self, ph, now):
        procs = self.procs_of(ph)
        cur = {"cpu": cpu_ticks(procs or []), "writes": proc_writes(procs or []), "net": net_bytes(procs or []),
               "disk": tree_bytes(ph.folders)[0] if ph.folders else None}
        prev, secs = self.prev, max(1e-3, now - self.tick_at)
        moved, known = [], ph.output or bool(procs) or bool(ph.folders)
        with self.lock:
            if ph.output and self.out_at > self.tick_at:
                moved.append("output")
        if prev is not None:
            cpu = sum(max(0, v - prev["cpu"].get(k, 0)) for k, v in cur["cpu"].items()) / CLK_TCK
            self.totals["cpu_s"] += cpu
            if cpu >= CPU_MIN * secs:
                moved.append(f"cpu {cpu / secs * 100:.0f}%")
            if cur["writes"] is not None and prev["writes"] is not None:
                wb = writes_delta(prev["writes"], cur["writes"])
                self.totals["write_mb"] += wb / 1e6
                if wb >= WRITE_MIN:
                    moved.append(f"disk writes {wb / 1e6:.1f} MB")
            nb = sum(max(0, v - prev["net"].get(k, v)) for k, v in cur["net"].items())
            self.totals["net_mb"] += nb / 1e6
            if nb >= NET_MIN:
                moved.append(f"network {nb / 1e6:.1f} MB")
            if cur["disk"] is not None and prev["disk"] is not None and cur["disk"] != prev["disk"]:
                self.totals["disk_mb"] += max(0, cur["disk"] - prev["disk"]) / 1e6
                moved.append("files")
        hungry, waits = ("", {}) if moved or not procs else starved(procs)
        if not hungry and prev is not None and prev.get("waits") and waits \
                and wait_delta(prev["waits"], waits) >= WAIT_MIN * secs:
            hungry = "waiting for a CPU"
        cur["waits"] = waits
        if procs is not None and not procs:
            known = False                                  # its processes cannot be found: never quiet
        quiet = again = ""
        with jobio.SAY_LOCK, self.lock:
            if self.cur is not ph:                         # the phase changed meanwhile: measured from there
                return
            gap = now - self.moved_at
            if moved or hungry or not known or prev is None:
                d = self.phases.setdefault(ph.name, {"s": 0.0, "quiet": 0.0})
                d["quiet"] = round(max(d["quiet"], gap), 1)
                if moved and self.warned:
                    again = f"{ph.name} was quiet for {span(gap)}; now {', '.join(moved)}"
                    self.warned, self.changed = False, now
                self.moved_at = now
                self.moved_why = ", ".join(moved) or self.moved_why
                self.mstate = "moving" if moved or prev is None else "starved" if hungry else "unknown"
                self.why = hungry or ("its processes cannot be found" if not known else "")
            else:
                self.mstate, self.why = "moving", ""
                if gap >= quiet_s() and not self.warned:
                    self.warned, self.quiets, self.changed = True, self.quiets + 1, now
                    quiet = self.quiet_text(ph, gap, now)
                if self.warned:
                    self.mstate = "quiet"
            self.prev, self.tick_at = cur, now
            if settings.CONF["LSK_WATCH"] != "off":            # each line under 200 bytes
                if quiet:
                    jobio.say(f"quiet: {quiet[:180]}")
                if again:
                    jobio.say(f"moving again: {again[:170]}")

    def quiet_text(self, ph, gap, now):
        """What the quiet line says after 'quiet: '."""
        last = f"; last output {span(now - self.out_at)} ago: {self.last}" if self.out_at and self.last else ""
        return f"{span(gap)} in {ph.name}: {unmoved(ph)}{last}"

    def snapshot(self):
        """What the progress file holds (monotonic times: comparable within this boot only)."""
        with self.lock:
            ph = self.cur
            return {"id": self.jid, "kind": self.kind, "peer": settings.PEER, "boot_id": jobio.boot_id(),
                    "mono": time.monotonic(), "phase": ph.name, "phase_mono": ph.t0, "watched": ph.watched,
                    "state": self.mstate, "why": self.why, "moved_mono": self.moved_at, "moved": self.moved_why,
                    "warned": self.warned, "quiets": self.quiets, "changed_mono": self.changed,
                    "out_mono": self.out_at, "outputs": self.outs, "last": self.last,
                    "unmoved": unmoved(ph) if self.mstate == "quiet" else "",
                    "totals": {k: round(v, 2) for k, v in self.totals.items()},
                    "phases": {k: dict(v) for k, v in self.phases.items()},
                    **({"tests": dict(self.tests)} if self.tests else {}),
                    **({"queue": dict(self.queue)} if self.queue else {})}

    def write(self):
        """The progress file, written whole; one writer at a time (the job's thread and this one share a tmp name)."""
        with self.wlock:
            if self.cur.name == "end":
                return
            snap = self.snapshot()
            try:
                jobio.write_record(progress_path(self.jid), snap)
            except OSError:
                pass
            changes.on_progress(snap)          # what a follower is told (M-3): from the same snapshot

    def finish(self):
        """Stop the thread; the phases (seconds, longest quiet gap) for the record; the progress file goes."""
        self.end()
        with self.wlock, jobio.SAY_LOCK, self.lock:          # write()'s order: wlock before lock
            self.close_phase()
            self.cur = Phase("end", False, None, (), False)
            phases = {k: dict(v) for k, v in self.phases.items()}
            progress_path(self.jid).unlink(missing_ok=True)
        return phases


CURRENT = None            # this job's watcher, from job_start to job_end


def begin(jid, kind):
    """Start this job's watcher (jobio.job_start); a watcher that cannot start is none, never the job's failure."""
    global CURRENT
    try:
        CURRENT = Watch(jid, kind).start()
    except Exception as e:                            # noqa: BLE001
        settings.elog("ERROR", f"watcher of {jid}: could not start ({e!r}); the job runs unwatched")
        CURRENT = None
    return CURRENT


def finish():
    """Stop it; the phases for the record (jobio.job_end), {} when none ran or its end failed: a watcher's error never
    changes the job's verdict."""
    global CURRENT
    w, CURRENT = CURRENT, None
    try:
        return w.finish() if w else {}
    except Exception as e:                            # noqa: BLE001
        settings.elog("ERROR", f"watcher of {w.jid}: its end failed ({e!r}); the job's verdict stands")
        progress_path(w.jid).unlink(missing_ok=True)
        return {}


def saw(chunk):
    """Output of what the job runs (jobio.tee, the SDK tool's runner): a new distinct segment is progress."""
    if CURRENT:
        CURRENT.saw(chunk)
        changes.on_output(chunk)                # its Gradle tasks, counted (M-3)


class phase:
    """with watch.phase(name, procs=..., folders=..., output=...): the job is in phase name until the block ends, then
    back in the one before (begin() and end() where a with block does not fit). watched=False: a wait, never quiet.
    procs: [("session", sid)] or [("tree", pid, start ticks)], or a function that returns such a list at each
    measure. Nothing without a watcher (a query, an order no job runs)."""

    def __init__(self, name, procs=None, folders=(), output=True, watched=True):
        self.ph = Phase(name, watched, procs, folders, output)
        self.old = None

    def begin(self):
        if CURRENT:
            self.old = CURRENT.enter(self.ph)
        return self

    def end(self):
        if CURRENT and self.old is not None and CURRENT.cur is self.ph:
            back = self.old
            CURRENT.enter(Phase(back.name, back.watched, back.procs, back.folders, back.output, back.probe))

    def __enter__(self):
        return self.begin()

    def __exit__(self, *a):
        self.end()


def set_phase(name, watched=False, procs=None, output=True, probe=None):
    """The job is in phase name from now on: a wait (watched=False: a queue, the report after a run, never quiet), or
    a run watched as phase() watches it; probe: a function that returns its test counts (M-5), called every
    TESTS_EVERY_S from the watcher's thread."""
    if CURRENT:
        CURRENT.enter(Phase(name, watched, procs, (), output if watched else False, probe))


def tests(counts, news=False):
    """This job's test counts as it reads them (M-5): {done, total, failed, skipped, now, now_mono, moved_mono}."""
    if CURRENT:
        CURRENT.set_tests(counts, news)


def queued(info):
    """This job's place in a line (M-9: {kind, pos, of}, as its QUEUED line says it); None once it left the line."""
    if CURRENT:
        CURRENT.set_queue(info)


def tenth(done, total):
    """Which tenth of total done is in (0 when total is not known)."""
    return done * 10 // total if total and done <= total else 0


def avd_procs(avd):
    """The processes of a running AVD of this host (its state record's first process and all below it), or []."""
    d = jobio.read_record(settings.EMUS / f"{avd}.json")
    return [("tree", d["pid"], d["ticks"])] if d and jobio.stamped(d) and jobio.rec_alive(d) else []


def run_s(phases):
    """The seconds of a job's watched phases (its runs, never a wait in a queue): what an ETA is made of."""
    return round(sum(v.get("s", 0) for v in phases.values() if v.get("watched")), 1)


def read_progress(jid):
    """A job's progress file as a dict (this boot's), or None."""
    d = jobio.read_record(progress_path(jid))
    return d if d and d.get("boot_id") == jobio.boot_id() else None


def progress_text(p, now=None):
    """(token, text) of a running job from its progress file: token moving|quiet|starved|unknown|waiting; quiet time
    counted now from the file's monotonic stamps, so a file that stopped being written reads unknown."""
    now = time.monotonic() if now is None else now
    if not p:
        return "unknown", "no progress file (its watcher has not written one)"
    age = now - p.get("mono", 0)
    ph = f"{p.get('phase', '?')} {span(now - p.get('phase_mono', now))}"
    if age > 3 * max(WATCH_EVERY_S, 1) + 5:
        return "unknown", f"{ph}; its watcher wrote nothing for {span(age)}"
    st = p.get("state", "unknown")
    if st == "waiting":
        q = p.get("queue") if isinstance(p.get("queue"), dict) else {}
        return "waiting", ph + (f" pos={q.get('pos')}/{q.get('of')} waits={q.get('kind')}"
                                if all(isinstance(q.get(k), int) for k in ("pos", "of")) and q.get("kind") in ("gradle", "emus")
                                else "")
    if st == "quiet":
        text = f"{ph}, quiet {span(now - p.get('moved_mono', now))}: {p.get('unmoved') or 'nothing moved'}"
    elif st in ("starved", "unknown"):
        text = f"{ph}, {st}: {p.get('why') or '?'}"
    else:
        text = f"{ph}, moved {span(now - p.get('moved_mono', now))} ago ({p.get('moved') or '?'})"
    if isinstance(p.get("tests"), dict) and (t := tests_text(p["tests"], now)):
        text += f"; {t}"
    if p.get("last"):
        text += (f"; last output {span(now - p['out_mono'])} ago" if p.get("out_mono") else "; last output") \
            + f": {shown(p['last'], 80)}"
    return st, text


def tests_text(t, now):
    """A running job's tests as state says them (M-5): 'tests=50/209 failed=1 now=<Class>#<method> for=3m10s'; for=
    how long the test that runs now has run, or, where its name is not known, since the count last moved; a Gradle
    build's connected tests: its running task's, with failed-all=<n> when its earlier runs or TEST-*.xml failed more.
    A Gradle build's TEST-*.xml so far: 'test-classes=212 tests=1840 failed=0'. '' when the counts are none."""
    num = lambda k: t.get(k) if isinstance(t.get(k), int) and t.get(k) >= 0 else None
    if num("done") is None:
        return ""
    text = (f"test-classes={num('classes')} " if num("classes") is not None else "") + f"tests={num('done')}" \
        + (f"/{num('total')}" if num("total") else "") + f" failed={num('failed') or 0}" \
        + (f" skipped={num('skipped')}" if num("skipped") else "") \
        + (f" failed-all={num('failed_all')}" if (num("failed_all") or 0) > (num("failed") or 0) else "")
    if isinstance(t.get("now"), str) and t["now"] and isinstance(t.get("now_mono"), (int, float)):
        text += f" now={shown(t['now'], 120)} for={span(now - t['now_mono'])}"
    elif isinstance(t.get("moved_mono"), (int, float)) and num("classes") is None:
        text += f" for={span(now - t['moved_mono'])}"
    return text
