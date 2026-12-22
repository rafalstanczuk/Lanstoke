# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""The line (M-9): a job that waits for a Gradle slot, or an avd start queue=<min> for an AVD slot, stands in line with a
ticket, and the oldest live ticket of its kind takes the next free slot: arrival order, never chance. Its place is said
in one QUEUED line per position; the queue query shows each line as the caller may see it."""
import errno
import fcntl
import json
import math
import os
import re
import stat
import statistics
import time

from . import settings, emu, jobio, jobs, locks, overview, reserve, store, watch


KINDS = ("gradle", "emus")
# queue/<kind>/<19 digits: CLOCK_MONOTONIC in ns, taken under the line's lock>-<job id>.json; written by lsk-job only
TICKET_NAME = re.compile(r"^([0-9]{19})-([0-9]{8}-[0-9]{6}-[a-z][a-z-]{0,30}-[0-9]{1,10})\.json$")
TICKET_MAX = 4096          # a ticket's bytes at most; a bigger file is no ticket
POLL_S = 1.0               # a job in line looks at its place this often
QUEUED_MAX = 200           # a QUEUED line's bytes at most, its newline counted (client/tests/answer-caps.tsv)
QUEUE_MAX = 500            # the queue answer's bytes at most (M-1's cap: answer-caps.tsv)
TMP_OLD_S = 3600           # a ticket's tmp file this old is a crash's: the reaper removes it
MINE = {}                  # this job's own ticket of each kind (its name), while it stands in line
TURN = set()               # the lines whose turn this job took (take_turn): its later tries pass them
PHASE = {}                 # the queue phase its wait in a line began (watch.phase), ended as it leaves that line
EMU_RETRY_S = 10           # the first AVD start in line tries again this often (and at once when an AVD stops)


def line_clock():
    """The line's clock (CLOCK_MONOTONIC: every process of this boot reads the same)."""
    return time.monotonic()


def line_pause(s):
    time.sleep(s)


def line_fd(kind):
    """A read fd of LSK/queue/<kind>/ (each folder made 0700 when missing), no link followed below LSK."""
    top = os.open(settings.LSK, os.O_RDONLY | os.O_DIRECTORY)
    try:
        return jobio.walk_dirs(top, ["queue", kind], 0o700)
    finally:
        os.close(top)


class Unread(dict):
    """A ticket that is there but could not be read now (a passing error: too many open files, no memory, a signal),
    or not yet past its grace: counted as live, and left alone (never JSON's: a ticket cannot say it is one)."""


# the errors that pass: a ticket that met one is read again at the next look. Any other (EACCES and EPERM: its mode
# or owner changed; EIO) would keep the whole line behind a ticket no look can read: past its grace it goes
TRANSIENT = frozenset({errno.EMFILE, errno.ENFILE, errno.ENOMEM, errno.EINTR, errno.EAGAIN})


def unreadable(fd, name, kind, e):
    """A ticket that could not be read for <e>: an Unread while the error passes or the ticket is under
    jobio.BROKEN_GRACE_S old; else None: moved aside to <name>.broken (out of every look: TICKET_NAME) and logged once,
    in errors.log (QUEUE, never shown to a CLIENT: it names another job's ticket), by the look that moved it."""
    if e.errno in TRANSIENT:
        return Unread()
    try:
        if time.time() - os.stat(name, dir_fd=fd, follow_symlinks=False).st_mtime < jobio.BROKEN_GRACE_S:
            return Unread()
        os.replace(name, f"{name}.broken", src_dir_fd=fd, dst_dir_fd=fd)
    except OSError:
        return None                                    # gone, or another look moved it first (and logged it)
    settings.elog("QUEUE", f"a ticket that could not be read was dropped from the line and moved aside: "
                           f"queue/{kind}/{name}.broken ({type(e).__name__}: {e.strerror or e})")
    return None


def read_ticket(fd, name, kind=""):
    """The ticket <name> in the line's folder fd (of the line <kind>) as a dict; None when it is gone (or moved aside:
    unreadable); False when it is no ticket (a link, a socket, another kind of file, too big, not JSON, or naming
    another job than its name does); an Unread when it cannot be read now."""
    m = TICKET_NAME.match(name)
    if not m:
        return None
    try:
        f = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    except FileNotFoundError:
        return None
    except OSError as e:
        # a link (ELOOP, O_NOFOLLOW) or a socket (ENXIO): never a ticket of lsk-job's
        return False if e.errno in (errno.ELOOP, errno.ENXIO) else unreadable(fd, name, kind, e)
    try:
        st = os.fstat(f)
        if not stat.S_ISREG(st.st_mode) or st.st_size > TICKET_MAX:
            return False
        d = json.loads(os.read(f, TICKET_MAX + 1))
    except ValueError:
        return False
    except OSError as e:
        return unreadable(fd, name, kind, e)
    finally:
        os.close(f)
    return d if isinstance(d, dict) and d.get("job") == m.group(2) else False


def live(kind):
    """The live tickets of the line <kind>, oldest first, as (name, ticket). A ticket whose job's process is gone (its
    pid checked with its boot and start time, S-5), or a file that is no ticket, is removed; one that cannot be read
    now (Unread: a passing error, or under its grace) is live and stays; one that cannot be read past that is moved
    aside (unreadable)."""
    fd, out = line_fd(kind), []
    try:
        for name in sorted(os.listdir(fd)):
            if not TICKET_NAME.match(name):
                continue
            d = read_ticket(fd, name, kind)
            if d is None:
                continue
            if isinstance(d, Unread) or (d and jobio.stamped(d) and jobio.rec_alive(d)):
                out.append((name, d))
                continue
            try:
                os.unlink(name, dir_fd=fd)
            except OSError:
                pass
    finally:
        os.close(fd)
    return out


def waiting(kind):
    """The live tickets of <kind> that still wait, oldest first: all but those of AVD starts that launched (launched)."""
    return [(n, d) for n, d in live(kind) if not d.get("launched")]


def others(kind):
    """How many waiting tickets of <kind> are not this job's own: what a job that stands in no line waits behind."""
    return sum(n != MINE.get(kind) for n, _ in waiting(kind))


def ahead_of(kind):
    """How many tickets of <kind> a try for a slot now waits behind: none for the first in line (its own ticket) or
    once its turn is taken; else every live ticket."""
    return 0 if kind in MINE or kind in TURN else others(kind)


def launched(kind, avd):
    """This job's AVD start launched avd: its turn is taken (TURN), its queue phase ends (its boot is watched as one),
    and its ticket stays, marked launched, until the start ends (booted or given up: emu_start's finally). A launched
    ticket waits no more (waiting), but while its AVD does not run (an emulator that exited on a stale lock, L-14, until
    the retry launches it again) it keeps that AVD's slot (held_slots): a start behind it never takes it meanwhile."""
    TURN.add(kind)
    if ph := PHASE.pop(kind, None):
        ph.end()
    name = MINE.get(kind)
    if not name:
        return
    watch.queued(None)
    fd = line_fd(kind)
    try:
        d = read_ticket(fd, name, kind)
        if isinstance(d, dict) and not isinstance(d, Unread):
            tmp, w = jobio.open_tmp(fd, name, 0o600)
            with os.fdopen(w, "w") as out:
                json.dump({**d, "launched": avd}, out)
            os.replace(tmp, name, src_dir_fd=fd, dst_dir_fd=fd)
    finally:
        os.close(fd)


def held_slots(kind, running):
    """How many slots of <kind> other jobs' launched starts hold whose AVD does not run now (running: the names of
    those that do): an emulator that exited on a stale lock, whose retry comes."""
    return sum(n != MINE.get(kind) and d.get("launched") not in running for n, d in live(kind) if d.get("launched"))


def take_turn(kind):
    """This job's turn in <kind> is taken: its start launched, or it needs no slot (its AVD runs, or boots under
    another job of its CLIENT's). Its ticket goes, and a later try of the same start (a retry after a stale lock, after
    another job's boot) passes the line (ahead_of)."""
    TURN.add(kind)
    leave(kind)


def before(kind, ns):
    """How many waiting tickets of <kind>, not this job's own, came before CLOCK_MONOTONIC ns (a ticket's name begins
    with its own)."""
    return sum(n != MINE.get(kind) and int(n[:19]) < ns for n, _ in waiting(kind))


def leave(kind):
    """This job's ticket of <kind> goes (it starts, or gives up), and its queue phase ends there: an AVD's boot is
    watched as its boot from here on; nothing when it has none."""
    name = MINE.pop(kind, None)
    if name:
        fd = line_fd(kind)
        try:
            os.unlink(name, dir_fd=fd)
        except FileNotFoundError:
            pass
        finally:
            os.close(fd)
        watch.queued(None)
    if ph := PHASE.pop(kind, None):
        ph.end()


def reap_tickets():
    """The reaper's pass: dead tickets go (live() removes them; one no look can read is moved aside), and tmp files a
    crash left."""
    for kind in KINDS:
        live(kind)
        fd = line_fd(kind)
        try:
            for name in os.listdir(fd):
                if name.startswith(".lsk-") and name.endswith(".tmp"):
                    try:
                        if time.time() - os.stat(name, dir_fd=fd, follow_symlinks=False).st_mtime > TMP_OLD_S:
                            os.unlink(name, dir_fd=fd)
                    except OSError:
                        pass
        finally:
            os.close(fd)


def usual_s(rec=None):
    """A job's usual run in seconds (M-4's rule, read from the job records: a job never opens the index): the median
    run_s of its CLIENT's last store.ETA_RUNS passing jobs of its kind with the same words, else in the same project; None
    without such runs."""
    me = rec if rec is not None else jobio.JOB_REC
    if not me or not isinstance(me.get("cmd"), list):
        return None
    kind, words = store.kind_of(me["id"]), " ".join(map(str, me["cmd"]))
    proj = str(me["cmd"][1]) if kind in ("gradle", "test") and len(me["cmd"]) > 1 else ""
    same_w, same_p = [], []
    for d in reversed(jobs.recent_records()):                  # newest first
        rs, c = d.get("run_s"), d.get("cmd")
        if d.get("id") == me["id"] or d.get("peer") != me.get("peer") or d.get("status") != "pass" \
                or not isinstance(rs, (int, float)) or rs <= 0 or not isinstance(c, list) or store.kind_of(d["id"]) != kind:
            continue
        if " ".join(map(str, c)) == words and len(same_w) < store.ETA_RUNS:
            same_w.append(rs)
        if proj and len(c) > 1 and str(c[1]) == proj and len(same_p) < store.ETA_RUNS:
            same_p.append(rs)
    runs = same_w or same_p
    return math.ceil(statistics.median(runs)) if runs else None       # whole seconds, up: a time to come


def note_eta():
    """This job's usual run (usual_s), worked out once and kept in its record as eta_s (only its own job writes its
    record): what the jobs behind it and queue read while it holds its slot."""
    rec = jobio.JOB_REC
    if rec is None or rec.get("id") != jobio.JOB_ID:
        return None
    if "eta_s" not in rec:
        rec["eta_s"] = usual_s(rec)
        jobio.write_record(settings.JOBS / f"{jobio.JOB_ID}.json", rec)
    return rec["eta_s"]


def mins_up(s):
    """'4m': seconds to come, in whole minutes up (at least 1)."""
    return f"{max(1, math.ceil(s / 60))}m"


def mins(s):
    """'12m': seconds gone, in whole minutes."""
    return f"{max(0, int(s // 60))}m"


# ----------------------------------------------------------------- what runs now, each line's slots
def gradle_running(now=None):
    """The builds that hold a Gradle slot now, oldest first, as dicts (peer, job, owner, t: seconds held, eta_s: its
    usual run from its record), and the slots queue=no tests booked while their AVDs boot (peer, booked)."""
    now = time.time() if now is None else now
    out = []
    for s in locks.gradle_slots():
        if not locks.lock_held(s):
            continue
        o = settings.LOCKS / f"{s}.owner"
        try:
            w, t = o.read_text(errors="replace").split(), now - o.stat().st_mtime
        except OSError:
            w, t = [], None
        jid = next((j for j in w[1:3] if locks.JOB_ID_RE.match(j)), None)
        m = jobio.OWNER_WORD.match(w[-1]) if w else None            # M-8: the label, last (a time without one)
        rec = jobio.read_record(settings.JOBS / f"{jid}.json") if jid else None
        eta = rec.get("eta_s") if rec and isinstance(rec.get("eta_s"), (int, float)) else None
        out.append({"peer": w[0] if w else "?", "job": jid, "owner": m.group(1) if m else "", "t": t, "eta_s": eta})
    out.sort(key=lambda r: -(r["t"] or 0))
    return out + [{"peer": r.get("peer", "?"), "booked": True} for r in locks.booked_slots()]


def slots(kind):
    return len(locks.gradle_slots()) if kind == "gradle" else max(0, int(settings.CONF["LSK_MAX_EMUS"]))


def start_times(n_slots, running, waiting):
    """Seconds until each waiting job's turn (None: not known): a slot is free at once, or when its build's usual time
    is over (one past it: in a minute); each waiting job takes the slot free first, for its own usual time."""
    free = [0.0] * max(0, n_slots - len(running))
    for r in running:
        eta, t = r.get("eta_s"), r.get("t")
        free.append(max(eta - t, 60.0) if eta is not None and t is not None else math.inf)
    out = []
    for e in waiting:
        if not free:
            out.append(None)
            continue
        free.sort()
        out.append(free[0] if free[0] != math.inf else None)
        free[0] = free[0] + e if e is not None else math.inf
    return out


# ----------------------------------------------------------------- a job in line
def queued_text(jid, kind, pos, of, start, n_run, run_eta, n_wait, why=""):
    """What follows QUEUED: '<job-id> pos=2/3 start~6m waits=gradle (ahead: 1 running eta~4m, 1 waiting[; why])', the
    whole line within QUEUED_MAX bytes: pos counts from 1 (next), of = the jobs running + its own place."""
    text = (f"{jid} pos={pos}/{of} start~{mins_up(start) if start else '?'} waits={kind} "
            f"(ahead: {n_run} running" + (f" eta~{mins_up(run_eta)}" if run_eta is not None else "")
            + f", {n_wait} waiting" + (f"; {why}" if why else "") + ")")
    room = QUEUED_MAX - len("QUEUED \n")
    return text if len(text.encode()) <= room else watch.shown_words(text, room - 1) + ")"


class Line:
    """A job's place in the line <kind>: join() writes its ticket under the line's lock, so it is later than every
    ticket already there; place() is 1 for the oldest live ticket, the only one that takes a free slot; wait() says
    QUEUED when the place moved, refuses once wait_s is over, and pauses; leave() removes the ticket (it started, or
    gave up: a refusal, a cancel). phase: the wait is the job's queue phase (a wait, never quiet) until it leaves."""

    def __init__(self, kind, wait_s, phase=False):
        self.kind, self.wait_s, self.t0, self.pos, self.ph = kind, wait_s, line_clock(), None, phase

    def join(self, eta_s=None):
        """This job's ticket, its usual run (eta_s) in it."""
        with open(settings.LOCKS / f"line-{self.kind}.lock", "a+") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            name = f"{time.monotonic_ns():019d}-{jobio.JOB_ID}.json"
            fd = line_fd(self.kind)
            try:
                tmp, w = jobio.open_tmp(fd, name, 0o600)
                with os.fdopen(w, "w") as out:
                    json.dump({"kind": self.kind, "job": jobio.JOB_ID, "peer": settings.PEER, "owner": settings.OWNER or "",
                               "jobkind": store.kind_of(jobio.JOB_ID), "eta_s": eta_s, "arrived": time.time(),
                               **jobio.proc_stamp(os.getpid())}, out)
                os.replace(tmp, name, src_dir_fd=fd, dst_dir_fd=fd)
            finally:
                os.close(fd)
            MINE[self.kind] = name
        return self

    def place(self):
        """1 + the waiting tickets before this job's own."""
        mine = MINE.get(self.kind, "")
        return 1 + sum(n < mine for n, _ in waiting(self.kind))

    def wait(self, pos, why=None):
        """One round of the wait at place pos: refused when wait_s is over; QUEUED once for each place; a pause."""
        waited = line_clock() - self.t0
        # a job behind others waits a moment even with no wait at all: the one before it may have taken its slot and
        # not yet removed its ticket
        if waited >= self.wait_s and (pos == 1 or waited >= locks.TAKE_S + 2 * POLL_S):
            raise jobio.Refuse(self.refusal(pos, why))
        if pos != self.pos:
            self.pos = pos
            if self.ph and self.kind not in PHASE:
                PHASE[self.kind] = watch.phase("queue", watched=False).begin()
            run, ahead = self.ahead_now()
            of = len(run) + pos
            known = [max(r["eta_s"] - r["t"], 60.0) for r in run if r.get("eta_s") is not None and r.get("t") is not None]
            start = (start_times(slots(self.kind), run, [d.get("eta_s") for _, d in ahead] + [None])[-1]
                     if self.kind == "gradle" else None)
            if self.wait_s > 0:
                jobio.say("QUEUED " + queued_text(jobio.JOB_ID, self.kind, pos, of, start, len(run),
                                                  min(known) if known else None, len(ahead), shown_why(why)))
            watch.queued({"kind": self.kind, "pos": pos, "of": of})
        line_pause(POLL_S)

    def ahead_now(self):
        """(what runs now, the waiting tickets before this job's own)."""
        mine = MINE.get(self.kind, "")
        run = gradle_running() if self.kind == "gradle" else overview.emus_running()
        return run, [(n, d) for n, d in waiting(self.kind) if n < mine]

    def refusal(self, pos, why):
        before = f"{pos - 1} job(s) before it in line"
        if self.kind == "gradle":
            return f"busy: {settings.HOST}/gradle {why or before}"
        return (why or f"busy: {settings.HOST}: {pos - 1} AVD start(s) before it in line") + \
            f"; waited {self.wait_s // 60} min in line (queue={self.wait_s // 60})"

    def leave(self):
        leave(self.kind)


# overview.cpu_fit's two reasons, said short on a QUEUED line (its whole form passed 90 bytes and was cut mid-word)
CPU_TAKEN_RE = re.compile(r"no CPU room: Lanstoke runs .*?, (\d+) of (\d+) cpus at \d+ each, and .*? needs? (\d+) "
                          r"\(LSK_CPUS_PER_AVD\)")
CPU_LOAD_RE = re.compile(r"no CPU room: the load is ([\d.]+) on (\d+) cpus, and .*? needs? (\d+) free \(LSK_CPUS_PER_AVD\)")


def shown_why(why):
    """What a QUEUED line adds to its counts: why the next job waits beyond the slots (memory, CPUs, local use), within
    90 bytes: no CPU room in its short form, any other reason too long ended at a whole word with "…"."""
    if not why or why.startswith("held by") or " already runs " in why:
        return ""
    why = why.removeprefix(f"busy: {settings.HOST} ").removeprefix("has ")
    why = CPU_TAKEN_RE.sub(r"no CPU room: \1 of \2 cpus taken, \3 more needed (LSK_CPUS_PER_AVD)", why)
    why = CPU_LOAD_RE.sub(r"no CPU room: load \1 on \2 cpus, \3 free needed (LSK_CPUS_PER_AVD)", why)
    return watch.shown_words(why, 90)


# ----------------------------------------------------------------- the queue query
def who(peer):
    """A peer as the queue shows it: this caller's own as yours; another CLIENT as another CLIENT (S-8: the default),
    by its name only where this host's user set LSK_QUEUE_NAMES=on; this host's user and Lanstoke as jobio.shown_peer
    says them. The SERVER's own user sees every name."""
    if not isinstance(peer, str) or not peer:      # a ticket that could not be read now
        return "another CLIENT"
    if peer == settings.PEER:
        return "yours"
    if peer in ("local", "_system"):
        return jobio.shown_peer(peer)
    if jobio.sees(peer) or settings.CONF["LSK_QUEUE_NAMES"] == "on":
        return f"CLIENT {peer}"
    return "another CLIENT"


def entry(peer, owner, jid=None):
    """'<job-id> yours owner=<label>': a job's id and label only for its own caller and this host's user (S-8), never
    another CLIENT's: that one is its name (who) alone."""
    if not jobio.sees(peer):
        return who(peer)
    return (f"{jid} " if jid else "") + who(peer) + jobio.owner_field(owner)


WAIT_ROOM = 24             # what a queue line keeps for its waiting part at least: 'waiting 99: +99 more'


def fit(head, items, tail, budget):
    """head + the items joined by ', ' that fit in budget bytes with tail, the rest as '+N more'."""
    out, n = [], len(items)
    for i, it in enumerate(items):
        more = f", +{n - i - 1} more" if i < n - 1 else ""
        if len((head + ", ".join(out + [it]) + more + tail).encode()) > budget:
            return head + ", ".join(out) + (", " if out else "") + f"+{n - i} more" + tail
        out.append(it)
    return head + ", ".join(out) + tail


def gradle_line(budget):
    run, waits = gradle_running(), waiting("gradle")
    n_slots, now = slots("gradle"), time.time()
    items = []
    for r in run:
        if r.get("booked"):
            items.append(f"{who(r['peer'])} reserved for a test whose AVD boots")
            continue
        items.append(entry(r["peer"], r["owner"], r["job"])
                     + (f" t={mins(r['t'])}" if r["t"] is not None else "")
                     + (f" eta~{mins_up(max(r['eta_s'] - r['t'], 60))}" if r["eta_s"] is not None and r["t"] is not None
                        else " eta~?"))
    st = start_times(n_slots, run, [d.get("eta_s") for _, d in waits])
    w = [f"{entry(d.get('peer'), d.get('owner'))} start~{mins_up(s) if s else '?'}"
         for (_, d), s in zip(waits, st)]
    head = f"{len(run)}/{n_slots}: "
    if not w:
        return fit(head, items or ["none"], " | waiting 0", budget)
    first = fit(head, items or ["none"], " | ", budget - WAIT_ROOM)
    return fit(first + f"waiting {len(w)}: ", w, "", budget)


def emus_line(budget):
    run, waits, now = overview.emus_running(), waiting("emus"), time.time()
    items, counts = [], {}
    for d in run:
        peer = d.get("peer")
        if not jobio.sees(peer):
            counts[who(peer)] = counts.get(who(peer), 0) + 1
            continue
        used = d.get("last_used") if isinstance(d.get("last_used"), (int, float)) else now
        items.append(f"{d.get('avd', '?')} {who(peer)}{jobio.owner_field(d.get('owner'))}"     # M-11: avd keep moves it
                     + (" booting" if emu.boot_stage(d) else f" idle={mins(now - used)} {emu.stops_in(d, now)}"))
    items += [f"{overview.many(n, 'AVD')} of {'other CLIENTs' if w == 'another CLIENT' and n > 1 else w}"
              for w, n in sorted(counts.items())]
    n_slots = slots("emus")
    w = [entry(d.get("peer"), d.get("owner")) for _, d in waits]
    up = reserve.runs(run)
    free = n_slots - len(run) - reserve.kept(up)[0]          # M-10 (LSK_RESERVE=slot): what other owners' windows keep
    tail = " | " + (f"{free} free" if free > 0 else "free~?")
    if windows := reserve.fields(reserve.FIELD_MAX, up):     # M-10: the AVD windows, one field
        tail += f" | {windows}"
    head = f"{len(run)}/{n_slots}: "
    if not w:
        return fit(head, items or ["none"], tail, budget)
    first = fit(head, items or ["none"], " | ", budget - WAIT_ROOM - len(tail))
    return fit(first + f"waiting {len(w)}: ", w, tail, budget)


def texts():
    """(the Gradle line's text, the AVD line's) after their first two words, within QUEUE_MAX bytes in all with them
    (each line's budget without its first two words; the answer's two newlines counted). Also lsk-server.sh state's
    (M-16)."""
    avd_text = emus_line(QUEUE_MAX // 2 - len("queue emus "))
    return gradle_line(QUEUE_MAX - len("queue gradle ") - len("queue emus ") - len(avd_text.encode()) - 2), avd_text


def show():
    """queue: the Gradle line and the AVD line (texts)."""
    build_text, avd_text = texts()
    jobio.say(f"queue gradle {build_text}")
    jobio.say(f"queue emus {avd_text}")
