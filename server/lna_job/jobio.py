# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""A job's input and output: Refuse, say/out/tee, the job record and log (job_start, job_end), run(), APK hashes."""
import errno
import hashlib
import json
import os
import re
import signal
import stat
import subprocess
import sys
import time
from collections import deque
from pathlib import Path

from . import settings


# ----------------------------------------------------------------- helpers
class Refuse(Exception):
    pass


STDOUT_GONE = False


def out(data: bytes):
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


SAID = deque(maxlen=40)        # the last lines this job said: logged with a failure


def say(*a):
    text = " ".join(str(x) for x in a) + "\n"
    SAID.extend(text.rstrip("\n").splitlines())
    out(text.encode())
    if LOGF and not LOGF.closed:
        LOGF.write(text)
        LOGF.flush()


def new_id(kind):
    return f"{time.strftime('%Y%m%d-%H%M%S')}-{kind}-{os.getpid()}"


def run(argv, timeout=60, **kw):
    return subprocess.run(argv, capture_output=True, text=True, timeout=timeout, env=settings.env_base, **kw)


def project_dir(name):
    if not settings.WORD.match(name) or name.startswith("_"):
        raise Refuse("bad project name")
    d = settings.WS / name
    if not (d.is_dir() and (d / "gradlew").is_file()):
        raise Refuse(f"project '{name}' not in your workspace (push it first: lna-client.sh push <dir> {name})")
    return d


def ws_file(rel):
    """A file path inside the peer's workspace (no escape via .. or symlinks)."""
    if not re.match(r"^[A-Za-z0-9._/-]{1,300}$", rel) or ".." in rel.split("/"):
        raise Refuse("bad path")
    p = (settings.WS / rel).resolve()
    if not str(p).startswith(str(settings.WS.resolve()) + "/") or not p.is_file():
        raise Refuse(f"no such file in your workspace: {rel}")
    return p


JOB_ID = None
LOGF = None


# ----------------------------------------------------------------- where the box can plant links (S-1, S-4)
# Code in a peer's box can write its workspace (_out included), its box folder and its /tmp, and put a link at any
# part of a path there; lna-job runs as the SERVER's user and sees the whole host. So lna-job reads and writes there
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
        if e.errno not in (errno.ELOOP, errno.ENOTDIR):  # a link or a file: not lna's folder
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
    tmp = f".lna-{os.getpid()}.tmp"                  # short: a long report name must still fit
    try:
        os.unlink(tmp, dir_fd=dir_fd)
    except FileNotFoundError:
        pass
    return tmp, os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode, dir_fd=dir_fd)


def write_under(top, rel, data, dir_mode=0o755, mode=0o644):
    """Write <top>/<rel> (top: a folder of lna's, or an fd of one; rel's folders may be the box's): text or bytes,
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


def open_under(root, rel):
    """A read fd of root/rel, none of rel's parts followed if it is a link (ELOOP or ENOTDIR then); never blocks
    on a FIFO."""
    parts = Path(rel).parts
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        for name in parts[:-1]:
            nfd = os.open(name, DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = nfd
        return os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    finally:
        os.close(fd)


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
        if e.errno in GONE:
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
    """Move a regular file of a folder of lna's own to _out/<id>/<rel>, following no link there (a copy when the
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


def job_start(kind, words):
    global JOB_ID, LOGF
    JOB_ID = new_id(kind)
    out_fd()                                    # _out/<id>/, following no link (S-4)
    LOGF = open(settings.LOGS / f"{JOB_ID}.log", "w")
    (settings.JOBS / f"{JOB_ID}.json").write_text(json.dumps(
        {"id": JOB_ID, "peer": settings.PEER, "who": settings.WHO, "cmd": words, "pid": os.getpid(),
         "start": time.time(), "status": "running"}))
    return JOB_ID


def job_end(verdict, summary):
    f = settings.JOBS / f"{JOB_ID}.json"
    if f.exists():
        d = json.loads(f.read_text())
        d.update(status=verdict, end=time.time(), summary=summary)
        f.write_text(json.dumps(d))
    try:                                                   # into the job's log as well: log <id> shows the end
        say(f"RESULT {JOB_ID} {verdict} {summary}")
        say(f"detail: results in workspace _out/{JOB_ID}/  (lna-client.sh pull _out/{JOB_ID} <local-dir>)")
    finally:
        if LOGF and not LOGF.closed:
            LOGF.close()
            out_copy(settings.LOGS / f"{JOB_ID}.log", "job.log")


def tee(data: bytes):
    out(data)
    if LOGF and not LOGF.closed:
        LOGF.write(data.decode(errors="replace"))
        LOGF.flush()


def on_term(signum, frame):
    raise KeyboardInterrupt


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


def job_log(start=0):
    LOGF.flush()
    with open(settings.LOGS / f"{JOB_ID}.log", "rb") as f:
        f.seek(start)
        return f.read().decode(errors="replace")
