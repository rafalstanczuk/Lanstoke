#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""lsk-server: LAN job server for this host (Lanstoke).

Default transport is SSH: peers log in with a pinned key whose forced
command is ./lsk-ssh-gate, which forwards to this server on 127.0.0.1.
Direct LAN HTTP is opt-in (LSK_BIND=0.0.0.0 in lsk.local.conf).
LSK_SOCKET=<path> in the environment (a test setup, server/tests/local-stack.sh) puts it on a UNIX
socket instead, and on no TCP port: a 0700 folder of this account's, a connection only from this
account (SO_PEERCRED), the token still asked (a box runs as this account too).

Runs ONLY the jobs of ./lsk-job (gradle, test, avd, device, sdk, ...; see
`lsk-job help`). Request words are passed as argv; nothing runs in a shell.
The peer name (workspace, ownership) comes from lsk-ssh-gate, i.e. from the
authorized_keys line; direct HTTP callers get peer "http-<ip>".
A reaper thread runs `lsk-job reap` every minute (idle emulators, old logs).
A heartbeat, ~/lsk/server.beat, is written from the loop that accepts connections every LSK_BEAT_S seconds
(10): lsk-ssh-gate reads it to tell a hung lsk-server (HUNG: its process runs, it does not answer) from a
stopped one (DOWN).

Commands and queries (P-1 in BACKLOG.md):
  * A query (ping, help, status, projects, jobs, log, state, avd list|images|log, sdk list) only reads: its
    output is streamed straight from lsk-job's pipe. A CLIENT that goes away closes that pipe.
  * follow <job-id> [from=<byte>] [fid=<id>] | follow owner=<label> [from=<job-id>:<byte>]... [idle] [fid=<id>] (M-3), served here
    as events is: the change lines a CLIENT's own running job writes (~/lsk/jobs/<id>.changes: its phase, each tenth
    of its tasks or tests, a failed test, a stall, late, its AVD's stage), whole lines only, then its RESULT line
    from its record; owner=: every running job of that label of the CLIENT's, until none runs, then the line
    "no job of owner=<label> runs here now". M-11, with the word idle (a CLIENT that prints them asks): of an AVD that
    label started, once, within the lead before its idle stop, as lsk-job's reaper noted it in
    ~/lsk/emus/warned/<avd>.json, "avd <avd> idle=<n>m stops-in=<n>m (avd keep <avd>)" (no job's line, said only once
    written to the CLIENT); and before the last line, one line of such AVDs still up that this follow did not warn of,
    the one that stops first and how many more: "avd <avd> runs, stops-in=<n>m[, +<k> more] (avd keep <avd>[; state];
    watch mine again before then)". Its first line is "FOLLOWING <job-id>|owner=<label>" (the CLIENT knows
    then that the SERVER took it); then nothing is sent while nothing changes but, each FOLLOW_KEEPALIVE_S, an empty
    line (a link that went silently dies of it within TCP's retries, and its follower with it). At most FOLLOW_MAX
    at once per CLIENT. fid=<id>: the follower's own id (its CLIENT's reader keeps it across its resumes): a follow
    with the fid of one of this CLIENT's followers, of the same, takes that one's place (a resume after a cut the
    SERVER may not have seen end), and only such a follow. A CLIENT whose connection dropped asks again from the
    bytes of each job it has, and gets no line twice. A job's RESULT line is its own, the last of its change file, written
    once its outputs and job.log are in _out/<id>/: so a follower never ends before the job's results are whole.
  * A command (everything else: gradle, test, avd start, device ..., box stop, ...) writes its output
    to its own event file, ~/lsk/events/<stream-id>.log, never to a socket or a pipe: a CLIENT that
    goes away, a dead link or a restart of this server never blocks it. The answer follows that file.
    With the header X-LSK-Stream: 1 (lsk-ssh-gate sets it for a leading word "stream"), the answer
    starts with "STREAM <stream-id>" and ends with "END <stream-id> exit=<n|unknown>"; a CLIENT whose
    connection dropped asks for the rest with the query "events <stream-id> from=<bytes it has>".

  GET  /ping                      -> PONG (no token needed; reveals nothing)
  GET  /status                    -> lsk-job status          (token)
  POST /job   {"job": "...", "args": ["..", ".."]}  -> streamed output (token); X-LSK-Protocol: the CLIENT's
                                    protocol number, which lsk-ssh-gate took off its request and checked (logged)

Auth:  header  "Authorization: Bearer <token>"  (token in ~/lsk/server.token)
Peers: only addresses in LSK_ALLOW (lsk-server.sh: this host's LAN /24 and 127.0.0.1).
Logs:  ~/lsk/logs/server.log  (every request, caller, job, exit code)

Started/stopped by lsk-server.sh. Stdlib only.
"""
import hmac
import ipaddress
import json
import logging
import os
import re
import secrets
import select
import signal
import socket
import stat
import struct
import subprocess
import sys
import threading
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
LSK_JOB = str(HERE / "lsk-job")
# M-16: lsk-job's view of every CLIENT (lsk-server.sh state) is this host's own user's: never in the environment a
# CLIENT's request, the reaper or an update runs with (each is a copy of this one). Only stop_snapshot sets it
SERVER_VIEW_VAR = "LSK_SERVER_VIEW"
os.environ.pop(SERVER_VIEW_VAR, None)
SNAPSHOT_S = 3.0                    # at a stop: how long lsk-job's state may take before the stop goes on without it
LSK_HOME = Path(os.environ.get("LSK_HOME", Path.home() / "lsk"))
TOKEN_FILE = LSK_HOME / "server.token"
LOG_FILE = LSK_HOME / "logs" / "server.log"
EVENTS = LSK_HOME / "events"
BIND = os.environ.get("LSK_BIND", "127.0.0.1")
SOCKET = os.environ.get("LSK_SOCKET", "")     # environment only (a test setup): never lsk.local.conf
PORT = int(os.environ.get("LSK_PORT", "8765"))
ALLOW = [ipaddress.ip_network(n.strip()) for n in
         os.environ.get("LSK_ALLOW", "127.0.0.1/32").split(",") if n.strip()]   # lsk-server.sh sets it
JOBS = {"ping", "status", "help", "projects", "gradle", "test", "avd", "device", "box",
        "jobs", "log", "cancel", "clean", "remove", "sdk", "events", "update", "state", "follow", "errors", "queue",
        "reserve"}
QUERY_JOBS = {"ping", "help", "status", "projects", "jobs", "log", "state", "follow", "errors", "queue"}
WORD = re.compile(r"^[A-Za-z0-9._:=,/@+*#$%-]{1,256}$")
PEER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$")
RESERVED_PEERS = {"local"}      # lsk-job's name for this host's own user, who may stop any AVD (the gate refuses it too)
SID_RE = re.compile(r"^[0-9]{8}-[0-9]{6}-r[0-9a-f]{6}$")
FROM_RE = re.compile(r"^from=[0-9]{1,15}$")
JOB_ID_RE = re.compile(r"^[0-9]{8}-[0-9]{6}-[a-z-]{1,32}-[0-9]{1,10}$")
OWNER_RE = re.compile(r"^owner=_?[A-Za-z0-9][A-Za-z0-9._-]{0,31}$")
FROM_AT_RE = re.compile(r"^from=([0-9]{8}-[0-9]{6}-[a-z-]{1,32}-[0-9]{1,10}):([0-9]{1,15})$")
FID_RE = re.compile(r"^fid=[0-9a-f]{16}$")        # follow: its follower's own id, the last word
MAX_BODY = 16384
# A CLIENT that takes nothing for this long is gone (a dead link): its answer stops, the job does not.
WRITE_TIMEOUT = float(os.environ.get("LSK_WRITE_TIMEOUT", "120"))
EVENTS_KEEP_S = 3 * 86400
JOB_RECORDS = LSK_HOME / "jobs"     # lsk-job's job records (<id>.json) and change lines (<id>.changes)
EMUS = LSK_HOME / "emus"            # lsk-job's running AVDs (<avd>.json) and its notes of an idle stop to come (warned/)
AVD_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")      # an AVD's name, as lsk-job writes its state (WORD)
FOLLOW_MAX = 4                      # followers at once per CLIENT (follow: watch, wait); a fifth is refused
FOLLOW_KINDS = ("gradle", "test", "avd-start", "sdk-install", "instrument", "orchestrate")    # what owner= follows
FOLLOW_NAP_S = 1.0                  # how often a follower reads its jobs' files (no CLIENT polls: this server does)
FOLLOW_SCAN_S = 5.0                 # ... and, for owner=, looks for that label's jobs that started since
FOLLOW_KEEPALIVE_S = float(os.environ.get("LSK_FOLLOW_KEEPALIVE_S", "60"))   # a follower that sent nothing this
                                    # long sends an empty line (the environment only: a test's)
FOLLOW_END_GRACE_S = 30.0           # a job ended this long without its own RESULT line (one the released code ran, or
                                    # one killed as it ended): its RESULT line is made from its record
RESULT_BYTES = 300                  # of a RESULT line's summary that lsk-server makes (its first line, printable)
BEAT_FILE = LSK_HOME / "server.beat"
BEAT_S = float(os.environ.get("LSK_BEAT_S", "10"))    # environment only (a test setup): how often it is written

(LSK_HOME / "logs").mkdir(parents=True, exist_ok=True)
logging.basicConfig(filename=LOG_FILE, level=logging.INFO, encoding="utf-8",
                    format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("lsk")
ERR_FILE = LOG_FILE.parent / "errors.log"


def elog(kind, msg, detail=""):
    """One entry in logs/errors.log (lsk-job and lsk-ssh-gate write there too), so the SERVER's user can
    find every refusal, failure and crash later. Never raises."""
    try:
        if ERR_FILE.exists() and ERR_FILE.stat().st_size > 5 * 2**20:
            os.replace(ERR_FILE, ERR_FILE.with_name("errors.log.1"))
        with open(ERR_FILE, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} lsk-server {kind}: {' | '.join(str(msg).splitlines())}\n"
                    + "".join(f"    {line}\n" for line in str(detail).splitlines()[-60:]))
    except OSError:
        pass


def load_token() -> str:
    if not TOKEN_FILE.exists():
        old = os.umask(0o077)
        try:
            TOKEN_FILE.write_text(secrets.token_urlsafe(32) + "\n")
        finally:
            os.umask(old)
        log.info("generated new token in %s", TOKEN_FILE)
    os.chmod(TOKEN_FILE, 0o600)
    return TOKEN_FILE.read_text().strip()


TOKEN = load_token()


def shown_words(words):
    """A job's words for a log line or a stream's record: an env=NAME=value word keeps its name only (S-8), as
    lsk-job's records do."""
    return [f"env={w[4:].partition('=')[0]}=…" if w.startswith("env=") else w for w in words]


def is_query(words):
    """A job that only reads: streamed straight from lsk-job's pipe, never given an event file."""
    j, a = words[0], words[1:]
    return (j in QUERY_JOBS or (j == "avd" and a[:1] in (["list"], ["images"], ["log"]))
            or (j == "sdk" and a[:1] == ["list"]) or (j == "reserve" and a[:1] == ["list"]))


# ------------------------------------------------------------------ event files of commands
DONE = {}          # stream id -> threading.Event, set by the waiter of a command this server started


def proc_ticks(pid):
    """When the process started, in clock ticks since boot (/proc/<pid>/stat field 22), or None:
    a pid reused by another process later has other ticks."""
    try:
        s = Path(f"/proc/{pid}/stat").read_text()
        return int(s[s.rindex(")") + 2:].split()[19])
    except (OSError, ValueError, IndexError):
        return None


def stream_meta(sid):
    try:
        return json.loads((EVENTS / f"{sid}.json").read_text())
    except (OSError, ValueError):
        return None


def write_meta(sid, meta):
    tmp = EVENTS / f".{sid}.json.tmp"
    tmp.write_text(json.dumps(meta))
    os.replace(tmp, EVENTS / f"{sid}.json")


def stream_running(sid):
    """Whether the command behind a stream still runs. One this server started: its waiter says so.
    One from before a restart of this server: its process, checked by pid and start time."""
    done = DONE.get(sid)
    if done is not None:
        return not done.is_set()
    m = stream_meta(sid)
    if m is None or "end" in m:
        return False
    t = proc_ticks(m.get("pid", 0))
    return t is not None and t == m.get("ticks")


def last_line(path):
    try:
        with open(path, "rb") as f:
            f.seek(max(0, os.path.getsize(path) - 400))
            lines = f.read().decode(errors="replace").strip().splitlines()
            return lines[-1] if lines else ""
    except OSError:
        return ""


def reap_events():
    """Event files of commands that ended more than three days ago."""
    cutoff = time.time() - EVENTS_KEEP_S
    for f in EVENTS.glob("*.json"):
        try:
            if f.stat().st_mtime < cutoff and not stream_running(f.stem):
                f.with_suffix(".log").unlink(missing_ok=True)
                f.unlink(missing_ok=True)
        except OSError:
            pass


FOLLOWERS = {}                      # peer -> its followers now: {"target", "fid", "conn", "replaced"}
FOLLOW_LOCK = threading.Lock()
WARNED = {}                         # M-11: (peer, label, AVD, its start, its idle stop) of each warning said -> that stop
IDLE_RE = re.compile(r"^idle$")     # M-11: follow owner=<label> ... idle: the idle stops of that label's AVDs too
PERIOD = ("started", "last_used", "kept_until")     # an AVD's idle period, as the reaper's note names it


def job_record(jid):
    try:
        d = json.loads((JOB_RECORDS / f"{jid}.json").read_text())
        return d if isinstance(d, dict) else None
    except (OSError, ValueError):
        return None


def boot_id():
    try:
        return Path("/proc/sys/kernel/random/boot_id").read_text().strip()
    except OSError:
        return ""


def job_runs(d):
    """Whether a job record's lsk-job still runs: its record says running, and its process is there (proc_alive). One
    that reads running without its process died (killed, or the host restarted)."""
    return d.get("status") == "running" and proc_alive(d)


def proc_alive(d):
    """Whether the lsk-job a record names is there (as jobio.rec_alive): this boot, the same start ticks, no zombie; a
    record with no boot and ticks (the released code's, before an update): its pid answers."""
    pid = d.get("pid")
    if not isinstance(pid, int) or pid <= 0:
        return False
    if not (isinstance(d.get("ticks"), int) and d.get("boot_id")):
        try:
            os.kill(pid, 0)
            return True
        except OSError:
            return False
    try:
        s = Path(f"/proc/{pid}/stat").read_text()
        f = s[s.rindex(")") + 2:].split()
    except (OSError, ValueError):
        return False
    return d["boot_id"] == boot_id() and f[0] != "Z" and f[19:20] == [str(d["ticks"])]


def job_end_line(jid, d):
    """A followed job's last line when it wrote none (lsk_job.changes.on_end): its RESULT line made from its record
    (the summary's first line, printable, at most RESULT_BYTES), or that it died."""
    if d and d.get("status") not in (None, "running"):
        first = str(d.get("summary") or "").split("\n", 1)[0]
        text = "".join(c if c.isprintable() else " " for c in first).encode()[:RESULT_BYTES].decode(errors="ignore")
        return f"RESULT {jid} {d['status']} {text}".rstrip()
    return (f"job {jid} died: its lsk-job ended without a verdict (killed, or the host restarted); "
            f"lsk-client.sh log {jid}")


def read_json(path):
    try:
        d = json.loads(Path(path).read_text())
        return d if isinstance(d, dict) else None
    except (OSError, ValueError):
        return None


def label_avds(peer, owner):
    """M-11: (name, state) of this peer's running AVDs that this label started (lsk-job's emus/<avd>.json, its process
    there): follow owner=<label> idle tells their idle stops."""
    out = []
    for f in sorted(EMUS.glob("*.json")):
        d = read_json(f) if AVD_RE.match(f.stem) else None
        if d and d.get("peer") == peer and d.get("owner") == owner and proc_alive(d):
            out.append((f.stem, d))
    return out


def num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def idle_note(avd, d):
    """M-11: the reaper's note on a running AVD (state d) for this boot, or None."""
    w = read_json(EMUS / "warned" / f"{avd}.json")
    return w if w and w.get("started") == d.get("started") and w.get("peer") == d.get("peer") else None


def idle_warnings(peer, owner):
    """M-11: the idle stops to come of this label's running AVDs, as lsk-job's reaper noted them (emus/warned/<avd>.json),
    each now within the lead before its stop, still true (that boot runs, unused and unkept since, no build holding it)
    and not said yet by this server: [(its key, its line)], the line 'avd <avd> idle=<n>m stops-in=<n>m (avd keep
    <avd>)' with the minutes as they are now. Marked said here (WARNED); unsay() takes back what could not be sent."""
    out, now = [], time.time()
    for avd, d in label_avds(peer, owner):
        w = idle_note(avd, d)
        if not w or w.get("owner") != owner or w.get("held") or not num(w.get("stop_at")) or not num(w.get("lead_s")) \
                or not num(d.get("last_used")) or not w["stop_at"] - w["lead_s"] <= now < w["stop_at"] \
                or any(w.get(k) != d.get(k) for k in PERIOD):
            continue
        out.append(((peer, owner, avd, d.get("started"), w["stop_at"]),
                    f"avd {avd} idle={max(0, int((now - d['last_used']) // 60))}m "
                    f"stops-in={max(0, int(-(-(w['stop_at'] - now) // 60)))}m (avd keep {avd})"))
    with FOLLOW_LOCK:
        for k in [k for k, at in WARNED.items() if at < now - 3600]:     # a stop long past: its key goes
            del WARNED[k]
        out = [(k, line) for k, line in out if k not in WARNED]
        WARNED.update((k, k[4]) for k, _ in out)
    return out


def runs_lines(peer, owner, warned):
    """M-11: at the end of follow owner=<label> idle, one line of the running AVDs of that label this follow did not
    warn of, whatever their count (watch mine's answer keeps its size): the one that stops first, 'avd <avd> runs,
    stops-in=<n>m[, +<k> more] (avd keep <avd>[; state]; watch mine again before then)', the others counted (state
    names each). Its stop as the reaper's note has it; after a use or a keep since its last pass, its idle limit from
    that use; held by a build before its one grace, a lead from now (the least it gets once that build ended); held
    after it, now (it stops at the reaper's first pass with no build); no limit known yet (a SERVER whose reaper has
    not run): no stops-in. None, no AVD."""
    ups, now = [], time.time()
    limits = read_json(EMUS / "warned" / "_limits") or {}
    for avd, d in label_avds(peer, owner):
        if avd in warned:
            continue
        w, at = idle_note(avd, d), None
        if w and all(w.get(k) == d.get(k) for k in PERIOD) and num(w.get("stop_at")):
            at = (w["stop_at"] if not w.get("held") else now if num(w.get("grace"))
                  else now + w["lead_s"] if num(w.get("lead_s")) else w["stop_at"])
        elif num((w or limits).get("limit_s")) and num(d.get("last_used")):
            kept = d.get("kept_until") if num(d.get("kept_until")) else 0
            at = max(d["last_used"], kept) + (w or limits)["limit_s"]
        ups.append((at is None, at or 0, avd))
    if not ups:
        return []
    _, at, avd = min(ups)
    more = (f", +{len(ups) - 1} more", "; state") if len(ups) > 1 else ("", "")
    return [f"avd {avd} runs, stops-in={max(0, int(-(-(at - now) // 60)))}m{more[0]} (avd keep {avd}{more[1]}; watch "
            "mine again before then)" if at else
            f"avd {avd} runs{more[0]} (avd keep {avd}{more[1]}; watch mine again before its idle stop)"]


def unsay(said):
    """M-11: the warnings idle_warnings() marked said that could not be sent (the CLIENT went): said again later."""
    with FOLLOW_LOCK:
        for k, _ in said:
            WARNED.pop(k, None)


RESULT_AT = re.compile(rb"(?m)^RESULT [^\n]*\n")   # the RESULT line a job writes last into its change file


def whole_lines(path, off):
    """The whole lines of a file from byte off (a line its writer has not ended yet waits for the next read)."""
    try:
        with open(path, "rb") as f:
            f.seek(off)
            data = f.read(1 << 16)
    except OSError:
        return b""
    return data[:data.rfind(b"\n") + 1]


class Handler(BaseHTTPRequestHandler):
    server_version = "lsk-server/1"
    sys_version = ""

    def log_message(self, format, *args):  # noqa: A002 - route http.server noise to our log
        log.info("%s %s", self.client_address[0], format % args)

    def _reply(self, code, text):
        """A whole answer, in one write: a CLIENT that reads the status line and goes never meets a half-sent one. A
        CLIENT that went away before it (a broken pipe, a reset) is no crash: one WARN line."""
        body = (text.rstrip("\n") + "\n").encode()
        try:
            self.send_response(code)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            # http.server's own header buffer (private), which flush_headers() writes: only while it is the list of
            # header lines it has been, end_headers' blank line and the body join it. Else (HTTP/0.9: no headers; an
            # http.server that keeps them otherwise) two writes, as before: a Python upgrade never breaks a reply
            head = getattr(self, "_headers_buffer", None)
            if isinstance(head, list) and head:
                head += [b"\r\n", body]
                self.flush_headers()
            else:
                self.end_headers()
                self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError) as e:
            self.close_connection = True
            log.warning("REPLY %s %s %s: the client went away (%s)", self.client_address[0], self.command, self.path,
                        type(e).__name__)

    def _start_stream(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.connection.settimeout(WRITE_TIMEOUT)

    def _peer_ok(self):
        if self.client_address[0] == "unix":  # UnixServer.verify_request: this account's own process
            return True
        ip = ipaddress.ip_address(self.client_address[0])
        if any(ip in n for n in ALLOW):
            return True
        log.warning("DENY address %s %s", ip, self.path)
        elog("DENY", f"address {ip} not allowed ({self.path})")
        self._reply(403, "REFUSE address not allowed")
        return False

    def _auth_ok(self):
        got = self.headers.get("Authorization", "")
        if got.startswith("Bearer ") and hmac.compare_digest(got[7:].strip(), TOKEN):
            return True
        log.warning("DENY bad token from %s %s", self.client_address[0], self.path)
        elog("DENY", f"bad or missing token from {self.client_address[0]} ({self.path})")
        self._reply(401, "REFUSE bad or missing token")
        return False

    def _who(self):
        """(caller, peer): the peer from lsk-ssh-gate's headers (127.0.0.1 or LSK_SOCKET), else http-<ip>."""
        caller = f"http:{self.client_address[0]}"
        peer = f"http-{self.client_address[0]}"
        via = self.headers.get("X-LSK-Via", "")
        if self.client_address[0] in ("127.0.0.1", "unix") and re.match(r"^ssh:[0-9a-fA-F.:]{1,45}$", via):
            caller = via                      # forwarded by lsk-ssh-gate
            p = self.headers.get("X-LSK-Peer", "")
            if PEER_RE.match(p):
                peer = p
        return f"{peer}@{caller}", peer

    def _protocol(self):
        """' protocol=<n>' for the log: the CLIENT's protocol number, which lsk-ssh-gate took off its request (the word
        v=<n>, ROADMAP Step 2d) and checked; '' when it sent none."""
        n = self.headers.get("X-LSK-Protocol", "")
        return f" protocol={n}" if re.match(r"^[0-9]{1,6}$", n) else ""

    def _run(self, words):
        caller, peer = self._who()
        if words[0] == "events":
            return self._events(words[1:], caller, peer)
        if words[0] == "follow":
            return self._follow_jobs(words[1:], caller, peer)
        env = dict(os.environ, LSK_WHO=caller, LSK_PEER=peer)
        if not is_query(words):
            return self._command(words, caller, peer, env)
        log.info("JOB start %s %s%s", caller, " ".join(shown_words(words)), self._protocol())
        self._start_stream()
        proc = subprocess.Popen([LSK_JOB, *words], stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                env=env, cwd=str(HERE), start_new_session=True)
        assert proc.stdout is not None
        last = ""
        try:
            for line in proc.stdout:          # stream lines as they come
                last = line.decode(errors="replace").strip() or last
                self.wfile.write(line)
                self.wfile.flush()
        except OSError:                       # the CLIENT went away (broken pipe, reset, write timeout)
            log.warning("JOB client %s went away; job keeps running to its own cap", caller)
            # Close the read end: the job's next write gets EPIPE and lsk-job goes on into its log.
            # Left open, the pipe fills (about 64 KB) and the job blocks on it (P-1).
            proc.stdout.close()
        rc = proc.wait()
        self._ended(caller, words, rc, last)

    @staticmethod
    def _ended(caller, words, rc, last):
        log.info("JOB end   %s %s rc=%s last=%r", caller, " ".join(shown_words(words)), rc, last[:200])
        if rc < 0 or rc > 3 and rc != 130:      # lsk-job logs its own exits 1-3 and 130; not a kill or a crash
            elog("JOB", f"{caller} {' '.join(shown_words(words))[:300]}: lsk-job ended with rc={rc} "
                        f"({'killed by signal ' + str(-rc) if rc < 0 else 'unexpected exit'}); last line {last[:200]!r}")

    def _command(self, words, caller, peer, env):
        """Start lsk-job with its own event file as stdout, then follow that file."""
        EVENTS.mkdir(mode=0o700, parents=True, exist_ok=True)
        sid = f"{time.strftime('%Y%m%d-%H%M%S')}-r{secrets.token_hex(3)}"
        head = f"STREAM {sid}\n".encode()
        evf = EVENTS / f"{sid}.log"
        fd = os.open(evf, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_APPEND, 0o600)
        try:
            os.write(fd, head)
            proc = subprocess.Popen([LSK_JOB, *words], stdout=fd, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, env=env, cwd=str(HERE), start_new_session=True)
        except OSError as e:
            evf.unlink(missing_ok=True)
            elog("ERROR", f"{caller} {' '.join(shown_words(words))[:300]}: could not start lsk-job: {e!r}")
            return self._reply(500, f"ERROR lsk-server could not start lsk-job: {e}")
        finally:
            os.close(fd)
        DONE[sid] = threading.Event()
        # env=NAME=value words keep their name only, as lsk-job's job records do (S-8)
        write_meta(sid, {"sid": sid, "peer": peer, "who": caller, "pid": proc.pid,
                         "cmd": shown_words(words),
                         "ticks": proc_ticks(proc.pid), "start": time.time()})
        log.info("JOB start %s %s stream=%s%s", caller, " ".join(shown_words(words)), sid, self._protocol())
        threading.Thread(target=self._wait, args=(sid, proc, caller, words), daemon=True).start()
        self._start_stream()
        self._follow(sid, 0 if self._streams() else len(head), self._streams())

    def _streams(self):
        return self.headers.get("X-LSK-Stream") == "1"

    @classmethod
    def _wait(cls, sid, proc, caller, words):
        rc = proc.wait()
        m = stream_meta(sid) or {}
        m.update(end=time.time(), rc=rc)
        try:
            write_meta(sid, m)
        finally:
            DONE.pop(sid).set()
        cls._ended(caller, words, rc, last_line(EVENTS / f"{sid}.log"))

    def _follow(self, sid, off, end_line):
        """Send the event file from byte off until its command ended and all of it is sent; then, when
        asked, the END line. A CLIENT that goes away stops only this answer."""
        nap = 0.02
        try:
            with open(EVENTS / f"{sid}.log", "rb") as f:
                f.seek(off)
                while True:
                    chunk = f.read(65536)
                    if chunk:
                        self.wfile.write(chunk)
                        self.wfile.flush()
                        nap = 0.02
                    elif stream_running(sid):
                        time.sleep(nap)
                        nap = min(nap * 2, 0.5)
                    else:
                        rest = f.read()          # what it wrote just before it ended
                        if rest:
                            self.wfile.write(rest)
                        break
            if end_line:
                m = stream_meta(sid) or {}
                self.wfile.write(f"END {sid} exit={m.get('rc', 'unknown')}\n".encode())
            self.wfile.flush()
        except OSError as e:                     # broken pipe, reset, or nothing taken for WRITE_TIMEOUT s
            log.warning("STREAM %s: the client went away (%s); the command goes on", sid, type(e).__name__)

    def _events(self, args, caller, peer):
        """events <stream-id> [from=<byte>]: the rest of a command's output, the peer's own streams only."""
        if not 1 <= len(args) <= 2 or not SID_RE.match(args[0]) or (len(args) == 2 and not FROM_RE.match(args[1])):
            return self._reply(400, "REFUSE usage: events <stream-id> [from=<byte>]")
        sid = args[0]
        m = stream_meta(sid)
        evf = EVENTS / f"{sid}.log"
        if m is None or not evf.exists():
            return self._reply(404, f"REFUSE no stream {sid} (event files are kept {EVENTS_KEEP_S // 86400} days)")
        if m.get("peer") != peer:
            log.warning("DENY %s asked for stream %s of %s", caller, sid, m.get("peer"))
            return self._reply(403, f"REFUSE stream {sid} is not yours")
        off = min(int(args[1][5:]), evf.stat().st_size) if len(args) == 2 else 0
        log.info("EVENTS %s %s from=%s", caller, sid, off)
        self._start_stream()
        self._follow(sid, off, True)

    def _follow_jobs(self, args, caller, peer):
        """follow <job-id> [from=<byte>] [fid=<id>] | follow owner=<label> [from=<job-id>:<byte>]... [idle] [fid=<id>]: what changes in the peer's
        own running jobs (M-3 step 2), whole lines of their change files, then each one's RESULT line."""
        usage = ("REFUSE usage: follow <job-id> [from=<byte>] [fid=<id>] | "
                 "follow owner=<label> [from=<job-id>:<byte>]... [idle] [fid=<id>]")
        owner, offs, fid, idle = None, {}, None, False
        if args and FID_RE.match(args[-1]):
            args, fid = args[:-1], args[-1][4:]
        if args and JOB_ID_RE.match(args[0]) and len(args) <= 2 and all(FROM_RE.match(a) for a in args[1:]):
            offs[args[0]] = int(args[1][5:]) if len(args) == 2 else 0
        elif args and OWNER_RE.match(args[0]) and len(args) <= 42 and sum(map(bool, map(IDLE_RE.match, args))) <= 1 \
                and all(FROM_AT_RE.match(a) or IDLE_RE.match(a) for a in args[1:]):
            owner, idle = args[0][6:], any(map(IDLE_RE.match, args))
            offs = {m.group(1): int(m.group(2)) for m in map(FROM_AT_RE.match, args[1:]) if m}
        else:
            return self._reply(400, usage)
        for jid in list(offs):
            d = job_record(jid)
            if owner is not None and (d is None or d.get("peer") != peer):
                del offs[jid]                    # owner=: a job of no record of this CLIENT's is none of its jobs
                if d is not None:
                    log.warning("DENY %s: follow owner=: job %s of %s left out", caller, jid, d.get("peer"))
            elif d is None:
                return self._reply(404, f"REFUSE no such job {jid} (job records are kept 14 days)")
            elif d.get("peer") != peer:
                log.warning("DENY %s asked to follow job %s of %s", caller, jid, d.get("peer"))
                return self._reply(403, f"REFUSE job {jid} is not yours")
        me = {"target": args[0], "fid": fid, "conn": self.connection, "replaced": False}
        with FOLLOW_LOCK:
            mine = FOLLOWERS.setdefault(peer, [])
            # this follower's own resume (its fid): in the place of its connection before the cut, which this SERVER
            # may not have seen end; never another follower's, even of the same
            old = next((f for f in mine if fid is not None and f["fid"] == fid and f["target"] == me["target"]), None)
            if old is not None:
                old["replaced"] = True
                mine[:] = [f for f in mine if f is not old]
            full = len(mine) >= FOLLOW_MAX
            if not full:
                mine.append(me)
        if full:
            log.warning("DENY %s: follow: %s followers already", caller, FOLLOW_MAX)
            return self._reply(429, f"REFUSE follow: this CLIENT has {FOLLOW_MAX} followers already (watch, wait); "
                                    "one ends when its job ends")
        if old is not None:
            try:
                old["conn"].shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        log.info("FOLLOW %s %s%s", caller, " ".join(args),
                 " (a resume: in the place of its follower before, the same fid)" if old is not None else "")
        how = "its jobs ended"
        try:
            self._start_stream()
            self.wfile.write(f"FOLLOWING {args[0]}\n".encode())
            self.wfile.flush()
            if not self._follow_loop(offs, owner, peer, idle):
                how = "the client went away (its connection closed)"
        except OSError as e:                     # broken pipe, reset, or nothing taken for WRITE_TIMEOUT s
            how = f"the client went away ({type(e).__name__})"
        finally:
            if me["replaced"]:
                how = "its resume took its place (the same fid)"
            log.info("FOLLOW end %s %s: %s", caller, " ".join(args), how)
            with FOLLOW_LOCK:
                mine = FOLLOWERS.get(peer, [])
                mine[:] = [f for f in mine if f is not me]
                if not mine:
                    FOLLOWERS.pop(peer, None)

    def _owned(self, peer, owner):
        """The ids of the running jobs of this peer and label that owner= follows (by their progress files: a running
        job's watcher keeps one)."""
        found = []
        for f in JOB_RECORDS.glob("*.progress"):
            jid = f.name[:-len(".progress")]
            if JOB_ID_RE.match(jid) and "-".join(jid.split("-")[2:-1]) in FOLLOW_KINDS:
                d = job_record(jid)
                if d and d.get("peer") == peer and d.get("owner") == owner and job_runs(d):
                    found.append(jid)
        return found

    def _follow_loop(self, offs, owner, peer, idle=False):
        """Send what changes until every job followed ended (True), or the CLIENT's side closed (False). Each pass
        reads a job's record before its lines, and nothing of a job whose record went or is another CLIENT's. idle
        (owner=, M-11): the warnings of that label's AVDs too, and at the end the time left of each one still up."""
        ended, scanned, sent, said_here = set(), 0.0, time.monotonic(), set()
        while True:
            warned = []
            if owner is not None and time.monotonic() - scanned >= FOLLOW_SCAN_S:
                scanned = time.monotonic()
                for jid in self._owned(peer, owner):
                    offs.setdefault(jid, 0)
                if idle:
                    warned = idle_warnings(peer, owner)     # M-11: an AVD of this label about to idle out, once
            out = b""
            for jid in sorted(offs):
                if jid in ended:
                    continue
                d = job_record(jid)
                if d is None or d.get("peer") != peer:   # its record went (moved aside, pruned): nothing of it read
                    ended.add(jid)
                    if d is None:
                        out += (job_end_line(jid, None) + "\n").encode()
                    continue
                alive = proc_alive(d)               # read before its lines: what it wrote before it ended is there
                data = whole_lines(JOB_RECORDS / f"{jid}.changes", offs[jid])
                if m := RESULT_AT.search(data):     # its own RESULT line: the job's end is whole
                    out += data[:m.end()]
                    ended.add(jid)
                    continue
                offs[jid] += len(data)
                out += data
                if len(data) >= 1 << 16:
                    continue
                past = time.time() - (d.get("end") or 0) > FOLLOW_END_GRACE_S
                if not alive or d.get("status") not in (None, "running") and past:   # died; ended, no RESULT line
                    out += (job_end_line(jid, d) + "\n").encode()
                    ended.add(jid)
            out += b"".join(f"{line}\n".encode() for _, line in warned)
            if not out and time.monotonic() - sent >= FOLLOW_KEEPALIVE_S:
                out = b"\n"                         # an empty line: the CLIENT reads past it
            if out:
                try:
                    self.wfile.write(out)
                    self.wfile.flush()
                except OSError:
                    unsay(warned)                 # never sent: the next follower of the label says it
                    raise
                sent = time.monotonic()
                said_here.update(k[2] for k, _ in warned)
            if len(ended) == len(offs) and (owner is None or not self._owned(peer, owner)):
                if owner is not None:            # owner=: its last line (a CLIENT tells it from a cut answer)
                    # M-11: first, how long the AVDs of the label still up run, in one line (one this follow
                    # warned of: none)
                    tail = runs_lines(peer, owner, said_here) if idle else []
                    self.wfile.write("".join(f"{line}\n" for line in tail).encode()
                                     + f"no job of owner={owner} runs here now\n".encode())
                return True
            # nothing to send: wait, and end when the CLIENT's side closed the connection (lsk-ssh-gate ended)
            if select.select([self.connection], [], [], FOLLOW_NAP_S)[0]:
                try:
                    if not self.connection.recv(1, socket.MSG_PEEK):
                        return False
                except OSError:
                    return False
                time.sleep(FOLLOW_NAP_S)         # a byte nobody asked for: keep to the nap

    def do_GET(self):
        if not self._peer_ok():
            return
        if self.path == "/ping":
            return self._reply(200, f"PONG {socket.gethostname()}")
        if self.path == "/status":
            return self._auth_ok() and self._run(["status"])
        self._reply(404, "REFUSE unknown path. GET /ping, GET /status, POST /job")

    def do_POST(self):
        if not self._peer_ok():
            return
        if self.path != "/job":
            return self._reply(404, "REFUSE unknown path")
        if not self._auth_ok():
            return
        try:
            n = int(self.headers.get("Content-Length", "0"))
            if n <= 0 or n > MAX_BODY:
                raise ValueError("body size")
            req = json.loads(self.rfile.read(n))
            job, args = req["job"], req.get("args", [])
            if job not in JOBS or not isinstance(args, list) or len(args) > 60:
                raise ValueError("job")
            words = [job, *args]
            if not all(isinstance(w, str) and WORD.match(w) for w in words):
                raise ValueError("word")
        except Exception as e:  # noqa: BLE001 - any malformed request is a REFUSE
            log.warning("DENY malformed request from %s: %s", self.client_address[0], e)
            elog("DENY", f"malformed request from {self.client_address[0]}: {e!r}")
            return self._reply(400, f"REFUSE malformed request. jobs: {' '.join(sorted(JOBS))}")
        named = self.headers.get("X-LSK-Peer", "")
        if named in RESERVED_PEERS:     # lsk-job's name for this host's own user: only a direct lsk-job run has it
            log.warning("DENY reserved peer name %r from %s", named, self.client_address[0])
            elog("DENY", f"reserved peer name {named!r} from {self.client_address[0]} ({' '.join(words[:2])})")
            return self._reply(403, f"REFUSE '{named}' is this host's own user in Lanstoke, never a name a request "
                                    "may carry")
        self._run(words)


def reaper():
    env = dict(os.environ, LSK_PEER="_system", LSK_WHO="reaper")
    while True:
        time.sleep(60)
        try:
            r = subprocess.run([LSK_JOB, "reap"], env=env, capture_output=True, text=True, timeout=300)
            for line in (r.stdout + r.stderr).splitlines():
                log.info("REAP %s", line)
            reap_events()
        except Exception as e:  # noqa: BLE001
            log.warning("reaper: %s", e)
            elog("ERROR", f"reaper: {e!r}", traceback.format_exc())


def on_signal(sig, _frame):
    """Say in the log why the server stops (a SIGKILL or an out-of-memory kill cannot be logged:
    then the log just ends). SIGHUP (a closed terminal) is logged and ignored, as nohup would."""
    name = signal.Signals(sig).name
    if sig == signal.SIGHUP:
        log.warning("%s received: ignored", name)
        return
    log.warning("stopping on %s", name)
    raise KeyboardInterrupt


def stop_snapshot():
    """At a stop (SIGTERM, lsk-server.sh stop, Ctrl-C in fg): what ran, for every CLIENT, into server.log once (lsk-job
    state as lsk-server.sh state runs it, M-16), so the record says it. At most SNAPSHOT_S: a state that takes longer
    is killed with all it started, and the stop goes on; never raises. A second SIGTERM or Ctrl-C meanwhile is ignored:
    the stop is already under way."""
    for s in (signal.SIGTERM, signal.SIGINT):
        signal.signal(s, signal.SIG_IGN)
    env = dict(os.environ, LSK_PEER="local", LSK_WHO="lsk-server:stop", **{SERVER_VIEW_VAR: "1"})
    try:
        proc = subprocess.Popen([LSK_JOB, "state"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                stdin=subprocess.DEVNULL, env=env, cwd=str(HERE), start_new_session=True)
    except OSError as e:
        log.warning("at stop: state did not start: %s", e)
        return
    try:
        out, _ = proc.communicate(timeout=SNAPSHOT_S)
    except subprocess.TimeoutExpired:
        log.warning("at stop: state took over %.0f s; what ran is not written", SNAPSHOT_S)
        return
    finally:
        try:
            os.killpg(proc.pid, signal.SIGKILL)       # its own session: whatever of it is left
        except OSError:
            pass
        try:
            proc.communicate(timeout=1)
        except (subprocess.TimeoutExpired, ValueError, OSError):
            pass
    lines = out.decode(errors="replace").splitlines()
    log.info("at stop, what ran (lsk-server.sh state, %d line%s):", len(lines), "" if len(lines) == 1 else "s")
    for line in lines:
        log.info("STATE %s", line)


def beat_stamp():
    """This process as a record names one (S-5): pid, this boot, its start time in clock ticks."""
    boot = Path("/proc/sys/kernel/random/boot_id").read_text().strip()
    raw = Path(f"/proc/{os.getpid()}/stat").read_bytes()
    return {"pid": os.getpid(), "boot_id": boot, "ticks": int(raw[raw.rindex(b")") + 2:].split()[19])}


def beat(stamp):
    """Write the heartbeat whole (tmp + rename, mode 0600): this process, and the monotonic clock now (this boot's
    CLOCK_MONOTONIC, which every process reads alike). Never raises: a full disk must not stop the server."""
    tmp = BEAT_FILE.with_name(f".server.beat.{os.getpid()}.tmp")
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump({**stamp, "mono": time.monotonic(), "every_s": BEAT_S}, f)
        os.replace(tmp, BEAT_FILE)
    except OSError as e:
        log.warning("heartbeat: %s", e)


def beat_end(stamp):
    """At a stop: remove the heartbeat, if it is still this process's (a stopped server is DOWN, not HUNG)."""
    try:
        if json.loads(BEAT_FILE.read_text()).get("pid") == stamp["pid"]:
            BEAT_FILE.unlink()
    except (OSError, ValueError, AttributeError):
        pass


class LoggedServer(ThreadingHTTPServer):
    stamp, beat_at = None, 0.0

    def service_actions(self):
        """serve_forever calls this after each request and at least every 0.5 s: the heartbeat comes from the loop
        that accepts connections, so a server that stops accepting stops beating."""
        super().service_actions()
        if self.stamp and time.monotonic() - self.beat_at >= BEAT_S:
            self.beat_at = time.monotonic()
            beat(self.stamp)

    def handle_error(self, request, client_address):
        """A request that crashed its handler thread: logged with its traceback, the server goes on. A CLIENT that went
        away (a broken pipe or a reset, also while its request was read or a stream began) is no crash: one WARN line."""
        e = sys.exc_info()[1]
        if isinstance(e, (BrokenPipeError, ConnectionResetError)):
            log.warning("request from %s: the client went away (%s)", client_address[0], type(e).__name__)
            return
        log.exception("request from %s crashed", client_address)
        elog("ERROR", f"a request from {client_address[0]} crashed its handler", traceback.format_exc())


def peer_uid(sock):
    """The account of the process at the other end of a UNIX socket (Linux SO_PEERCRED: pid, uid, gid)."""
    return struct.unpack("3i", sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i")))[1]


def socket_refusal(path):
    """Why lsk-server may not listen on the UNIX socket <path>, or None. Its folder is a 0700 folder of
    this account's, outside the folders lsk-server knows a box sees (not the SDK's or a JDK's: those come
    from lsk.local.conf, which it does not read); an old socket there is removed only when nothing
    answers on it (another lsk-server's is left alone)."""
    p = Path(path)
    if not p.is_absolute() or len(os.fsencode(path)) > 107:
        return "LSK_SOCKET must be an absolute path of at most 107 bytes"
    if any(part.startswith("lsk-box-") for part in p.parts) or any(
            p.is_relative_to(d) for d in (HERE.parent, LSK_HOME / "ws", LSK_HOME / "box",
                                          Path("/usr"), Path("/etc"), Path("/sys"), Path("/opt"))):
        return f"{path}: inside a folder a box sees (the clone, ws, box, the box's /tmp, /usr, /etc, /sys, /opt)"
    try:
        p.parent.mkdir(mode=0o700, exist_ok=True)
        st = os.lstat(p.parent)
    except OSError as e:
        return f"{p.parent}: {e.strerror}"
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077:
        return f"{p.parent}: not a folder of this account's with mode 0700 (a link, another owner or open to others)"
    try:
        st = os.lstat(p)
    except FileNotFoundError:
        return None
    if not stat.S_ISSOCK(st.st_mode) or st.st_uid != os.getuid():
        return f"{path}: exists and is not an old socket of this account's"
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(2)
    try:
        s.connect(path)
    except ConnectionRefusedError:
        p.unlink()                          # an old socket that nobody serves: lsk-server ended without removing it
        return None
    except OSError as e:
        return f"{path}: {e.strerror}"
    finally:
        s.close()
    return f"{path}: another lsk-server answers there"


class UnixServer(LoggedServer):
    """lsk-server on the UNIX socket LSK_SOCKET, and on no TCP port. Each connection comes from this account
    or is closed unanswered; its caller is "unix" in the logs."""
    address_family = socket.AF_UNIX

    def __init__(self, path, handler):
        self.socket_path, self.inode = path, 0
        super().__init__(path, handler)       # type: ignore[arg-type]  # a path: the address of an AF_UNIX socket

    def server_bind(self):                  # HTTPServer's own looks the address up as a host name
        old = os.umask(0o177)                 # the socket file: 0600 from its first moment
        try:
            self.socket.bind(self.socket_path)
        finally:
            os.umask(old)
        self.inode = os.lstat(self.socket_path).st_ino
        self.server_name, self.server_port = "unix", 0

    def get_request(self):
        conn, _ = self.socket.accept()
        return conn, ("unix", 0)

    def verify_request(self, request, client_address):
        uid = peer_uid(request)
        if uid == os.getuid():
            return True
        log.warning("DENY unix socket connection from uid %s", uid)
        elog("DENY", f"unix socket connection from uid {uid}, not this account's")
        return False

    def server_close(self):
        super().server_close()
        try:                                  # this server's socket only: never one a newer server put there
            if os.lstat(self.socket_path).st_ino == self.inode:
                os.unlink(self.socket_path)
        except OSError:
            pass


def main():
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, on_signal)
    if SOCKET:
        why = ("LSK_SOCKET and a LAN address in LSK_BIND: one or the other"
               if BIND not in ("127.0.0.1", "localhost") else socket_refusal(SOCKET))
        if why:
            log.error("REFUSE %s", why)
            elog("REFUSE", why)
            print(f"lsk-server: REFUSE {why}", file=sys.stderr, flush=True)
            return 2
    EVENTS.mkdir(mode=0o700, parents=True, exist_ok=True)
    threading.Thread(target=reaper, daemon=True).start()
    if SOCKET:
        srv = UnixServer(SOCKET, Handler)
        where = f"unix:{SOCKET}"
    else:
        srv = LoggedServer((BIND, PORT), Handler)
        where = f"{BIND}:{PORT}"
    srv.daemon_threads = True
    srv.stamp = beat_stamp()
    beat(srv.stamp)
    srv.beat_at = time.monotonic()
    log.info("listening on %s allow=%s", where, "this account" if SOCKET else ",".join(map(str, ALLOW)))
    print(f"lsk-server listening on {where}", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()
        beat_end(srv.stamp)
        stop_snapshot()
        log.info("stopped")


if __name__ == "__main__":
    sys.exit(main())
