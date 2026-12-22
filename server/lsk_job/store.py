# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""The read model (W-2, M-4): ~/lsk/db/index.db, an SQLite index of the job records, made from the files and never
their replacement (the files stay the truth: a damaged, deleted or older index is built again from them). One writer:
the reaper's pass (sync, under the flock 'index'); readers open it read-only (eta). A job never opens it, so a write
to it never blocks a job. Python's own sqlite3; SQL text fixed, values as ? parameters; every per-CLIENT query by
the caller's peer. Logs, answers, locks, emus/ and pushed/ stay files."""
import hashlib
import json
import os
import sqlite3
import stat
import statistics
import time
import urllib.request
from pathlib import Path

from . import settings, host, jobio, locks


DB_DIR = settings.LSK / "db"
DB = DB_DIR / "index.db"
VERSION = 1                     # PRAGMA user_version; a code change of this file builds the index again too
ETA_RUNS = 5                    # an ETA: the median of the last this many passing runs


def code_mark():
    """What the index was built by: this file's md5 (another version of it, an update or its undo: built again)."""
    return hashlib.md5(Path(__file__).read_bytes()).hexdigest()


def refusal():
    """Why the index may not live in DB_DIR, or None: never inside a folder a box sees (the workspaces, the boxes, a
    box's /tmp), and only a 0700 folder of this account's that is no link."""
    d = Path(os.path.abspath(DB_DIR))
    tmp = Path(os.path.abspath(settings.CONF["LSK_BOX_TMP_ROOT"]))
    for top in (settings.LSK / "ws", settings.LSK / "box"):
        if d == top or top in d.parents:
            return f"{d} is inside {top}, which a box sees"
    if any(p.parent == tmp and p.name.startswith("lsk-box-") for p in (d, *d.parents)):
        return f"{d} is inside a box's /tmp ({tmp}/lsk-box-*)"
    try:
        DB_DIR.mkdir(mode=0o700, parents=True, exist_ok=True)
        st = os.lstat(DB_DIR)
    except OSError as e:
        return f"{DB_DIR}: {e.strerror}"
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        return f"{DB_DIR} is not a folder of this account's (a link or another owner)"
    if st.st_mode & 0o077:
        os.chmod(DB_DIR, 0o700)
    return None


def journal_mode():
    """WAL, but DELETE where the home is on eCryptfs (no shared memory for its -shm file there)."""
    return "DELETE" if host.fs_type(os.path.realpath(DB_DIR)) == "ecryptfs" else "WAL"


SCHEMA = (
    "CREATE TABLE meta (k TEXT PRIMARY KEY, v TEXT)",
    "CREATE TABLE src (name TEXT PRIMARY KEY, mtime_ns INTEGER, size INTEGER)",
    "CREATE TABLE jobs (id TEXT PRIMARY KEY, peer TEXT, kind TEXT, project TEXT, words TEXT, status TEXT, "
    "start REAL, end_ REAL, run_s REAL, quiet_max REAL, summary TEXT, phases TEXT, owner TEXT, stopped_by TEXT)",
    "CREATE INDEX jobs_words ON jobs (peer, kind, words, end_)",
    "CREATE INDEX jobs_project ON jobs (peer, kind, project, end_)",
)


def kind_of(jid):
    """The kind in a job id (YYYYMMDD-HHMMSS-<kind>-<pid>): gradle, test, avd-start, ..."""
    return "-".join(jid.split("-")[2:-1])


def row(d):
    """A job record as the index keeps it, or None for a record that names no job."""
    jid = d.get("id")
    if not isinstance(jid, str) or not isinstance(d.get("peer"), str):
        return None
    cmd = d.get("cmd") if isinstance(d.get("cmd"), list) else []
    words = " ".join(map(str, cmd))[:1000]
    kind = kind_of(jid)
    project = str(cmd[1]) if kind in ("gradle", "test") and len(cmd) > 1 else ""
    phases = d.get("phases") if isinstance(d.get("phases"), dict) else {}
    quiet = max((v.get("quiet", 0) for v in phases.values() if isinstance(v, dict) and v.get("watched")), default=None)
    num = lambda v: float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) else None   # noqa: E731
    return (jid, d["peer"], kind, project, words, str(d.get("status", "?")), num(d.get("start")), num(d.get("end")),
            num(d.get("run_s")), num(quiet), str(d.get("summary", ""))[:500], json.dumps(phases)[:4000],
            d["owner"] if isinstance(d.get("owner"), str) else None,          # M-8: its session's label,
            jobio.stop_note(d) or None)                                       # and who ended it with any-owner


BUSY_S = 5                                    # how long a pass waits for a reader's lock on the index


def connect():
    """The index for writing: built (again) when it is missing, damaged, of another version or another code; None when
    its folder is refused. A file that is no database is removed with its -wal and -shm, then made anew. An index that
    is busy (locked) or cannot be opened or written raises sqlite3.OperationalError: that is not damage, never a
    reason to remove it (sync skips that pass)."""
    if why := refusal():
        settings.elog("REFUSE", f"index: {why}")
        return None
    old = os.umask(0o077)
    try:
        for attempt in (1, 2):
            db = None
            try:
                db = sqlite3.connect(DB, timeout=BUSY_S, isolation_level=None)
                db.execute(f"PRAGMA journal_mode={journal_mode()}")
                if db.execute("PRAGMA user_version").fetchone()[0] != VERSION or mark(db) != code_mark():
                    rebuild(db)
                if (r := db.execute("PRAGMA quick_check").fetchone()) != ("ok",):
                    raise sqlite3.DatabaseError(f"quick_check: {r[0] if r else '?'}")
                return db
            except sqlite3.DatabaseError as e:
                if db is not None:
                    db.close()
                if attempt == 2 or isinstance(e, sqlite3.OperationalError):
                    raise
                settings.elog("ERROR", f"index {DB} could not be read ({e}): made anew from the job records")
                for f in files():
                    f.unlink(missing_ok=True)
    finally:
        os.umask(old)


def files():
    """The index and the files SQLite keeps beside it."""
    return DB, DB.with_name(DB.name + "-wal"), DB.with_name(DB.name + "-shm")


def mark(db):
    try:
        r = db.execute("SELECT v FROM meta WHERE k = 'code'").fetchone()
        return r[0] if r else None
    except sqlite3.OperationalError:          # no table meta: an empty or foreign file
        return None


def rebuild(db):
    """Every table again, empty, in one transaction (sync then reads every record)."""
    db.execute("BEGIN IMMEDIATE")
    for (name,) in db.execute("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'").fetchall():
        db.execute('DROP TABLE IF EXISTS "{}"'.format(name.replace('"', '""')))
    for sql in SCHEMA:
        db.execute(sql)
    db.execute("INSERT INTO meta (k, v) VALUES ('code', ?), ('built', ?)", (code_mark(), str(time.time())))
    db.execute(f"PRAGMA user_version={VERSION}")
    db.execute("COMMIT")


def sync():
    """The reaper's pass: what changed in jobs/*.json since the last pass goes into the index, in one transaction (a
    record that is gone, its row too). Skipped while another pass holds the lock, and when the index is busy or cannot
    be written (logged; the next pass tries again). Returns (rows written, removed)."""
    try:
        lock = locks.Lock("index", wait_s=0)
        lock.__enter__()
    except jobio.Refuse:
        return 0, 0
    try:
        db = connect()
        if db is None:
            return 0, 0
        try:
            return sync_into(db)
        finally:
            db.close()
            for f in files():
                try:
                    os.chmod(f, 0o600)
                except OSError:
                    pass
    except sqlite3.OperationalError as e:
        settings.elog("ERROR", f"index {DB} busy or not writable ({e}): this pass skipped, the index kept")
        return 0, 0
    finally:
        lock.__exit__(None, None, None)


def sync_into(db):
    have = dict((n, (m, s)) for n, m, s in db.execute("SELECT name, mtime_ns, size FROM src"))
    now, wrote = {}, []
    for f in settings.JOBS.glob("*.json"):
        try:
            st = f.stat()
        except OSError:
            continue
        try:                                  # M-8: a note beside it (jobio.stop_note) changes its row too
            note_ns = jobio.stop_note_path(f.name[:-5]).stat().st_mtime_ns
        except OSError:
            note_ns = 0
        now[f.name] = (max(st.st_mtime_ns, note_ns), st.st_size)
        if have.get(f.name) != now[f.name]:
            wrote.append(f)
    gone = [n for n in have if n not in now]
    db.execute("BEGIN IMMEDIATE")
    try:
        for f in wrote:
            d = jobio.read_record(f)
            r = row(d) if d else None
            if r:
                db.execute("INSERT OR REPLACE INTO jobs VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", r)
            db.execute("INSERT OR REPLACE INTO src VALUES (?, ?, ?)", (f.name, *now[f.name]))
        for n in gone:
            db.execute("DELETE FROM src WHERE name = ?", (n,))
            db.execute("DELETE FROM jobs WHERE id = ?", (n[:-5],))
        db.execute("COMMIT")
    except BaseException:
        db.execute("ROLLBACK")
        raise
    return len(wrote), len(gone)


def open_ro():
    """The index for reading (mode=ro, query_only), or None: none yet, another version or code (the next pass builds it
    again), or one that cannot be read. A reader never writes, so it never waits for the writer."""
    if not DB.is_file():
        return None
    try:
        # the path quoted: a ?, # or % in a home folder's name can change neither the mode nor the file
        db = sqlite3.connect(f"file:{urllib.request.pathname2url(str(DB))}?mode=ro", uri=True, timeout=2)
        db.execute("PRAGMA query_only=1")
        if db.execute("PRAGMA user_version").fetchone()[0] != VERSION or mark(db) != code_mark():
            db.close()
            return None
        return db
    except sqlite3.Error:
        return None


def eta(kind, words, project, peer):
    """(median seconds of the watched phases, how many runs, what they matched: 'same words' or 'same project') of a
    peer's last ETA_RUNS passing jobs of this kind with these words, else in this project; None without such runs or
    without an index that can be read. The peer is the job's: for a CLIENT always its own (state lists no other's
    jobs), for this host's user the job's owner."""
    old = os.umask(0o077)                     # a reader of a WAL index may make its -shm and -wal files
    db = open_ro()
    if db is None:
        os.umask(old)
        return None
    try:
        for basis, sql, args in (
                ("same words", "SELECT run_s FROM jobs WHERE peer = ? AND kind = ? AND words = ? AND status = 'pass' "
                               "AND run_s > 0 ORDER BY end_ DESC LIMIT ?", (peer, kind, words, ETA_RUNS)),
                ("same project", "SELECT run_s FROM jobs WHERE peer = ? AND kind = ? AND project = ? AND project != '' "
                                 "AND status = 'pass' AND run_s > 0 ORDER BY end_ DESC LIMIT ?",
                 (peer, kind, project, ETA_RUNS))):
            runs = [r[0] for r in db.execute(sql, args)]
            if runs:
                return statistics.median(runs), len(runs), basis
        return None
    except sqlite3.Error:
        return None
    finally:
        db.close()
        os.umask(old)
