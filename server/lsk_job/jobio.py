# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""A job's input and output: Refuse, say/out/tee (capped, one writer at a time), the job record and log (job_start,
job_end, its watcher), records written whole, the processes Lanstoke started (signal_recorded), run(), APK hashes."""
import atexit
import errno
import fcntl
import hashlib
import json
import os
import re
import select
import shutil
import signal
import stat
import subprocess
import sys
import threading
import time
from collections import deque
from pathlib import Path

from . import settings, watch, changes


# ----------------------------------------------------------------- helpers
class Refuse(Exception):
    pass


def avd_word(avd):
    """avd, when it keeps to the AVD-name rule (settings.WORD: letters, digits and . _ -, a letter or digit first, at
    most 64 characters), the only AVD names Lanstoke builds a path from (emus/, emus/stopped/, emus/ram/, a root mark,
    a PID namespace record, an emulator's log); any other is refused, whoever calls: a name like ../x reaches outside
    those folders."""
    if not isinstance(avd, str) or not settings.WORD.match(avd):
        raise Refuse("bad avd name")
    return avd


STDOUT_GONE = False


def write_out(data: bytes):
    """Write to the caller; a caller that went away (client dropped, server restarted) is not the job's
    end: the job goes on into its log and _out/<id>/, and the client fetches them later."""
    global STDOUT_GONE
    if STDOUT_GONE:
        return
    try:
        sys.stdout.buffer.write(data)
        sys.stdout.flush()
    except (BrokenPipeError, OSError):
        STDOUT_GONE = True
        sys.stdout = open(os.devnull, "w")


# ----------------------------------------------------------------- a job's output has a size (S-7)
# A command's answer is its own event file (lsk-server makes it lsk-job's stdout), and a job's log a file of its own:
# what a build in a box prints goes into both. Each is capped at LSK_LOG_MAX_MB: its first part, then, past that, only
# its last part, kept in memory and written when the job ends, after a line that says how many bytes were dropped.
TAIL_MAX = 4 * 2**20            # the last part kept of a capped output: at most this
END_ROOM = 64 * 2**10           # what still passes once the cut is written: the job's last lines (RESULT)


def log_max():
    """LSK_LOG_MAX_MB in bytes, at least 1 MB: the most a job's answer, its log, a box's log or a network log holds."""
    try:
        return max(1, int(settings.CONF["LSK_LOG_MAX_MB"])) * 2**20
    except ValueError:
        return 64 * 2**20


def cut_line(dropped, head, tail):
    """The line where a capped output dropped bytes."""
    return (f"dropped: {dropped} bytes of this output here (it passed LSK_LOG_MAX_MB={log_max() // 2**20}): its first "
            f"{head} and its last {tail} bytes are kept\n")


class Capped:
    """One output of this job (its answer, its log), capped at log_max(): what is put passes until the first part is
    full; past that only the last part is kept, in memory, and close() writes how many bytes were dropped, then that last
    part from a line's start. Positions (total) count every byte put, the dropped ones too."""

    def __init__(self, write):
        cap = log_max()
        self.write, self.tail_max = write, min(cap // 4, TAIL_MAX)
        self.room, self.passed, self.total, self.tail, self.last = cap - self.tail_max, 0, 0, bytearray(), b"\n"

    def put(self, data):
        self.total += len(data)
        if self.room > 0:
            part = data[:self.room]
            self.write(part)
            self.room -= len(part)
            self.passed += len(part)
            self.last = part[-1:] or self.last
            data = data[len(part):]
        if data:
            self.tail += data
            del self.tail[:max(0, len(self.tail) - self.tail_max)]

    def since(self, pos):
        """What was put from position pos on that is not written yet: (bytes dropped from there, the rest kept)."""
        start = self.total - len(self.tail)
        return max(0, start - max(pos, self.passed)), bytes(self.tail[max(0, pos - start):])

    def close(self):
        """Write what was dropped and the last part kept; then a little more passes again (the job's last lines)."""
        if self.total == self.passed:
            return
        dropped, tail = self.since(self.passed)
        nl = tail.find(b"\n")
        if dropped and 0 <= nl < len(tail) - 1:                # the last part from a line's start
            dropped, tail = dropped + nl + 1, tail[nl + 1:]
        text = ((b"" if self.last == b"\n" else b"\n") + cut_line(dropped, self.passed, len(tail)).encode()
                if dropped else b"") + tail
        self.write(text + (b"" if not text or text.endswith(b"\n") else b"\n"))
        self.passed, self.tail, self.room, self.last = self.total, bytearray(), END_ROOM, b"\n"


OUT_CUT = Capped(write_out)        # the caller's answer
LOG_CUT = None                     # the job's log, from job_start on


def out(data: bytes):
    OUT_CUT.put(data)


def write_log(data):
    LOGF.write(data)
    LOGF.flush()


def to_log(data: bytes):
    if LOG_CUT and LOGF and not LOGF.closed:
        LOG_CUT.put(data)


def close_cuts():
    """Write what the capped outputs kept of their last part (job_end, and at exit for one that ends otherwise)."""
    OUT_CUT.close()
    if LOG_CUT and LOGF and not LOGF.closed:
        LOG_CUT.close()


atexit.register(close_cuts)


SAID = deque(maxlen=40)        # the last lines this job said: logged with a failure
# The job's watcher (watch.py) says its lines from a thread of its own: what is said and what a tool prints (tee) go
# out one at a time, and a line said starts on a line of its own, never inside one a tool has not ended yet.
SAY_LOCK = threading.RLock()
AT_EOL = [True]                # the answer's last byte so far ends a line
FOLD = [None]                  # while a Gradle run prints: what of its output the answer shows (folded(), M-5)


def say(*a):
    text = " ".join(str(x) for x in a) + "\n"
    with SAY_LOCK:
        SAID.extend(text.rstrip("\n").splitlines())
        if FOLD[0] and (rest := FOLD[0].unfinished()):     # a line said comes after what the answer holds back
            out(rest)
        if not AT_EOL[0]:
            text = "\n" + text
        out(text.encode())
        to_log(text.encode())
        AT_EOL[0] = True


def new_id(kind):
    return f"{time.strftime('%Y%m%d-%H%M%S')}-{kind}-{os.getpid()}"


# every kind job_start writes a record of (a job id's middle part): jobs kind=<kind>[,<kind>...] takes these only
JOB_KINDS = ("gradle", "test", "avd-start", "avd-wipe", "avd-uninstall", "avd-create", "sdk-install", "instrument",
             "orchestrate", "screenshot", "ui-dump", "logcat", "shell", "pull")
ID_KIND = re.compile(r"^[0-9]{8}-[0-9]{6}-([a-z-]{1,24})-[0-9]{1,10}$")       # a job id: its kind


def id_kind(jid):
    """A job id's kind (JOB_KINDS), or '' for an id of another shape."""
    m = ID_KIND.match(jid) if isinstance(jid, str) else None
    return m.group(1) if m else ""


FD_SPEC = re.compile(r"localfilesystem:/proc/self/fd/([0-9]{1,4})")


def fds_named(argv):
    """The descriptor an adb argv names as its server socket (emu.adb_argv: adb -L localfilesystem:/proc/self/fd/N),
    which the child gets as it is (pass_fds), every other one closed. Only there: argv[1] -L, argv[2] the spec. A word
    elsewhere in argv (a CLIENT's shell word or instrumentation value) never hands lsk-job's descriptors on."""
    m = FD_SPEC.fullmatch(argv[2]) if len(argv) > 2 and argv[1] == "-L" and isinstance(argv[2], str) else None
    return (int(m.group(1)),) if m else ()


def run(argv, timeout=60, **kw):
    kw.setdefault("pass_fds", fds_named(argv))
    return subprocess.run(argv, capture_output=True, text=True, timeout=timeout, env=settings.env_base, **kw)


def project_dir(name):
    """A project folder of the peer's workspace: never a link (the box can put one there, to any folder of this
    host's user; clean would remove that folder's builds, S-4)."""
    if not settings.WORD.match(name) or name.startswith("_"):
        raise Refuse("bad project name")
    d = settings.WS / name
    if d.is_symlink():
        raise Refuse(f"'{name}' in your workspace is a link, not a project folder: lsk-client.sh remove {name}, then push it")
    if not (d.is_dir() and (d / "gradlew").is_file()):
        raise Refuse(f"project '{name}' not in your workspace (push it first: lsk-client.sh push <dir> {name})")
    return d


def ws_rel(rel):
    """A file path a CLIENT names in its workspace: plain words and /, no .. (read with copy_under, S-4)."""
    if not re.match(r"^[A-Za-z0-9._/-]{1,300}$", rel) or ".." in rel.split("/") or rel.startswith("/"):
        raise Refuse("bad path")
    return rel


JOB_ID = None
LOGF = None


def sees(peer):
    """True when this caller may see a peer's items in full (S-8): its own; everyone's for this host's user (local) and
    for Lanstoke itself (_system). Another CLIENT's work it sees only counted."""
    return peer == settings.PEER or settings.PEER in ("local", "_system")


def shown_peer(peer):
    """A peer's name as this caller may see it (S-8): never another CLIENT's. Lanstoke's own (_system) is Lanstoke."""
    if peer == "_system":
        return "Lanstoke"
    if sees(peer):
        return peer
    return f"{settings.HOST}'s user" if peer == "local" else "another CLIENT"


# ----------------------------------------------------------------- owner labels (M-8)
OWNER_WORD = re.compile(r"^owner=([A-Za-z0-9._-]{1,32})$")     # a session's label (dispatch.take_owner; jobs owner=)
ANY_OWNER = "any-owner"     # avd stop, box stop or cancel of what another label of this CLIENT started: anyway
REFUSAL_MAX = 240           # an owner refusal's line, REFUSE included, at most this many bytes (M-1)
STOPPED_WIDTH = 80          # a summary with an any-owner note before it (summary_text): the two this long at most


def owner_field(owner):
    """' owner=<label>' for a label, '' for none. Only in a line of the caller's own items (sees): another CLIENT never
    sees a label (status, avd list, state, jobs, a lock's holder: S-8 shows it that CLIENT only)."""
    return f" owner={owner}" if isinstance(owner, str) and owner else ""


def words_owned(cmd, owner, width=80):
    """A job's words as a list shows them, its session's label (owner_field) after them, within width bytes together
    (printable characters, cut at a character's end: watch.shown): a row of jobs or state is never wider with a label
    than the widest without one (M-1's caps)."""
    text, field = " ".join(map(str, cmd)) if isinstance(cmd, list) else str(cmd or ""), owner_field(owner)
    return watch.shown(text, width - len(field.encode())) + field


def other_label(owner, peer):
    """The label of another session of this CLIENT that an item (a job, an AVD, the box's use) belongs to, else '':
    none when the caller has no label (a request with none goes as before), the item has none or the caller's, or it
    is another CLIENT's (its own rules guard that). Lanstoke's own stops (the reaper, a refused start) never ask."""
    o = owner if isinstance(owner, str) else ""
    return o if settings.OWNER and o and o != settings.OWNER and peer == settings.PEER else ""


STOP_NOTE = re.compile(r"^(cancel|box stop|avd stop) by owner=[A-Za-z0-9._-]{1,32} \(any-owner\)$")   # stop_note
JOB_ID_WORD = re.compile(r"^[0-9A-Za-z_-]+$")      # a job id as a file name: no dot, no slash


def stop_note_path(jid):
    """M-8: jobs/<id>.stopped_by, the note an any-owner stop or cancel of another session leaves beside a job's record:
    never in the record, which only its own job writes (a write of it from here would race with its job_end)."""
    return settings.JOBS / f"{jid}.stopped_by"


def write_stop_note(jid, text):
    """The note beside a job's record, written whole (tmp + rename); a note already there (the stop that came first)
    is kept."""
    path = stop_note_path(jid)
    if path.exists():
        return
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    tmp.write_text(text + "\n")
    os.replace(tmp, path)


def stop_note(d):
    """Who ended a job with any-owner ('<how> by owner=<label> (any-owner)'), or '': from its record (its job_end
    copies the note there), else from the note beside it. Only a note of that shape is read."""
    note = d.get("stopped_by") if isinstance(d.get("stopped_by"), str) else ""
    jid = d.get("id")
    if not note and isinstance(jid, str) and JOB_ID_WORD.match(jid):
        try:
            note = stop_note_path(jid).read_text(errors="replace")[:200].strip()
        except OSError:
            return ""
    return note if STOP_NOTE.match(note) else ""


def summary_text(d, width=None):
    """A job's summary as jobs and state show it (width: its first bytes, printable, cut at a character's end); M-8:
    with who ended it with any-owner first (stop_note; another session of this CLIENT: only this CLIENT sees its jobs),
    whole, then the summary, the two at most STOPPED_WIDTH bytes."""
    text = str(d.get("summary", ""))
    if note := stop_note(d):
        return watch.shown(f"{note}; {text}" if text else note, max(STOPPED_WIDTH, len(note)))
    return watch.shown(text, width) if width else text


def owner_refusal(what, owner, detail, verb, cmd):
    """M-8's refusal of a stop or a cancel: '<what> owner=<label> of this CLIENT (<detail>); to <verb> it anyway: <cmd>
    any-owner', one line of at most REFUSAL_MAX bytes with its REFUSE, by construction: past that 'add any-owner' (the
    command not repeated: an AVD's name may be 64 characters, a label 32), then the detail's last parts (', ...')
    left out, then the line cut (no job kind, pid, span or name that lsk-job writes reaches that)."""
    parts = detail.split(", ")
    for keep in range(len(parts), 0, -1):
        head = f"{what} owner={owner} of this CLIENT ({', '.join(parts[:keep])}); to {verb} it anyway: "
        for line in ((f"{head}{cmd} {ANY_OWNER}",) if keep == len(parts) else ()) + (f"{head}add {ANY_OWNER}",):
            if len(f"REFUSE {line}".encode()) <= REFUSAL_MAX:
                return Refuse(line)
    return Refuse(line.encode()[:REFUSAL_MAX - len("REFUSE ")].decode(errors="ignore"))


# ----------------------------------------------------------------- records: written whole, read guarded (S-9)
def write_record(path, d):
    """A record (JSON) written whole: a reader sees the one before or this one, never half of it (tmp + rename)."""
    path = Path(path)
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    tmp.write_text(json.dumps(d))
    os.replace(tmp, path)


BROKEN_GRACE_S = 5      # a broken record this new may still be being written (by code from before S-9): only skipped


def read_record(path):
    """A record as a dict; None when it is gone, unreadable or broken. Only a broken one (not JSON, or JSON that is
    not an object) is moved aside to <name>.broken and logged once (errors.log, RECORD), so nothing that lists
    records stumbles on it again. One that cannot be read (permissions, an I/O error, a folder in its place) stays
    where it is: logged, None."""
    path = Path(path)
    try:
        d = json.loads(path.read_text())
        if isinstance(d, dict):
            return d
    except FileNotFoundError:
        return None
    except ValueError:                                 # not JSON (UnicodeDecodeError included)
        pass
    except OSError as e:
        settings.elog("RECORD", f"a record could not be read, left as it is: {path.parent.name}/{path.name} "
                                f"({type(e).__name__}: {e.strerror or e})")
        return None
    try:
        if time.time() - path.stat().st_mtime < BROKEN_GRACE_S:
            return None
        os.replace(path, path.with_name(f"{path.name}.broken"))
    except OSError:
        return None                                    # gone, or another reader moved it first (and logged it)
    settings.elog("RECORD", f"a broken record was skipped and moved aside: {path.parent.name}/{path.name}.broken")
    return None


# ----------------------------------------------------------------- the processes Lanstoke started (S-5)
# A record (a job's, an AVD's) names a process by its pid, and a pid is reused: after a reboot, or once the process
# ended. So a record keeps the boot (boot_id) and the process's start time (ticks: clock ticks since boot, field 22 of
# /proc/<pid>/stat), and a signal goes only through a pidfd opened on that pid and checked against both. Never by a
# bare pid, a name, a command line or a pattern.
BOOT_ID = Path("/proc/sys/kernel/random/boot_id")


def boot_id():
    try:
        return BOOT_ID.read_text().strip()
    except OSError:
        return ""


def proc_stat(pid):
    """(state, process group, session, start ticks) of a process, from /proc/<pid>/stat read after the last ')' (a
    process's name may hold one); None when it is gone."""
    try:
        with open(f"/proc/{int(pid)}/stat", "rb") as f:
            s = f.read()
        x = s[s.rindex(b")") + 2:].split()
        return x[0].decode(), int(x[2]), int(x[3]), int(x[19])
    except (OSError, ValueError, IndexError):
        return None


def started_at(ticks):
    """A start time in clock ticks since boot (field 22 of /proc/<pid>/stat) as seconds since the epoch, or None."""
    try:
        with open("/proc/stat") as f:
            btime = next(int(l.split()[1]) for l in f if l.startswith("btime "))
        return btime + ticks / os.sysconf("SC_CLK_TCK")
    except (OSError, ValueError, StopIteration):
        return None


def proc_stamp(pid):
    """What a record keeps of a process Lanstoke started, to know it again: its pid, this boot, its start ticks."""
    st = proc_stat(pid)
    return {"pid": pid, "boot_id": boot_id(), "ticks": st[3] if st else None}


def stamped(rec):
    """True when a record names its process by boot and start ticks (one written before S-5 does not)."""
    return isinstance(rec.get("pid"), int) and isinstance(rec.get("ticks"), int) and bool(rec.get("boot_id"))


def rec_alive(rec):
    """Whether the process a record names still runs: for a stamped record, this boot and the same start ticks, and
    no zombie. For one written before S-5, its pid answers, as before; such a record is never signalled."""
    pid = rec.get("pid")
    if not isinstance(pid, int) or pid <= 0:
        return False
    if not stamped(rec):
        try:
            os.kill(pid, 0)
            return True
        except OSError:
            return False
    st = proc_stat(pid) if rec["boot_id"] == boot_id() else None
    return bool(st) and st[3] == rec["ticks"] and st[0] != "Z"


def send_checked(pid, ticks, sig, lead=None):
    """Signal one process through a pidfd, after its start ticks (and, with lead, its group or session) are read again
    and still match: a pid reused before the pidfd was opened fails that check, and the pidfd keeps to the process it
    was opened on. A zombie is skipped. True when sent."""
    try:
        fd = os.pidfd_open(pid)
    except OSError:
        return False
    try:
        st = proc_stat(pid)
        if not st or st[3] != ticks or st[0] == "Z" or (lead is not None and lead not in (st[1], st[2])):
            return False
        signal.pidfd_send_signal(fd, sig)
        return True
    except OSError:
        return False
    finally:
        os.close(fd)


def signal_recorded(rec, sig, group=False):
    """Send sig (0: only look) to the process a record names; with group, to its process group and session: each
    process whose group or session is that process's pid and that started no earlier than it, each through a pidfd
    of its own (send_checked), again until a pass finds none new (one forked meanwhile). A record from an earlier boot,
    or one without start ticks (written before S-5), is never signalled: (0, why). Returns (how many, why none)."""
    if not stamped(rec):
        return 0, "its record has no start time (written before Lanstoke kept one), so its pid may be another process's"
    if rec["boot_id"] != boot_id():
        return 0, "its record is from before this host last started"
    pid, ticks = rec["pid"], rec["ticks"]
    st = proc_stat(pid)
    if st and st[3] != ticks:
        return 0, "its pid is another process's now"
    if not group:
        return (1, "") if send_checked(pid, ticks, sig) else (0, "it no longer runs")
    # The leader may be gone while its group and session run on: the kernel keeps a pid number while any process
    # still has it as its group or session, so no new process gets it meanwhile. Once that pid is another process's
    # (other ticks), the group and session are wholly gone: whatever has it as group or session now is that other
    # process's, and nothing more is signalled. Left open: all of them gone, the pid reused by a process that makes a
    # session of its own, forks, and ends before this looks: its child would pass. That takes the same pid within
    # this call, a new session and a leader gone again, all in it.
    def reused():
        st = proc_stat(pid)
        return st is not None and st[3] != ticks
    done = set()
    for _ in range(5):
        new = 0
        if reused():
            break
        for name in os.listdir("/proc"):
            s = proc_stat(name) if name.isdigit() else None
            if s and pid in (s[1], s[2]) and s[3] >= ticks and (int(name), s[3]) not in done and not reused() \
                    and send_checked(int(name), s[3], sig, lead=pid):
                done.add((int(name), s[3]))
                new += 1
        if not new:
            break
    return len(done), "" if done else "nothing of it runs any more"


def wait_gone(rec, timeout):
    """Wait up to timeout s for the process a stamped record names to end: its pidfd turns readable when it does. True
    once it is gone (or the pid is another process's: the recorded one is gone too)."""
    if not rec_alive(rec):
        return True
    try:
        fd = os.pidfd_open(rec["pid"])
    except OSError:
        return True
    try:
        st = proc_stat(rec["pid"])
        if not st or st[3] != rec["ticks"]:
            return True
        select.select([fd], [], [], timeout)
        return not rec_alive(rec)
    finally:
        os.close(fd)


def pid_levels(pid):
    """How many PID namespaces deep a process runs, as /proc sees it: the NSpid line of /proc/<pid>/status. None when
    it is gone or the kernel has no such line."""
    try:
        with open(f"/proc/{int(pid)}/status", "rb") as f:
            for line in f:
                if line.startswith(b"NSpid:"):
                    return len(line.split()) - 1
    except (OSError, ValueError):
        pass
    return None


def pidns_key(pid):
    """(device, inode) of a process's PID namespace: what names it, or None."""
    try:
        st = os.stat(f"/proc/{int(pid)}/ns/pid")
        return st.st_dev, st.st_ino
    except (OSError, ValueError):
        return None


def child_pids(pid):
    try:
        return [int(c) for t in os.listdir(f"/proc/{int(pid)}/task")
                for c in open(f"/proc/{int(pid)}/task/{t}/children").read().split()]
    except (OSError, ValueError):
        return []


PIDNS = settings.LSK / "pidns"     # the PID namespaces of Lanstoke's boxes and AVDs of their own network (S-6)


def record_pidns(name, root, wait_s=10):
    """Record the PID namespace that a box (box-<peer>) or an AVD of its own network (avd-<avd>) runs in: the first
    process below root that runs deeper than lsk-job, bwrap's child, the namespace's first process. Kept by its pid,
    this boot, its start time and the namespace's inode. Waits up to wait_s for it to appear. True when recorded."""
    kind, _, part = name.partition("-")
    if kind not in ("box", "avd") or not settings.WORD.match(part):
        raise Refuse(f"bad PID namespace record name: {ascii(name[:80])}")
    mine, t0 = pid_levels(os.getpid()), time.time()
    while mine is not None:
        seen, todo = set(), [int(root)]
        while todo:
            p = todo.pop(0)
            if p in seen:
                continue
            seen.add(p)
            lv = pid_levels(p)
            if lv is not None and lv > mine:
                key = pidns_key(p)
                if not key or key == pidns_key(os.getpid()):
                    return False
                PIDNS.mkdir(mode=0o700, exist_ok=True)
                write_record(PIDNS / f"{name}.json", {"what": name, **proc_stamp(p), "ns": key[1], "ns_dev": key[0]})
                return True
            todo += child_pids(p)
        if time.time() - t0 >= wait_s or proc_stat(root) is None:
            break
        time.sleep(0.05)
    return False


NS_GET_PARENT = 0xB702     # ioctl on a namespace's fd: its parent namespace, as a new fd (linux/nsfs.h, _IO(0xb7, 2))
PIDNS_DEPTH_MAX = 33       # the kernel nests PID namespaces 32 deep at most


def lanstoke_pidns(pid):
    """True when a process runs in a PID namespace Lanstoke recorded for one of its boxes or AVDs (record_pidns; this
    boot, its first process still the one recorded), or in one made inside it, however deep: the process's namespace
    and its parents (NS_GET_PARENT, up to this process's own) are compared, by device and inode, with the recorded
    ones. A box can name a process like Gradle or an emulator, so such a process is never local use (S-6). Any other
    namespace (Flatpak, a container) is the SERVER user's own, and so is a process whose namespace cannot be told.
    The kernel keeps a namespace's parent: no process inside can leave its box's line, however many it starts."""
    mine, its = pid_levels(os.getpid()), pid_levels(pid)
    if mine is None or its is None or its <= mine:
        return False
    recs = [d for f in (PIDNS.glob("*.json") if PIDNS.is_dir() else [])
            if (d := read_record(f)) and stamped(d) and rec_alive(d) and isinstance(d.get("ns"), int)]
    if not recs:
        return False
    spaces = {(d.get("ns_dev"), d["ns"]) for d in recs}
    own = pidns_key(os.getpid())
    try:
        fd = os.open(f"/proc/{int(pid)}/ns/pid", os.O_RDONLY | os.O_CLOEXEC)
    except (OSError, ValueError):
        return False
    try:
        for _ in range(PIDNS_DEPTH_MAX):
            st = os.fstat(fd)
            if (st.st_dev, st.st_ino) in spaces or (None, st.st_ino) in spaces:   # (None, inode): a record before ns_dev
                return True
            if (st.st_dev, st.st_ino) == own:
                return False
            try:
                parent = fcntl.ioctl(fd, NS_GET_PARENT)
            except OSError:              # EPERM: above this process's own namespace; none of Lanstoke's is there
                return False
            os.close(fd)
            fd = parent
        return False
    finally:
        os.close(fd)


# ----------------------------------------------------------------- where the box can plant links (S-1, S-4)
# Code in a peer's box can write its workspace (_out included), its box folder and its /tmp, and put a link at any
# part of a path there; lsk-job runs as the SERVER's user and sees the whole host. So lsk-job reads and writes there
# following no link: each folder is opened from the one before it with O_NOFOLLOW; where it writes, a link or a file
# where a folder belongs is replaced by a folder, and a file is written by tmp + rename.
DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
GONE = (errno.ENOENT, errno.ELOOP, errno.ENOTDIR)     # a source that went, or is reached through a link: skipped


def open_dir(name, dir_fd, mode=0o755):
    """The folder <name> in dir_fd, made when missing; never through a link."""
    try:
        return os.open(name, DIR_FLAGS, dir_fd=dir_fd)
    except FileNotFoundError:
        pass
    except OSError as e:
        if e.errno not in (errno.ELOOP, errno.ENOTDIR):  # a link or a file: not Lanstoke's folder
            raise
        os.unlink(name, dir_fd=dir_fd)
    try:
        os.mkdir(name, mode, dir_fd=dir_fd)
    except FileExistsError:
        pass
    return os.open(name, DIR_FLAGS, dir_fd=dir_fd)


def walk_dirs(top_fd, parts, mode=0o755):
    """A new fd of top/<parts...>, each folder opened or made by open_dir; the caller closes it."""
    fd = os.dup(top_fd)
    try:
        for name in parts:
            nfd = open_dir(name, fd, mode)
            os.close(fd)
            fd = nfd
    except BaseException:
        os.close(fd)
        raise
    return fd


def open_tmp(dir_fd, name, mode):
    """(name, fd) of a new file beside <name>, renamed over it once written."""
    tmp = f".lsk-{os.getpid()}.tmp"                  # short: a long report name must still fit
    try:
        os.unlink(tmp, dir_fd=dir_fd)
    except FileNotFoundError:
        pass
    return tmp, os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode, dir_fd=dir_fd)


def write_under(top, rel, data, dir_mode=0o755, mode=0o644):
    """Write <top>/<rel> (top: a folder of Lanstoke's, or an fd of one; rel's folders may be the box's): text or bytes,
    following no link in rel."""
    parts = Path(rel).parts
    top_fd = top if isinstance(top, int) else os.open(top, DIR_FLAGS)
    try:
        fd = walk_dirs(top_fd, parts[:-1], dir_mode)
    finally:
        if not isinstance(top, int):
            os.close(top_fd)
    try:
        tmp, f = open_tmp(fd, parts[-1], mode)
        with os.fdopen(f, "wb") as out:
            out.write(data.encode() if isinstance(data, str) else data)
        os.replace(tmp, parts[-1], src_dir_fd=fd, dst_dir_fd=fd)
    finally:
        os.close(fd)


def under_parts(rel):
    """rel's parts, below the folder it is taken from: OSError (EINVAL) for none, or for a part that is .., . or
    empty, which would lead out of it or nowhere."""
    parts = Path(rel).parts
    if not parts or Path(rel).is_absolute() or any(x in ("", ".", "..") for x in parts):
        raise OSError(errno.EINVAL, f"not a path below its folder: {rel}")
    return parts


def open_under(root, rel):
    """A read fd of root/rel, none of rel's parts followed if it is a link (ELOOP or ENOTDIR then); never blocks
    on a FIFO. A part that is .. (or . or empty) is refused (OSError), so it never leads out of root."""
    parts = under_parts(rel)
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        for name in parts[:-1]:
            nfd = os.open(name, DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = nfd
        return os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    finally:
        os.close(fd)


def ws_root(path):
    """The folder of the peer's that holds path, the box's /tmp or the workspace, from which a read follows no
    link (S-4); None for a path in neither."""
    for top in (settings.BOX_TMP, settings.WS):
        if Path(path).is_relative_to(top):
            return top
    return None


def open_ws(path):
    """A read fd of a file in the workspace or the box's /tmp (open_under from ws_root), or None when it went, is
    reached through a link, lies elsewhere or cannot be opened."""
    root = ws_root(path)
    if root is None or Path(path) == root:
        return None
    try:
        return open_under(root, Path(path).relative_to(root))
    except OSError:
        return None


def open_regular(path, since=None):
    """(fd, stat) of a regular file in the workspace or the box's /tmp (open_ws), its type checked on the fd before
    any read; None (no fd left open) when there is none, it is a folder, a FIFO or anything else, or, with since, it
    was last written before since (a time)."""
    fd = open_ws(path)
    if fd is None:
        return None
    try:
        st = os.fstat(fd)
    except OSError:
        os.close(fd)
        return None
    if not stat.S_ISREG(st.st_mode) or (since is not None and st.st_mtime < since):
        os.close(fd)
        return None
    return fd, st


def read_under(path, limit=20_000_000, since=None):
    """(bytes, stat) of a regular file in the workspace or the box's /tmp, read following no link (S-4): every
    file lsk-job reads there but the outputs it copies (out_copy) comes through here. At most limit bytes. None
    when it went, is no regular file (a FIFO never blocks), is reached through a link, lies elsewhere, or (since)
    was last written before since: such a file is not read at all."""
    got = open_regular(path, since)
    if got is None:
        return None
    with os.fdopen(got[0], "rb") as f:
        try:
            return f.read(limit), got[1]
        except OSError:
            return None


def chmod_under(path, mode):
    """chmod a regular file of the workspace through an fd opened following no link (a link is left as it is)."""
    fd = open_ws(path)
    if fd is None:
        return False
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return False
        os.fchmod(fd, mode)
        return True
    finally:
        os.close(fd)


def remove_under(path):
    """Remove a folder (and all in it) or a file of the workspace or the box's /tmp, its path walked following no
    link: a link on the way (the box can swap a folder for one at any time) removes nothing. True when gone."""
    root = ws_root(path)
    if root is None or Path(path) == root:
        return False
    try:
        parts = under_parts(Path(path).relative_to(root))     # never .. out of it
        fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    except OSError:
        return False
    try:
        for name in parts[:-1]:
            nfd = os.open(name, DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = nfd
        if stat.S_ISDIR(os.lstat(parts[-1], dir_fd=fd).st_mode):
            shutil.rmtree(parts[-1], ignore_errors=True, dir_fd=fd)   # fd-based: follows no link inside it either;
                                                                      # as much as it can, as before
        else:
            os.unlink(parts[-1], dir_fd=fd)
        return True
    except OSError:
        return False
    finally:
        os.close(fd)


def copy_under(path, dest):
    """Copy a regular file of the workspace, read following no link (S-4), to dest, a new file in a folder of
    Lanstoke's: what a tool outside the box (adb install) then reads is the file checked, not one the box swapped
    in later. (sha256 of the bytes copied, size), or None when it is not there (or a link, or no regular file)."""
    got = open_regular(path)
    if got is None:
        return None
    with os.fdopen(got[0], "rb") as f:
        h, n, secs = hashlib.sha256(), 0, 0.0
        with open(dest, "xb") as out:
            while chunk := f.read(1 << 20):
                t0 = time.monotonic()
                h.update(chunk)
                secs += time.monotonic() - t0
                n += len(chunk)
                out.write(chunk)
    hashed(n, secs)
    return h.hexdigest(), n


OUT_FD = None          # (job id, fd of _out/<id>/), opened once per job from the workspace's top (S-4)


def out_fd():
    """The fd of this job's _out/<id>/: _out and <id> opened from the workspace following no link (a link the box
    put there is replaced by a folder). Kept for the job's life: if the box renames _out later, the job's files
    still go into the folder opened here, which the rename kept inside the workspace."""
    global OUT_FD
    if OUT_FD and OUT_FD[0] == JOB_ID:
        return OUT_FD[1]
    settings.WS.mkdir(parents=True, exist_ok=True)
    ws = os.open(settings.WS, os.O_RDONLY | os.O_DIRECTORY)
    try:
        d = walk_dirs(ws, ["_out", JOB_ID])
    finally:
        os.close(ws)
    if OUT_FD:
        os.close(OUT_FD[1])
    OUT_FD = (JOB_ID, d)
    return d


def out_write(rel, data):
    """Write _out/<id>/<rel> (text or bytes), following no link."""
    write_under(out_fd(), rel, data)


def out_copy(src, rel, root=None, want_hash=False):
    """Copy a regular file to _out/<id>/<rel>, following no link there, its time kept. src: a path whose last part
    is never followed; with root, a path under root none of whose parts is followed. Returns (sha256 of the bytes
    copied or None, size, seconds spent hashing), or None when src went, is no regular file or is reached through
    a link."""
    try:
        sfd = open_under(root, src) if root is not None else \
            os.open(src, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError as e:
        if e.errno in GONE or e.errno == errno.EINVAL:           # EINVAL: a .. part (open_under)
            return None
        raise
    try:
        st = os.fstat(sfd)
        if not stat.S_ISREG(st.st_mode):
            return None
        parts = Path(rel).parts
        fd = walk_dirs(out_fd(), parts[:-1])
        try:
            tmp, f = open_tmp(fd, parts[-1], 0o644)
            h, n, secs = (hashlib.sha256() if want_hash else None), 0, 0.0
            with os.fdopen(f, "wb") as out:
                while chunk := os.read(sfd, 1 << 20):
                    if h:
                        t0 = time.monotonic()
                        h.update(chunk)
                        secs += time.monotonic() - t0
                    n += len(chunk)
                    out.write(chunk)
            os.utime(tmp, ns=(st.st_atime_ns, st.st_mtime_ns), dir_fd=fd, follow_symlinks=False)
            os.replace(tmp, parts[-1], src_dir_fd=fd, dst_dir_fd=fd)
        finally:
            os.close(fd)
    finally:
        os.close(sfd)
    return (h.hexdigest() if h else None), n, secs


def out_move(src, rel):
    """Move a regular file of a folder of Lanstoke's own to _out/<id>/<rel>, following no link there (a copy when the
    two are on different file systems)."""
    if not stat.S_ISREG(os.lstat(src).st_mode):
        return
    parts = Path(rel).parts
    fd = walk_dirs(out_fd(), parts[:-1])
    try:
        os.replace(src, parts[-1], dst_dir_fd=fd)
        return
    except OSError as e:
        if e.errno != errno.EXDEV:
            raise
    finally:
        os.close(fd)
    out_copy(src, rel)


JOB_REC = None         # this job's record, as last written


def record_words(words):
    """A job's words as its record keeps them: an env=NAME=value word as env=NAME=… (S-8): the name, never the value."""
    return [f"env={w[4:].partition('=')[0]}=…" if w.startswith("env=") else w for w in words]


def job_start(kind, words, avd=None):
    """A job's record and log; avd: the AVD it runs on (M-8: avd stop of it is refused to another label meanwhile)."""
    global JOB_ID, LOGF, LOG_CUT, JOB_REC
    JOB_ID = new_id(kind)
    out_fd()                                    # _out/<id>/, following no link (S-4)
    LOGF = open(settings.LOGS / f"{JOB_ID}.log", "wb")
    LOG_CUT = Capped(write_log)
    JOB_REC = {"id": JOB_ID, "peer": settings.PEER, "who": settings.WHO, "cmd": record_words(words),
               **({"owner": settings.OWNER} if settings.OWNER else {}),          # M-8: the session's label, if any
               **({"avd": avd} if avd else {}),
               **proc_stamp(os.getpid()), "start": time.time(), "mono_start": time.monotonic(), "status": "running"}
    write_record(settings.JOBS / f"{JOB_ID}.json", JOB_REC)
    watch.begin(JOB_ID, kind)                   # its progress file, quiet lines (LSK_WATCH)
    return JOB_ID


class folded:
    """with jobio.folded(fold): while a tool's output goes through tee, the answer shows what fold.feed() returns of it
    (M-5: AGP's count lines of a Gradle run, folded); the job's log and its watcher get all of it. At the block's end
    the answer gets what the fold still held."""

    def __init__(self, fold):
        self.fold = fold

    def __enter__(self):
        FOLD[0] = self.fold
        return self.fold

    def __exit__(self, *exc):
        with SAY_LOCK:
            FOLD[0] = None
            if rest := self.fold.end():
                out(rest)


ENDED = {}             # the job whose record says its end (job_end wrote it): its verdict, summary, its RESULT said
END_BEGUN = {}         # the job whose end began: a second call reads its record first (a cut may fall after its write)
END_HOLD_S = 30        # a job's end under a cancel: it waits this long for the end, then cuts it


def job_end(verdict, summary):
    """The job's record ends (written whole again, also when the file went or broke meanwhile), its capped outputs
    write what they kept, then RESULT. The watcher stops first: its phases (seconds, the longest quiet gap of each) go
    into the record, and run_s, the time of its watched phases (its runs, never a wait: what an ETA is made of), and
    tasks, its Gradle tasks (what a later run like it counts its tenths against, M-3).
    Once a job: the verdict its record says first stands. A cancel that comes during its end waits for it (at most
    END_HOLD_S, then it cuts it) and is dropped once it ended; a second call (dispatch.run's, for a cancel or an error that
    came after it) changes nothing once the record says the end (ENDED), so its record, its answer's RESULT and the
    RESULT line its followers read say the same. Before that (its end cut at the bound, its record not written) the
    second call ends the job as it says (aborted). A cut that fell after the record's write and before ENDED: the
    second call finds the end in the record (written_end) and finishes that end, its verdict as the record says."""
    with term_held(END_HOLD_S, act=False):
        if JOB_ID is not None and ENDED.get("id") == JOB_ID:
            return
        if JOB_ID is not None and END_BEGUN.get("id") == JOB_ID and (rec := written_end()):
            verdict, summary = rec["status"], str(rec.get("summary") or "")
            ENDED.update(id=JOB_ID, verdict=verdict, summary=summary, told=False, from_record=True)
            _end_tail(verdict, summary)
            return
        END_BEGUN["id"] = JOB_ID
        _job_end(verdict, summary)


def written_end():
    """This job's record, when it says the job's end (its own first end wrote it: no one else ends a live job's
    record); else None (still running, or not readable)."""
    rec = read_record(settings.JOBS / f"{JOB_ID}.json")
    if rec and rec.get("id") == JOB_ID and rec.get("status") not in (None, "running") and rec.get("end"):
        return rec
    return None


def _job_end(verdict, summary):
    phases = watch.finish()
    if JOB_REC is not None and JOB_REC.get("id") == JOB_ID:
        JOB_REC.update(status=verdict, end=time.time(), mono_end=time.monotonic(), summary=summary, phases=phases,
                       run_s=watch.run_s(phases), **changes.record_fields())
        if note := stop_note(JOB_REC):          # M-8: who ended it with any-owner (another session), from beside it
            JOB_REC["stopped_by"] = note
        write_record(settings.JOBS / f"{JOB_ID}.json", JOB_REC)
    ENDED.update(id=JOB_ID, verdict=verdict, summary=summary, told=False)    # its record says it: the job ended
    _end_tail(verdict, summary)


def _end_tail(verdict, summary):
    """What follows the record's end: the cut outputs, RESULT, job.log into _out, the change file's RESULT."""
    try:                                                   # into the job's log as well: log <id> shows the end
        close_cuts()
        say(f"RESULT {JOB_ID} {verdict} {summary}")
        ENDED["told"] = True
        say(f"detail: results in workspace _out/{JOB_ID}/  (lsk-client.sh pull _out/{JOB_ID} <local-dir>)")
    finally:
        try:
            if LOGF and not LOGF.closed:
                LOGF.close()
                log_copy()
        finally:
            changes.on_end(verdict, summary)      # last: a follower that reads it finds the job's results whole (M-3)


def log_copy():
    """job.log into _out/<id>/; one that fails is a warning (errors.log), never the job's verdict: log <id> has it."""
    try:
        out_copy(settings.LOGS / f"{JOB_ID}.log", "job.log")
    except Exception as e:  # noqa: BLE001
        settings.elog("ERROR", f"job {JOB_ID}: its log was not copied into _out/{JOB_ID}/ ({e!r}); its verdict stands: "
                               f"lsk-client.sh log {JOB_ID}")


def tee(data: bytes):
    """What a tool the job runs prints: to the answer (through the fold of a Gradle run, M-5) and the log, and to the
    job's watcher (new output is progress)."""
    with SAY_LOCK:
        shown = FOLD[0].feed(data) if FOLD[0] else data
        if shown:
            out(shown)
        to_log(data)
        if data:
            AT_EOL[0] = data.endswith(b"\n")
        watch.saw(data)


TERM_HOLD = {"until": None, "got": False, "timer": None}   # term_held: while a change for good and its stop run


def on_term(signum, frame):
    """A cancel, a stop or a dropped connection (SIGTERM): the job ends here (KeyboardInterrupt), but within
    term_held it is noted and acted on once the hold ends, or at its bound."""
    h = TERM_HOLD
    if h["until"] is not None and time.monotonic() < h["until"]:
        h["got"] = True
        if h["timer"] is None:              # the bound: a SIGTERM again then, which ends the job wherever it is
            h["timer"] = threading.Timer(max(h["until"] - time.monotonic(), 0) + 0.05,
                                         lambda: os.kill(os.getpid(), signal.SIGTERM))
            h["timer"].daemon = True
            h["timer"].start()
        return
    raise KeyboardInterrupt


class term_held:
    """What changes an AVD for good, and its stop, run to their end under a cancel (M-6): a SIGTERM meanwhile is
    noted and acted on when the hold ends, at most bound_s after it began (then wherever the job is). A second
    cancel waits the same way: a writable AVD's stop is never cut short. Nested holds keep the outer one's bound.
    act=False: one noted is dropped at the end (the job already ends: its record is written whole)."""

    def __init__(self, bound_s, act=True):
        self.bound_s, self.act, self.outer = bound_s, act, False

    def __enter__(self):
        self.outer = TERM_HOLD["until"] is None
        if self.outer:
            TERM_HOLD.update(until=time.monotonic() + self.bound_s, got=False, timer=None)
        return self

    def __exit__(self, kind, value, tb):
        if not self.outer:
            return False
        got, timer = TERM_HOLD["got"], TERM_HOLD["timer"]
        TERM_HOLD.update(until=None, got=False, timer=None)
        if timer is not None:
            timer.cancel()
        if got and kind is None and self.act:
            raise KeyboardInterrupt
        return False


CHANGED = []        # what this job changed for good so far (an AVD wiped, an app uninstalled): its RESULT names it


def changed_note():
    """' (<what changed>; ...)' for a job that ends before its RESULT could say it, else ''."""
    return f" ({'; '.join(CHANGED)})" if CHANGED else ""


signal.signal(signal.SIGTERM, on_term)


# ----------------------------------------------------------------- which build: SHA-256 in the answer (I-1)
HASHED = {"files": 0, "bytes": 0, "s": 0.0}        # what this job spent hashing, said by hashes_line()


def sha256_file(path, root=None):
    """(hex, size) of a file, read in 1 MB parts; its last part is never a link; with root, path is under root and
    none of its parts is followed (S-4)."""
    t0 = time.monotonic()
    h, n = hashlib.sha256(), 0
    fd = open_under(root, Path(path).relative_to(root)) if root is not None else \
        os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        regular = stat.S_ISREG(os.fstat(fd).st_mode)
    except OSError:
        regular = False
    if not regular:                                  # checked before fdopen, which leaves a folder's fd open
        os.close(fd)
        raise OSError(errno.EINVAL, f"no regular file: {path}")
    with os.fdopen(fd, "rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
            n += len(chunk)
    hashed(n, time.monotonic() - t0)
    return h.hexdigest(), n


def hashed(nbytes, secs, files=1):
    HASHED["files"] += files
    HASHED["bytes"] += nbytes
    HASHED["s"] += secs


def hashes_line():
    """What hashing cost this job, said before RESULT: hashes: N files, X MB, Y ms."""
    return (f"hashes: {HASHED['files']} file{'s' if HASHED['files'] != 1 else ''}, {HASHED['bytes'] / 1e6:.1f} MB, "
            f"{HASHED['s'] * 1000:.0f} ms")


def sha_field(hexes, keep=4):
    """RESULT's sha256= field: 12-hex prefixes, at most `keep`, then +N; the full hashes are on the lines before."""
    if not hexes:
        return ""
    return " sha256=" + ",".join(h[:12] for h in hexes[:keep]) + (f",+{len(hexes) - keep}" if len(hexes) > keep else "")


def mb(n):
    return f"{n / 1e6:.1f} MB"


def log_pos():
    """Where the job's log stands now, for a later job_log(from=...): every byte said so far, dropped ones too (S-7)."""
    return LOG_CUT.total if LOG_CUT else 0


def job_log(start=0):
    """The job's log from position start (log_pos()) as text: what its file holds, then, past LSK_LOG_MAX_MB, a line for
    the bytes dropped and what is kept of its last part (S-7)."""
    LOGF.flush()
    c = LOG_CUT
    head = b""
    if start < c.passed:
        with open(settings.LOGS / f"{JOB_ID}.log", "rb") as f:
            f.seek(start)
            head = f.read(c.passed - start)
    dropped, tail = c.since(start)
    return (head + (cut_line(dropped, c.passed, len(tail)).encode() if dropped else b"") + tail).decode(errors="replace")


# ----------------------------------------------------------------- a log that lsk-logcap may move to <log>.1
def log_mark(path):
    """(size, inode) of a log now: where what is written from now on begins, and in which file. (0, None) when there is
    no such file yet (what comes is all new)."""
    try:
        st = os.stat(path)
        return st.st_size, st.st_ino
    except OSError:
        return 0, None


def log_since(path, start, ino=None, limit=4_000_000):
    """What a log got since its mark (start, ino from log_mark) as text, at most `limit` bytes. lsk-logcap moves a log
    that is full to <log>.1 before it writes on, into a new file at <log>: when <log> is no longer the marked file, the
    rest of .1 from start (when .1 is that file), then the new <log> from its first byte. A start that is no offset in
    the file (a mark from before; a file cut shorter): its last `limit` bytes. '' when nothing can be read."""
    def read(p, at, n):
        with open(p, "rb") as f:
            size = f.seek(0, os.SEEK_END)
            f.seek(at if isinstance(at, int) and 0 <= at <= size else max(0, size - n))
            return f.read(n)
    data = b""
    if ino is not None:
        try:
            moved = os.stat(path).st_ino != ino
        except OSError:
            moved = True
        if moved:
            try:
                if os.stat(f"{path}.1").st_ino == ino:
                    data = read(f"{path}.1", start, limit)
            except OSError:
                pass
            start = 0
    if len(data) < limit:
        try:
            data += read(path, start, limit - len(data))
        except OSError:
            pass
    return data.decode(errors="replace")
