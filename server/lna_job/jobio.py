# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""A job's input and output: Refuse, say/out/tee, the job record and log (job_start, job_end), run()."""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from collections import deque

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


def job_start(kind, words):
    global JOB_ID, LOGF
    JOB_ID = new_id(kind)
    (settings.OUT / JOB_ID).mkdir(parents=True, exist_ok=True)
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
            shutil.copy2(settings.LOGS / f"{JOB_ID}.log", settings.OUT / JOB_ID / "job.log")


def tee(data: bytes):
    out(data)
    if LOGF and not LOGF.closed:
        LOGF.write(data.decode(errors="replace"))
        LOGF.flush()


def on_term(signum, frame):
    raise KeyboardInterrupt


signal.signal(signal.SIGTERM, on_term)


def job_log(start=0):
    LOGF.flush()
    with open(settings.LOGS / f"{JOB_ID}.log", "rb") as f:
        f.seek(start)
        return f.read().decode(errors="replace")
