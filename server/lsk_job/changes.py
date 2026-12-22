# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""What changes in a running job, as lines a CLIENT can follow (M-3 step 2): jobs/<id>.changes, appended by the job
itself, its own lines only: a phase change, each tenth of its Gradle tasks (against the count of its last passing run
with the same words; in a job with tests, each fifth), each fifth of its tests, a failed test, a stall (its watcher's
quiet), late (its runs past 1.5 times their usual time), its AVD's stage, its place in a line (M-9: the first, and
once it is next). At most LINES_MAX for the job's whole life,
and its RESULT line: a follower prints at most 19 lines a job. Always said, the room for them kept from the job's
start: its first FAILED_SAID failed tests (any job's: a Gradle run's unit tests too; later ones: the count on its next
tests line, and in its RESULT), its first stall, late, and (a job with tests) its first phase=test; the rest each
within its kind's BUDGET while room is left. A build of 2,000 tasks that installs an SDK and fails 3 tests says 18:
4 phases, 9 of its tenths, the 3 failures, a stall and late. lsk-server's follow sends the file from a byte on (a cut connection
resumes and gets no line twice), to the job's RESULT line, which the job writes there last (on_end).
Made from the watcher's progress snapshot (watch.Watch.write calls on_progress under its write lock: one writer at a
time) and the job's output (watch.saw calls on_output: the task count). Nothing here ever fails a job."""
import os
import re
import statistics
import threading
import time

from . import settings, jobio, watch

LINES_MAX = 18        # change lines of one job, all kinds: with its RESULT line at most 19 (M-1: 20 at most)
BUDGET = {"phase": 4,   # lines of one job by kind, within LINES_MAX: phases (its first phase=test apart)
          "tenth": 10,  # its Gradle tasks' tenths (a job without tests)
          "fifth": 4,   # its Gradle tasks' fifths, 20 to 80 % (a job with tests)
          "tests": 4,   # its tests' fifths, 20 to 80 % (never a run's end: its RESULT says it)
          "stage": 3,   # its AVD's stages
          "stall": 2,   # its stalls after the first (each new quiet of its watcher's)
          "queue": 2}   # its place in a line (M-9): its first, and once it is next (pos=1)
FAILED_SAID = 3       # failed-test lines of one job, always said
TEST_KINDS = ("test", "instrument", "orchestrate")     # jobs with tests (and any whose progress counts tests)
LATE = 1.5            # late: its runs past this many times their usual time
RUNS = 5          # the usual time: the median of the last this many passing runs like it (store.ETA_RUNS)
SCAN_MAX = 300        # job records read for those runs, newest first (never the index: a job never opens it)
TASK_LINE = b"> Task :"    # a Gradle task's line (--console=plain): one per task, run or up to date
LAST_BYTES = 80         # of the last output line in a stall line (printable, cut at a character)
RESULT_BYTES = 300      # of the summary in the RESULT line (its first line, printable), as lsk-server makes one

LOCK = threading.Lock()
SEEN = {"id": None, "tasks": 0, "head": b""}    # the job's tasks counted; the start of its unended output line
TOLD = {}                             # what was said of this job: its phase, tenths, failures, stalls, stage, counts
RESULT_SAID = {"id": None}            # the job whose RESULT line is written (on_end): one a job


def path_of(jid):
    return settings.JOBS / f"{jid}.changes"


def on_output(chunk):
    """Output of what the job runs (watch.saw): counts the lines that start a Gradle task."""
    with LOCK:
        if SEEN["id"] != jobio.JOB_ID:
            SEEN.update(id=jobio.JOB_ID, tasks=0, head=b"")
        parts = (SEEN["head"] + bytes(chunk)).split(b"\n")
        SEEN["head"] = parts.pop()[:len(TASK_LINE)]
        SEEN["tasks"] += sum(1 for p in parts if p.startswith(TASK_LINE))


def record_fields():
    """What the job's record keeps of it (jobio.job_end): its task count, the total a later run like it is told."""
    with LOCK:
        n = (SEEN["tasks"] + SEEN["head"].startswith(TASK_LINE)) if SEEN["id"] == jobio.JOB_ID else 0
    return {"tasks": n} if n else {}


def usual(kind, words, peer, jid):
    """(the usual seconds of the watched phases of runs like this one, or None; the task count of the newest one, or
    None): the median of the last RUNS passing jobs of this peer and kind with these words (else in this project,
    as state's ETA), read from their records."""
    same, proj, tasks = [], [], None
    try:
        names = sorted((f.name for f in settings.JOBS.glob(f"*-{kind}-*.json")), reverse=True)[:SCAN_MAX]
    except OSError:
        return None, None
    for name in names:
        d = jobio.read_record(settings.JOBS / name)
        if not d or d.get("id") == jid or d.get("peer") != peer or d.get("status") != "pass" \
                or "-".join(name[:-5].split("-")[2:-1]) != kind:
            continue
        run = d.get("run_s")
        if not isinstance(run, (int, float)) or run <= 0:
            continue
        cmd = d.get("cmd") if isinstance(d.get("cmd"), list) else []
        if cmd == words:
            same.append(run)
            if tasks is None and isinstance(d.get("tasks"), int) and d["tasks"] > 0:
                tasks = d["tasks"]
        elif kind in ("gradle", "test") and len(cmd) > 1 and len(words) > 1 and cmd[1] == words[1]:
            proj.append(run)
        if len(same) >= RUNS:
            break
    runs = same or proj[:RUNS]
    return (statistics.median(runs) if runs else None), tasks


def news(snap, rec):
    """The change lines a progress snapshot brings, against what was said (TOLD)."""
    jid, now = snap["id"], snap["mono"]
    s = TOLD
    if s.get("id") != jid:
        s.clear()
        s.update(id=jid, phase="start", tenth=0, tstep=0, ttotal=None, failed=0, fails=0, quiets=0, stalls=0,
                 late=False, stage=None, tested=False, counted=False, said=0, n=dict.fromkeys(BUDGET, 0), hist=None,
                 place=None)
    t = f"t={watch.span(now - rec.get('mono_start', now))}"
    phases = snap.get("phases") or {}
    ran = sum(v.get("s", 0) for v in phases.values() if isinstance(v, dict) and v.get("watched"))
    ran += (now - snap.get("phase_mono", now)) if snap.get("watched") else 0
    n = SEEN["tasks"] if SEEN["id"] == jid else 0
    out = []                              # (line, its kind's budget or None: always said)
    eta, total = s["hist"] or (None, None)
    s["counted"] = s["counted"] or isinstance(snap.get("tests"), dict)
    with_tests = snap.get("kind") in TEST_KINDS or s["counted"] or s["tested"]
    if total:                                    # before a phase line: the tenths of the phase it ends
        tenth = min(10, n * 10 // total)
        step, kind = (min(tenth // 2, 4) * 2, "fifth") if with_tests else (tenth, "tenth")
        if step > s["tenth"]:
            s["tenth"] = step
            out.append((f"job {jid} tasks={n}/~{total} {t}", kind))
    if snap["phase"] != s["phase"] and snap["phase"] not in ("start", "end"):
        s["phase"] = snap["phase"]
        if s["hist"] is None:                   # once, when the job leaves its start
            s["hist"] = usual(snap.get("kind", ""), rec.get("cmd") or [], rec.get("peer"), jid)
        eta, total = s["hist"]
        tasks = f" tasks={n}/~{total}" if total and snap.get("watched") else ""
        left = f" eta~{watch.span(eta - ran)}" if eta and snap.get("watched") and eta > ran else ""
        first_test = snap["phase"] == "test" and not s["tested"]    # once always; a phase entered again: a phase
        s["tested"] = s["tested"] or first_test
        out.append((f"job {jid} phase={snap['phase']} {t}{tasks}{left}", None if first_test else "phase"))
    q = snap.get("queue")                # its place in a line (M-9: watch.queued), as its QUEUED line says it
    if isinstance(q, dict) and all(isinstance(q.get(k), int) and not isinstance(q.get(k), bool) for k in ("pos", "of")) \
            and q.get("kind") in ("gradle", "emus") and (s["place"] is None or (q["pos"] == 1 and s["place"] != 1)):
        s["place"] = q["pos"]
        out.append((f"job {jid} pos={q['pos']}/{q['of']} waits={q['kind']} {t}", "queue"))
    tests = snap.get("tests")            # a test run's counts, where the watcher reads them (M-5)
    if isinstance(tests, dict) and isinstance(tests.get("done"), int):
        done, all_ = tests["done"], tests.get("total")
        # the job's failures so far: failed_all counts the runs before this one (a second module's) and its XML
        failed = max(x for x in (tests.get("failed"), tests.get("failed_all"), 0) if isinstance(x, int))
        of = f"/{all_}" if isinstance(all_, int) and all_ > 0 else ""
        if of and all_ != s["ttotal"]:          # another run (a second module): its fifths from the start
            s["ttotal"], s["tstep"] = all_, 0
        told = False
        if failed > s["failed"]:
            s["failed"] = failed
            if s["fails"] < FAILED_SAID:         # later ones: the count on its next tests line, and its RESULT
                s["fails"] += 1
                told = True
                out.append((f"job {jid} failed={failed} tests={done}{of} {t}", None))
        if not told and of and done < all_ and min(4, done * 5 // all_) > s["tstep"]:    # never a run's end
            s["tstep"] = min(4, done * 5 // all_)
            out.append((f"job {jid} tests={done}{of} failed={failed} {t}", "tests"))
    quiets = snap.get("quiets") if isinstance(snap.get("quiets"), int) else 0
    if quiets > s["quiets"]:
        s["quiets"] = quiets
        if snap.get("state") == "quiet":
            s["stalls"] += 1
            last = watch.shown(str(snap.get("last") or "").strip(), LAST_BYTES).strip()
            out.append((f"job {jid} stalled quiet={watch.span(now - snap.get('moved_mono', now))} phase={snap['phase']}"
                        + (f" last={last}" if last else ""), None if s["stalls"] == 1 else "stall"))
    if eta and not s["late"] and ran > LATE * eta:
        s["late"] = True
        out.append((f"job {jid} late {t} ran={watch.span(ran)} usual~{watch.span(eta)}", None))
    if rec.get("avd"):                   # its AVD's stage, where the AVD's record keeps one (M-6)
        st = (jobio.read_record(settings.EMUS / f"{rec['avd']}.json") or {}).get("stage")
        if isinstance(st, dict) and isinstance(st.get("name"), str) and st["name"] != s["stage"] \
                and isinstance(st.get("since"), (int, float)) and st["since"] >= rec.get("start", 0) - 1:
            s["stage"] = st["name"]
            out.append((f"job {jid} stage={re.sub(r'[^A-Za-z0-9._-]', '', st['name'])[:40]} {t}", "stage"))
    keep = set()
    for i, (_, kind) in enumerate(out):  # the lines always said first: the room was kept for them
        if kind is None and s["said"] < LINES_MAX:
            keep.add(i)
            s["said"] += 1
    # the room kept for what is always said and may still come: its first failed tests (any job: one may count tests
    # only late, a Gradle run's), its first phase=test (a job with tests), its first stall, late
    room = FAILED_SAID - s["fails"] + (with_tests and not s["tested"]) + (s["stalls"] == 0) + (not s["late"])
    for i, (_, kind) in enumerate(out):
        if kind is not None and s["n"][kind] < BUDGET[kind] and s["said"] + room < LINES_MAX:
            keep.add(i)
            s["n"][kind] += 1
            s["said"] += 1
    return [line for i, (line, _) in enumerate(out) if i in keep]


def on_end(verdict, summary):
    """The job's RESULT line, the last of its change file (jobio.job_end, once its outputs and job.log are in
    _out/<id>/): lsk-server's follow sends it and ends there, so a CLIENT that pulls then finds them all. In no
    budget; a job that could not write it (or the released code's) gets one lsk-server makes from its record, once
    its lsk-job is gone."""
    jid = jobio.JOB_ID
    if not jid or RESULT_SAID["id"] == jid:          # once a job: a second end (a late cancel) writes none
        return
    RESULT_SAID["id"] = jid
    first = str(summary or "").split("\n", 1)[0]
    line = f"RESULT {jid} {verdict} {watch.shown(first, RESULT_BYTES)}".rstrip() + "\n"
    try:
        fd = os.open(path_of(jid), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        try:
            os.write(fd, line.encode())
        finally:
            os.close(fd)
    except Exception as e:                            # noqa: BLE001  # never a job's fault, at its very end
        settings.elog("ERROR", f"changes of {jid}: its RESULT line not written ({e!r}); follow makes it from the record")


def on_progress(snap):
    """A progress snapshot the watcher wrote (watch.Watch.write): its change lines go to the job's file, in one write."""
    rec = jobio.JOB_REC
    try:
        if not rec or rec.get("id") != snap.get("id"):
            return
        with LOCK:
            lines = news(snap, rec)
        if lines:
            fd = os.open(path_of(snap["id"]), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            try:
                os.write(fd, "".join(line[:400] + "\n" for line in lines).encode())
            finally:
                os.close(fd)
    except Exception as e:                            # noqa: BLE001
        if not TOLD.get("logged"):            # once: a fault that stays would log every measure
            TOLD["logged"] = True
            settings.elog("ERROR", f"changes of {snap.get('id')}: not written ({e!r}); the job goes on (logged once)")

