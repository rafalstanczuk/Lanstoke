#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# Tests of the request pipe: the real lsk-server.py on a free 127.0.0.1 port, a temp LSK_HOME, lsk-job
# with a fake project (no SDK, emulator, SSH or box). A CLIENT that goes away mid-stream must never
# stop a job. Section 11: the same server on a UNIX socket (LSK_SOCKET). Section 13: the protocol handshake, this
# SERVER and the released one (commit 2080034, from git). Prints PASS/FAIL per check.
#   bash server/tests/pipe-test.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
SRV=""
cleanup() {   # the server, and every job it started (each in its own session), then the files
  [[ -n "$SRV" ]] && kill "$SRV" 2>/dev/null && kill -CONT "$SRV" 2>/dev/null     # section 12 stops it (SIGSTOP)
  [[ -f "$T/upd/home/lsk/server.pid" ]] && kill "$(cat "$T/upd/home/lsk/server.pid")" 2>/dev/null   # section 10's
  [[ -n "${VIEW:-}" ]] && kill "$VIEW" 2>/dev/null                                                  # its log viewer
  [[ -n "${SSRV:-}" ]] && kill "$SSRV" 2>/dev/null; [[ -n "${DECOY:-}" ]] && kill "$DECOY" 2>/dev/null   # section 11's
  [[ -n "${SD:-}" ]] && rm -rf "$SD"
  [[ -n "${RSRV:-}" ]] && kill "$RSRV" 2>/dev/null                                                  # section 13's
  [[ -n "${VPID:-}" ]] && kill "$VPID" 2>/dev/null                                                  # section 17's page
  for f in "$T"/home/lsk/jobs/*.json "$T"/upd/home/lsk/jobs/*.json "$T"/rel/home/lsk/jobs/*.json; do
    [[ -e "$f" ]] && kill -9 -- "-$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' "$f")" 2>/dev/null
  done
  rm -rf "$T"
}
trap cleanup EXIT
L="$T/home/lsk"
mkdir -p "$L/ws/lsktest/Chatty" "$L/ws/lsktest/Slow" "$T/tmproot"
printf 'LSK_BOX_TMP_ROOT=%s\nLSK_EMU_MIN_MB=1\nLSK_SANDBOX=0\nLSK_QUEUE_MIN=0\n' "$T/tmproot" > "$T/local.conf"
# a build that prints about 2 MB (far more than a pipe holds), then succeeds
cat > "$L/ws/lsktest/Chatty/gradlew" <<'EOF'
#!/usr/bin/env bash
for i in $(seq 1 20000); do
  echo "line $i of a chatty build ............................................................................"
done
echo "BUILD SUCCESSFUL"
EOF
# a build that takes about 3 s, printing as it goes
printf '#!/usr/bin/env bash\nfor i in $(seq 1 30); do echo "slow $i"; sleep 0.1; done\necho "BUILD SUCCESSFUL"\n' \
  > "$L/ws/lsktest/Slow/gradlew"
chmod +x "$L/ws/lsktest/Chatty/gradlew" "$L/ws/lsktest/Slow/gradlew"

PORT="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
export HOME="$T/home" LSK_HOME="$L" LSK_CONF="$T/local.conf" LSK_PORT="$PORT" LSK_ALLOW=127.0.0.1/32
start_server() {
  python3 -I -B "$HERE/lsk-server.py" >> "$T/server.out" 2>&1 & SRV=$!
  for _ in $(seq 1 50); do
    python3 -I -c 'import sys, urllib.request; urllib.request.urlopen(f"http://127.0.0.1:{sys.argv[1]}/ping", timeout=1)' \
      "$PORT" 2>/dev/null && break
    sleep 0.1
  done
}
start_server

fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }

# req <read bytes|all> <job words...>: send a job the way lsk-ssh-gate does, print what came back, then go away.
# STREAM=1 asks for a resumable answer (the gate's word "stream"); PEER=<name> sends as another peer.
cat > "$T/req.py" <<'EOF'
import http.client, json, os, socket, sys
port, limit, words = int(os.environ["LSK_PORT"]), sys.argv[1], sys.argv[2:]
token = os.environ.get("LSK_TEST_TOKEN") or open(os.path.join(os.environ["LSK_HOME"], "server.token")).read().strip()
class UnixConnection(http.client.HTTPConnection):   # LSK_SOCKET: lsk-server on a UNIX socket (section 11)
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(os.environ["LSK_SOCKET"])
if os.environ.get("LSK_SOCKET"):
    c = UnixConnection("localhost", timeout=60)
else:
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
c.request("POST", "/job", json.dumps({"job": words[0], "args": words[1:]}),
          {"Authorization": f"Bearer {token}", "Content-Type": "application/json",
           "X-LSK-Via": "ssh:10.0.0.9", "X-LSK-Peer": os.environ.get("PEER", "lsktest"),
           "X-LSK-Stream": os.environ.get("STREAM", "0")})
sock = c.sock                           # http.client lets go of it once the answer starts
r = c.getresponse()
if limit == "all":
    got = r.read()
else:
    got = b""
    while len(got) < int(limit) and (chunk := r.read1(65536)):
        got += chunk
sys.stdout.buffer.write(got)
try:
    sock.shutdown(socket.SHUT_RDWR)     # the CLIENT goes away (a dropped SSH session)
except OSError:
    pass                                # a whole answer read: http.client closed it already
sock.close()
EOF
req() { python3 -I -B "$T/req.py" "$@"; }

# job_state <job kind>: the status of the newest job record of that kind
job_state() {
  python3 -I - "$L/jobs" "$1" <<'EOF'
import json, sys
from pathlib import Path
fs = sorted(Path(sys.argv[1]).glob(f"*-{sys.argv[2]}-*.json"))
print(json.loads(fs[-1].read_text())["status"] if fs else "none")
EOF
}

# 1. a CLIENT that reads 4 KB of a chatty build and goes away: the build still ends, by itself
out="$(req 4096 gradle Chatty assemble)"
[[ "$out" == *"line 1 of a chatty build"* ]] && pass "the stream starts" || fail "the stream starts: ${out:0:200}"
st=running
for _ in $(seq 1 150); do st="$(job_state gradle)"; [[ "$st" == running || "$st" == none ]] || break; sleep 0.2; done
if [[ "$st" == pass ]]; then pass "a build whose CLIENT went away ends by itself (pass)"
else fail "a build whose CLIENT went away is still '$st' after 30 s: it blocks on its own output"; fi

# 2. the build's log holds all of its output, although nobody read it
lf="$(ls "$L"/logs/*-gradle-*.log 2>/dev/null | tail -1)"
if [[ -n "$lf" ]] && grep -q "line 20000 of a chatty build" "$lf"; then pass "the job log holds the whole output"
else fail "the job log lacks the end of the output"; fi

# 3. a resumable answer: STREAM first, END last; a query has neither
out="$(STREAM=1 req all gradle Chatty assemble)"
sid="$(head -1 <<<"$out" | sed -n 's/^STREAM \([0-9]\{8\}-[0-9]\{6\}-r[0-9a-f]\{6\}\)$/\1/p')"
[[ -n "$sid" ]] && pass "a command's resumable answer starts with STREAM <id>" || fail "no STREAM line: $(head -1 <<<"$out")"
[[ "$(tail -1 <<<"$out")" == "END $sid exit=0" ]] && pass "and ends with END <id> exit=0" || fail "END line: $(tail -1 <<<"$out")"
[[ "$out" == *"BUILD SUCCESSFUL"* ]] && pass "and holds the build's output" || fail "the build's output is missing"
out="$(req all gradle Chatty assemble)"
[[ "$out" != STREAM* && "$out" != *"END "* && "$out" == *"BUILD SUCCESSFUL"* ]] \
  && pass "without the stream word: the same answer as before, no STREAM or END line" || fail "an old CLIENT sees: $(head -1 <<<"$out")"
out="$(STREAM=1 req all ping)"
[[ "$out" == PONG* && "$out" != *STREAM* ]] && pass "a query is answered straight, with no STREAM line" || fail "query: $out"

# 4. resume: take 4 KB, go away, then ask for the rest from the bytes taken: nothing lost, nothing twice
STREAM=1 req 4096 gradle Chatty assemble > "$T/part1"
sid="$(head -1 "$T/part1" | cut -d' ' -f2)"
for _ in $(seq 1 150); do [[ "$(job_state gradle)" == running ]] || break; sleep 0.2; done
STREAM=1 req all events "$sid" "from=$(wc -c < "$T/part1")" > "$T/part2"
if cat "$T/part1" "$T/part2" | head -n -1 | cmp -s - "$L/events/$sid.log" && [[ "$(tail -1 "$T/part2")" == "END $sid exit=0" ]]
then pass "events <id> from=<bytes>: the rest, byte for byte, then END"
else fail "resume: $(wc -c < "$T/part1") + $(wc -c < "$T/part2") bytes do not make the event file ($(wc -c < "$L/events/$sid.log"))"; fi
out="$(req all events "$sid" from=999999999)"
[[ "$out" == "END $sid exit=0" ]] && pass "events from past the end: only END" || fail "events past the end: $out"

# 5. events refuses what is not a stream of the caller's
out="$(req all events nonsense)"
[[ "$out" == "REFUSE usage: events"* ]] && pass "events: a bad id is refused" || fail "bad id: $out"
out="$(req all events 20200101-000000-r000000)"
[[ "$out" == "REFUSE no stream"* ]] && pass "events: an unknown id is refused" || fail "unknown id: $out"
out="$(PEER=other req all events "$sid")"
[[ "$out" == "REFUSE stream $sid is not yours" ]] && pass "events: another peer's stream is refused" || fail "other peer: $out"
# 'local' is lsk-job's name for the host's own user (it may stop any AVD): no request may carry it, token or not
out="$(PEER=local req all jobs)"
if [[ "$out" == "REFUSE 'local' is this host's own user"* ]] && grep -q "DENY: reserved peer name 'local'" "$L/logs/errors.log"
then pass "a request naming the peer 'local' is refused and logged, though its token is right"
else fail "peer local: $out"; fi
out="$(PEER=local req all events "$sid")"
[[ "$out" == "REFUSE 'local' is this host's own user"* ]] && pass "events: the peer 'local' is refused too" \
  || fail "events as local: $out"

# 5b. two CLIENTs (S-8): while one's build runs, another sees it only as counts, never its name, address, job or project;
# an env= value is kept in no record (the stream's or the job's)
mkdir -p "$L/ws/otherpeer/Quick" "$L/ws/lsktest/Slower"; cp "$L/ws/lsktest/Slow/gradlew" "$L/ws/otherpeer/Quick/gradlew"
printf '#!/usr/bin/env bash\necho "slow 1"\nfor i in $(seq 1 600); do [[ -e "%s/s8.release" ]] && break; sleep 0.1; done\necho "BUILD SUCCESSFUL"\n' \
  "$T" > "$L/ws/lsktest/Slower/gradlew"     # runs until this test has looked (at most 60 s)
chmod +x "$L/ws/lsktest/Slower/gradlew"
req all gradle Slower assemble env=TOKEN=s3cr3t-pipe-value > "$T/s8slow" & S8=$!
s8id=""          # from its job record: req's own output reaches the file only at its end
for _ in $(seq 1 300); do
  s8id="$(grep -ls '"Slower"' "$L"/jobs/*-gradle-*.json 2>/dev/null | head -1 | xargs -r basename | sed 's/[.]json$//')"
  [[ -n "$s8id" ]] && grep -qs '^slow 1$' "$L/logs/$s8id.log" && break; sleep 0.1
done
st="$(PEER=otherpeer req all status)"; jb="$(PEER=otherpeer req all jobs)"
lg="$(PEER=otherpeer req all log "$s8id")"; cn="$(PEER=otherpeer req all cancel "$s8id")"
bz="$(PEER=otherpeer req all gradle Quick assemble)"
all="$st$jb$lg$cn$bz"
if [[ -n "$s8id" && "$st" == *"other CLIENTs: 0 AVDs running, 1 lock held"* && "$jb" == *"other CLIENTs: 1 job running"* \
      && "$lg" == "REFUSE not your job" && "$cn" == "REFUSE not your job" && "$bz" == *"held by another CLIENT"* \
      && "$all" != *lsktest* && "$all" != *10.0.0.9* && "$all" != *"$s8id"* && "$all" != *Slower* ]]
then pass "S-8: another CLIENT sees one's build only as counts (status, jobs, busy) and cannot read or cancel it"
else fail "S-8: another CLIENT's view: id=$s8id | $(grep 'other CLIENTs' <<<"$st$jb" | tr '\n' '|') | $lg | $cn | ${bz:0:200}"; fi
st="$(req all status)"
[[ "$st" == *"lock gradle: held by lsktest lsktest@ssh:10.0.0.9 $s8id "* ]] && pass "S-8: the CLIENT's own build: in full in its status" \
  || fail "S-8: own status: $(grep '^lock' <<<"$st")"
# M-9: queue through the real lsk-server: the CLIENT's own build with its job id; another CLIENT's only as such (S-8)
qo="$(req all queue)"; qx="$(PEER=otherpeer req all queue)"
if [[ "$qo" == "queue gradle 1/"*": $s8id yours "*" | waiting 0"$'\n'"queue emus "* \
      && "$qx" == "queue gradle 1/"*": another CLIENT t="*" | waiting 0"$'\n'"queue emus "* \
      && "$qx" != *"$s8id"* && "$qx" != *Slower* && "$qx" != *10.0.0.9* && "$qx" != *lsktest* ]]
then pass "M-9: queue through lsk-server: the own build with its job id, another CLIENT's as another CLIENT with its time"
else fail "M-9: queue: $qo | $qx"; fi
# M-10: reserve through the real lsk-server: reserve emus a command, one line; reserve list a query; another CLIENT sees
# the window as its times alone (S-8) and cannot release it; its own CLIENT can
rv="$(req all reserve owner=pipe-a emus 1 for=10 note=pipe)"; rid="$(sed -n 's/^RESERVED \(r[0-9]*\) .*/\1/p' <<<"$rv")"
lo="$(req all reserve list)"; lx="$(PEER=otherpeer req all reserve list)"; qx="$(PEER=otherpeer req all queue)"
rx="$(PEER=otherpeer req all reserve owner=x release "$rid")"; rl="$(req all reserve owner=pipe-a release "$rid")"
if [[ -n "$rid" && "$(wc -l <<<"$rv")" == 1 && "$lo" == "reserved "*" $rid yours owner=pipe-a note=pipe: open until "* \
      && "$(head -1 <<<"$lx")" =~ ^reserved\ [0-9]{2}:[0-9]{2}-[0-9]{2}:[0-9]{2}$ && "$qx" =~ \|\ reserved\ [0-9]{2}:[0-9]{2}-[0-9]{2}:[0-9]{2}$ \
      && "$lx$qx" != *pipe* && "$rx" == "REFUSE no window $rid of yours on "* && "$rl" == "released $rid emus=1 "*" owner=pipe-a" ]]
then pass "M-10: reserve through lsk-server: RESERVED one line; reserve list and queue show it, to another CLIENT as its times alone; only its CLIENT releases it"
else fail "M-10: reserve: $rv | $lo | $lx | $qx | $rx | $rl"; fi
touch "$T/s8.release"; wait "$S8"
if [[ -n "$s8id" ]] && ! grep -rqs s3cr3t-pipe-value "$L/jobs" "$L/events"/*.json "$L/logs/server.log" "$L/logs/errors.log" \
   && grep -qs '"env=TOKEN=' "$L/jobs/$s8id.json" && grep -qs "JOB start .* env=TOKEN=" "$L/logs/server.log"
then pass "S-8: an env= value is in no job or stream record, nor in server.log or errors.log; its name is"
else fail "S-8: env value kept: $(grep -rls s3cr3t-pipe-value "$L/jobs" "$L/events"/*.json "$L/logs" | tr '\n' ' ')"; fi

# 6. lsk-server restarts (an update) while a command runs: the command goes on, events follows it to the end
STREAM=1 req 1 gradle Slow assemble > "$T/slow1"
sid="$(head -1 "$T/slow1" | cut -d' ' -f2)"
kill "$SRV"; wait "$SRV" 2>/dev/null; start_server
out="$(STREAM=1 req all events "$sid" from=0)"
if [[ "$out" == *"slow 30"* && "$out" == *"BUILD SUCCESSFUL"* && "$(tail -1 <<<"$out")" == "END $sid exit=unknown" ]] \
   && [[ "$(job_state gradle)" == pass ]]
then pass "a restart of lsk-server mid-command: the command ends well, events follows it to END"
else fail "restart: $(tail -2 <<<"$out" | tr '\n' '|') job $(job_state gradle)"; fi

# 7. through lsk-ssh-gate, as sshd runs it
G() { SSH_ORIGINAL_COMMAND="$*" SSH_CLIENT="10.0.0.9 5000 22" python3 -I -B "$HERE/lsk-ssh-gate" lsktest; }
out="$(G stream gradle Slow assemble)"; rc=$?
if [[ $rc == 0 && "$out" == "STREAM "* && "$(tail -1 <<<"$out")" == "END "*" exit=0" ]]; then pass "the gate: stream word -> STREAM ... END"
else fail "the gate stream (exit $rc): $(head -1 <<<"$out") ... $(tail -1 <<<"$out")"; fi
out="$(G ping)"; rc=$?
[[ $rc == 0 && "$out" == PONG* ]] && pass "the gate: a plain query as before" || fail "the gate ping (exit $rc): $out"
# the gate's word rule lets ../ through; lsk-job refuses an AVD name outside its rule before any path is built from it
printf '{"some": "setting"}' > "$T/home/victim.json"
out="$(G test Slow ../../victim)"; rc=$?           # a query: the gate answers the REFUSE line, exit 0
if [[ "$out" == *"REFUSE bad avd name"* && "$(cat "$T/home/victim.json")" == '{"some": "setting"}' ]]
then pass "the gate: an itest's AVD named ../ is refused, the file it names untouched"
else fail "the gate, ../ avd (exit $rc): $out"; fi

# 8. a CLIENT that stops reading but never closes (a dead link before TCP notices): lsk-server gives up
# after LSK_WRITE_TIMEOUT, on a query's pipe and on a command's event file alike. The reader's buffer is
# 4 KB, so the 2 MB answer cannot hide in the kernel's buffers.
cat > "$T/stall.py" <<'EOF'
import http.client, json, os, socket, sys, time
port, words = int(os.environ["LSK_PORT"]), sys.argv[1:]
token = open(os.path.join(os.environ["LSK_HOME"], "server.token")).read().strip()
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
s.connect(("127.0.0.1", port))
c = http.client.HTTPConnection("127.0.0.1", port)
c.sock = s
c.request("POST", "/job", json.dumps({"job": words[0], "args": words[1:]}),
          {"Authorization": f"Bearer {token}", "Content-Type": "application/json", "X-LSK-Via": "ssh:10.0.0.9",
           "X-LSK-Peer": "lsktest", "X-LSK-Stream": os.environ.get("STREAM", "0")})
r = c.getresponse()                     # kept: a response that goes away closes the socket
r.read1(4096)
time.sleep(float(os.environ.get("HOLD", "30")))          # reads nothing more; the socket stays open
EOF
kill "$SRV"; wait "$SRV" 2>/dev/null
LSK_WRITE_TIMEOUT=2 start_server
logid="$(basename "$(ls "$L"/logs/*-gradle-*.log | head -1)" .log)"
# waitlog <pattern> <seconds>: whether server.log shows the pattern within that time
waitlog() { for _ in $(seq 1 $(($2 * 5))); do grep -q "$1" "$L/logs/server.log" 2>/dev/null && return 0; sleep 0.2; done; return 1; }
python3 -I -B "$T/stall.py" log "$logid" 30000 & STALLED=$!
if waitlog "JOB client lsktest@ssh:10.0.0.9 went away" 15 && kill -0 "$STALLED" 2>/dev/null; then
  pass "a query to a CLIENT that stopped reading: lsk-server lets go after LSK_WRITE_TIMEOUT"
else fail "a query to a stalled CLIENT: no 'went away' in server.log within 15 s"; fi
for _ in $(seq 1 50); do pgrep -f "lsk-job log $logid" >/dev/null || break; sleep 0.2; done
pgrep -f "lsk-job log $logid" >/dev/null && fail "the query's lsk-job still runs" || pass "and the query's lsk-job ended"
kill "$STALLED" 2>/dev/null; wait "$STALLED" 2>/dev/null
STREAM=1 python3 -I -B "$T/stall.py" gradle Chatty assemble & STALLED=$!
if waitlog "STREAM .*: the client went away (TimeoutError)" 15 && kill -0 "$STALLED" 2>/dev/null; then
  pass "a command to a CLIENT that stopped reading: lsk-server lets go after LSK_WRITE_TIMEOUT"
else fail "a command to a stalled CLIENT: no 'went away (TimeoutError)' in server.log within 15 s"; fi
kill "$STALLED" 2>/dev/null; wait "$STALLED" 2>/dev/null
for _ in $(seq 1 150); do [[ "$(job_state gradle)" == running ]] || break; sleep 0.2; done
[[ "$(job_state gradle)" == pass ]] && pass "and the command ended by itself (pass)" || fail "the command is '$(job_state gradle)'"

# 9. the gate, when sshd takes nothing (a dead link): it stops after LSK_GATE_STALL_S, never blocked in a
# write. Its stdout is a FIFO that this shell holds open and never reads.
mkfifo "$T/fifo"
exec 7<>"$T/fifo"
t0=$SECONDS
LSK_GATE_STALL_S=2 SSH_ORIGINAL_COMMAND="log $logid 30000" SSH_CLIENT="10.0.0.9 5000 22" \
  timeout 60 python3 -I -B "$HERE/lsk-ssh-gate" lsktest > "$T/fifo"; rc=$?
exec 7<&-
if [[ $rc == 3 && $((SECONDS - t0)) -le 20 ]]; then pass "the gate stops on a dead link (exit 3 in $((SECONDS - t0)) s)"
else fail "the gate on a dead link: exit $rc after $((SECONDS - t0)) s (124 = still blocked at 60 s)"; fi

# 9b. CLIENTs gone before their whole answer (after the status line; or reset right after the request): no handler
# crash, nothing in errors.log (a WARN line in server.log at most), and the next request is answered. Section 11:
# the same over the UNIX socket. gone.py <tcp:port|unix:path> <status|atonce>: 50 such CLIENTs, then a whole ping.
cat > "$T/gone.py" <<'EOF'
import socket, struct, sys
where, mode = sys.argv[1], sys.argv[2]
def conn():
    if where.startswith("unix:"):
        s = socket.socket(socket.AF_UNIX); s.connect(where[5:])
    else:
        s = socket.socket(); s.connect(("127.0.0.1", int(where[4:])))
    s.settimeout(10)
    return s
for _ in range(50):
    s = conn()
    s.sendall(b"GET /ping HTTP/1.1\r\nHost: lsk\r\n\r\n")
    if mode == "status":                      # the status line, byte by byte: nothing after it is read
        got = b""
        while not got.endswith(b"\r\n") and (c := s.recv(1)):
            got += c
    elif s.family == socket.AF_INET:          # at once: over TCP a reset, not a close
        s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
    s.close()
s = conn(); s.sendall(b"GET /ping HTTP/1.0\r\n\r\n")
got = b""
while c := s.recv(4096):
    got += c
print("PONG" if b"\r\n\r\nPONG" in got else got[:200])
EOF
# lsk-server's whole answer (a ping, a refusal) goes out in one write: the handler on one end of a socket pair whose
# writes are counted (an HTTP/1.0 ping, an HTTP/1.1 refusal, and an HTTP/0.9 ping: no headers, the body alone). With an
# http.server that keeps its headers otherwise (no _headers_buffer; or one that is not a list) the answer is still
# whole, in two writes as before
out="$(python3 -I -B - "$HERE/lsk-server.py" <<'EOF'
import importlib.machinery, importlib.util, socket, sys
loader = importlib.machinery.SourceFileLoader("srv", sys.argv[1])
srv = importlib.util.module_from_spec(importlib.util.spec_from_loader("srv", loader))
loader.exec_module(srv)
class Counted(socket.socket):
    writes = []
    def sendall(self, data, *a):
        Counted.writes.append(bytes(data))
        return super().sendall(data, *a)
def run(handler, req):
    a, b = socket.socketpair()
    b.sendall(req); b.shutdown(socket.SHUT_WR)
    Counted.writes = []
    handler(Counted(fileno=a.detach()), ("unix", 0), None)
    got = b"".join(iter(lambda: b.recv(4096), b""))
    print(len(Counted.writes), got.split(b"\r\n", 1)[0].decode().strip(), got.rstrip(b"\n").rsplit(b"\n", 1)[-1].decode()[:40])
for req in (b"GET /ping HTTP/1.0\r\n\r\n", b"GET /nothing HTTP/1.1\r\nHost: lsk\r\n\r\n", b"GET /ping\r\n"):
    run(srv.Handler, req)
class Elsewhere(srv.Handler):             # an http.server that keeps its header lines under another name
    def send_response_only(self, code, message=None):
        self._kept = [f"{self.protocol_version} {code} {self.responses[code][0]}\r\n".encode()]
    def send_header(self, keyword, value):
        self._kept.append(f"{keyword}: {value}\r\n".encode())
    def end_headers(self):
        self.wfile.write(b"".join(self._kept) + b"\r\n")
class NotAList(Elsewhere):               # one with a _headers_buffer that is not a list
    _headers_buffer = ()
run(Elsewhere, b"GET /ping HTTP/1.0\r\n\r\n")
run(NotAList, b"GET /ping HTTP/1.0\r\n\r\n")
EOF
)"
[[ "$out" == $'1 HTTP/1.0 200 OK PONG '*$'\n1 HTTP/1.0 404 Not Found REFUSE unknown path'*$'\n1 PONG '*$'\n2 HTTP/1.0 200 OK PONG '*$'\n2 HTTP/1.0 200 OK PONG '* ]] \
  && pass "lsk-server sends a whole answer in one write (headers and body; HTTP/0.9: the body alone); without http.server's list buffer, whole in two" \
  || fail "one write: $out"
crashes() { grep -c 'crashed its handler' "$L/logs/errors.log" 2>/dev/null; }
wentaway() { grep -c 'the client went away (' "$L/logs/server.log" 2>/dev/null; }
e0="$(crashes)"; out="$(python3 -I -B "$T/gone.py" "tcp:$PORT" status)"; e1="$(crashes)"
[[ "$out" == PONG && "$e1" == "$e0" ]] && pass "50 CLIENTs gone after the status line (TCP): no crash in errors.log, the next ping answered" \
  || fail "gone after the status line (TCP): $out; crashes $e0 -> $e1"
e0="$(crashes)"; out="$(python3 -I -B "$T/gone.py" "tcp:$PORT" atonce)"; e1="$(crashes)"
[[ "$out" == PONG && "$e1" == "$e0" ]] && pass "50 CLIENTs that reset right after their request (TCP): no crash in errors.log, the next ping answered" \
  || fail "reset after the request (TCP): $out; crashes $e0 -> $e1"

# 10. update: a CLIENT brings the SERVER's Lanstoke code up to what is pushed. A throwaway copy of this tree in a
# git clone with a local origin (never this repository), with its own lsk-server started by lsk-server.sh,
# as server/install.sh starts it.
U="$T/upd"; UL="$U/home/lsk"; mkdir -p "$U/src" "$UL/ws/lsktest/Slow"
cp "$L/ws/lsktest/Slow/gradlew" "$UL/ws/lsktest/Slow/"
git -C "$HERE/.." ls-files -co --exclude-standard -z \
  | tar -C "$HERE/.." --null --ignore-failed-read -T - -cf - 2>/dev/null | tar -C "$U/src" -xf -
G=(git -c user.name=lsk-test -c user.email=lsk-test@localhost -c init.defaultBranch=main -c commit.gpgsign=false)
{ "${G[@]}" -C "$U/src" init -q && "${G[@]}" -C "$U/src" add -A && "${G[@]}" -C "$U/src" commit -qm v1 \
  && git clone -q --bare "$U/src" "$U/origin.git" && git clone -q "$U/origin.git" "$U/srv" \
  && git clone -q "$U/origin.git" "$U/work"; } >/dev/null 2>&1
push() { "${G[@]}" -C "$U/work" commit -qam "$1" && git -C "$U/work" push -q 2>/dev/null; git -C "$U/work" rev-parse --short=7 HEAD; }
at() { git -C "$U/srv" rev-parse --short=7 HEAD; }
UP="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
# the port in lower case, only in the conf, after an earlier line: lsk-server.sh reads keys in any case, the last wins
printf 'LSK_PORT=1\nLSK_BOX_TMP_ROOT=%s\nLSK_EMU_MIN_MB=1\nLSK_SANDBOX=0\nLSK_QUEUE_MIN=0\nlsk_port = %s\n' "$T/tmproot" "$UP" > "$U/local.conf"
uenv=(env LSK_HOME="$UL" LSK_PORT="$UP" LSK_CONF="$U/local.conf")
ureq() { "${uenv[@]}" python3 -I -B "$T/req.py" all "$@"; }
upid() { cat "$UL/server.pid" 2>/dev/null; }
answers_again() {   # <old pid>: lsk-server answers with another pid within 30 s
  for _ in $(seq 1 150); do
    [[ -n "$(upid)" && "$(upid)" != "$1" ]] && ureq ping 2>/dev/null | grep -q PONG && return 0; sleep 0.2
  done; return 1
}
env -u LSK_PORT LSK_HOME="$UL" LSK_CONF="$U/local.conf" "$U/srv/server/lsk-server.sh" start > "$U/start.out" 2>&1
[[ "$(ureq ping)" == *PONG* ]] && pass "lsk-server.sh: lsk_port from lsk.local.conf (a key in lower case, its last line)" \
  || fail "lsk-server.sh with lsk_port in its conf: $(cat "$U/start.out")"
# server.pid naming a live process that is not lsk-server (the pid given to another since the server ended): status
# says not running, stop signals nothing; the running lsk-server's own pid is taken for it
mkdir -p "$T/pidhome"; sleep 60 & NOTSRV=$!; echo "$NOTSRV" > "$T/pidhome/server.pid"
pst="$(LSK_HOME="$T/pidhome" LSK_CONF=/dev/null "$U/srv/server/lsk-server.sh" status 2>&1 | head -1)"
pstop="$(LSK_HOME="$T/pidhome" LSK_CONF=/dev/null "$U/srv/server/lsk-server.sh" stop 2>&1)"; sleep 0.2
kill -0 "$NOTSRV" 2>/dev/null && alive=1 || alive=0; kill "$NOTSRV" 2>/dev/null; wait "$NOTSRV" 2>/dev/null
ust="$("${uenv[@]}" "$U/srv/server/lsk-server.sh" status 2>&1 | head -1)"
[[ "$pst" == "not running" && "$pstop" == "not running (server.pid names pid $NOTSRV, not lsk-server: nothing signalled)" && $alive == 1 \
   && "$ust" == "running pid $(upid)" ]] \
  && pass "lsk-server.sh: server.pid naming a live process that is not lsk-server: not running, nothing signalled" \
  || fail "lsk-server.sh, a pid that is not lsk-server: status '$pst', stop '$pstop', alive $alive; the real one: '$ust'"
# add-key writes the label the installer writes (lsk:<name>), and del-key removes it, an older script's
# Lanstoke:<name> line too, and nothing of a name that matches only with its dot read as any character
mkdir -p "$T/keyhome/.ssh" "$T/keylsk"
echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPipeTestPipeTestPipeTestPipeTestPipeTest x" > "$T/key.pub"
printf '%s\n' 'command="/x/lsk-ssh-gate p.q",restrict ssh-ed25519 AAAAolder Lanstoke:p.q' \
  'command="/x/lsk-ssh-gate pxq",restrict ssh-ed25519 AAAAother lsk:pxq' > "$T/keyhome/.ssh/authorized_keys"
kenv=(env HOME="$T/keyhome" LSK_HOME="$T/keylsk" LSK_CONF=/dev/null)
"${kenv[@]}" "$U/srv/server/lsk-server.sh" add-key "$T/key.pub" p.q > /dev/null 2>&1
kadd="$(grep -c ' lsk:p\.q$' "$T/keyhome/.ssh/authorized_keys")"
"${kenv[@]}" "$U/srv/server/lsk-server.sh" del-key p.q > /dev/null 2>&1
kleft="$(cat "$T/keyhome/.ssh/authorized_keys")"
[[ "$kadd" == 1 && "$kleft" == 'command="/x/lsk-ssh-gate pxq",restrict ssh-ed25519 AAAAother lsk:pxq' ]] \
  && pass "lsk-server.sh add-key writes lsk:<name>; del-key removes it and an older Lanstoke:<name>, not another name" \
  || fail "lsk-server.sh add-key/del-key: added $kadd; left: $kleft"
v1="$(at)"
out="$(ureq update)"
[[ "$out" == *"update from a CLIENT is off"* ]] && pass "update: off unless the SERVER's user turned it on" \
  || fail "update while off: ${out:0:300}"
grep -qs "update from a CLIENT is off" "$UL/logs/errors.log" && fail "update while off: written to errors.log" \
  || pass "update while off: not an error to look into (errors.log stays quiet)"
echo lsk_remote_update=On >> "$U/local.conf"
out="$(ureq update)"
[[ "$out" == *"already at $v1"* ]] && pass "update: nothing new pushed, nothing done" || fail "update, nothing new: ${out:0:300}"
# the SERVER's user watches the logs, opened before the update (lsk-server.sh logs: tail -F)
"${uenv[@]}" "$U/srv/server/lsk-server.sh" logs > "$U/viewer.out" 2>&1 & VIEW=$!
seen() { for _ in $(seq 1 50); do grep -q "$1" "$U/viewer.out" && return 0; sleep 0.2; done; return 1; }
# a change to lsk-server.py: taken, then lsk-server restarts on it by itself
echo "# a change lsk-server holds while it runs" >> "$U/work/server/lsk-server.py"
v2="$(push v2)"; old="$(upid)"
out="$(ureq update)"
if [[ "$out" == *" from $v1 to $v2 "* && "$out" == *"lsk-server restarts in 2 s"* && "$(at)" == "$v2" ]]
then pass "update: fast-forward to what is pushed, a restart announced"; else fail "update to v2: ${out:0:400}"; fi
if answers_again "$old" && [[ "$(ureq help | tail -1)" =~ ^lsk-server\ commit\ $v2(\ protocol=|$) ]]
then pass "update: lsk-server restarted on its own, runs the new commit, answers"
else fail "update: after the restart: pid $(upid) (was $old), help: $(ureq help 2>&1 | tail -1)"; fi
out="$(ureq status | grep '^lsk-server: ')"
[[ "$out" == "lsk-server: running since "*" (pid $(upid))" && "$(upid)" != "$old" ]] \
  && pass "status: lsk-server's start and pid, the new one after the restart" || fail "status after the restart: $out (pid $(upid), was $old)"
if seen "INFO UPDATE lsk-server restarted on $v2 (running pid $(upid))" && awk -v from="$v1..$v2" '
     index($0, "INFO UPDATE by ") && index($0, from) && index($0, "lsk-server restarts in 2 s (server/lsk-server.py changed)") { a = NR }
     a && /stop requested by lsk-server.sh stop/ { b = NR }  b && /listening on/ { c = NR }  c && /UPDATE lsk-server restarted on/ { d = NR }
     END { exit !(a && b && c && d) }' "$U/viewer.out"
then pass "logs: a viewer opened before the update shows it: who, $v1..$v2, the stop, the new lsk-server, restarted"
else fail "logs viewer during the update: $(tail -8 "$U/viewer.out")"; fi
# a push that would not load: refused before anything changes
echo "def broken(:" >> "$U/work/server/lsk_job/jobs.py"
push v3 >/dev/null
out="$(ureq update)"
[[ "$out" == *"would not load"*"server/lsk_job/jobs.py"*"nothing changed"* && "$(at)" == "$v2" ]] \
  && pass "update: a pushed commit that does not parse is refused, nothing changed" || fail "update to a broken push: ${out:0:300}"
"${G[@]}" -C "$U/work" revert --no-edit HEAD >/dev/null && git -C "$U/work" push -q 2>/dev/null
# a push that removes the gate a CLIENT's key line runs (as renaming it would): refused, nothing changed. The key
# line stays for the rest of this section, so the pushes below are taken with it in place.
mkdir -p "$HOME/.ssh"
echo "command=\"$U/srv/server/lsk-ssh-gate lsktest\",restrict,from=\"10.0.0.0/24\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE lsk:lsktest" \
  > "$HOME/.ssh/authorized_keys"
git -C "$U/work" rm -q server/lsk-ssh-gate && push v3b >/dev/null
out="$(ureq update)"
[[ "$out" == *"removes server/lsk-ssh-gate"*"nothing changed"* && "$(at)" == "$v2" ]] \
  && pass "update: a push that removes the gate authorized_keys runs is refused, nothing changed" || fail "update removing the gate: ${out:0:300}"
"${G[@]}" -C "$U/work" revert --no-edit HEAD >/dev/null && git -C "$U/work" push -q 2>/dev/null
# local changes on the SERVER, a running job: refused, nothing changed
echo x >> "$U/srv/README.md"
out="$(ureq update)"
[[ "$out" == *"has local changes (README.md)"* && "$(at)" == "$v2" ]] && pass "update: a clone with local changes is left as it is" \
  || fail "update over local changes: ${out:0:300}"
git -C "$U/srv" checkout -q -- README.md
"${uenv[@]}" python3 -I -B "$T/req.py" 64 gradle Slow assemble >/dev/null
out="$(ureq update)"
[[ "$out" == *"busy: 1 Lanstoke job(s) run"* && "$(at)" == "$v2" ]] && pass "update: refused while a job runs" || fail "update during a job: ${out:0:300}"
for _ in $(seq 1 100); do grep -qs '"status": "running"' "$UL"/jobs/*.json || break; sleep 0.2; done
# a push that parses but fails when lsk-job starts: taken, pinged, and undone at once
echo 'raise RuntimeError("fails when lsk-job starts")' >> "$U/work/server/lsk_job/jobs.py"
push v4 >/dev/null
out="$(ureq update)"
[[ "$out" == *"does not answer ping"*"back to $v2, nothing changed"* && "$(at)" == "$v2" ]] \
  && pass "update: new code whose lsk-job does not start is undone at once" || fail "update to a push that fails at start: ${out:0:300}"
[[ "$(ureq ping)" == *PONG* ]] && pass "update: and requests still run" || fail "update: no answer after the undo"
seen "WARNING UPDATE by .* does not answer ping: back to $v2" && pass "logs: the undo is in the viewer too" \
  || fail "logs viewer, the undo: $(tail -3 "$U/viewer.out")"
"${G[@]}" -C "$U/work" revert --no-edit HEAD >/dev/null && git -C "$U/work" push -q 2>/dev/null
# a new lsk-server that does not start: the SERVER goes back to the commit before, and runs that again
sed -i '1a raise SystemExit(3)' "$U/work/server/lsk-server.py"
v5="$(push v5)"; old="$(upid)"
out="$(ureq update)"
[[ "$out" == *" from $v2 to $v5 "* ]] && pass "update: taken (it parses)" || fail "update to v5: ${out:0:300}"
if answers_again "$old" && [[ "$(at)" == "$v2" ]] && grep -q "did not start: back to" "$UL/logs/updates.log"
then pass "update: a new lsk-server that does not start: back to the commit before, which answers"
else fail "update rollback: at $(at) (want $v2), pid $(upid), log: $(tail -3 "$UL/logs/updates.log" 2>&1)"; fi
if seen "ERROR UPDATE the new lsk-server ($v5) did not start: back to $v2" && seen "INFO UPDATE lsk-server runs $v2 again (running pid $(upid))"
then pass "logs: the viewer shows the failed start and the way back"; else fail "logs viewer, rollback: $(tail -5 "$U/viewer.out")"; fi
kill "$VIEW" 2>/dev/null; VIEW=""

# 11. LSK_SOCKET (a test setup): lsk-server on a UNIX socket and on no TCP port; the gate reaches it only there.
# The socket lives in a short folder of its own (a socket path holds at most 107 bytes). A decoy on LSK_PORT
# records any TCP connection: none may come.
kill "$SRV" 2>/dev/null; wait "$SRV" 2>/dev/null; SRV=""
SD="$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/lsk-pipe.XXXXXX")"; SOCK="$SD/run/s"
python3 -I -c '
import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(8)
while True:
    c, _ = s.accept(); open(sys.argv[2], "a").write("hit\n"); c.close()' "$PORT" "$T/decoy.hits" & DECOY=$!
sstart() {   # lsk-server on the socket $1 (its pid: SSRV); 0 once it answers through the gate
  LSK_SOCKET="$1" python3 -I -B "$HERE/lsk-server.py" >> "$T/sserver.out" 2>&1 & SSRV=$!
  for _ in $(seq 1 50); do [[ -S "$1" ]] && [[ "$(LSK_SOCKET="$1" G ping 2>/dev/null)" == PONG* ]] && return 0; sleep 0.1; done
  return 1
}
srefused() {   # <LSK_SOCKET> [env...]: lsk-server must refuse to start; prints its REFUSE line
  env LSK_SOCKET="$1" "${@:2}" timeout 10 python3 -I -B "$HERE/lsk-server.py" 2>&1 >/dev/null; [[ $? == 2 ]] || echo "(started)"
}
if sstart "$SOCK"; then pass "LSK_SOCKET: lsk-server answers on the socket, through the gate"
else fail "LSK_SOCKET: no answer on $SOCK: $(tail -3 "$T/sserver.out")"; fi
[[ "$(stat -c %a "$SOCK" 2>&1)/$(stat -c %a "$SD/run" 2>&1)" == 600/700 ]] && pass "the socket is 0600 in a 0700 folder" \
  || fail "socket/folder modes: $(stat -c %a "$SOCK" "$SD/run" 2>&1 | tr '\n' ' ')"
grep -q "listening on unix:$SOCK" "$L/logs/server.log" && pass "server.log names the socket" || fail "server.log: no 'listening on unix:'"
export LSK_SOCKET="$SOCK"
out="$(G stream gradle Slow assemble)"; rc=$?
if [[ $rc == 0 && "$out" == "STREAM "* && "$(tail -1 <<<"$out")" == "END "*" exit=0" ]]; then pass "the gate over the socket: STREAM ... END"
else fail "the gate over the socket (exit $rc): $(head -1 <<<"$out") ... $(tail -1 <<<"$out")"; fi
STREAM=1 req 4096 gradle Chatty assemble > "$T/spart1"
sid="$(head -1 "$T/spart1" | cut -d' ' -f2)"
for _ in $(seq 1 150); do [[ "$(job_state gradle)" == running ]] || break; sleep 0.2; done
STREAM=1 req all events "$sid" "from=$(wc -c < "$T/spart1")" > "$T/spart2"
if cat "$T/spart1" "$T/spart2" | head -n -1 | cmp -s - "$L/events/$sid.log" && [[ "$(tail -1 "$T/spart2")" == "END $sid exit=0" ]]
then pass "over the socket: a dropped answer resumes byte for byte"; else fail "socket resume: $(tail -1 "$T/spart2")"; fi
out="$(PEER=other req all events "$sid")"
[[ "$out" == "REFUSE stream $sid is not yours" ]] && pass "over the socket: the gate's peer is trusted, and another peer's stream refused" \
  || fail "socket, other peer: $out"
out="$(LSK_TEST_TOKEN=wrong req all ping)"
[[ "$out" == "REFUSE bad or missing token"* ]] && pass "over the socket: a wrong token is refused (401)" || fail "socket, wrong token: $out"
# the gate's ping (before each push and pull) reads the whole answer before it closes: dropped after the status line,
# lsk-server's write of the body met a closed connection (on a UNIX socket a broken pipe, a crash in errors.log). It
# never takes longer than PING_S (5 s) in all, whether nothing answers or an answer dribbles.
cat > "$T/gping.py" <<'EOF'
import importlib.machinery, importlib.util, os, socket, sys, threading, time
loader = importlib.machinery.SourceFileLoader("gate", sys.argv[1])
gate = importlib.util.module_from_spec(importlib.util.spec_from_loader("gate", loader))
loader.exec_module(gate)
if sys.argv[2] == "many":
    print(sum(bool(gate.server_down()) for _ in range(200)), "of 200 not answered")
    sys.exit()
srv = socket.socket(socket.AF_UNIX)       # a fake lsk-server: silent (never answers) or dribble (a byte a second)
srv.bind(sys.argv[3]); srv.listen(4)
def serve():
    c, _ = srv.accept(); c.recv(4096)
    if sys.argv[2] == "dribble":
        c.sendall(b"HTTP/1.0 200 OK\r\nContent-Length: 100000\r\n\r\n")
        for _ in range(60):
            time.sleep(1)
            try:
                c.sendall(b"P")
            except OSError:
                break
    time.sleep(60)
threading.Thread(target=serve, daemon=True).start()
os.environ["LSK_SOCKET"] = sys.argv[3]
t0 = time.monotonic(); why = gate.server_down()
print(f"{time.monotonic() - t0:.0f} [{why}]")
EOF
e0="$(grep -c 'crashed its handler' "$L/logs/errors.log" 2>/dev/null)"
out="$(python3 -I -B "$T/gping.py" "$HERE/lsk-ssh-gate" many)"
e1="$(grep -c 'crashed its handler' "$L/logs/errors.log" 2>/dev/null)"
[[ "$out" == "0 of 200 not answered" && "$e1" == "$e0" ]] && pass "the gate's ping, 200 times over the socket: each answered, no crash in errors.log" \
  || fail "the gate's ping x200: $out; crashes in errors.log $e0 -> $e1"
out="$(python3 -I -B "$T/gping.py" "$HERE/lsk-ssh-gate" silent "$SD/silent")"
[[ "$out" == [56]" [no answer in 5 s]" ]] && pass "the gate's ping to a server that never answers: no answer in 5 s, in 5 s" || fail "silent server: $out"
out="$(python3 -I -B "$T/gping.py" "$HERE/lsk-ssh-gate" dribble "$SD/dribble")"
[[ "$out" == [56]" []" ]] && pass "the gate's ping to a server whose answer dribbles: up (its status line came), in 5 s" || fail "dribbling server: $out"
e0="$(crashes)"; w0="$(wentaway)"; out="$(python3 -I -B "$T/gone.py" "unix:$SOCK" status)"; e1="$(crashes)"; w1="$(wentaway)"
[[ "$out" == PONG && "$e1" == "$e0" && "$w1" == "$w0" ]] \
  && pass "50 CLIENTs gone after the status line (socket): no crash in errors.log, nor a went-away line (the answer was whole), the next ping answered" \
  || fail "gone after the status line (socket): $out; crashes $e0 -> $e1; went-away lines $w0 -> $w1"
e0="$(crashes)"; w0="$(wentaway)"; out="$(python3 -I -B "$T/gone.py" "unix:$SOCK" atonce)"; e1="$(crashes)"; w1="$(wentaway)"
[[ "$out" == PONG && "$e1" == "$e0" && "$w1" -gt "$w0" ]] \
  && pass "50 CLIENTs gone right after their request (socket): no crash in errors.log, 'the client went away' in server.log, the next ping answered" \
  || fail "gone after the request (socket): $out; crashes $e0 -> $e1; went-away lines $w0 -> $w1"
[[ ! -e "$T/decoy.hits" ]] && kill -0 "$DECOY" 2>/dev/null && pass "nothing reached TCP LSK_PORT while LSK_SOCKET was set" \
  || fail "the decoy on LSK_PORT got $(cat "$T/decoy.hits" 2>/dev/null | wc -l) connections (or never listened)"
out="$(srefused "$SOCK")"
[[ "$out" == *"another lsk-server answers there"* ]] && [[ "$(G ping)" == PONG* ]] \
  && pass "a second lsk-server on a socket that answers: refused, the first goes on" || fail "second server: $out"
kill -9 "$SSRV"; wait "$SSRV" 2>/dev/null
out="$(G ping)"; rc=$?
[[ $rc == 3 && "$out" == DOWN* && ! -e "$T/decoy.hits" ]] && pass "nobody on the socket: the gate says DOWN (exit 3), never tries TCP" \
  || fail "gate, no server (exit $rc): $out; decoy $(cat "$T/decoy.hits" 2>/dev/null | wc -l)"
[[ -S "$SOCK" ]] && sstart "$SOCK" && pass "an old socket nobody serves (a killed lsk-server): removed, and lsk-server starts" \
  || fail "start over an old socket: $(tail -3 "$T/sserver.out")"
mkdir -m 755 "$SD/open"; ln -s "$SD/run" "$SD/link"; : > "$SD/run/file"
out="$(srefused "$SD/open/s")";  [[ "$out" == *"not a folder of this account's with mode 0700"* ]] && pass "refused: a folder open to others" || fail "open folder: $out"
out="$(srefused "$SD/link/s")";  [[ "$out" == *"not a folder of this account's with mode 0700"* ]] && pass "refused: a folder that is a link" || fail "link folder: $out"
out="$(srefused "$SD/run/file")"; [[ "$out" == *"is not an old socket"* && -f "$SD/run/file" ]] && pass "refused, and kept: a file in the socket's place" || fail "file in place: $out"
out="$(srefused run/s)";         [[ "$out" == *"absolute path"* ]] && pass "refused: a relative path" || fail "relative path: $out"
out="$(srefused "$HERE/tests/lsk.sock")"; [[ "$out" == *"a box sees"* && ! -e "$HERE/tests/lsk.sock" ]] && pass "refused: a path inside the clone (a box sees it)" || fail "inside the clone: $out"
out="$(srefused "$SD/x/s" LSK_BIND=0.0.0.0)"; [[ "$out" == *"one or the other"* ]] && pass "refused: LSK_SOCKET with a LAN LSK_BIND" || fail "with LSK_BIND: $out"
[[ "$(G ping)" == PONG* ]] && pass "after every refusal the running lsk-server still answers" || fail "the socket's server stopped answering"
kill "$SSRV"; wait "$SSRV" 2>/dev/null
[[ ! -e "$SOCK" ]] && pass "a stopped lsk-server removes its socket" || fail "the socket is left after a stop"
kill "$DECOY" 2>/dev/null; unset LSK_SOCKET; rm -rf "$SD"

# 12. a hung lsk-server (its process stopped with SIGSTOP) reads HUNG, a killed one DOWN, a restarted one answers
# again (the heartbeat, every 0.5 s here; the gate calls it hung after 3 s); a job killed with -9 reads died
LSK_BEAT_S=0.5 start_server
beat_pid() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' "$L/server.beat" 2>/dev/null; }
[[ "$(beat_pid)" == "$SRV" && "$(stat -c %a "$L/server.beat")" == 600 ]] && pass "lsk-server writes its heartbeat (its pid, mode 0600)"   || fail "heartbeat: $(cat "$L/server.beat" 2>&1)"
STREAM=1 req 1 gradle Slow assemble > /dev/null
did=""; for _ in $(seq 1 50); do did="$(grep -l '"status": "running"' "$L"/jobs/*-gradle-*.json 2>/dev/null | head -1)"; [[ -n "$did" ]] && break; sleep 0.1; done
did="$(basename "${did:-none}" .json)"
kill -9 "$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' "$L/jobs/$did.json")" 2>/dev/null
sleep 0.3
out="$(req all jobs)"
[[ "$out" == *"$did  died "* ]] && pass "a job whose lsk-job was killed with -9 reads died" || fail "killed job: $(grep "$did" <<<"$out")"
out="$(req all state "$did")"
[[ "$out" == "job $did died: "*$'\ncursor: '* ]] && pass "state <id> (a query through lsk-server): the killed job reads died, then the cursor" \
  || fail "state of the killed job: $out"
export LSK_GATE_HUNG_S=3
G stream gradle Slow assemble > "$T/hung.out" 2> "$T/hung.err" & GATE=$!
for _ in $(seq 1 50); do grep -qs '^slow 1$' "$T/hung.out" && break; sleep 0.1; done
kill -STOP "$SRV"; t0=$SECONDS
wait "$GATE"; rc=$?
hung="HUNG lsk-server on this host runs (pid $SRV) but does not answer; its last heartbeat was "
sidh="$(head -1 "$T/hung.out" | cut -d' ' -f2)"
if [[ $rc == 3 && "$(tail -1 "$T/hung.err")" == "$hung"*"s ago; its process is stopped (SIGSTOP or a debugger). Jobs already running go on."* \
      && $((SECONDS - t0)) -le 15 ]] && ! grep -q HUNG "$T/hung.out" \
      && cmp -s "$T/hung.out" <(head -c "$(wc -c < "$T/hung.out")" "$L/events/$sidh.log")
then pass "the gate, mid-answer, when lsk-server stops: HUNG on stderr, exit 3, within LSK_GATE_HUNG_S; stdout byte for byte the event file's start"
else fail "the gate mid-answer, lsk-server stopped (exit $rc, $((SECONDS - t0)) s): $(tail -2 "$T/hung.out" | tr '\n' '|') / $(cat "$T/hung.err")"; fi
out="$(G events "$sidh" from=0 2>"$T/ev.err")"; rc=$?
[[ $rc == 3 && -z "$out" && "$(cat "$T/ev.err")" == "$hung"* ]] && pass "events to a stopped lsk-server: HUNG on stderr only (exit 3), nothing on stdout" \
  || fail "events, stopped (exit $rc): $out / $(cat "$T/ev.err")"
out="$(G ping)"; rc=$?
[[ $rc == 3 && "$out" == "$hung"* ]] && pass "a query to a stopped lsk-server: HUNG (exit 3), not DOWN" || fail "ping, stopped (exit $rc): $out"
out="$(G rsync --server -logDtpre.iLsfxCIvu . Slow/ 2>&1 >/dev/null)"; rc=$?
[[ $rc == 3 && "$out" == "$hung"* ]] && pass "a push to a stopped lsk-server: HUNG on stderr (exit 3)" || fail "rsync, stopped (exit $rc): $out"
grep -q "lsk-ssh-gate HUNG peer='lsktest'" "$L/logs/errors.log" && pass "the gate logs HUNG in errors.log" || fail "errors.log: no HUNG entry"
kill -CONT "$SRV"
out="$(G ping)"; rc=$?
[[ $rc == 0 && "$out" == PONG* ]] && pass "once it runs again: it answers (PONG)" || fail "ping after CONT (exit $rc): $out"
sid="$(head -1 "$T/hung.out" | cut -d' ' -f2)"
out="$(STREAM=1 req all events "$sid" from=0)"
[[ "$out" == *"BUILD SUCCESSFUL"* && "$(tail -1 <<<"$out")" == "END $sid exit="* ]] && pass "and the command that ran meanwhile ended; its answer resumes" \
  || fail "the command under a hung lsk-server: $(tail -2 <<<"$out" | tr '\n' '|')"
kill -STOP "$SRV"; kill "$SRV"; kill -CONT "$SRV"; wait "$SRV" 2>/dev/null       # as lsk-server.sh stop does
[[ ! -e "$L/server.beat" ]] && pass "a stopped lsk-server removes its heartbeat" || fail "the heartbeat is left after a stop"
out="$(G ping)"; rc=$?
[[ $rc == 3 && "$out" == "DOWN lsk-server is not running on this host: it was stopped"* ]] && pass "then the gate says DOWN, stopped" \
  || fail "after a stop (exit $rc): $out"
# a heartbeat that names a live process (this shell) but is fresh: no answer reads DOWN, never HUNG, and never "not
# running": running but did not answer, and why with its errno (in errors.log too); an old one: HUNG
beat_as() {   # <age in s>: a heartbeat for this shell, that old
  python3 -I - "$L/server.beat" "$$" "$1" <<'PY'
import json, sys, time
from pathlib import Path
raw = Path(f"/proc/{sys.argv[2]}/stat").read_bytes()
ticks = int(raw[raw.rindex(b")") + 2:].split()[19])
Path(sys.argv[1]).write_text(json.dumps({"pid": int(sys.argv[2]), "ticks": ticks, "every_s": 0.5,
    "boot_id": Path("/proc/sys/kernel/random/boot_id").read_text().strip(), "mono": time.monotonic() - float(sys.argv[3])}))
PY
}
beat_as 0; out="$(G ping)"; rc=$?
out1="$(G rsync --server -logDtpre.iLsfxCIvu . Slow/ 2>&1 >/dev/null)"; rc1=$?
mv "$L/server.token" "$L/server.token.keep"; out3="$(G ping)"; rc3=$?; mv "$L/server.token.keep" "$L/server.token"
beat_as 30; out2="$(G ping)"; rc2=$?; rm -f "$L/server.beat"
live="DOWN lsk-server is running but did not answer: "
[[ $rc == 3 && "$out" == "${live}connection refused (ECONNREFUSED) (its process $$). Jobs already running go on. Why: ~/lsk/logs/errors.log on the SERVER;"* \
   && $rc1 == 3 && "$out1" == "${live}connection refused (ECONNREFUSED) (its process $$)."* \
   && $rc3 == 3 && "$out3" == "${live}its token ~/lsk/server.token cannot be read: No such file or directory (ENOENT) (its process $$)."* \
   && $rc2 == 3 && "$out2" == "HUNG lsk-server on this host runs (pid $$) but does not answer; its last heartbeat was 30s ago."* ]] \
  && grep -q "lsk-ssh-gate DOWN peer='lsktest' ssh:10.0.0.9 request='ping': ${live}connection refused (ECONNREFUSED)" "$L/logs/errors.log" \
  && ! grep -q "not running" <<<"$out$out1$out3" \
  && pass "no answer with a fresh heartbeat of a live process: DOWN running but did not answer, why with its errno (query, push, token), logged; with an old one: HUNG" \
  || fail "fresh / old heartbeat: ($rc) $out | ($rc1) $out1 | ($rc3) $out3 | ($rc2) $out2"
LSK_BEAT_S=0.5 start_server
kill -9 "$SRV"; wait "$SRV" 2>/dev/null
out="$(G ping)"; rc=$?
[[ $rc == 3 && "$out" == "DOWN lsk-server is not running on this host: "* && -e "$L/server.beat" ]] && pass "a killed lsk-server (its heartbeat left): DOWN not running, never HUNG" \
  || fail "after kill -9 (exit $rc): $out"
LSK_BEAT_S=0.5 start_server
out="$(G ping)"; rc=$?
[[ $rc == 0 && "$out" == PONG* && "$(beat_pid)" == "$SRV" ]] && pass "restarted: it answers, its heartbeat names the new process" \
  || fail "restarted (exit $rc): $out"
unset LSK_GATE_HUNG_S

# 13. the protocol handshake (ROADMAP Step 2d), each pairing the gate sees. This SERVER announces its number, the lowest
# CLIENT number it serves and its features at the end of ping's answer and of help's last line; a CLIENT leads with
# v=<n>, which the gate takes off and lsk-server logs. A number below the lowest is refused before anything runs, but
# never for ping, help and update; no number at all is the baseline. The released SERVER takes v=<n> for a job it does
# not know: one line, exit 2, nothing run (the CLIENT's cue to send the request again without it).
pk() { awk -F= -v k="$1" '$1 == k { print $2 }' "$HERE/../PROTOCOL"; }
ann="protocol=$(pk SERVER_PROTOCOL) accepts=$(pk SERVER_ACCEPTS_MIN) features=$(pk SERVER_FEATURES)"
njobs() { find "$1/jobs" -name '*.json' 2>/dev/null | wc -l; }
out="$(G v=2 ping)"; rc=$?; help="$(G help | tail -1)"
[[ $rc == 0 && "$out" == "PONG "*" $ann" && "$help" =~ ^lsk-server\ commit\ [^\ ]+\ "$ann"$ ]] \
  && pass "the announcement: at the end of PONG and of help's last line ($ann)" \
  || fail "the announcement (exit $rc): $out | $help"
out="$(G v=2 stream gradle Slow assemble)"; rc=$?
if [[ $rc == 0 && "$out" == "STREAM "* && "$(tail -1 <<<"$out")" == "END "*" exit=0" ]] \
   && grep -qE "JOB start [^ ]+ gradle Slow assemble stream=[^ ]+ protocol=2$" "$L/logs/server.log"
then pass "the gate: v=2 taken off before the job's words; the job runs, server.log names protocol=2"
else fail "the gate with v=2 (exit $rc): $(head -1 <<<"$out") ... $(tail -1 <<<"$out") / $(grep 'JOB start' "$L/logs/server.log" | tail -1)"; fi
# a SERVER whose lowest CLIENT number is above this CLIENT's: a copy of the gate beside a PROTOCOL that says so
mkdir -p "$T/p3/server"; cp "$HERE/lsk-ssh-gate" "$T/p3/server/"
sed 's/^SERVER_ACCEPTS_MIN=.*/SERVER_ACCEPTS_MIN=3/' "$HERE/../PROTOCOL" > "$T/p3/PROTOCOL"
G3() { SSH_ORIGINAL_COMMAND="$*" SSH_CLIENT="10.0.0.9 5000 22" python3 -I -B "$T/p3/server/lsk-ssh-gate" lsktest; }
n0="$(njobs "$L")"; out="$(G3 v=2 stream gradle Slow assemble)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE protocol: this CLIENT speaks Lanstoke protocol 2; this SERVER (protocol $(pk SERVER_PROTOCOL)) serves CLIENTs of protocol 3 and later, so nothing ran. Update the CLIENT: CLIENT: lsk-client.sh update, or git pull in its clone (ping, help and update still work)" \
   && "$(njobs "$L")" == "$n0" ]] && pass "a CLIENT number below the SERVER's lowest: one REFUSE line naming the CLIENT to update, exit 2, no job" \
  || fail "the mismatch (exit $rc, jobs $n0 -> $(njobs "$L")): $out"
out1="$(G3 v=2 ping)"; rc1=$?; out2="$(G3 v=2 help | tail -1)"; out3="$(G3 v=2 update)"; out4="$(G3 jobs)"; rc4=$?
[[ $rc1 == 0 && "$out1" == PONG* && "$out2" == "lsk-server commit "* && "$out3" != *"REFUSE protocol"* \
   && $rc4 == 0 && "$out4" != REFUSE* ]] && pass "under a mismatch ping, help and update still answer; a request without a number is the baseline, served" \
  || fail "never refused (ping $rc1, jobs $rc4): $out1 | $out2 | ${out3:0:200} | $out4"
# v=<n> counts against no limit: a request of 4000 bytes, or of 60 words after stream, is served with it as without
long="$(python3 -I -c 'w = ["help"] + ["a" * 240] * 16; s = " ".join(w); print(s + " " + "b" * (4000 - len(s) - 1))')"
tasks=(); for i in $(seq 1 57); do tasks+=("t$i"); done
out1="$(G v=2 "$long")"; out2="$(G v=2 "${long}c")"; out3="$(G v=2 stream gradle Slow assemble "${tasks[@]}")"; rc3=$?
[[ ${#long} == 4000 && "$out1" != "REFUSE malformed request. usage:"* && "$out2" == "REFUSE malformed request. usage:"* \
   && $rc3 == 0 && "$(head -1 <<<"$out3")" == "STREAM "* ]] \
  && pass "v=<n> counts against neither limit: 4000 bytes and 60 words after it are served, one byte more refused" \
  || fail "limits with v= (${#long} bytes; gradle exit $rc3): ${out1:0:80} | ${out2:0:80} | $(head -1 <<<"$out3")"
out="$(G v=x ping)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE malformed request. jobs: "* ]] && pass "v=<not a number> is no protocol word: a job lsk-server does not know" \
  || fail "v=x (exit $rc): $out"
# the released SERVER (its gate, lsk-server and lsk-job, from git) on its own port and LSK_HOME
R="$T/rel"; RL="$R/home/lsk"
if git -C "$HERE/.." cat-file -e 2080034^{commit} 2>/dev/null; then
  mkdir -p "$R/code" "$RL/ws/lsktest/Slow"; cp "$L/ws/lsktest/Slow/gradlew" "$RL/ws/lsktest/Slow/"
  git -C "$HERE/.." archive 2080034 server | tar -C "$R/code" -xf -
  RP="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
  renv=(env -u LSK_SOCKET HOME="$R/home" LSK_HOME="$RL" LSK_PORT="$RP" LSK_CONF="$T/local.conf")
  "${renv[@]}" python3 -I -B "$R/code/server/lsk-server.py" >> "$R/server.out" 2>&1 & RSRV=$!
  RG() { "${renv[@]}" SSH_ORIGINAL_COMMAND="$*" SSH_CLIENT="10.0.0.9 5000 22" python3 -I -B "$R/code/server/lsk-ssh-gate" lsktest; }
  for _ in $(seq 1 50); do [[ "$(RG ping 2>/dev/null)" == PONG* ]] && break; sleep 0.1; done
  out="$(RG ping)"
  [[ "$out" == "PONG "* && "$out" != *protocol=* ]] && pass "the released SERVER: PONG without an announcement" || fail "released ping: $out"
  j0="$(grep -cs "JOB start" "$RL/logs/server.log")"; out="$(RG v=2 stream gradle Slow assemble)"; rc=$?
  [[ $rc == 2 && "$out" == "REFUSE malformed request. jobs: avd box cancel clean device events gradle help jobs log ping projects remove sdk status test update" \
     && "$(njobs "$RL")" == 0 && -z "$(find "$RL/events" -type f 2>/dev/null)" && "$(grep -cs "JOB start" "$RL/logs/server.log")" == "$j0" ]] \
    && pass "the released SERVER refuses a leading v=2 with one line, exit 2, before anything runs (no job, no event file, no JOB start)" \
    || fail "released, v=2 (exit $rc, $(njobs "$RL") jobs, events: $(find "$RL/events" -type f 2>/dev/null | tr '\n' ' '), $(grep -s "JOB start" "$RL/logs/server.log" | tail -1)): $out"
  out="$(RG stream gradle Slow assemble)"; rc=$?
  [[ $rc == 0 && "$(tail -1 <<<"$out")" == "END "*" exit=0" && "$(njobs "$RL")" == 1 ]] \
    && pass "the released SERVER: the same request without v=2 runs, once" || fail "released, no v= (exit $rc): $(tail -1 <<<"$out")"
  # its gate counts v=2 among a request's 60 words: one usage line, exit 2, before anything runs; without it, served
  j0="$(grep -cs "JOB start" "$RL/logs/server.log")"; out="$(RG v=2 stream gradle Slow assemble "${tasks[@]}")"; rc=$?
  [[ $rc == 2 && "$out" == "REFUSE malformed request. usage: ssh <host> <job> [args]   (try: help)" && "$(njobs "$RL")" == 1 \
     && "$(grep -cs "JOB start" "$RL/logs/server.log")" == "$j0" ]] \
    && pass "the released gate counts v=2 among 60 words: one usage line, exit 2, before anything runs (the CLIENT's cue too)" \
    || fail "released, 60 words with v= (exit $rc, $(njobs "$RL") jobs): $out"
  out="$(RG stream gradle Slow assemble "${tasks[@]}")"; rc=$?
  [[ $rc == 0 && "$(head -1 <<<"$out")" == "STREAM "* && "$(njobs "$RL")" == 2 ]] && pass "... and the same 60 words without v=2 are served" \
    || fail "released, 60 words without v= (exit $rc): $(head -1 <<<"$out") ... $(tail -1 <<<"$out")"
  kill "$RSRV" 2>/dev/null; wait "$RSRV" 2>/dev/null; RSRV=""
else echo "SKIP the released SERVER's pairing: no git history of commit 2080034 here (a copy from an archive)"; fi

# 14. follow (M-3 step 2): FOLLOWING <what>, then the change lines of a CLIENT's own running job, as its watcher writes
# them, to the RESULT line the job writes last; nothing while nothing changes. Here a watcher measures every 0.5 s
# (quiet after 2 s). A cut answer resumes from the bytes of the whole lines taken, and no line comes twice; a job that
# ended answers at once; another CLIENT's job is refused; a fifth follower of one CLIENT is refused in one line, also
# one of the same job, but a follower's own resume (its fid=) takes its place; a gate whose CLIENT went ends at once, and so does
# its follower; owner= follows a label's jobs until none runs, and reads nothing of a job id whose record went or is
# another CLIENT's; a job killed with -9 reads died; a quiet follower sends an empty line each LSK_FOLLOW_KEEPALIVE_S
kill "$SRV"; wait "$SRV" 2>/dev/null
LSK_WATCH_QUIET_S=2 start_server
mkdir -p "$L/ws/lsktest/Tasks"
printf '#!/bin/sh\ni=0\nwhile [ $i -lt 1000 ]; do i=$((i+1)); echo "> Task :app:t$i"; [ $((i %% 100)) = 0 ] && sleep 0.3; done\n[ -e "%s/tasks.hold" ] && sleep 15\necho BUILD SUCCESSFUL\n' \
  "$T" > "$L/ws/lsktest/Tasks/gradlew"
chmod +x "$L/ws/lsktest/Tasks/gradlew"
# started <kind>: the id of the job of that kind started after the last touch of $T/job.mark, once its record says
# running (a record an earlier section left running, its job killed with the lsk-server it ran under, is not it)
started() { local f; for _ in $(seq 1 50); do
              f="$(find "$L/jobs" -maxdepth 1 -name "*-$1-*.json" -newer "$T/job.mark" -exec grep -l '"status": "running"' {} + 2>/dev/null | sort | tail -1)"
              [[ -n "$f" ]] && { basename "$f" .json; return; }; sleep 0.1; done; echo none; }
ended() { for _ in $(seq 1 100); do [[ "$(job_state gradle)" == running ]] || return 0; sleep 0.2; done; }
req all gradle Tasks assemble > /dev/null                      # a run before: the task count the tenths are told against
touch "$T/job.mark"; STREAM=1 req 1 gradle Tasks assemble > /dev/null; fid="$(started gradle)"
out="$(G follow "$fid")"; rc=$?
c="$(cat "$L/jobs/$fid.changes")"
if [[ $rc == 0 && "$out" == "FOLLOWING $fid"$'\n'"$c" && "$(tail -1 <<<"$c")" == "RESULT $fid pass exit=0 "* \
      && $(tail -n +2 <<<"$out" | wc -l) -le 20 && -e "$L/ws/lsktest/_out/$fid/job.log" ]] \
   && grep -qE "^job $fid phase=build t=[0-9]+s tasks=0/~1000( eta~[0-9]+s)?$" <<<"$out" && grep -q "^job $fid tasks=1000/~1000 " <<<"$out"
then pass "follow through the gate: FOLLOWING, the job's change lines as written (its phases, its tenths), then the RESULT line it wrote last, its job.log in _out ($(wc -l <<<"$out") lines)"
else fail "follow (exit $rc):"; sed 's/^/     /' <<<"$out"; fi
out="$(req all follow "$fid")"
[[ "$out" == "FOLLOWING $fid"$'\n'"$c" ]] && pass "follow of a job that ended: all of it at once" || fail "follow, ended: $out"
touch "$T/job.mark"; STREAM=1 req 1 gradle Tasks assemble > /dev/null; fid="$(started gradle)"
req 150 follow "$fid" > "$T/f1"
# the whole change lines taken (after FOLLOWING): their bytes are the resume's from=
python3 -I -c 'import sys; d = open(sys.argv[1], "rb").read(); open(sys.argv[2], "wb").write(d[d.find(b"\n") + 1:d.rfind(b"\n") + 1])' \
  "$T/f1" "$T/f1part"
n="$(stat -c %s "$T/f1part")"; part="$(cat "$T/f1part")"
out2="$(req all follow "$fid" "from=$n")"
whole="$part"$'\n'"$(tail -n +2 <<<"$out2")"
if [[ $n -gt 0 && "$(head -1 <<<"$out2")" == "FOLLOWING $fid" && "$whole" == "$(cat "$L/jobs/$fid.changes")" \
      && "$(tail -1 <<<"$whole")" == "RESULT $fid pass "* && -z "$(sort <<<"$whole" | uniq -d)" ]]
then pass "follow cut after its first lines, then from=<bytes of the whole lines taken>: all of it, no line twice"
else fail "follow resumed from $n:"; sed 's/^/     /' <<<"$whole"; fi
out="$(req all follow "$fid" from=x)"; out2="$(req all follow 2026-x)"
[[ "$out" == "REFUSE usage: follow <job-id> [from=<byte>] [fid=<id>] | follow owner=<label> [from=<job-id>:<byte>]... [idle] [fid=<id>]" && "$out2" == "$out" ]] \
  && pass "follow: words it does not take: its usage, one line" || fail "follow usage: $out / $out2"
out="$(PEER=other req all follow "$fid")"; out2="$(req all follow 20991231-000000-gradle-1)"
[[ "$out" == "REFUSE job $fid is not yours" && "$out2" == "REFUSE no such job 20991231-000000-gradle-1 (job records are kept 14 days)" ]] \
  && pass "follow of another CLIENT's job, or of none: refused in one line" || fail "follow refusals: $out / $out2"
# four followers of a job that holds 15 s after its tasks; a fifth of another job or label: refused; each of the four
# gets its RESULT line, but the one a follow of the same job replaced at the limit
touch "$T/tasks.hold"
touch "$T/job.mark"; STREAM=1 req 1 gradle Tasks assemble > /dev/null; fid="$(started gradle)"
fl=()
for i in 1 2 3 4; do python3 -I -B "$T/req.py" all follow "$fid" "fid=000000000000000$i" > "$T/fol$i" & fl+=($!); done
for _ in $(seq 1 50); do (( $(grep -c "FOLLOW lsktest@ssh:10.0.0.9 $fid\$" "$L/logs/server.log") >= 4 )) && break; sleep 0.1; done
out="$(req all follow owner=zz)"
[[ "$out" == "REFUSE follow: this CLIENT has 4 followers already (watch, wait); one ends when its job ends" ]] \
  && pass "a fifth follower of one CLIENT, of what none of the four follows: refused in one line" || fail "a fifth follower: $out"
out="$(PEER=other2 req all follow owner=x)"
[[ "$out" == "FOLLOWING owner=x"$'\n'"no job of owner=x runs here now" ]] \
  && pass "... another CLIENT's follower is no fifth of this one's" || fail "other CLIENT's follower: $out"
# one of the four goes: its follower ends (the job goes on). A gate whose CLIENT goes (sshd closes its stdout) while
# the job prints nothing (its hold, after its stall line; a follow from the end of its lines): the gate ends, and so
# does its follower
gone() { grep -c "FOLLOW end lsktest@ssh:10.0.0.9 $fid.*: the client went away" "$L/logs/server.log"; }
kill "${fl[0]}"; wait "${fl[0]}" 2>/dev/null
for _ in $(seq 1 30); do [[ "$(gone)" == 1 ]] && break; sleep 0.1; done
[[ "$(gone)" == 1 ]] && pass "a follower whose CLIENT went ends; the CLIENT's count goes down" || fail "a follower's CLIENT went: $(gone) ended"
for _ in $(seq 1 100); do grep -q " stalled " "$L/jobs/$fid.changes" 2>/dev/null && break; sleep 0.1; done
python3 -I - "$HERE/lsk-ssh-gate" "$fid" "$T/gate.rc" "$(stat -c %s "$L/jobs/$fid.changes")" <<'EOF'
import os, subprocess, sys, time
env = dict(os.environ, SSH_ORIGINAL_COMMAND=f"follow {sys.argv[2]} from={sys.argv[4]}", SSH_CLIENT="10.0.0.9 5000 22")
p = subprocess.Popen([sys.executable, "-I", "-B", sys.argv[1], "lsktest"], stdout=subprocess.PIPE, env=env)
time.sleep(1)                           # it follows, and nothing comes
p.stdout.close()
t0 = time.monotonic()
try:
    p.wait(timeout=10)
except subprocess.TimeoutExpired:
    p.kill()
open(sys.argv[3], "w").write(f"{p.returncode} {time.monotonic() - t0:.1f}\n")
EOF
read -r grc gs < "$T/gate.rc"
for _ in $(seq 1 30); do [[ "$(gone)" == 2 ]] && break; sleep 0.1; done
if [[ "$grc" == 1 ]] && awk -v s="$gs" 'BEGIN { exit !(s < 3) }' && [[ "$(gone)" == 2 && "$(job_state gradle)" == running ]]
then pass "a follow whose CLIENT went, its job quiet: the gate ends in ${gs} s, then its follower (the job goes on)"
else fail "a follow whose CLIENT went: gate exit $grc after $gs s; $(grep 'FOLLOW end' "$L/logs/server.log" | tail -1)"; fi
# three left: a fourth of the same job (fid=...5); a fifth of it, another follower (fid=...6): refused, the four go on;
# then a resume of the second (its fid=...2): in that one's place (it ends, no RESULT), and the four end with the RESULT
python3 -I -B "$T/req.py" all follow "$fid" fid=0000000000000005 > "$T/fol5" & fl+=($!)
for _ in $(seq 1 50); do (( $(grep -c "FOLLOW lsktest@ssh:10.0.0.9 $fid\$" "$L/logs/server.log") >= 5 )) && break; sleep 0.1; done
out="$(req all follow "$fid" fid=0000000000000006)"
python3 -I -B "$T/req.py" all follow "$fid" fid=0000000000000002 > "$T/fol7" & fl+=($!)
repl() { grep -c "FOLLOW end lsktest@ssh:10.0.0.9 $fid: its resume took its place (the same fid)" "$L/logs/server.log"; }
for _ in $(seq 1 50); do [[ "$(repl)" == 1 ]] && break; sleep 0.1; done
wait "${fl[@]:1}"; rm -f "$T/tasks.hold"
r() { [[ "$(tail -1 "$T/fol$1")" == "RESULT $fid pass "* ]]; }
if [[ "$out" == "REFUSE follow: this CLIENT has 4 followers already (watch, wait); one ends when its job ends" && "$(repl)" == 1 ]] \
   && ! r 2 && [[ "$(head -1 "$T/fol2")" == "FOLLOWING $fid" ]] && r 3 && r 4 && r 5 && r 7
then pass "a fifth follower of a job four follow: refused; a follower's own resume (its fid=): in its place (that one ends, no RESULT); the four end with the RESULT line"
else fail "followers at the limit: $out; $(repl) replaced; $(tail -qn1 "$T"/fol[23457] | tr '\n' '|')"; fi
# owner=: a label's jobs until none runs; a label with none running: one line
touch "$T/job.mark"; req 1 gradle owner=fol Tasks assemble > /dev/null; fid="$(started gradle)"
out="$(req all follow owner=fol)"
[[ "$(tail -2 <<<"$out")" == "RESULT $fid pass "*$'\n'"no job of owner=fol runs here now" && "$(head -1 <<<"$out")" == "FOLLOWING owner=fol" \
   && "$(sed -n 2p <<<"$out")" == "job $fid "* && "$(job_state gradle)" == pass ]] \
  && pass "follow owner=<label>: that label's running build, to its RESULT, then a line that none runs" || fail "follow owner=: $out"
out="$(req all follow owner=fol)"
[[ "$out" == "FOLLOWING owner=fol"$'\n'"no job of owner=fol runs here now" ]] \
  && pass "follow owner=<label> with none running: one line after FOLLOWING" || fail "owner=, none: $out"
out="$(req all follow owner=fol "from=$fid:0")"
[[ "$out" == "FOLLOWING owner=fol"$'\n'"$(cat "$L/jobs/$fid.changes")"$'\n'"no job of owner=fol runs here now" ]] \
  && pass "follow owner=<label> from=<job-id>:<byte>: a job of it that ended meanwhile is told to its end" || fail "owner= from=: $out"
# another CLIENT's change lines, its record moved aside (broken) or pruned while its change file stays, or its record
# there: a from= of its id under owner= reads nothing of it
vid=20261220-101010-gradle-424242
echo "job $vid stalled quiet=10m0s phase=build last=another CLIENT's output" > "$L/jobs/$vid.changes"
echo '{"id": "'"$vid"'", "peer": "other", "status": "running", "pid": 1}' > "$L/jobs/$vid.json.broken"
out="$(req all follow owner=x "from=$vid:0")"
cp "$L/jobs/$vid.json.broken" "$L/jobs/$vid.json"
out2="$(req all follow owner=x "from=$vid:0")"
rm -f "$L/jobs/$vid.json" "$L/jobs/$vid.json.broken" "$L/jobs/$vid.changes"
[[ "$out" == "FOLLOWING owner=x"$'\n'"no job of owner=x runs here now" && "$out2" == "$out" ]] \
  && pass "follow owner= from=<another CLIENT's job>: nothing of it, its record gone or there" || fail "owner= from= another's: $out / $out2"
touch "$T/tasks.hold"
touch "$T/job.mark"; STREAM=1 req 1 gradle Tasks assemble > /dev/null; fid="$(started gradle)"
sleep 1; kill -9 "$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' "$L/jobs/$fid.json")"
out="$(timeout 20 python3 -I -B "$T/req.py" all follow "$fid")"; rm -f "$T/tasks.hold"
[[ "$(tail -1 <<<"$out")" == "job $fid died: its lsk-job ended without a verdict (killed, or the host restarted); lsk-client.sh log $fid" ]] \
  && pass "follow of a job killed with -9: died, and the answer ends" || fail "follow, died: $(tail -2 <<<"$out")"
# a quiet follower sends an empty line each LSK_FOLLOW_KEEPALIVE_S (1 here), through the gate
kill "$SRV"; wait "$SRV" 2>/dev/null
LSK_WATCH_QUIET_S=2 LSK_FOLLOW_KEEPALIVE_S=1 start_server
touch "$T/tasks.hold"
touch "$T/job.mark"; STREAM=1 req 1 gradle Tasks assemble > /dev/null; fid="$(started gradle)"
for _ in $(seq 1 100); do grep -q "tasks=1000/~1000" "$L/jobs/$fid.changes" 2>/dev/null && break; sleep 0.1; done
out="$(python3 -I - "$HERE/lsk-ssh-gate" "$fid" "$(stat -c %s "$L/jobs/$fid.changes")" <<'EOF'
import os, select, subprocess, sys, time
env = dict(os.environ, SSH_ORIGINAL_COMMAND=f"follow {sys.argv[2]} from={sys.argv[3]}", SSH_CLIENT="10.0.0.9 5000 22")
p = subprocess.Popen([sys.executable, "-I", "-B", sys.argv[1], "lsktest"], stdout=subprocess.PIPE, env=env)
got, end = b"", time.monotonic() + 3.6
while time.monotonic() < end:
    if select.select([p.stdout], [], [], 0.2)[0]:
        b = os.read(p.stdout.fileno(), 65536)
        if not b:
            break
        got += b
p.kill(); p.wait()
print(repr(got))
EOF
)"
rm -f "$T/tasks.hold"
python3 -I -c 'import ast, sys; g = ast.literal_eval(sys.argv[1]); h = b"FOLLOWING " + sys.argv[2].encode() + b"\n"
ls = g[len(h):].split(b"\n")[:-1]
sys.exit(0 if g.startswith(h) and ls.count(b"") >= 2 and all(not x or b" stalled " in x or b" late " in x for x in ls) else 1)' "$out" "$fid" \
  && pass "a follower with nothing to say: an empty line each LSK_FOLLOW_KEEPALIVE_S, through the gate" || fail "keepalive: $out"

# 15. M-11: follow owner=<label> ends at the label's last job, as before, an AVD of the label up or not. With the word
# idle (a CLIENT that prints them): an AVD of the label within the lead before its idle stop, from the reaper's note
# (emus/warned/<avd>.json), said once, the minutes as they are now; at the end, each AVD of the label still up that
# this follow did not warn of: how long it runs. A follow without idle (an older CLIENT) gets neither, and takes no
# warning away from one with it. A note the AVD's state no longer fits (a use or a keep since): no warning, its time
# from its last use and the idle limit; another CLIENT's AVD of that label: nothing of it
avd_plant() {   # avd_plant <avd> <peer> <pid> <minutes unused> [note]: its state, as lsk-job writes it, and the reaper's note
  python3 -I - "$L/emus" "$@" <<'EOF'
import json, sys, time
from pathlib import Path
emus, avd, peer, pid, idle = Path(sys.argv[1]), sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
s = Path(f"/proc/{pid}/stat").read_text(); ticks = int(s[s.rindex(")") + 2:].split()[19])
now = time.time(); used = now - idle * 60
d = {"avd": avd, "peer": peer, "owner": "kw", "pid": pid, "ticks": ticks, "serial": "emulator-5594",
     "boot_id": Path("/proc/sys/kernel/random/boot_id").read_text().strip(), "started": 1.0e9 + pid, "last_used": used}
(emus / "warned").mkdir(parents=True, exist_ok=True)
(emus / f"{avd}.json").write_text(json.dumps(d))
if sys.argv[6:] == ["note"]:      # as the reaper writes it (LSK_EMU_IDLE_MIN 60: a lead of 10 min)
    (emus / "warned" / f"{avd}.json").write_text(json.dumps({**{k: d[k] for k in ("avd", "peer", "owner", "started",
        "last_used")}, "kept_until": None, "stop_at": used + 3600, "held": None, "grace": None, "limit_s": 3600,
        "lead_s": 600, "time": now}))
EOF
}
sleep 300 & kpid=$!
avd_plant PipeKeep lsktest "$kpid" 55 note
END="no job of owner=kw runs here now"
old="$(timeout 20 python3 -I -B "$T/req.py" all follow owner=kw | grep -v '^$')"
new1="$(timeout 20 python3 -I -B "$T/req.py" all follow owner=kw idle | grep -v '^$')"
new2="$(timeout 20 python3 -I -B "$T/req.py" all follow owner=kw idle | grep -v '^$')"
if [[ "$old" == "FOLLOWING owner=kw"$'\n'"$END" \
      && "$new1" == "FOLLOWING owner=kw"$'\n'"avd PipeKeep idle=55m stops-in=5m (avd keep PipeKeep)"$'\n'"$END" \
      && "$new2" == "FOLLOWING owner=kw"$'\n'"avd PipeKeep runs, stops-in=5m (avd keep PipeKeep; watch mine again before then)"$'\n'"$END" ]]
then pass "follow owner=<label>: ends at once with no job, its AVD up; with idle: the AVD about to idle out said once (its minutes now), then a second follower told how long it runs; without idle: neither, and the warning not taken"
else fail "follow owner= and an AVD's idle stop: $old / $new1 / $new2"; fi
avd_plant PipeKeep lsktest "$kpid" 1                  # a keep since: its last use moved, the note is stale
sleep 300 & opid=$!
avd_plant OtherKeep other "$opid" 55 note
mine="$(timeout 20 python3 -I -B "$T/req.py" all follow owner=kw idle | grep -v '^$')"
theirs="$(PEER=other timeout 20 python3 -I -B "$T/req.py" all follow owner=kw idle | grep -v '^$')"
kill "$kpid" "$opid"; wait "$kpid" "$opid" 2>/dev/null
rm -f "$L/emus/PipeKeep.json" "$L/emus/OtherKeep.json" "$L/emus/warned/PipeKeep.json" "$L/emus/warned/OtherKeep.json"
if [[ "$mine" == "FOLLOWING owner=kw"$'\n'"avd PipeKeep runs, stops-in=59m (avd keep PipeKeep; watch mine again before then)"$'\n'"$END" \
      && "$theirs" == "FOLLOWING owner=kw"$'\n'"avd OtherKeep idle=55m stops-in=5m (avd keep OtherKeep)"$'\n'"$END" ]]
then pass "follow owner=<label> idle: a note its AVD's state no longer fits (a keep since): no warning, its time from the use and the limit; another CLIENT's AVD of that label: nothing of it (that CLIENT's own follower is told)"
else fail "follow owner= idle, a stale note or another CLIENT's: $mine / $theirs"; fi
# two AVDs of the label up, neither in its warning's lead: one line, the one that stops first and how many more
sleep 300 & apid=$!; sleep 300 & bpid=$!
avd_plant PipeA lsktest "$apid" 20 note; avd_plant PipeB lsktest "$bpid" 30 note
two="$(timeout 20 python3 -I -B "$T/req.py" all follow owner=kw idle | grep -v '^$')"
kill "$apid" "$bpid"; wait "$apid" "$bpid" 2>/dev/null
rm -f "$L/emus/PipeA.json" "$L/emus/PipeB.json" "$L/emus/warned/PipeA.json" "$L/emus/warned/PipeB.json"
if [[ "$two" == "FOLLOWING owner=kw"$'\n'"avd PipeB runs, stops-in=30m, +1 more (avd keep PipeB; state; watch mine again before then)"$'\n'"$END" ]]
then pass "follow owner=<label> idle: two AVDs of the label still up: one line at the end (the one that stops first, +1 more), then the last line"
else fail "follow owner= idle, two AVDs up: $two"; fi

# 16. M-16: lsk-server.sh state, the SERVER user's view of every CLIENT, is never a CLIENT's: lsk-server and the gate
# started with LSK_SERVER_VIEW=1 in their environment (a SERVER user's shell that had it) still answer each CLIENT with
# its own lines only; lsk-server.sh state lists both CLIENTs' jobs with their projects; lsk-server.sh stop writes the
# same lines into server.log once, within its few seconds
kill "$SRV"; wait "$SRV" 2>/dev/null
printf 'LSK_MAX_GRADLE=4\nLSK_GRADLE_MIN_MB=1\n' >> "$T/local.conf"     # both builds at once, beside any left (the last section)
LSK_SERVER_VIEW=1 start_server
mkdir -p "$L/ws/lsktest/HeldA" "$L/ws/otherpeer/HeldB"
for p in lsktest/HeldA otherpeer/HeldB; do
  printf '#!/usr/bin/env bash\necho "held 1"\nfor i in $(seq 1 600); do [[ -e "%s/m16.release" ]] && break; sleep 0.1; done\necho "BUILD SUCCESSFUL"\n' \
    "$T" > "$L/ws/$p/gradlew"; chmod +x "$L/ws/$p/gradlew"
done
req all gradle owner=pipe-a HeldA assemble > /dev/null & M16A=$!
PEER=otherpeer req all gradle owner=pipe-b HeldB assemble > /dev/null & M16B=$!
for _ in $(seq 1 300); do
  [[ "$(grep -ls '"Held[AB]"' "$L"/jobs/*-gradle-*.json 2>/dev/null | wc -l)" == 2 ]] && break; sleep 0.1
done
mine="$(LSK_SERVER_VIEW=1 G state)"; theirs="$(PEER=otherpeer req all state)"
GV() { LSK_SERVER_VIEW=1 SSH_ORIGINAL_COMMAND="$*" SSH_CLIENT="10.0.0.9 5000 22" python3 -I -B "$HERE/lsk-ssh-gate" otherpeer; }
theirs2="$(GV state)"
if [[ "$mine" == *HeldA* && "$mine" != *HeldB* && "$mine" != *otherpeer* && "$mine" != *client=* \
      && "$mine" == *"other CLIENTs: 1 job running"* && "$theirs$theirs2" == *HeldB* && "$theirs$theirs2" != *HeldA* \
      && "$theirs$theirs2" != *lsktest* && "$theirs$theirs2" != *pipe-a* ]]
then pass "M-16: lsk-server and the gate run with LSK_SERVER_VIEW=1 in their environment: each CLIENT's state is its own lines alone, another CLIENT's work a count"
else fail "M-16: a CLIENT's state with LSK_SERVER_VIEW in the server's environment: $mine | $theirs | $theirs2"; fi
direct="$(LSK_PEER=otherpeer LSK_SERVER_VIEW=1 python3 -I -B "$HERE/lsk-job" state)"; rc=$?
[[ $rc == 2 && "$direct" == "REFUSE LSK_SERVER_VIEW is lsk-server.sh state's, for this host's own user only" ]] \
  && pass "M-16: lsk-job refuses LSK_SERVER_VIEW for any peer but this host's own user" \
  || fail "M-16: lsk-job with LSK_SERVER_VIEW as a CLIENT (exit $rc): $direct"
sv="$(bash "$HERE/lsk-server.sh" state)"; rc=$?
if [[ $rc == 0 && "$sv" =~ (^|$'\n')job\ [0-9-]+-gradle-[0-9]+\ client=lsktest\ project=HeldA\ running,.*owner=pipe-a \
      && "$sv" =~ (^|$'\n')job\ [0-9-]+-gradle-[0-9]+\ client=otherpeer\ project=HeldB\ running,.*owner=pipe-b \
      && "$sv" == *$'\n'"queue gradle "* && "$sv" != *"cursor:"* && "$sv" != *"other CLIENTs"* \
      && "$(wc -l <<<"$sv")" -le 40 && "$(wc -c <<<"$sv")" -le 5000 ]]
then pass "M-16: lsk-server.sh state lists both CLIENTs' running jobs, each with its CLIENT, project and label, then the queue; no header, no cursor"
else fail "M-16: lsk-server.sh state (exit $rc): $sv"; fi
echo "$SRV" > "$L/server.pid"; n0="$(grep -c 'at stop, what ran' "$L/logs/server.log")"
t0=$SECONDS; so="$(bash "$HERE/lsk-server.sh" stop 2>&1)"; took=$((SECONDS - t0))
wait "$SRV" 2>/dev/null; SRV=""
snap="$(awk '/at stop, what ran/ { s = "" } { s = s $0 "\n" } END { printf "%s", s }' "$L/logs/server.log")"
if [[ "$so" == stopped && $took -le 6 && "$(grep -c 'at stop, what ran' "$L/logs/server.log")" == $((n0 + 1)) \
      && "$snap" == *"STATE job "*" client=lsktest project=HeldA running,"* \
      && "$snap" == *"STATE job "*" client=otherpeer project=HeldB running,"* && "$snap" == *" stopped"* ]]
then pass "M-16: lsk-server.sh stop: what ran for every CLIENT is in server.log once, the stop within ${took}s"
else fail "M-16: the stop's snapshot ($so, ${took}s): $snap"; fi

# 17. M-19: lsk-server.sh view, the SERVER user's live status page (lib/lsk-view.py): a process of its own on 127.0.0.1
# only, 403 without the token of its URL, nice 19; it reads nothing while no page is connected, all-CLIENTs state at
# most once per 5 s however many pages, and it ends LSK_VIEW_IDLE_MIN after the last page closed. The two held builds
# of section 16 still run, so its state has lines
vg() {   # <url> [<Host header>]: the HTTP status and the security headers; "refused" with no connection
  python3 -I -B -c 'import sys, urllib.request, urllib.error
q = urllib.request.Request(sys.argv[1], headers={"Host": sys.argv[2]} if len(sys.argv) > 2 else {})
try:
    r = urllib.request.urlopen(q, timeout=5)
except urllib.error.HTTPError as e:
    r = e
except OSError:
    print("refused"); sys.exit()
h = r.headers
print(r.status, h.get("X-Frame-Options"), h.get("Referrer-Policy"), h.get("Cache-Control"), h.get("Content-Security-Policy"))' "$@"
}
vstats() { python3 -I -B -c 'import json, sys, urllib.request
d = json.load(urllib.request.urlopen(sys.argv[1], timeout=5)); print(d["pages"], d["asked"].get("state", 0))' "${VU/\/?t=/\/stats?t=}"; }
vpage() {   # <seconds>: a page's event stream held that long, in the background (VPIDS)
  python3 -I -B -c 'import sys, time, urllib.request
r = urllib.request.urlopen(sys.argv[1], timeout=30); end = time.time() + float(sys.argv[2])
while time.time() < end and r.readline():
    pass' "${VU/\/?t=/\/events?t=}" "$1" > /dev/null 2>&1 & VPIDS+=($!)
}
v1="$(LSK_VIEW_IDLE_MIN=0.15 bash "$HERE/lsk-server.sh" view 2>&1)"; rc=$?; v2="$(bash "$HERE/lsk-server.sh" view 2>&1)"
VU="$(sed -nE 's#^view (http://127\.0\.0\.1:[0-9]+/\?t=[A-Za-z0-9_-]{32}) \(not opened\)$#\1#p' <<<"$v1")"
VPORT="${VU#http://127.0.0.1:}"; VPORT="${VPORT%%/*}"
VPID="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' "$L/view.json" 2>/dev/null)"
if [[ $rc == 0 && -n "$VU" && "$v2" == "$v1" && "$(awk '{ print $19 }' "/proc/$VPID/stat" 2>/dev/null)" == 19 \
      && "$(tr '\0' ' ' < "/proc/$VPID/cmdline" 2>/dev/null)" == *"lib/lsk-view.py serve server "* ]]
then pass "M-19: lsk-server.sh view: one line with its URL; run again, the same page; a process of its own (lsk-view.py), nice 19"
else fail "M-19: lsk-server.sh view (exit $rc): $v1 | $v2 | pid $VPID"; fi
hp="$(printf '%04X' "$VPORT")"
listen="$(awk -v p=":$hp" '$4 == "0A" && substr($2, length($2) - 4) == p { print $2 }' /proc/net/tcp /proc/net/tcp6 2>/dev/null)"
[[ "$listen" == "0100007F:$hp" && "$(vg "http://127.0.0.2:$VPORT/?t=${VU#*t=}")" == refused ]] \
  && pass "M-19: the page listens on 127.0.0.1 only: its one socket; another address of this host is refused" \
  || fail "M-19: the page's socket: '$listen'"
ok="$(vg "$VU")"; no="$(vg "http://127.0.0.1:$VPORT/")"; wrong="$(vg "${VU}x")"; host="$(vg "$VU" "rebound.example.com:$VPORT")"
ev="$(vg "http://127.0.0.1:$VPORT/events")"; st="$(vg "http://127.0.0.1:$VPORT/stats")"
[[ "$ok" == "200 DENY no-referrer no-store default-src 'none'; script-src 'sha256-"*"connect-src 'self';"* \
   && "$no" == 403* && "$wrong" == 403* && "$host" == 403* && "$ev" == 403* && "$st" == 403* ]] \
  && pass "M-19: 403 without the token, with a wrong one or for another Host, on every path; the page: strict CSP, DENY, no-referrer, no-store" \
  || fail "M-19: the token and headers: $ok | $no | $wrong | $host | $ev | $st"
sleep 2
[[ "$(vstats)" == "0 0" ]] && pass "M-19: no page connected: no state asked" || fail "M-19: state asked with no page: $(vstats)"
# the bound counts from the first page's connection to the last one's end, as measured here (a loaded machine starts
# the three pages' processes late)
t0="$(date +%s%N)"; VPIDS=(); for i in 1 2 3; do vpage 12; done; sleep 6; during="$(vstats)"; wait "${VPIDS[@]}"
after="$(vstats)"; t1="$(date +%s%N)"; n="${after#* }"; most=$(( (t1 - t0) / 5000000000 + 1 ))
[[ "$during" == "3 "* && $n -ge 1 && $n -le $most ]] \
  && pass "M-19: three pages for 12 s: state asked $n times (once per 5 s at most, whatever the number of pages: $most at most in $(( (t1 - t0) / 1000000 )) ms)" \
  || fail "M-19: three pages: $during, then $after (at most $most in $(( (t1 - t0) / 1000000 )) ms)"
sleep 3; a="$(vstats)"; sleep 4; b="$(vstats)"
[[ "$a" == "0 "* && "$b" == "$a" ]] && pass "M-19: the pages closed: nothing more asked" || fail "M-19: after the pages closed: $a then $b"
for _ in $(seq 1 60); do kill -0 "$VPID" 2>/dev/null || break; sleep 0.25; done
vs="$(bash "$HERE/lsk-server.sh" view status 2>&1)"; vu="$(bash "$HERE/lsk-server.sh" view url 2>&1)"; rc=$?
if ! kill -0 "$VPID" 2>/dev/null && [[ "$vs" == "view: not running" && $rc == 1 && ! -e "$L/view.json" ]]
then pass "M-19: the page's process ends by itself LSK_VIEW_IDLE_MIN after the last page closed"
else fail "M-19: the idle end: $vs | $vu (exit $rc)"; fi
bash "$HERE/lsk-server.sh" view > /dev/null 2>&1; VPID="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' "$L/view.json" 2>/dev/null)"
vs="$(bash "$HERE/lsk-server.sh" view stop 2>&1)"
! kill -0 "$VPID" 2>/dev/null && [[ "$vs" == "view: stopped" ]] && pass "M-19: lsk-server.sh view stop ends it" \
  || { kill "$VPID" 2>/dev/null; fail "M-19: view stop: $vs"; }
touch "$T/m16.release"; wait "$M16A" "$M16B" 2>/dev/null

echo "$fails failed"
[[ $fails == 0 ]]
