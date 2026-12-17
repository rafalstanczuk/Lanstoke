#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# Tests of the request pipe: the real lsk-server.py on a free 127.0.0.1 port, a temp LSK_HOME, lsk-job
# with a fake project (no SDK, emulator, SSH or box). A CLIENT that goes away mid-stream must never
# stop a job. Prints PASS/FAIL per check.   bash server/tests/pipe-test.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
SRV=""
cleanup() {   # the server, and every job it started (each in its own session), then the files
  [[ -n "$SRV" ]] && kill "$SRV" 2>/dev/null
  [[ -f "$T/upd/home/lsk/server.pid" ]] && kill "$(cat "$T/upd/home/lsk/server.pid")" 2>/dev/null   # section 10's
  [[ -n "${VIEW:-}" ]] && kill "$VIEW" 2>/dev/null                                                  # its log viewer
  for f in "$T"/home/lsk/jobs/*.json "$T"/upd/home/lsk/jobs/*.json; do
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
token = open(os.path.join(os.environ["LSK_HOME"], "server.token")).read().strip()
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
if answers_again "$old" && [[ "$(ureq help | tail -1)" == "lsk-server commit $v2" ]]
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

echo "$fails failed"
[[ $fails == 0 ]]
