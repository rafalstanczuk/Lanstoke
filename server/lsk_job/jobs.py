# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Job records: jobs, a peer's own job, the reaper."""
import os
import re
import time
import traceback
from pathlib import Path

from . import settings, avds, emu, jobio, locks, overview, reserve, store, tickets, watch, box, changes


def running_ids(peer=None):
    """Ids of the Lanstoke jobs whose process still runs (its boot and start time checked, S-5): one peer's, or every
    peer's. A broken record is skipped (S-9)."""
    ids = set()
    for f in settings.JOBS.glob("*.json"):
        d = jobio.read_record(f)
        if d and d.get("status") == "running" and (peer is None or d.get("peer") == peer) \
                and isinstance(d.get("id"), str) and jobio.rec_alive(d):
            ids.add(d["id"])
    return ids


RECORDS_WINDOW = 300      # state, jobs and box stop read every peer's newest this many records, and every running one


def recent_records(since=None):
    """The job records state, jobs and box stop read: every peer's newest RECORDS_WINDOW, and before those every one
    that reads running (M-8: a running job is never cut off by newer records; each screenshot, shell or pull of any
    CLIENT writes one), and with since, every one written since then. In the order of their ids; a broken record is
    skipped (S-9)."""
    files = sorted(settings.JOBS.glob("*.json"))
    old, recs = len(files) - RECORDS_WINDOW, []
    for i, f in enumerate(files):
        recent = True
        if i < old:                                   # before the window: only a running one, or one written since
            try:
                running = b'"running"' in f.read_bytes()
                recent = since is not None and f.stat().st_mtime >= since
            except OSError:
                continue
            if not (running or recent):
                continue
        d = jobio.read_record(f)
        if d and isinstance(d.get("id"), str) and (recent or d.get("status") == "running"):
            recs.append(d)
    return recs


JOBS_ROWS = 30            # jobs lists this caller's newest jobs, this many at most
LABEL_ROWS = 10           # ... of one label (jobs owner=<label>, lsk-client.sh jobs mine) this many (M-1's cap, M-8)


JOBS_WORDS = ("running", "owner=", "kind=")       # jobs' own words (skill-coverage reads them)
KIND_LIST = re.compile(r"^kind=([a-z-]{1,24}(?:,[a-z-]{1,24}){0,15})$")
PROJECT_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")    # as lsk-ssh-gate's (dispatch.PROJECT)
PROJECT_KINDS = ("gradle", "test")      # the jobs whose words name a project: their second word


def jobs_list(words=()):
    """jobs [running] [owner=<label>] [kind=<kind>[,<kind>...]]: this caller's recent jobs in full, each with its
    session's label (M-8); running: only those that run; owner=<label>: only that label's, the newest LABEL_ROWS;
    kind=: only jobs of those kinds (jobio.JOB_KINDS), chosen before the newest are cut (M-13: results sync asks for
    the builds and tests, which ten screenshots of the same session would push out), each row ending in
    project=<name> (whole, where its words may cut it; - for a job of no project): lsk-client.sh files it by that. Another CLIENT's jobs only as a
    count of those running (S-8), never with a label."""
    usage = "jobs [running] [owner=<label>] [kind=<kind>[,<kind>...]]"
    running, label, kinds = False, None, None
    for w in words:
        m, k = jobio.OWNER_WORD.match(w), KIND_LIST.match(w)
        if w == "running" and not running:
            running = True
        elif m and label is None:
            label = m.group(1)
        elif k and kinds is None:
            kinds = k.group(1).split(",")
            if bad := [x for x in kinds if x not in jobio.JOB_KINDS]:
                raise jobio.Refuse(f"jobs: no job kind {bad[0]} (kinds: {' '.join(jobio.JOB_KINDS)})")
        else:
            raise jobio.Refuse(f"bad word for jobs: {w[:60]} ({usage})")
    rows, others = [], 0
    for d in recent_records():                        # a broken record is skipped and logged once (S-9)
        if not jobio.sees(d.get("peer")):
            others += d.get("status") == "running" and jobio.rec_alive(d)
        else:
            status = str(d.get("status", "?"))
            if status == "running" and not jobio.rec_alive(d):
                status = "died"
            owner = d.get("owner") if isinstance(d.get("owner"), str) else ""
            if (running and status != "running") or (label is not None and owner != label) \
                    or (kinds is not None and jobio.id_kind(d["id"]) not in kinds):
                continue
            cmd = d.get("cmd")
            proj = ""
            if kinds is not None:
                p = cmd[1] if jobio.id_kind(d["id"]) in PROJECT_KINDS and isinstance(cmd, list) and len(cmd) > 1 else "-"
                proj = f"  project={p if isinstance(p, str) and PROJECT_NAME.match(p) else '-'}"
            rows.append(f"{d['id']}  {status:8} {str(d.get('peer', '?')):10} "
                        f"{jobio.words_owned(cmd, owner)}  {jobio.summary_text(d)}{proj}")
    which = " running" * running + (f" of owner={label}" if label is not None else "") \
        + (f" of kind={','.join(kinds)}" if kinds is not None else "")
    jobio.say("\n".join(rows[-(LABEL_ROWS if label is not None else JOBS_ROWS):]) or f"no jobs{which}")
    if others and label is None:
        jobio.say(f"other CLIENTs: {others} job{'s' if others != 1 else ''} running (what they run is theirs to see)")


BOX_KINDS = ("gradle", "test")      # the jobs whose builds run in the box
BOX_OTHER_S = 300                   # M-8: box stop is refused this long after another label's build in it ended


def box_other_owner():
    """M-8: box stop's refusal (a jobio.Refuse) while a build of another label of this CLIENT runs in the box, or one
    ended within BOX_OTHER_S (its daemon and caches are warm for it); None when there is none. From the job records,
    the truth: the box's last use (box.last_use) names one session only."""
    if not settings.OWNER:
        return None
    now, ended = time.time(), None
    for d in recent_records(since=now - BOX_OTHER_S):     # every running one, every one ended since
        if store.kind_of(d["id"]) not in BOX_KINDS:
            continue
        if not (o := jobio.other_label(d.get("owner"), d.get("peer"))):
            continue
        if d.get("status") == "running" and jobio.rec_alive(d):
            start = d.get("start") if isinstance(d.get("start"), (int, float)) else now
            return jobio.owner_refusal("your box was used by", o, f"job {d['id']} running, started "
                                       f"{watch.span(now - start)} ago", "stop", "box stop")
        end = d.get("end")
        if d.get("status") != "running" and isinstance(end, (int, float)) and 0 <= now - end <= BOX_OTHER_S \
                and (ended is None or end > ended[2]):
            ended = (d["id"], o, end)
    if ended:
        return jobio.owner_refusal("your box was used by", ended[1], f"its job {ended[0]} ended {watch.span(now - ended[2])} "
                                   "ago", "stop", "box stop")
    return None


def others_running(avd=None, kinds=None):
    """M-8: the running jobs of this CLIENT's other labels (jobio.other_label), from every record (recent_records):
    those on one AVD (the avd its record names), or of some kinds; none for a caller with no label."""
    return [d for d in recent_records() if d.get("status") == "running" and jobio.other_label(d.get("owner"), d.get("peer"))
            and (avd is None or d.get("avd") == avd) and (kinds is None or store.kind_of(d["id"]) in kinds)
            and jobio.rec_alive(d)]


def in_box(recs):
    """M-8: of these running jobs, those a box stop ends: each holds a Gradle slot (its owner file names the job), and
    its watcher's progress says its build phase (one without a progress file, a watcher that never started: counted),
    so its command runs in the box. One that waits for a slot, or holds one while it waits for local use (its queue
    phase), is not ended by it: its command starts the box again."""
    held = locks.slot_jobs()
    return [d for d in recs if (d.get("peer"), d["id"]) in held
            and (watch.read_progress(d["id"]) or {}).get("phase", "build") == "build"]


def note_any_owner(recs, how):
    """M-8: each job of another label that an any-owner stop or cancel has ended (called once the stop or the signal
    took) gets '<how> by owner=<label> (any-owner)' beside its record (jobio.write_stop_note: never in it, which only
    its own job writes); jobs and state show it with the job, to this CLIENT only."""
    for d in recs:
        jobio.write_stop_note(d["id"], f"{how} by owner={settings.OWNER} ({jobio.ANY_OWNER})")


def proc_args(pid):
    """A process's command line, as words, and its owner's uid; (None, None) when it cannot be read."""
    try:
        raw = Path(f"/proc/{int(pid)}/cmdline").read_bytes()
        return [a.decode(errors="replace") for a in raw.split(b"\0")[:-1]], os.stat(f"/proc/{int(pid)}").st_uid
    except (OSError, ValueError):
        return None, None


def server_started():
    """When the lsk-server that runs now started, as seconds since the epoch: lsk-job's parent when that is lsk-server.py
    (it runs every CLIENT's job), else the process its server.pid names (lsk-server.sh writes it); either one of this
    user's whose command line names lsk-server.py. None when that cannot be told."""
    pids = [os.getppid()]
    try:
        pids.append(int((settings.LSK / "server.pid").read_text().split()[0]))
    except (OSError, ValueError, IndexError):
        pass
    for pid in pids:
        args, uid = proc_args(pid)
        st = jobio.proc_stat(pid)
        if args and uid == os.getuid() and st and any(a.endswith("lsk-server.py") for a in args):
            return jobio.started_at(st[3])
    return None


PYTHON3 = re.compile(r"python3(\.[0-9]{1,2})?")


def proc_env(pid, name):
    """One variable of a process's environment as it started (/proc/<pid>/environ), or None."""
    try:
        for kv in Path(f"/proc/{int(pid)}/environ").read_bytes().split(b"\0"):
            k, sep, v = kv.partition(b"=")
            if sep and k == name.encode():
                return v.decode(errors="replace")
    except (OSError, ValueError):
        pass
    return None


def proc_exe(pid):
    """The name of the program a process runs (/proc/<pid>/exe), or ''."""
    try:
        return os.path.basename(os.readlink(f"/proc/{int(pid)}/exe"))
    except (OSError, ValueError):
        return ""


def lsk_job_at(args):
    """Where lsk-job's path is in a command line: an absolute path named lsk-job in a Lanstoke server folder (it holds
    lsk-server.py and lsk_job/: this checkout's, or the one a test setup ran the version before an update from)."""
    for i, a in enumerate(args or []):
        if a.startswith("/") and os.path.basename(a) == "lsk-job":
            d = os.path.dirname(os.path.realpath(a))
            if os.path.isfile(os.path.join(d, "lsk-server.py")) and os.path.isdir(os.path.join(d, "lsk_job")):
                return i
    return None


def stamp_old_job(d):
    """A running job's record written before S-5 (by the version before an update: a pid, no boot or start time), with
    its stamp, when /proc shows its pid is still that job's lsk-job: this user's, running python3; its command line
    python3 -I <a Lanstoke server folder>/lsk-job (as lsk-server starts it, through lsk-job's first line) with the
    record's job word and project (or AVD) after it; LSK_PEER in its environment the record's peer; the record's id
    ending in that pid; started no later than the record was written (a second for /proc's rounding) and before the
    lsk-server that runs now. Else None: the pid may be another process's, and cancel refuses as before."""
    pid, start, words, jid = d.get("pid"), d.get("start"), d.get("cmd"), d.get("id")
    if not (isinstance(pid, int) and pid > 0 and isinstance(start, (int, float)) and isinstance(jid, str)
            and isinstance(words, list) and len(words) >= 2 and all(isinstance(w, str) for w in words)
            and jid.rsplit("-", 1)[-1] == str(pid)):
        return None
    st = jobio.proc_stat(pid)
    args, uid = proc_args(pid)
    at = lsk_job_at(args)
    if not st or st[0] == "Z" or uid != os.getuid() or at != 2 or args[1] != "-I" or args[3:5] != words[:2] \
            or not PYTHON3.fullmatch(os.path.basename(args[0])) or not PYTHON3.fullmatch(proc_exe(pid)) \
            or proc_env(pid, "LSK_PEER") != d.get("peer") or jobio.proc_stat(pid) != st:
        return None
    t, server = jobio.started_at(st[3]), server_started()
    if t is None or server is None or t > start + 1 or t >= server:
        return None
    return {**d, "boot_id": jobio.boot_id(), "ticks": st[3]}


# ----------------------------------------------------------------- state (M-4)
CURSOR_RE = re.compile(r"^after=([0-9a-f]{8})\.([0-9]{1,15})$")
RECENT_S = 3600           # state lists the caller's jobs that ended this long ago at most,
RECENT_MAX = 10           # this many at most (the newest), and every job of the caller's that runs
DIED_KEEP_S = 86400       # a died job's progress file stays this long, with when the reaper first saw it


class Clock:
    """Now, on both clocks; a wall time on the monotonic one (comparable within this boot only)."""

    def __init__(self):
        self.now, self.wall, self.boot = time.monotonic(), time.time(), jobio.boot_id()

    def mono(self, t):
        return t - (self.wall - self.now)


def state_view(words):
    """state [<job-id>] [after=<cursor>] (M-4): one line per job, AVD and box of the caller; another CLIENT's work as
    counts. A running job: its watcher's state, phase, quiet time and an ETA from the index (store.eta). The last line
    is a cursor: after=<cursor> lists only what changed after it (a job's watcher changed its state, it ended or died;
    an AVD or the box was started or used), for wait and hooks; a job named by its id is listed all the same once it
    no longer runs. A cursor of another boot is taken as none."""
    jid, after = None, None
    for w in words:
        m = CURSOR_RE.match(w)
        if m and after is None:
            after = int(m.group(2)) / 1000 if m.group(1) == jobio.boot_id()[:8] else -1.0
        elif jid is None and not w.startswith("after="):
            jid = w
        else:
            raise jobio.Refuse(f"bad word for state: {w[:60]} (state [<job-id>] [after=<cursor>], the cursor from "
                               "state's last line)")
    if after is not None and after < 0:
        after = None                                                       # another boot's cursor: everything
    clk, others = Clock(), {"job": 0, "AVD": 0, "box": 0}
    recs = [job_for_me(jid)] if jid else recent_records()
    running, ended = [], []
    for d in recs:
        try:
            d["_mtime"] = (settings.JOBS / f"{d['id']}.json").stat().st_mtime      # its last write
        except OSError:
            d["_mtime"] = d.get("start") if isinstance(d.get("start"), (int, float)) else 0
        if not jobio.sees(d.get("peer")):
            others["job"] += d.get("status") == "running" and jobio.rec_alive(d)
            continue
        d["_p"] = watch.read_progress(d["id"]) if d.get("status") == "running" else None
        changed, final, shown = job_when(d, clk, any_age=bool(jid))
        if shown and (after is None or changed > after or (jid and final)):
            (ended if final else running).append((changed, d))
    for _, d in running + sorted(ended, key=lambda e: e[0])[-RECENT_MAX:]:
        jobio.say(job_line(d, clk))
    if not running and not ended and after is None and not jid:
        jobio.say("no job of yours running or ended in the last hour")
    if not jid:
        avd_lines(after, clk, others)
        box_lines(after, clk, others)
    if after is None and not jid and settings.PEER not in ("local", "_system"):
        jobio.say("other CLIENTs: " + ", ".join(f"{n} {k}{'' if n == 1 else 'es' if k == 'box' else 's'} running"
                                                for k, n in others.items()) + " (what they run is theirs to see)")
    cursor = f"{clk.boot[:8]}.{int(clk.now * 1000)}"
    # the cursor alone (state after=<cursor>: what changes after it; the skill teaches it, not each answer), then M-10:
    # this CLIENT's AVD windows, short, one field (whole state only; reserve list says more)
    windows = reserve.state_field() if after is None and not jid else ""
    jobio.say(f"cursor: {cursor}" + (f"; {windows}" if windows else ""))


def job_when(d, clk, any_age=False):
    """(when the job's state last changed on the monotonic clock, whether it is final, whether state lists it): an
    ended job older than RECENT_S or a died one older than DIED_KEEP_S is not listed, unless any_age."""
    start = d.get("start") if isinstance(d.get("start"), (int, float)) else 0
    if d.get("status") != "running":
        end = d.get("end") if isinstance(d.get("end"), (int, float)) else start
        mono_end = d.get("mono_end") if d.get("boot_id") == clk.boot else None
        return (mono_end if isinstance(mono_end, (int, float)) else clk.mono(end)), True, \
            any_age or clk.wall - end <= RECENT_S
    p = d["_p"]
    if not jobio.rec_alive(d):
        # when it died: when the reaper first saw it (its marker, this boot only), else the record's last write. Never
        # now: a death with no marker yet is not news after every later cursor; the reaper's next pass marks it
        died = p.get("died_mono") if p and isinstance(p.get("died_mono"), (int, float)) else clk.mono(d["_mtime"])
        return died, True, any_age or clk.now - died <= DIED_KEEP_S
    if p:
        return p.get("changed_mono", 0), False, True
    mono_start = d.get("mono_start") if d.get("boot_id") == clk.boot else None
    return (mono_start if isinstance(mono_start, (int, float)) else clk.mono(start)), False, True


def job_line(d, clk, head=""):
    """One job's line: running (its watcher's word, its phase, quiet time, an ETA), ended, or died. head: what follows
    its id (M-16: its CLIENT and project, in lsk-server.sh state)."""
    jid, status = d["id"], str(d.get("status", "?"))
    cmd = d.get("cmd")
    # its words, then its session's label (M-8: only the caller's own jobs are listed)
    words = jobio.words_owned(cmd, d.get("owner"))
    start = d.get("start") if isinstance(d.get("start"), (int, float)) else clk.wall
    if status != "running":
        end = d.get("end") if isinstance(d.get("end"), (int, float)) else start
        return (f"job {jid}{head} {status} {watch.span(end - start)}, ended {watch.span(clk.wall - end)} ago: {words}; "
                f"{jobio.summary_text(d, 120)}")
    note = f"{n}; " if (n := jobio.stop_note(d)) else ""      # M-8: an any-owner stop
    if not jobio.rec_alive(d):
        return (f"job {jid}{head} died: {words}; {note}its lsk-job ended without a verdict (killed, or the host restarted); "
                f"lsk-client.sh log {jid}")
    token, text = watch.progress_text(d["_p"], clk.now)
    return (f"job {jid}{head} running, {token}, started {watch.span(clk.wall - start)} ago{eta_text(d, clk.now)}: {words}; "
            f"{note}{text}")


def eta_text(d, now):
    """', about 4m left (usually 6m: median of 5 runs, same words)', from the index; '' without runs like it."""
    cmd = d.get("cmd") if isinstance(d.get("cmd"), list) else []
    kind = store.kind_of(d["id"])
    e = store.eta(kind, " ".join(map(str, cmd))[:1000], str(cmd[1]) if kind in ("gradle", "test") and len(cmd) > 1 else "",
                  str(d.get("peer", "")))
    if not e:
        return ""
    usual, n, basis = e
    p, so_far = d["_p"], 0.0
    if p:
        so_far = sum(v.get("s", 0) for v in (p.get("phases") or {}).values() if isinstance(v, dict) and v.get("watched"))
        so_far += (now - p.get("phase_mono", now)) if p.get("watched") else 0
    left = usual - so_far
    how = f"median of {n} run{'s' if n != 1 else ''}, {basis}"
    return (f", about {watch.span(left)} left (usually {watch.span(usual)}: {how})" if left >= 0
            else f", {watch.span(-left)} past its usual {watch.span(usual)} ({how})")


def avd_lines(after, clk, others, said=None):
    """The caller's AVDs that run, started or used after the cursor (another CLIENT's counted in others); said: a list
    that takes the lines instead of the answer (M-16)."""
    say = said.append if said is not None else jobio.say
    for f in sorted(settings.EMUS.glob("*.json")):
        d = emu.emu_state(f.stem)
        if not d:
            continue
        if not jobio.sees(d.get("peer")):
            others["AVD"] += 1
            continue
        try:
            changed = clk.mono(f.stat().st_mtime)
        except OSError:
            continue
        if after is not None and changed <= after:
            continue
        started = d.get("started") if isinstance(d.get("started"), (int, float)) else None
        if s := emu.boot_stage(d):                     # M-6: while its boot runs, the stage it is in (seconds from its start)
            num = lambda v: isinstance(v, (int, float))
            say(f"avd {d.get('avd', f.stem)} booting as {d.get('serial', '?')} for {d.get('peer')}"
                f"{jobio.owner_field(d.get('owner'))}: stage={s['name']}"
                + (f" t={clk.wall - started:.0f}s" if started else "")
                + (f" refuse-at={s['refuse_at'] - started:.0f}s" if started and num(s.get("refuse_at")) else "")
                + (f" ({clk.wall - s['since']:.0f}s in it)" if num(s.get("since")) else ""))
            continue
        used = d.get("last_used") if isinstance(d.get("last_used"), (int, float)) else clk.wall
        up = f"up {watch.span(clk.wall - d['started'])}, " if isinstance(d.get("started"), (int, float)) else ""
        kept = d.get("kept_until") if isinstance(d.get("kept_until"), (int, float)) else 0
        # M-11: when its idle stop comes (avd keep moves it: kept= the hold left)
        say(f"avd {d.get('avd', f.stem)} running as {d.get('serial', '?')} for {d.get('peer')}"
            f"{jobio.owner_field(d.get('owner'))}: {up}used "
            f"{watch.span(clk.wall - used)} ago, {emu.stops_in(d, clk.wall)}"
            + (f" kept={watch.span(kept - clk.wall)}" if kept > clk.wall else ""))


def box_lines(after, clk, others):
    """The caller's box, started after the cursor (another CLIENT's counted in others); this host's user sees every
    box that runs."""
    mine = None
    for f in sorted(jobio.PIDNS.glob("box-*.json")):
        d = jobio.read_record(f)
        if not d or not jobio.rec_alive(d):
            continue
        if settings.PEER in ("local", "_system"):
            try:
                if after is None or clk.mono(f.stat().st_mtime) > after:
                    jobio.say(f"box: running for {f.stem[4:]}")
            except OSError:
                pass
        elif f.stem[4:] == settings.PEER:
            mine = f
        else:
            others["box"] += 1
    if settings.PEER in ("local", "_system"):
        return
    try:
        changed = clk.mono(mine.stat().st_mtime) if mine else 0.0
    except OSError:
        changed = 0.0
    if after is not None and changed <= after:
        return
    if box.box_alive():
        net = "a network of its own" if box.box_net_mode() == "own" else "this host's network"
        last = box.last_use() or {}             # M-8: the label of the session whose job used it last
        stops = box.box_stops_in(clk.wall)      # M-11: when it idles out, while no build of yours runs in it
        jobio.say(f"box: running, its Gradle daemon warm ({net})"
                  + (f", last used by{jobio.owner_field(last.get('owner'))}" if jobio.owner_field(last.get("owner")) else "")
                  + (f", {stops}" if stops else ""))
    elif after is None:
        jobio.say("box: stopped (the next build starts it: a cold Gradle daemon)")


SERVER_LINES, SERVER_BYTES = 40, 5000    # lsk-server.sh state (M-16): M-1's cap, by construction
SERVER_LINE_MAX = 240                     # bytes of each of its lines (printable, cut at a character's end)
SERVER_ERRORS = 5                         # the newest entries of errors.log it shows
SERVER_ERRORS_READ = 256 * 1024           # ... read from errors.log's last bytes (top reads it every 2 s)
PEER_FILE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$")     # a CLIENT's name, as the gate takes it


def server_view(words):
    """lsk-server.sh state and top, and lsk-server's stop in server.log (M-16): what runs for every CLIENT, as this host's
    own user sees it (settings.SERVER_VIEW, PEER local), with no header: one line per running job (its CLIENT, project,
    label, phase, progress and ETA), AVD (its CLIENT, label, idle time and stops-in) and box, the queue, the AVD
    windows, the jobs that ended in the last hour, the last SERVER_ERRORS errors. Within SERVER_LINES lines and
    SERVER_BYTES bytes by construction: the errors keep their room, the rest is cut with a 'more:' line."""
    if words:
        raise jobio.Refuse("lsk-server.sh state takes no word")
    clk, others = Clock(), {"job": 0, "AVD": 0, "box": 0}
    running, ended = [], []
    for d in recent_records():
        try:
            d["_mtime"] = (settings.JOBS / f"{d['id']}.json").stat().st_mtime
        except OSError:
            d["_mtime"] = d.get("start") if isinstance(d.get("start"), (int, float)) else 0
        d["_p"] = watch.read_progress(d["id"]) if d.get("status") == "running" else None
        changed, final, shown = job_when(d, clk)
        if shown:
            (ended if final else running).append((changed, d))
    lines = [job_line(d, clk, server_head(d)) for _, d in running]
    avd_lines(None, clk, others, lines)
    lines += server_boxes(clk)
    build_text, avd_text = tickets.texts()
    lines += [f"queue gradle {build_text}", f"queue emus {avd_text}"]
    lines += reserve.server_lines()
    lines += [job_line(d, clk, server_head(d)) for _, d in sorted(ended, key=lambda e: e[0])[-RECENT_MAX:]]
    for line in server_fit(lines, server_errors()):
        jobio.say(line)


def server_head(d):
    """' client=<peer> project=<project>' (the project only for a job that names one) for lsk-server.sh state."""
    cmd, peer = d.get("cmd"), d.get("peer")
    p = cmd[1] if jobio.id_kind(d["id"]) in PROJECT_KINDS and isinstance(cmd, list) and len(cmd) > 1 else None
    return (f" client={peer if isinstance(peer, str) and peer else '?'}"
            + (f" project={p}" if isinstance(p, str) and PROJECT_NAME.match(p) else ""))


def server_boxes(clk):
    """A line per running box: its CLIENT, the label of the session whose job used it last, and since when it idles
    (box.last_use and box.note_end, read for that CLIENT)."""
    out, building = [], None
    for f in sorted(jobio.PIDNS.glob("box-*.json")):
        d = jobio.read_record(f)
        peer = f.stem[4:]
        if not d or not jobio.rec_alive(d) or not PEER_FILE.match(peer):
            continue
        u = jobio.read_record(settings.LSK / "boxnet" / f"{peer}.used") or {}
        building = locks.building_peers() if building is None else building
        end = u.get("end") if isinstance(u.get("end"), (int, float)) else None
        out.append(f"box {peer} running" + jobio.owner_field(u.get("owner"))
                   + (", building" if peer in building else f", idle {watch.span(clk.wall - end)}" if end else ""))
    return out


def server_errors():
    """The last SERVER_ERRORS entries lsk-job wrote into errors.log (refusals, failures, crashes), oldest first, each
    with its CLIENT and label: 'error <peer>[ owner=<label>] <MM-DD HH:MM> <KIND> <words> | <message>'."""
    data, _, _ = overview.log_tail(settings.LOGS / "errors.log", SERVER_ERRORS_READ)
    es = [e for e in overview.parse_entries(data) if e[1] in overview.ERRORS_KINDS][-SERVER_ERRORS:]
    return [f"error {e[2]}{jobio.owner_field(e[3])} {overview.error_line(e)}" for e in es]


def server_fit(lines, errors):
    """lines, each at most SERVER_LINE_MAX bytes, then errors, within SERVER_LINES lines and SERVER_BYTES bytes (a
    newline each): the errors' room first; of the rest what fits, then 'more: +<n> lines (...)' for the others."""
    errors = [watch.shown(e, SERVER_LINE_MAX) for e in errors]
    room_n, room_b = SERVER_LINES - len(errors), SERVER_BYTES - sum(len(e.encode()) + 1 for e in errors)
    more = lambda n: f"more: +{n} lines (past {SERVER_LINES} lines or {SERVER_BYTES} bytes)"
    out, used = [], 0
    for i, line in enumerate(lines):
        line, rest = watch.shown(line, SERVER_LINE_MAX), len(lines) - i - 1
        tail_n, tail_b = (1, len(more(rest).encode()) + 1) if rest else (0, 0)
        if len(out) + 1 + tail_n > room_n or used + len(line.encode()) + 1 + tail_b > room_b:
            out.append(more(rest + 1))
            break
        out.append(line)
        used += len(line.encode()) + 1
    return out + errors


def job_for_me(jid):
    if not re.match(r"^[0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+$", jid):
        raise jobio.Refuse("bad job id")
    d = jobio.read_record(settings.JOBS / f"{jid}.json")
    if d is None:
        raise jobio.Refuse("no such job")
    if not jobio.sees(d.get("peer")):
        raise jobio.Refuse("not your job")
    d.setdefault("id", jid)
    d.setdefault("status", "?")
    return d


def prune_records():
    """Keep 14 days of job records and logs; a record goes with its log, its any-owner note (M-8) and its change lines
    (M-3), and a note or change lines whose record is gone (one moved aside as broken) once an hour old."""
    cutoff = time.time() - 14 * 86400
    for f in [*settings.JOBS.glob("*.json"), *settings.JOBS.glob("*.json.broken")]:
        if f.stat().st_mtime < cutoff:
            f.unlink(missing_ok=True)
            (settings.LOGS / f"{f.name.split('.')[0]}.log").unlink(missing_ok=True)
            jobio.stop_note_path(f.name.split('.')[0]).unlink(missing_ok=True)
            changes.path_of(f.name.split('.')[0]).unlink(missing_ok=True)
    for f in [*settings.JOBS.glob("*.stopped_by"), *settings.JOBS.glob("*.changes")]:
        try:
            if not (settings.JOBS / f"{f.stem}.json").exists() and f.stat().st_mtime < time.time() - 3600:
                f.unlink()
        except OSError:
            pass


def reap():
    idle = int(settings.CONF["LSK_EMU_IDLE_MIN"]) * 60
    building = locks.building_peers()
    hms = lambda t: time.strftime('%H:%M:%S', time.localtime(t if isinstance(t, (int, float)) else 0))   # noqa: E731
    emu.note_limits()
    for n in emu.lsk_avd_names():
        d = emu.emu_state(n)                          # an AVD whose process is gone (or another boot's) is cleaned up
        if not d:
            continue
        # M-11: its idle stop, noted for follow owner= idle (the warning in the lead, the time left at its end); avd keep
        # moves it. The first build of its CLIENT in the lead or past the stop holds it, and once that build ended the
        # warning comes and the stop a lead later: one grace an idle period. After it, as before M-11, only a build
        # running at a pass holds the stop: it comes at the first pass with none
        now, base, lead, w = time.time(), emu.base_stop(d), emu.warn_lead(), emu.idle_note(n, d)
        builds, held = d.get("peer") in building, (w or {}).get("held") == "build"
        grace = w.get("grace") if w and emu.num(w.get("grace")) else None
        if grace is None and builds and (now >= base - lead or held):
            emu.note_idle(n, d, base, held="build")
            continue                          # its owner is building/testing right now: the warning waits for its end
        if grace is None and held:
            grace = max(base, now + lead)     # that build ended: the period's one grace, the warning in it
        at = max(base, grace) if grace is not None else base
        if now < at:
            emu.note_idle(n, d, at, grace=grace)
            continue
        if builds:
            emu.note_idle(n, d, at, held="build", grace=grace)
            continue                          # its owner is building/testing right now
        num = lambda k: d.get(k) if isinstance(d.get(k), (int, float)) else 0               # noqa: E731
        # the build that gave the grace, and (held past it) the later one that held the due stop to this pass
        by_build = (f"; a build of its CLIENT held it to {hms(grace - lead)}"
                    + (f", a later one to {hms(now)}" if held else "")) if grace is not None else ""
        try:                                  # a change boot (its job gone) writes its disks: avd uninstall's grace (M-6)
            emu.emu_stop(n, by_reaper=True, by="_system", wait_s=avds.STOP_WAIT_S.get(d.get("change"), 20),
                         why=f"idle for {idle // 60} min "
                         + (f"after avd keep for={d.get('kept_for')} held it to {hms(num('kept_until'))} "
                            if num("kept_until") > num("last_used") else "")
                         + f"(LSK_EMU_IDLE_MIN; last used {hms(num('last_used'))}{by_build})")
        except jobio.Refuse:
            continue                          # it still runs: its state is kept, errors.log said why (once)
        print(f"reaped idle emulator {n} ({d.get('peer')})")
    emu.prune_warnings()
    # a watcher's progress file whose job no longer runs (killed with -9, or a crash past job_end) goes (W-1); such a
    # job's record still reads running, and every reader takes it as died
    # a died job's (its record running, its process gone) stays DIED_KEEP_S with when this pass first saw it, so
    # that state after=<cursor> lists the death once; a died job of this boot with none (killed before its watcher
    # wrote one, or from before watchers) gets one holding only that time
    boot = jobio.boot_id()
    for f in settings.JOBS.glob("*.json"):
        try:
            if time.time() - f.stat().st_mtime > DIED_KEEP_S or watch.progress_path(f.stem).exists():
                continue
        except OSError:
            continue
        d = jobio.read_record(f)
        if d and d.get("status") == "running" and d.get("boot_id") == boot and jobio.stamped(d) and not jobio.rec_alive(d):
            jobio.write_record(watch.progress_path(f.stem), {"id": f.stem, "boot_id": boot, "died_mono": time.monotonic()})
    for f in settings.JOBS.glob("*.progress"):
        d = jobio.read_record(settings.JOBS / f"{f.stem}.json")
        if d and d.get("status") == "running" and jobio.rec_alive(d):
            continue
        p = jobio.read_record(f) if d and d.get("status") == "running" else None
        if p and p.get("boot_id") == jobio.boot_id() and not isinstance(p.get("died_mono"), (int, float)):
            jobio.write_record(f, dict(p, died_mono=time.monotonic()))
        elif not p or p.get("boot_id") != jobio.boot_id() or time.monotonic() - p["died_mono"] > DIED_KEEP_S:
            f.unlink(missing_ok=True)
    prune_records()
    tickets.reap_tickets()             # M-9: a ticket whose job is gone (killed with -9), a crash's tmp file
    reserve.reap()                     # M-10: the files of ended windows (each reader passes them by already)
    # a broken progress file, and the tmp file of a whole write that was cut off (.<name>.<pid>.tmp: a record, a
    # progress file, an AVD's or a namespace's), go after an hour
    old = time.time() - 3600
    for d in (settings.JOBS, settings.EMUS, jobio.PIDNS):
        for f in [*d.glob("*.progress.broken"), *d.glob(".*.*.tmp")]:
            try:
                if f.is_file() and f.stat().st_mtime < old:
                    f.unlink()
            except OSError:
                pass
    # the read model last: what changed in the job records goes into ~/lsk/db/index.db (a failure there is logged,
    # never the reaper's)
    try:
        store.sync()
    except Exception as e:  # noqa: BLE001
        settings.elog("ERROR", f"index: {e!r}", traceback.format_exc())
