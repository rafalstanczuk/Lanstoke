#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# Tests of lsk-client.sh without a server: fake ssh, ssh-keyscan and rsync on PATH, a fake HOME
# with a pinned host key. Nothing leaves this machine and the real ~/.ssh is never read or written
# (every ssh tool call in lsk-client.sh names its files). Prints PASS/FAIL per check.
#   bash client/tests/client-test.sh
set -u
CLI="$(cd "$(dirname "$0")/.." && pwd)/lsk-client.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home/.ssh"
echo "srv-lsk ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE" > "$T/home/.ssh/known_hosts"

cat > "$T/bin/ssh-keyscan" <<'EOF'
#!/usr/bin/env bash
# KEYSCAN_SLOW=1: a slow link, no answer within 3 s (-T 3); KEYSCAN_NONE=1: no SERVER there at all
echo "$*" >> "$(dirname "$0")/keyscan.calls"
[[ -n "${KEYSCAN_NONE:-}" ]] && exit 0
[[ -n "${KEYSCAN_SLOW:-}" && " $* " == *" -T 3 "* ]] && exit 0
echo "${@: -1} ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE"
EOF
# fake nc: port 22 answers on 10.9.9.9 only (the scan of the /24 finds nothing else)
cat > "$T/bin/nc" <<'EOF'
#!/usr/bin/env bash
[[ " $* " == *" 10.9.9.9 "* ]]
EOF
# fake ssh: the last word names a scenario; prints what the server would, exits like ssh would
cat > "$T/bin/ssh" <<'EOF'
#!/usr/bin/env bash
id=20261210-101010-gradle-42
echo "${@: -5}" >> "$(dirname "$0")/ssh.calls"
[[ " $* " == *" ControlMaster=auto "* ]] && mux=1 || mux=0
echo "$mux ${@: -1}" >> "$(dirname "$0")/mux.calls"
case "${@: -1}" in
  s-pass)    printf '%s\n' "ACK $id started" "> Task :app:build" "RESULT $id pass exit=0 3s" "detail: _out/$id/";;
  s-fail)    printf '%s\n' "ACK $id started" "RESULT $id fail exit=1 3s" "detail: _out/$id/";;
  s-aborted) printf '%s\n' "ACK $id started" "RESULT $id aborted cancelled" "detail: _out/$id/";;
  s-refuse)  printf '%s\n' "REFUSE busy: srv/avd:x in local use: emulator qemu pid 1";;
  s-refused-after-ack)
             printf '%s\n' "ACK $id started" "REFUSE busy: srv/gradle in local use" \
                           "RESULT $id aborted refused: busy: srv/gradle in local use" "detail: _out/$id/";;
  s-log-words)
             printf '%s\n' "ACK $id started" "REFUSE appears in a build log" "RESULT not-an-id fail" \
                           "RESULT $id pass exit=0 1s" "detail: _out/$id/";;
  s-refuse-mid) printf '%s\n' "REFUSE appears in a log line" "still running" "done";;
  s-crash)   printf '%s\n' "ERROR lsk-job failed: ValueError('x'); the traceback is logged in /srv/lsk/logs/errors.log on srv";;
  s-crash-start) printf '%s\n' "ERROR lsk-job crashed: OSError(28); the traceback is logged in logs/errors.log on srv";;
  s-dev-pass) printf '%s\n' "ok" "RESULT device tap pass exit=0";;
  s-dev-fail) printf '%s\n' "error: device offline" "RESULT device tap fail exit=1";;
  s-sdk-pass) printf '%s\n' "done" "RESULT sdk install platforms/android-36 pass";;
  s-sdk-fail) printf '%s\n' "Failed to find package" "RESULT sdk install platforms/android-99 fail";;
  screenshot) id=20261210-101010-screenshot-7
             printf '%s\n' "saved _out/$id/screen.png (100 bytes)" "RESULT $id pass exit=0" "detail: _out/$id/";;
  s-slow-pass) sleep 2; printf '%s\n' "ACK $id started" "RESULT $id pass exit=0 3s";;
  s-slow-fail) sleep 2; printf '%s\n' "ACK $id started" "RESULT $id fail exit=1 3s";;
  s-down)    echo "DOWN lsk-server is not running on this host: it was stopped (lsk-server.sh stop) or never started. Ask the SERVER's user to start it (SERVER: server/lsk-server.sh start)"; exit 3;;
  s-unreach) echo "ssh: connect to host 10.9.9.9 port 22: No route to host" >&2; exit 255;;
  # a resumable answer cut mid-line, then its rest asked for with events <id> from=<bytes>
  s-drop)    printf 'STREAM 20261212-101010-rabc123\nACK %s started\n> Task :ap' "$id"; exit 255;;
  # the same, cut inside its END line: the job's output is all here
  s-drop-end) printf 'STREAM 20261212-101010-rdef456\nACK %s started\nRESULT %s pass exit=0 3s\nEND 20261212-101010-rde' "$id" "$id"; exit 255;;
  from=*)    echo "${@: -3}" >> "$(dirname "$0")/from.calls"
             if [[ "${@: -2:1}" == *-rdef456 ]]; then echo "END 20261212-101010-rdef456 exit=0"; exit 0; fi
             printf 'p:build\nRESULT %s pass exit=0 3s\nEND 20261212-101010-rabc123 exit=0\n' "$id";;
  # a SERVER from before resumable answers: it does not know the word "stream"
  s-old)     if [[ " $* " == *" stream "* ]]; then
               echo "REFUSE malformed request. jobs: box cancel clean device gradle help jobs log ping projects sdk status test"; exit 2
             fi
             printf '%s\n' "ACK $id started" "RESULT $id pass exit=0 1s";;
  # a shared connection whose sshd allows no more sessions (MaxSessions)
  s-mux-refused) if [[ $mux == 1 ]]; then
               echo "mux_client_request_session: session request failed: Session open refused by peer" >&2; exit 255
             fi
             printf '%s\n' "ok" "RESULT device tap pass exit=0";;
  # a query whose first connection fails before any answer
  jobs)      if [[ ! -e "$(dirname "$0")/jobs.once" ]]; then : > "$(dirname "$0")/jobs.once"; exit 255; fi
             echo "no jobs";;
  # update: update.mode off|moved|(none: up to date); the SERVER's commit in srv.at
  update)    at="$(cat "$(dirname "$0")/srv.at" 2>/dev/null || echo 0000000)"
             case "$(cat "$(dirname "$0")/update.mode" 2>/dev/null)" in
               off)   echo "REFUSE update from a CLIENT is off on srv: its user runs server/install.sh update there";;
               moved) printf '%s\n' "updated srv from 1111111 to $at (2 commit(s) of origin/main):" \
                        "lsk-server restarts in 2 s with the new code" "lsk-server commit $at";;
               *)     printf '%s\n' "already at $at, the newest commit of origin/main: nothing to do" "lsk-server commit $at";;
             esac;;
  help)      echo "jobs on this host (plain words only):"; echo "lsk-server commit $(cat "$(dirname "$0")/srv.at" 2>/dev/null || echo 0000000)";;
  status)    printf '%s\n' "capacity: cpus 4" "lsk-server: running since 2026-12-12 14:05:57 (pid 4242)" \
               "update from CLIENTs: on (lsk-client.sh update takes what is pushed)";;
  s-unknown) echo "REFUSE malformed request. jobs: avd box cancel clean device gradle help jobs log ping projects sdk status test";;
  # a SERVER from before the job update
  update-old) echo "REFUSE malformed request. jobs: avd box cancel clean device events gradle help jobs log ping projects sdk status test";;
  *)         echo "PONG srv";;
esac
EOF
# fake rsync: "_in/onefile/" behaves like a file (Not a directory), anything else like a dir
cat > "$T/bin/rsync" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$(dirname "$0")/rsync.calls"
src="${@: -2:1}"; dst="${@: -1}"
case "$dst" in *:*) echo "Number of regular files transferred: 1"; exit 0;; esac    # an upload (push, install)
case "$src" in
  *:_in/onefile/) echo "rsync: [sender] change_dir \"/ws/_in/onefile\" failed: Not a directory (20)" >&2; exit 23;;
  *:_in/onefile)  echo content > "$dst/onefile";;
  *:missing/)     echo "rsync: link_stat \"/ws/missing\" failed: No such file or directory (2)" >&2; exit 23;;
  *)              mkdir -p "$dst"; echo dir > "$dst/from-dir";;
esac
EOF
chmod +x "$T/bin/"*

fails=0
C() { HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
      LSK_SSH_KEY="$T/home/.ssh/none" bash "$CLI" "$@"; }
check() {  # check <name> <expected exit> <job word>
  local out rc; out="$(C "$3" 2>&1)"; rc=$?
  if [[ "$rc" == "$2" ]]; then echo "PASS $1"; else echo "FAIL $1 (exit $rc, want $2)"; echo "$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
}
check "pass -> 0"                                  0 s-pass
check "fail -> 1"                                  1 s-fail
check "aborted -> 1"                               1 s-aborted
check "refused, no job -> 2"                       2 s-refuse
check "refused after ACK (aborted refused:) -> 2"  2 s-refused-after-ack
check "REFUSE/RESULT words inside a log don't count" 0 s-log-words
check "REFUSE not on the last line doesn't count"  0 s-refuse-mid
check "a crash on the SERVER (ERROR lsk-job failed) -> 1" 1 s-crash
check "a crash while lsk-job starts -> 1"          1 s-crash-start
check "server not running (gate exit 3) -> 3"      3 s-down
check "unreachable (ssh exit 255) -> 255"          255 s-unreach
check "plain job (ping) -> 0"                      0 ping
check "device action passed -> 0"                  0 s-dev-pass
check "device action failed (no job id) -> 1"      1 s-dev-fail
check "sdk install passed -> 0"                    0 s-sdk-pass
check "sdk install failed (no job id) -> 1"        1 s-sdk-fail

# P-1 step 2: a dropped answer is resumed from the bytes already here; the frame lines are not shown
out="$(LSK_RESUME_NAP=0 C s-drop 2>/dev/null)"; rc=$?
n="$(printf 'STREAM 20261212-101010-rabc123\nACK 20261210-101010-gradle-42 started\n> Task :ap' | wc -c | tr -d ' ')"
want="$(printf '%s\n' "ACK 20261210-101010-gradle-42 started" "> Task :app:build" "RESULT 20261210-101010-gradle-42 pass exit=0 3s")"
if [[ $rc == 0 && "$out" == "$want" ]] && grep -qx "events 20261212-101010-rabc123 from=$n" "$T/bin/from.calls"
then echo "PASS a dropped answer: the rest from byte $n, the cut line whole, exit from RESULT, no STREAM/END shown"
else echo "FAIL dropped answer (exit $rc): $(cat "$T/bin/from.calls" 2>/dev/null)"; echo "$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
: > "$T/bin/from.calls"
out="$(LSK_RESUME_NAP=0 C s-drop-end 2>/dev/null)"; rc=$?
n="$(printf 'STREAM 20261212-101010-rdef456\nACK 20261210-101010-gradle-42 started\nRESULT 20261210-101010-gradle-42 pass exit=0 3s\n' | wc -c | tr -d ' ')"
if [[ $rc == 0 && "$(cat "$T/bin/from.calls")" == "events 20261212-101010-rdef456 from=$n" ]]
then echo "PASS cut inside the END line: one resume, from the end of the output (byte $n)"
else echo "FAIL cut END line (exit $rc): $(tr '\n' '|' < "$T/bin/from.calls")"; fails=$((fails + 1)); fi
out="$(C s-old 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *"RESULT 20261210-101010-gradle-42 pass"* && "$out" != *"malformed"* ]]
then echo "PASS a SERVER from before: the job sent as before, its refusal of the word not shown"
else echo "FAIL old SERVER (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(LSK_RESUME_NAP=0 C jobs 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *"no jobs"* ]]; then echo "PASS a query that never got through is sent again"
else echo "FAIL query resend (exit $rc): $out"; fails=$((fails + 1)); fi
: > "$T/bin/ssh.calls"
out="$(LSK_RESUME_NAP=0 C s-unreach 2>&1)"; rc=$?
if [[ $rc == 255 && "$(grep -c s-unreach "$T/bin/ssh.calls")" == 1 && "$out" == *"may or may not have reached"* ]]
then echo "PASS a command that never got through is not sent again (exit 255, says to look at jobs)"
else echo "FAIL command not resent (exit $rc, $(grep -c s-unreach "$T/bin/ssh.calls") calls): $out"; fails=$((fails + 1)); fi

# a later command to that SERVER leaves the word out for a while (no second round trip each time)
: > "$T/bin/ssh.calls"; C s-pass >/dev/null 2>&1
if ! grep -q "stream" "$T/bin/ssh.calls"; then echo "PASS a SERVER from before is remembered: no stream word, one call"
else echo "FAIL remembered old SERVER: $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
rm -f "$T/home/.cache/lsk/srv-lsk.nostream"

# step 3: short requests share one SSH connection; long ones get their own
: > "$T/bin/mux.calls"
C status >/dev/null 2>&1; C device fakeavd tap 1 2 >/dev/null 2>&1; C s-pass >/dev/null 2>&1
C device fakeavd instrument a.b/r >/dev/null 2>&1
if grep -qx "1 status" "$T/bin/mux.calls" && grep -qx "1 2" "$T/bin/mux.calls" && grep -qx "0 s-pass" "$T/bin/mux.calls" \
   && grep -qx "0 a.b/r" "$T/bin/mux.calls"
then echo "PASS shared connection: a query and a tap share one; a build and instrument get their own"
else echo "FAIL shared connection: $(tr '\n' '|' < "$T/bin/mux.calls")"; fails=$((fails + 1)); fi
: > "$T/bin/mux.calls"
LSK_SSH_REUSE=0 C status >/dev/null 2>&1
if grep -qx "0 status" "$T/bin/mux.calls"; then echo "PASS LSK_SSH_REUSE=0: no shared connection"
else echo "FAIL LSK_SSH_REUSE=0: $(tr '\n' '|' < "$T/bin/mux.calls")"; fails=$((fails + 1)); fi
: > "$T/bin/mux.calls"
printf 'lsk_ssh_reuse = OFF\n' > "$T/reuse.conf"
HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/reuse.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
  LSK_SSH_KEY="$T/home/.ssh/none" bash "$CLI" status >/dev/null 2>&1
if grep -qx "0 status" "$T/bin/mux.calls"; then echo "PASS lsk_ssh_reuse = OFF in lsk.local.conf: key and value in any case"
else echo "FAIL lsk_ssh_reuse = OFF: $(tr '\n' '|' < "$T/bin/mux.calls")"; fails=$((fails + 1)); fi
: > "$T/bin/mux.calls"
out="$(C device fakeavd tap s-mux-refused 2>&1)"; rc=$?
if [[ $rc == 0 && "$(tr '\n' ' ' < "$T/bin/mux.calls")" == "1 s-mux-refused 0 s-mux-refused " && "$out" == *"never reached"* ]]
then echo "PASS a shared connection that refuses a session: sent once more on its own connection"
else echo "FAIL session refused (exit $rc): $(tr '\n' '|' < "$T/bin/mux.calls") $out"; fails=$((fails + 1)); fi
if [[ "$(stat -c %a "$T/home/.cache/lsk/cm")" == 700 ]]; then echo "PASS the shared connection's folder is 0700"
else echo "FAIL cm folder mode $(stat -c %a "$T/home/.cache/lsk/cm")"; fails=$((fails + 1)); fi

# P-2: a slow link misses the 3 s key check; the known address whose port 22 answers gets a longer one
out="$(KEYSCAN_SLOW=1 C ping 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *PONG* ]] && grep -q -- "-T 12 -t ed25519 10.9.9.9" "$T/bin/keyscan.calls"
then echo "PASS a slow link: the known address is tried again with a longer key check"
else echo "FAIL slow link (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(KEYSCAN_NONE=1 C ping 2>&1)"; rc=$?
if [[ $rc == 3 && "$out" == *"not found on the local network"* ]]; then echo "PASS no SERVER at all: not found, exit 3"
else echo "FAIL no SERVER (exit $rc): $out"; fails=$((fails + 1)); fi

out="$(C s-refused-after-ack 2>/dev/null)"
want="$(PATH="$T/bin:$PATH" ssh -T x s-refused-after-ack)"
if [[ "$out" == "$want" ]]; then echo "PASS output passes through unchanged"
else echo "FAIL output changed"; diff <(echo "$want") <(echo "$out") | sed 's/^/     /'; fails=$((fails + 1)); fi

D="$T/pulled"
if C pull _in/onefile "$D" 2>/dev/null && [[ -f "$D/onefile" ]]; then echo "PASS pull of a single file"
else echo "FAIL pull of a single file"; fails=$((fails + 1)); fi
if C pull _out/20261210-101010-gradle-42 "$D/dir" 2>/dev/null && [[ -f "$D/dir/from-dir" ]]; then echo "PASS pull of a folder"
else echo "FAIL pull of a folder"; fails=$((fails + 1)); fi
C pull missing "$D/m" >/dev/null 2>&1; rc=$?
if [[ $rc == 3 ]]; then echo "PASS pull of a missing path fails with 3"; else echo "FAIL pull of a missing path (exit $rc)"; fails=$((fails + 1)); fi

# run_and_pull: a screenshot prints no ACK; a job refused before it has an id has no RESULT
out="$(C shot fakeavd "$T/shot" 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *"LOCAL results: $T/shot/.lsk/out/20261210-101010-screenshot-7/"* && -d "$T/shot/.lsk/out/20261210-101010-screenshot-7" ]]
then echo "PASS shot: exit 0, results pulled"
else echo "FAIL shot (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(LSK_OUT="$T/evidence" C shot fakeavd "$T/proj" 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *"LOCAL results: $T/evidence/proj/20261210-101010-screenshot-7/"* && ! -e "$T/proj/.lsk" ]]
then echo "PASS LSK_OUT: results go to <LSK_OUT>/<project>/<job-id>/, not into the project"
else echo "FAIL LSK_OUT (exit $rc): $out"; fails=$((fails + 1)); fi
mkdir -p "$T/projconf"; printf 'LSK_OUT=%s\n' "$T/evidence2" > "$T/out.conf"
out="$(HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/out.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
       LSK_SSH_KEY="$T/home/.ssh/none" bash "$CLI" shot fakeavd "$T/projconf" 2>&1)"; rc=$?
if [[ $rc == 0 && -d "$T/evidence2/projconf/20261210-101010-screenshot-7" ]]
then echo "PASS LSK_OUT from lsk.local.conf"
else echo "FAIL LSK_OUT from lsk.local.conf (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(C run "$T/run" s-refuse 2>&1)"; rc=$?
if [[ $rc == 2 && "$out" == *"REFUSE busy"* ]]; then echo "PASS run: refused before a job id -> 2"
else echo "FAIL run refused before a job id (exit $rc, want 2): $out"; fails=$((fails + 1)); fi

# install: APKs go up to _in/ and each is installed; "queryable" is passed on to every install
echo apk > "$T/orchestrator-1.5.1.apk"; echo apk > "$T/test-services-1.5.0.apk"; : > "$T/bin/ssh.calls"
out="$(cd "$T" && C install fakeavd queryable "$T/orchestrator-1.5.1.apk" "$T/test-services-1.5.0.apk" 2>&1)"; rc=$?
if [[ $rc == 0 ]] && grep -qx "device fakeavd install _in/orchestrator-1.5.1.apk queryable" "$T/bin/ssh.calls" \
   && grep -qx "device fakeavd install _in/test-services-1.5.0.apk queryable" "$T/bin/ssh.calls"
then echo "PASS install queryable: each APK installed with queryable"
else echo "FAIL install queryable (exit $rc): $out; $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
: > "$T/bin/ssh.calls"
out="$(cd "$T" && C install fakeavd replace queryable "$T/orchestrator-1.5.1.apk" 2>&1)"; rc=$?
if [[ $rc == 0 ]] && grep -qx "fakeavd install _in/orchestrator-1.5.1.apk replace queryable" "$T/bin/ssh.calls"   # its last 5 words
then echo "PASS install replace queryable: both words passed on (L-18)"
else echo "FAIL install replace (exit $rc): $out; $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
out="$(cd "$T" && C install fakeavd queryable 2>&1)"; rc=$?
if [[ $rc == 2 ]]; then echo "PASS install queryable without an APK: usage, exit 2"
else echo "FAIL install queryable without an APK (exit $rc): $out"; fails=$((fails + 1)); fi

# build: the SERVER project is the folder's name, or LSK_PROJECT (two checkouts in folders named alike)
mkdir -p "$T/wt"; echo x > "$T/wt/gradlew"; : > "$T/bin/ssh.calls"
out="$(cd "$T" && C build "$T/wt" :app:assembleDebug 2>&1)"; rc=$?
if [[ $rc == 0 ]] && grep -q "gradle wt :app:assembleDebug$" "$T/bin/ssh.calls"; then echo "PASS build: the project is the folder's name"
else echo "FAIL build default project (exit $rc): $out; $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
out="$(cd "$T" && LSK_PROJECT=app-main C build "$T/wt" :app:assembleDebug 2>&1)"; rc=$?
if [[ $rc == 0 ]] && grep -q "gradle app-main :app:assembleDebug$" "$T/bin/ssh.calls" && [[ "$out" == *"-> srv-lsk:app-main"* ]]
then echo "PASS build: LSK_PROJECT names the SERVER project"
else echo "FAIL build LSK_PROJECT (exit $rc): $out; $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
out="$(cd "$T" && C itest "$T/wt" fakeavd install=replace 2>&1)"; rc=$?
if [[ $rc == 0 ]] && grep -q "test wt fakeavd install=replace$" "$T/bin/ssh.calls"
then echo "PASS itest install=replace: the word reaches the SERVER's test job (L-18)"
else echo "FAIL itest install=replace (exit $rc): $out; $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
out="$(cd "$T" && LSK_PROJECT=a/b C build "$T/wt" :app:assembleDebug 2>&1)"; rc=$?
if [[ $rc == 2 && "$out" == *"bad project name"* ]]; then echo "PASS build: a bad LSK_PROJECT is refused"
else echo "FAIL build bad LSK_PROJECT (exit $rc): $out"; fails=$((fails + 1)); fi

# A git pull that rewrites lsk-client.sh in place while a job runs must not change that run
# (bash reads a script as it goes, unless the whole of it is one block).
inplace() {  # inplace <script> <scenario> <want exit>
  local s="$1" out rc
  cp "$CLI" "$s"
  ( sleep 1; { printf '# %0300d\n' 0; cat "$CLI"; } > "$s" ) &
  out="$(LC_ALL=C HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
         LSK_SSH_KEY="$T/home/.ssh/none" bash "$s" "$2" 2>&1)"; rc=$?
  wait
  if [[ $rc == "$3" && "$out" != *"syntax error"* && "$out" == *RESULT* ]]; then echo "PASS file rewritten during a job: $2 -> $3"
  else echo "FAIL file rewritten during a job: $2 (exit $rc, want $3)"; echo "$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
}
mkdir -p "$T/copy"
inplace "$T/copy/lsk-client.sh" s-slow-pass 0
inplace "$T/copy/lsk-client.sh" s-slow-fail 1

# settings from lsk.local.conf: alias, key and mDNS name derive from the server name
printf 'LSK_SERVER_NAME = srv\nLSK_USER=u\n' > "$T/c.conf"
out="$(HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/c.conf" LSK_ADDR=10.9.9.9 bash "$CLI" ping 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *PONG* ]]; then echo "PASS settings come from lsk.local.conf (alias srv-lsk derived)"
else echo "FAIL settings from lsk.local.conf (exit $rc): $out"; fails=$((fails + 1)); fi
printf 'lsk_server_name = srv\nLsk_User=u\n' > "$T/c2.conf"
out="$(HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/c2.conf" LSK_ADDR=10.9.9.9 bash "$CLI" ping 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *PONG* ]]; then echo "PASS settings: keys in any case (lsk_server_name, Lsk_User)"
else echo "FAIL settings, keys in lower case (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" bash "$CLI" ping 2>&1)"; rc=$?
if [[ $rc == 3 && "$out" == *"run client/install.sh"* ]]; then echo "PASS no setup: exit 3, points to client/install.sh"
else echo "FAIL no setup (exit $rc): $out"; fails=$((fails + 1)); fi

# log <id> replays a finished job's log: its RESULT line is that job's verdict, not this request's
out="$(C log s-fail 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *"RESULT 20261210-101010-gradle-42 fail"* ]]; then echo "PASS log <id>: an old job's RESULT line is shown, not taken as this request's"
else echo "FAIL log replay (exit $rc): $out"; fails=$((fails + 1)); fi
# a request the SERVER does not know: refused, with the hint that it may run older code
out="$(C s-unknown 2>&1)"; rc=$?
if [[ $rc == 2 && "$out" == *'the SERVER does not know "s-unknown"'*"lsk-client.sh update"* ]]; then echo "PASS an unknown request: refused, the update named"
else echo "FAIL unknown request (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(C ping 2>&1)"
[[ "$out" != *"does not know"* ]] && echo "PASS a known request: no such hint" || { echo "FAIL hint on a known request: $out"; fails=$((fails + 1)); }

# update: this CLIENT's clone (a throwaway clone with a local origin, holding a copy of lsk-client.sh), then the SERVER
G=(git -c user.name=lsk-test -c user.email=lsk-test@localhost -c init.defaultBranch=main -c commit.gpgsign=false)
mkdir -p "$T/up/src/client"; cp "$CLI" "$T/up/src/client/lsk-client.sh"; echo a > "$T/up/src/f"
{ "${G[@]}" -C "$T/up/src" init -q && "${G[@]}" -C "$T/up/src" add -A && "${G[@]}" -C "$T/up/src" commit -qm one \
  && git clone -q --bare "$T/up/src" "$T/up/origin.git" && git clone -q "$T/up/origin.git" "$T/up/cli" \
  && git clone -q "$T/up/origin.git" "$T/up/work"; } >/dev/null 2>&1
newer() { echo "$1" >> "$T/up/work/f"; "${G[@]}" -C "$T/up/work" commit -qam "$1" && git -C "$T/up/work" push -q 2>/dev/null
          git -C "$T/up/work" rev-parse --short=7 HEAD; }
U() { HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
      LSK_SSH_KEY="$T/home/.ssh/none" bash "$T/up/cli/client/lsk-client.sh" update "$@"; }
v2="$(newer two)"; echo "$v2" > "$T/bin/srv.at"; rm -f "$T/bin/update.mode"
out="$(U 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *"CLIENT: updated $T/up/cli from "*" to $v2 (1 commit(s) of origin/main)"* && "$out" == *"CLIENT and SERVER both run $v2"* \
      && "$(git -C "$T/up/cli" rev-parse --short=7 HEAD)" == "$v2" ]]
then echo "PASS update: the CLIENT's clone fast-forwards; both run the same commit"
else echo "FAIL update, clone behind (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(U --hook 2>&1)"; rc=$?
[[ $rc == 0 && -z "$out" ]] && echo "PASS update --hook: nothing to say when both are up to date" \
  || { echo "FAIL update --hook, up to date (exit $rc): $out"; fails=$((fails + 1)); }
echo moved > "$T/bin/update.mode"
out="$(U --hook 2>&1)"; rc=$?
if [[ $rc == 0 ]] && python3 -I -c 'import json, sys; c = json.loads(sys.argv[1])["hookSpecificOutput"]
assert c["hookEventName"] == "PreToolUse" and "SERVER: updated srv" in c["additionalContext"]' "$out" 2>/dev/null
then echo "PASS update --hook: a note for Claude (PreToolUse additionalContext) when the SERVER moved"
else echo "FAIL update --hook, SERVER moved (exit $rc): $out"; fails=$((fails + 1)); fi
echo off > "$T/bin/update.mode"; echo 1111111 > "$T/bin/srv.at"
out="$(U --hook 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *"update from a CLIENT is off"* && "$out" == *"SERVER runs 1111111, this CLIENT $v2"* ]]
then echo "PASS update --hook: a refusal and the two commits noted, never a failure"
else echo "FAIL update --hook, refused (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(U 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == *"SERVER runs 1111111, this CLIENT $v2"* ]] && echo "PASS update: the SERVER's refusal -> 2, both commits named" \
  || { echo "FAIL update refused (exit $rc): $out"; fails=$((fails + 1)); }
rm -f "$T/bin/update.mode"; v3="$(newer three)"; echo "$v3" > "$T/bin/srv.at"; echo local >> "$T/up/cli/f"
out="$(U 2>&1)"
[[ "$out" == *"has local changes: not updated (1 new commit(s) on origin/main)"* && "$(git -C "$T/up/cli" rev-parse --short=7 HEAD)" == "$v2" ]] \
  && echo "PASS update: a clone with local changes is not touched" || { echo "FAIL update over local changes: $out"; fails=$((fails + 1)); }
git -C "$T/up/cli" checkout -q -- f
# a SERVER from before the job update: said in plain words
cp "$T/bin/ssh" "$T/bin/ssh.real"; sed -i 's/^  update)    at=/  update-new) at=/; s/^  update-old)/  update)/' "$T/bin/ssh"
out="$(U --hook 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == *"SERVER: REFUSE its Lanstoke does not know update yet: its user runs server/install.sh update there once"* ]] \
  && echo "PASS update --hook, an older SERVER: it does not know update yet, said so" || { echo "FAIL update, older SERVER (exit $rc): $out"; fails=$((fails + 1)); }
mv "$T/bin/ssh.real" "$T/bin/ssh"
# no SERVER on this network: the clone still moves, the hook says so and returns at once with 0
v4="$(newer four)"; git -C "$T/up/cli" checkout -q -- f
t0=$SECONDS; out="$(KEYSCAN_NONE=1 U --hook 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *"CLIENT: updated"*"to $v4"* && "$out" == *"SERVER: no answer about its commit (not reached: exit"* \
      && $((SECONDS - t0)) -le 20 ]]
then echo "PASS update --hook, no SERVER reached: the clone moves, a note, exit 0 in $((SECONDS - t0)) s"
else echo "FAIL update --hook, no SERVER (exit $rc, $((SECONDS - t0)) s): $out"; fails=$((fails + 1)); fi
# update --check: where both stand, nothing moved, no update request sent
newer fivea >/dev/null; at0="$(git -C "$T/up/cli" rev-parse --short=7 HEAD)"; : > "$T/bin/ssh.calls"
out="$(U --check 2>&1)"; rc=$?
if [[ $rc == 0 && "$out" == *"is at $at0, 1 commit(s) behind origin/main: lsk-client.sh update takes them"* \
      && "$out" == *"SERVER: update from CLIENTs: on"* && "$out" == *"SERVER: lsk-server: running since"* \
      && "$out" == *"SERVER: lsk-server commit "* && "$(git -C "$T/up/cli" rev-parse --short=7 HEAD)" == "$at0" ]] \
   && ! grep -qE '(^| )update$' "$T/bin/ssh.calls"
then echo "PASS update --check: where the clone and the SERVER stand; nothing moved, no update sent"
else echo "FAIL update --check (exit $rc): $out | calls: $(tr '\n' '|' < "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
echo mine >> "$T/up/cli/f"; "${G[@]}" -C "$T/up/cli" commit -qam mine; newer five >/dev/null
out="$(U --check 2>&1)"
[[ "$out" == *"2 commit(s) behind origin/main: it has 1 commit(s) of its own, so update would leave it"* ]] \
  && echo "PASS update --check: a clone with commits of its own is named as one update leaves" \
  || { echo "FAIL update --check, own commits: $out"; fails=$((fails + 1)); }
out="$(U 2>&1)"
[[ "$out" == *"has 1 commit(s) origin/main has not: not updated"* ]] && echo "PASS update: a clone with commits of its own is not touched" \
  || { echo "FAIL update over own commits: $out"; fails=$((fails + 1)); }

# words answered on this CLIENT alone: no setup, no SERVER
: > "$T/bin/ssh.calls"
L() { env -u LSK_ALIAS -u LSK_USER HOME="$T/home" PATH="$1:$PATH" LSK_CONF="$T/none.conf" bash "$CLI" "${@:2}"; }
out="$(L "$T/bin" --help 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == *"lsk-client.sh skill "* && "$out" == *"lsk-client.sh hook "* && "$out" == *"update --check"* \
   && "$out" == *"remove <project>"* && "$out" == *"Exit codes:"* && "$out" == *"lsk-client.sh help (its last line"* ]] \
  && echo "PASS --help: every CLIENT command, settings and exit codes, with no setup" || { echo "FAIL --help (exit $rc): ${out:0:300}"; fails=$((fails + 1)); }
L "$T/bin" >/dev/null 2>&1; rc=$?
[[ $rc == 2 ]] && echo "PASS no words: the same text, exit 2" || { echo "FAIL no words: exit $rc"; fails=$((fails + 1)); }
out="$(L "$T/bin" skill 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == "# Android builds and AVD tests on the Lanstoke server"* && "$out" != *"hooks:"* && "$out" == *"lsk-client.sh update"* ]] \
  && echo "PASS skill: the skill's instructions, without its frontmatter" || { echo "FAIL skill (exit $rc): ${out:0:200}"; fails=$((fails + 1)); }
[[ ! -s "$T/bin/ssh.calls" ]] && echo "PASS --help, skill: no SERVER contacted" || { echo "FAIL local words reached ssh: $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); }
# hook: the skill's own hook command, run as Claude Code runs it, with a stand-in lsk-client.sh on PATH
mkdir -p "$T/hookbin"; cat > "$T/hookbin/lsk-client.sh" <<'EOF'
#!/usr/bin/env bash
cat > "$(dirname "$0")/stdin.json"; echo "$*" > "$(dirname "$0")/args"
[[ -e "$(dirname "$0")/quiet" ]] && exit 0
printf '%s\n' '{"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": "Lanstoke update (test):\nSERVER runs 1111111, this CLIENT 2222222\n"}}'
EOF
chmod +x "$T/hookbin/lsk-client.sh"
out="$(L "$T/hookbin" hook 2>&1)"; rc=$?
if [[ $rc == 0 && "$(cat "$T/hookbin/args")" == "update --hook" && "$out" == *"once a session): t="* \
      && "$out" == *"lsk-client.sh on PATH: $T/hookbin/lsk-client.sh (another copy than this one: "* \
      && "$out" == *"tells the session:"*"  Lanstoke update (test):"*"  SERVER runs 1111111, this CLIENT 2222222"* ]] \
   && grep -q '"tool_name":"Bash"' "$T/hookbin/stdin.json"
then echo "PASS hook: runs the skill's hook command as Claude Code does and shows what it tells the session"
else echo "FAIL hook (exit $rc): $out"; fails=$((fails + 1)); fi
touch "$T/hookbin/quiet"; out="$(L "$T/hookbin" hook 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == *"tells the session nothing"* ]] && echo "PASS hook: a silent hook is said to tell nothing" \
  || { echo "FAIL hook, silent (exit $rc): $out"; fails=$((fails + 1)); }

# ---- a project set up before the rename (Lanstoke was lna): .lnaignore (what never goes up, often secrets) or .lna/
# is no longer read, so nothing is sent until they have their new names
for old in .lnaignore .lna; do
  P="$T/oldproj$old"; mkdir -p "$P"; printf '#!/bin/sh\n' > "$P/gradlew"; chmod +x "$P/gradlew"
  if [[ "$old" == .lna ]]; then mkdir -p "$P/.lna/out"; else echo signing.properties > "$P/.lnaignore"; fi
  : > "$T/bin/rsync.calls"
  out="$(C build "$P" 2>&1)"; rc=$?
  if [[ $rc == 2 && "$out" == *"REFUSE nothing sent"*"mv .lnaignore .lskignore; mv .lna .lsk"* && ! -s "$T/bin/rsync.calls" ]]
  then echo "PASS a project with $old (its name from before the rename): refused, nothing sent, the fix named"
  else echo "FAIL a project with $old (exit $rc, rsync: $(cat "$T/bin/rsync.calls")): $out"; fails=$((fails + 1)); fi
done

echo "### $fails failed"
exit $((fails > 0))
