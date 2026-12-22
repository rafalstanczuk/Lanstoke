# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""AVD windows (M-10): reserve emus <count> for=<min> [in=<min>] [note=<word>] announces when an owner (a CLIENT and its
session's label, M-8) will use AVD slots, in place of chat messages between sessions; reserve list; reserve release r<n>.

A window is a file, queue/reservations/r<n>.json, written whole by lsk-job only, under the flock line-reserve; its times
are this host's clock times, shown as HH:MM. It ends by itself: at its end; 5 min after its start (GRACE_S) for each
slot its owner started no AVD in; when released; when the AVDs started in it run no more (avd stop says so; a crash,
the reaper or another stop too). Every reader works that out from the clock and the AVDs that run (live), so a window
ends on time whether the reaper ran or not: the reaper only removes the files of ended windows (one that ended unused
stays for COOL_S: its label waits that long for another). At most PER_CLIENT windows a CLIENT, open or to come. What a window binds is this host's user's LSK_RESERVE: note (the default: an announcement; another
owner's AVD start says one note: line and goes on), slot (while it is open its slots no AVD of its owner holds are kept
from other owners' starts, which are refused or wait in M-9's line; a start already in line when it opened goes
first, and its owner's start passes the starts that came after that), off (none taken, none read)."""
import contextlib
import fcntl
import json
import os
import re
import stat
import time

from . import settings, jobio, tickets


RESERVE_WORDS = ("for=", "in=", "note=")          # reserve emus's own words (skill-coverage reads them)
COUNT = re.compile(r"^[0-9]{1,2}$")
FOR_WORD = re.compile(r"^for=([0-9]{1,3})$")
IN_WORD = re.compile(r"^in=([0-9]{1,3})$")
NOTE_WORD = re.compile(r"^note=([A-Za-z0-9._-]{1,24})$")
RESERVE_ID = re.compile(r"^r([1-9][0-9]{0,8})$")
FILE_NAME = re.compile(r"^r([1-9][0-9]{0,8})\.json$")
LABEL = re.compile(r"^[A-Za-z0-9._-]{0,32}$")      # a window's owner label as kept ('' for none)
NOTE = re.compile(r"^[A-Za-z0-9._-]{0,24}$")
FOR_MAX, IN_MAX = 30, 120                         # minutes: a window's length, how far ahead it may start
GRACE_S = 300          # a slot of a window that no AVD of its owner was started in this long after its start goes
FILE_MAX = 4096        # a window's file: its bytes at most
LIST_MAX = 10          # reserve list names this many windows at most, then counts the rest
FIELD_MAX = 125        # the windows' field in queue's AVD line: its bytes at most (each window as wide as fits)
STATE_MAX = 60         # the windows' field on state's last line: this CLIENT's, short (two of them, or one and a count)
LIST_BYTES = 1400      # reserve list: its windows' lines and the count of the rest, bytes at most (then the mode line)
PER_CLIENT = 2         # windows a CLIENT may have, open or to come, whatever its labels
COOL_S = 1800          # a label whose window ended unused reserves again this long after that end
TMP_OLD_S = 3600       # a tmp file this old is a crash's: the reaper removes it
USAGE = ("usage: reserve emus <count> for=<minutes, 1 to 30> [in=<minutes, 0 to 120>] [note=<word>] | reserve list | "
         "reserve release r<n> [any-owner]")
NOTED = []             # this job said its note: line (start_note) already


class Off(jobio.Refuse):
    """reserve while LSK_RESERVE=off: refused, but not written to errors.log (a setting this host's user chose)."""
    quiet = True


def clock():
    """Now, as a window's times are kept: this host's clock (a test's wrapper may move it)."""
    return time.time()


def mode():
    return settings.CONF["LSK_RESERVE"]


def off():
    return Off(f"{settings.HOST} takes no AVD window (LSK_RESERVE=off): its user turned reservations off")


@contextlib.contextmanager
def held():
    """The flock line-reserve: a window is made, used, released and removed under it (an AVD start takes it under the
    emus lock; nothing that holds it takes emus)."""
    with open(settings.LOCKS / "line-reserve.lock", "a+") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


def folder_fd():
    """A read fd of LSK/queue/reservations/ (made 0700 when missing), no link followed below LSK."""
    return tickets.line_fd("reservations")


def valid(d, n):
    """Whether d is the window r<n> as lsk-job writes it."""
    num = lambda k: isinstance(d.get(k), (int, float)) and not isinstance(d.get(k), bool)
    used = d.get("used", []) if isinstance(d, dict) else None
    return (isinstance(d, dict) and d.get("id") == f"r{n}" and num("start") and num("end") and d["start"] < d["end"]
            and isinstance(d.get("count"), int) and not isinstance(d["count"], bool) and d["count"] >= 1
            and isinstance(d.get("peer"), str) and settings.WORD.match(d["peer"].lstrip("_")) is not None
            and isinstance(d.get("owner", ""), str) and LABEL.match(d.get("owner", "")) is not None
            and isinstance(d.get("note", ""), str) and NOTE.match(d.get("note", "")) is not None
            and isinstance(used, list) and all(isinstance(a, str) and settings.WORD.match(a) for a in used))


def read_one(fd, name):
    """The window in the file <name> of the folder fd, or None: gone, a link, not a plain file, too big, not JSON, or
    not a window (valid)."""
    m = FILE_NAME.match(name)
    if not m:
        return None
    try:
        f = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    except OSError:
        return None
    try:
        st = os.fstat(f)
        if not stat.S_ISREG(st.st_mode) or st.st_size > FILE_MAX:
            return None
        d = json.loads(os.read(f, FILE_MAX + 1))
    except (OSError, ValueError):
        return None
    finally:
        os.close(f)
    return d if valid(d, m.group(1)) else None


def every(fd=None):
    """Every window kept, ended or not, as (file name, window)."""
    own = fd is None
    fd = folder_fd() if own else fd
    try:
        return [(n, d) for n in sorted(os.listdir(fd)) if (d := read_one(fd, n))]
    finally:
        if own:
            os.close(fd)


def write(fd, d):
    tmp, w = jobio.open_tmp(fd, f"{d['id']}.json", 0o600)
    with os.fdopen(w, "w") as out:
        json.dump(d, out)
    os.replace(tmp, f"{d['id']}.json", src_dir_fd=fd, dst_dir_fd=fd)


def remove(fd, name):
    try:
        os.unlink(name, dir_fd=fd)
    except FileNotFoundError:
        pass


# ----------------------------------------------------------------- a window's state, worked out from the clock
def slots(w, now, up):
    """How many AVD slots window w holds at now (up: runs() of the AVDs that run): its count; none once no AVD started
    in it runs (avd stop, a crash, the reaper: it ended); from GRACE_S after its start on, only as many as AVDs started in
    it that run."""
    run = in_it(w, up)
    if w.get("used") and not run:
        return 0
    return w["count"] if now < w["start"] + GRACE_S else min(w["count"], len(run))


def ended(w, now, up):
    return now >= w["end"] or slots(w, now, up) < 1


def unused_end(w):
    """When window w ends unused by the clock (no AVD was ever started in it): 5 min after its start, or its end if
    sooner; None once an AVD was started in it."""
    return None if w.get("used") else min(w["end"], w["start"] + GRACE_S)


def ends_at(w, up):
    """When window w ends by itself as it stands: its end while an AVD started in it runs, else when it ends unused."""
    return w["end"] if in_it(w, up) else min(w["end"], w["start"] + GRACE_S)


def live(now, up=None):
    """The windows that have not ended, soonest first (LSK_RESERVE=off: none); up: runs() of the AVDs that run
    (default: up_now())."""
    if mode() == "off":
        return []
    try:
        ws = every()
    except OSError:               # the folder cannot be read: no window (the reaper's pass logs why)
        return []
    up = up_now() if up is None else up
    return sorted((d for _, d in ws if not ended(d, now, up)), key=lambda d: (d["start"], int(d["id"][1:])))


def runs(states):
    """{avd: (its CLIENT, its label)} of the AVD states given (emus/<avd>.json: those that run)."""
    return {d.get("avd"): (d.get("peer"), d.get("owner") or "") for d in states if isinstance(d, dict)}


def up_now():
    """runs() of Lanstoke's AVDs that run now, read only (emu_state would remove a gone one's state)."""
    return runs(d for f in settings.EMUS.glob("*.json") if (d := jobio.read_record(f)) and jobio.rec_alive(d))


def in_it(w, up):
    """The AVDs started in window w that run now for its owner (up: runs()): an AVD of that name another owner started
    later is not the window's."""
    return {a for a in w.get("used") or [] if up.get(a) == (w["peer"], w.get("owner") or "")}


def holding(w, now, up):
    """The slots window w keeps for its owner now: before its start, its slots; once open, those that no AVD started in
    it holds. 0: it turned into its running AVDs' lines."""
    if now < w["start"]:
        return slots(w, now, up)
    return max(0, slots(w, now, up) - len(in_it(w, up)))


def mine(w):
    """Whether window w is this caller's: its CLIENT, and its label or none on either side (M-8: a request with no
    label goes as before): never kept out by it, never told of it."""
    return w["peer"] == settings.PEER and not jobio.other_label(w.get("owner"), w["peer"])


def owns(w):
    """Whether window w is this caller's own: its CLIENT and its very label (or none on both): an AVD it starts is the
    window's."""
    return w["peer"] == settings.PEER and (w.get("owner") or "") == (settings.OWNER or "")


def hhmm(t):
    return time.strftime("%H:%M", time.localtime(t))


def span(w):
    return f"{hhmm(w['start'])}-{hhmm(w['end'])}"


def by(w):
    """Whose window w is, as this caller may see it (S-8): owner=<label> of its own CLIENT; another CLIENT (by name only
    where LSK_QUEUE_NAMES=on), with its label for this host's user."""
    if w["peer"] == settings.PEER:
        return f"owner={w['owner']}" if w.get("owner") else "your CLIENT"
    return tickets.who(w["peer"]) + (jobio.owner_field(w.get("owner")) if jobio.sees(w["peer"]) else "")


def forms(w, now, up):
    """A window as queue and reserve list show it, widest first, then shorter: 'reserved 14:30-14:50' for another
    CLIENT's ('CLIENT <name>' after it only where LSK_QUEUE_NAMES=on), never its id, label or note (S-8); 'reserved
    14:30-14:50 r3 yours owner=<label> note=<word>' for one of the caller's own CLIENT (this host's user: every one, with
    its CLIENT), then without its note, then without its label. emus=<n> when it keeps more than one slot."""
    n = holding(w, now, up)
    text = f"reserved {span(w)}" + (f" emus={n}" if n > 1 else "")
    who = tickets.who(w["peer"])
    if not jobio.sees(w["peer"]):
        return [text] if who == "another CLIENT" else [f"{text} {who}", text]
    text += f" {w['id']} {who}"
    label = jobio.owner_field(w.get("owner"))
    return [text + label + (f" note={w['note']}" if w.get("note") else ""), text + label, text]


def field(w, now, up):
    return forms(w, now, up)[0]


def fit_forms(items, budget):
    """items (each a window's forms, widest first) joined by ', ' within budget bytes: each the widest form that leaves
    room for '+<n> more' of the rest; the rest as '+<n> more'."""
    out, n = "", len(items)
    for i, opts in enumerate(items):
        sep, more = (", " if out else ""), (f", +{n - i - 1} more" if i < n - 1 else "")
        pick = next((o for o in opts if len((out + sep + o + more).encode()) <= budget), None)
        if pick is None:
            return out + sep + f"+{n - i} more"
        out += sep + pick
    return out


def fields(budget, up=None):
    """The windows' field of queue's AVD line: each window that keeps a slot, soonest first (forms), joined by ', '
    within budget bytes, '+<n> more' for the rest; '' for none."""
    now = clock()
    up = up_now() if up is None else up
    ws = [w for w in live(now, up) if holding(w, now, up) > 0]
    return fit_forms([forms(w, now, up) for w in ws], budget) if ws else ""


def state_field(up=None):
    """The windows' field of state's last line: only this caller's CLIENT's that keep a slot, short ('reserved
    14:30-14:50 r3 yours'), soonest first, within STATE_MAX bytes, '+<n> more' for the rest; '' for none. Their labels
    and notes, and other CLIENTs' windows: reserve list, queue."""
    now = clock()
    up = up_now() if up is None else up
    ws = [w for w in live(now, up) if w["peer"] == settings.PEER and holding(w, now, up) > 0]
    return fit_forms([forms(w, now, up)[-1:] for w in ws], STATE_MAX) if ws else ""


# ----------------------------------------------------------------- what a window binds (LSK_RESERVE=slot)
def binds():
    """Whether windows keep slots from this caller's starts: LSK_RESERVE=slot, for a CLIENT (this host's own user and
    Lanstoke come first)."""
    return mode() == "slot" and settings.PEER not in ("local", "_system")


def own_window(up):
    """LSK_RESERVE=slot: this caller's window that is open now and keeps a slot, the first to end; else None."""
    if not binds():
        return None
    now = clock()
    ws = [w for w in live(now, up) if owns(w) and w["start"] <= now and holding(w, now, up) > 0]
    return min(ws, key=lambda w: w["end"]) if ws else None


def arrived(d):
    """When a ticket came into the line (its wall time); one that cannot be read counts as before every window."""
    a = d.get("arrived") if isinstance(d, dict) else None
    return a if isinstance(a, (int, float)) and not isinstance(a, bool) else float("-inf")


def ahead(own):
    """How many waiting AVD starts a start of this caller inside its own open window (own) waits behind, as
    tickets.ahead_of: those that came into the line before the window opened (a window never goes ahead of a start
    already waiting then), not those that came after; none for a job in line (its place says it) or once its turn is
    taken."""
    if "emus" in tickets.MINE or "emus" in tickets.TURN:
        return 0
    return sum(1 for _, d in tickets.waiting("emus") if arrived(d) < own["start"])


def place(line):
    """This job's place in the line of AVD starts (emu_start): Line.place; inside the caller's own open window
    (LSK_RESERVE=slot), 1 + the waiting starts before its ticket that came before the window opened."""
    own = own_window(up_now())
    if own is None:
        return line.place()
    me = tickets.MINE.get("emus", "")
    return 1 + sum(1 for n, d in tickets.waiting("emus") if n < me and arrived(d) < own["start"])


def my_arrival():
    """When this job came into the line of AVD starts (its ticket's time), else now."""
    me = tickets.MINE.get("emus")
    if me:
        for n, d in tickets.live("emus"):
            if n == me:
                return arrived(d)
    return clock()


def kept(up):
    """LSK_RESERVE=slot: (the AVD slots other owners' open windows keep from this start, the one of those windows that
    ends first): each such window's slots that no AVD started in it holds, unless this start stood in line before that
    window opened. None from the caller's own windows, none for this host's own user and Lanstoke."""
    if not binds():
        return 0, None
    now, at = clock(), my_arrival()
    ws = [w for w in live(now, up) if not mine(w) and w["start"] <= now and w["start"] <= at and holding(w, now, up) > 0]
    return sum(holding(w, now, up) for w in ws), (min(ws, key=lambda w: w["end"]) if ws else None)


def kept_slots():
    """kept's count, for a start waiting in line: a window released or ended lets it try at once."""
    return kept(up_now())[0]


AVD_HINT = " (avd start <avd> queue=<min>)"
TEST_HINT = ": avd start <avd> queue=<min> first, then test"


def kept_refusal(n, w, hint):
    """A start refused for the slots windows keep (kept), naming the window that ends first: when its slots go first
    (5 min after its start, or its end if sooner: a slot no AVD holds by then is no longer kept); one line of at most
    jobio.REFUSAL_MAX bytes with its REFUSE and the hint after it (AVD_HINT, TEST_HINT), by construction: past that,
    whose window it is left out (a host name of 64 characters, a label of 32)."""
    head = (f"busy: {settings.HOST} keeps " + ("an AVD slot" if n == 1 else f"{n} AVD slots")
            + f" until {hhmm(min(w['end'], w['start'] + GRACE_S))} for a window reserved {span(w)}")
    rest = " (LSK_RESERVE=slot), or until it is released"
    for who in (f" by {by(w)}", ""):
        if len(f"REFUSE {head}{who}{rest}{hint}".encode()) <= jobio.REFUSAL_MAX:
            break
    return head + who + rest


def start_note(up):
    """What an AVD start says when another owner's window is open or to come (LSK_RESERVE note or slot; a start that a
    window keeps out is refused before): 'note: reserved 14:30-14:50 by owner=<label>', the soonest, the others counted;
    once a job; '' for none."""
    if mode() == "off" or NOTED:
        return ""
    now = clock()
    ws = [w for w in live(now, up) if not mine(w) and holding(w, now, up) > 0]
    if not ws:
        return ""
    NOTED.append(True)
    return f"note: reserved {span(ws[0])} by {by(ws[0])}" + (f" (+{len(ws) - 1} more: reserve list)" if len(ws) > 1 else "")


def launched(avd, up):
    """An AVD this caller launched (not a change boot): inside its own open window that has a slot left it is that
    window's (used), so the window turns into the running AVD's line, and avd stop of it releases the window. A used
    AVD that runs no more gives its place to this one. Never raises for a file it cannot write: the AVD runs on, and
    the window ends unused (errors.log says why)."""
    if mode() == "off":
        return
    try:
        mark(avd, up)
    except OSError as e:
        settings.elog("RESERVE", f"avd {avd}: its window could not be marked as used: {e}")


def mark(avd, up):
    now = clock()
    with held():
        fd = folder_fd()
        try:
            for _, w in every(fd):
                if ended(w, now, up) or not owns(w) or now < w["start"]:
                    continue
                used = list(dict.fromkeys(w.get("used") or []))
                if avd in used:
                    return
                if len(used) >= w["count"]:
                    gone = [a for a in used if a not in in_it(w, up)]
                    if not gone:
                        continue
                    used.remove(gone[0])
                write(fd, {**w, "used": [*used, avd]})
                return
        finally:
            os.close(fd)


def avd_stopped(avd, d):
    """avd stop of an AVD started in a window (d: its state before the stop): that window is released, all of it; the
    line that says so, or ''."""
    if mode() == "off" or not isinstance(d, dict):
        return ""
    now, up = clock(), {**up_now(), **runs([d])}
    with held():
        fd = folder_fd()
        try:
            for name, w in every(fd):
                if not ended(w, now, up) and avd in in_it(w, up):
                    remove(fd, name)
                    return f"released {w['id']} {span(w)}{jobio.owner_field(w.get('owner'))}: its AVD {avd} stopped"
        finally:
            os.close(fd)
    return ""


# ----------------------------------------------------------------- the job reserve
def busiest(ws, start, end, now, up):
    """The most AVD slots the windows ws hold at one time within [start, end)."""
    points = [start] + [w["start"] for w in ws if start < w["start"] < end]
    return max(sum(slots(w, now, up) for w in ws if w["start"] <= p < w["end"]) for p in points)


def client_full(own, up):
    """reserve refused: this CLIENT has PER_CLIENT windows (own), whatever their labels: which, and when one frees."""
    return (f"this CLIENT has {len(own)} AVD windows already ("
            + ", ".join(f"{d['id']} {span(d)}" for d in own[:PER_CLIENT]) + f"): at most {PER_CLIENT} a CLIENT, "
            f"whatever its labels; one frees at {hhmm(min(ends_at(d, up) for d in own))} (or reserve release r<n>)")


def cooling(have, label, now):
    """reserve refused: this label's window that ended unused less than COOL_S ago (the latest), or ''."""
    gone = [(t, d) for d in have if d["peer"] == settings.PEER and (d.get("owner") or "") == label
            and (t := unused_end(d)) is not None and t <= now < t + COOL_S]
    if not gone:
        return ""
    t, d = max(gone, key=lambda x: x[0])
    of, who = (f"of owner={label}", f"owner={label}") if label else ("of yours", "you")
    return (f"window {d['id']} ({span(d)}) {of} ended unused at {hhmm(t)}: {who} may reserve again at "
            f"{hhmm(t + COOL_S)} ({COOL_S // 60} min after a window ends unused)")


def next_id(fd, have):
    """The next window's number: one more than the last given (the file last) and every one kept."""
    try:
        f = os.open("last", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
        try:
            last = int(os.read(f, 32).decode().strip() or "0")
        finally:
            os.close(f)
    except (OSError, ValueError):
        last = 0
    n = max([last, *have]) % 999_999_999 + 1
    while n in have:
        n += 1
    tmp, w = jobio.open_tmp(fd, "last", 0o600)
    with os.fdopen(w, "w") as out:
        out.write(f"{n}\n")
    os.replace(tmp, "last", src_dir_fd=fd, dst_dir_fd=fd)
    return n


def make(a):
    """reserve emus <count> for=<min> [in=<min>] [note=<word>]: a window of count AVD slots for its owner (this
    CLIENT, its session's label), from now or in=<min> on, for=<min> long; one line, RESERVED."""
    if mode() == "off":
        raise off()
    most = max(0, int(settings.CONF["LSK_MAX_EMUS"]))
    opts, rx = {}, {"for": FOR_WORD, "in": IN_WORD, "note": NOTE_WORD}
    if not a or not COUNT.match(a[0]):
        raise jobio.Refuse(USAGE)
    for w in a[1:]:
        k = w.partition("=")[0]
        m = rx[k].match(w) if k in rx and k not in opts else None
        if not m:
            raise jobio.Refuse(USAGE)
        opts[k] = m.group(1)
    if "for" not in opts:
        raise jobio.Refuse(USAGE)
    count, length, after = int(a[0]), int(opts["for"]), int(opts.get("in", "0"))
    if not most:
        raise jobio.Refuse(f"{settings.HOST} runs no AVD for a CLIENT (LSK_MAX_EMUS=0): nothing to reserve")
    if not 1 <= count <= most:
        raise jobio.Refuse(f"emus {count}: 1 to {most}, the AVDs {settings.HOST} runs at once (LSK_MAX_EMUS)")
    if not 1 <= length <= FOR_MAX:
        raise jobio.Refuse(f"for={length}: a window lasts 1 to {FOR_MAX} min")
    if after > IN_MAX:
        raise jobio.Refuse(f"in={after}: a window starts within {IN_MAX} min")
    now, up = clock(), up_now()
    start = now + after * 60
    w = {"peer": settings.PEER, "owner": settings.OWNER or "", "count": count, "start": start, "end": start + length * 60,
         "made": now, "used": [], **({"note": opts["note"]} if "note" in opts else {})}
    with held():
        fd = folder_fd()
        try:
            have = [d for _, d in every(fd)]
            kept_now = sorted((d for d in have if not ended(d, now, up)), key=lambda d: (d["start"], int(d["id"][1:])))
            own = [d for d in kept_now if d["peer"] == settings.PEER]
            if same := [d for d in own if (d.get("owner") or "") == w["owner"]]:
                d = same[0]
                raise jobio.Refuse((f"owner={w['owner']} has" if w["owner"] else "you have") + f" {d['id']} already "
                                   f"(reserved {span(d)}): one open window an owner; reserve release {d['id']} first")
            if len(own) >= PER_CLIENT:
                raise jobio.Refuse(client_full(own, up))
            if cool := cooling(have, w["owner"], now):
                raise jobio.Refuse(cool)
            over = [d for d in kept_now if d["start"] < w["end"] and w["start"] < d["end"]]
            if over and busiest(over, w["start"], w["end"], now, up) + count > most:
                raise jobio.Refuse(f"emus {count} {span(w)}: the {most} AVD slot(s) are reserved for part of it already ("
                                   + fit_forms([forms(d, now, up) for d in over], FIELD_MAX)
                                   + "): reserve list, then another in=")
            w = {"id": f"r{next_id(fd, [int(n[1:-5]) for n in os.listdir(fd) if FILE_NAME.match(n)])}", **w}
            write(fd, w)
        finally:
            os.close(fd)
    binding = ("its slots kept for you while it is open, LSK_RESERVE=slot" if mode() == "slot"
               else "an announcement, LSK_RESERVE=note")
    unused = (f"it ends at {hhmm(start + GRACE_S)} unless an AVD of yours starts in it" if start + GRACE_S < w["end"]
              else f"it ends at {hhmm(w['end'])}")
    jobio.say(f"RESERVED {w['id']} emus={count} {span(w)}{jobio.owner_field(w['owner'])}"
              + (f" note={w['note']}" if w.get("note") else "") + f" ({binding}; {unused})")


def release(a):
    """reserve release r<n> [any-owner]: a window of this CLIENT ends now; another label's only with any-owner (M-8)."""
    if mode() == "off":
        raise off()
    m = RESERVE_ID.match(a[0]) if a else None
    if not m or a[1:] not in ([], [jobio.ANY_OWNER]):
        raise jobio.Refuse(USAGE)
    now, up = clock(), up_now()
    with held():
        fd = folder_fd()
        try:
            w = read_one(fd, f"{a[0]}.json")
            if not w or ended(w, now, up) or not jobio.sees(w["peer"]):        # another CLIENT's: as none (S-8)
                raise jobio.Refuse(f"no window {a[0]} of yours on {settings.HOST} (reserve list)")
            if a[1:] != [jobio.ANY_OWNER] and (o := jobio.other_label(w.get("owner"), w["peer"])):
                raise jobio.owner_refusal(f"window {a[0]} ({span(w)}) was reserved by", o,
                                          "open" if w["start"] <= now else f"opens in {tickets.mins_up(w['start'] - now)}",
                                          "release", f"reserve release {a[0]}")
            remove(fd, f"{a[0]}.json")
        finally:
            os.close(fd)
    jobio.say(f"released {w['id']} emus={w['count']} {span(w)}{jobio.owner_field(w.get('owner'))}")


def state_of(w, now, up):
    """Where a window the caller sees in full stands: opens in; open until, with the AVDs started in it that run (their
    names within 80 bytes), and while no AVD runs in it, when it ends unused (5 min after its start, if before its
    end)."""
    if now < w["start"]:
        return f"opens in {tickets.mins_up(w['start'] - now)}"
    used = sorted(in_it(w, up))
    text = f"open until {hhmm(w['end'])}" + (tickets.fit(", in it: avd ", used, "", 80 + len(", in it: avd ")) if used else "")
    if not used and now < w["start"] + GRACE_S < w["end"]:
        text += (f"; it ends at {hhmm(w['start'] + GRACE_S)} unless an AVD of {'yours' if mine(w) else 'its owner'} "
                 "starts in it")
    return text


def server_lines():
    """lsk-server.sh state's lines of the AVD windows (M-16, this host's own user: every one, with its CLIENT and where it
    stands), soonest first, at most LIST_MAX, then a count of the rest; none while reserve is off."""
    if mode() == "off":
        return []
    now, up = clock(), up_now()
    ws = live(now, up)
    return [f"{field(w, now, up)}: {state_of(w, now, up)}" for w in ws[:LIST_MAX]] \
        + ([f"reserved: +{len(ws) - LIST_MAX} more"] if len(ws) > LIST_MAX else [])


def show_list():
    """reserve list: every window that has not ended, soonest first (at most LIST_MAX), as this caller may see it: its
    own CLIENT's with where each stands; then what windows bind here (LSK_RESERVE)."""
    if mode() == "off":
        raise off()
    now, up = clock(), up_now()
    ws = live(now, up)
    shown, size = [], 0
    for i, w in enumerate(ws[:LIST_MAX]):            # within LIST_BYTES with the count of the rest, by construction
        line = field(w, now, up) + (f": {state_of(w, now, up)}" if jobio.sees(w["peer"]) else "") + "\n"
        rest = f"reserved: +{len(ws) - i - 1} more\n" if i < len(ws) - 1 else ""
        if size + len((line + rest).encode()) > LIST_BYTES:
            break
        shown.append(w)
        size += len(line.encode())
    for w in shown:
        jobio.say(field(w, now, up) + (f": {state_of(w, now, up)}" if jobio.sees(w["peer"]) else ""))
    if len(ws) > len(shown):
        jobio.say(f"reserved: +{len(ws) - len(shown)} more")
    if not ws:
        jobio.say(f"no AVD window reserved on {settings.HOST}")
    jobio.say(f"reserve: LSK_RESERVE=slot on {settings.HOST}: while a window is open, the slots no AVD of its owner holds "
              "are its owner's; another owner's avd start is refused, or waits with queue=<min>" if mode() == "slot" else
              f"reserve: LSK_RESERVE=note on {settings.HOST}: a window is an announcement; another owner's avd start goes "
              "on and says a note: line")


def reap():
    """The reaper's pass: the files of ended windows go (every reader passes them by already: live; one that ended
    unused COOL_S after its end: reserve reads it till then), a file named as a window that is none (a link: never what
    it names), and a crash's old tmp file. A folder it cannot read is logged,
    and the rest of the reaper goes on."""
    try:
        sweep()
    except OSError as e:
        settings.elog("RESERVE", f"the AVD windows could not be swept: {e}")


def sweep():
    now, up = clock(), up_now()
    with held():
        fd = folder_fd()
        try:
            for name in os.listdir(fd):
                try:
                    st = os.stat(name, dir_fd=fd, follow_symlinks=False)
                except OSError:
                    continue
                if FILE_NAME.match(name):
                    w = read_one(fd, name)
                    t = unused_end(w) if w else None
                    cools = t is not None and now < t + COOL_S          # ended unused: its label waits (cooling)
                    if (w is None and now - st.st_mtime > jobio.BROKEN_GRACE_S) or (w and ended(w, now, up) and not cools):
                        remove(fd, name)
                elif name.startswith(".lsk-") and name.endswith(".tmp") and now - st.st_mtime > TMP_OLD_S:
                    remove(fd, name)
        finally:
            os.close(fd)
