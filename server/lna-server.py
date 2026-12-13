#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""lna-server: LAN job server for this host (LocalNetworkAndroidAgents).

Default transport is SSH: peers log in with a pinned key whose forced
command is ./lna-ssh-gate, which forwards to this server on 127.0.0.1.
Direct LAN HTTP is opt-in (LNA_BIND=0.0.0.0 in lna.local.conf).

Runs ONLY the jobs of ./lna-job (gradle, test, avd, device, sdk, ...; see
`lna-job help`). Request words are passed as argv; nothing runs in a shell.
The peer name (workspace, ownership) comes from lna-ssh-gate, i.e. from the
authorized_keys line; direct HTTP callers get peer "http-<ip>".
A reaper thread runs `lna-job reap` every minute (idle emulators, old logs).

Commands and queries (P-1 in BACKLOG.md):
  * A query (ping, help, status, projects, jobs, log, avd list|images|log, sdk list) only reads: its
    output is streamed straight from lna-job's pipe. A CLIENT that goes away closes that pipe.
  * A command (everything else: gradle, test, avd start, device ..., box stop, ...) writes its output
    to its own event file, ~/lna/events/<stream-id>.log, never to a socket or a pipe: a CLIENT that
    goes away, a dead link or a restart of this server never blocks it. The answer follows that file.
    With the header X-LNA-Stream: 1 (lna-ssh-gate sets it for a leading word "stream"), the answer
    starts with "STREAM <stream-id>" and ends with "END <stream-id> exit=<n|unknown>"; a CLIENT whose
    connection dropped asks for the rest with the query "events <stream-id> from=<bytes it has>".

  GET  /ping                      -> PONG (no token needed; reveals nothing)
  GET  /status                    -> lna-job status          (token)
  POST /job   {"job": "...", "args": ["..", ".."]}  -> streamed output (token)

Auth:  header  "Authorization: Bearer <token>"  (token in ~/lna/server.token)
Peers: only addresses in LNA_ALLOW (lna-server.sh: this host's LAN /24 and 127.0.0.1).
Logs:  ~/lna/logs/server.log  (every request, caller, job, exit code)

Started/stopped by lna-server.sh. Stdlib only.
"""
import hmac
import ipaddress
import json
import logging
import os
import re
import secrets
import signal
import socket
import subprocess
import sys
import threading
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
LNA_JOB = str(HERE / "lna-job")
LNA_HOME = Path(os.environ.get("LNA_HOME", Path.home() / "lna"))
TOKEN_FILE = LNA_HOME / "server.token"
LOG_FILE = LNA_HOME / "logs" / "server.log"
EVENTS = LNA_HOME / "events"
BIND = os.environ.get("LNA_BIND", "127.0.0.1")
PORT = int(os.environ.get("LNA_PORT", "8765"))
ALLOW = [ipaddress.ip_network(n.strip()) for n in
         os.environ.get("LNA_ALLOW", "127.0.0.1/32").split(",") if n.strip()]   # lna-server.sh sets it
JOBS = {"ping", "status", "help", "projects", "gradle", "test", "avd", "device", "box",
        "jobs", "log", "cancel", "clean", "remove", "sdk", "events", "update"}
QUERY_JOBS = {"ping", "help", "status", "projects", "jobs", "log"}
WORD = re.compile(r"^[A-Za-z0-9._:=,/@+*#$%-]{1,256}$")
PEER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$")
SID_RE = re.compile(r"^[0-9]{8}-[0-9]{6}-r[0-9a-f]{6}$")
FROM_RE = re.compile(r"^from=[0-9]{1,15}$")
MAX_BODY = 16384
# A CLIENT that takes nothing for this long is gone (a dead link): its answer stops, the job does not.
WRITE_TIMEOUT = float(os.environ.get("LNA_WRITE_TIMEOUT", "120"))
EVENTS_KEEP_S = 3 * 86400

(LNA_HOME / "logs").mkdir(parents=True, exist_ok=True)
logging.basicConfig(filename=LOG_FILE, level=logging.INFO,
                    format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("lna")
ERR_FILE = LOG_FILE.parent / "errors.log"


def elog(kind, msg, detail=""):
    """One entry in logs/errors.log (lna-job and lna-ssh-gate write there too), so the SERVER's user can
    find every refusal, failure and crash later. Never raises."""
    try:
        if ERR_FILE.exists() and ERR_FILE.stat().st_size > 5 * 2**20:
            os.replace(ERR_FILE, ERR_FILE.with_name("errors.log.1"))
        with open(ERR_FILE, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} lna-server {kind}: {' | '.join(str(msg).splitlines())}\n"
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


def is_query(words):
    """A job that only reads: streamed straight from lna-job's pipe, never given an event file."""
    j, a = words[0], words[1:]
    return (j in QUERY_JOBS or (j == "avd" and a[:1] in (["list"], ["images"], ["log"]))
            or (j == "sdk" and a[:1] == ["list"]))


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


class Handler(BaseHTTPRequestHandler):
    server_version = "lna-server/1"
    sys_version = ""

    def log_message(self, format, *args):  # noqa: A002 - route http.server noise to our log
        log.info("%s %s", self.client_address[0], format % args)

    def _reply(self, code, text):
        body = (text.rstrip("\n") + "\n").encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _start_stream(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.connection.settimeout(WRITE_TIMEOUT)

    def _peer_ok(self):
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
        """(caller, peer): the peer from lna-ssh-gate's headers (127.0.0.1 only), else http-<ip>."""
        caller = f"http:{self.client_address[0]}"
        peer = f"http-{self.client_address[0]}"
        via = self.headers.get("X-LNA-Via", "")
        if self.client_address[0] == "127.0.0.1" and re.match(r"^ssh:[0-9a-fA-F.:]{1,45}$", via):
            caller = via                      # forwarded by lna-ssh-gate
            p = self.headers.get("X-LNA-Peer", "")
            if PEER_RE.match(p):
                peer = p
        return f"{peer}@{caller}", peer

    def _run(self, words):
        caller, peer = self._who()
        if words[0] == "events":
            return self._events(words[1:], caller, peer)
        env = dict(os.environ, LNA_WHO=caller, LNA_PEER=peer)
        if not is_query(words):
            return self._command(words, caller, peer, env)
        log.info("JOB start %s %s", caller, " ".join(words))
        self._start_stream()
        proc = subprocess.Popen([LNA_JOB, *words], stdout=subprocess.PIPE,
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
            # Close the read end: the job's next write gets EPIPE and lna-job goes on into its log.
            # Left open, the pipe fills (about 64 KB) and the job blocks on it (P-1).
            proc.stdout.close()
        rc = proc.wait()
        self._ended(caller, words, rc, last)

    @staticmethod
    def _ended(caller, words, rc, last):
        log.info("JOB end   %s %s rc=%s last=%r", caller, " ".join(words), rc, last[:200])
        if rc < 0 or rc > 3 and rc != 130:      # lna-job logs its own exits 1-3 and 130; not a kill or a crash
            elog("JOB", f"{caller} {' '.join(words)[:300]}: lna-job ended with rc={rc} "
                        f"({'killed by signal ' + str(-rc) if rc < 0 else 'unexpected exit'}); last line {last[:200]!r}")

    def _command(self, words, caller, peer, env):
        """Start lna-job with its own event file as stdout, then follow that file."""
        EVENTS.mkdir(mode=0o700, parents=True, exist_ok=True)
        sid = f"{time.strftime('%Y%m%d-%H%M%S')}-r{secrets.token_hex(3)}"
        head = f"STREAM {sid}\n".encode()
        evf = EVENTS / f"{sid}.log"
        fd = os.open(evf, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_APPEND, 0o600)
        try:
            os.write(fd, head)
            proc = subprocess.Popen([LNA_JOB, *words], stdout=fd, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, env=env, cwd=str(HERE), start_new_session=True)
        except OSError as e:
            evf.unlink(missing_ok=True)
            elog("ERROR", f"{caller} {' '.join(words)[:300]}: could not start lna-job: {e!r}")
            return self._reply(500, f"ERROR lna-server could not start lna-job: {e}")
        finally:
            os.close(fd)
        DONE[sid] = threading.Event()
        write_meta(sid, {"sid": sid, "peer": peer, "who": caller, "cmd": words, "pid": proc.pid,
                         "ticks": proc_ticks(proc.pid), "start": time.time()})
        log.info("JOB start %s %s stream=%s", caller, " ".join(words), sid)
        threading.Thread(target=self._wait, args=(sid, proc, caller, words), daemon=True).start()
        self._start_stream()
        self._follow(sid, 0 if self._streams() else len(head), self._streams())

    def _streams(self):
        return self.headers.get("X-LNA-Stream", "") == "1"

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
        self._run(words)


def reaper():
    env = dict(os.environ, LNA_PEER="_system", LNA_WHO="reaper")
    while True:
        time.sleep(60)
        try:
            r = subprocess.run([LNA_JOB, "reap"], env=env, capture_output=True, text=True, timeout=300)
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


class LoggedServer(ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        """A request that crashed its handler thread: logged with its traceback, the server goes on."""
        log.exception("request from %s crashed", client_address)
        elog("ERROR", f"a request from {client_address[0]} crashed its handler", traceback.format_exc())


def main():
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, on_signal)
    EVENTS.mkdir(mode=0o700, parents=True, exist_ok=True)
    threading.Thread(target=reaper, daemon=True).start()
    srv = LoggedServer((BIND, PORT), Handler)
    srv.daemon_threads = True
    log.info("listening on %s:%s allow=%s", BIND, PORT, ",".join(map(str, ALLOW)))
    print(f"lna-server listening on {BIND}:{PORT}", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        log.info("stopped")


if __name__ == "__main__":
    sys.exit(main())
