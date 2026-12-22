# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Locks and slots: file locks, Gradle slots, the owner's own use (the holders tool, local Gradle)."""
import fcntl
import os
import random
import re
import shutil
import subprocess
import time
from pathlib import Path

from . import settings, emu, host, jobio, overview, tickets


# a lock's name: Lanstoke's own words and checked names (a CLIENT, a project, an AVD) joined by @, never a path
LOCK_NAME = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9._@-]{0,200}$")
# queue=no (L-22) refuses where a job would wait; but another job's look at a free lock (lock_held, a slot's why_not)
# holds it for a moment against a take (never against another look: it is shared), so a lock or slot found held is tried
# again for about a second before the refusal
NO_QUEUE_TRIES, NO_QUEUE_EVERY_S = 5, 0.2
# a lock or slot taken by its own flock: when it fails, tried again for about TAKE_S, with a short jittered pause
# between tries (TAKE_PAUSE_S): another job's look or take holds a free one for a moment, a real holder for its job
TAKE_S, TAKE_PAUSE_S = 1.0, (0.02, 0.1)


def recheck(f):
    """f()'s answer, asked again for about a second while it says busy (truthy): what a queue=no refusal is decided on."""
    for i in range(NO_QUEUE_TRIES):
        why = f()
        if not why or i == NO_QUEUE_TRIES - 1:
            return why
        time.sleep(NO_QUEUE_EVERY_S)


def take(f):
    """Take f's lock as its holder (LOCK_EX); when it fails, tried again for about TAKE_S with short jittered pauses:
    a look (lock_held) or another take holds a free lock for a moment, a holder for its whole job. True when taken."""
    end = time.monotonic() + TAKE_S
    while True:
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except BlockingIOError:
            if time.monotonic() >= end:
                return False
            time.sleep(random.uniform(*TAKE_PAUSE_S))


class Lock:
    """flock-based lock, taken by take() (a lock held for a moment is tried again for about TAKE_S first); wait up to
    `wait_s` seconds, printing QUEUED once. no_queue (a job's queue=no, L-22): a lock held by another job is refused at
    once (after those tries)."""

    def __init__(self, name, wait_s=0, no_queue=False):
        if not LOCK_NAME.match(name):
            raise jobio.Refuse(f"bad lock name: {ascii(name[:80])}")
        self.name, self.wait_s, self.no_queue = name, wait_s, no_queue
        self.owner = settings.LOCKS / f"{name}.owner"
        self.f = open(settings.LOCKS / f"{name}.lock", "a+")

    def __enter__(self):
        t0, told = time.time(), False
        while not take(self.f):
            held_by = holder_text(self.name)
            if self.no_queue:
                raise jobio.Refuse(f"busy (queue=no): {settings.HOST}/{self.name} held by {held_by}")
            if time.time() - t0 >= self.wait_s:
                raise jobio.Refuse(f"busy: {settings.HOST}/{self.name} held by {held_by}")
            if not told:
                jobio.say(f"QUEUED waiting for {settings.HOST}/{self.name} (held by {held_by}), up to {self.wait_s // 60} min")
                told = True
            time.sleep(3)
        self.owner.write_text(f"{settings.PEER} {settings.WHO} {jobio.JOB_ID or '-'} {time.strftime('%H:%M:%S')}"
                              f"{jobio.owner_field(settings.OWNER)}\n")       # M-8: the session's label, at the end
        return self

    def __exit__(self, *a):
        self.owner.unlink(missing_ok=True)
        fcntl.flock(self.f, fcntl.LOCK_UN)
        self.f.close()


def holder(name):
    """(peer, owner line) of lock <name>'s holder; ('', '?') when its owner file is gone."""
    try:
        text = (settings.LOCKS / f"{name}.owner").read_text().strip()
    except OSError:
        return "", "?"
    return text.split(" ", 1)[0], text


def holder_text(name):
    """Who holds lock <name>, as this caller may see it (S-8): its own holder in full (peer, caller, job, since when),
    another CLIENT only as such, Lanstoke's reaper (_system) as Lanstoke's own."""
    peer, text = holder(name)
    if peer == "_system":
        return f"Lanstoke's reaper (since {text.split()[-1]})" if len(text.split()) > 1 else "Lanstoke's reaper"
    return text if not peer or jobio.sees(peer) else jobio.shown_peer(peer)


def lock_held(name):
    """True when a process holds lock <name> now (a .owner file left by a killed job does not count). The look is
    shared (LOCK_SH): only a holder's exclusive lock stops it, so two looks never see each other as a holder; it still
    holds a free lock for a moment against a take, which tries again (TAKE_S)."""
    try:
        f = open(settings.LOCKS / f"{name}.lock", "a+")
    except OSError:
        return False
    try:
        fcntl.flock(f, fcntl.LOCK_SH | fcntl.LOCK_NB)
        fcntl.flock(f, fcntl.LOCK_UN)
        return False
    except BlockingIOError:
        return True
    finally:
        f.close()


def gradle_slots():
    """LSK_MAX_GRADLE lock names: gradle, gradle-2, ... (one Gradle job each)."""
    return ["gradle"] + [f"gradle-{i}" for i in range(2, max(1, int(settings.CONF["LSK_MAX_GRADLE"])) + 1)]


JOB_ID_RE = re.compile(r"^[0-9]{8}-[0-9]{6}-[0-9A-Za-z_-]+$")


def slot_jobs():
    """The jobs that hold a Gradle slot now, as (peer, job id), from each slot's owner file (written once the slot is
    taken, gone when it is let go; one a killed job left names a job that no longer runs): its first word the peer,
    the job id the word of that shape after it (an empty caller word would move it)."""
    out = set()
    for s in gradle_slots():
        try:
            w = (settings.LOCKS / f"{s}.owner").read_text(errors="replace").split()
        except OSError:
            continue
        out.update((w[0], j) for j in w[1:3] if JOB_ID_RE.match(j))
    return out


def building_peers():
    """The peer of every Gradle job running now, one entry per held slot."""
    out = []
    for lf in sorted(settings.LOCKS.glob("gradle*.lock")):
        if lock_held(lf.stem):
            o = settings.LOCKS / f"{lf.stem}.owner"
            out.append((o.read_text().split(" ", 1)[0] if o.exists() else "") or "?")
    return out


# A test whose AVD boots reserves its build's room (L-29): its AVD was admitted with room for that build, which takes a
# Gradle slot only once the AVD has booted and settled (minutes). Meanwhile every other job counts the reservation as a
# running build; a queue=no test's (L-22) as a held Gradle slot too, so its build is never the one left waiting. One
# record per job, kept by its process (pid, this boot, its start time: a killed job's is not counted); it goes once the
# job's build holds a slot, or the job ends.
def reserved_dir():
    return settings.LOCKS / "reserved"


def reserve_build(avd, slot=False, since_ns=None):
    """Reserve the build of this job's test on avd, whose AVD boots now (see above); slot: its Gradle slot too.
    since_ns: when its AVD was admitted (CLOCK_MONOTONIC, as a ticket's name has it, M-9): the builds that came in
    line before go before its build, the later ones after it."""
    d = reserved_dir()
    d.mkdir(mode=0o700, exist_ok=True)
    jobio.write_record(d / f"{os.getpid()}.json", {"avd": avd, "peer": settings.PEER, "slot": bool(slot),
                                                   "since_ns": since_ns or time.monotonic_ns(),
                                                   **jobio.proc_stamp(os.getpid())})


def reserved_since():
    """When this job's reservation was made (its since_ns); 0 for one that says not (before every ticket)."""
    r = jobio.read_record(reserved_dir() / f"{os.getpid()}.json")
    v = r.get("since_ns") if isinstance(r, dict) else None
    return v if isinstance(v, int) and not isinstance(v, bool) else 0


def booked_slots():
    """The Gradle slots queue=no tests of other jobs reserved while their AVDs boot."""
    return [r for r in reserved_builds() if r.get("slot")]


def reserved_builds():
    """The builds other jobs reserved whose process still runs (this job's own is not counted against itself); a
    record whose job ended is removed."""
    d, out = reserved_dir(), []
    for f in (d.glob("*.json") if d.is_dir() else []):
        if f.stem == str(os.getpid()):
            continue
        r = jobio.read_record(f)
        if r and jobio.stamped(r) and jobio.rec_alive(r):
            out.append(r)
        elif r is not None:
            f.unlink(missing_ok=True)
    return out


def has_reservation():
    """True while this job holds a reservation (its test's AVD booted; its build holds no slot yet)."""
    return (reserved_dir() / f"{os.getpid()}.json").is_file()


def unreserve():
    """This job's reservation goes: its build holds a slot now, or the job ends."""
    (reserved_dir() / f"{os.getpid()}.json").unlink(missing_ok=True)


class GradleSlot:
    """One of the LSK_MAX_GRADLE Gradle slots. A slot beside a running build is taken only while
    LSK_GRADLE_MIN_MB is available, and beside a running AVD (other than own_avd, a test's own) only while the CPUs
    leave room (overview.cpu_room). In line (M-9): the job's ticket is written as it comes (after its project's lock),
    and only the oldest live ticket takes a free slot (a slot free with no room for it is still a wait, in order);
    QUEUED says its place, again only when it moves; refused after wait_s. no_queue (queue=no): never in line, refused
    at once (after about a second: NO_QUEUE_TRIES), also when jobs wait in line. A test whose AVD booted with its
    build's room reserved (L-29) stands in no line: its room is counted already, and a job in line could wait on it;
    it tries as often as the line's first, and goes after the builds in line before its AVD's admission."""

    def __init__(self, wait_s, own_avd=None, no_queue=False):
        self.wait_s, self.own_avd, self.no_queue, self.f, self.name = wait_s, own_avd, no_queue, None, None
        self.in_line = False

    def why_not(self, mine=None):
        """Why this build would wait for a slot now ('' when one is free for it), taking none. mine: the slot this build
        has just taken, not counted (the room is then checked for it beside the others)."""
        slots = gradle_slots()
        held, booked = [s for s in slots if s != mine and lock_held(s)], booked_slots()
        if len(held) + len(booked) >= len(slots):
            return "held by " + ", ".join([holder_text(s) for s in held] + [
                f"{jobio.shown_peer(r.get('peer'))} (reserved for a queue=no test whose AVD boots)" for r in booked])
        need, avail = int(settings.CONF["LSK_GRADLE_MIN_MB"]), host.mem_avail_mb()
        if (held or booked) and avail < need:
            return (f"{len(held) + len(booked)} build(s) running{' or reserved' if booked else ''} and {avail} MB "
                    f"available; a build beside them needs {need} MB")
        if has_reservation():       # its room was counted when its AVD was admitted, and kept since: never checked
            # again on a load its own boot raised; it goes after the builds that were in line before that admission
            # (M-9: the first of them had its room counted there too), before those that came later
            n = tickets.before("gradle", reserved_since())
            return f"held for the line: {n} job(s) waiting before it" if n else ""
        if not self.in_line and (n := tickets.others("gradle")):        # M-9: a free slot is the line's first
            return f"held for the line: {n} job(s) waiting before it"
        return overview.cpu_room("build", self.own_avd)

    def _take(self):
        """Take a free slot (self.f, self.name); else return why not. Taking is the check: each slot's own flock, no
        look first (a look would hold a free slot for a moment against another build's take). Rounds: why_not(), then
        each slot tried; the slot taken, why_not(mine=) again, since a build that took one meanwhile runs beside this one
        (its memory and CPUs count), and the slot is let go when that says no. When every slot failed, another round
        after a short jittered pause, for about TAKE_S: a look or a take holds a slot for a moment, a build for its run."""
        end = time.monotonic() + TAKE_S
        while True:
            if why := self.why_not():
                return why
            for s in gradle_slots():
                f = open(settings.LOCKS / f"{s}.lock", "a+")
                try:
                    fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    f.close()
                    continue
                if why := self.why_not(mine=s):
                    fcntl.flock(f, fcntl.LOCK_UN)
                    f.close()
                    return why
                self.f, self.name = f, s
                return ""
            if time.monotonic() >= end:
                return "held by another job that just started"
            time.sleep(random.uniform(*TAKE_PAUSE_S))

    def __enter__(self):
        eta = tickets.note_eta()                   # its usual time, for the jobs behind it and queue, in line or not
        if self.no_queue or has_reservation() or not jobio.JOB_ID:
            return self.alone()
        line = tickets.Line("gradle", self.wait_s)
        self.in_line = True
        try:
            line.join(eta)
            while True:
                pos, why = line.place(), None
                if pos == 1 and not (why := self._take()):          # its turn: the first in line
                    break
                line.wait(pos, why)
        finally:
            line.leave()                           # it starts, or gives up (refused, cancelled): its ticket goes
            self.in_line = False
        return self.own()

    def alone(self):
        """Wait for a slot standing in no line: queue=no (refused), a test's reserved build (as often as the line's
        first tries)."""
        t0, told, tries = time.time(), False, 0
        while why := self._take():
            if self.no_queue:
                tries += 1
                if tries < NO_QUEUE_TRIES:
                    time.sleep(NO_QUEUE_EVERY_S)
                    continue
                raise jobio.Refuse(f"busy (queue=no): {settings.HOST}/gradle {why}")
            if time.time() - t0 >= self.wait_s:
                raise jobio.Refuse(f"busy: {settings.HOST}/gradle {why}")
            if not told:
                jobio.say(f"QUEUED waiting for {settings.HOST}/gradle ({why}), up to {self.wait_s // 60} min")
                told = True
            time.sleep(tickets.POLL_S)
        return self.own()

    def own(self):
        """The slot taken: its owner file, and this job's reservation goes."""
        (settings.LOCKS / f"{self.name}.owner").write_text(f"{settings.PEER} {settings.WHO} {jobio.JOB_ID or '-'} {time.strftime('%H:%M:%S')}"
                                                           f"{jobio.owner_field(settings.OWNER)}\n")
        unreserve()                                # the slot counts this build now (builds_running)
        return self

    def __exit__(self, *a):
        (settings.LOCKS / f"{self.name}.owner").unlink(missing_ok=True)
        fcntl.flock(self.f, fcntl.LOCK_UN)
        self.f.close()


# Local use: what this host's own user and Claude sessions run outside Lanstoke. The holders tool
# (`hold who <res>`) reports a live holder, or a running emulator / gradlew chain it discovers.
# It sees Lanstoke's own emulators and builds too, so it is asked only where Lanstoke has none of its own:
# for an AVD Lanstoke does not run, and for Gradle while Lanstoke holds its host-wide gradle lock.
HOLD_ENV_DROP = ("CLAUDE_CODE_SESSION_ID", "HOLD_SESSION_ID", "CLAUDE_PID", "HOLD_PID", "HOLDERS_DIR")


def hold_tool():
    """The holders tool, or None: the owner set LSK_HOLD=off, or this host has none (then not checked)."""
    p = settings.CONF["LSK_HOLD"]
    return None if p == "off" or not os.access(p, os.X_OK) else p


def local_user(res):
    """'' when <res> (avd:<name> | gradle) is free here or not checked; else one short printable line: in full for this
    host's own callers (its user, Lanstoke's reaper), only its kind for a CLIENT (S-8): the SERVER user's projects,
    Claude sessions and what a hold is for are not a CLIENT's to read."""
    detail = local_use(res)
    if not detail or settings.PEER in ("local", "_system"):
        return detail
    return local_kind(detail)


def local_kind(detail):
    """What kind of local use a local_use line names, as a CLIENT reads it."""
    if detail.startswith("emulator"):
        return "an emulator of this host's user"
    if detail.startswith("gradle chain"):
        return "a Gradle build of this host's user"
    return "a hold of this host's user" + (" (a Claude session)" if "Claude session " in detail else "")


def local_use(res):
    """local_user's line in full: what holds <res> here, with its Claude session and project; '' when free."""
    tool = hold_tool()
    if not tool:
        return ""
    # a server started from a Claude session must not hide that session's own use
    env = {k: v for k, v in settings.env_base.items() if k not in HOLD_ENV_DROP}
    for t in ("jq", "pgrep"):                 # without them hold quietly reports nothing
        if not shutil.which(t, path=env["PATH"]):
            raise jobio.Refuse(f"cannot check local use of {res} on {settings.HOST}: {t} is missing")
    try:
        r = subprocess.run([tool, "who", res], capture_output=True, text=True, timeout=30, env=env,
                           stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError) as e:
        raise jobio.Refuse(f"cannot check local use of {res} on {settings.HOST}: {type(e).__name__}")
    if r.returncode != 0:
        raise jobio.Refuse(f"cannot check local use of {res} on {settings.HOST}: holders tool exit {r.returncode}")
    line = (r.stdout.strip().splitlines() or [""])[0]
    if not line:
        return ""
    f = line.split("|") + [""] * 5           # resource|session|pid|cwd|what-or-purpose[|since]
    m = LSK_CHAIN.match(f[4])
    found = HOLD_FOUND.match(f[4])
    if found and jobio.lanstoke_pidns(found.group(1)):
        # hold who names only its first match: a process in a PID namespace Lanstoke recorded for a box or an AVD (S-6),
        # which a box may have named like Gradle or an emulator. One of this host's own may be behind it: looked for here
        if res == "gradle":
            return local_gradle_chain()
        pid = emu.avd_emulator_pid(res[4:]) if res.startswith("avd:") else ""
        return f"emulator pid {pid} (found in /proc; no Claude session known)" if pid else ""
    if res == "gradle" and m and lsk_own(m.group(1)):
        # hold who names only its first match: here another Lanstoke build. A local build may be behind it.
        return local_gradle_chain()
    sess = "no Claude session" if f[1] in ("", "unknown") else f"Claude session {f[1][:8]}"
    text = f"{f[4] or 'held'} ({sess}, project {Path(f[3]).name or '?'})"
    return "".join(c for c in text if c.isprintable())[:160]


LSK_CHAIN = re.compile(r"^gradle chain pid [0-9]+ in (/.*)$")    # a running Gradle wrapper, as hold reports it
HOLD_FOUND = re.compile(r"^(?:gradle chain|emulator qemu) pid ([0-9]{1,10})\b")   # a process hold found by its name


def lsk_own(path):
    """True for a dir in Lanstoke's workspaces (where Lanstoke's own builds run, in the box or not)."""
    ws = os.path.realpath(settings.LSK / "ws")
    return path == ws or path.startswith(ws + "/")


def local_gradle_chain():
    """A running Gradle wrapper outside Lanstoke's workspaces (local use) as one line, or ''. Looks for the
    holders tool's pattern; a wrapper whose working dir cannot be read counts as local. One in a PID namespace Lanstoke
    recorded for a box is Lanstoke's, wherever its working dir (S-6): a box can name a process like Gradle."""
    try:
        r = subprocess.run(["pgrep", "-f", "org[.]gradle[.]appname=gradle[w]"], capture_output=True, text=True,
                           timeout=30, env=settings.env_base, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError) as e:
        raise jobio.Refuse(f"cannot check local use of gradle on {settings.HOST}: pgrep {type(e).__name__}")
    for pid in r.stdout.split():
        if jobio.lanstoke_pidns(pid):
            continue
        try:
            cwd = os.readlink(f"/proc/{pid}/cwd")
        except (FileNotFoundError, ProcessLookupError):
            continue                          # ended meanwhile
        except OSError:
            cwd = "?"
        if not lsk_own(cwd):
            return "".join(c for c in f"gradle chain pid {pid} in {cwd} (no Claude session known)" if c.isprintable())[:160]
    return ""


def wait_local(res, wait_s, no_queue=False):
    """Wait while <res> is in local use (one QUEUED line), up to wait_s; then refuse. no_queue (queue=no): at once."""
    t0, told = time.time(), False
    while who := local_user(res):
        if no_queue:
            raise jobio.Refuse(f"busy (queue=no): {settings.HOST}/{res} in local use: {who}")
        if time.time() - t0 >= wait_s:
            raise jobio.Refuse(f"busy: {settings.HOST}/{res} in local use: {who}")
        if not told:
            jobio.say(f"QUEUED waiting for {settings.HOST}/{res} (in local use: {who}), up to {wait_s // 60} min")
            told = True
        time.sleep(10)
