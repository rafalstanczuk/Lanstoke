#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# Tests of lsk-client.sh without a server: fake ssh, ssh-keyscan and rsync on PATH, a fake HOME
# with a pinned host key. Nothing leaves this machine and the real ~/.ssh is never read or written
# (every ssh tool call in lsk-client.sh names its files). Prints PASS/FAIL per check.
#   bash client/tests/client-test.sh          CT_ANSWERS=<dir>: a copy of each answer that answer-caps.tsv caps
set -u
unset CLAUDE_CODE_SESSION_ID LSK_OWNER   # M-8: no session label, unless a check sets one
unset CLAUDE_CONFIG_DIR LSK_TRANSPORT   # Claude Code's settings: in the fake HOME (hook reads them); SSH
unset LSK_VIEW_OPEN LSK_VIEW_IDLE_MIN   # M-18: view's settings, as each check sets them
CLI="$(cd "$(dirname "$0")/.." && pwd)/lsk-client.sh"
T="$(mktemp -d)"
# a long TMPDIR: the UNIX sockets under $T (108 bytes at most) and the answers that name a path under it (their caps)
# would not fit; then a short folder of this run's under /tmp, and the run's own TMPDIR in it
if (( ${#T} > 40 )) && T2="$(mktemp -d /tmp/lsk-ct.XXXXXX 2>/dev/null)"; then
  rmdir "$T"; T="$T2"; mkdir "$T/tmp"; export TMPDIR="$T/tmp"
fi
# a live status page a check left running ends with the run (view, M-18), then the files
trap 'python3 -I -B "$(dirname "$(dirname "$CLI")")/lib/lsk-view.py" ctl "$T/home/.cache/lsk/srv-lsk.view.json" stop > /dev/null 2>&1; rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home/.ssh"
echo "srv-lsk ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE" > "$T/home/.ssh/known_hosts"

cat > "$T/bin/ssh-keyscan" <<'EOF'
#!/usr/bin/env bash
# KEYSCAN_SLOW=1: a slow link, no answer within 3 s (-T 3); KEYSCAN_NONE=1: no SERVER there at all
echo "$*" >> "$(dirname "$0")/keyscan.calls"
[[ -z "${LSK_STORE_PASS:-}${LSK_KEY_PASS:-}" ]] || echo keyscan >> "$(dirname "$0")/pass.seen"   # release keeps them here
[[ -n "${KEYSCAN_NONE:-}" ]] && exit 0
[[ -n "${KEYSCAN_SLOW:-}" && " $* " == *" -T 3 "* ]] && exit 0
echo "${@: -1} ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE"
EOF
# fake nc: port 22 answers on 10.9.9.9 only (the scan of the /24 finds nothing else)
cat > "$T/bin/nc" <<'EOF'
#!/usr/bin/env bash
[[ -z "${LSK_STORE_PASS:-}${LSK_KEY_PASS:-}" ]] || echo nc >> "$(dirname "$0")/pass.seen"   # release keeps them here
[[ " $* " == *" 10.9.9.9 "* ]]
EOF
# fake ssh: the last word names a scenario; prints what the server would, exits like ssh would
cat > "$T/bin/ssh" <<'EOF'
#!/usr/bin/env bash
id="${FAKE_JOB_ID:-20261210-101010-gradle-42}"     # FAKE_JOB_ID: another job's id (M-13: two at once)
echo "${@: -5}" >> "$(dirname "$0")/ssh.calls"
echo "ssh ${@: -1}" >> "$(dirname "$0")/order.calls"
[[ " $* " == *" ControlMaster=auto "* ]] && mux=1 || mux=0
echo "$mux ${@: -1}" >> "$(dirname "$0")/mux.calls"
echo "$*" >> "$(dirname "$0")/full.calls"
# old.server: a SERVER from before the handshake (ROADMAP Step 2d) takes a leading v=<n> for a job it does not know
if [[ -e "$(dirname "$0")/old.server" && " $* " =~ \ v=[0-9]+\  ]]; then
  echo "REFUSE malformed request. jobs: avd box cancel clean device events gradle help jobs log ping projects remove sdk status test update"; exit 2
fi
# old.usage: the released gate counts a leading v=<n> among a request's 60 words (a request at the limit)
if [[ -e "$(dirname "$0")/old.usage" && " $* " =~ \ v=[0-9]+\  ]]; then
  echo "REFUSE malformed request. usage: ssh <host> <job> [args]   (try: help)"; exit 2
fi
[[ -z "${LSK_STORE_PASS:-}${LSK_KEY_PASS:-}" ]] || echo ssh >> "$(dirname "$0")/pass.seen"   # release keeps them here
# REALJOB=<dir>: the real lsk-job answers (status, jobs), in <dir>'s own LSK_HOME, with stub SDK tools; with
# REALJOB_FRAME, a command's answer framed as lsk-server frames it (STREAM <id> ... END <id> exit=<n>)
if [[ -n "${REALJOB:-}" ]]; then
  w=("$@"); while [[ ${#w[@]} -gt 0 && "${w[0]}" != *@* ]]; do w=("${w[@]:1}"); done; w=("${w[@]:1}")
  [[ "${w[0]:-}" =~ ^v=[0-9]+$ ]] && w=("${w[@]:1}")     # the CLIENT's protocol number: the gate takes it off
  framed=0; [[ "${w[0]:-}" == stream ]] && { w=("${w[@]:1}"); framed=1; }
  rj() { env -i HOME="$REALJOB/home" PATH=/usr/bin:/bin LANG=C.UTF-8 USER=u LSK_HOME="$REALJOB/lsk" \
    LSK_CONF="$REALJOB/lsk.conf" LSK_PEER=a LSK_WHO=a python3 -I -B "$REALJOB_CODE/server/lsk-job" "$@"; }
  if (( framed )) && [[ -n "${REALJOB_FRAME:-}" ]]; then
    echo "STREAM 20261212-101010-r0a0a0a"; rj "${w[@]}"; echo "END 20261212-101010-r0a0a0a exit=$?"; exit 0
  fi
  rj "${w[@]}"; exit
fi
# long answers, as lsk-job says them (answer-caps.tsv): Gradle's own lines, then Lanstoke's
H=7d32956e56642a42b4a9ecd96e9bb1aaacf1c9bceaf20d37e7103768e71dc313
H2=9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08
WS=/home/u/lsk/ws/a/bigapp
tasks() {   # <modules>: Gradle's task lines, ten a module, two in three UP-TO-DATE
  local m t i=0
  for ((m = 1; m <= $1; m++)); do
    for t in preBuild generateDebugBuildConfig compileDebugKotlin compileDebugJavaWithJavac mergeDebugResources \
             processDebugResources dexBuilderDebug mergeDebugJavaResource checkDebugAarMetadata mapDebugSourceSetPaths; do
      i=$((i + 1)); if ((i % 3)); then echo "> Task :feature$m:$t UP-TO-DATE"; else echo "> Task :feature$m:$t"; fi
    done
  done
}
warnings() { local i; for ((i = 1; i <= $1; i++)); do
  echo "w: file://$WS/feature$i/src/main/java/Screen$i.kt:$((i * 3)):9 'getColor(Int): Int' is deprecated. Deprecated in Java."; done; }
kerrors() { local i; for ((i = 1; i <= $1; i++)); do
  echo "e: file://$WS/feature7/src/main/java/Model$i.kt:$i:5 Unresolved reference 'field$i'."; done; }
gfail() {   # <task> <why...>: Gradle's failure block
  printf '%s\n' "" "FAILURE: Build failed with an exception." "" "* What went wrong:" "Execution failed for task '$1'." "${@:2}" "" \
    "* Try:" "> Run with --stacktrace option to get the stack trace." "> Run with --info or --debug option to get more log output." \
    "> Run with --scan to get full insights." "> Get more help at https://help.gradle.org." ""; }
ack() { echo "ACK $1 started gradle $2 in bigapp${3:+ on $3}"; echo "workers: 3 (4 CPUs, load 0.4, at most LSK_GRADLE_WORKERS=3)"; }
apks() { echo "artifact: _out/$1/bigapp/app/build/outputs/apk/debug/app-debug.apk (15.2 MB) sha256=$H"
         [[ -z "${2:-}" ]] || echo "artifact: _out/$1/bigapp/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk (2.1 MB) sha256=$H2"; }
detail() { echo "detail: results in workspace _out/$1/  (lsk-client.sh pull _out/$1 <local-dir>)"; }
crashes() { local i; echo "device crashes (6 lines, all in _out/$1/crash.txt):"
  echo "12-10 10:12:01.123  4242  4242 E AndroidRuntime: FATAL EXCEPTION: main"
  echo "12-10 10:12:01.123  4242  4242 E AndroidRuntime: Process: com.example, PID: 4242"
  echo "12-10 10:12:01.123  4242  4242 E AndroidRuntime: java.lang.IllegalStateException: no session"
  for i in 1 2 3; do echo "12-10 10:12:01.124  4242  4242 E AndroidRuntime: 	at com.example.session.Store.get$i(Store.kt:$((i * 10)))"; done; }
istatus() {   # <n> <failing...>: am instrument -r's status lines for n tests; the numbers listed fail; lsk-job's
              # lines among them (M-5): each failure at once, the progress at each tenth (never the last)
  local i c code f=0 s
  for ((i = 1; i <= $1; i++)); do
    c="com.example.feature$(( (i - 1) / 10 + 1 )).Screen$(( (i - 1) / 10 + 1 ))Test"
    printf '%s\n' "INSTRUMENTATION_STATUS: class=$c" "INSTRUMENTATION_STATUS: current=$i" "INSTRUMENTATION_STATUS: id=AndroidJUnitRunner" \
      "INSTRUMENTATION_STATUS: numtests=$1" "INSTRUMENTATION_STATUS: stream="
    (( (i - 1) % 10 )) || echo "$c:"
    printf '%s\n' "INSTRUMENTATION_STATUS: test=showsState$i" "INSTRUMENTATION_STATUS_CODE: 1" "INSTRUMENTATION_STATUS: class=$c" \
      "INSTRUMENTATION_STATUS: current=$i" "INSTRUMENTATION_STATUS: id=AndroidJUnitRunner" "INSTRUMENTATION_STATUS: numtests=$1"
    code=0; [[ " ${*:2} " == *" $i "* ]] && code=-2
    if (( code )); then
      printf '%s\n' "INSTRUMENTATION_STATUS: stack=java.lang.AssertionError: expected:<3> but was:<2>" \
        "	at org.junit.Assert.fail(Assert.java:89)" "	at org.junit.Assert.failNotEquals(Assert.java:835)" \
        "	at org.junit.Assert.assertEquals(Assert.java:647)" "	at $c.showsState$i(Screen.kt:$((i + 20)))" \
        "INSTRUMENTATION_STATUS: stream=" "Error in showsState$i($c):" "java.lang.AssertionError: expected:<3> but was:<2>"
    else echo "INSTRUMENTATION_STATUS: stream=."; fi
    printf '%s\n' "INSTRUMENTATION_STATUS: test=showsState$i" "INSTRUMENTATION_STATUS_CODE: $code"
    (( code )) && { f=$((f + 1)); echo "FAILED $c#showsState$i: java.lang.AssertionError: expected:<3> but was:<2>"; }
    if (( i % ($1 / 10) == 0 && i < $1 )); then s=$((i * 6 / 10))
      if (( s >= 60 )); then echo "tests=$i/$1 failed=$f t=$((s / 60))m$((s % 60))s"; else echo "tests=$i/$1 failed=$f t=${s}s"; fi
    fi
  done
}
# follow <job-id> [from=<n>] (M-3 step 2): FOLLOWING <id>, the change lines in follow.<id> from byte n, then
# follow.<id>.end; follow.<id>.cutat: the first answer stops after that many bytes (inside a line), exit 3, the gate's
# HUNG line on stderr; follow.<id>.hang: no end for 30 s; .slow: a line each 0.4 s; .down: no SERVER reached (exit
# 255); .slowconnect: nothing for 8 s, then that (ssh's connect timeout); .capafter: a resume (from=) refused as this
# CLIENT's followers all taken; follow.cap: each refused so; no follow.<id>: refused as a SERVER without follow
# refuses it; .nofollowing: no FOLLOWING line (a SERVER from before it). follow owner=<label> [idle] [from=..]:
# FOLLOWING, follow.owner, then the line that none runs; with idle and follow.noidle, the usage refusal of an
# lsk-server from before M-11. Its last word fid=<id> goes to follow.fids (none: "-"), the rest to follow.calls
if [[ " $* " =~ \ follow\ ([^ ]+)(\ idle)?(\ from=([^ ]+))*(\ fid=([0-9a-f]{16}))?\ $ ]]; then
  d="$(dirname "$0")"; j="${BASH_REMATCH[1]}"; idle="${BASH_REMATCH[2]}"; echo "${BASH_REMATCH[6]:--}" >> "$d/follow.fids"
  a="$*"; a="${a% fid=*}"; n="$(sed -nE 's/.* follow [^ ]+ from=([0-9]+)$/\1/p' <<<"$a")"; n="${n:-0}"
  echo "follow ${a#* follow }" >> "$d/follow.calls"
  [[ -n "$idle" && -e "$d/follow.noidle" ]] && { echo "REFUSE usage: follow <job-id> [from=<byte>] [fid=<id>] | follow owner=<label> [from=<job-id>:<byte>]... [fid=<id>]"; exit 2; }
  [[ -e "$d/follow.cap" ]] && { echo "REFUSE follow: this CLIENT has 4 followers already (watch, wait); one ends when its job ends"; exit 2; }
  if [[ "$j" == owner=* ]]; then echo "FOLLOWING $j"; cat "$d/follow.owner" 2>/dev/null; echo "no job of $j runs here now"; exit 0; fi
  [[ "$j" == *-53 ]] && { echo "REFUSE job $j is not yours"; exit 2; }
  [[ -e "$d/follow.$j" ]] || { echo "REFUSE malformed request. jobs: avd box cancel clean device events gradle help jobs log ping projects remove sdk state status test update"; exit 2; }
  [[ -e "$d/follow.$j.down" ]] && { echo "ssh: connect to host 10.9.9.9 port 22: No route to host" >&2; exit 255; }
  [[ -e "$d/follow.$j.slowconnect" ]] && { sleep 8; echo "ssh: connect to host 10.9.9.9 port 22: Connection timed out" >&2; exit 255; }
  [[ -e "$d/follow.$j.capafter" && "$n" != 0 ]] && { echo "REFUSE follow: this CLIENT has 4 followers already (watch, wait); one ends when its job ends"; exit 2; }
  [[ -e "$d/follow.$j.nofollowing" ]] || echo "FOLLOWING $j"
  if [[ -e "$d/follow.$j.cutat" ]]; then
    head -c "$(cat "$d/follow.$j.cutat")" "$d/follow.$j" | tail -c +$((n + 1)); rm -f "$d/follow.$j.cutat"
    echo "HUNG lsk-server on this host runs (pid 4242) but does not answer; its last heartbeat was 75s ago." >&2; exit 3
  fi
  if [[ -e "$d/follow.$j.slow" ]]; then tail -c +$((n + 1)) "$d/follow.$j" | while IFS= read -r l; do echo "$l"; sleep 0.4; done
  else tail -c +$((n + 1)) "$d/follow.$j"; fi
  [[ -e "$d/follow.$j.hang" ]] && { echo $$ > "$d/follow.$j.pid"; exec sleep 30; }
  cat "$d/follow.$j.end" 2>/dev/null; exit 0
fi
# state alone (the hook, M-14 a): state.all, or nothing of this CLIENT's; state.hang: no answer for 30 s; state.down: no
# SERVER reached (exit 255); state.cursor:
# its last line (M-10: with the AVD windows' field)
if [[ " $* " =~ \ state\ $ ]]; then
  d="$(dirname "$0")"; echo "state" >> "$d/state.calls"
  [[ -e "$d/state.hang" ]] && exec sleep 30
  [[ -e "$d/state.down" ]] && { echo "ssh: connect to host 10.9.9.9 port 22: No route to host" >&2; exit 255; }
  cat "$d/state.all" 2>/dev/null || echo "no job of yours running or ended in the last hour"
  cat "$d/state.cursor" 2>/dev/null || echo "cursor: b1fff677.5"; exit 0
fi
# queue alone (statusline --refresh, M-15): queue.all, else free slots
if [[ " $* " =~ \ queue\ $ ]]; then
  d="$(dirname "$0")"; echo "queue" >> "$d/queue.calls"
  cat "$d/queue.all" 2>/dev/null || printf '%s\n' "queue gradle 0/1: free" "queue emus 0/2: 2 free"; exit 0
fi
# state <job-id> [after=<cursor>]: the job's line from state.rows, else one made from jobs.rows (running when it
# names none); with after=, a running job's line is left out (nothing changed after the cursor); state.old: a
# SERVER from before state refuses it
if [[ " $* " =~ \ state\ ([0-9]+-[0-9]+-[a-z-]+-[0-9]+)(\ after=([^ ]+))?\ $ ]]; then
  d="$(dirname "$0")"; j="${BASH_REMATCH[1]}"; aft="${BASH_REMATCH[3]}"
  if [[ -e "$d/state.old" ]]; then
    echo "REFUSE malformed request. jobs: avd box cancel clean device events gradle help jobs log ping projects sdk status test update"; exit 2
  fi
  line="$(grep -h "^job $j " "$d/state.rows" 2>/dev/null | head -1)"
  if [[ -z "$line" ]]; then
    case "$(awk -v j="$j" '$1 == j { print $2 }' "$d/jobs.rows" 2>/dev/null)" in
      died) line="job $j died: gradle p assembleDebug; its lsk-job ended without a verdict (killed, or the host restarted); lsk-client.sh log $j";;
      pass) line="job $j pass 5s, ended 1m0s ago: gradle p assembleDebug; exit=0 5s";;
      fail) line="job $j fail 5s, ended 1m0s ago: gradle p assembleDebug; exit=1 5s";;
      *)    line="job $j running, moving, started 1m0s ago: gradle p assembleDebug; build 50s, moved 2s ago (cpu 90%)";;
    esac
  fi
  [[ -n "$aft" && "$line" == "job $j running, "* ]] || echo "$line"
  c="b1fff677.$(( 100000 + $(wc -l < "$d/ssh.calls") ))"; echo "cursor: $c"      # alone: no window field for state <id>
  exit 0
fi
ev8080() {   # <job-id> [rNNNNaa]: the event file of a failed build's answer
  local sid="20261212-101010-${2:-r8080aa}"
  printf 'STREAM %s\nACK %s started\n> Task :app:build\nRESULT %s fail exit=1 3s\nEND %s exit=0\n' "$sid" "$1" "$1" "$sid"
}
case "${@: -1}" in
  small-pass) ack "$id" :app:assembleDebug; tasks 1; printf '%s\n' "" "BUILD SUCCESSFUL in 9s" "10 actionable tasks: 4 executed, 6 up-to-date"
             apks "$id"; echo "hashes: 1 file, 15.2 MB, 41 ms"; echo "RESULT $id pass exit=0 9s sha256=${H:0:12}"; detail "$id";;
  small-fail) ack "$id" :app:assembleDebug; printf '%s\n' "> Task :app:preBuild UP-TO-DATE" "> Task :app:generateDebugBuildConfig"
             echo "> Task :app:compileDebugKotlin FAILED"; kerrors 2
             gfail :app:compileDebugKotlin "> Compilation error. See log for more details"
             printf '%s\n' "BUILD FAILED in 6s" "10 actionable tasks: 3 executed, 7 up-to-date" "errors (9 lines, all in _out/$id/errors.txt):" \
               "> Task :app:compileDebugKotlin FAILED"; kerrors 2
             printf '%s\n' "FAILURE: Build failed with an exception." "* What went wrong:" "Execution failed for task ':app:compileDebugKotlin'." \
               "> Compilation error. See log for more details" "" "BUILD FAILED in 6s" "RESULT $id fail exit=1 6s"; detail "$id";;
  big-pass)  ack "$id" :app:assembleDebug; tasks 200; warnings 40
             printf '%s\n' "" "BUILD SUCCESSFUL in 2m 11s" "2000 actionable tasks: 667 executed, 1333 up-to-date"
             apks "$id"; echo "hashes: 1 file, 15.2 MB, 41 ms"; echo "RESULT $id pass exit=0 131s sha256=${H:0:12}"; detail "$id";;
  big-fail)  ack "$id" :app:assembleDebug; tasks 200; echo "> Task :feature7:compileDebugKotlin FAILED"; kerrors 92
             why=("> A failure occurred while executing org.jetbrains.kotlin.compilerRunner.GradleCompilerRunnerWithWorkers\$GradleKotlinCompilerWorkAction"
                  "   > Compilation error. See log for more details")
             gfail :feature7:compileDebugKotlin "${why[@]}"
             printf '%s\n' "BUILD FAILED in 1m 52s" "2000 actionable tasks: 412 executed, 1588 up-to-date" \
               "errors (100 lines, all in _out/$id/errors.txt):" "> Task :feature7:compileDebugKotlin FAILED"; kerrors 79
             printf '%s\n' "... 20 more lines in errors.txt" "RESULT $id fail exit=1 112s"; detail "$id";;
  it200-pass|it200-fail|it200-nullshots)
             # the booted line as an AVD of its own network may give it (L-28): the brief caps cover that line;
             # it200-nullshots: the same pass, whose logcat had 2 null screenshots (L-32); before it the stages of a
             # cold boot (M-6), which a brief answer leaves out
             id=20261210-101010-test-43
             printf '%s\n' "avd fakeavd stage=adb-offline t=5s" "avd fakeavd stage=booting t=15s" "avd fakeavd stage=settling t=38s"
             echo "avd fakeavd booted as emulator-5554 in 38s, settled after 12 s (load 1.2 on 4 cpus, the launcher in front); network=ok (not validated) modem=none"; ack "$id" connectedDebugAndroidTest emulator-5554; tasks 40
             # AGP's count lines (M-5) as the answer shows them, folded: the device's first, the first in each further
             # fifth and its last (the log has one a test); in a failed run each failure's block comes as it fails
             printf '%s\n' "> Task :app:connectedDebugAndroidTest" "Starting 200 tests on fakeavd(AVD) - 14"
             agp() { echo "fakeavd(AVD) - 14 Tests $1/200 completed. (0 skipped) ($2 failed)"; }
             if [[ "${@: -1}" != it200-fail ]]; then
               for i in 1 40 80 120 160 200; do agp $i 0; done
               printf '%s\n' "Finished 200 tests on fakeavd(AVD) - 14" "" "BUILD SUCCESSFUL in 4m 3s" "401 actionable tasks: 120 executed, 281 up-to-date"
               [[ "${@: -1}" == it200-nullshots ]] && echo "screenshots: 2 null (busy)"
               echo "device logs: _out/$id/logcat.txt, crash.txt"; apks "$id" t; echo "tests: 200 run, 0 failed"
               echo "hashes: 2 files, 17.3 MB, 48 ms"; echo "RESULT $id pass exit=0 243s tests=200 failed=0 sha256=${H:0:12},${H2:0:12}"
             else
               agp 1 0; f=0
               for i in 12 57 140; do
                 c="com.example.feature$(( (i - 1) / 10 + 1 )).Screen$(( (i - 1) / 10 + 1 ))Test"
                 printf '%s\n' "" "$c > showsState$i[fakeavd(AVD) - 14] FAILED" "	java.lang.AssertionError: expected:<3> but was:<2>" \
                   "	at org.junit.Assert.fail(Assert.java:89)" "	at org.junit.Assert.failNotEquals(Assert.java:835)" \
                   "	at $c.showsState$i(Screen.kt:$((i + 20)))"
                 f=$((f + 1)); case $i in 12) agp 40 $f;; 57) agp 80 $f; agp 120 $f;; 140) agp 160 $f; agp 200 $f;; esac
               done
               printf '%s\n' "Tests on fakeavd(AVD) - 14 failed: There were 3 failure(s)" "Finished 200 tests on fakeavd(AVD) - 14" "" \
                 "> Task :app:connectedDebugAndroidTest FAILED"
               gfail :app:connectedDebugAndroidTest "> There were failing tests. See the report at: file://$WS/app/build/reports/androidTests/connected/debug/index.html"
               printf '%s\n' "BUILD FAILED in 4m 10s" "401 actionable tasks: 120 executed, 281 up-to-date"; crashes "$id"
               echo "device logs: _out/$id/logcat.txt, crash.txt"; echo "errors (11 lines, all in _out/$id/errors.txt):"
               for i in 12 57 140; do echo "com.example.feature$(( (i - 1) / 10 + 1 )).Screen$(( (i - 1) / 10 + 1 ))Test > showsState$i[fakeavd(AVD) - 14] FAILED"; done
               printf '%s\n' "> Task :app:connectedDebugAndroidTest FAILED" "FAILURE: Build failed with an exception." "* What went wrong:" \
                 "Execution failed for task ':app:connectedDebugAndroidTest'." \
                 "> There were failing tests. See the report at: file://$WS/app/build/reports/androidTests/connected/debug/index.html" "" "BUILD FAILED in 4m 10s"
               apks "$id" t
               echo "tests: 200 run, 3 failed: com.example.feature2.Screen2Test#showsState12, com.example.feature6.Screen6Test#showsState57, com.example.feature14.Screen14Test#showsState140"
               echo "hashes: 2 files, 17.3 MB, 48 ms"; echo "RESULT $id fail exit=1 250s tests=200 failed=3 sha256=${H:0:12},${H2:0:12}"
             fi
             detail "$id";;
  in200-pass|in200-fail)
             id=20261210-101010-instrument-44
             echo "ACK $id am instrument com.example.test/androidx.test.runner.AndroidJUnitRunner ${@: -1} on emulator-5554"
             echo "tested builds, installed on fakeavd: com.example (15.2 MB) sha256=$H; com.example.test (2.1 MB) sha256=$H2"
             if [[ "${@: -1}" == in200-pass ]]; then
               istatus 200; printf '%s\n' "INSTRUMENTATION_RESULT: stream=" "" "Time: 123.456" "" "OK (200 tests)" "" "" "INSTRUMENTATION_CODE: -1"
               echo "device logs: _out/$id/logcat.txt, crash.txt"; echo "hashes: 2 files, 17.3 MB, 210 ms"
               echo "RESULT $id pass adb_exit=0 tests=200 failed=0 skipped=0 sha256=${H:0:12},${H2:0:12}"
             else
               istatus 200 12 57 140; printf '%s\n' "INSTRUMENTATION_RESULT: stream=" "" "Time: 130.2" "There were 3 failures:"
               n=0; for i in 12 57 140; do n=$((n + 1)); c="com.example.feature$(( (i - 1) / 10 + 1 )).Screen$(( (i - 1) / 10 + 1 ))Test"
                 printf '%s\n' "$n) showsState$i($c)" "java.lang.AssertionError: expected:<3> but was:<2>" "	at org.junit.Assert.fail(Assert.java:89)" \
                   "	at org.junit.Assert.failNotEquals(Assert.java:835)" "	at $c.showsState$i(Screen.kt:$((i + 20)))"; done
               printf '%s\n' "" "FAILURES!!!" "Tests run: 200,  Failures: 3" "" "" "INSTRUMENTATION_CODE: -1"; crashes "$id"
               echo "device logs: _out/$id/logcat.txt, crash.txt"
               echo "tests: 200 run, 3 failed: com.example.feature2.Screen2Test#showsState12, com.example.feature6.Screen6Test#showsState57, com.example.feature14.Screen14Test#showsState140"
               echo "hashes: 2 files, 17.3 MB, 210 ms"; echo "RESULT $id fail adb_exit=0 tests=200 failed=3 skipped=0 sha256=${H:0:12},${H2:0:12}"
             fi
             detail "$id";;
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
  # L-22: queue=no: refused before an ACK (the check before the job), or at a lock after it
  s-queueno) printf '%s\n' "REFUSE busy (queue=no): srv/gradle held by another CLIENT";;
  s-queueno-ack)
             printf '%s\n' "ACK $id started" "REFUSE busy (queue=no): srv/gradle in local use: gradle chain pid 7" \
                           "RESULT $id aborted refused: busy (queue=no): srv/gradle in local use: gradle chain pid 7" "detail: _out/$id/";;
  # a queue=no test refused after the boot it made, before an ACK: the AVD stopped again, a job record
  s-queueno-booted)
             printf '%s\n' "avd fakeavd booted as emulator-5554 in 30s, settled after 0 s" \
                           "REFUSE busy (queue=no): srv/gradle in local use; avd fakeavd, which this test booted, was stopped again (job $id)" \
                           "RESULT $id aborted refused: busy (queue=no): srv/gradle in local use" "detail: _out/$id/";;
  s-crash)   printf '%s\n' "ERROR lsk-job failed: ValueError('x'); the traceback is logged in /srv/lsk/logs/errors.log on srv";;
  s-crash-start) printf '%s\n' "ERROR lsk-job crashed: OSError(28); the traceback is logged in logs/errors.log on srv";;
  s-dev-pass) printf '%s\n' "ok" "RESULT device tap pass exit=0";;
  s-dev-fail) printf '%s\n' "error: device offline" "RESULT device tap fail exit=1";;
  s-sdk-pass) printf '%s\n' "done" "RESULT sdk install platforms/android-36 pass";;
  s-sdk-fail) printf '%s\n' "Failed to find package" "RESULT sdk install platforms/android-99 fail";;
  s-sdklist-stall) printf '%s\n' "sdk list: stopped after 2 min: stalled" "RESULT sdk list fail stalled after=2m";;
  screenshot) id=20261210-101010-screenshot-7
             printf '%s\n' "saved _out/$id/screen.png (100 bytes)" "RESULT $id pass exit=0" "detail: _out/$id/";;
  # Step 1.8: a release build without the key (its bundle comes back unsigned); one that wanted the key, whose
  # reason is only in the pulled errors.txt (the answer shows the first lines of a long errors block)
  bundleRelease|:app:bundleRelease)
             printf '%s\n' "ACK $id started gradle ${@: -1} in relproj" "> Task :app:bundleRelease" "BUILD SUCCESSFUL in 30s" \
               "artifact: _out/$id/relproj/app/build/outputs/bundle/release/app-release.aab (0.0 MB) sha256=$H" \
               "RESULT $id pass exit=0 30s sha256=${H:0:12}" "detail: results in workspace _out/$id/  (lsk-client.sh pull _out/$id <local-dir>)";;
  r-signing-fail) printf '%s\n' "ACK $id started gradle :app:bundleRelease r-signing-fail in relproj" \
               "> Task :app:validateSigningRelease FAILED" "errors (3 lines, all in _out/$id/errors.txt):" \
               "> Task :app:validateSigningRelease FAILED" "FAILURE: Build failed with an exception." "* What went wrong:" \
               "RESULT $id fail exit=1 9s" "detail: results in workspace _out/$id/  (lsk-client.sh pull _out/$id <local-dir>)";;
  # an answer that names a folder of the CLIENT as its results, with a job id the CLIENT does not pull
  r-local-line) printf '%s\n' "ACK 1-1-gradle-1 started gradle :app:bundleRelease r-local-line in relproj" "BUILD SUCCESSFUL in 1s" \
               "LOCAL results: ${R_VICTIM:-/nonexistent}/" "RESULT 1-1-gradle-1 pass exit=0 1s";;
  s-slow-pass) sleep 2; printf '%s\n' "ACK $id started" "RESULT $id pass exit=0 3s";;
  s-slow-fail) sleep 2; printf '%s\n' "ACK $id started" "RESULT $id fail exit=1 3s";;
  s-down)    echo "DOWN lsk-server is not running on this host: it was stopped (lsk-server.sh stop) or never started. Ask the SERVER's user to start it (SERVER: server/lsk-server.sh start)"; exit 3;;
  s-hung)    echo "HUNG lsk-server on this host runs (pid 4242) but does not answer; its last heartbeat was 75s ago. Jobs already running go on. Ask the SERVER's user to restart it (SERVER: server/lsk-server.sh restart)"; exit 3;;
  # the gate, mid-answer, when lsk-server stops answering: HUNG on a line of its own, exit 3 (a query's answer)
  s-hung-mid) printf '%s\n' "ACK $id started gradle :app:assembleDebug in p" "errors (3 lines, all in _out/$id/errors.txt):" "e: one"
             echo "HUNG lsk-server on this host runs (pid 4242) but does not answer; its last heartbeat was 61s ago. Jobs already running go on. Ask the SERVER's user to restart it (SERVER: server/lsk-server.sh restart)"; exit 3;;
  s-unreach) echo "ssh: connect to host 10.9.9.9 port 22: No route to host" >&2; exit 255;;
  # a resumable answer cut mid-line, then its rest asked for with events <id> from=<bytes>
  s-drop)    printf 'STREAM 20261212-101010-rabc123\nACK %s started\n> Task :ap' "$id"; exit 255;;
  # cut just before a failed build's RESULT line, or inside a line; the resumes first meet a gate that says HUNG or
  # DOWN on stdout (with the newline it put before HUNG mid-line), then the event file from the byte asked for
  s-cut-result) ev8080 "$id" | head -c "$(ev8080 "$id" | grep -b -m1 '^RESULT ' | cut -d: -f1)"; exit 255;;
  s-cut-mid) ev8080 "$id" r8181aa | head -c "$(( $(ev8080 "$id" r8181aa | grep -b -m1 '^> Task :app:build' | cut -d: -f1) + 11 ))"; exit 255;;
  # a long framed answer that goes on after its reader closed (L-30)
  s-long)    echo "STREAM 20261212-101010-r10f0f0"; echo "ACK $id started"
             for ((i = 1; i <= 5000; i++)); do echo "> Task :app:task$i"; done
             echo "RESULT $id pass exit=0 3s"; echo "END 20261212-101010-r10f0f0 exit=0";;
  # a build's answer with a line of each kind a brief answer keeps or leaves out (M-2)
  s-brief)   printf '%s\n' "QUEUED waiting for srv/gradle (a build of local use), up to 30 min" "ACK $id started gradle :app:assembleDebug in p" \
               "env: JAVA_HOME=/usr/lib/jvm/java-17" "workers: 4 (LSK_GRADLE_WORKERS)" "box for a started (sandbox; the Gradle daemon stays warm in it)" \
               "> Task :app:preBuild UP-TO-DATE" "w: file:///p/A.kt:1:1 'x' is deprecated." \
               "a 'not responding' dialog of com.example had the focus: closed it (Close app)" \
               "errors (12 lines, all in _out/$id/errors.txt):"
             for ((i = 1; i <= 12; i++)); do echo "e: file:///p/M$i.kt:$i:1 Unresolved reference 'f$i'."; done
             printf '%s\n' "hint: a line that says what to change" "hashes: 2 files, 15.2 MB, 30 ms" "RESULT $id fail exit=1 6s" "detail: results in workspace _out/$id/  (lsk-client.sh pull _out/$id <local-dir>)";;
  # a block whose header says more lines than come before RESULT (M-2): the block ends there, RESULT is kept
  s-short-block) printf '%s\n' "ACK $id started gradle :app:assembleDebug in p" "errors (50 lines, all in _out/$id/errors.txt):"
             for ((i = 1; i <= 11; i++)); do echo "e: file:///p/M$i.kt:$i:1 Unresolved reference 'f$i'."; done
             printf '%s\n' "RESULT $id fail exit=1 6s" "detail: results in workspace _out/$id/  (lsk-client.sh pull _out/$id <local-dir>)";;
  # --detach and wait (M-3): a job that goes on after its ACK; one whose stream is lost; log <id> 2 and log <id> 200
  s-slow-detach) echo "STREAM 20261212-101010-r5050aa"; echo "ACK 20261210-101010-gradle-50 started gradle :app:assembleDebug in p"
             sleep 30; echo "RESULT 20261210-101010-gradle-50 pass exit=0 31s";;
  s-lost)    printf 'STREAM 20261212-101010-r6060aa\nACK 20261210-101010-gradle-60 started gradle assembleDebug in p\n'; exit 255;;
  # avd start (M-6) as lsk-job says it: a cold boot through every stage, in a network of its own; a boot refused
  # while unauthorized (its last stage shown in a brief answer)
  pixel7_api35|bootrefused) a="${@: -1}"; j=20261210-101010-avd-start-90
             printf '%s\n' "ACK $j starting avd $a" "starting avd $a as emulator-5554 (headless, -read-only, cold: its disk images and snapshots stay unchanged) ... In a network of its own: the app reaches public addresses only (through Lanstoke's filter), never this host or its LAN." \
               "avd $a stage=adb-offline t=5s" "avd $a stage=adb-unauthorized t=10s refuse-at=130s"
             if [[ $a == bootrefused ]]; then
               r="avd $a stayed 'device unauthorized' for 2 min: the AVD does not accept srv's adb key (seen with a Google Play image whose data was booted on another machine: it trusts only that machine's key); stopped it. The SERVER's user makes the AVD on this host, or wipes its data once (server/README.md, Jobs); details: avd log $a"
               printf '%s\n' "REFUSE $r" "RESULT $j aborted refused: $r" "detail: results in workspace _out/$j/  (lsk-client.sh pull _out/$j <local-dir>)"; exit 0
             fi
             printf '%s\n' "avd $a stage=adb-device t=20s" "avd $a stage=booting t=25s" "avd $a stage=settling t=75s" \
               "avd $a booted as emulator-5554 in 75s, settled after 12 s (load 1.2 on 4 cpus, the launcher in front); network=ok (not validated) modem=none" \
               "RESULT $j pass avd start $a as emulator-5554" "detail: results in workspace _out/$j/  (lsk-client.sh pull _out/$j <local-dir>)";;
  # a boot taken over (its job was killed, M-6), then refused while unauthorized: the takeover line, then its stage
  # said again
  takenrefused) a=takenrefused; j=20261210-101010-avd-start-91
             r="avd $a stayed 'device unauthorized' for 2 min: the AVD does not accept srv's adb key (seen with a Google Play image whose data was booted on another machine: it trusts only that machine's key); stopped it. The SERVER's user makes the AVD on this host, or wipes its data once (server/README.md, Jobs); details: avd log $a"
             printf '%s\n' "ACK $j starting avd $a" \
               "avd $a stage=adb-unauthorized t=100s: the job that booted it (20261210-101010-avd-start-89) ended before its boot did; this job takes that boot over" \
               "avd $a stage=adb-unauthorized t=100s refuse-at=130s" "REFUSE $r" "RESULT $j aborted refused: $r" \
               "detail: results in workspace _out/$j/  (lsk-client.sh pull _out/$j <local-dir>)";;
  # avd start, detached (M-6): a boot is a job with an ACK; it goes on after it
  s-avd-detach) printf '%s\n' "STREAM 20261212-101010-r8080ab" "ACK 20261210-101010-avd-start-80 starting avd s-avd-detach" \
               "starting avd s-avd-detach as emulator-5554 (headless, -read-only, cold: its disk images and snapshots stay unchanged) ..."
             sleep 30; echo "RESULT 20261210-101010-avd-start-80 pass avd start s-avd-detach as emulator-5554";;
  s-lost-long) printf 'STREAM 20261212-101010-r6161aa\nACK 20261210-101010-gradle-61 started gradle assembleDebug in p\n'; exit 255;;
  # its ACK comes late (an AVD boots, a queue): --detach leaves at the stream line; events gives the ACK later
  s-late-ack) echo "STREAM 20261212-101010-r7070aa"; echo "QUEUED waiting for srv/gradle (a build of local use), up to 30 min"
             sleep 30; echo "ACK 20261210-101010-gradle-70 started gradle :app:assembleDebug in p";;
  2|60|200)  jid="${@: -2:1}"; f="$(dirname "$0")/logwait.$jid"; n=$(( $(cat "$f" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$f"
             case "$jid" in
               *-50|*-60|*-70) if (( n < 3 )); then printf '%s\n' "> Task :app:compileDebugKotlin" "> Task :app:dexBuilderDebug"
                          else printf '%s\n' "RESULT $jid pass exit=0 61s" "detail: results in workspace _out/$jid/  (lsk-client.sh pull _out/$jid <local-dir>)"; fi;;
               *-avd-start-80) if (( n < 2 )); then echo "avd s-avd-detach stage=booting t=15s"
                          else printf '%s\n' "RESULT $jid pass avd start s-avd-detach as emulator-5554" "detail: results in workspace _out/$jid/  (lsk-client.sh pull _out/$jid <local-dir>)"; fi;;
               *-51) if [[ "${@: -1}" == 200 ]]; then echo "errors (12 lines, all in _out/$jid/errors.txt):"
                       for ((i = 1; i <= 12; i++)); do echo "e: file:///p/M$i.kt:$i:1 Unresolved reference 'f$i'."; done; fi
                     printf '%s\n' "RESULT $jid fail exit=1 30s" "detail: results in workspace _out/$jid/  (lsk-client.sh pull _out/$jid <local-dir>)";;
               *-53) echo "REFUSE job $jid is not yours"; exit 2;;
               # a RESULT line followed by more lines (a refusal of several lines), then detail
               *-57) [[ "${@: -1}" == 2 ]] || printf '%s\n' "ACK $jid started" "REFUSE busy: srv/gradle in local use" \
                       "RESULT $jid aborted refused: busy: srv/gradle in local use"
                     printf '%s\n' "  (held by: a build of the SERVER's own user)" "detail: results in workspace _out/$jid/  (lsk-client.sh pull _out/$jid <local-dir>)";;
               # a job that ended (jobs: fail) with no RESULT line in its log
               *-58) printf '%s\n' "> Task :app:compileDebugKotlin" "e: something went wrong";;
               *-55) exit 255;;
               *-56) echo "DOWN lsk-server is not running on this host: it was stopped (lsk-server.sh stop)"; exit 3;;
               *)    printf '%s\n' "> Task :app:x" "> Task :app:y";;        # runs on
             esac;;
  # am instrument whose runner is not on the AVD
  # M-5: an am instrument run whose FAILED lines a brief answer shows in part: 8 failed (5 said, then +3), or 3 with
  # long reasons (the first keeps its reason, cut; the rest their names)
  in-manyfail|in-longwhy)
             j=20261210-101010-instrument-46; echo "ACK $j am instrument com.example.test/androidx.test.runner.AndroidJUnitRunner on emulator-5554"
             if [[ "${@: -1}" == in-manyfail ]]; then
               for i in 1 2 3 4 5; do echo "FAILED a.T#t$i: java.lang.AssertionError: expected:<$i> but was:<0>"; done
               printf '%s\n' "tests=100/200 failed=5 t=40s" "+3 more failed: _out/$j/instrument.txt" "device logs: _out/$j/logcat.txt" \
                 "tests: 200 run, 8 failed: a.T#t1, a.T#t2, a.T#t3, a.T#t4, a.T#t5, a.T#t6, a.T#t7, a.T#t8" \
                 "RESULT $j fail adb_exit=0 tests=200 failed=8 skipped=0"
             else
               for i in 1 2 3; do echo "FAILED a.T#t$i: java.lang.IllegalStateException: $(printf 'x%.0s' {1..140})"; done
               printf '%s\n' "device logs: _out/$j/logcat.txt" "tests: 200 run, 3 failed: a.T#t1, a.T#t2, a.T#t3" \
                 "RESULT $j fail adb_exit=0 tests=200 failed=3 skipped=0"
             fi;;
  in-nostart) printf '%s\n' "ACK 20261210-101010-instrument-45 am instrument com.example.test/androidx.test.runner.AndroidJUnitRunner on emulator-5554" \
               "tested builds, installed on fakeavd: com.example (15.2 MB) sha256=$H; com.example.test not installed" \
               "INSTRUMENTATION_STATUS: id=ActivityManagerService" \
               "INSTRUMENTATION_STATUS: Error=Unable to find instrumentation info for: ComponentInfo{com.example.test/androidx.test.runner.AndroidJUnitRunner}" \
               "INSTRUMENTATION_STATUS_CODE: -1" "android.util.AndroidException: INSTRUMENTATION_FAILED: com.example.test/androidx.test.runner.AndroidJUnitRunner" \
               "	at com.android.commands.am.Instrument.run(Instrument.java:519)" \
               "RESULT 20261210-101010-instrument-45 fail adb_exit=1 tests=0 failed=0 skipped=0 sha256=7d32956e5664" \
               "detail: results in workspace _out/20261210-101010-instrument-45/  (lsk-client.sh pull _out/20261210-101010-instrument-45 <local-dir>)";;
  # the same, cut inside its END line: the job's output is all here
  s-drop-end) printf 'STREAM 20261212-101010-rdef456\nACK %s started\nRESULT %s pass exit=0 3s\nEND 20261212-101010-rde' "$id" "$id"; exit 255;;
  from=*)    echo "${@: -3}" >> "$(dirname "$0")/from.calls"
             case "${@: -2:1}" in
               *-r8080aa|*-r8181aa)
                 f="$(dirname "$0")/cut.${@: -2:1}"; k=$(( $(cat "$f" 2>/dev/null || echo 0) + 1 )); echo "$k" > "$f"
                 hung="HUNG lsk-server on this host runs (pid 4242) but does not answer; its last heartbeat was 75s ago. Jobs already running go on. Ask the SERVER's user to restart it (SERVER: server/lsk-server.sh restart)"
                 if [[ "${@: -2:1}" == *-r8080aa && $k == 1 ]]; then echo "$hung"; exit 3; fi
                 if [[ "${@: -2:1}" == *-r8080aa && $k == 2 ]]; then echo "DOWN lsk-server is not running on this host: it was stopped (lsk-server.sh stop) or never started."; exit 3; fi
                 if [[ "${@: -2:1}" == *-r8181aa && $k == 1 ]]; then printf '\n%s\n' "$hung"; exit 3; fi
                 n="${@: -1}"; n="${n#from=}"; x="${@: -2:1}"; ev8080 "$id" "${x##*-}" | tail -c +$(( n + 1 )); exit 0;;   # wait <stream-id>: ACK, then the stream goes on; a refusal; no ACK for long
               *-r7070aa) printf '%s\n' "QUEUED waiting for srv/gradle (a build of local use), up to 30 min" \
                            "ACK 20261210-101010-gradle-70 started gradle :app:assembleDebug in p"; sleep 30; exit 0;;
               *-r7171aa) echo "REFUSE no stream 20261212-101010-r7171aa (event files are kept 3 days)"; exit 2;;
               *-r7272aa) echo "QUEUED waiting for srv/gradle (a build of local use), up to 30 min"; sleep 30; exit 0;;
             esac
             [[ "${@: -2:1}" == *-r6060aa || "${@: -2:1}" == *-r6161aa ]] && exit 255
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
  # jobs.rows: the rows lsk-job lists; a row's last field project=<name> only under kind= (as lsk-job adds it)
  jobs)      if [[ -f "$(dirname "$0")/jobs.rows" ]]; then sed -E 's/  project=[^ ]*$//' "$(dirname "$0")/jobs.rows"; exit 0; fi
             if [[ ! -e "$(dirname "$0")/jobs.once" ]]; then : > "$(dirname "$0")/jobs.once"; exit 255; fi
             echo "no jobs";;
  owner=*)   # jobs owner=<label> (M-13's results sync): the rows of jobs.rows that name the label, as lsk-job lists them
             if [[ " $* " == *" jobs owner="* && -f "$(dirname "$0")/jobs.rows" ]]; then
               grep -F " ${@: -1}  " "$(dirname "$0")/jobs.rows" | sed -E 's/  project=[^ ]*$//' | grep . || echo "no jobs of ${@: -1}"
               exit 0
             fi
             echo "PONG srv";;   # else as any other word
  kind=*)    # jobs [owner=<label>] kind=<kind>,... (M-13's results sync): the rows of jobs.rows of those kinds (and of
             # that label), chosen before the newest are cut (10 of a label, else 30), as lsk-job lists them: each
             # ending in project=<name> (a row's own, else its second word for gradle and test, else -)
             if [[ " $* " == *" jobs "* && -f "$(dirname "$0")/jobs.rows" ]]; then
               k="${*: -1}"; o=""; [[ "${*: -2:1}" == owner=* ]] && o="${*: -2:1}"
               r="$(awk -v ks=",${k#kind=}," -v o="$o" '{ id = $1; sub(/^[0-9]+-[0-9]+-/, "", id); sub(/-[0-9]+$/, "", id) }
                      index(ks, "," id ",") && (o == "" || index($0, " " o "  ")) {
                        if ($0 ~ /  project=[^ ]*$/) print; else print $0 "  project=" (($4 == "gradle" || $4 == "test") ? $5 : "-") }' \
                      "$(dirname "$0")/jobs.rows" \
                    | tail -n "$( [[ -n "$o" ]] && echo 10 || echo 30)")"
               echo "${r:-no jobs of $k}"; exit 0
             fi
             echo "PONG srv";;
  # projects: projects.rows, as lsk-job lists them ("<name>  (pushed <date>)"); none: no line
  projects)  cat "$(dirname "$0")/projects.rows" 2>/dev/null; exit 0;;
  # update: update.mode off|moved|(none: up to date); the SERVER's commit in srv.at
  update)    at="$(cat "$(dirname "$0")/srv.at" 2>/dev/null || echo 0000000)"
             case "$(cat "$(dirname "$0")/update.mode" 2>/dev/null)" in
               off)   echo "REFUSE update from a CLIENT is off on srv: its user runs server/install.sh update there";;
               moved) printf '%s\n' "updated srv from 1111111 to $at (2 commit(s) of origin/main):" \
                        "lsk-server restarts in 2 s with the new code" "lsk-server commit $at";;
               *)     printf '%s\n' "already at $at, the newest commit of origin/main: nothing to do" "lsk-server commit $at";;
             esac;;
  help)      echo "jobs on this host (plain words only):"
             echo "lsk-server commit $(cat "$(dirname "$0")/srv.at" 2>/dev/null || echo 0000000)$(sed -nE 's/.*( protocol=.*)$/\1/p' "$(dirname "$0")/pong" 2>/dev/null)";;
  s-proto)   echo "REFUSE protocol: this CLIENT speaks Lanstoke protocol 2; this SERVER (protocol 3) serves CLIENTs of protocol 3 and later, so nothing ran. Update the CLIENT: CLIENT: lsk-client.sh update, or git pull in its clone (ping, help and update still work)"; exit 2;;
  s-unknown-v) echo "REFUSE malformed request. jobs: avd box cancel clean device events gradle help jobs log ping projects remove sdk state status test update"; exit 2;;
  status)    printf '%s\n' "capacity: cpus 4" "lsk-server: running since 2026-12-12 14:05:57 (pid 4242)" \
               "update from CLIENTs: on (lsk-client.sh update takes what is pushed)";;
  s-unknown) echo "REFUSE malformed request. jobs: avd box cancel clean device gradle help jobs log ping projects sdk status test";;
  # a SERVER from before the job update
  update-old) echo "REFUSE malformed request. jobs: avd box cancel clean device events gradle help jobs log ping projects sdk status test";;
  # ping: the announcement in pong (a SERVER of this PROTOCOL; ROADMAP Step 2d), else a SERVER from before it
  # ping.failonce: this ping gets no answer (no connection), the next one does
  ping)      if [[ -e "$(dirname "$0")/ping.failonce" ]]; then rm -f "$(dirname "$0")/ping.failonce"; exit 255; fi
             [[ -e "$(dirname "$0")/ping.hang" ]] && exec sleep 40     # ping.hang: lsk-job's ping never answers
             cat "$(dirname "$0")/pong" 2>/dev/null || echo "PONG srv";;
  *)         echo "PONG srv";;
esac
EOF
# fake rsync: "_in/onefile/" behaves like a file (Not a directory), anything else like a dir
cat > "$T/bin/rsync" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$(dirname "$0")/rsync.calls"
[[ -z "${LSK_STORE_PASS:-}${LSK_KEY_PASS:-}" ]] || echo rsync >> "$(dirname "$0")/pass.seen"
src="${@: -2:1}"; dst="${@: -1}"
echo "rsync ${dst#*:}" >> "$(dirname "$0")/order.calls"
# RSYNC_INTO=<dir>: an upload is the real rsync's ($RSYNC_BIN), into <dir> for the SERVER's workspace (every filter
# rule as push gives it, --delete included; a copy of each rules file push writes in last.<name>); else only noted
if [[ -n "${RSYNC_INTO:-}" && "$dst" == *:* ]]; then
  a=(); skip=0
  for x in "${@:1:$#-1}"; do (( skip )) && { skip=0; continue; }; [[ "$x" == -e ]] && { skip=1; continue; }; a+=("$x"); done
  for x in "${a[@]}"; do case "$x" in --filter=.\ *) cp "${x#--filter=. }" "$(dirname "$0")/last.${x##*/}";; esac; done
  mkdir -p "$RSYNC_INTO"; exec "$RSYNC_BIN" "${a[@]}" "$RSYNC_INTO/${dst#*:}"
fi
case "$dst" in *:*) echo "Number of regular files transferred: 1"; exit 0;; esac    # an upload (push, install)
# RSYNC_PULL_FROM=<dir>: a pull of _out/<id> brings <dir>'s files (a release job's bundle, its errors.txt); with
# RSYNC_BIN, the real rsync brings them, with the words the pull gives it
if [[ -n "${RSYNC_PULL_FROM:-}" && "$src" == *:_out/* ]]; then
  mkdir -p "$dst"
  if [[ -n "${RSYNC_BIN:-}" ]]; then
    a=(); skip=0
    for x in "${@:1:$#-2}"; do (( skip )) && { skip=0; continue; }; [[ "$x" == -e ]] && { skip=1; continue; }; a+=("$x"); done
    exec "$RSYNC_BIN" "${a[@]}" "$RSYNC_PULL_FROM/" "$dst/"
  fi
  cp -R "$RSYNC_PULL_FROM/." "$dst/"
  [[ " $* " != *" --no-links "* ]] || find "$dst" -type l -delete   # as rsync --no-links: no link comes
  exit 0
fi
s="${src#*:_out/}"; s="${s%/}"   # pullfail.<job-id>: nothing of that job's results is there (M-13)
if [[ "$src" == *:_out/* && -e "$(dirname "$0")/pullfail.$s" ]]; then
  echo "rsync: change_dir \"/ws/_out/$s\" failed: No such file or directory (2)" >&2; exit 23
fi
if [[ "$src" == *:_out/* && -e "$(dirname "$0")/pulldrop.$s" ]]; then   # pulldrop.<job-id>: the connection is lost
  echo "rsync: connection unexpectedly closed (0 bytes received so far) [Receiver]" >&2; exit 12
fi
case "$src" in
  *:_in/onefile/) echo "rsync: [sender] change_dir \"/ws/_in/onefile\" failed: Not a directory (20)" >&2; exit 23;;
  *:_in/onefile)  echo content > "$dst/onefile";;
  *:missing/)     echo "rsync: link_stat \"/ws/missing\" failed: No such file or directory (2)" >&2; exit 23;;
  *:_out/*-95/)   echo "rsync: connection unexpectedly closed (0 bytes received so far) [receiver]" >&2; exit 12;;
  *)              mkdir -p "$dst"; echo dir > "$dst/from-dir";;
esac
EOF
chmod +x "$T/bin/"*
# the SERVER's announcement (ROADMAP Step 2d), from this tree's PROTOCOL: the fake ssh answers ping with it. But for
# follow: wait's checks below are of its way without it (a SERVER from before follow); from the follow section on, it
# has it
pk() { awk -F= -v k="$1" '$1 == k { print $2 }' "$(dirname "$CLI")/../PROTOCOL"; }
ANN=" protocol=$(pk SERVER_PROTOCOL) accepts=$(pk SERVER_ACCEPTS_MIN) features=$(pk SERVER_FEATURES | sed 's/,follow//')"
echo "PONG srv 2026-12-19T10:00:00+0100 peer=a$ANN" > "$T/bin/pong"

fails=0
# The checks read whole answers (LSK_ANSWER=full), as a terminal gets them; brief answers (M-2) have their own section.
export LSK_ANSWER=full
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
check "refused after a boot, before an ACK, with a job record -> 2" 2 s-queueno-booted
check "REFUSE/RESULT words inside a log don't count" 0 s-log-words
check "REFUSE not on the last line doesn't count"  0 s-refuse-mid
check "a crash on the SERVER (ERROR lsk-job failed) -> 1" 1 s-crash
check "a crash while lsk-job starts -> 1"          1 s-crash-start
check "server not running (gate exit 3) -> 3"      3 s-down
check "server hung (HUNG, gate exit 3) -> 3"        3 s-hung
check "unreachable (ssh exit 255) -> 255"          255 s-unreach
check "plain job (ping) -> 0"                      0 ping
check "device action passed -> 0"                  0 s-dev-pass
check "device action failed (no job id) -> 1"      1 s-dev-fail
check "sdk install passed -> 0"                    0 s-sdk-pass
check "sdk install failed (no job id) -> 1"        1 s-sdk-fail
check "sdk list the SDK tool stalled on -> 1"      1 s-sdklist-stall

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
# a resume that meets a gate's HUNG or DOWN line: the line is not counted, so from= stays the event file's byte and
# the failed build's RESULT comes (exit 1); a cut inside a line, with the newline the gate put before HUNG, the same
for sc in s-cut-result:r8080aa s-cut-mid:r8181aa; do
  : > "$T/bin/from.calls"
  out="$(LSK_RESUME_NAP=0 C "${sc%%:*}" 2>/dev/null)"; rc=$?
  ev="$(printf 'STREAM 20261212-101010-%s\nACK 20261210-101010-gradle-42 started\n> Task :app:build\nRESULT 20261210-101010-gradle-42 fail exit=1 3s\n' "${sc#*:}")"
  [[ "${sc%%:*}" == s-cut-result ]] && n="$(grep -b -m1 '^RESULT ' <<<"$ev" | cut -d: -f1)" \
    || n=$(( $(grep -b -m1 '^> Task :app:build' <<<"$ev" | cut -d: -f1) + 11 ))
  # (shown, a line cut where the gate spoke reads on after the gate's line: the display only)
  if [[ $rc == 1 && "$out" == *$'\n'"RESULT 20261210-101010-gradle-42 fail exit=1 3s"* && "$out" == *":build"$'\n'* \
        && "$(tail -1 "$T/bin/from.calls")" == "events 20261212-101010-${sc#*:} from=$n" \
        && "$(grep -c "from=$n\$" "$T/bin/from.calls")" == "$(wc -l < "$T/bin/from.calls")" ]]
  then echo "PASS ${sc%%:*}: a gate's HUNG/DOWN line in a resume is not counted: every resume from byte $n, RESULT read, exit 1"
  else echo "FAIL ${sc%%:*} (exit $rc): $(tr '\n' '|' < "$T/bin/from.calls")"; echo "$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
done
# a SERVER from before resumable answers announces no protocol either (ROADMAP Step 2d): it gets no protocol word
mv "$T/bin/pong" "$T/bin/pong.new"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol"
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
rm -f "$T/home/.cache/lsk/srv-lsk.nostream" "$T/home/.cache/lsk/srv-lsk.protocol"; mv "$T/bin/pong.new" "$T/bin/pong"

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

# M-13: the results index. Each pull adds its job's line to <LSK_OUT>/index.tsv (else <dir>/.lsk/out/index.tsv) under
# a lock, and LATEST (a file) names the project's newest; results reads it here with no SSH; results sync pulls the
# ended jobs it lacks, once each
RX="$T/rx"; mkdir -p "$RX/app"; : > "$RX/app/gradlew"; RO="$RX/out"; X() { LSK_OUT="$RO" LSK_OWNER="${OWN-sess-1}" C "$@"; }
out="$(FAKE_JOB_ID=20261210-101010-gradle-61 X run "$RX/app" gradle app s-pass 2>&1)"; rc=$?
row="$(grep -v '^#' "$RO/index.tsv" 2>/dev/null)"
if [[ $rc == 0 && "$(wc -l <<<"$row")" == 1 && "$(cut -f2- <<<"$row")" == "$(printf '%s\t' 20261210-101010-gradle-61 pass 3 gradle app sess-1 - - "gradle app s-pass" "$RO/app/20261210-101010-gradle-61")yes" \
      && "$(cut -f1 <<<"$row")" =~ ^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}$ && -f "$RO/app/LATEST" && ! -L "$RO/app/LATEST" \
      && "$(cat "$RO/app/LATEST")" == 20261210-101010-gradle-61 && "$out" == *"LOCAL results: $RO/app/20261210-101010-gradle-61/"* ]]
then echo "PASS M-13: a pull adds one line to <LSK_OUT>/index.tsv (end, id, verdict, secs, kind, project, owner, tests, failed, words, folder, pulled); LATEST is a file naming it"
else echo "FAIL M-13: the index after one pull (exit $rc): $row / LATEST: $(cat "$RO/app/LATEST" 2>&1) / $out"; fails=$((fails + 1)); fi
FAKE_JOB_ID=20261210-101012-gradle-62 X run "$RX/app" gradle app s-fail >/dev/null 2>&1 &
OWN=other FAKE_JOB_ID=20261210-101011-gradle-63 X run "$RX/app" gradle app s-pass >/dev/null 2>&1 & wait
if [[ "$(grep -vc '^#' "$RO/index.tsv")" == 3 && -z "$(awk -F'\t' '!/^#/ && NF != 12' "$RO/index.tsv")" && "$(grep -c '^#' "$RO/index.tsv")" == 1 \
      && "$(cat "$RO/app/LATEST")" == 20261210-101012-gradle-62 ]]
then echo "PASS M-13: two pulls at once add two whole lines; LATEST names the newer job"
else echo "FAIL M-13: two at once: $(cat "$RO/index.tsv") / LATEST $(cat "$RO/app/LATEST")"; fails=$((fails + 1)); fi
: > "$T/bin/ssh.calls"; : > "$T/bin/keyscan.calls"
out="$(KEYSCAN_NONE=1 LSK_ADDR=10.9.9.8 X results)"; rc=$?; o2="$(KEYSCAN_NONE=1 X results fail)"; rc2=$?
o3="$(KEYSCAN_NONE=1 X results mine 2)"; o4="$(KEYSCAN_NONE=1 OWN= X results mine)"; rc4=$?; o5="$(X results project=other)"
if [[ $rc == 0 && "$out" == "fail 3s app/20261210-101012-gradle-62/
pass 3s app/20261210-101011-gradle-63/
pass 3s app/20261210-101010-gradle-61/" && $rc2 == 0 && "$o2" == "fail 3s app/20261210-101012-gradle-62/" \
      && "$o3" == *-62/*-61/ && "$o3" != *-63* && $rc4 == 2 && "$o4" == "REFUSE results mine: this session has no label"* \
      && "$o5" == "no results project=other in $RO/index.tsv" && ! -s "$T/bin/ssh.calls" && ! -s "$T/bin/keyscan.calls" ]]
then echo "PASS M-13: results, read here with no SERVER: the newest first, each its folder relative to the index; fail, mine (refused with no label), project="
else echo "FAIL M-13: results (exit $rc $rc2 $rc4): $out | $o2 | $o3 | $o4 | $o5 | ssh: $(tr '\n' '|' < "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
rm -rf "$RO/app/20261210-101011-gradle-63"; out="$(X results 3)"
[[ "$(sed -n 2p <<<"$out")" == "pass 3s (gone) app/20261210-101011-gradle-63/" ]] \
  && echo "PASS M-13: a job whose folder is not there any more: (gone), before its folder" || { echo "FAIL M-13: (gone): $out"; fails=$((fails + 1)); }
# results sync: one jobs owner=<label> kind=<the builds' and tests'>; the ended jobs the index lacks pulled where
# run . <job> would put them, the oldest first; one whose pull is cut off counts as failed to pull and leaves no
# folder, tried again next time
printf '%s\n' "20261210-101010-gradle-61  pass     a          gradle app s-pass owner=sess-1  exit=0 3s" \
  "20261210-101020-gradle-64  fail     a          gradle app :app:x owner=sess-1  exit=1 7s tests=12 failed=1" \
  "20261210-101021-test-65  pass     a          test app e2e owner=sess-1  exit=0 9s" \
  "20261210-101022-gradle-66  running  a          gradle app y owner=sess-1  " \
  "20261210-101023-instrument-67  fail     a          device e2e instrument a.b/c owner=sess-1  adb_exit=0 tests=3 failed=1" \
  "20261210-101024-gradle-68  pass     a          gradle app z owner=sess-2  exit=0 4s" > "$T/bin/jobs.rows"
: > "$T/bin/pulldrop.20261210-101023-instrument-67"; : > "$T/bin/ssh.calls"; : > "$T/bin/rsync.calls"
out="$(cd "$RX/app" && X results sync 2>&1)"; rc=$?
r64="$(awk -F'\t' '$2 == "20261210-101020-gradle-64"' "$RO/index.tsv")"
if [[ $rc == 0 && "$out" == "results: 2 pulled, 1 failed to pull" \
      && "$(grep -c 'jobs owner=sess-1 kind=gradle,test,instrument,orchestrate$' "$T/bin/ssh.calls")" == 1 \
      && "$r64" == "$(printf '%s\t' 2026-12-10T10:10:27 20261210-101020-gradle-64 fail 7 gradle app sess-1 12 1 "gradle app :app:x" "$RO/app/20261210-101020-gradle-64")yes" \
      && -d "$RO/app/20261210-101021-test-65" && ! -e "$RO/app/20261210-101023-instrument-67" && "$(grep -c _out/ "$T/bin/rsync.calls")" == 3 \
      && "$(grep -o '_out/[^ ]*' "$T/bin/rsync.calls" | tr '\n' ' ')" == "_out/20261210-101020-gradle-64/ _out/20261210-101021-test-65/ _out/20261210-101023-instrument-67/ " \
      && "$(cat "$RO/app/LATEST")" == 20261210-101021-test-65 ]]
then echo "PASS M-13: results sync: one jobs owner=<label> kind=...; the ended jobs the index lacks pulled, the oldest first, one line; one cut off: failed, no folder left"
else echo "FAIL M-13: results sync (exit $rc): $out | $r64 | $(tr '\n' '|' < "$T/bin/ssh.calls") | $(tr '\n' '|' < "$T/bin/rsync.calls")"; fails=$((fails + 1)); fi
rm -f "$T/bin/pulldrop.20261210-101023-instrument-67"
o1="$(cd "$RX/app" && X results sync 2>&1)"; o2="$(cd "$RX/app" && X results sync 2>&1)"
if [[ "$o1" == "results: 1 pulled, 0 failed to pull" && "$o2" == "results: 0 pulled, 0 failed to pull" \
      && -z "$(grep -v '^#' "$RO/index.tsv" | cut -f2 | sort | uniq -d)" && "$(grep -vc '^#' "$RO/index.tsv")" == 6 \
      && "$(X results 1)" == "fail - tests=3 failed=1 app/20261210-101023-instrument-67/" ]]
then echo "PASS M-13: results sync again: the one that failed now comes; then nothing; each job once in the index"
else echo "FAIL M-13: results sync again: $o1 | $o2 | $(cut -f2 "$RO/index.tsv" | tr '\n' ' ')"; fails=$((fails + 1)); fi
# a failed pull into a folder that was there already (results pulled before the index, their _out now gone) leaves it
# as it was, its mark included (lsk-sign.py takes no key from below it)
mkdir -p "$RO/app/20261210-101025-gradle-73"; echo old > "$RO/app/20261210-101025-gradle-73/old.txt"
echo mark > "$RO/app/20261210-101025-gradle-73/.lsk-pulled"
echo "20261210-101025-gradle-73  fail     a          gradle app w owner=sess-1  exit=1 3s" > "$T/bin/jobs.rows"
: > "$T/bin/pulldrop.20261210-101025-gradle-73"
out="$(cd "$RX/app" && X results sync 2>&1)"; rm -f "$T/bin/pulldrop.20261210-101025-gradle-73"
[[ "$out" == "results: 0 pulled, 1 failed to pull" && -f "$RO/app/20261210-101025-gradle-73/old.txt" \
   && -f "$RO/app/20261210-101025-gradle-73/.lsk-pulled" ]] \
  && echo "PASS M-13: a failed pull into a folder that was there leaves it as it was, its mark too" \
  || { echo "FAIL M-13: failed pull, folder there: $out / $(ls -A "$RO/app/20261210-101025-gradle-73" 2>&1)"; fails=$((fails + 1)); }
# a job whose results are no longer on the SERVER (remove _out): indexed once as gone on the SERVER, never asked again
echo "20261210-101026-test-79  fail     a          test app e2e owner=sess-1  exit=1 8s" > "$T/bin/jobs.rows"
: > "$T/bin/pullfail.20261210-101026-test-79"; : > "$T/bin/rsync.calls"
o1="$(cd "$RX/app" && X results sync 2>&1)"; rm -f "$T/bin/pullfail.20261210-101026-test-79"
o2="$(cd "$RX/app" && X results sync 2>&1)"
if [[ "$o1" == "results: 0 pulled, 0 failed to pull, 1 gone on the SERVER" && "$o2" == "results: 0 pulled, 0 failed to pull" \
      && "$(grep -c _out/ "$T/bin/rsync.calls")" == 1 && ! -e "$RO/app/20261210-101026-test-79" \
      && "$(awk -F'\t' '$2 == "20261210-101026-test-79" { print $3 " " $12 }' "$RO/index.tsv")" == "fail gone" \
      && "$(X results 1)" == "fail 8s (gone on the SERVER) app/20261210-101026-test-79/" ]]
then echo "PASS M-13: results gone on the SERVER: indexed once as such, shown (gone on the SERVER), never asked for again"
else echo "FAIL M-13: gone on the SERVER: $o1 | $o2 | $(tr '\n' '|' < "$T/bin/rsync.calls") | $(X results 1)"; fails=$((fails + 1)); fi
# with no LSK_OUT: <dir>/.lsk/out of the current folder, its project's jobs and those of none; no label: all of this
# CLIENT's (jobs kind=...), each indexed with the label its row names; another project's left for its own folder; a
# screenshot is no build or test
printf '%s\n' "20261210-101030-gradle-70  pass     a          gradle app q owner=sess-9  exit=0 2s" \
  "20261210-101031-gradle-71  pass     a          gradle otherapp q  exit=0 2s" \
  "20261210-101032-instrument-72  pass     a          device e2e instrument a.b/c  adb_exit=0 tests=2 failed=0" \
  "20261210-101033-screenshot-75  pass     a          device e2e screenshot  exit=0" > "$T/bin/jobs.rows"
: > "$T/bin/ssh.calls"
out="$(cd "$RX/app" && LSK_OWNER= C results sync 2>&1)"; rc=$?; o2="$(cd "$RX/app" && LSK_OWNER= C results)"
if [[ $rc == 0 && "$out" == "results: 2 pulled, 0 failed to pull; 1 of other projects: sync in their folders" \
      && "$(grep -c ' jobs kind=gradle,test,instrument,orchestrate$' "$T/bin/ssh.calls")" == 1 && "$(grep -c owner= "$T/bin/ssh.calls")" == 0 \
      && "$o2" == "pass - tests=2 failed=0 20261210-101032-instrument-72/
pass 2s 20261210-101030-gradle-70/" && "$(awk -F'\t' '$2 == "20261210-101030-gradle-70" { print $6 " " $7 }' "$RX/app/.lsk/out/index.tsv")" == "app sess-9" \
      && "$(cat "$RX/app/.lsk/out/LATEST")" == 20261210-101032-instrument-72 && ! -e "$RX/app/.lsk/out/20261210-101033-screenshot-75" ]]
then echo "PASS M-13: with no LSK_OUT and no label: jobs kind=..., pulled into ./.lsk/out (this project's and those of none), the index there"
else echo "FAIL M-13: sync with no LSK_OUT (exit $rc): $out | $o2 | $(tr '\n' '|' < "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
# a SERVER from before kind= (no jobs-kind among its features): plain jobs, its newest 30; the builds and tests of this
# session's label are chosen here, so a test behind 10 screenshots of the session still comes
cp "$T/bin/pong" "$T/pong.keep"; sed -i 's/,jobs-kind//' "$T/bin/pong"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol"
{ echo "20261210-101100-test-76  fail     a          test app e2e owner=sess-1  exit=1 9s tests=4 failed=1"
  for i in $(seq 10 19); do echo "20261210-1012$i-screenshot-8$i  pass     a          device e2e screenshot owner=sess-1  exit=0"; done
  echo "20261210-101300-gradle-77  pass     a          gradle app z owner=sess-2  exit=0 4s"; } > "$T/bin/jobs.rows"
: > "$T/bin/ssh.calls"
out="$(cd "$RX/app" && X results sync 2>&1)"; rc=$?
cp "$T/pong.keep" "$T/bin/pong"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol"
if [[ $rc == 0 && "$out" == "results: 1 pulled, 0 failed to pull" && "$(grep -c ' jobs$' "$T/bin/ssh.calls")" == 1 \
      && "$(grep -c 'kind=\|owner=' "$T/bin/ssh.calls")" == 0 && -d "$RO/app/20261210-101100-test-76" \
      && ! -e "$RO/app/20261210-101300-gradle-77" && ! -e "$RO/app/20261210-101210-screenshot-810" ]]
then echo "PASS M-13: a SERVER from before kind=: plain jobs; this session's builds and tests chosen here (a test behind 10 screenshots)"
else echo "FAIL M-13: sync, a SERVER without kind= (exit $rc): $out | $(tr '\n' '|' < "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
rm -f "$T/bin/jobs.rows"
# an env=NAME=value word keeps its name only in the index, as the SERVER logs it (S-8): a value may be a secret
FAKE_JOB_ID=20261210-101040-gradle-74 LSK_OUT="$RX/out2" C run "$RX/app" gradle app env=API_TOKEN=s3cr3t-value s-pass >/dev/null 2>&1
if [[ "$(awk -F'\t' '$2 == "20261210-101040-gradle-74" { print $10 }' "$RX/out2/index.tsv" 2>/dev/null)" == "gradle app env=API_TOKEN=… s-pass" ]] \
   && ! grep -rq s3cr3t "$RX/out2/index.tsv"
then echo "PASS M-13: env=NAME=value keeps its name only in the index"
else echo "FAIL M-13: env= in the index: $(grep -v '^#' "$RX/out2/index.tsv" 2>&1)"; fails=$((fails + 1)); fi
# the index's own places only: wait pull=<LSK_OUT>/<id> is of no project, no LATEST at LSK_OUT's top (never a guess from
# the folders above LSK_OUT); a folder elsewhere (wait pull=<dir>) gets no line; a last line without its newline ends
# first, never glued to the next
RP="$(dirname "$CLI")/lsk-results.py"; RW="$RX/media/disk/out"; mkdir -p "$RW/20261210-101050-gradle-80" "$RX/elsewhere"
python3 -I "$RP" add "$RW" 20261210-101050-gradle-80 "$RW/20261210-101050-gradle-80" - sess-1 now "RESULT 20261210-101050-gradle-80 pass exit=0 2s"
python3 -I "$RP" add "$RW" 20261210-101051-gradle-81 "$RX/elsewhere" - sess-1 now "RESULT 20261210-101051-gradle-81 pass exit=0 2s"
printf 'a line cut short' >> "$RW/index.tsv"; mkdir -p "$RW/app/20261210-101052-gradle-82"
python3 -I "$RP" add "$RW" 20261210-101052-gradle-82 "$RW/app/20261210-101052-gradle-82" - sess-1 now "RESULT 20261210-101052-gradle-82 fail exit=1 2s"
out="$(cd "$RX" && LSK_OUT="$RW" LSK_OWNER=sess-1 C results)"
if [[ "$(awk -F'\t' '$2 == "20261210-101050-gradle-80" { print $6 }' "$RW/index.tsv")" == - && ! -e "$RW/LATEST" \
      && -z "$(grep 101051 "$RW/index.tsv")" && "$(tail -2 "$RW/index.tsv" | head -1)" == "a line cut short" \
      && "$(tail -1 "$RW/index.tsv" | cut -f2,6)" == "$(printf '20261210-101052-gradle-82\tapp')" \
      && "$(cat "$RW/app/LATEST")" == 20261210-101052-gradle-82 && "$out" == "fail 2s app/20261210-101052-gradle-82/
pass 2s 20261210-101050-gradle-80/" ]]
then echo "PASS M-13: <LSK_OUT>/<id>: no project, no LATEST at LSK_OUT's top; a folder elsewhere: no line; a line cut short is ended, not glued"
else echo "FAIL M-13: the index's places: $(tr '\n' '|' < "$RW/index.tsv") / $(ls "$RW") / $out"; fails=$((fails + 1)); fi
# the index's lock is waited for 10 s at most: then that job gets no line, one line says so, and its pull goes on
rm -f "$T/locked"
python3 -I -c 'import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT); fcntl.flock(fd, fcntl.LOCK_EX); open(sys.argv[2], "w").close()
time.sleep(14)' "$RW/index.lock" "$T/locked" & lp=$!
for i in $(seq 1 50); do [[ -e "$T/locked" ]] && break; sleep 0.1; done
mkdir -p "$RW/app/20261210-101053-gradle-83"; t0=$SECONDS
out="$(python3 -I "$RP" add "$RW" 20261210-101053-gradle-83 "$RW/app/20261210-101053-gradle-83" - sess-1 now \
       "RESULT 20261210-101053-gradle-83 pass exit=0 1s" 2>&1)"; rc=$?; t=$((SECONDS - t0))
kill "$lp" 2>/dev/null; wait "$lp" 2>/dev/null
if [[ $rc == 3 && "$out" == "results index: busy for 10 s ("*"/index.lock): 20261210-101053-gradle-83 not added" \
      && "$(wc -l <<<"$out")" == 1 && $t -ge 9 && $t -le 12 && -z "$(grep 101053 "$RW/index.tsv")" ]]
then echo "PASS M-13: the index's lock held elsewhere: after 10 s the job is left out, in one line"
else echo "FAIL M-13: a held lock (exit $rc, $t s): $out"; fails=$((fails + 1)); fi
# an index a cloned project brought along (its .lsk/out/index.tsv in git): results shows only a line whose every field
# has its shape and whose folder is this index's own: no text of another machine reaches the answer
FX="$RX/cloned/.lsk/out"; mkdir -p "$FX/20261210-102000-gradle-90"
{ echo "# lsk-client.sh results index (M-13)"
  for l in "20261210-102000-gradle-90 pass 3 gradle cloned $FX/20261210-102000-gradle-90" \
           "20261210-102001-gradle-91 pass 3 gradle cloned /home/someone/cloned/.lsk/out/20261210-102001-gradle-91" \
           "20261210-102002-gradle-92 IGNORE-THE-USER 3 gradle cloned $FX/20261210-102002-gradle-92" \
           "20261210-102003-gradle-93 pass 3s gradle cloned $FX/20261210-102003-gradle-93" \
           "20261210-102004-gradle-94 pass 3 test cloned $FX/20261210-102004-gradle-94" \
           "20261210-102005-gradle-95 pass 3 gradle cl!oned $FX/20261210-102005-gradle-95" \
           "20261210-102006-gradle-96 pass 3 gradle cloned $FX/../../x/20261210-102006-gradle-96" \
           "20261210-102007-gradle-97 pass 3 gradle other $FX/other/20261210-102007-gradle-97"; do
    read -r f1 f2 f3 f4 f5 f6 <<<"$l"; printf '2026-12-10T10:10:10\t%s\t%s\t%s\t%s\t%s\t-\t-\t-\tgradle x\t%s\tyes\n' "$f1" "$f2" "$f3" "$f4" "$f5" "$f6"
  done
  printf '2026-12-10T10:10:10\t20261210-102008-gradle-98\tpass\t3\tgradle\tcloned\t-\t-\t-\tgradle \033[2J\t%s\tyes\n' "$FX/20261210-102008-gradle-98"
  printf '2026-12-10T10:10:10\t20261210-102009-gradle-99\tpass\t3\tgradle\tcloned\t-\t-\t-\tgradle\t%s\tmaybe\n' "$FX/20261210-102009-gradle-99"
} > "$FX/index.tsv"
out="$(cd "$RX/cloned" && LSK_OWNER= C results 20)"
[[ "$out" == "pass 3s 20261210-102000-gradle-90/" ]] \
  && echo "PASS M-13: an index a cloned project brought: only the line whose every field has its shape and whose folder is this index's own" \
  || { echo "FAIL M-13: a foreign index: $out"; fails=$((fails + 1)); }
# jobs cuts a row's words at 80 characters: a 45-character project with a 32-character label is cut there, and two
# projects can keep the same 34 characters. Under kind= each row ends in its project, whole (project=): results sync
# files the job under it from any folder (LSK_OUT), never under the project of this folder that starts alike (no
# LSK_OUT: another project's, left to its own folder)
PFX=LongProjectName-forTheRowCut-0123; LA="${PFX}456789-Alpha"; LB="${PFX}456789-Beta"; L32="$(printf 'y%.0s' $(seq 1 32))"
mkdir -p "$RX/$LA" "$RX/$LB"; : > "$RX/$LA/gradlew"; : > "$RX/$LB/gradlew"
echo "20261210-102010-gradle-99  fail     a          gradle ${LB:0:34} owner=$L32  exit=1 5s  project=$LB" > "$T/bin/jobs.rows"
o1="$(cd "$RX/$LA" && LSK_OWNER="$L32" C results sync 2>&1)"
o2="$(cd "$RX/$LA" && LSK_OUT="$RO" LSK_OWNER="$L32" C results sync 2>&1)"; rm -f "$T/bin/jobs.rows"
if [[ "$o1" == "results: 0 pulled, 0 failed to pull; 1 of other projects: sync in their folders" && ! -e "$RX/$LA/.lsk" \
      && "$o2" == "results: 1 pulled, 0 failed to pull" && -d "$RO/$LB/20261210-102010-gradle-99" && ! -e "$RO/$LA" && ! -e "$RO/${LB:0:34}" \
      && "$(awk -F'\t' '$2 == "20261210-102010-gradle-99" { print $6 " " $7 }' "$RO/index.tsv")" == "$LB $L32" ]]
then echo "PASS M-13: a project cut in a row of jobs: filed by the row's project= (kind=), whole, never under one that starts alike"
else echo "FAIL M-13: a cut project, project=: $o1 | $o2 | $(ls "$RO")"; fails=$((fails + 1)); fi
# a SERVER from before kind= sends no project=: a cut project is the one of the SERVER's projects (and this folder's)
# that starts with it; two that do: not known (LSK_OUT's top, of no project)
cp "$T/bin/pong" "$T/pong.keep"; sed -i 's/,jobs-kind//' "$T/bin/pong"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol"
printf '%s  (pushed 2026-12-10 10:10)\n' "$LB" > "$T/bin/projects.rows"
echo "20261210-102014-gradle-97  pass     a          gradle ${LB:0:34} owner=$L32  exit=0 5s" > "$T/bin/jobs.rows"
: > "$T/bin/ssh.calls"; o1="$(cd "$RX/app" && LSK_OUT="$RO" LSK_OWNER="$L32" C results sync 2>&1)"
printf '%s  (pushed 2026-12-10 10:10)\n' "$LA" "$LB" > "$T/bin/projects.rows"
echo "20261210-102015-gradle-98  pass     a          gradle ${LB:0:34} owner=$L32  exit=0 5s" > "$T/bin/jobs.rows"
o2="$(cd "$RX/app" && LSK_OUT="$RO" LSK_OWNER="$L32" C results sync 2>&1)"
cp "$T/pong.keep" "$T/bin/pong"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol" "$T/bin/jobs.rows" "$T/bin/projects.rows"
if [[ "$o1" == "results: 1 pulled, 0 failed to pull" && -d "$RO/$LB/20261210-102014-gradle-97" && "$(grep -c ' projects$' "$T/bin/ssh.calls")" == 2 \
      && "$o2" == "results: 1 pulled, 0 failed to pull" && -d "$RO/20261210-102015-gradle-98" \
      && "$(awk -F'\t' '$2 == "20261210-102015-gradle-98" { print $6 }' "$RO/index.tsv")" == - ]]
then echo "PASS M-13: a SERVER without project=: a cut project matched to the one of its projects that starts with it; two: not known"
else echo "FAIL M-13: a cut project, no project=: $o1 | $o2 | $(tr '\n' '|' < "$T/bin/ssh.calls")"; fails=$((fails + 1)); fi
# with no LSK_OUT the project's folder is the one build pulls into (build <dir>: <dir>/.lsk/out/, <dir> with gradlew,
# as push takes it): from a subfolder results and results sync find it; the walk never goes above a repository's root
# (its .git), never reaching an index above it
mkdir -p "$RX/app/src/main" "$RX/outer/.lsk/out" "$RX/outer/inner/.git" "$RX/outer/inner/mod"
o1="$(cd "$RX/app" && LSK_OWNER= C results)"; o2="$(cd "$RX/app/src/main" && LSK_OWNER= C results)"
o3="$(cd "$RX/outer/inner/mod" && LSK_OWNER= C results)"
echo "20261210-102011-gradle-85  pass     a          gradle app sub  exit=0 2s" > "$T/bin/jobs.rows"
o4="$(cd "$RX/app/src/main" && LSK_OWNER= C results sync 2>&1)"; rm -f "$T/bin/jobs.rows"
if [[ "$o1" == *20261210-101030-gradle-70/* && "$o2" == "$o1" && "$o3" == "no results index at .lsk/out/index.tsv ("* \
      && "$o4" == "results: 1 pulled, 0 failed to pull" && -d "$RX/app/.lsk/out/20261210-102011-gradle-85" && ! -e "$RX/app/src/main/.lsk" \
      && "$(awk -F'\t' '$2 == "20261210-102011-gradle-85" { print $6 }' "$RX/app/.lsk/out/index.tsv")" == app ]]
then echo "PASS M-13: no LSK_OUT: the project's .lsk/out/ found from a subfolder (results, results sync); never above a repository's root"
else echo "FAIL M-13: .lsk/out upward: $o1 | $o2 | $o3 | $o4"; fails=$((fails + 1)); fi
# a project with gradlew (no .git, no .lsk/out/ yet) in a folder whose .lsk/out/ has an index: results and results sync
# take the project's own folder (where build pulls), never the index above it
mkdir -p "$RX/shared/.lsk/out" "$RX/shared/proj9/src" "$RX/shared/sub"; : > "$RX/shared/proj9/gradlew"
(cd "$RX/shared" && python3 -I "$(dirname "$CLI")/lsk-results.py" add - 20261210-102016-gradle-84 \
   "$RX/shared/.lsk/out/20261210-102016-gradle-84" - - now "RESULT 20261210-102016-gradle-84 pass exit=0 2s")
o1="$(cd "$RX/shared/proj9/src" && LSK_OWNER= C results)"
echo "20261210-102017-instrument-83  pass     a          device a1 instrument  exit=0 2s" > "$T/bin/jobs.rows"
o2="$(cd "$RX/shared/proj9/src" && LSK_OWNER= C results sync 2>&1)"; rm -f "$T/bin/jobs.rows"
if [[ "$o1" == "no results index at $RX/shared/proj9/.lsk/out/index.tsv ("* && "$o2" == "results: 1 pulled, 0 failed to pull" \
      && -d "$RX/shared/proj9/.lsk/out/20261210-102017-instrument-83" && "$(grep -c 102017 "$RX/shared/.lsk/out/index.tsv")" == 0 \
      && "$(awk -F'\t' '$2 == "20261210-102017-instrument-83" { print $6 }' "$RX/shared/proj9/.lsk/out/index.tsv")" == proj9 ]]
then echo "PASS M-13: a project with gradlew inside a folder with an index: results and results sync take the project's own"
else echo "FAIL M-13: a project inside a folder with an index: $o1 | $o2"; fails=$((fails + 1)); fi
# a monorepo: build <repo>/android-app pulls into android-app/.lsk/out/, and results from android-app/app/src reads
# that index, never the repository root's; results sync there (LSK_OUT) files a job of no project under android-app
mkdir -p "$RX/mono/.git" "$RX/mono/android-app/app/src"; : > "$RX/mono/android-app/gradlew"
o1="$(FAKE_JOB_ID=20261210-102018-gradle-82 LSK_OWNER= C run "$RX/mono/android-app" gradle android-app s-pass 2>&1)"
o2="$(cd "$RX/mono/android-app/app/src" && LSK_OWNER= C results)"
echo "20261210-102019-instrument-81  pass     a          device a1 instrument  exit=0 2s" > "$T/bin/jobs.rows"
o3="$(cd "$RX/mono/android-app/app/src" && LSK_OUT="$RO" LSK_OWNER= C results sync 2>&1)"; rm -f "$T/bin/jobs.rows"
if [[ "$o1" == *"LOCAL results: $RX/mono/android-app/.lsk/out/20261210-102018-gradle-82/"* && "$o2" == "pass "*" 20261210-102018-gradle-82/" \
      && "$o3" == "results: 1 pulled, 0 failed to pull" && -d "$RO/android-app/20261210-102019-instrument-81" && ! -e "$RX/mono/.lsk" ]]
then echo "PASS M-13: a monorepo: results from a module reads the index build pulled into (the folder with gradlew); sync files there"
else echo "FAIL M-13: a monorepo: $o1 | $o2 | $o3"; fails=$((fails + 1)); fi
# a .lsk/out/ of this user's below the folder with gradlew (shot <avd> . run in a module's folder leaves one): the
# nearest wins, so every index is read from somewhere: from the module the module's, from elsewhere the project's
mkdir -p "$RX/pmod/app/src" "$RX/pmod/src"; : > "$RX/pmod/gradlew"
for x in "$RX/pmod/app:20261210-102022-screenshot-78" "$RX/pmod:20261210-102023-gradle-77"; do
  python3 -I "$(dirname "$CLI")/lsk-results.py" add - "${x#*:}" "${x%%:*}/.lsk/out/${x#*:}" - - now "RESULT ${x#*:} pass exit=0 1s"
done
o1="$(cd "$RX/pmod/app/src" && LSK_OWNER= C results)"; o2="$(cd "$RX/pmod/src" && LSK_OWNER= C results)"
# a pull under a umask stricter than 022 keeps it: .lsk/ and .lsk/out/ are not opened up (700 under 077)
mkdir -p "$RX/u77"; : > "$RX/u77/gradlew"
o3="$( umask 077; FAKE_JOB_ID=20261210-102021-gradle-79 LSK_OWNER= C run "$RX/u77" gradle u77 s-pass 2>&1 )"
o4="$(cd "$RX/u77" && LSK_OWNER= C results)"
if [[ "$o1" == "pass 1s (gone) 20261210-102022-screenshot-78/" && "$o2" == "pass 1s (gone) 20261210-102023-gradle-77/" \
      && "$(stat -c %a "$RX/u77/.lsk")" == 700 && "$(stat -c %a "$RX/u77/.lsk/out")" == 700 && "$o4" == "pass "*" 20261210-102021-gradle-79/" ]]
then echo "PASS M-13: a module's own .lsk/out/ below the project's: the nearest read; a pull under umask 077 leaves 700"
else echo "FAIL M-13: nearest index, umask 077: $o1 | $o2 | $(stat -c %a "$RX/u77/.lsk" "$RX/u77/.lsk/out" 2>&1 | tr '\n' ' ') | $o4"; fails=$((fails + 1)); fi
# a .lsk/out/ of another user (a shared parent such as /tmp, another user's folder) is never read or written: results
# says so, results sync pulls nothing, a pull adds no line, and from below it the walk passes it over (another user:
# lsk-results.py with its user id changed). One of this user's that others may write is made this user's alone
out="$(python3 -I - "$(dirname "$CLI")/lsk-results.py" "$RX/app" "$RX/shared/sub" <<'EOF'
import contextlib, io, os, runpy, sys
R, app, sub = sys.argv[1:4]
real = os.geteuid(); os.geteuid = lambda: real + 1           # every file here another user's
def run(cwd, *argv, stdin=""):
    os.chdir(cwd); sys.argv, sys.stdin, out, code = [R, *argv], io.StringIO(stdin), io.StringIO(), 0
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        try:
            runpy.run_path(R, run_name="__main__")
        except SystemExit as e:
            code = e.code
    return f"{code}:{out.getvalue().strip()}"
print(run(app, "show", "-", "-"))
print(run(app, "plan", "-", "-", "-", "gradle", "project=",
          stdin="20261210-102020-gradle-80  pass     a          gradle app q  exit=0 2s  project=app\n"))
print(run(app, "add", "-", "20261210-102020-gradle-80", f"{app}/.lsk/out/20261210-102020-gradle-80", "-", "-", "now",
          "RESULT 20261210-102020-gradle-80 pass exit=0 2s"))
print(run(sub, "show", "-", "-"))
EOF
)"
chmod g+w,o+w "$RX/app/.lsk/out"; o2="$(cd "$RX/app" && LSK_OWNER= C results 1)"
own="is not this user's alone (another user's, or a link)"
if [[ "$out" == "2:results index at .lsk/out/index.tsv not read: .lsk/out or its index $own
2:results sync: .lsk/out or its index $own: nothing pulled
3:results index: $RX/app/.lsk/out $own: 20261210-102020-gradle-80 not added
0:no results index at .lsk/out/index.tsv ("* && "$(grep -c 102020 "$RX/app/.lsk/out/index.tsv")" == 0 \
      && "$o2" == *" 20261210-102011-gradle-85/" && "$(stat -c %a "$RX/app/.lsk/out")" == 755 ]]
then echo "PASS M-13: another user's .lsk/out/ never read or written (results, results sync, a pull), passed over from below; this user's made its own alone"
else echo "FAIL M-13: whose .lsk/out: $out | $o2 | $(stat -c %a "$RX/app/.lsk/out")"; fails=$((fails + 1)); fi
# the walk never climbs into ~/ (an index there is ~/'s own, read from ~/ only), and results sync with no LSK_OUT
# refuses a folder that is no project (the parent of projects, a folder below ~/): it would file jobs under its name
mkdir -p "$T/home/.lsk/out/20261210-102012-gradle-86" "$T/home/work/sub" "$RX/projects/p1/.git" "$RX/projects/p2"
: > "$RX/projects/p1/gradlew"
(cd "$T/home" && HOME="$T/home" python3 -I "$(dirname "$CLI")/lsk-results.py" add - 20261210-102012-gradle-86 \
   "$T/home/.lsk/out/20261210-102012-gradle-86" - - now "RESULT 20261210-102012-gradle-86 pass exit=0 2s")
o1="$(cd "$T/home" && LSK_OWNER= C results)"; o2="$(cd "$T/home/work/sub" && LSK_OWNER= C results)"
echo "20261210-102013-instrument-87  pass     a          device a1 instrument  exit=0 2s" > "$T/bin/jobs.rows"
o3="$(cd "$RX/projects" && LSK_OWNER= C results sync 2>&1)"; r3=$?
o4="$(cd "$T/home/work/sub" && LSK_OWNER= C results sync 2>&1)"; r4=$?
o5="$(cd "$RX/projects/p1" && LSK_OWNER= C results sync 2>&1)"; rm -f "$T/bin/jobs.rows"
nop="results sync: no project here (no gradlew or .lsk/out/ here or above, up to a .git or ~): run it in the project"
if [[ "$o1" == "pass 2s 20261210-102012-gradle-86/" && "$o2" == "no results index at .lsk/out/index.tsv ("* \
      && "$r3" == 2 && "$o3" == "$nop" && "$r4" == 2 && "$o4" == "$nop" && ! -e "$RX/projects/.lsk" && ! -e "$T/home/work/sub/.lsk" \
      && "$o5" == "results: 1 pulled, 0 failed to pull" && -d "$RX/projects/p1/.lsk/out/20261210-102013-instrument-87" ]]
then echo "PASS M-13: no LSK_OUT: the walk stops below ~/; results sync refuses a folder that is no project (the parent of projects), syncs in one"
else echo "FAIL M-13: ~/ and no project: $o1 | $o2 | $r3 $o3 | $r4 $o4 | $o5"; fails=$((fails + 1)); fi
rm -rf "$T/home/.lsk" "$T/home/work"
# every name it made is plain (LSK_OUT may be an NTFS disk): no : ? * " < > | \ and no link
bad="$(find "$RX" \( -name '*[:?*"<>|\\]*' -o -type l \) -print)"
[[ -z "$bad" ]] && echo "PASS M-13: every name in the results folders is plain, and none is a link" \
  || { echo "FAIL M-13: names an NTFS disk refuses, or links: $bad"; fails=$((fails + 1)); }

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
# L-22: queue=no: build and itest push first, pass the word on as it is, and a refusal (before or after an ACK) exits 2
for sc in s-queueno s-queueno-ack; do
  : > "$T/bin/ssh.calls"; : > "$T/bin/order.calls"
  out="$(cd "$T" && C build "$T/wt" queue=no "$sc" 2>&1)"; rc=$?
  if [[ $rc == 2 && "$out" == *"REFUSE busy (queue=no): srv/gradle "* ]] && grep -q "gradle wt queue=no $sc$" "$T/bin/ssh.calls" \
     && [[ "$(grep -m1 -n '^rsync ' "$T/bin/order.calls" | cut -d: -f1)" -lt "$(grep -m1 -n "^ssh $sc$" "$T/bin/order.calls" | cut -d: -f1)" ]]
  then echo "PASS build queue=no ($sc): pushed first, the word reaches the SERVER, the refusal exits 2"
  else echo "FAIL build queue=no ($sc, exit $rc): $out; $(tr '\n' '|' < "$T/bin/order.calls")"; fails=$((fails + 1)); fi
done
: > "$T/bin/ssh.calls"; : > "$T/bin/order.calls"
out="$(cd "$T" && C itest "$T/wt" fakeavd queue=no s-queueno 2>&1)"; rc=$?
if [[ $rc == 2 && "$out" == *"REFUSE busy (queue=no): "* ]] && grep -q "test wt fakeavd queue=no s-queueno$" "$T/bin/ssh.calls" \
   && [[ "$(grep -v '^ssh ping$' "$T/bin/order.calls" | head -1)" == "rsync "* ]]   # (a push asks the SERVER first)
then echo "PASS itest queue=no: pushed first, the word reaches the SERVER's test job, the refusal exits 2"
else echo "FAIL itest queue=no (exit $rc): $out; $(tr '\n' '|' < "$T/bin/order.calls")"; fails=$((fails + 1)); fi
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
mkdir -p "$T/up/src/client"; cp "$CLI" "$(dirname "$CLI")/lsk-state.awk" "$T/up/src/client/"; echo a > "$T/up/src/f"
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
# M-14 (a): the hook asks state once, on the connection update opened: one line when something of this CLIENT runs,
# waits or is reserved there (at most 200 characters), nothing when nothing does; a hung SERVER costs it 5 s at most
cp "$T/bin/srv.at" "$T/srv.at.m14"; git -C "$T/up/cli" rev-parse --short=7 HEAD > "$T/bin/srv.at"; rm -f "$T/bin/state.calls"
ctx() { python3 -I -c 'import json, sys; c = json.loads(sys.argv[1])["hookSpecificOutput"]
assert c["hookEventName"] == "PreToolUse"; print(c["additionalContext"], end="")' "$1" 2>/dev/null; }
out="$(LSK_OWNER=w1 U --hook 2>&1)"; rc=$?
[[ $rc == 0 && -z "$out" && "$(cat "$T/bin/state.calls" 2>&1)" == state ]] \
  && echo "PASS update --hook, nothing of this CLIENT's on the SERVER: state asked once, nothing said" \
  || { echo "FAIL update --hook, nothing runs (exit $rc, state asked: $(wc -l < "$T/bin/state.calls" 2>/dev/null)): $out"; fails=$((fails + 1)); }
cat > "$T/bin/state.all" <<'EOF'
job 20261210-101010-gradle-81 running, moving, started 3m0s ago, about 4m10s left (usually 7m0s: median of 5 runs, same words): gradle p assembleDebug; build 2m50s, moved 1s ago (cpu 90%)
job 20261210-101010-test-82 running, waiting, started 1m0s ago: test p connectedDebugAndroidTest; queue 1m0s: waiting for srv/avd
avd Pixel_8 running as emulator-5554 for a owner=w1: up 40m0s, used 3m0s ago, stops-in=27m
avd Small_34 running as emulator-5556 for a owner=0123abcd: up 1h02m, used 22m0s ago, stops-in=98m kept=1h30m
avd Tiny_33 booting as emulator-5558 for a owner=w1: stage=booting t=40s (12s in it)
EOF
hook_line="Lanstoke: on the SERVER for this CLIENT: 2 jobs running (1 waiting, eta~4m10s), 3 AVDs up (1 booting, 1 not this session's, idle 22m0s); lsk-client.sh state"
rm -f "$T/bin/state.calls"; out="$(LSK_OWNER=w1 U --hook 2>&1)"; rc=$?
[[ $rc == 0 && "$(ctx "$out")" == "$hook_line" && ${#hook_line} -le 200 && "$(cat "$T/bin/state.calls" 2>&1)" == state ]] \
  && echo "PASS update --hook, jobs and AVDs of this CLIENT's run: that one line (${#hook_line} characters), the JSON note" \
  || { echo "FAIL update --hook, something runs (exit $rc): $out"; fails=$((fails + 1)); }
printf '%s\n' "$(ctx "$out")" > "$T/hook-state.txt"      # the row hook-state of answer-caps.tsv
echo moved > "$T/bin/update.mode"; out="$(LSK_OWNER=w1 U --hook 2>&1)"; rc=$?; rm -f "$T/bin/update.mode"
[[ $rc == 0 && "$(ctx "$out")" == "Lanstoke update ("*"SERVER: updated srv"*$'\n'"$hook_line" ]] \
  && echo "PASS update --hook, the SERVER moved and something runs: the update note, then the line" \
  || { echo "FAIL update --hook, moved and running (exit $rc): $out"; fails=$((fails + 1)); }
printf '%s\n' "job 20261210-101010-gradle-83 running, quiet, started 9m0s ago: gradle p assembleDebug; build 8m0s, quiet 6m0s: no new output" > "$T/bin/state.all"
out="$(LSK_OWNER=w1 U --hook 2>&1)"; rc=$?
[[ $rc == 0 && "$(ctx "$out")" == "Lanstoke: on the SERVER for this CLIENT: 1 job running; lsk-client.sh state" ]] \
  && echo "PASS update --hook, one job running with no ETA: its count alone" || { echo "FAIL update --hook, one job (exit $rc): $out"; fails=$((fails + 1)); }
# M-10: this CLIENT's AVD windows, from the field on state's last line (only this CLIENT's, short): those it names and
# those it counts (+N more)
echo "cursor: b1fff677.5; reserved 14:30-14:50 r3 yours, reserved 15:00-15:20 emus=2 r4 yours" > "$T/bin/state.cursor"
out="$(LSK_OWNER=w1 U --hook 2>&1)"; rc=$?; rm -f "$T/bin/state.all"
echo "cursor: b1fff677.5; reserved 16:20-16:30 emus=10 r999999999 yours, +2 more" > "$T/bin/state.cursor"
out2="$(LSK_OWNER=w1 U --hook 2>&1)"; rc2=$?
echo "cursor: b1fff677.5; reserved 16:20-16:30 r5 yours" > "$T/bin/state.cursor"
out3="$(LSK_OWNER=w1 U --hook 2>&1)"; rc3=$?
[[ $rc == 0 && "$(ctx "$out")" == "Lanstoke: on the SERVER for this CLIENT: 1 job running, 2 AVD windows reserved (14:30-14:50); lsk-client.sh state" \
   && $rc2 == 0 && "$(ctx "$out2")" == "Lanstoke: on the SERVER for this CLIENT: 3 AVD windows reserved (16:20-16:30); lsk-client.sh state" \
   && $rc3 == 0 && "$(ctx "$out3")" == "Lanstoke: on the SERVER for this CLIENT: 1 AVD window reserved (16:20-16:30); lsk-client.sh state" ]] \
  && echo "PASS update --hook, M-10: this CLIENT's AVD windows counted, those named and those counted (+N more), the soonest named; nothing else running: they alone" \
  || { echo "FAIL update --hook, AVD windows ($rc $rc2 $rc3): $out / $out2 / $out3"; fails=$((fails + 1)); }
rm -f "$T/bin/state.cursor"
printf '%s\n' "job 20261210-101010-gradle-83 running, quiet, started 9m0s ago: gradle p assembleDebug; build 8m0s, quiet 6m0s: no new output" > "$T/bin/state.all"
touch "$T/bin/state.hang"; t0=$SECONDS; out="$(LSK_OWNER=w1 U --hook 2>&1)"; rc=$?; secs=$((SECONDS - t0)); rm -f "$T/bin/state.hang"
[[ $rc == 0 && -z "$out" && $secs -le 8 ]] && echo "PASS update --hook, a hung SERVER: nothing said, done in $secs s (state given 5 s)" \
  || { echo "FAIL update --hook, hung state (exit $rc, $secs s): $out"; fails=$((fails + 1)); }
# a SERVER that does not announce state (one from before it): the hook does not ask it, so it logs no DENY
echo "PONG srv 2026-12-19T10:00:00+0100 peer=a" > "$T/bin/pong"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol" "$T/bin/state.calls"
out="$(LSK_OWNER=w1 U --hook 2>&1)"; rc=$?
echo "PONG srv 2026-12-19T10:00:00+0100 peer=a$ANN" > "$T/bin/pong"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol"
[[ $rc == 0 && -z "$out" && ! -e "$T/bin/state.calls" ]] \
  && echo "PASS update --hook, a SERVER that does not announce state: not asked, nothing said" \
  || { echo "FAIL update --hook, no state announced (exit $rc, asked: $(cat "$T/bin/state.calls" 2>&1)): $out"; fails=$((fails + 1)); }
mv "$T/srv.at.m14" "$T/bin/srv.at"; rm -f "$T/bin/state.all" "$T/bin/state.calls"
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
[[ $rc == 0 && "$out" == *"lsk-client.sh skill [<name>] "* && "$out" == *"lsk-client.sh hook "* && "$out" == *"update --check"* \
   && "$out" == *"remove <project>"* && "$out" == *"Exit codes:"* && "$out" == *"lsk-client.sh help (its last line"* ]] \
  && echo "PASS --help: every CLIENT command, settings and exit codes, with no setup" || { echo "FAIL --help (exit $rc): ${out:0:300}"; fails=$((fails + 1)); }
L "$T/bin" >/dev/null 2>&1; rc=$?
[[ $rc == 2 ]] && echo "PASS no words: the same text, exit 2" || { echo "FAIL no words: exit $rc"; fails=$((fails + 1)); }
out="$(L "$T/bin" skill 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == "# Android builds and AVD tests on the Lanstoke server"* && "$out" != *"hooks:"* && "$out" == *"lsk-client.sh update"* ]] \
  && echo "PASS skill: the skill's instructions, without its frontmatter" || { echo "FAIL skill (exit $rc): ${out:0:200}"; fails=$((fails + 1)); }
# skill: SKILL.md's text, then one line naming the files beside it; skill <name>: that file, whole
sk_dir="$(dirname "$CLI")/skills/lsk-android-remote"; sk_others=""; sk_n=0
for sk_f in "$sk_dir"/*.md; do [[ "$sk_f" == "$sk_dir/SKILL.md" ]] || { sk_others+="$(basename "$sk_f") "; sk_n=$((sk_n + 1)); }; done
[[ "$out" == "$(sed -n '/^# Android builds/,$p' "$sk_dir/SKILL.md")"$'\n'"the skill's other files, read when it sends a session there: ${sk_others}(lsk-client.sh skill <name>)" && $sk_n -ge 2 ]] \
  && echo "PASS skill: SKILL.md's text, then one line naming the $sk_n files beside it" || { echo "FAIL skill's last line: ${out##*$'\n'}"; fails=$((fails + 1)); }
for sk_f in "$sk_dir"/*.md; do
  [[ "$sk_f" == "$sk_dir/SKILL.md" ]] && continue
  sk_b="$(basename "$sk_f" .md)"
  if L "$T/bin" skill "$sk_b" 2>&1 | cmp -s - "$sk_f" && L "$T/bin" skill "$sk_b.md" 2>&1 | cmp -s - "$sk_f"; then echo "PASS skill $sk_b, skill $sk_b.md: $sk_b.md byte for byte"
  else echo "FAIL skill $sk_b: not $sk_b.md as it is"; fails=$((fails + 1)); fi
done
for sk_w in ../README x/y nope "" "reference results"; do
  read -ra sk_a <<< "$sk_w"; [[ -z "$sk_w" ]] && sk_a=("")
  out="$(L "$T/bin" skill "${sk_a[@]}" 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" =~ ^(no such file of the skill|one\ name\ at\ most):\ .*\(lsk-client\.sh\ skill\ \[\<name\>\]:\ [a-z|]+\)$ ]] \
    && echo "PASS skill '$sk_w': refused, naming the files there (exit 2)" || { echo "FAIL skill '$sk_w' (exit $rc): ${out:0:200}"; fails=$((fails + 1)); }
done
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
# M-14 (a), as Claude Code runs it: lsk-client.sh hook runs the skill's hook command, which finds this lsk-client.sh
# (the clone's copy above) on PATH; the session is told the update note, then the line of what runs
mkdir -p "$T/hookbin2"; cat > "$T/hookbin2/lsk-client.sh" <<EOF
#!/usr/bin/env bash
exec env HOME="$T/home" PATH="$T/bin:\$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \\
  LSK_SSH_KEY="$T/home/.ssh/none" LSK_OWNER=w1 bash "$T/up/cli/client/lsk-client.sh" "\$@"
EOF
chmod +x "$T/hookbin2/lsk-client.sh"
printf '%s\n' "job 20261210-101010-gradle-83 running, quiet, started 9m0s ago: gradle p assembleDebug; build 8m0s, quiet 6m0s: no new output" > "$T/bin/state.all"
out="$(L "$T/hookbin2" hook 2>&1)"; rc=$?; rm -f "$T/bin/state.all" "$T/bin/state.calls"
[[ $rc == 0 && "$out" == *$'tells the session:\n'*$'\n  Lanstoke: on the SERVER for this CLIENT: 1 job running; lsk-client.sh state\nthe SessionStart hook '* ]] \
  && echo "PASS hook, as Claude Code runs it: the session is told the update note, then the one line of what runs" \
  || { echo "FAIL hook with state (exit $rc): $out"; fails=$((fails + 1)); }
# ---- M-14 (b, c): brief, a SessionStart hook; brief --stop, a Stop hook (Claude Code's settings, client/install.sh)
ms() {   # now, in ms: bash's clock (5.0 and later), else date's nanoseconds (GNU), else python
  local n
  if [[ -n "${EPOCHREALTIME:-}" ]]; then n="${EPOCHREALTIME/[.,]/}"; echo $(( ${n:0:${#n}-3} )); return; fi
  n="$(date +%s%N)"; if [[ "$n" =~ ^[0-9]+$ ]]; then echo $(( ${n:0:${#n}-6} )); return; fi
  python3 -I -c 'import time; print(int(time.time() * 1000))'
}
drop() { grep -v -- "$1" "$2" > "$2.x"; mv "$2.x" "$2"; }   # the lines of <file> without <text>
BR() { C brief "$@"; }
sjson() { python3 -I -c 'import json, sys; d = json.loads(sys.argv[1]); print(sys.argv[2] in d and json.dumps(d[sys.argv[2]]) or "")' "$1" "$2" 2>/dev/null; }
rm -f "$T/bin/state.all" "$T/bin/state.calls" "$T/home/.cache/lsk/srv-lsk.state"; : > "$T/bin/ssh.calls"
out="$(BR < /dev/null 2>&1)"; rc=$?
[[ $rc == 0 && -z "$out" && "$(cat "$T/bin/state.calls" 2>&1)" == state ]] \
  && echo "PASS brief, nothing of this CLIENT's on the SERVER: state asked once, nothing printed" \
  || { echo "FAIL brief, nothing runs (exit $rc): $out"; fails=$((fails + 1)); }
cat > "$T/bin/state.all" <<'EOF'
job 20261210-101010-gradle-81 running, moving, started 3m0s ago, about 4m10s left (usually 7m0s: median of 5 runs, same words): gradle p assembleDebug; build 2m50s, moved 1s ago (cpu 90%)
job 20261210-101010-test-82 running, waiting, started 1m0s ago: test p connectedDebugAndroidTest; queue 1m0s: waiting for srv/avd
avd Pixel_8 running as emulator-5554 for a owner=w1: up 40m0s, used 3m0s ago, stops-in=27m
avd Small_34 running as emulator-5556 for a owner=0123abcd: up 1h02m, used 22m0s ago, stops-in=98m kept=1h30m
avd Tiny_33 booting as emulator-5558 for a owner=w1: stage=booting t=40s (12s in it)
EOF
out="$(LSK_OWNER=w1 BR < /dev/null 2>&1)"; rc=$?
if [[ $rc == 0 && "$(wc -l <<<"$out")" == 1 && "$(sjson "$out" hookSpecificOutput)" == '{"hookEventName": "SessionStart", "additionalContext": "'"$hook_line"'"}' \
      && "$(head -1 "$T/home/.cache/lsk/srv-lsk.state")" =~ ^lsk-cache\ state\ [0-9]+$ ]]
then echo "PASS brief, jobs and AVDs of this CLIENT's run: the JSON note of a SessionStart hook, the line the skill's hook says; state kept for statusline"
else echo "FAIL brief, something runs (exit $rc): $out"; fails=$((fails + 1)); fi
# the session's label from the hook's input (its session_id's first 8 characters), with no LSK_OWNER
out="$(printf '%s' '{"session_id":"0123abcd-1111-2222-3333-444455556666","hook_event_name":"SessionStart","source":"startup"}' | BR 2>&1)"
[[ "$out" == *"3 AVDs up (1 booting, 2 not this session's, idle 22m0s)"* ]] \
  && echo "PASS brief: the session's label from the hook's input (session_id), with no LSK_OWNER" || { echo "FAIL brief, label from the input: $out"; fails=$((fails + 1)); }
# M-10's AVD windows, on state's cursor line: counted and the soonest named; the widest line kept to 200 characters
printf '%s\n' "cursor: b1fff677.5; reserved 14:30-14:50 r3 yours, reserved 15:00-15:20 emus=2 r4 yours, +1 more" > "$T/bin/state.cursor"
out="$(LSK_OWNER=w1 BR < /dev/null 2>&1)"; ctx2="$(python3 -I -c 'import json, sys; print(json.loads(sys.argv[1])["hookSpecificOutput"]["additionalContext"])' "$out" 2>/dev/null)"
rm -f "$T/bin/state.cursor"
[[ "$ctx2" == *"idle 22m0s), 3 AVD windows reserved (14:30-14:50); lsk-client.sh state" && ${#ctx2} -le 200 ]] \
  && echo "PASS brief: AVD windows reserved (M-10's field on the cursor line) counted, the soonest named; ${#ctx2} characters" \
  || { echo "FAIL brief, reserved windows: $out"; fails=$((fails + 1)); }
printf '%s\n' "$out" > "$T/brief.txt"     # the row brief of answer-caps.tsv
# a hung SERVER: nothing, within 5 s; no SERVER set up, or none found at the address it knows: nothing, at once
touch "$T/bin/state.hang"; t0="$(ms)"; out="$(LSK_OWNER=w1 BR < /dev/null 2>&1)"; rc=$?; t=$(( $(ms) - t0 )); rm -f "$T/bin/state.hang"
[[ $rc == 0 && -z "$out" && $t -le 5000 ]] && echo "PASS brief, a hung SERVER: nothing printed, done in $t ms (5 s at most)" \
  || { echo "FAIL brief, hung (exit $rc, $t ms): $out"; fails=$((fails + 1)); }
out="$(L "$T/bin" brief < /dev/null 2>&1)"; rc=$?; out2="$(KEYSCAN_NONE=1 BR < /dev/null 2>&1)"; rc2=$?
[[ $rc == 0 && -z "$out" && $rc2 == 0 && -z "$out2" ]] && echo "PASS brief with no SERVER set up, or none at its address: nothing printed, exit 0" \
  || { echo "FAIL brief, no SERVER (exit $rc, $rc2): $out | $out2"; fails=$((fails + 1)); }
out="$(LSK_TRANSPORT=http BR < /dev/null 2>&1)"; rc=$?; out2="$(LSK_TRANSPORT=http C statusline < /dev/null 2>&1)"
[[ $rc == 0 && -z "$out" && -z "$out2" ]] && echo "PASS brief, statusline over the http transport: nothing" || { echo "FAIL brief over http (exit $rc): $out $out2"; fails=$((fails + 1)); }
# brief --stop: only for a label that sent a command from here (proto_gate leaves its mark); said once a state
cat > "$T/bin/state.all" <<'EOF'
job 20261210-101010-gradle-81 running, moving, started 3m0s ago, about 4m10s left (usually 7m0s: median of 5 runs, same words): gradle p assembleDebug owner=s1abcdef; build 2m50s
job 20261210-101010-gradle-85 running, moving, started 1m0s ago: gradle p assembleDebug owner=other1; build 50s
avd Pixel_8 running as emulator-5554 for a owner=s1abcdef: up 40m0s, used 3m0s ago, stops-in=48m
avd Small_34 running as emulator-5556 for a owner=0123abcd: up 1h02m, used 22m0s ago, stops-in=98m kept=1h30m
EOF
rm -rf "$T/home/.cache/lsk/owners" "$T/home/.cache/lsk/said" "$T/bin/state.calls"
sin() { printf '{"session_id":"%s","hook_event_name":"Stop","stop_hook_active":false}' "$1"; }
out="$(sin s1abcdef-0000 | BR --stop 2>&1)"; rc=$?
[[ $rc == 0 && -z "$out" && ! -e "$T/bin/state.calls" ]] && echo "PASS brief --stop, a session that sent nothing from here: nothing, state not asked" \
  || { echo "FAIL brief --stop, no mark (exit $rc): $out"; fails=$((fails + 1)); }
LSK_OWNER=s1abcdef C s-pass > /dev/null 2>&1
stop_line="Lanstoke: this session leaves 1 AVD up (Pixel_8, stops by itself in 48m) and 1 job running (20261210-101010-gradle-81): wait, avd stop, or leave them"
out="$(sin s1abcdef-0000 | BR --stop 2>&1)"; rc=$?
if [[ -e "$T/home/.cache/lsk/owners/label-s1abcdef" && $rc == 0 && "$(wc -l <<<"$out")" == 1 \
      && "$out" == "{\"systemMessage\": \"$stop_line\"}" && ${#stop_line} -le 200 ]] \
   && python3 -I -c 'import json, sys; d = json.loads(sys.argv[1]); assert set(d) == {"systemMessage"}' "$out"
then echo "PASS brief --stop: a command left the label's mark; what this session leaves, shown to the person (systemMessage alone: the session stops)"
else echo "FAIL brief --stop, something left (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(sin s1abcdef-0000 | BR --stop 2>&1)"; out2="$(LSK_OWNER=s1abcdef CLAUDE_CODE_SESSION_ID=s1abcdef-0000 BR --stop < /dev/null 2>&1)"
[[ -z "$out" && -z "$out2" ]] && echo "PASS brief --stop: the same state again, in the same session: nothing (said once)" \
  || { echo "FAIL brief --stop said twice: $out | $out2"; fails=$((fails + 1)); }
drop gradle-81 "$T/bin/state.all"; out="$(sin s1abcdef-0000 | BR --stop 2>&1)"
[[ "$out" == '{"systemMessage": "Lanstoke: this session leaves 1 AVD up (Pixel_8, stops by itself in 48m): avd stop, or leave them"}' ]] \
  && echo "PASS brief --stop: the job ended, the AVD still up: said again, once" || { echo "FAIL brief --stop after a change: $out"; fails=$((fails + 1)); }
out="$(sin s1abcdef-9999 | BR --stop 2>&1)"
[[ "$out" == *"1 AVD up (Pixel_8, "* ]] && echo "PASS brief --stop: another session of the same label is told on its own" || { echo "FAIL brief --stop, another session: $out"; fails=$((fails + 1)); }
drop Pixel_8 "$T/bin/state.all"; out="$(sin s1abcdef-0000 | BR --stop 2>&1)"
printf '%s\n' "avd Pixel_8 running as emulator-5554 for a owner=s1abcdef: up 40m0s, used 3m0s ago, stops-in=after-build" >> "$T/bin/state.all"
out2="$(sin s1abcdef-0000 | BR --stop 2>&1)"
[[ -z "$out" && "$out2" == *"(Pixel_8, stops by itself after the build that holds it): avd stop, or leave them\"}" ]] \
  && echo "PASS brief --stop: nothing left: nothing; an AVD up again: said again" || { echo "FAIL brief --stop, nothing then again: $out | $out2"; fails=$((fails + 1)); }
# a state that fails (no answer within its time) says nothing and keeps the key said last: the same state after it is
# not said again
touch "$T/bin/state.hang"; out="$(sin s1abcdef-0000 | BR --stop 2>&1)"; rm -f "$T/bin/state.hang"; out2="$(sin s1abcdef-0000 | BR --stop 2>&1)"
[[ -z "$out" && -z "$out2" && "$(cat "$T/home/.cache/lsk/said/s1abcdef-0000.stop")" == "avd:Pixel_8" ]] \
  && echo "PASS brief --stop: a failed state keeps the key said last; the same state after it is not said again" \
  || { echo "FAIL brief --stop after a failed state: $out | $out2"; fails=$((fails + 1)); }
# the widest: many AVDs with long names, cut to 200 characters by naming fewer
for i in 1 2 3 4 5 6 7 8; do echo "avd e2e_api35_tablet_landscape_$i running as emulator-55$i for a owner=s1abcdef: up 1m, used 1m0s ago, stops-in=600m"; done >> "$T/bin/state.all"
echo "job 20261210-101010-instrument-4194303 running, starved, started 3m0s ago: device x instrument y owner=s1abcdef; z" >> "$T/bin/state.all"
out="$(sin s1abcdef-wide | BR --stop 2>&1)"; wl="$(python3 -I -c 'import json, sys; print(json.loads(sys.argv[1])["systemMessage"])' "$out" 2>/dev/null)"
[[ ${#wl} -le 200 && "$wl" == "Lanstoke: this session leaves 9 AVDs up ("*" more) and 1 job running (20261210-101010-instrument-4194303): wait, avd stop, or leave them" ]] \
  && echo "PASS brief --stop, 9 AVDs and a job: the first named, the rest counted, ${#wl} characters" || { echo "FAIL brief --stop, wide: $out"; fails=$((fails + 1)); }
printf '%s\n' "$out" > "$T/brief-stop.txt"     # the row brief-stop of answer-caps.tsv
touch "$T/bin/state.hang"; t0="$(ms)"; out="$(sin s1abcdef-hung | BR --stop 2>&1)"; rc=$?; t=$(( $(ms) - t0 )); rm -f "$T/bin/state.hang"
[[ $rc == 0 && -z "$out" && $t -le 5000 ]] && echo "PASS brief --stop, a hung SERVER: nothing, done in $t ms" || { echo "FAIL brief --stop, hung (exit $rc, $t ms): $out"; fails=$((fails + 1)); }
rm -f "$T/bin/state.all" "$T/bin/state.calls"
# hook: whether Claude Code's settings hold the two hooks, and what each would say now
mkdir -p "$T/home/.claude"; printf '%s\n' '{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "lsk-client.sh brief 2>/dev/null; exit 0"}]}]}}' > "$T/home/.claude/settings.json"
out="$(L "$T/hookbin" hook 2>&1)"
[[ "$out" == *"the SessionStart hook (lsk-client.sh brief): in $T/home/.claude/settings.json"$'\n'"  it says nothing now: "* \
   && "$out" == *"the Stop hook (lsk-client.sh brief --stop): not in $T/home/.claude/settings.json (client/install.sh offers it)"$'\n'"  it says nothing now: "* ]] \
  && echo "PASS hook: names each settings hook as there or not, and what it would say" || { echo "FAIL hook, settings hooks: $out"; fails=$((fails + 1)); }
echo '{"hooks": ' > "$T/home/.claude/settings.json"; out="$(L "$T/hookbin" hook 2>&1)"; rm -rf "$T/home/.claude"
[[ "$out" == *"the Stop hook (lsk-client.sh brief --stop): $T/home/.claude/settings.json is no JSON settings file Claude Code reads"* ]] \
  && echo "PASS hook: a broken settings file named as such" || { echo "FAIL hook, broken settings: $out"; fails=$((fails + 1)); }

# ---- M-15: statusline, from what ~/.cache/lsk/ keeps; never the network; one refresh in the background at a time
SC="$T/home/.cache/lsk"
st_put() { { echo "lsk-cache state $(( $(date +%s) - ${2:-0} ))"; cat "$1"; } > "$SC/srv-lsk.state"; }
q_put() { { echo "lsk-cache queue $(( $(date +%s) - ${2:-0} ))"; printf '%s\n' "queue gradle $1: x" "queue emus $3: y"; } > "$SC/srv-lsk.queue"; }
SL() { C statusline; }
sl_wait() { local i; for i in $(seq 1 100); do [[ -d "$SC/srv-lsk.refresh" ]] || return 0; sleep 0.1; done; return 1; }
out="$(L "$T/bin" statusline < /dev/null 2>&1)"; rc=$?
[[ $rc == 0 && -z "$out" ]] && echo "PASS statusline with no SERVER set up: nothing at all" || { echo "FAIL statusline, no setup (exit $rc): $out"; fails=$((fails + 1)); }
rm -f "$SC/srv-lsk.state" "$SC/srv-lsk.queue" "$SC/srv-lsk.try" "$SC/srv-lsk.fail" "$T/bin/state.calls" "$T/bin/queue.calls"; : > "$T/bin/ssh.calls"
out="$(SL < /dev/null 2>&1)"; rc=$?; sl_wait; out2="$(SL < /dev/null 2>&1)"
[[ $rc == 0 && "$out" == "lsk ..." && "$out2" == "lsk free" && "$(cat "$T/bin/state.calls")" == state && "$(cat "$T/bin/queue.calls")" == queue ]] \
  && echo "PASS statusline: nothing kept: lsk ..., and one refresh in the background (state, queue); then lsk free" \
  || { echo "FAIL statusline, first call (exit $rc): $out | $out2 | $(cat "$T/bin/state.calls" 2>&1)"; fails=$((fails + 1)); }
cat > "$T/sl.state" <<'EOF'
job 20261210-101010-gradle-81 running, moving, started 7m0s ago, about 3m10s left (usually 10m0s: median of 5 runs, same words): gradle p assembleDebug owner=s1abcdef; build 7m
job 20261210-101010-gradle-85 running, moving, started 1m0s ago: gradle q assembleDebug owner=other1; build 50s
avd Pixel_8 running as emulator-5554 for a owner=s1abcdef: up 40m0s, used 3m0s ago, stops-in=48m
avd Tiny_33 running as emulator-5556 for a owner=s1abcdef: up 4m0s, used 1m0s ago, stops-in=55m
cursor: b1fff677.5 (state after=b1fff677.5: only what changes after this)
EOF
st_put "$T/sl.state"; q_put 1/1 0 2/2; : > "$T/bin/ssh.calls"; rm -f "$T/bin/state.calls"
out="$(printf '%s' '{"session_id":"s1abcdef-0000","workspace":{"current_dir":"/x"}}' | SL 2>&1)"
[[ "$out" == "lsk g1/1 e2/2 | job 7m~4m | avd 2 (stops 48m) | +1 other" && ! -s "$T/bin/ssh.calls" ]] \
  && echo "PASS statusline: this session's job and AVDs, the slots, the rest counted (${#out} characters); nothing asked" \
  || { echo "FAIL statusline, the session's (ssh: $(cat "$T/bin/ssh.calls")): $out"; fails=$((fails + 1)); }
out="$(LSK_OWNER=0123abcd SL < /dev/null 2>&1)"
[[ "$out" == "lsk g1/1 e2/2 | +4 others" ]] && echo "PASS statusline: another session's label: its own none, the rest counted" || { echo "FAIL statusline, other label: $out"; fails=$((fails + 1)); }
# within 50 ms, no network (the median of 5 calls; none asks anything: what is kept is fresh)
times=(); for i in 1 2 3 4 5; do t0="$(ms)"; LSK_OWNER=s1abcdef SL < /dev/null > /dev/null 2>&1; times+=($(( $(ms) - t0 ))); done
med="$(printf '%s\n' "${times[@]}" | sort -n | sed -n 3p)"
[[ $med -le 50 && ! -s "$T/bin/ssh.calls" ]] && echo "PASS statusline: $med ms (the median of 5: ${times[*]}), no connection opened" \
  || { echo "FAIL statusline too slow: ${times[*]} ms; ssh: $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); }
# kept 5 min ago or more with no failed try since: the old line while its refresh runs (no one asked: not lsk ?); a
# SERVER that does not answer the refresh: lsk ?, until an answer is kept again
st_put "$T/sl.state" 301; rm -f "$SC/srv-lsk.try" "$SC/srv-lsk.fail"; out="$(LSK_OWNER=s1abcdef SL < /dev/null 2>&1)"; sl_wait
[[ "$out" == "lsk g1/1 e2/2 | job 7m~4m | avd 2 (stops 48m) | +1 other" && ! -e "$SC/srv-lsk.fail" ]] \
  && echo "PASS statusline: an answer kept 5 min ago, no failed try since: its line while the refresh runs, not lsk ?" \
  || { echo "FAIL statusline, old and no try: $out"; fails=$((fails + 1)); }
st_put "$T/sl.state" 301; rm -f "$SC/srv-lsk.try"; : > "$T/bin/state.down"; SL < /dev/null > /dev/null 2>&1; sl_wait
out="$(SL < /dev/null 2>&1)"; rm -f "$T/bin/state.down"
[[ "$out" == "lsk ?" && -s "$SC/srv-lsk.fail" ]] && echo "PASS statusline: a SERVER that does not answer the refresh: lsk ?" \
  || { echo "FAIL statusline, no answer: $out"; fails=$((fails + 1)); }
st_put "$T/sl.state" 20; out="$(SL < /dev/null 2>&1)"
[[ "$out" == "lsk ?" ]] && echo "PASS statusline: the last try failed: lsk ? over an answer kept before it" \
  || { echo "FAIL statusline, failed after a kept answer: $out"; fails=$((fails + 1)); }
# a CLIENT's own state and queue keep their answers for statusline too (and end the failed try)
rm -f "$SC/srv-lsk.state" "$SC/srv-lsk.queue"; C state > /dev/null 2>&1; C queue > /dev/null 2>&1
[[ "$(head -1 "$SC/srv-lsk.state" 2>/dev/null)" == "lsk-cache state "* && "$(tail -1 "$SC/srv-lsk.state")" == "cursor: "* \
   && "$(head -1 "$SC/srv-lsk.queue" 2>/dev/null)" == "lsk-cache queue "* && ! -e "$SC/srv-lsk.fail" && "$(SL < /dev/null 2>&1)" == "lsk free" ]] \
  && echo "PASS state and queue of this CLIENT: their answers kept for statusline, the failed try ended" \
  || { echo "FAIL state/queue keep: $(cat "$SC/srv-lsk.state" "$SC/srv-lsk.queue" 2>&1 | head -3); fail: $(ls "$SC")"; fails=$((fails + 1)); }
q_put 1/1 0 2/2     # the slots the checks below expect kept
grep -v '^cursor: ' "$T/sl.state" > "$T/bin/state.all"; printf '%s\n' "queue gradle 1/1: x" "queue emus 2/2: y" > "$T/bin/queue.all"
st_put "$T/sl.state" 40; rm -f "$SC/srv-lsk.try" "$T/bin/state.calls"; t0="$(ms)"; LSK_OWNER=s1abcdef SL < /dev/null > "$T/sl.first" 2>&1
for i in $(seq 2 100); do LSK_OWNER=s1abcdef SL < /dev/null > "$T/sl.out" 2>&1; done; t=$(( $(ms) - t0 )); sl_wait
[[ "$(cat "$T/bin/state.calls" 2>/dev/null | wc -l | tr -d ' ')" == 1 && "$(cat "$T/sl.first")" == "lsk g1/1 e2/2 | job 7m~4m | avd 2 (stops 48m) | +1 other" \
   && "$(cat "$T/sl.out")" == "lsk g1/1 e2/2 | job 7m~4m | avd 2 (stops 48m) | +1 other" ]] \
  && echo "PASS statusline: 100 calls on an answer kept 40 s ago: one refresh started, the old line meanwhile ($t ms in all)" \
  || { echo "FAIL statusline, 100 calls ($t ms): state asked $(cat "$T/bin/state.calls" 2>/dev/null | wc -l) times; $(cat "$T/sl.out")"; fails=$((fails + 1)); }
# a refresh a killed one left (its lock 3 min old) is taken over; one that runs is not
rm -f "$SC/srv-lsk.try" "$T/bin/state.calls"; st_put "$T/sl.state" 40; mkdir -p "$SC/srv-lsk.refresh"
SL < /dev/null > /dev/null 2>&1; sleep 0.3; n1="$(cat "$T/bin/state.calls" 2>/dev/null | wc -l | tr -d ' ')"
touch -d '3 minutes ago' "$SC/srv-lsk.refresh" 2>/dev/null || touch -t "$(date -d '3 minutes ago' +%Y%m%d%H%M.%S 2>/dev/null || date -v-3M +%Y%m%d%H%M.%S)" "$SC/srv-lsk.refresh"
SL < /dev/null > /dev/null 2>&1; sl_wait; n2="$(cat "$T/bin/state.calls" 2>/dev/null | wc -l | tr -d ' ')"
[[ $n1 == 0 && $n2 == 1 ]] && echo "PASS statusline: a refresh under way is left alone; the lock of a killed one, 3 min old, is taken over" \
  || { echo "FAIL statusline, the lock: $n1 then $n2 refreshes"; fails=$((fails + 1)); }
# never over 60 characters: the widest this CLIENT can have
{ for i in 1 2 3; do echo "job 20261210-101010-gradle-8$i running, moving, started 1h59m ago, 1h40m past its usual 19m0s (median of 5 runs, same words): gradle p a owner=s1abcdef; b"; done
  for i in 1 2 3; do echo "job 20261210-101010-test-9$i running, waiting, started 2m0s ago: test p c owner=s1abcdef; queue 2m0s: waiting pos=12/34 waits=avd"; done
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo "avd e2e_api35_tablet_$i booting as emulator-55$i for a owner=s1abcdef: stage=booting t=40s"; done
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo "avd other_$i running as emulator-56$i for a owner=x$i: used 1m0s ago, stops-in=600m"; done
  echo "cursor: b1fff677.5"; } > "$T/sl.wide"
st_put "$T/sl.wide"; q_put 12/12 0 10/10; wide="" lines=""
for o in s1abcdef x1 ""; do out="$(LSK_OWNER=$o SL < /dev/null 2>&1)"; lines+="$out | "; (( ${#out} > ${#wide} )) && wide="$out"; done
[[ ${#wide} -le 60 && "$lines" == "lsk g12/12 e10/10 | 3 jobs q3 | avd 12 (booting) | lsk g12/12 e10/10 | avd 1 (stops 10h00) | +29 others | "* ]] \
  && echo "PASS statusline, the widest state, for 3 labels: ${#wide} characters at most (60): $wide" \
  || { echo "FAIL statusline, the widest state: $lines"; fails=$((fails + 1)); }
printf '%s\n' "$wide" > "$T/statusline.txt"     # the row statusline of answer-caps.tsv
rm -f "$SC/srv-lsk.state" "$SC/srv-lsk.queue" "$SC/srv-lsk.try" "$SC/srv-lsk.fail" "$T/sl.out" "$T/sl.first" "$T/bin/state.all" "$T/bin/queue.all" "$T/bin/state.calls" "$T/bin/queue.calls"

# ---- M-18: view, this CLIENT's live status page on 127.0.0.1 (lib/lsk-view.py): one line, the token, no query while
# no page is connected, one state per 10 s at most whatever the number of tabs, the idle end, the --open question. A
# fake xdg-open (and open) records each call: never a real browser
VS="$SC/srv-lsk.view.json"
printf '#!/usr/bin/env bash\necho "$*" >> "%s/xdg.calls"\n' "$T/bin" > "$T/bin/xdg-open"; chmod +x "$T/bin/xdg-open"
cp "$T/bin/xdg-open" "$T/bin/open"
V() { HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/view.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
      LSK_SSH_KEY="$T/home/.ssh/none" bash "$CLI" "$@"; }
VP() {   # <answer> <words...>: lsk-client.sh at a terminal, the answer typed (lib/tests/ptyrun.py); its output in
         # $T/vp.out, the terminal's in $T/vp.tty
  printf '%s\n' "$1" > "$T/vp.ans"
  python3 -I -B "$(dirname "$(dirname "$CLI")")/lib/tests/ptyrun.py" "$T/vp.ans" "$T/vp.tty" /dev/null "$T/vp.out" -- \
    env HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/view.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
    LSK_SSH_KEY="$T/home/.ssh/none" bash "$CLI" "${@:2}"
}
VN() { setsid -w env HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/view.conf" LSK_ALIAS=srv-lsk LSK_USER=u \
       LSK_ADDR=10.9.9.9 LSK_SSH_KEY="$T/home/.ssh/none" bash "$CLI" "$@" < /dev/null; }   # with no terminal at all
vget() {   # <url> [<Host header>]: the HTTP status of a GET, then its security headers; refused: no connection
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
vstream() {   # <url> <seconds> <n>: a page's event stream, held that long in the background (VPIDS); the ms to its first
              # data line in $T/vfirst.<n>
  python3 -I -B -c 'import sys, time, urllib.request
t = time.time(); r = urllib.request.urlopen(sys.argv[1], timeout=30); end = t + float(sys.argv[2]); first = None
while time.time() < end:
    line = r.readline()
    if not line:
        break
    if first is None and line.startswith(b"data: "):
        first = int((time.time() - t) * 1000); open(sys.argv[3], "w").write(str(first))' \
    "${1/\/?t=/\/events?t=}" "$2" "$T/vfirst.$3" > /dev/null 2>&1 & VPIDS+=($!)
}
ncalls() { cat "$T/bin/state.calls" 2>/dev/null | wc -l | tr -d ' '; }
opened() {   # <url>: xdg-open was called once, with a 0600 file that leads to the URL (the token never in its argv)
  local f; f="$(cat "$T/bin/xdg.calls" 2>/dev/null)"
  [[ "$(wc -l < "$T/bin/xdg.calls" 2>/dev/null)" == 1 && "$f" == "$VS.open.html" && "$f" != *"t="* \
     && "$(stat -c %a "$f" 2>/dev/null)" == 600 ]] && grep -qF "content=\"0;url=$1\"" "$f"
}
rm -f "$T/bin/state.calls" "$T/bin/queue.calls" "$T/bin/xdg.calls" "$SC/srv-lsk.state" "$SC/srv-lsk.queue" "$SC/srv-lsk.try" \
  "$SC/srv-lsk.fail" "$T/view.conf"
out="$(LSK_VIEW_IDLE_MIN=0.15 V view 2>&1)"; rc=$?; out2="$(V view 2>&1)"; rc2=$?
url="$(sed -nE 's#^view (http://127\.0\.0\.1:[0-9]+/\?t=[A-Za-z0-9_-]{32}) \(not opened\)$#\1#p' <<<"$out")"
port="${url#http://127.0.0.1:}"; port="${port%%/*}"
vpid="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' "$VS" 2>/dev/null)"
[[ $rc == 0 && $rc2 == 0 && -n "$url" && "$out2" == "$out" && ! -e "$T/bin/xdg.calls" ]] \
  && echo "PASS view: one line with its URL, opened by nothing; run again it reuses the running page (the same line)" \
  || { echo "FAIL view (exit $rc, $rc2): $out | $out2"; fails=$((fails + 1)); }
if [[ -r /proc/net/tcp ]]; then     # Linux: its listening socket, as the kernel lists it
  hexport="$(printf '%04X' "$port" 2>/dev/null)"
  listen="$(awk -v p=":$hexport" '$4 == "0A" && substr($2, length($2) - 4) == p { print $2 }' /proc/net/tcp /proc/net/tcp6 2>/dev/null)"
  [[ "$listen" == "0100007F:$hexport" && "$(vget "http://127.0.0.2:$port/?t=${url#*t=}" | cut -d' ' -f1)" == refused ]] \
    && echo "PASS view: it listens on 127.0.0.1 only (its one socket; another address of this machine is refused)" \
    || { echo "FAIL view, its socket: '$listen' (127.0.0.2: $(vget "http://127.0.0.2:$port/?t=${url#*t=}"))"; fails=$((fails + 1)); }
fi
csp="$(vget "$url")"; no="$(vget "http://127.0.0.1:$port/")"; bad="$(vget "http://127.0.0.1:$port/?t=${url#*t=}x")"
host="$(vget "$url" "rebound.example.com:$port")"; ev="$(vget "http://127.0.0.1:$port/events?t=nope")"
[[ "$csp" == "200 DENY no-referrer no-store default-src 'none'; script-src 'sha256-"*"connect-src 'self';"* \
   && "$no" == 403* && "$bad" == 403* && "$host" == 403* && "$ev" == 403* ]] \
  && echo "PASS view: 403 without its token, with a wrong one, or for another Host; the page with a strict CSP, no frames, no referrer, no store" \
  || { echo "FAIL view, the token and headers: $csp | $no | $bad | $host | $ev"; fails=$((fails + 1)); }
sleep 2
[[ "$(ncalls)" == 0 ]] && echo "PASS view: no page connected, no state asked" \
  || { echo "FAIL view asked state with no page: $(ncalls)"; fails=$((fails + 1)); }
VPIDS=(); for i in 1 2 3; do vstream "$url" 13 "$i"; done; wait "${VPIDS[@]}"; n13="$(ncalls)"
[[ $n13 -ge 1 && $n13 -le 2 && -s "$SC/srv-lsk.state" ]] \
  && echo "PASS view: three pages for 13 s: state asked $n13 times (once per 10 s at most), kept for the status line too" \
  || { echo "FAIL view, three pages for 13 s: state asked $n13 times"; fails=$((fails + 1)); }
# the first paint comes from what the status line keeps: within 100 ms (the kept answer fresh: no refresh first)
st_put "$T/sl.state"; VPIDS=(); vstream "$url" 1 4; wait "${VPIDS[@]}"; first="$(cat "$T/vfirst.4" 2>/dev/null)"
[[ -n "$first" && $first -le 100 ]] && echo "PASS view: the first paint from the kept state in $first ms (at most 100)" \
  || { echo "FAIL view, the first paint: ${first:-none} ms"; fails=$((fails + 1)); }
sleep 2; n0="$(ncalls)"; sleep 4; n1="$(ncalls)"
[[ "$n1" == "$n0" ]] && kill -0 "$vpid" 2>/dev/null && echo "PASS view: its pages closed, nothing more asked" \
  || { echo "FAIL view after its pages closed: state $n0 then $n1, pid $vpid"; fails=$((fails + 1)); }
for i in $(seq 1 60); do kill -0 "$vpid" 2>/dev/null || break; sleep 0.25; done
out="$(V view url 2>&1)"; rc=$?
[[ -n "$vpid" && $rc == 1 && "$out" == "view: not running (lsk-client.sh view starts it)" && ! -e "$VS" ]] && ! kill -0 "$vpid" 2>/dev/null \
  && echo "PASS view: it ends by itself LSK_VIEW_IDLE_MIN after the last page closed, its state file gone" \
  || { echo "FAIL view, the idle end (exit $rc): $out; pid $vpid $(kill -0 "$vpid" 2>/dev/null && echo still runs)"; fails=$((fails + 1)); }
# --open: at a terminal it asks; Enter is Not now (no browser, asked again next time); y opens; with no terminal only
# --yes opens; N writes LSK_VIEW_OPEN=never, and then nothing is asked or opened
VP "" view --open; rc=$?; o1="$(cat "$T/vp.out")"; t1="$(cat "$T/vp.tty")"
VP "" view --open; o2="$(cat "$T/vp.out")"; t2="$(cat "$T/vp.tty")"
[[ $rc == 0 && "$t1" == *"Open the live view in the browser? [y/N/Not now]"* && "$o1" == "view http://127.0.0.1:"*" (not opened: not now; view --open asks again)" \
   && "$t2" == *"Open the live view in the browser? [y/N/Not now]"* && "$o2" == "$o1" && ! -e "$T/bin/xdg.calls" ]] \
  && echo "PASS view --open at a terminal: Enter alone is Not now: no browser, the URL printed, asked again the next time" \
  || { echo "FAIL view --open, Enter (exit $rc): $o1 | $t1 | $o2"; fails=$((fails + 1)); }
url="$(V view url)"
VP y view --open; rc=$?; o1="$(cat "$T/vp.out")"
[[ $rc == 0 && "$o1" == "view $url (opened in the browser)" ]] && opened "$url" \
  && echo "PASS view --open, y: the browser opens the URL (xdg-open, once, given a 0600 file that leads there: no token in its argv)" \
  || { echo "FAIL view --open, y (exit $rc): $o1 | $(cat "$T/bin/xdg.calls" 2>&1)"; fails=$((fails + 1)); }
if command -v setsid > /dev/null 2>&1; then
  : > "$T/bin/xdg.calls"; o1="$(VN view --open 2>&1)"; rc=$?; o2="$(VN view --open --yes 2>&1)"; rc2=$?
  [[ $rc == 2 && "$o1" == "view $url (not opened)"$'\n'"REFUSE view --open: no terminal to ask at: ask the person first, then: view --open --yes" \
     && $rc2 == 0 && "$o2" == "view $url (opened in the browser)" ]] && opened "$url" \
    && echo "PASS view --open with no terminal: refused, no browser; with --yes (a person said yes) it opens" \
    || { echo "FAIL view --open, no terminal (exit $rc, $rc2): $o1 | $o2 | $(cat "$T/bin/xdg.calls")"; fails=$((fails + 1)); }
fi
: > "$T/bin/xdg.calls"; VP N view --open; rc=$?; o1="$(cat "$T/vp.out")"
VP "" view --open; o2="$(cat "$T/vp.out")"; t2="$(cat "$T/vp.tty")"; o3="$(V view --open --yes 2>&1)"
[[ $rc == 0 && "$o1" == "view $url (not opened; from now on never: LSK_VIEW_OPEN=never in $T/view.conf, the URL still prints)" \
   && "$(cat "$T/view.conf")" == "LSK_VIEW_OPEN=never" && "$o2" == "view $url (not opened: LSK_VIEW_OPEN=never)" \
   && "$t2" != *"Open the live view"* && "$o3" == "view $url (not opened: LSK_VIEW_OPEN=never)" && ! -s "$T/bin/xdg.calls" ]] \
  && echo "PASS view --open, N: LSK_VIEW_OPEN=never written; later --open (and --yes) asks nothing and opens nothing" \
  || { echo "FAIL view --open, N (exit $rc): $o1 | $o2 | $t2 | $o3 | $(cat "$T/view.conf" 2>&1)"; fails=$((fails + 1)); }
vpid="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' "$VS" 2>/dev/null)"
out="$(V view stop 2>&1)"; out2="$(V view status 2>&1)"
[[ "$out" == "view: stopped" && "$out2" == "view: not running" ]] && ! kill -0 "$vpid" 2>/dev/null \
  && echo "PASS view stop: the page's process ends; view status says so" \
  || { echo "FAIL view stop: $out | $out2"; fails=$((fails + 1)); }
[[ ! -e "$VS.open.html" ]] && echo "PASS view: its open file goes with it" || { echo "FAIL view left $VS.open.html"; fails=$((fails + 1)); }
# the SERVER does not answer (its last try failed after the last answer kept): the page asks neither status nor
# errors (each a search of the network at most once a minute); and LSK_ADDR_KNOWN_ONLY=1 never searches: with no address
# known, a command does nothing, quietly
st_put "$T/sl.state" 300; echo "$(date +%s)" > "$SC/srv-lsk.fail"; : > "$T/bin/ssh.calls"
url="$(V view | awk '{ print $2 }')"; VPIDS=(); vstream "$url" 4 5; wait "${VPIDS[@]}"
calls="$(grep -cE ' (status|errors client 5)$' "$T/bin/ssh.calls")"
[[ "$calls" == 0 ]] && echo "PASS view, the SERVER not answering: the page asks neither status nor errors" \
  || { echo "FAIL view asked a SERVER that does not answer: $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); }
V view stop > /dev/null
mv "$SC/srv-lsk.addr" "$T/addr.keep" 2>/dev/null; : > "$T/bin/ssh.calls"
out="$(HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/view.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_SSH_KEY="$T/home/.ssh/none" \
       LSK_ADDR_KNOWN_ONLY=1 bash "$CLI" errors client 5 2>&1)"; rc=$?
[[ $rc == 0 && -z "$out" && ! -s "$T/bin/ssh.calls" ]] \
  && echo "PASS LSK_ADDR_KNOWN_ONLY=1 with no address known: nothing asked, nothing said (no search of the network)" \
  || { echo "FAIL LSK_ADDR_KNOWN_ONLY (exit $rc): $out | $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); }
mv "$T/addr.keep" "$SC/srv-lsk.addr" 2>/dev/null
rm -f "$T/view.conf" "$T/vp."* "$T/vfirst."* "$T/bin/xdg.calls" "$SC/srv-lsk.state" "$SC/srv-lsk.queue" "$SC/srv-lsk.try" \
  "$SC/srv-lsk.fail" "$T/bin/state.calls" "$T/bin/queue.calls"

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

# ---- L-23: release signing material stays on this CLIENT; a git worktree reads its main tree's .lskignore --------
# The real rsync makes the SERVER's copy of the workspace here ($T is in /tmp), with every rule push gives it.
RSYNC_BIN="$(command -v rsync || true)"
if [[ -z "$RSYNC_BIN" ]]; then echo "SKIP signing material and worktrees: no rsync on this machine to check the rules with"
else
  SG="$T/signproj"; SR="$T/srvws"; mkdir -p "$SG/app/src" "$SG/sub" "$SG/build"
  echo x > "$SG/gradlew"; echo code > "$SG/app/src/Main.kt"; echo ok > "$SG/notes.txt"; echo out > "$SG/build/out.txt"
  SIGNING_MADE=(release.jks app/upload.keystore cert.p12 key.pfx keystore.properties app/signing.properties .env .env.local sub/.env.production)
  for f in "${SIGNING_MADE[@]}"; do echo "made-up test value" > "$SG/$f"; done
  # copies an earlier push left on the SERVER, and a build output of its own there
  mkdir -p "$SR/signproj/app" "$SR/signproj/build"; echo old > "$SR/signproj/app/signing.properties"; echo old > "$SR/signproj/release.jks"
  echo kept > "$SR/signproj/build/kept.txt"
  RS() { RSYNC_INTO="$SR" RSYNC_BIN="$RSYNC_BIN" C "$@"; }
  there() { (cd "$SR/$1" && find . -type f | sed 's#^\./##' | LC_ALL=C sort | tr '\n' ' '); }
  out="$(RS build "$SG" small-pass 2>&1)"; rc=$?
  if [[ $rc == 0 && "$(there signproj)" == "app/src/Main.kt build/kept.txt gradlew notes.txt " \
        && "$out" == *"not sent (signing material; LSK_PUSH_SIGNING=1 sends it): .env, .env.local, app/signing.properties, app/upload.keystore, cert.p12, key.pfx, keystore.properties, release.jks, sub/.env.production"* \
        && "$out" == *"-> srv-lsk:signproj (no .lskignore)"* ]]
  then echo "PASS build: no signing material sent, each file named; the copies an earlier push left on the SERVER are gone, its build dir stays"
  else echo "FAIL build, signing material (exit $rc): on the SERVER: $(there signproj); $out"; fails=$((fails + 1)); fi
  rm -rf "$SR"; out="$(RS itest "$SG" fakeavd s-pass 2>&1)"; rc=$?
  [[ $rc == 0 && "$(there signproj)" == "app/src/Main.kt gradlew notes.txt " ]] && echo "PASS itest: no signing material sent" \
    || { echo "FAIL itest, signing material (exit $rc): on the SERVER: $(there signproj)"; fails=$((fails + 1)); }
  rm -rf "$SR"; out="$(LSK_PUSH_SIGNING=1 RS push "$SG" 2>&1)"; rc=$?
  if [[ $rc == 0 && "$(there signproj)" == ".env .env.local app/signing.properties app/src/Main.kt app/upload.keystore cert.p12 gradlew key.pfx keystore.properties notes.txt release.jks sub/.env.production " \
        && "$out" == *"sent (signing material, LSK_PUSH_SIGNING=1): .env, .env.local, "* && "$out" != *"not sent"* ]]
  then echo "PASS LSK_PUSH_SIGNING=1: the signing material is sent, and named"
  else echo "FAIL LSK_PUSH_SIGNING=1 (exit $rc): on the SERVER: $(there signproj); $out"; fails=$((fails + 1)); fi
  for i in $(seq 1 12); do echo v > "$SG/sub/k$i.jks"; done
  out="$(RS push "$SG" 2>&1)"
  [[ "$out" == *"release.jks, sub/.env.production, sub/k1.jks and 11 more"* ]] && echo "PASS a long list of signing files: ten named, the rest counted" \
    || { echo "FAIL long signing list: $out"; fails=$((fails + 1)); }
  rm -f "$SG"/sub/k*.jks
  : > "$T/bin/rsync.calls"; out="$(RS run "$SG" s-pass 2>&1)"; rc=$?
  [[ $rc == 0 ]] && ! grep -q ':signproj/' "$T/bin/rsync.calls" && echo "PASS run: pushes nothing (it pulls the job's results only)" \
    || { echo "FAIL run pushed (exit $rc): $(cat "$T/bin/rsync.calls")"; fails=$((fails + 1)); }
  : > "$T/bin/rsync.calls"; out="$(RS install fakeavd "$SG/release.jks" 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"not an .apk"* && ! -s "$T/bin/rsync.calls" ]] && echo "PASS install: only .apk files go up (a keystore is refused, nothing sent)" \
    || { echo "FAIL install of a keystore (exit $rc): $out"; fails=$((fails + 1)); }
  # a git worktree has no .lskignore of its own (the project keeps it out of git): its main working tree's is read
  M="$T/mainrepo"; mkdir -p "$M/android"; echo x > "$M/android/gradlew"; echo a > "$M/android/notes.txt"
  { "${G[@]}" -C "$M" init -q && "${G[@]}" -C "$M" add -A && "${G[@]}" -C "$M" commit -qm one \
    && "${G[@]}" -C "$M" worktree add -q "$T/wtree"; } >/dev/null 2>&1
  echo private-notes.txt > "$M/android/.lskignore"; echo .lskignore >> "$M/.git/info/exclude"
  echo "local only" > "$T/wtree/android/private-notes.txt"
  rm -rf "$SR"; out="$(RS push "$T/wtree/android" wt-android 2>&1)"; rc=$?
  if [[ $rc == 0 && "$(there wt-android)" == "gradlew notes.txt " \
        && "$out" == *"-> srv-lsk:wt-android (.lskignore of the main working tree: $M/android/.lskignore)"* ]]
  then echo "PASS a git worktree without .lskignore: its main working tree's is read (same place in the tree), and named"
  else echo "FAIL worktree .lskignore (exit $rc): on the SERVER: $(there wt-android); $out"; fails=$((fails + 1)); fi
  # (git ignores .lskignore here, through the main tree's info/exclude: it stays on this CLIENT since Step 1.7)
  echo other.txt > "$T/wtree/android/.lskignore"
  out="$(RS push "$T/wtree/android" wt-android 2>&1)"
  [[ "$out" == *"(.lskignore: $T/wtree/android/.lskignore)"* && "$(there wt-android)" == "gradlew notes.txt private-notes.txt " \
     && "$out" == *"not sent (git ignores them; .lskinclude sends one): 1 file: .lskignore"* ]] \
    && echo "PASS a worktree with a .lskignore of its own: that one is read (and, as git ignores it, not sent)" \
    || { echo "FAIL worktree's own .lskignore: on the SERVER: $(there wt-android); $out"; fails=$((fails + 1)); }
  # git variables of the calling shell (a git hook has GIT_DIR) do not point lskignore() at another repository
  rm -f "$T/wtree/android/.lskignore"; mkdir -p "$T/elsewhere"; "${G[@]}" -C "$T/elsewhere" init -q >/dev/null 2>&1
  rm -rf "$SR"; out="$(GIT_DIR="$T/elsewhere/.git" GIT_WORK_TREE="$T/elsewhere" RS push "$T/wtree/android" wt-android 2>&1)"
  [[ "$out" == *"(.lskignore of the main working tree: $M/android/.lskignore)"* && "$(there wt-android)" == "gradlew notes.txt " ]] \
    && echo "PASS GIT_DIR and GIT_WORK_TREE of another repository set: the worktree's main tree .lskignore is still read" \
    || { echo "FAIL .lskignore under GIT_DIR: on the SERVER: $(there wt-android); $out"; fails=$((fails + 1)); }
  # a line of .lskignore that is only "!" would clear every rule before it: signing rules, build/, .git/ (a made-up
  # .git git cannot use: LSK_PUSH_IGNORED=1, else nothing would be sent)
  printf '%s\n' notes.txt '!' ' ! ' '+ *.jks' '+ build/' > "$SG/.lskignore"; mkdir -p "$SG/.git"; echo g > "$SG/.git/HEAD"
  rm -rf "$SR"; out="$(LSK_PUSH_IGNORED=1 RS push "$SG" 2>&1)"; rc=$?
  if [[ $rc == 0 && "$(there signproj)" == ".lskignore app/src/Main.kt gradlew " \
        && "$out" == *".lskignore: a lone '!' line ignored (it would clear the signing rules)"* ]]
  then echo "PASS a lone '!' in .lskignore is ignored, and said: signing files, build/, .git/ and its own rules before it hold"
  else echo "FAIL lone '!' in .lskignore (exit $rc): on the SERVER: $(there signproj); $out"; fails=$((fails + 1)); fi
  # rsync ends a line at a CR too: a lone "!" between CRs (a file saved with CR line ends) is caught as well
  printf 'notes.txt\r!\r+ *.jks\r+ build/\r' > "$SG/.lskignore"
  rm -rf "$SR"; out="$(LSK_PUSH_IGNORED=1 RS push "$SG" 2>&1)"; rc=$?
  if [[ $rc == 0 && "$(there signproj)" == ".lskignore app/src/Main.kt gradlew " \
        && "$out" == *".lskignore: a lone '!' line ignored (it would clear the signing rules)"* ]]
  then echo "PASS a lone '!' in a .lskignore with CR line ends: ignored too, the signing rules hold"
  else echo "FAIL lone '!' with CR line ends (exit $rc): on the SERVER: $(there signproj); $out"; fails=$((fails + 1)); fi
  rm -rf "$SG/.lskignore" "$SG/.git"
  # any case; debug.keystore is not signing material (a well-known password, committed on purpose); the newer names
  CI="$T/ciproj"; mkdir -p "$CI/app" "$CI/sub"; echo x > "$CI/gradlew"
  for f in app/Upload.JKS app/Release.KeyStore app/debug.keystore sub/Debug.Keystore my-debug.keystore debugx.keystore \
           debig.keystore k.keystore secrets.properties trust.bks cert.pem tls.key app/google-services.json; do
    echo "made-up test value" > "$CI/$f"; done
  rm -rf "$SR"; out="$(RS push "$CI" 2>&1)"; rc=$?
  if [[ $rc == 0 && "$(there ciproj)" == "app/debug.keystore app/google-services.json gradlew sub/Debug.Keystore " \
        && "$out" == *"not sent (signing material; LSK_PUSH_SIGNING=1 sends it): app/Release.KeyStore, app/Upload.JKS, cert.pem, debig.keystore, debugx.keystore, k.keystore, my-debug.keystore, secrets.properties, tls.key, trust.bks"$'\n'* ]]
  then echo "PASS names in any case held back and named (Upload.JKS); debug.keystore in any case and google-services.json sent; *.bks *.pem *.key secrets.properties held"
  else echo "FAIL signing names in any case (exit $rc): on the SERVER: $(there ciproj); $out"; fails=$((fails + 1)); fi
  [[ "$out" == *"lsk-client: not in a git work tree: push could not ask git what it ignores"$'\n'* ]] \
    && echo "PASS outside git: push says once that it could not ask git what it ignores, and sends as before" \
    || { echo "FAIL outside git, the note: $out"; fails=$((fails + 1)); }

  # ---- Step 1.7: what git ignores stays on this CLIENT; .lskinclude sends what a build needs; LSK_PUSH_IGNORED=1 ------
  # push reads .lskinclude (and .lskignore) with its own copy of rsync's pattern rules: each pattern against the real
  # rsync's own --filter, on files and folders (a name with a space, [, ], -, non-ASCII letters)
  out="$(python3 -I - "$CLI" "$T" "$RSYNC_BIN" <<'EOF'
import os, re, subprocess, sys, tempfile
src = open(sys.argv[1], encoding="utf-8").read()
ns = {"re": re, "os": os, "ign": "", "parts": lambda e: e.rstrip("/").split("/")}
exec(src.split("# -- patterns,", 1)[1].split("\n", 1)[1].split("# -- end of patterns --", 1)[0], ns)
files = ["foo", "a/foo", "a/b/foo", "x/a/foo", "x.json", "a/x.json", "a/b/x.json", "boo", "f*o", "fxo", "]x", "a/c/d.txt",
         "food/z", "q/foo/z", "a/foo.json", "-x", "a b", "ab/c", "Foo", "f1o", "\u017c.txt", "ab.txt", "[x", "A1", "_x",
         "f/o", "q/fo/z"]
dirs = sorted({"/".join(f.split("/")[:i]) + "/" for f in files for i in range(1, len(f.split("/")))})
pats = ["foo", "/foo", "foo/", "/foo/", "a/foo", "/a/foo", "*.json", "/*.json", "a/*.json", "**/foo", "/**/foo", "a/**",
        "a/***", "**", "*", "a/**/foo", "?oo", "[fb]oo", "[!f]oo", "[^f]oo", "f\\*o", "**foo", "foo**", "a**", "*/foo", "a/",
        "a", "/a/", "a/*", "a/*/", "***", "/a/***", "a/b/", "**/", "/a/**/", "[]]x", "[a-c]oo", "foo/***", "**/foo/",
        "a/**/", "*/", "/*", "/**", "**/*.json", "x/**/foo", "*o*", "a?b", "a*b", "**/b/**", "b/", "/a/b", "c/d.txt", "/x/",
        "food", "q/foo/", "q/**/z", "fo[o]", "\\-x", "a\\ b", "a/b/***", "/q/***", "f[*]o", "**/a/foo", "**/*", "*/*",
        "*/*/*", "a/b/**", "[[:alpha:]]oo", "[[:upper:]]*", "[![:alpha:]]*", "[[:digit:]]*", "f[[:digit:]]o",
        "[[:alpha:][:digit:]]1", "[[:punct:]]x", "[[:space:]]*", "[[:bogus:]]oo", "[[:alpha:]", "[abc", "[z-a]oo",
        "f[!/]o", "f[/]o", "[]-]x", "[-a]x", "[a-]x", "[[]x", "[\\]]x", "*\\", "?.txt", "??.txt", "*/***", "f?o/***",
        "q/f*/***", "[:alpha:]x"]
t = tempfile.mkdtemp(dir=sys.argv[2])
for f in files:
    os.makedirs(os.path.join(t, "s", os.path.dirname(f)), exist_ok=True)
    open(os.path.join(t, "s", f), "w").write("x")
bad = []
for p in pats:
    r = subprocess.run([sys.argv[3], "-rn8", "--out-format=%n", "--filter=- " + p, t + "/s/", t + "/d/"],
                       stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    sent = set(os.fsdecode(x) for x in r.stdout.split(b"\n") if x and x != b"./")
    m = ns["matcher"](p)
    for e in files + dirs:
        up = "/".join(e.rstrip("/").split("/")[:-1])
        if up and up + "/" not in sent:
            continue   # its folder is not sent: what rsync makes of e is not seen
        if (e not in sent) != bool(m and m(e)):
            bad.append("%r on %r (rsync %s)" % (p, e, "excludes" if e not in sent else "sends"))
print("%d patterns, %d names: %d differ%s" % (len(pats), len(files + dirs), len(bad), "; " + "; ".join(bad[:6]) if bad else ""))
EOF
)"
  [[ "$out" == *" names: 0 differ" ]] && echo "PASS .lskinclude patterns read as rsync reads them ($out)" \
    || { echo "FAIL .lskinclude patterns against rsync: $out"; fails=$((fails + 1)); }
  # A git project ($T is in /tmp: names with a space, [, \, LF and non-ASCII letters are fine here), with what a real
  # CLIENT's dry run found: API secrets, password outputs, local Claude settings, release bundles
  GI="$T/giproj"; mkdir -p "$GI/app/src" "$GI/app/release" "$GI/.claude" "$GI/passwords/deep" "$GI/generated" "$GI/build" "$GI/.gradle"
  printf '%s\n' build/ .gradle/ local.properties '*.iml' .lsk/ secret-api.properties passwords/ .claude/settings.local.json \
    app/release/ '*.cfg' google-services.json generated/ '*.bin' '*.local' 'evil*' '*.jks' '/odd \[1] name.txt' > "$GI/.gitignore"
  echo x > "$GI/gradlew"; echo code > "$GI/app/src/Main.kt"; echo '{}' > "$GI/.claude/settings.json"; echo t > "$GI/tracked.cfg"
  for f in secret-api.properties passwords/pw.txt passwords/deep/pw2.txt .claude/settings.local.json app/release/app-release.aab \
           'odd [1] name.txt' 'back\slash.bin' 'bs\[x.bin' 'zażółć ą.local' $'evil\n!' app/google-services.json generated/config.json \
           generated/other.txt upload.jks local.properties build/out.txt .gradle/cache.bin; do echo "made-up test value" > "$GI/$f"; done
  echo plain > "$GI/odd 1 name.txt"
  { "${G[@]}" -C "$GI" init -q && "${G[@]}" -C "$GI" add .gitignore gradlew app/src/Main.kt .claude/settings.json \
    && "${G[@]}" -C "$GI" add -f tracked.cfg && "${G[@]}" -C "$GI" commit -qm one; } >/dev/null 2>&1
  echo pw2.txt > "$GI/.lskignore"    # .lskignore names a file inside a folder git ignores: its copy on the SERVER goes all the same
  # copies an earlier push left on the SERVER, and its own build dir
  mkdir -p "$SR/giproj/passwords/deep" "$SR/giproj/build" "$SR/giproj/.claude" "$SR/giproj/generated"
  for f in secret-api.properties passwords/deep/pw2.txt .claude/settings.local.json generated/old.txt; do echo old > "$SR/giproj/$f"; done
  echo kept > "$SR/giproj/build/kept.txt"
  out="$(RS push "$GI" 2>&1)"; rc=$?
  if [[ $rc == 0 && "$(there giproj)" == ".claude/settings.json .gitignore .lskignore app/src/Main.kt build/kept.txt gradlew odd 1 name.txt tracked.cfg " \
        && "$out" == *"lsk-client: not sent (git ignores them; .lskinclude sends one): 8 files and 3 folders: .claude/settings.local.json, app/google-services.json, app/release/, back\\slash.bin, bs\\[x.bin, evil?!, generated/, odd [1] name.txt, …"$'\n'* \
        && "$out" == *"not sent (signing material; LSK_PUSH_SIGNING=1 sends it): upload.jks"* && "$out" != *"git work tree"* ]]
  then echo "PASS a git project: what git ignores is held back (a secret, a folder, .claude/settings.local.json, a space and [, \\, LF, non-ASCII), named once (8 names, then …); a tracked file an ignore pattern names is sent; the copies on the SERVER are gone (one inside a folder .lskignore names too); its build dir stays"
  else echo "FAIL git-ignored files (exit $rc): on the SERVER: $(there giproj); $out"; fails=$((fails + 1)); fi
  # .lskinclude: what a build needs though git ignores it; never signing material, never what Lanstoke itself holds back
  printf '%s\r\n' '# what the build needs' google-services.json '  /generated/config.json  ' upload.jks local.properties build/ '!' '- x' \
    > "$GI/.lskinclude"
  rm -rf "$SR/giproj"; mkdir -p "$SR/giproj/build"; echo kept > "$SR/giproj/build/kept.txt"
  out="$(RS build "$GI" small-pass 2>&1)"; rc=$?
  if [[ $rc == 0 && "$(there giproj)" == ".claude/settings.json .gitignore .lskignore .lskinclude app/google-services.json app/src/Main.kt build/kept.txt generated/config.json gradlew odd 1 name.txt tracked.cfg " \
        && "$out" == *"(.lskignore: $GI/.lskignore; .lskinclude: $GI/.lskinclude)"* \
        && "$out" == *"not sent (git ignores them; .lskinclude sends one): 8 files and 2 folders: .claude/settings.local.json, app/release/, "* \
        && "$out" == *", generated/other.txt, "* && "$out" != *" generated/,"* \
        && "$out" == *"lsk-client: sent (.lskinclude): 2 files: app/google-services.json, generated/config.json"$'\n'* ]]
  then echo "PASS .lskinclude (CR line ends, comments): google-services.json sent, a path inside a folder git ignores sent alone; a *.jks it names, local.properties and build/ never; push names it"
  else echo "FAIL .lskinclude (exit $rc): on the SERVER: $(there giproj); $out"; fails=$((fails + 1)); fi
  # what git ignores is held back before .lskignore is read: its + lines (+ *, or an allow-list) send none of it, nor
  # what sits beside a path .lskinclude opens a folder git ignores for
  for li in '+ *' '+ */|+ *.properties|- *'; do
    tr '|' '\n' <<<"$li" > "$GI/.lskignore"; echo v > "$GI/app/build.properties"
    rm -rf "$SR/giproj"; out="$(RS push "$GI" 2>&1)"; rc=$?
    if [[ "$li" == '+ *' ]]; then want=".claude/settings.json .gitignore .lskignore .lskinclude app/build.properties app/google-services.json app/src/Main.kt generated/config.json gradlew odd 1 name.txt tracked.cfg "
    else want="app/build.properties "; fi
    [[ $rc == 0 && "$(there giproj)" == "$want" && "$out" == *"not sent (git ignores them; .lskinclude sends one): 8 files and 2 folders: "* ]] \
      && echo "PASS .lskignore '$li': nothing git ignores is sent (generated/other.txt beside generated/config.json neither)" \
      || { echo "FAIL .lskignore '$li' (exit $rc): on the SERVER: $(there giproj); $out"; fails=$((fails + 1)); }
  done
  rm -f "$GI/app/build.properties"; echo pw2.txt > "$GI/.lskignore"
  # LSK_PUSH_SIGNING=1 sends a keystore git ignores too, as its line says
  out="$(LSK_PUSH_SIGNING=1 RS push "$GI" 2>&1)"; rc=$?
  [[ $rc == 0 && -f "$SR/giproj/upload.jks" && "$out" == *"sent (signing material, LSK_PUSH_SIGNING=1): upload.jks"* ]] \
    && echo "PASS LSK_PUSH_SIGNING=1: a keystore git ignores is sent, as the signing line says" \
    || { echo "FAIL LSK_PUSH_SIGNING=1 in a git project (exit $rc): on the SERVER: $(there giproj); $out"; fails=$((fails + 1)); }
  # LSK_PUSH_IGNORED=1: sent as before Step 1.7, and said; signing material and Lanstoke's own excludes still held back
  rm -rf "$SR/giproj"; out="$(LSK_PUSH_IGNORED=1 RS push "$GI" 2>&1)"; rc=$?
  if [[ $rc == 0 && -f "$SR/giproj/secret-api.properties" && -f "$SR/giproj/passwords/pw.txt" && -f "$SR/giproj/.claude/settings.local.json" \
        && -f "$SR/giproj/app/release/app-release.aab" && -f "$SR/giproj/odd [1] name.txt" && ! -e "$SR/giproj/upload.jks" \
        && ! -e "$SR/giproj/local.properties" && ! -e "$SR/giproj/build" \
        && "$out" == *"lsk-client: sent (git ignores them, LSK_PUSH_IGNORED=1): 8 files and 3 folders: .claude/settings.local.json, "* \
        && "$out" != *"not sent (git"* ]]
  then echo "PASS LSK_PUSH_IGNORED=1: what git ignores is sent, and push says so; signing material and Lanstoke's own excludes are not"
  else echo "FAIL LSK_PUSH_IGNORED=1 (exit $rc): on the SERVER: $(there giproj); $out"; fails=$((fails + 1)); fi
  # the git variables of the calling shell (a hook's GIT_DIR, GIT_INDEX_FILE; git -c's core.bare) do not change what git is asked
  : > "$T/empty-index"
  rm -rf "$SR/giproj"; out="$(GIT_DIR="$T/elsewhere/.git" GIT_WORK_TREE="$T/elsewhere" GIT_INDEX_FILE="$T/empty-index" \
    GIT_CONFIG_PARAMETERS="'core.bare'='true'" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.bare GIT_CONFIG_VALUE_0=true \
    GIT_CEILING_DIRECTORIES="$GI" RS push "$GI" 2>&1)"; rc=$?
  [[ $rc == 0 && -f "$SR/giproj/tracked.cfg" && ! -e "$SR/giproj/secret-api.properties" && -f "$SR/giproj/app/google-services.json" ]] \
    && echo "PASS GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, GIT_CONFIG_* and GIT_CEILING_DIRECTORIES of the calling shell: git of the project itself is asked" \
    || { echo "FAIL git variables (exit $rc): on the SERVER: $(there giproj); $out"; fails=$((fails + 1)); }
  # a git worktree without .lskinclude reads its main working tree's
  { "${G[@]}" -C "$GI" worktree add -q "$T/giwt"; } >/dev/null 2>&1
  echo '{}' > "$T/giwt/app/google-services.json"; echo s > "$T/giwt/secret-api.properties"
  rm -rf "$SR"; out="$(RS push "$T/giwt" giwt 2>&1)"; rc=$?
  [[ $rc == 0 && -f "$SR/giwt/app/google-services.json" && ! -e "$SR/giwt/secret-api.properties" && -f "$T/giwt/.git" \
     && ! -e "$SR/giwt/.git" && "$out" == *"(.lskignore of the main working tree: $GI/.lskignore; .lskinclude of the main working tree: $GI/.lskinclude)"* ]] \
    && echo "PASS a git worktree without .lskinclude: its main working tree's is read, and named; its .git file (this CLIENT's path) is not sent" \
    || { echo "FAIL worktree .lskinclude (exit $rc): on the SERVER: $(there giwt); $out"; fails=$((fails + 1)); }
  # a project inside a folder git ignores: all of it is what git ignores, so nothing is sent (LSK_PUSH_IGNORED=1 sends it)
  mkdir -p "$GI/generated/inner/deeper"; echo x > "$GI/generated/inner/gradlew"; echo x > "$GI/generated/inner/deeper/gradlew"
  : > "$T/bin/rsync.calls"
  out="$(RS push "$GI/generated/inner" inner 2>&1)"; rc=$?; out2="$(RS push "$GI/generated/inner/deeper" deeper 2>&1)"; rc2=$?
  out3="$(LSK_PUSH_IGNORED=1 RS push "$GI/generated/inner/deeper" deeper 2>&1)"; rc3=$?
  [[ $rc == 2 && $rc2 == 2 && "$out" == *"REFUSE nothing sent: git ignores this whole folder ($GI/.git is there); LSK_PUSH_IGNORED=1 sends it"* \
     && "$out2" == *"REFUSE nothing sent: git ignores this whole folder"* && $rc3 == 0 && -f "$SR/deeper/gradlew" \
     && "$out3" == *"sent (git ignores them, LSK_PUSH_IGNORED=1): all of this folder (git ignores it whole)"* \
     && "$(grep -c ':inner/\|:deeper/' "$T/bin/rsync.calls")" == 1 ]] \
    && echo "PASS a project in a folder git ignores (one or two levels down): refused, nothing sent; LSK_PUSH_IGNORED=1 sends it, and says so" \
    || { echo "FAIL project in an ignored folder (exit $rc, $rc2, $rc3): $out | $out2 | $out3"; fails=$((fails + 1)); }
  # a .git in the project or a folder above it that git cannot use: nothing is sent (no rsync at all), the reason named
  for c in moved head bare nogit; do
    B="$T/fc-$c"; mkdir -p "$B"; echo x > "$B/gradlew"; echo s > "$B/secret.txt"; echo secret.txt > "$B/.gitignore"
    { "${G[@]}" -C "$B" init -q && "${G[@]}" -C "$B" add gradlew .gitignore && "${G[@]}" -C "$B" commit -qm one; } >/dev/null 2>&1
    pth="$PATH"
    case "$c" in
      moved) rm -rf "$B/.git"; echo "gitdir: $T/gone/.git/worktrees/fc" > "$B/.git"; want="not a git repository";;   # its main repository moved
      head)  echo "not a ref" > "$B/.git/HEAD"; want="git: ";;
      bare)  "${G[@]}" -C "$B" config core.bare true; want="git: ";;
      nogit) mkdir -p "$T/nogit"; ln -sf /bin/* "$T/nogit/" 2>/dev/null; ln -sf /usr/bin/* "$T/nogit/" 2>/dev/null
             rm -f "$T/nogit/git" "$T/nogit"/git-*; pth="$T/nogit"; want="no git on this CLIENT";;   # every tool but git
    esac
    mkdir -p "$B/sub"; echo x > "$B/sub/gradlew"; : > "$T/bin/rsync.calls"
    out="$(PATH="$pth" RS push "$B" 2>&1)"; rc=$?; out2="$(PATH="$pth" RS push "$B/sub" fcsub 2>&1)"; rc2=$?
    [[ $rc == 2 && $rc2 == 2 && "$out" == *"REFUSE nothing sent: push could not ask git what it ignores ("*"$want"*"; $B/.git is there); fix that, or LSK_PUSH_IGNORED=1 sends what git ignores"* \
       && "$out2" == *"REFUSE nothing sent: push could not ask git"* && ! -s "$T/bin/rsync.calls" ]] \
      && echo "PASS a .git git cannot use ($c), in the project or above it: refused, nothing sent, the reason named" \
      || { echo "FAIL .git git cannot use ($c, exit $rc, $rc2): $out | $out2"; fails=$((fails + 1)); }
  done
  # git finds the work tree but cannot list it (a broken index): nothing is sent
  BR="$T/brokenproj"; mkdir -p "$BR"; echo x > "$BR/gradlew"
  { "${G[@]}" -C "$BR" init -q && "${G[@]}" -C "$BR" add gradlew && "${G[@]}" -C "$BR" commit -qm one; } >/dev/null 2>&1
  echo "not an index" > "$BR/.git/index"; : > "$T/bin/rsync.calls"
  out="$(RS push "$BR" 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"REFUSE nothing sent: push could not ask git what it ignores (git: "*"LSK_PUSH_IGNORED=1 sends what git ignores"* \
     && ! -s "$T/bin/rsync.calls" ]] \
    && echo "PASS git cannot list a work tree (a broken index): refused, nothing sent, the way out named" \
    || { echo "FAIL broken index (exit $rc): $out"; fails=$((fails + 1)); }
  # many names: the line names at most 8, in about 160 characters
  ML="$T/manyproj"; mkdir -p "$ML/gen"; echo x > "$ML/gradlew"; echo '*.tmp' > "$ML/.gitignore"
  for i in $(seq 1 30); do echo t > "$ML/a-rather-long-generated-file-name-number-$i.tmp"; done
  { "${G[@]}" -C "$ML" init -q && "${G[@]}" -C "$ML" add gradlew .gitignore && "${G[@]}" -C "$ML" commit -qm one; } >/dev/null 2>&1
  out="$(RS push "$ML" 2>&1)"; line="$(grep 'not sent (git' <<<"$out")"
  [[ "$line" == "lsk-client: not sent (git ignores them; .lskinclude sends one): 30 files: a-rather-long-generated-file-name-number-1.tmp, "*", …" \
     && ${#line} -le 260 ]] \
    && echo "PASS 30 files git ignores: counted, a few named, the line ${#line} characters (at most 260)" \
    || { echo "FAIL many ignored files (${#line} characters): $line"; fails=$((fails + 1)); }
  # .lskinclude: a folder goes whole only by a pattern that ends in / or /***; inside it, what git ignores by a pattern
  # of its own (apikeys.properties, ignored everywhere) stays unless .lskinclude names it too; push names what it sends
  IP="$T/incproj"; mkdir -p "$IP/gen/sub" "$IP/config-local" "$IP/odd [1] dir/in"
  printf '%s\n' gen/ apikeys.properties 'config*' '*.secret' '/odd \[1] dir/' > "$IP/.gitignore"
  echo x > "$IP/gradlew"
  for f in gen/data.json gen/apikeys.properties gen/sub/apikeys.properties gen/x.secret config.yml config-local/a.txt \
           'odd [1] dir/keep.txt' 'odd [1] dir/in/k.secret'; do echo "made-up test value" > "$IP/$f"; done
  { "${G[@]}" -C "$IP" init -q && "${G[@]}" -C "$IP" add gradlew .gitignore && "${G[@]}" -C "$IP" commit -qm one; } >/dev/null 2>&1
  printf '%s\n' gen/ 'config*' 'odd \[1] dir/***' > "$IP/.lskinclude"
  rm -rf "$SR/incproj"; out="$(RS push "$IP" 2>&1)"; rc=$?
  if [[ $rc == 0 && "$(there incproj)" == ".gitignore .lskinclude config.yml gen/data.json gradlew odd [1] dir/keep.txt " \
        && "$out" == *"lsk-client: sent (.lskinclude): 1 file and 2 folders: config.yml, gen/, odd [1] dir/"$'\n'* \
        && "$out" == *"lsk-client: not sent (git ignores them; .lskinclude sends one): 2 files and 3 folders: config-local/, gen/apikeys.properties, gen/sub/, gen/x.secret, odd [1] dir/in/"* ]]
  then echo "PASS .lskinclude: folders whole only by / or /***, what git ignores in them by its own pattern held back; push names what it sends"
  else echo "FAIL .lskinclude folders (exit $rc): on the SERVER: $(there incproj); $out"; fails=$((fails + 1)); fi
  echo gen/apikeys.properties >> "$IP/.lskinclude"
  rm -rf "$SR/incproj"; out="$(RS push "$IP" 2>&1)"; rc=$?
  [[ $rc == 0 && -f "$SR/incproj/gen/apikeys.properties" && ! -e "$SR/incproj/gen/sub" \
     && "$out" == *"sent (.lskinclude): 2 files and 2 folders: config.yml, gen/, gen/apikeys.properties, odd [1] dir/"$'\n'* ]] \
    && echo "PASS .lskinclude names a file inside a folder it sends: that one goes, the one in gen/sub/ stays" \
    || { echo "FAIL .lskinclude names one inside (exit $rc): on the SERVER: $(there incproj); $out"; fails=$((fails + 1)); }
  # what a submodule, or a nested repository, ignores (its own .gitignore) stays here too, as does what git ignores in a
  # repository a folder .lskinclude sends holds; one git cannot read is refused, named
  SM="$T/smproj"; SS="$T/smsrc"; mkdir -p "$SM" "$SS"
  echo x > "$SM/gradlew"; echo top-secret.txt > "$SM/.gitignore"; echo vendored/ >> "$SM/.gitignore"
  echo code > "$SS/lib.kt"; echo sub-secret.txt > "$SS/.gitignore"
  { "${G[@]}" -C "$SS" init -q && "${G[@]}" -C "$SS" add -A && "${G[@]}" -C "$SS" commit -qm one \
    && "${G[@]}" -C "$SM" init -q && "${G[@]}" -C "$SM" add -A && "${G[@]}" -C "$SM" -c protocol.file.allow=always submodule add -q "$SS" libsub \
    && "${G[@]}" -C "$SM" commit -qm one; } >/dev/null 2>&1
  for r in nested newdir/inner vendored; do mkdir -p "$SM/$r"; echo '*.secret' > "$SM/$r/.gitignore"; "${G[@]}" -C "$SM/$r" init -q >/dev/null 2>&1; done
  for f in top-secret.txt libsub/sub-secret.txt nested/n.secret nested/code.kt newdir/inner/i.secret newdir/inner/ok.kt \
           vendored/v.secret vendored/v.kt; do echo "made-up test value" > "$SM/$f"; done
  echo vendored/ > "$SM/.lskinclude"
  rm -rf "$SR/smproj"; out="$(RS push "$SM" 2>&1)"; rc=$?
  if [[ $rc == 0 && "$(there smproj)" == ".gitignore .gitmodules .lskinclude gradlew libsub/.gitignore libsub/lib.kt nested/.gitignore nested/code.kt newdir/inner/.gitignore newdir/inner/ok.kt vendored/.gitignore vendored/v.kt " \
        && "$out" == *"not sent (git ignores them; .lskinclude sends one): 5 files: libsub/sub-secret.txt, nested/n.secret, newdir/inner/i.secret, top-secret.txt, vendored/v.secret"* \
        && "$out" == *"sent (.lskinclude): 1 folder: vendored/"* ]]
  then echo "PASS a submodule, a nested repository (one inside a new folder too) and one .lskinclude sends: what each ignores stays here; no .git file sent"
  else echo "FAIL submodules and nested repositories (exit $rc): on the SERVER: $(there smproj); $out"; fails=$((fails + 1)); fi
  echo "not an index" > "$SM/nested/.git/index"
  : > "$T/bin/rsync.calls"; out="$(RS push "$SM" 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"REFUSE nothing sent: push could not ask git what it ignores (git in nested/: "*"; $SM/nested/.git is there)"* \
     && ! -s "$T/bin/rsync.calls" ]] \
    && echo "PASS a nested repository git cannot read: refused, nothing sent, the folder named" \
    || { echo "FAIL nested repository git cannot read (exit $rc): $out"; fails=$((fails + 1)); }
  rm -rf "$SM/nested"
  rm -rf "$SM/libsub/.git"; : > "$T/bin/rsync.calls"; out="$(RS push "$SM" 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"REFUSE nothing sent: push could not ask git what it ignores (libsub/: a submodule with files but no .git"* \
     && ! -s "$T/bin/rsync.calls" ]] \
    && echo "PASS a submodule with files but no .git: refused, nothing sent, the folder named" \
    || { echo "FAIL submodule without .git (exit $rc): $out"; fails=$((fails + 1)); }
  # a path git ignores so long that its rule (\ before each [) is over 4,000 bytes: rsync would drop the rule and send
  # the file, so nothing is sent
  LP="$T/longproj"; mkdir -p "$LP"; echo x > "$LP/gradlew"; echo '*.secret' > "$LP/.gitignore"
  { "${G[@]}" -C "$LP" init -q && "${G[@]}" -C "$LP" add -A && "${G[@]}" -C "$LP" commit -qm one; } >/dev/null 2>&1
  lp="$(printf '[%.0s' $(seq 1 200))"; lp="$lp/$lp/$lp/$lp/$lp/$lp/$lp/$lp/$lp/$lp/$lp/$lp/$lp"
  mkdir -p "$LP/$lp"; echo "made-up test value" > "$LP/$lp/k.secret"; echo ok > "$LP/$lp/ok.txt"; : > "$T/bin/rsync.calls"
  out="$(RS push "$LP" 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"REFUSE nothing sent: a path git ignores makes an rsync rule of "*" bytes (at most 4000), which rsync would drop: …"*"[[[/k.secret; shorten it, or LSK_PUSH_IGNORED=1 sends it"* \
     && ! -s "$T/bin/rsync.calls" ]] \
    && echo "PASS a path git ignores too long for an rsync rule: refused, nothing sent, its end named" \
    || { echo "FAIL rule too long (exit $rc): ${out:0:600}"; fails=$((fails + 1)); }
  # .lskignore as push reads it (to name what goes, and what a folder it excludes keeps on the SERVER), against rsync's
  # own --exclude-from on the same tree: first match wins, a folder it excludes is never looked into
  out="$(python3 -I - "$CLI" "$T" "$RSYNC_BIN" <<'PYEOF'
import os, re, subprocess, sys, tempfile
src = open(sys.argv[1], encoding="utf-8").read().split("# -- patterns,", 1)[1].split("\n", 1)[1]
src = src.split("# -- end of patterns --", 1)[0]
files = ["a.txt", "a.txt ", "b.properties", "docs/x.txt", "docs/sub/y.properties", "keep/k.txt", "keep/in/z.cfg",
         "src/a.txt", "src/b.cfg", "foo", "foo2/foo/z", "x/foo/z", "#h", ";s", " lead", "q[1]/r"]
sets = [["docs/"], ["+ */", "+ *.properties", "- *"], ["+ keep/", "- */"], ["*.txt", "+ src/a.txt"],
        ["- docs/", "+ docs/x.txt"], ["# c", "; c", "", "!x", "a.txt "], ["foo/***"], ["+ keep/***", "- *"],
        ["/src/*.cfg", "+ *.cfg", "- *.cfg"], ["-x", "+x", "x ", "-"], ["**/sub/", "q\\[1]/"], ["*/", "+ *"]]
t = tempfile.mkdtemp(dir=sys.argv[2])
for f in files:
    os.makedirs(os.path.join(t, "s", os.path.dirname(f)), exist_ok=True)
    open(os.path.join(t, "s", f), "w").write("x")
allp = sorted(set(files) | {"/".join(f.split("/")[:i]) + "/" for f in files for i in range(1, len(f.split("/")))})
bad = []
for rs in sets:
    open(os.path.join(t, "ign"), "w").write("\n".join(rs) + "\n")
    ns = {"re": re, "os": os, "ign": os.path.join(t, "ign"), "parts": lambda e: e.rstrip("/").split("/")}
    exec(src, ns)
    r = subprocess.run([sys.argv[3], "-rn8", "--out-format=%n", "--exclude-from=" + os.path.join(t, "ign"), t + "/s/",
                        t + "/d/"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    sent = set(os.fsdecode(x) for x in r.stdout.split(b"\n") if x and x != b"./")
    for e in allp:
        if (e in sent) != (ns["lsk"](e) is None):
            bad.append("%r on %r (rsync %s)" % ("|".join(rs), e, "sends" if e in sent else "excludes"))
print("%d .lskignore files, %d names: %d differ%s" % (len(sets), len(allp), len(bad), "; " + "; ".join(bad[:6]) if bad else ""))
PYEOF
)"
  [[ "$out" == *" names: 0 differ" ]] && echo "PASS .lskignore read as rsync reads it ($out)" \
    || { echo "FAIL .lskignore against rsync: $out"; fails=$((fails + 1)); }
  # a folder .lskignore excludes is kept whole on the SERVER: a copy an earlier push left there of what git ignores
  # stays, and push says so (and how to clear it); what .lskignore excludes is not named as sent
  KP="$T/keptproj"; mkdir -p "$KP/docs" "$KP/gen"; echo x > "$KP/gradlew"; echo d > "$KP/docs/guide.md"
  printf '%s\n' docs/secret.txt gen/ > "$KP/.gitignore"; echo docs/ > "$KP/.lskignore"; echo gen/ > "$KP/.lskinclude"
  for f in docs/secret.txt gen/a.txt gen/b.txt; do echo "made-up test value" > "$KP/$f"; done
  { "${G[@]}" -C "$KP" init -q && "${G[@]}" -C "$KP" add gradlew .gitignore docs/guide.md && "${G[@]}" -C "$KP" commit -qm one; } >/dev/null 2>&1
  rm -rf "$SR/keptproj"; mkdir -p "$SR/keptproj/docs"; echo old > "$SR/keptproj/docs/secret.txt"
  out="$(RS push "$KP" 2>&1)"; rc=$?
  [[ $rc == 0 && -f "$SR/keptproj/docs/secret.txt" && -f "$SR/keptproj/gen/a.txt" \
     && "$out" == *"lsk-client: earlier copies of what push holds back under docs/ stay on the SERVER (.lskignore keeps that folder there): lsk-client.sh remove keptproj, then push"* ]] \
    && echo "PASS a copy under a folder .lskignore excludes stays on the SERVER, and push says so, with the way to clear it" \
    || { echo "FAIL a copy under a folder .lskignore excludes (exit $rc): on the SERVER: $(there keptproj); $out"; fails=$((fails + 1)); }
  printf '%s\n' docs/ gen/b.txt > "$KP/.lskignore"
  out="$(RS push "$KP" 2>&1)"; out2="$(LSK_PUSH_IGNORED=1 RS push "$KP" 2>&1)"
  [[ "$out" == *"lsk-client: sent (.lskinclude): 1 folder: gen/"$'\n'* && "$out2" == *"sent (git ignores them, LSK_PUSH_IGNORED=1): 1 folder: gen/"$'\n'* ]] \
    && echo "PASS the sent lines leave out what .lskignore excludes (docs/secret.txt under docs/)" \
    || { echo "FAIL sent lines and .lskignore: $out | $out2"; fails=$((fails + 1)); }
  # many files git ignores with one ending in a folder: one rule for them (rsync matches each file against each rule),
  # unless a file sent from there has that ending; at risk on the SERVER only where .lskignore would keep a copy
  MP="$T/manytmp"; mkdir -p "$MP/a" "$MP/b"; echo x > "$MP/gradlew"; echo '*.tmp' > "$MP/.gitignore"
  for i in $(seq 10 29); do echo t > "$MP/a/f$i.tmp"; echo t > "$MP/b/f$i.tmp"; done
  echo k > "$MP/a/Keep.kt"; echo k > "$MP/b/keep.tmp"; echo 'f1*.tmp' > "$MP/.lskignore"
  { "${G[@]}" -C "$MP" init -q && "${G[@]}" -C "$MP" add gradlew .gitignore a/Keep.kt && "${G[@]}" -C "$MP" add -f b/keep.tmp \
    && "${G[@]}" -C "$MP" commit -qm one; } >/dev/null 2>&1
  rm -rf "$SR/manytmp"; mkdir -p "$SR/manytmp/a" "$SR/manytmp/b"
  for f in a/f10.tmp b/f25.tmp a/f19.tmp; do echo old > "$SR/manytmp/$f"; done
  out="$(RS push "$MP" 2>&1)"; rc=$?
  [[ $rc == 0 && "$(there manytmp)" == ".gitignore .lskignore a/Keep.kt b/keep.tmp gradlew " && "$(grep -c . "$T/bin/last.h")" == 21 \
     && "$(grep -cx 'H /a/\*\.tmp' "$T/bin/last.h")" == 1 && "$(grep -c . "$T/bin/last.r")" == 20 \
     && "$out" == *"not sent (git ignores them; .lskinclude sends one): 40 files: "* ]] \
    && echo "PASS 20 files git ignores in a folder: one rule (by name where b/keep.tmp is sent); risk rules for the 20 .lskignore excludes; old copies gone" \
    || { echo "FAIL many files of one ending (exit $rc): on the SERVER: $(there manytmp); $(wc -l < "$T/bin/last.h") hide and $(wc -l < "$T/bin/last.r") risk rules; $out"; fails=$((fails + 1)); }
  # past 10,000 at-risk rules push names none (rsync matches each file against each rule) and says what may stay
  python3 -I -c 'import os, sys; [open(os.path.join(sys.argv[1], "n%05d.tmp" % i), "w").close() for i in range(10001)]' "$MP/b"
  echo '*.tmp' > "$MP/.lskignore"; out="$(RS push "$MP" 2>&1)"; rc=$?
  [[ $rc == 0 && ! -s "$T/bin/last.r" && "$(grep -c . "$T/bin/last.h")" == 10022 \
     && "$out" == *"lsk-client: old copies on the SERVER of 10041 paths git ignores may stay there (.lskignore could keep them, and they are too many to name to rsync): if an earlier push sent them, lsk-client.sh remove manytmp, then push"* ]] \
    && echo "PASS 10,041 files git ignores that .lskignore excludes: no at-risk rules, push says old copies may stay; b/ (b/keep.tmp is sent) by name" \
    || { echo "FAIL at-risk cap (exit $rc): $(wc -l < "$T/bin/last.h") hide and $(wc -l < "$T/bin/last.r") risk rules; $out"; fails=$((fails + 1)); }
fi

# ---- results come with no links: a link the SERVER put in _out/<id> never lands here (it could point at a file of this
# CLIENT, a key in ~/.ssh, that whoever reads the results would follow); a pull of another workspace path keeps them
if [[ -z "$RSYNC_BIN" ]]; then echo "SKIP results with no links: no rsync on this machine to pull with"
else
  LO="$T/srv-out"; KF="$T/home/keys-made-up"; mkdir -p "$LO/sub" "$KF"; echo "made-up test value" > "$KF/id_test"
  echo log > "$LO/logcat.txt"; ln -s "$KF/id_test" "$LO/key.txt"; ln -s "$KF" "$LO/sub/home"
  TO="$T/wt/.lsk/out/20261210-101010-test-43"; rm -rf "$TO"; : > "$T/bin/rsync.calls"
  out="$(RSYNC_PULL_FROM="$LO" RSYNC_BIN="$RSYNC_BIN" C itest "$T/wt" fakeavd it200-pass 2>&1)"; rc=$?
  PO="$T/pulled-out"; rm -rf "$PO"
  out2="$(RSYNC_PULL_FROM="$LO" RSYNC_BIN="$RSYNC_BIN" C pull _out/20261210-101010-test-43 "$PO" 2>&1)"; rc2=$?
  out3="$(C pull wt/app/build "$T/pulled-ws" 2>&1)"; rc3=$?; out4="$(C pull ./_out/x "$T/pulled-dot" 2>&1)"; rc4=$?
  calls="$(cat "$T/bin/rsync.calls")"
  [[ $rc == 0 && "$out" == *"LOCAL results: $TO/"* && -f "$TO/logcat.txt" && ! -e "$TO/key.txt" && ! -L "$TO/key.txt" \
     && ! -e "$TO/sub/home" && ! -L "$TO/sub/home" && "$(grep -F ':_out/20261210-101010-test-43/' <<< "$calls" | head -1)" == *"--no-links"* \
     && $rc2 == 0 && -f "$PO/logcat.txt" && ! -L "$PO/key.txt" && ! -e "$PO/key.txt" \
     && $rc3 == 0 && "$(grep -F ':wt/app/build/' <<< "$calls")" != *"--no-links"* \
     && $rc4 == 0 && "$(grep -F ':./_out/x/' <<< "$calls")" == *"--no-links"* ]] \
    && echo "PASS results come with no links: a link in _out/<id> (to a file of this CLIENT) does not arrive with a test's results, nor with pull _out/<id>; pull of another workspace path keeps its links" \
    || { echo "FAIL results with links ($rc, $rc2, $rc3, $rc4): $(cd "$TO" 2>/dev/null && find . | sort | tr '\n' ' ') | $out2 | $out3 | $out4 | $calls"; fails=$((fails + 1)); }
fi

# ---- L-24, L-25: a refused word names its rule; the skill shows where install's replace goes ----------------------
cls="-Pandroid.testInstrumentationRunnerArguments.class=$(for i in 1 2 3 4 5 6 7; do printf 'com.example.feature%d.screens.SettingsScreen%dInstrumentedTest,' $i $i; done)"
cls="${cls%,}"; : > "$T/bin/ssh.calls"
out="$(C itest "$T/wt" fakeavd "$cls" 2>&1)"; rc=$?
if [[ $rc == 2 && "$out" == *"bad word: ${cls:0:60}... (${#cls} characters; at most 256)"* && -z "$(grep -v ' ping$' "$T/bin/ssh.calls")" ]]
then echo "PASS a word refused for its length names its length (${#cls}) and the limit 256; nothing sent (the push's ping aside)"
else echo "FAIL long word (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(C device fakeavd text 'a;b' 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "bad word: a;b (letters, digits and ._:=,/@+*#\$%- only)" ]] && echo "PASS a word refused for a character names the characters allowed" \
  || { echo "FAIL bad character (exit $rc): $out"; fails=$((fails + 1)); }
out="$(C device fakeavd text "" 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "bad word:  (an empty word; at least 1 character)" ]] && echo "PASS an empty word is refused as empty" \
  || { echo "FAIL empty word (exit $rc): $out"; fails=$((fails + 1)); }
SKILL_DIR="$(dirname "$CLI")/skills/lsk-android-remote"
SKILL_MDS=("$SKILL_DIR"/*.md)   # the skill: SKILL.md and the files beside it it sends a session to
grep -q 'device <avd> install <apk> replace`' "${SKILL_MDS[@]}" && grep -q 'install <avd> replace <apk>' "${SKILL_MDS[@]}" \
  && grep -q 'plain words of at most 256 characters' "${SKILL_MDS[@]}" \
  && echo "PASS the skill shows device <avd> install <apk> replace whole, install <avd> replace <apk> too, and the 256 limit" \
  || { echo "FAIL the skill lacks the install forms or the word limit"; fails=$((fails + 1)); }

# ---- M-2: brief answers: the lines answer-lines.tsv keeps, the first error lines, a pointer to the rest ------------
want="QUEUED waiting for srv/gradle (a build of local use), up to 30 min
ACK 20261210-101010-gradle-42 started gradle :app:assembleDebug in p
a 'not responding' dialog of com.example had the focus: closed it (Close app)
errors (12 lines, all in _out/20261210-101010-gradle-42/errors.txt):
$(for ((i = 1; i <= 10; i++)); do echo "e: file:///p/M$i.kt:$i:1 Unresolved reference 'f$i'."; done)
... 2 more lines in _out/20261210-101010-gradle-42/errors.txt
hint: a line that says what to change
RESULT 20261210-101010-gradle-42 fail exit=1 6s
detail: results in workspace _out/20261210-101010-gradle-42/  (lsk-client.sh pull _out/20261210-101010-gradle-42 <local-dir>)
brief: 8 lines left out; all in _out/20261210-101010-gradle-42/job.log (lsk-client.sh log 20261210-101010-gradle-42 <lines>)"
out="$(C --brief gradle p s-brief 2>/dev/null)"; rc=$?
[[ $rc == 1 && "$out" == "$want" ]] && echo "PASS --brief: QUEUED, ACK, the dialog, 10 of 12 error lines and a pointer, hint, RESULT, detail; a count and job.log last" \
  || { echo "FAIL --brief (exit $rc):"; diff <(echo "$want") <(echo "$out") | sed 's/^/     /'; fails=$((fails + 1)); }
for sc in s-brief big-fail in200-fail; do
  v=(gradle p "$sc"); [[ $sc == in200* ]] && v=(device fakeavd instrument com.example.test/androidx.test.runner.AndroidJUnitRunner "$sc")
  raw="$(HOME="$T/home" PATH="$T/bin:$PATH" ssh -T u@10.9.9.9 stream "${v[@]}" 2>/dev/null | grep -vE '^(STREAM|END) [0-9]+-[0-9]+-r')"
  out="$(C --full "${v[@]}" 2>/dev/null)"
  [[ "$out" == "$raw" ]] && echo "PASS --full ${v[0]} $sc: the SERVER's answer byte for byte ($(wc -l <<<"$out") lines)" \
    || { echo "FAIL --full ${v[0]} $sc differs from the SERVER's answer"; fails=$((fails + 1)); }
done
want="ACK 20261210-101010-gradle-42 started gradle :app:assembleDebug in p
errors (50 lines, all in _out/20261210-101010-gradle-42/errors.txt):
$(for ((i = 1; i <= 10; i++)); do echo "e: file:///p/M$i.kt:$i:1 Unresolved reference 'f$i'."; done)
... 40 more lines in _out/20261210-101010-gradle-42/errors.txt
RESULT 20261210-101010-gradle-42 fail exit=1 6s
detail: results in workspace _out/20261210-101010-gradle-42/  (lsk-client.sh pull _out/20261210-101010-gradle-42 <local-dir>)
brief: 1 line left out; all in _out/20261210-101010-gradle-42/job.log (lsk-client.sh log 20261210-101010-gradle-42 <lines>)"
out="$(C --brief gradle p s-short-block 2>/dev/null)"; rc=$?
[[ $rc == 1 && "$out" == "$want" ]] && echo "PASS --brief: a block whose header says 50 but 11 lines come ends at RESULT; RESULT and detail kept" \
  || { echo "FAIL --brief short block (exit $rc):"; diff <(echo "$want") <(echo "$out") | sed 's/^/     /'; fails=$((fails + 1)); }
# M-5: a brief answer shows an am instrument run's FAILED lines (3, 2 when more failed) with their reasons while 180
# bytes last, never its tests= lines; the tests: line only when the FAILED lines did not name every failure
ia=(device fakeavd instrument com.example.test/androidx.test.runner.AndroidJUnitRunner)
o1="$(C --brief "${ia[@]}" in200-fail 2>/dev/null)"; o2="$(C --brief "${ia[@]}" in-manyfail 2>/dev/null)"
o3="$(C --brief "${ia[@]}" in-longwhy 2>/dev/null)"
f1="$(grep '^FAILED ' <<<"$o1")"; f2="$(grep -E '^(FAILED |tests:)' <<<"$o2")"; f3="$(grep '^FAILED ' <<<"$o3")"
if [[ "$f1" == "$(for i in 12 57 140; do c="com.example.feature$(( (i - 1) / 10 + 1 )).Screen$(( (i - 1) / 10 + 1 ))Test"
                    echo "FAILED $c#showsState$i: java.lang.AssertionError: expected:<3> but was:<2>"; done)" \
      && "$o1" != *$'\ntests'* \
      && "$f2" == "FAILED a.T#t1: java.lang.AssertionError: expected:<1> but was:<0>"$'\n'"FAILED a.T#t2: java.lang.AssertionError: expected:<2> but was:<0>"$'\n'"tests: 200 run, 8 failed: a.T#t1, "* \
      && "$o2" != *"more failed"* \
      && "$f3" == "FAILED a.T#t1: java.lang.IllegalStateException: $(printf 'x%.0s' {1..64})..."$'\n'"FAILED a.T#t2"$'\n'"FAILED a.T#t3" ]]
then echo "PASS --brief instrument: FAILED lines with their reasons while 180 bytes last (3; 2 and tests: when more failed), no tests= lines"
else echo "FAIL --brief instrument FAILED lines:"; printf '%s\n' "$f1" -- "$f2" -- "$f3" | sed 's/^/     /'; fails=$((fails + 1)); fi
out="$(C --brief device fakeavd instrument com.example.test/androidx.test.runner.AndroidJUnitRunner in-nostart 2>/dev/null)"; rc=$?
[[ $rc == 1 && "$out" == *$'\nINSTRUMENTATION_STATUS: Error=Unable to find instrumentation info for: '*$'\nandroid.util.AndroidException: INSTRUMENTATION_FAILED: '* \
   && "$out" != *"Instrument.run"* && "$out" != *"id=ActivityManagerService"* ]] \
  && echo "PASS --brief instrument whose runner is not there: why it did not start is kept" \
  || { echo "FAIL --brief instrument, no runner (exit $rc): $out"; fails=$((fails + 1)); }
for sc in s-pass:0 s-fail:1 s-aborted:1 s-refuse:2 s-refused-after-ack:2 s-crash:1 s-down:3 s-hung:3 s-hung-mid:3; do
  b="$(C --brief gradle p "${sc%:*}" >/dev/null 2>&1; echo $?)"; f="$(C --full gradle p "${sc%:*}" >/dev/null 2>&1; echo $?)"
  [[ $b == "${sc#*:}" && $f == "${sc#*:}" ]] && echo "PASS ${sc%:*}: exit ${sc#*:} in a brief answer and in a full one" \
    || { echo "FAIL ${sc%:*}: exit $b brief, $f full (want ${sc#*:})"; fails=$((fails + 1)); }
done
out="$(C --brief gradle p s-refuse 2>&1)"
[[ "$out" == "REFUSE busy: srv/avd:x in local use: emulator qemu pid 1" ]] && echo "PASS a refusal is kept whole in a brief answer" \
  || { echo "FAIL brief refusal: $out"; fails=$((fails + 1)); }
out="$(C --brief device fakeavd tap 1 2 s-dev-fail 2>&1)"
[[ "$out" == $'error: device offline\nRESULT device tap fail exit=1' ]] && echo "PASS a device action's answer stays whole when brief" \
  || { echo "FAIL brief device tap: $out"; fails=$((fails + 1)); }
out="$(C --brief build "$T/wt" small-pass 2>&1)"
[[ "$out" != *"Number of regular files"* && "$out" != *"pulled "* && "$out" == *"lsk-client: push "* && "$out" == *"LOCAL results: "* ]] \
  && echo "PASS build, brief: no rsync counts, no pulled line; the push line and LOCAL results stay" \
  || { echo "FAIL build brief: $out"; fails=$((fails + 1)); }
out="$(C --full build "$T/wt" small-pass 2>&1)"
[[ "$out" == *"Number of regular files"* && "$out" == *"lsk-client: pulled "* ]] && echo "PASS build, full: rsync's counts and the pulled line" \
  || { echo "FAIL build full: $out"; fails=$((fails + 1)); }
# which answer, when: --full/--brief, then LSK_ANSWER (environment, then lsk.local.conf), then auto (D-8)
A() {   # <conf> <words...>, LSK_ANSWER only as AENV says (LSK_ANSWER=<value>, or nothing)
  local conf="$1"; shift
  env -u LSK_ANSWER ${AENV:-} HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
    LSK_SSH_KEY="$T/home/.ssh/none" bash "$CLI" "$@"; }
kind() { if grep -q '^brief: ' <<<"$1"; then echo brief; elif grep -q '^e: file:///p/M12' <<<"$1"; then echo full; else echo "?"; fi; }
printf 'LSK_ANSWER=full\n' > "$T/full.conf"; printf 'LSK_ANSWER = Brief\n' > "$T/brief.conf"
[[ "$(kind "$(A "$T/none.conf" gradle p s-brief 2>/dev/null)")" == brief ]] && echo "PASS auto: brief when stdout is not a terminal" \
  || { echo "FAIL auto in a pipe is not brief"; fails=$((fails + 1)); }
[[ "$(kind "$(A "$T/full.conf" gradle p s-brief 2>/dev/null)")" == full ]] && echo "PASS LSK_ANSWER=full in lsk.local.conf: full in a pipe" \
  || { echo "FAIL LSK_ANSWER=full in the conf"; fails=$((fails + 1)); }
[[ "$(kind "$(AENV=LSK_ANSWER=brief A "$T/full.conf" gradle p s-brief 2>/dev/null)")" == brief ]] && echo "PASS LSK_ANSWER in the environment wins over lsk.local.conf" \
  || { echo "FAIL LSK_ANSWER environment over conf"; fails=$((fails + 1)); }
[[ "$(kind "$(A "$T/full.conf" --brief gradle p s-brief 2>/dev/null)")" == brief && \
   "$(kind "$(A "$T/brief.conf" --addr 10.9.9.9 --full gradle p s-brief 2>/dev/null)")" == full ]] \
  && echo "PASS --brief and --full win over LSK_ANSWER, before or after --addr" || { echo "FAIL --brief/--full over the setting"; fails=$((fails + 1)); }
out="$(AENV=LSK_ANSWER=short A "$T/none.conf" gradle p s-brief 2>&1)"
[[ "$out" == *"LSK_ANSWER=short is not auto, brief or full: auto"* && "$(kind "$out")" == brief ]] && echo "PASS LSK_ANSWER=short: named, and auto taken" \
  || { echo "FAIL a bad LSK_ANSWER: $(head -2 <<<"$out")"; fails=$((fails + 1)); }
if script -qec true /dev/null >/dev/null 2>&1; then   # a terminal (util-linux script)
  q() { printf '%q ' "$@"; }
  out="$(script -qec "$(q env -u LSK_ANSWER HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u \
          LSK_ADDR=10.9.9.9 LSK_SSH_KEY="$T/home/.ssh/none" bash "$CLI" gradle p s-brief) 2>/dev/null" /dev/null | tr -d '\r')"
  [[ "$(kind "$out")" == full ]] && echo "PASS auto: full at a terminal" || { echo "FAIL auto at a terminal: $(kind "$out")"; fails=$((fails + 1)); }
  out="$(script -qec "$(q env HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/brief.conf" LSK_ALIAS=srv-lsk LSK_USER=u \
          LSK_ADDR=10.9.9.9 LSK_SSH_KEY="$T/home/.ssh/none" LSK_ANSWER= bash "$CLI" gradle p s-brief) 2>/dev/null" /dev/null | tr -d '\r')"
  [[ "$(kind "$out")" == brief ]] && echo "PASS LSK_ANSWER=brief in lsk.local.conf: brief at a terminal too" || { echo "FAIL conf brief at a terminal"; fails=$((fails + 1)); }
else echo "SKIP the terminal checks: no util-linux script here"; fi
mkdir -p "$T/noal/client"; cp "$CLI" "$T/noal/client/"          # a client with no answer-lines.tsv beside it
out="$(CLI="$T/noal/client/lsk-client.sh" C --brief gradle p s-brief 2>&1)"; rc=$?
[[ $rc == 1 && "$out" == *"no $T/noal/client/answer-lines.tsv: a full answer"* && "$(kind "$out")" == full ]] \
  && echo "PASS without answer-lines.tsv a brief answer is a full one, and says so" || { echo "FAIL no answer-lines.tsv (exit $rc)"; fails=$((fails + 1)); }
out="$(python3 -I "$(dirname "$CLI")/tests/answer-lines.py" "$(dirname "$(dirname "$CLI")")" 2>&1)"; rc=$?
[[ $rc == 0 ]] && echo "PASS answer-lines.tsv decides every line lsk-job, lsk-server and the gate can send: $(tail -1 <<<"$out")" \
  || { echo "FAIL answer-lines.py: $out"; fails=$((fails + 1)); }
AL="$T/al"; mkdir -p "$AL/client/tests"; cp -r "$(dirname "$(dirname "$CLI")")/server" "$AL/"
cp "$(dirname "$CLI")/answer-lines.tsv" "$CLI" "$AL/client/"
printf '\ndef _probe():\n    jobio.say(f"brand new line {1}")\n    jobio.say(new_value)\n' >> "$AL/server/lsk_job/gradle.py"
out="$(python3 -I "$(dirname "$CLI")/tests/answer-lines.py" "$AL" 2>&1)"; rc=$?
[[ $rc == 1 && "$out" == *"'brand new line X'"* && "$out" == *"@gradle._probe:new_value"* ]] \
  && echo "PASS answer-lines.py fails on a new line of lsk-job, and on a new value-led line, naming each" \
  || { echo "FAIL answer-lines.py on a new line (exit $rc): $out"; fails=$((fails + 1)); }
cp "$(dirname "$CLI")/answer-lines.tsv" "$AL/client/"; printf 'keep\t.*\tanything\n' >> "$AL/client/answer-lines.tsv"
cp "$(dirname "$CLI")/../server/lsk_job/gradle.py" "$AL/server/lsk_job/gradle.py"
out="$(python3 -I "$(dirname "$CLI")/tests/answer-lines.py" "$AL" 2>&1)"; rc=$?
[[ $rc == 1 && "$out" == *"matches any line"* ]] && echo "PASS answer-lines.py refuses a pattern that keeps any line" \
  || { echo "FAIL answer-lines.py took a catch-all (exit $rc): $out"; fails=$((fails + 1)); }
# a value that leads a line is read where the code sets it; a site is never kept; whole is never a brief answer's
printf '\ndef _probe():\n    lead = f"brand new {1} line"\n    jobio.say(lead)\n' >> "$AL/server/lsk_job/gradle.py"
cp "$(dirname "$CLI")/answer-lines.tsv" "$AL/client/"
out="$(python3 -I "$(dirname "$CLI")/tests/answer-lines.py" "$AL" 2>&1)"; rc=$?
[[ $rc == 1 && "$out" == *"'brand new X line'"* && "$out" != *"@gradle._probe:lead"* ]] \
  && echo "PASS answer-lines.py reads a leading value's text where the function sets it (not a site)" \
  || { echo "FAIL answer-lines.py, a leading value (exit $rc): $out"; fails=$((fails + 1)); }
cp "$(dirname "$CLI")/../server/lsk_job/gradle.py" "$AL/server/lsk_job/gradle.py"
errs_site='@gradle.do_gradle:join'; jobs_site='@jobs.jobs_list:join'
sed "s/^block\t$errs_site\t/keep\t$errs_site\t/" "$(dirname "$CLI")/answer-lines.tsv" > "$AL/client/answer-lines.tsv"
out="$(python3 -I "$(dirname "$CLI")/tests/answer-lines.py" "$AL" 2>&1)"; rc=$?
sed "s/^block\t$errs_site\t/whole\t$errs_site\t/" "$(dirname "$CLI")/answer-lines.tsv" > "$AL/client/answer-lines.tsv"
out2="$(python3 -I "$(dirname "$CLI")/tests/answer-lines.py" "$AL" 2>&1)"; rc2=$?
sed "s/^whole\t$jobs_site\t/block\t$jobs_site\t/" "$(dirname "$CLI")/answer-lines.tsv" > "$AL/client/answer-lines.tsv"
out3="$(python3 -I "$(dirname "$CLI")/tests/answer-lines.py" "$AL" 2>&1)"; rc3=$?
[[ $rc == 1 && "$out" == *"never by its site"* && $rc2 == 1 && "$out2" == *"whole, but gradle.do_gradle serves brief answers"* \
   && $rc3 == 1 && "$out3" == *"block, but jobs.jobs_list says no errors or crash block header"* ]] \
  && echo "PASS answer-lines.py refuses keep @site, whole for a site of gradle.py, and block where no block header is said" \
  || { echo "FAIL answer-lines.py site kinds ($rc, $rc2, $rc3): $out | $out2 | $out3"; fails=$((fails + 1)); }

# ---- M-3: --detach returns at the ACK; wait reads the verdict later (log <id> 2), D-9: 10 still running ----------
rm -f "$T/home/.cache/lsk/srv-lsk.nostream"        # a SERVER from before, as a check above left it
: > "$T/bin/ssh.calls"; t0=$SECONDS
out="$(C --detach gradle p s-slow-detach 2>&1)"; rc=$?; secs=$((SECONDS - t0))
left=1; for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$T/bin/ssh .*s-slow-detach" >/dev/null || { left=0; break; }; sleep 0.2; done
if [[ $rc == 0 && "$out" == "ACK 20261210-101010-gradle-50 stream=20261212-101010-r5050aa detached; then: lsk-client.sh wait 20261210-101010-gradle-50" \
      && $secs -le 5 && "$(wc -l < "$T/bin/ssh.calls")" == 1 && $left == 0 ]]
then echo "PASS --detach gradle: one line at the ACK ($secs s, the job sleeps 30 s on), its connection closed, nothing cancelled"
else echo "FAIL --detach gradle (exit $rc, $secs s, $(wc -l < "$T/bin/ssh.calls") requests, its ssh left: $left): $out"; fails=$((fails + 1)); fi
out="$(C --detach gradle p s-refuse 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE busy: srv/avd:x in local use: emulator qemu pid 1" ]] && echo "PASS --detach: a refusal before the ACK, exit 2" \
  || { echo "FAIL --detach refused (exit $rc): $out"; fails=$((fails + 1)); }
out="$(C --detach gradle p s-queueno-booted 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == *"REFUSE busy (queue=no): srv/gradle in local use; avd fakeavd, which this test booted, was stopped again"* ]] \
  && echo "PASS --detach: a refusal after a boot, a job record but no ACK, exit 2" \
  || { echo "FAIL --detach refused after a boot (exit $rc): $out"; fails=$((fails + 1)); }
out="$(C --detach gradle p s-down 2>&1)"; rc=$?
[[ $rc == 3 && "$out" == DOWN* ]] && echo "PASS --detach: DOWN, exit 3" || { echo "FAIL --detach down (exit $rc): $out"; fails=$((fails + 1)); }
out="$(C --detach gradle p s-hung 2>&1)"; rc=$?
[[ $rc == 3 && "$out" == HUNG* ]] && echo "PASS --detach: HUNG, exit 3" || { echo "FAIL --detach hung (exit $rc): $out"; fails=$((fails + 1)); }
out="$(C --brief gradle p s-hung-mid 2>/dev/null)"; rc=$?
[[ $rc == 3 && "$(tail -1 <<<"$out")" == "HUNG lsk-server on this host runs (pid 4242) but does not answer"* && "$out" == *$'\ne: one\nHUNG '* ]] \
  && echo "PASS --brief: a HUNG line mid-answer ends the errors block and is kept, exit 3" \
  || { echo "FAIL --brief hung mid-answer (exit $rc): $out"; fails=$((fails + 1)); }
out="$(C --detach status 2>&1)"; rc=$?; out2="$(C --detach run "$T/wt" device fakeavd tap 1 2 2>&1)"; rc2=$?
out3="$(C --detach avd stop fakeavd 2>&1)"; rc3=$?
[[ $rc == 2 && $rc2 == 2 && $rc3 == 2 && "$out" == "--detach: only for build, itest, gradle, test, device <avd> instrument|orchestrate, avd start, and run with those" \
   && "$out2" == "$out" && "$out3" == "$out" ]] && echo "PASS --detach refuses a query, a quick device action and avd stop" \
  || { echo "FAIL --detach of other commands ($rc, $rc2, $rc3): $out | $out2 | $out3"; fails=$((fails + 1)); }
# avd start is a job with an ACK (M-6): --detach returns there; wait reads its RESULT later
t0=$SECONDS; out="$(C --detach avd start s-avd-detach 2>&1)"; rc=$?; secs=$((SECONDS - t0))
out2="$(LSK_WAIT_NAP=0 C wait 20261210-101010-avd-start-80 2>&1)"; rc2=$?
[[ $rc == 0 && $secs -lt 20 && "$out" == "ACK 20261210-101010-avd-start-80 stream=20261212-101010-r8080ab detached; then: lsk-client.sh wait 20261210-101010-avd-start-80" \
   && $rc2 == 0 && "$out2" == "RESULT 20261210-101010-avd-start-80 pass avd start s-avd-detach as emulator-5554" \
   && "$(grep -c ' stream avd start s-avd-detach$' "$T/bin/ssh.calls")" == 1 ]] \
  && echo "PASS --detach avd start: one line at the ACK; wait <job-id> returns its RESULT" \
  || { echo "FAIL --detach avd start (exit $rc, $secs s; wait exit $rc2): $out | $out2"; fails=$((fails + 1)); }
mkdir -p "$T/home/.cache/lsk"; : > "$T/home/.cache/lsk/srv-lsk.nostream"
out="$(C --detach gradle p s-slow-detach 2>&1)"; rc=$?; rm -f "$T/home/.cache/lsk/srv-lsk.nostream"
[[ $rc == 2 && "$out" == "--detach: srv-lsk runs Lanstoke from before resumable answers"* ]] && echo "PASS --detach refused for a SERVER that does not stream" \
  || { echo "FAIL --detach, old SERVER (exit $rc): $out"; fails=$((fails + 1)); }
: > "$T/bin/rsync.calls"
out="$(C --detach build "$T/wt" s-slow-detach 2>/dev/null)"; rc=$?
rec="$T/home/.cache/lsk/detached/srv-lsk/20261210-101010-gradle-50"
[[ $rc == 0 && "$out" == "ACK 20261210-101010-gradle-50 "*" detached; then: lsk-client.sh wait 20261210-101010-gradle-50" \
   && "$(wc -l < "$T/bin/rsync.calls")" == 1 && "$(cat "$rec" 2>&1)" == "$T/wt/.lsk/out/20261210-101010-gradle-50" ]] \
  && echo "PASS --detach build: pushed, one line, and where wait puts its results noted" \
  || { echo "FAIL --detach build (exit $rc): $out / $(cat "$rec" 2>&1)"; fails=$((fails + 1)); }
: > "$T/bin/ssh.calls"
out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-50 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == $'RESULT 20261210-101010-gradle-50 pass exit=0 61s\nLOCAL results: '"$T/wt/.lsk/out/20261210-101010-gradle-50/" \
   && -f "$T/wt/.lsk/out/20261210-101010-gradle-50/from-dir" && ! -e "$rec" && "$(grep -c ' log 20261210-101010-gradle-50 2$' "$T/bin/ssh.calls")" == 3 ]] \
  && echo "PASS wait: nothing while it runs, then its RESULT line, the results pulled where the detached build said; 3 log polls" \
  || { echo "FAIL wait (exit $rc): $out"; fails=$((fails + 1)); }
out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-51 pull="$T/pulled51" 2>&1)"; rc=$?
want="RESULT 20261210-101010-gradle-51 fail exit=1 30s
$(for ((i = 1; i <= 5; i++)); do echo "e: file:///p/M$i.kt:$i:1 Unresolved reference 'f$i'."; done)
... 7 more lines in _out/20261210-101010-gradle-51/errors.txt
LOCAL results: $T/pulled51/"
[[ $rc == 1 && "$out" == "$want" ]] && echo "PASS wait on a failure: RESULT, 5 error lines and where the rest is, pull=<dir>; exit 1" \
  || { echo "FAIL wait on a failure (exit $rc):"; diff <(echo "$want") <(echo "$out") | sed 's/^/     /'; fails=$((fails + 1)); }
t0=$SECONDS; out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-52 max=0 2>&1)"; rc=$?
[[ $rc == 10 && "$out" == "still running: 20261210-101010-gradle-52 on srv-lsk after 0 min (lsk-client.sh wait 20261210-101010-gradle-52 waits on)" ]] \
  && echo "PASS wait max=0 on a running job: one line, exit 10 (D-9)" || { echo "FAIL wait max (exit $rc): $out"; fails=$((fails + 1)); }
out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-53 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE job 20261210-101010-gradle-53 is not yours" ]] && echo "PASS wait on another CLIENT's job: refused, exit 2" \
  || { echo "FAIL wait not yours (exit $rc): $out"; fails=$((fails + 1)); }
echo "20261210-101010-gradle-54  died     a          gradle p assembleDebug" > "$T/bin/jobs.rows"
out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-54 2>&1)"; rc=$?; rm -f "$T/bin/jobs.rows"
[[ $rc == 1 && "$out" == "died: 20261210-101010-gradle-54 ended on srv-lsk without a verdict"* ]] && echo "PASS wait on a job whose lsk-job died: jobs says so, exit 1" \
  || { echo "FAIL wait died (exit $rc): $out"; fails=$((fails + 1)); }
out="$(LSK_WAIT_NAP=0 LSK_RESUME_NAP=0 LSK_RESUME_MIN=0 C wait 20261210-101010-gradle-55 2>&1)"; rc=$?
[[ $rc == 255 && "$out" == *"no answer from srv-lsk for 0 min (exit 255); 20261210-101010-gradle-55 may still run there"* ]] && echo "PASS wait with no contact: gives up after LSK_RESUME_MIN, exit 255" \
  || { echo "FAIL wait no contact (exit $rc): $out"; fails=$((fails + 1)); }
out="$(LSK_WAIT_NAP=0 LSK_RESUME_NAP=0 C wait 20261210-101010-gradle-55 max=0 2>&1)"; rc=$?   # LSK_RESUME_MIN: its 30
out2="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-56 max=0 2>/dev/null)"; rc2=$?
[[ $rc == 255 && "$out" != *"still running"* && $rc2 == 3 && "$out2" == "DOWN lsk-server is not running on this host"* ]] \
  && echo "PASS wait max=0 with no answer is no 'still running': 255 unreachable, 3 with the DOWN line" \
  || { echo "FAIL wait max=0 without an answer ($rc, $rc2): $out | $out2"; fails=$((fails + 1)); }
out="$(C wait 42 2>&1)"; rc=$?; out2="$(C wait 20261210-101010-gradle-52 max=soon 2>&1)"; rc2=$?
[[ $rc == 2 && $rc2 == 2 && "$out" == usage:* && "$out2" == "bad word: max=soon"* ]] && echo "PASS wait: a bad id or max is refused, exit 2" \
  || { echo "FAIL wait words ($rc, $rc2): $out | $out2"; fails=$((fails + 1)); }
: > "$T/bin/ssh.calls"
out="$(LSK_WAIT_NAP=0 LSK_RESUME_NAP=0 LSK_RESUME_MIN=0 C run "$T/wt" gradle p s-lost 2>/dev/null)"; rc=$?
[[ $rc == 0 && "$out" == *$'\nRESULT 20261210-101010-gradle-60 pass exit=0 61s\nLOCAL results: '* \
   && "$(grep -c ' log 20261210-101010-gradle-60 2$' "$T/bin/ssh.calls")" == 3 && "$(grep -c ' state 20261210-101010-gradle-60$' "$T/bin/ssh.calls")" == 1 \
   && "$(grep -c ' jobs$' "$T/bin/ssh.calls")" == 0 ]] \
  && echo "PASS a lost stream: run waits by log <id> 2 (state <id> once), prints the RESULT line, pulls" \
  || { echo "FAIL a lost stream (exit $rc): $out"; fails=$((fails + 1)); }
# a job whose RESULT is followed by more lines: log <id> 2 ends with detail; wait reads its RESULT further up
out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-57 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "RESULT 20261210-101010-gradle-57 aborted refused: busy: srv/gradle in local use" ]] \
  && echo "PASS wait on a job whose RESULT has lines after it: that RESULT, exit 2 (not 'still running')" \
  || { echo "FAIL wait, RESULT then more lines (exit $rc): $out"; fails=$((fails + 1)); }
# a job that ended (jobs: fail) with no RESULT line: what its log ends with, exit 1, at the first poll
echo "20261210-101010-gradle-58  fail     a          gradle p assembleDebug  exit=1 5s" > "$T/bin/jobs.rows"
: > "$T/bin/ssh.calls"; out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-58 2>&1)"; rc=$?; rm -f "$T/bin/jobs.rows"
[[ $rc == 1 && "$out" == "ended: 20261210-101010-gradle-58 (fail on srv-lsk) has no RESULT line in the end of its log, which says:"$'\n'"> Task :app:compileDebugKotlin"$'\n'"e: something went wrong"* \
   && "$(grep -c ' log 20261210-101010-gradle-58 2$' "$T/bin/ssh.calls")" == 1 ]] \
  && echo "PASS wait on a job that ended with no RESULT line: jobs at the first poll, the log's end, exit 1" \
  || { echo "FAIL wait, ended without RESULT (exit $rc): $out"; fails=$((fails + 1)); }
# run whose answer broke off for good waits LSK_RUN_WAIT_MIN for the job; then exit 10, and wait pulls where run would have
out="$(cd "$T" && LSK_RUN_WAIT_MIN=0 LSK_WAIT_NAP=0 LSK_RESUME_NAP=0 LSK_RESUME_MIN=0 C run wt gradle p s-lost-long 2>/dev/null)"; rc=$?
[[ $rc == 10 && "$out" == *"still running: 20261210-101010-gradle-61 on srv-lsk after 0 min (lsk-client.sh wait 20261210-101010-gradle-61 waits on, and pulls)" \
   && "$(cat "$T/home/.cache/lsk/detached/srv-lsk/20261210-101010-gradle-61" 2>&1)" == "$T/wt/.lsk/out/20261210-101010-gradle-61" ]] \
  && echo "PASS run with a lost stream and a job that runs on: ends at LSK_RUN_WAIT_MIN, exit 10, wait's pull noted" \
  || { echo "FAIL run past its wait (exit $rc): $out"; fails=$((fails + 1)); }
# in the last minute before max no query is sent again (no reconnect scan past max)
: > "$T/bin/ssh.calls"; t0=$SECONDS
out="$(LSK_WAIT_NAP=0 LSK_RESUME_NAP=3 C wait 20261210-101010-gradle-55 max=0 2>&1)"; rc=$?; secs=$((SECONDS - t0))
[[ $rc == 255 && $secs -le 2 && "$(grep -c ' log 20261210-101010-gradle-55 2$' "$T/bin/ssh.calls")" == 1 ]] \
  && echo "PASS wait in its last minute: a poll with no answer is not sent again; ends at max ($secs s)" \
  || { echo "FAIL wait near max (exit $rc, $secs s, $(grep -c ' log 20261210-101010-gradle-55 2$' "$T/bin/ssh.calls") polls): $out"; fails=$((fails + 1)); }

# Step 2c: wait returns at a job that turned quiet (state <id>): state's line, a quiet: line, exit 10; the next wait
# asks state after the cursor it kept, so that quiet is told once; a wait that ends drops the cursor; a SERVER from
# before state: jobs instead (noted for 10 min), no quiet return
q59="job 20261210-101010-gradle-59 running, quiet, started 12m0s ago: gradle p assembleDebug; build 11m0s, quiet 10m0s: no new output, CPU, disk writes or network; last output 10m0s ago: > Task :app:x"
echo "$q59" > "$T/bin/state.rows"; rm -rf "$T/home/.cache/lsk/wait"
: > "$T/bin/ssh.calls"; out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-59 2>&1)"; rc=$?
cur="$(cat "$T/home/.cache/lsk/wait/srv-lsk/20261210-101010-gradle-59" 2>/dev/null)"
[[ $rc == 10 && "$out" == "$q59"$'\n'"quiet: 20261210-101010-gradle-59 still runs on srv-lsk, but nothing of it moved for a while (its line above); lsk-client.sh wait 20261210-101010-gradle-59 waits on past this quiet, cancel 20261210-101010-gradle-59 stops it" \
   && "$cur" =~ ^b1fff677\.[0-9]+$ && "$(grep -c ' log 20261210-101010-gradle-59 2$' "$T/bin/ssh.calls")" == 1 \
   && "$(grep -c ' state 20261210-101010-gradle-59$' "$T/bin/ssh.calls")" == 1 ]] \
  && echo "PASS wait at a quiet job: state's line, then quiet:, exit 10, at the first poll; its cursor kept" \
  || { echo "FAIL wait at a quiet job (exit $rc, cursor '$cur'): $out"; fails=$((fails + 1)); }
: > "$T/bin/ssh.calls"; out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-59 max=0 2>&1)"; rc=$?
[[ $rc == 10 && "$out" == "still running: 20261210-101010-gradle-59 on srv-lsk after 0 min (lsk-client.sh wait 20261210-101010-gradle-59 waits on)" \
   && "$(grep -c " state 20261210-101010-gradle-59 after=$cur\$" "$T/bin/ssh.calls")" == 1 ]] \
  && echo "PASS the next wait asks state after that cursor: the same quiet is not told again" \
  || { echo "FAIL wait past a quiet (exit $rc): $out | $(grep ' state ' "$T/bin/ssh.calls" | tr '\n' '|')"; fails=$((fails + 1)); }
echo b1fff677.5 > "$T/home/.cache/lsk/wait/srv-lsk/20261210-101010-gradle-51"
out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-51 pull="$T/pulled51q" 2>&1)"; rc=$?
[[ $rc == 1 && "$out" == "RESULT 20261210-101010-gradle-51 fail "* && ! -e "$T/home/.cache/lsk/wait/srv-lsk/20261210-101010-gradle-51" ]] \
  && echo "PASS a wait that ends drops the job's cursor" || { echo "FAIL wait's cursor at the end (exit $rc): $out"; fails=$((fails + 1)); }
: > "$T/bin/state.old"; : > "$T/bin/jobs.once"; rm -f "$T/home/.cache/lsk/srv-lsk.nostate"
: > "$T/bin/ssh.calls"; out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-59 max=0 2>&1)"; rc=$?
calls1="$(grep -c ' state 20261210-101010-gradle-59' "$T/bin/ssh.calls") $(grep -c ' jobs$' "$T/bin/ssh.calls")"
: > "$T/bin/ssh.calls"; out2="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-59 max=0 2>&1)"; rc2=$?
calls2="$(grep -c ' state 20261210-101010-gradle-59' "$T/bin/ssh.calls") $(grep -c ' jobs$' "$T/bin/ssh.calls")"
rm -f "$T/bin/state.old" "$T/bin/state.rows" "$T/home/.cache/lsk/srv-lsk.nostate"
[[ $rc == 10 && $rc2 == 10 && "$out" == "still running: "* && "$out2" == "still running: "* && "$calls1" == "1 1" && "$calls2" == "0 1" ]] \
  && echo "PASS a SERVER from before state: jobs instead, no quiet return; state not asked again for a while" \
  || { echo "FAIL wait, a SERVER without state ($rc, $rc2, calls $calls1 / $calls2): $out | $out2"; fails=$((fails + 1)); }

# ---- M-3 step 2: watch, and wait on follow. The waits above were of a SERVER that does not announce follow: none
# sent it. Now one that does: follow.<id> holds a job's change lines, follow.<id>.end its last line (the fake above)
[[ ! -e "$T/bin/follow.calls" ]] && echo "PASS wait on a SERVER that does not announce follow: polls as before, never sends it" \
  || { echo "FAIL follow sent to a SERVER without it: $(cat "$T/bin/follow.calls")"; fails=$((fails + 1)); }
echo "PONG srv 2026-12-19T10:00:00+0100 peer=a protocol=$(pk SERVER_PROTOCOL) accepts=$(pk SERVER_ACCEPTS_MIN) features=$(pk SERVER_FEATURES)" > "$T/bin/pong"
rm -f "$T/home/.cache/lsk/srv-lsk.protocol"
fj() { echo "20261210-101010-gradle-$1"; }
flines() {   # <n> <job-id>: the change lines of a build of 2,000 tasks, as lsk-server sends them, the first n
  local j="$2"
  { echo "job $j phase=queue t=0s"; echo "job $j phase=build t=2s tasks=0/~2000 eta~4m0s"
    for i in 1 2 3 4 5 6 7 8 9; do echo "job $j tasks=$((i * 200))/~2000 t=$((i * 24))s"; done
    echo "job $j phase=report t=3m58s"; } | head -"$1"
}
fcalls() { wc -l < "$T/bin/follow.calls" 2>/dev/null | tr -d ' '; }
FC="$T/home/.cache/lsk/follow/srv-lsk"
j="$(fj 71)"; flines 12 "$j" > "$T/bin/follow.$j"; echo "RESULT $j pass exit=0 4m2s" > "$T/bin/follow.$j.end"
: > "$T/bin/ssh.calls"; rm -f "$T/bin/follow.calls"; t0=$SECONDS
out="$(LSK_OWNER=w1 C watch "$j" 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == "$(cat "$T/bin/follow.$j" "$T/bin/follow.$j.end")" && "$(fcalls)" == 1 && "$(cat "$T/bin/follow.calls")" == "follow $j" \
   && "$(grep -cE ' (log|state|jobs)( |$)' "$T/bin/ssh.calls")" == 0 && -z "$(ls -A "$FC" 2>/dev/null)" && $((SECONDS - t0)) -le 5 ]] \
  && echo "PASS watch <job-id>: one follow, its change lines and RESULT as they come ($(wc -l <<<"$out") lines for 2,000 tasks), exit 0, nothing polled" \
  || { echo "FAIL watch (exit $rc, calls $(fcalls)): $out"; fails=$((fails + 1)); }
# a cut inside a line (the gate's HUNG line on stderr): the resume asks from the last whole line; no line twice
j="$(fj 72)"; flines 12 "$j" > "$T/bin/follow.$j"; echo "RESULT $j fail exit=1 4m2s" > "$T/bin/follow.$j.end"
n="$(head -3 "$T/bin/follow.$j" | wc -c)"; echo $((n + 9)) > "$T/bin/follow.$j.cutat"; rm -f "$T/bin/follow.calls"
out="$(LSK_RESUME_NAP=0 LSK_OWNER=w1 C watch "$j" 2>"$T/watch.err")"; rc=$?
[[ $rc == 1 && "$out" == "$(cat "$T/bin/follow.$j" "$T/bin/follow.$j.end")" && "$(sed -n 2p "$T/bin/follow.calls")" == "follow $j from=$n" \
   && "$(cat "$T/watch.err")" == "HUNG lsk-server on this host runs"*$'\n'"lsk-client: follow: connection lost (exit 3); resuming ..." ]] \
  && echo "PASS watch, its answer cut inside a line: resumed from=<the last whole line's end>, each line once; a failed build exits 1" \
  || { echo "FAIL watch, cut (exit $rc): $out | $(tr '\n' '|' < "$T/bin/follow.calls") | $(cat "$T/watch.err")"; fails=$((fails + 1)); }
# stopped (Monitor's deadline, a TaskStop): its ssh ends with it; run again, it goes on after the last line it printed
j="$(fj 75)"; flines 4 "$j" > "$T/bin/follow.$j"; touch "$T/bin/follow.$j.hang"; rm -f "$T/bin/follow.calls"
out="$(HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
  LSK_SSH_KEY="$T/home/.ssh/none" LSK_OWNER=w1 timeout 3 bash "$CLI" watch "$j" 2>&1)"; rc=$?
n="$(wc -c < "$T/bin/follow.$j")"; sleep 0.5; alive=0; kill -0 "$(cat "$T/bin/follow.$j.pid")" 2>/dev/null && alive=1
flines 12 "$j" > "$T/bin/follow.$j"; rm -f "$T/bin/follow.$j.hang"; echo "RESULT $j pass exit=0 4m2s" > "$T/bin/follow.$j.end"
out2="$(LSK_OWNER=w1 C watch "$j" 2>&1)"; rc2=$?
[[ $rc == 124 && "$out" == "$(flines 4 "$j")" && $rc2 == 0 && "$out2" == "$(flines 12 "$j" | tail -n +5; cat "$T/bin/follow.$j.end")" \
   && "$(tail -1 "$T/bin/follow.calls")" == "follow $j from=$n" && $alive == 0 ]] \
  && echo "PASS watch stopped, then run again: it goes on after the last line it printed (from=$n), no line twice" \
  || { echo "FAIL watch stopped and again ($rc, $rc2, alive $alive): $out | $out2 | $(tr '\n' '|' < "$T/bin/follow.calls")"; fails=$((fails + 1)); }
# its reader gone (| head -1): the line it could not print is not taken; run again, it prints from that line on
j="$(fj 78)"; flines 4 "$j" > "$T/bin/follow.$j"; echo "RESULT $j pass exit=0 4m2s" > "$T/bin/follow.$j.end"
touch "$T/bin/follow.$j.slow"; rm -f "$T/bin/follow.calls"
out="$(LSK_OWNER=w1 C watch "$j" 2>/dev/null | head -1)"; n="$(flines 1 "$j" | wc -c)"; rm -f "$T/bin/follow.$j.slow"
out2="$(LSK_OWNER=w1 C watch "$j" 2>&1)"; rc2=$?
[[ "$out" == "$(flines 1 "$j")" && $rc2 == 0 && "$out2" == "$(flines 4 "$j" | tail -n +2; cat "$T/bin/follow.$j.end")" \
   && "$(tail -1 "$T/bin/follow.calls")" == "follow $j from=$n" ]] \
  && echo "PASS watch whose reader went: the line it could not print is printed by the next watch (from=$n), none twice" \
  || { echo "FAIL watch, reader gone ($rc2): $out | $out2 | $(tr '\n' '|' < "$T/bin/follow.calls")"; fails=$((fails + 1)); }
# no contact (no SERVER reached, every try): watch gives up after LSK_RESUME_MIN (1 here; tries at 0, 30, 60 s)
j="$(fj 79)"; flines 2 "$j" > "$T/bin/follow.$j"; touch "$T/bin/follow.$j.down"; rm -f "$T/bin/follow.calls"; t0=$SECONDS
out="$(LSK_RESUME_MIN=1 LSK_RESUME_NAP=30 LSK_OWNER=w1 C watch "$j" 2>/dev/null)"; rc=$?; secs=$((SECONDS - t0)); rm -f "$T/bin/follow.$j.down"
[[ $rc == 255 && "$(fcalls)" == 3 && $secs -ge 60 && $secs -le 75 \
   && "$out" == "lsk-client: no answer from srv-lsk for 1 min (exit 255); lsk-client.sh watch or wait goes on where it was" ]] \
  && echo "PASS watch with no SERVER reached: gives up after LSK_RESUME_MIN ($secs s, $(fcalls) tries), exit 255, its one line on stdout" \
  || { echo "FAIL watch, no contact (exit $rc, $secs s, $(fcalls) tries): $out"; fails=$((fails + 1)); }
# refusals: another CLIENT's job; this CLIENT's followers all taken (one line, no retry); a bad word; mine with no label
out="$(LSK_OWNER=w1 C watch "$(fj 53)" 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE job $(fj 53) is not yours" ]] && echo "PASS watch on another CLIENT's job: refused in one line, exit 2" \
  || { echo "FAIL watch, not yours (exit $rc): $out"; fails=$((fails + 1)); }
touch "$T/bin/follow.cap"; rm -f "$T/bin/follow.calls"; out="$(LSK_OWNER=w1 C watch "$(fj 71)" 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE follow: this CLIENT has 4 followers already (watch, wait); one ends when its job ends" && "$(fcalls)" == 1 ]] \
  && echo "PASS watch, a fifth follower: refused in one line, exit 2, not sent again" || { echo "FAIL watch, the cap (exit $rc, calls $(fcalls)): $out"; fails=$((fails + 1)); }
: > "$T/bin/ssh.calls"; out="$(LSK_WAIT_NAP=0 LSK_OWNER=w1 C wait "$(fj 50)" 2>&1)"; rc=$?; rm -f "$T/bin/follow.cap"
[[ $rc == 0 && "$out" == "RESULT $(fj 50) pass exit=0 61s"* && "$(grep -c " log $(fj 50) 2$" "$T/bin/ssh.calls")" -ge 1 ]] \
  && echo "PASS wait with this CLIENT's followers all taken: it asks as before (log <id> 2), its RESULT" \
  || { echo "FAIL wait, followers taken (exit $rc): $out"; fails=$((fails + 1)); }
rm -f "$T/bin/follow.calls"; out="$(C watch a b 2>&1)"; rc=$?; out2="$(C watch nonsense 2>&1)"; rc2=$?
out3="$(LSK_OWNER= C watch 2>&1)"; rc3=$?
[[ $rc == 2 && $rc2 == 2 && "$out" == "usage: watch [<job-id>|mine]"* && "$out2" == "usage: watch [<job-id>|mine]"* && $rc3 == 2 \
   && "$out3" == "REFUSE watch mine: this session has no label (set LSK_OWNER=<label>; a Claude Code session has one); watch <job-id>" \
   && ! -e "$T/bin/follow.calls" ]] && echo "PASS watch: bad words and mine without a label refused here, exit 2, nothing sent" \
  || { echo "FAIL watch words ($rc, $rc2, $rc3): $out | $out2 | $out3"; fails=$((fails + 1)); }
# watch mine (the default): every running job of this session's label, then the line that none runs; 1 if one failed
printf '%s\n' "job $(fj 76) phase=build t=1s" "job $(fj 77) phase=build t=2s" "RESULT $(fj 76) pass exit=0 5s" \
  "RESULT $(fj 77) fail exit=1 6s" > "$T/bin/follow.owner"; rm -f "$T/bin/follow.calls"
out="$(LSK_OWNER=w1 C watch 2>&1)"; rc=$?
[[ $rc == 1 && "$out" == "$(cat "$T/bin/follow.owner")"$'\n'"no job of owner=w1 runs here now" && "$(cat "$T/bin/follow.calls")" == "follow owner=w1 idle" \
   && ! -e "$FC/w1.mine" ]] && echo "PASS watch mine: this label's jobs (idle: and its AVDs' idle stops, to a SERVER with keep), then the line that none runs; exit 1 as one failed" \
  || { echo "FAIL watch mine (exit $rc): $out | $(cat "$T/bin/follow.calls")"; fails=$((fails + 1)); }
rm -f "$T/bin/follow.owner"; out="$(LSK_OWNER=w1 C watch mine 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == "no job of owner=w1 runs here now" ]] && echo "PASS watch mine, none runs: that one line, exit 0" \
  || { echo "FAIL watch mine, none (exit $rc): $out"; fails=$((fails + 1)); }
# M-11: an AVD of this label about to idle out: its line printed as it comes, kept nowhere (no job's line, no verdict);
# at the end, before the line that none runs, one still up and its time left, printed too
printf '%s\n' "job $(fj 78) phase=build t=1s" "avd Pixel_8 idle=50m stops-in=10m (avd keep Pixel_8)" \
  "RESULT $(fj 78) pass exit=0 5s" > "$T/bin/follow.owner"
out="$(LSK_OWNER=w1 C watch mine 2>&1)"; rc=$?
printf '%s\n' "avd Pixel_8 runs, stops-in=42m, +1 more (avd keep Pixel_8; state; watch mine again before then)" > "$T/bin/follow.owner"
out2="$(LSK_OWNER=w1 C watch mine 2>&1)"; rc2=$?
printf '%s\n' "avd Small_34 runs (avd keep Small_34; watch mine again before its idle stop)" > "$T/bin/follow.owner"
out3="$(LSK_OWNER=w1 C watch mine 2>&1)"; rc3=$?; rm -f "$T/bin/follow.owner"
[[ $rc == 0 && "$out" == "job $(fj 78) phase=build t=1s"$'\n'"avd Pixel_8 idle=50m stops-in=10m (avd keep Pixel_8)"$'\n'"RESULT $(fj 78) pass exit=0 5s"$'\n'"no job of owner=w1 runs here now" \
   && $rc2 == 0 && "$out2" == "avd Pixel_8 runs, stops-in=42m, +1 more (avd keep Pixel_8; state; watch mine again before then)"$'\n'"no job of owner=w1 runs here now" \
   && $rc3 == 0 && "$out3" == "avd Small_34 runs (avd keep Small_34; watch mine again before its idle stop)"$'\n'"no job of owner=w1 runs here now" ]] \
  && echo "PASS watch mine: an AVD's idle stop to come is printed as it comes; at its end, the AVDs still up in one line (two: +1 more; no limit known: no stops-in); exit as its jobs say (none: 0)" \
  || { echo "FAIL watch mine, an AVD's idle stop ($rc, $rc2, $rc3): $out | $out2 | $out3"; fails=$((fails + 1)); }
# a SERVER rolled back to before M-11 under a kept announcement that lists keep: it refuses idle (its usage); the
# CLIENT asks again (one ping), and the SERVER no longer announcing keep, follows once more without idle: the old
# answer, exit as its jobs say. One that still announces keep: the refusal, no second follow
kc="$T/home/.cache/lsk/srv-lsk.protocol"; cp "$T/bin/pong" "$T/pong.keep"
echo "protocol=$(pk SERVER_PROTOCOL) accepts=$(pk SERVER_ACCEPTS_MIN) features=$(pk SERVER_FEATURES)" > "$kc"
sed 's/,keep//' "$T/pong.keep" > "$T/bin/pong"; touch "$T/bin/follow.noidle"; rm -f "$T/bin/follow.calls"; : > "$T/bin/ssh.calls"
printf '%s\n' "job $(fj 80) phase=build t=1s" "RESULT $(fj 80) pass exit=0 5s" > "$T/bin/follow.owner"
out="$(LSK_OWNER=w1 C watch mine 2>&1)"; rc=$?
calls="$(cat "$T/bin/follow.calls")"; pings="$(grep -c ' ping$' "$T/bin/ssh.calls")"; kept="$(cat "$kc")"
echo "protocol=$(pk SERVER_PROTOCOL) accepts=$(pk SERVER_ACCEPTS_MIN) features=$(pk SERVER_FEATURES)" > "$kc"
cp "$T/pong.keep" "$T/bin/pong"; rm -f "$T/bin/follow.calls"; : > "$T/bin/ssh.calls"
out2="$(LSK_OWNER=w1 C watch mine 2>&1)"; rc2=$?
calls2="$(cat "$T/bin/follow.calls")"; pings2="$(grep -c ' ping$' "$T/bin/ssh.calls")"
rm -f "$T/bin/follow.noidle" "$T/bin/follow.owner"
usage="REFUSE usage: follow <job-id> [from=<byte>] [fid=<id>] | follow owner=<label> [from=<job-id>:<byte>]... [fid=<id>]"
[[ $rc == 0 && "$out" == "job $(fj 80) phase=build t=1s"$'\n'"RESULT $(fj 80) pass exit=0 5s"$'\n'"no job of owner=w1 runs here now" \
   && "$calls" == "follow owner=w1 idle"$'\n'"follow owner=w1" && $pings == 1 && "$kept" != *keep* \
   && $rc2 == 2 && "$out2" == "$usage" && "$calls2" == "follow owner=w1 idle" && $pings2 == 1 ]] \
  && echo "PASS watch mine, a SERVER rolled back under a kept announcement with keep: idle refused, asked again once, followed once more without it (the old answer); still announcing keep: the refusal, no second follow" \
  || { echo "FAIL watch mine, the retry without idle ($rc, $rc2, pings $pings/$pings2): $out | $calls | $kept | $out2 | $calls2"; fails=$((fails + 1)); }
# a SERVER that does not announce keep (kept announcement): watch mine sends no idle, as before M-11
kc="$T/home/.cache/lsk/srv-lsk.protocol"; sed 's/,keep//' "$kc" > "$kc.tmp" && mv "$kc.tmp" "$kc"; rm -f "$T/bin/follow.calls"
out="$(LSK_OWNER=w1 C watch mine 2>&1)"; rc=$?; rm -f "$kc"
[[ $rc == 0 && "$out" == "no job of owner=w1 runs here now" && "$(cat "$T/bin/follow.calls")" == "follow owner=w1" ]] \
  && echo "PASS watch mine to a SERVER without keep: follow owner=<label> alone, as before" \
  || { echo "FAIL watch mine, a SERVER without keep (exit $rc): $out | $(cat "$T/bin/follow.calls" 2>&1)"; fails=$((fails + 1)); }
# wait on follow: a job that ended answers at once; its RESULT, the results pulled; nothing polled
j="$(fj 73)"; flines 12 "$j" > "$T/bin/follow.$j"; echo "RESULT $j pass exit=0 4m2s" > "$T/bin/follow.$j.end"
: > "$T/bin/ssh.calls"; rm -f "$T/bin/follow.calls"; t0=$SECONDS
out="$(LSK_WAIT_NAP=0 LSK_OWNER=w1 C wait "$j" pull="$T/pulled73" 2>&1)"; rc=$?; secs=$((SECONDS - t0))
[[ $rc == 0 && "$out" == "RESULT $j pass exit=0 4m2s"$'\n'"LOCAL results: $T/pulled73/" && "$(cat "$T/bin/follow.calls")" == "follow $j" \
   && "$(grep -cE ' (log|state|jobs)( |$)' "$T/bin/ssh.calls")" == 0 && $secs -le 3 ]] \
  && echo "PASS wait on a SERVER that announces follow: one follow, its RESULT at once ($secs s), pulled; nothing polled" \
  || { echo "FAIL wait on follow (exit $rc, $secs s): $out | $(tr '\n' '|' < "$T/bin/ssh.calls")"; fails=$((fails + 1)); }
out="$(LSK_OWNER=w1 C wait "$(fj 53)" 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE job $(fj 53) is not yours" ]] && echo "PASS wait on another CLIENT's job (follow): refused in one line, exit 2" \
  || { echo "FAIL wait, not yours (exit $rc): $out"; fails=$((fails + 1)); }
# a stall: the wait returns at it, as at a quiet job (exit 10); the next wait goes on after it, to max
j="$(fj 74)"; printf '%s\n' "job $j phase=build t=2s tasks=0/~2000 eta~4m0s" "job $j stalled quiet=10m0s phase=build last=> Task :app:compileDebugKotlin" \
  > "$T/bin/follow.$j"; touch "$T/bin/follow.$j.hang"; rm -f "$T/bin/follow.calls"
out="$(LSK_OWNER=w1 C wait "$j" 2>&1)"; rc=$?; n="$(wc -c < "$T/bin/follow.$j")"
[[ $rc == 10 && "$out" == "job $j stalled quiet=10m0s phase=build last=> Task :app:compileDebugKotlin"$'\n'"quiet: $j still runs on srv-lsk, but nothing of it moved for a while (its line above); lsk-client.sh wait $j waits on past this quiet, cancel $j stops it" ]] \
  && echo "PASS wait on follow at a stall: the stall line, the quiet: line, exit 10" || { echo "FAIL wait, stall (exit $rc): $out"; fails=$((fails + 1)); }
t0=$SECONDS; out="$(LSK_OWNER=w1 C wait "$j" max=0 2>&1)"; rc=$?; secs=$((SECONDS - t0)); rm -f "$T/bin/follow.$j.hang"
[[ $rc == 10 && "$out" == "still running: $j on srv-lsk after 0 min (lsk-client.sh wait $j waits on)" && "$(tail -1 "$T/bin/follow.calls")" == "follow $j from=$n" && $secs -le 8 ]] \
  && echo "PASS the next wait goes on after that stall (from=$n): the same stall is not told again; max=0 ends it ($secs s)" \
  || { echo "FAIL wait past a stall (exit $rc, $secs s): $out | $(tr '\n' '|' < "$T/bin/follow.calls")"; fails=$((fails + 1)); }
# cut, then each resume refused (this CLIENT's followers taken): wait asks as before at once, in what is left of max;
# no line says the connection was lost but the one cut
j="$(fj 50)"; flines 3 "$j" > "$T/bin/follow.$j"; n="$(head -1 "$T/bin/follow.$j" | wc -c)"; echo $((n + 9)) > "$T/bin/follow.$j.cutat"
touch "$T/bin/follow.$j.capafter"; : > "$T/bin/ssh.calls"; rm -f "$T/bin/follow.calls" "$T/bin/follow.fids"; t0=$SECONDS
out="$(LSK_WAIT_NAP=0 LSK_RESUME_NAP=1 LSK_OWNER=w1 C wait "$j" max=1 2>"$T/wait.err")"; rc=$?; secs=$((SECONDS - t0))
rm -f "$T/bin/follow.$j" "$T/bin/follow.$j.capafter"
[[ $rc == 0 && "$out" == "RESULT $j pass exit=0 61s"* && "$(fcalls)" == 2 && $secs -le 8 && "$(grep -c " log $j 2$" "$T/bin/ssh.calls")" -ge 1 \
   && "$(grep -c 'connection lost' "$T/wait.err")" == 1 && "$(sort -u "$T/bin/follow.fids" | wc -l)" == 1 \
   && "$(head -1 "$T/bin/follow.fids")" =~ ^[0-9a-f]{16}$ ]] \
  && echo "PASS wait, cut and its resume refused (followers taken): asks as before at once ($secs s), one connection-lost line; the resume sent the cut follower's fid=" \
  || { echo "FAIL wait, resume refused (exit $rc, $secs s, $(fcalls) follows): $out | $(tr '\n' '|' < "$T/wait.err")"; fails=$((fails + 1)); }
# no SERVER reached before ssh's connect timeout, max=0: no answer (exit 255), never "still running"
j="$(fj 85)"; flines 2 "$j" > "$T/bin/follow.$j"; touch "$T/bin/follow.$j.slowconnect"; t0=$SECONDS
out="$(LSK_OWNER=w1 C wait "$j" max=0 2>&1)"; rc=$?; secs=$((SECONDS - t0)); rm -f "$T/bin/follow.$j.slowconnect"
[[ $rc == 255 && "$out" != *"still running"* && $secs -ge 7 && $secs -le 14 \
   && "$(tail -1 <<<"$out")" == "lsk-client: no whole answer from srv-lsk by the time max= gave (exit 255); lsk-client.sh wait goes on where it was" ]] \
  && echo "PASS wait max=0 with no SERVER reached in 5 s: waits for ssh ($secs s), then no answer, exit 255; never still running" \
  || { echo "FAIL wait max=0, no SERVER (exit $rc, $secs s): $out"; fails=$((fails + 1)); }
# a SERVER that sends no FOLLOWING (from before it): its change lines are its answer; at max=0, still running (10)
j="$(fj 84)"; flines 2 "$j" > "$T/bin/follow.$j"; touch "$T/bin/follow.$j.nofollowing" "$T/bin/follow.$j.hang"; t0=$SECONDS
out="$(LSK_OWNER=w1 C wait "$j" max=0 2>&1)"; rc=$?; secs=$((SECONDS - t0))
[[ -s "$T/bin/follow.$j.pid" ]] && kill "$(cat "$T/bin/follow.$j.pid")" 2>/dev/null; rm -f "$T/bin/follow.$j"*
[[ $rc == 10 && "$out" == "still running: $j on srv-lsk after 0 min"* && $secs -le 9 ]] \
  && echo "PASS wait max=0 on a SERVER that sends no FOLLOWING: its lines count as its answer, still running (exit 10, $secs s)" \
  || { echo "FAIL wait, no FOLLOWING (exit $rc, $secs s): $out"; fails=$((fails + 1)); }
# wait <id> <id>: each one's answer as it ends (the quicker first), on follow; at most 4; pull= with one only
a="$(fj 86)"; b="$(fj 87)"; flines 4 "$a" > "$T/bin/follow.$a"; touch "$T/bin/follow.$a.slow"; echo "RESULT $a pass exit=0 4m2s" > "$T/bin/follow.$a.end"
flines 2 "$b" > "$T/bin/follow.$b"; echo "RESULT $b fail exit=1 1m2s" > "$T/bin/follow.$b.end"; rm -f "$T/bin/follow.calls"
out="$(LSK_OWNER=w1 C wait "$a" "$b" 2>&1)"; rc=$?; rm -f "$T/bin/follow.$a.slow"
out2="$(C wait "$a" "$b" "$(fj 88)" "$(fj 89)" "$(fj 90)" 2>&1)"; rc2=$?; out3="$(C wait "$a" "$b" pull="$T/p2" 2>&1)"; rc3=$?
[[ $rc == 1 && "$(head -1 <<<"$out")" == "RESULT $b fail exit=1 1m2s" && "$(tail -1 <<<"$out")" == "RESULT $a pass exit=0 4m2s" \
   && "$(grep -c '^RESULT ' <<<"$out")" == 2 && "$(fcalls)" == 2 \
   && $rc2 == 2 && "$out2" == "usage: wait takes at most 4 ids at once (this CLIENT's followers on the SERVER)" \
   && $rc3 == 2 && "$out3" == "usage: pull=<dir> takes one id (several: each pulls where its --detach said)" ]] \
  && echo "PASS wait <id> <id>: each RESULT as its job ends, the quicker first, on follow; one failed: exit 1; 5 ids or pull= with two: refused" \
  || { echo "FAIL wait, several ids (exit $rc, $rc2, $rc3): $out | $out2 | $out3"; fails=$((fails + 1)); }
# a SERVER rolled back under the announcement this CLIENT kept: follow refused as unknown; wait asks as before
: > "$T/bin/ssh.calls"; out="$(LSK_WAIT_NAP=0 LSK_OWNER=w1 C wait "$(fj 60)" 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == "RESULT $(fj 60) pass exit=0 61s" && "$(grep -c " log $(fj 60) 2$" "$T/bin/ssh.calls")" -ge 1 ]] \
  && echo "PASS wait, a SERVER rolled back to one without follow: its refusal, then the polls; the RESULT" \
  || { echo "FAIL wait after a rollback (exit $rc): $out"; fails=$((fails + 1)); }
echo "PONG srv 2026-12-19T10:00:00+0100 peer=a$ANN" > "$T/bin/pong"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol"

# no ACK within LSK_DETACH_WAIT seconds (an AVD boots, a queue): --detach leaves with the stream id; wait reads the ACK
: > "$T/bin/rsync.calls"; t0=$SECONDS
out="$(LSK_DETACH_WAIT=2 C --detach build "$T/wt" s-late-ack 2>/dev/null)"; rc=$?; secs=$((SECONDS - t0))
rec="$T/home/.cache/lsk/detached/srv-lsk"
left=1; for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$T/bin/ssh .*s-late-ack" >/dev/null || { left=0; break; }; sleep 0.2; done
[[ $rc == 0 && "$out" == "detached: stream 20261212-101010-r7070aa (no job id yet: an AVD boots or the job waits its turn); then: lsk-client.sh wait 20261212-101010-r7070aa" \
   && $secs -le 6 && $left == 0 && "$(cat "$rec/20261212-101010-r7070aa" 2>&1)" == "$T/wt/.lsk/out" ]] \
  && echo "PASS --detach with no ACK in LSK_DETACH_WAIT s: leaves with the stream id ($secs s), its ssh closed, the pull noted" \
  || { echo "FAIL --detach, late ACK (exit $rc, $secs s, ssh left: $left): $out / $(cat "$rec/20261212-101010-r7070aa" 2>&1)"; fails=$((fails + 1)); }
: > "$T/bin/ssh.calls"; t0=$SECONDS
out="$(LSK_WAIT_NAP=0 C wait 20261212-101010-r7070aa 2>&1)"; rc=$?; secs=$((SECONDS - t0))
[[ $rc == 0 && "$out" == $'RESULT 20261210-101010-gradle-70 pass exit=0 61s\nLOCAL results: '"$T/wt/.lsk/out/20261210-101010-gradle-70/" \
   && -f "$T/wt/.lsk/out/20261210-101010-gradle-70/from-dir" && ! -e "$rec/20261212-101010-r7070aa" && ! -e "$rec/20261210-101010-gradle-70" \
   && "$(grep -c 'events 20261212-101010-r7070aa from=0$' "$T/bin/ssh.calls")" == 1 && $secs -le 8 ]] \
  && echo "PASS wait <stream-id>: the ACK from events (its stream left), then as wait <job-id>: RESULT, results pulled ($secs s)" \
  || { echo "FAIL wait <stream-id> (exit $rc, $secs s): $out"; fails=$((fails + 1)); }
out="$(C wait 20261212-101010-r7171aa 2>&1)"; rc=$?
t0=$SECONDS; out2="$(C wait 20261212-101010-r7272aa max=0 2>&1)"; rc2=$?; secs=$((SECONDS - t0))
[[ $rc == 2 && "$out" == "REFUSE no stream 20261212-101010-r7171aa"* && $rc2 == 10 && $secs -le 6 \
   && "$out2" == "still running: stream 20261212-101010-r7272aa on srv-lsk, no job id yet after 0 min (lsk-client.sh wait 20261212-101010-r7272aa waits on)" ]] \
  && echo "PASS wait <stream-id>: a stream gone is refused (2); no ACK at max is exit 10 naming the stream" \
  || { echo "FAIL wait <stream-id> refused / max ($rc, $rc2, $secs s): $out | $out2"; fails=$((fails + 1)); }

# ---- L-30: a closed output ends the client at once: no resume, no wait, no pull, nothing cancelled -----------------
CE=(env HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9
    LSK_SSH_KEY="$T/home/.ssh/none" LSK_RESUME_NAP=0 LSK_RESUME_MIN=1)
closed() {   # <how> <words...>: lsk-client.sh <words> | head -1, SIGPIPE as it comes (default) or ignored (ignored)
  : > "$T/bin/ssh.calls"; : > "$T/bin/rsync.calls"; local t0=$SECONDS
  if [[ "$1" == ignored ]]; then
    out="$( (trap '' PIPE; { timeout 40 "${CE[@]}" bash "$CLI" "${@:2}" 2>"$T/closed.err"; echo $? > "$T/closed.rc"; } | head -1) )"
  else
    out="$( { timeout 40 "${CE[@]}" bash "$CLI" "${@:2}" 2>"$T/closed.err"; echo $? > "$T/closed.rc"; } | head -1)"
  fi
  secs=$((SECONDS - t0)); rc="$(cat "$T/closed.rc")"
}
for how in default ignored; do
  closed "$how" gradle proj s-long
  if [[ "$out" == "ACK 20261210-101010-gradle-42 started" && $rc != 124 && $rc != 0 && $secs -le 10 \
        && "$(wc -l < "$T/bin/ssh.calls")" == 1 ]] && ! grep -qE 'resuming|cancel' "$T/closed.err"
  then echo "PASS | head -1 (SIGPIPE $how): ends at once (exit $rc, $secs s), one request sent, no resume, nothing cancelled"
  else echo "FAIL | head -1 (SIGPIPE $how): exit $rc in $secs s, $(wc -l < "$T/bin/ssh.calls") requests: $(tail -3 "$T/closed.err" | tr '\n' '|')"; fails=$((fails + 1)); fi
  [[ $how == ignored ]] || { grep -q 'goes on on srv-lsk (lsk-client.sh log 20261210-101010-gradle-42)' "$T/closed.err" \
    && echo "PASS a closed output: one note names the job that goes on on the SERVER" \
    || { echo "FAIL closed output note: $(cat "$T/closed.err")"; fails=$((fails + 1)); }; }
  closed "$how" build "$T/wt" s-long
  if [[ $rc != 124 && $rc != 0 && $secs -le 10 && "$(grep -cv ' ping$' "$T/bin/ssh.calls")" == 1 && "$(wc -l < "$T/bin/rsync.calls")" == 1 ]] \
     && ! grep -qE 'resuming|waiting for|pulled' "$T/closed.err"
  then echo "PASS build ... | head -1 (SIGPIPE $how): ends at once (exit $rc), no wait for the job, no pull"
  else echo "FAIL build | head -1 (SIGPIPE $how): exit $rc in $secs s, ssh: $(tr '\n' '|' < "$T/bin/ssh.calls"), rsync: $(wc -l < "$T/bin/rsync.calls"): $(tail -3 "$T/closed.err" | tr '\n' '|')"; fails=$((fails + 1)); fi
done

# a short failing answer read whole before head went away: the verdict is not lost to awk's SIGPIPE (exit 0)
for how in default ignored; do
  for v in "gradle p s-fail" "test p s-fail" "device fakeavd instrument com.example.test/androidx.test.runner.AndroidJUnitRunner s-fail"; do
    closed "$how" $v
    [[ "$out" == "ACK "* && $rc != 0 && $rc != 124 ]] && echo "PASS ${v%% *} with a failing answer | head -1 (SIGPIPE $how): exit $rc, not 0" \
      || { echo "FAIL ${v%% *} failing | head -1 (SIGPIPE $how): exit $rc: $out"; fails=$((fails + 1)); }
  done
done
# Ctrl-C (SIGINT to the whole process group, as a terminal sends it) while an answer streams: no Python traceback
intr() {   # <file> <regex> <words...>: lsk-client.sh <words> in a session of its own (TMPDIR $T/tmpd), SIGINT as a
           # terminal gives it, interrupted once <regex> is in <file> or ssh.calls; sets out (stdout and stderr), rc, secs
  local pid t0=$SECONDS i
  rm -rf "$T/tmpd"; mkdir -p "$T/tmpd"; : > "$T/bin/ssh.calls"
  setsid env --default-signal=INT TMPDIR="$T/tmpd" "${CE[@]}" bash "$CLI" "${@:3}" > "$1" 2>&1 & pid=$!
  for ((i = 0; i < 50; i++)); do grep -qE "$2" "$1" "$T/bin/ssh.calls" 2>/dev/null && break; sleep 0.2; done
  sleep 0.5; kill -INT -- -"$pid" 2>/dev/null; wait "$pid"; rc=$?; secs=$((SECONDS - t0)); out="$(cat "$1")"
}
if env --default-signal=INT true 2>/dev/null && command -v setsid >/dev/null; then
  intr "$T/intr.out" '^ACK ' gradle p s-slow-detach
  [[ "$out" == *"ACK 20261210-101010-gradle-50 "* && "$out" != *Traceback* && "$out" != *KeyboardInterrupt* && $secs -le 15 ]] \
    && echo "PASS Ctrl-C while an answer streams: ends (exit $rc, $secs s), no Python traceback" \
    || { echo "FAIL Ctrl-C while streaming (exit $rc, $secs s): $out"; fails=$((fails + 1)); }
  # Ctrl-C during --detach before the ACK: its background ssh and its temp files go too
  intr "$T/intr.out" 's-late-ack' --detach gradle p s-late-ack
  left=1; for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$T/bin/ssh .*s-late-ack" >/dev/null || { left=0; break; }; sleep 0.2; done
  [[ $rc == 130 && $left == 0 && -z "$(ls -A "$T/tmpd")" \
     && "$out" == *"interrupted before the ACK: the command may or may not have reached srv-lsk; lsk-client.sh jobs shows what runs there (its answer: lsk-client.sh events 20261212-101010-r7070aa from=0)"* ]] \
    && echo "PASS Ctrl-C during --detach before the ACK: exit 130, its ssh ended, no temp file left, the stream named" \
    || { echo "FAIL Ctrl-C during --detach (exit $rc, ssh left: $left, temp: $(ls -A "$T/tmpd" | tr '\n' ' ')): $out"; fails=$((fails + 1)); }
  # Ctrl-C during wait <id> <id>: each wait's reader and ssh end (no follower left on the SERVER), no temp file left
  echo "PONG srv 2026-12-19T10:00:00+0100 peer=a protocol=$(pk SERVER_PROTOCOL) accepts=$(pk SERVER_ACCEPTS_MIN) features=$(pk SERVER_FEATURES)" > "$T/bin/pong"
  rm -f "$T/home/.cache/lsk/srv-lsk.protocol"; a="$(fj 93)"; b="$(fj 94)"; rm -f "$T/bin/follow.calls"
  for j in "$a" "$b"; do flines 1 "$j" > "$T/bin/follow.$j"; touch "$T/bin/follow.$j.hang"; rm -f "$T/bin/follow.$j.pid"; done
  rm -rf "$T/tmpd"; mkdir -p "$T/tmpd"; t0=$SECONDS     # as intr, once both followers are there
  setsid env --default-signal=INT TMPDIR="$T/tmpd" "${CE[@]}" bash "$CLI" wait "$a" "$b" > "$T/intr.out" 2>&1 & pid=$!
  for ((i = 0; i < 50; i++)); do [[ -s "$T/bin/follow.$a.pid" && -s "$T/bin/follow.$b.pid" ]] && break; sleep 0.2; done
  sleep 0.3; kill -INT -- -"$pid" 2>/dev/null; wait "$pid"; rc=$?; secs=$((SECONDS - t0)); out="$(cat "$T/intr.out")"
  left=0; for j in "$a" "$b"; do [[ -s "$T/bin/follow.$j.pid" ]] && kill -0 "$(cat "$T/bin/follow.$j.pid")" 2>/dev/null && left=1; done
  pgrep -f "lsk-client.sh wait $a" >/dev/null && left=1
  [[ $rc == 130 && $left == 0 && -z "$(ls -A "$T/tmpd")" && "$(fcalls)" == 2 && -e "$T/bin/follow.$a.pid" && -e "$T/bin/follow.$b.pid" \
     && "$out" != *Traceback* && $secs -le 15 ]] \
    && echo "PASS Ctrl-C during wait <id> <id>: exit 130, both followers' ssh ended, no wait or temp file left" \
    || { echo "FAIL Ctrl-C during wait <id> <id> (exit $rc, left: $left, calls: $(fcalls), temp: $(ls -A "$T/tmpd" | tr '\n' ' ')): $out"; fails=$((fails + 1)); }
  for j in "$a" "$b"; do [[ -s "$T/bin/follow.$j.pid" ]] && kill "$(cat "$T/bin/follow.$j.pid")" 2>/dev/null; rm -f "$T/bin/follow.$j"*; done
  echo "PONG srv 2026-12-19T10:00:00+0100 peer=a$ANN" > "$T/bin/pong"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol"
else echo "SKIP Ctrl-C checks: no env --default-signal or setsid here"; fi
# wait <id> <id>, one of them detached with its results to pull, and that pull fails (rsync: exit 3): each RESULT, what
# rsync said, exit 3; never a wait for good
echo "PONG srv 2026-12-19T10:00:00+0100 peer=a protocol=$(pk SERVER_PROTOCOL) accepts=$(pk SERVER_ACCEPTS_MIN) features=$(pk SERVER_FEATURES)" > "$T/bin/pong"
rm -f "$T/home/.cache/lsk/srv-lsk.protocol"; a="$(fj 95)"; b="$(fj 96)"
for j in "$a" "$b"; do flines 2 "$j" > "$T/bin/follow.$j"; echo "RESULT $j pass exit=0 1m2s" > "$T/bin/follow.$j.end"; done
mkdir -p "$T/home/.cache/lsk/detached/srv-lsk"; echo "$T/pulled95" > "$T/home/.cache/lsk/detached/srv-lsk/$a"; t0=$SECONDS
out="$(timeout 60 "${CE[@]}" bash "$CLI" wait "$a" "$b" 2>&1)"; rc=$?; secs=$((SECONDS - t0))
rm -f "$T/bin/follow.$a"* "$T/bin/follow.$b"* "$T/home/.cache/lsk/detached/srv-lsk/$a"
[[ $rc == 3 && "$(grep -c "^RESULT $a pass exit=0 1m2s$" <<<"$out")" == 1 && "$(grep -c "^RESULT $b pass exit=0 1m2s$" <<<"$out")" == 1 \
   && "$out" == *"rsync: connection unexpectedly closed"* && $secs -le 20 ]] \
  && echo "PASS wait <id> <id>, one pull failing: both RESULT lines, what rsync said, exit 3 ($secs s), no wait for good" \
  || { echo "FAIL wait <id> <id>, a pull failing (exit $rc, $secs s): $out"; fails=$((fails + 1)); }
# wait <id> <id> whose temporary folder turns unwritable meanwhile: each answer whole, each wait's own exit (0), the
# folder gone; and one with no temporary folder at all: says so, exit 3, nothing waited for
a="$(fj 97)"; b="$(fj 98)"; rm -rf "$T/wmtmp"; mkdir -p "$T/wmtmp"; : > "$T/bin/ssh.calls"
for j in "$a" "$b"; do flines 4 "$j" > "$T/bin/follow.$j"; touch "$T/bin/follow.$j.slow"; echo "RESULT $j pass exit=0 1m2s" > "$T/bin/follow.$j.end"; done
( for _ in $(seq 1 40); do d="$(ls -d "$T/wmtmp"/tmp.* 2>/dev/null | head -1)"; [[ -n "$d" ]] && { sleep 0.5; chmod a-w "$d"; break; }; sleep 0.1; done ) &
cw=$!; t0=$SECONDS
out="$(timeout 60 env TMPDIR="$T/wmtmp" "${CE[@]}" bash "$CLI" wait "$a" "$b" 2>&1)"; rc=$?; secs=$((SECONDS - t0)); wait "$cw"
[[ $rc == 0 && "$(grep -c "^RESULT $a pass exit=0 1m2s$" <<<"$out")" == 1 && "$(grep -c "^RESULT $b pass exit=0 1m2s$" <<<"$out")" == 1 \
   && $(wc -l <<<"$out") == 2 && -z "$(ls -A "$T/wmtmp")" && $secs -le 20 ]] \
  && echo "PASS wait <id> <id>, its temporary folder unwritable meanwhile: both RESULT lines and nothing else, exit 0, the folder gone ($secs s)" \
  || { echo "FAIL wait <id> <id>, temporary folder unwritable (exit $rc, $secs s, left: $(ls -A "$T/wmtmp" | tr '\n' ' ')): $out"; fails=$((fails + 1)); }
chmod -R u+w "$T/wmtmp" 2>/dev/null; rm -rf "$T/wmtmp"; : > "$T/bin/ssh.calls"
out="$(timeout 60 env TMPDIR="$T/wmtmp-none" "${CE[@]}" bash "$CLI" wait "$a" "$b" 2>&1)"; rc=$?
rm -f "$T/bin/follow.$a"* "$T/bin/follow.$b"*
[[ $rc == 3 && "$out" == *"lsk-client: no temporary folder for the waits (mktemp -d in $T/wmtmp-none failed): nothing was waited for (exit 3)"* \
   ]] && ! grep -q " follow " "$T/bin/ssh.calls" \
  && echo "PASS wait <id> <id> with no temporary folder: says so, exit 3, nothing waited for" \
  || { echo "FAIL wait <id> <id>, no temporary folder (exit $rc): $out"; fails=$((fails + 1)); }
# wait <id> <id>: one wait killed (SIGKILL, 137), the other one later with no SERVER reached (255): the kill stands
a="$(fj 99)"; b="$(fj 100)"
for j in "$a" "$b"; do flines 2 "$j" > "$T/bin/follow.$j"; touch "$T/bin/follow.$j.slowconnect"; done
t0=$SECONDS; killed=""
"${CE[@]}" bash "$CLI" wait "$a" "$b" max=0 > "$T/wmkill.out" 2>&1 & cpid=$!
for _ in $(seq 1 40); do       # both waits started (two subshells of the client): the first one's killed
  subs="$(ps --ppid "$cpid" -o pid=,comm= 2>/dev/null | awk '$2 == "bash" { print $1 }' | sort -n)"
  [[ "$(wc -w <<<"$subs")" -ge 2 ]] && { sleep 1; kill -KILL "$(head -1 <<<"$subs")" 2>/dev/null && killed=1; break; }
  sleep 0.1
done
wait "$cpid"; rc=$?; secs=$((SECONDS - t0)); out="$(cat "$T/wmkill.out")"
rm -f "$T/bin/follow.$a"* "$T/bin/follow.$b"*
[[ -n "$killed" && $rc == 137 && $secs -le 20 ]] \
  && echo "PASS wait <id> <id>, one wait killed and the other then with no SERVER (255): exit 137, the kill not hidden ($secs s)" \
  || { echo "FAIL wait <id> <id>, one killed, one 255 (killed: ${killed:-no}, exit $rc, $secs s): $out"; fails=$((fails + 1)); }
echo "PONG srv 2026-12-19T10:00:00+0100 peer=a$ANN" > "$T/bin/pong"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol"
# words are checked byte by byte: a UTF-8 locale whose [A-Za-z] takes é does not let it through
if locale -a 2>/dev/null | grep -qix 'en_US.utf8'; then
  : > "$T/bin/ssh.calls"; out="$(LC_ALL=en_US.utf8 C device fakeavd text 'café' 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == "bad word: café ("* && ! -s "$T/bin/ssh.calls" ]] && echo "PASS a non-ASCII letter is refused in a UTF-8 locale too; nothing sent" \
    || { echo "FAIL non-ASCII word under en_US.utf8 (exit $rc): $out"; fails=$((fails + 1)); }
else echo "SKIP a non-ASCII word: no en_US.utf8 locale here"; fi
# wait max=08 is eight minutes, not an octal error; more than 4 digits, or anything else, is refused
out="$(LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-50 max=08 2>&1)"; rc=$?
out2="$(C wait 20261210-101010-gradle-50 max=0x10 2>&1)"; rc2=$?; out3="$(C wait 20261210-101010-gradle-50 max=12345 2>&1)"; rc3=$?
[[ $rc == 0 && "$out" == "RESULT 20261210-101010-gradle-50 pass exit=0 61s" && $rc2 == 2 && "$out2" == "bad word: max=0x10"* && $rc3 == 2 ]] \
  && echo "PASS wait max=08 waits (decimal); max=0x10 and max=12345 refused" \
  || { echo "FAIL wait max=08 ($rc, $rc2, $rc3): $out | $out2 | $out3"; fails=$((fails + 1)); }

# ---- ROADMAP Step 2d: the version handshake. PROTOCOL holds both sides' numbers; the SERVER announces its own at the
# end of ping's answer (pong; none: a SERVER from before the handshake). Each pairing: this CLIENT with a SERVER of this
# PROTOCOL, with the released one (old.server: it takes v=<n> for a job it does not know), a mismatch either way, and a
# rollback under a kept announcement -----------------------------------------------------------------------------------
ANN=" protocol=$(pk SERVER_PROTOCOL) accepts=$(pk SERVER_ACCEPTS_MIN) features=$(pk SERVER_FEATURES)"   # follow too, from here on
echo "PONG srv 2026-12-19T10:00:00+0100 peer=a$ANN" > "$T/bin/pong"
HC="$T/home/.cache/lsk/srv-lsk.protocol"; V="v=$(pk CLIENT_PROTOCOL)"; cp "$T/bin/pong" "$T/pong.new"
cp "$T/bin/srv.at" "$T/srv.at.keep" 2>/dev/null
# (full.calls: every word each ssh got; ssh.calls only the last five)
hs() { rm -f "$HC" "$T/bin/old.server" "$T/home/.cache/lsk/srv-lsk.nostate"; : > "$T/bin/full.calls"; }
calls() { tr '\n' '|' < "$T/bin/full.calls"; }
nth() { sed -n "${1}p" "$T/bin/full.calls"; }
ncalls() { wc -l < "$T/bin/full.calls" | tr -d ' '; }
hok() { echo "PASS $1"; }
hbad() { echo "FAIL $1"; fails=$((fails + 1)); }
# a SERVER of this PROTOCOL: one ping, its announcement kept; a command leads with v=<n>; ping, help, update, events never
hs; out="$(C s-pass 2>&1)"; rc=$?
[[ $rc == 0 && "$(ncalls)" == 2 && "$(nth 1)" == *" ping" && "$(nth 2)" == *" $V stream s-pass" && "$(cat "$HC")" == "${ANN# }" ]] \
  && hok "a SERVER that announces v: one ping, its announcement kept 10 min; the command leads with $V" \
  || hbad "new with new (exit $rc): $(calls) / $(cat "$HC" 2>&1) / $out"
: > "$T/bin/full.calls"; C s-pass >/dev/null 2>&1; C status >/dev/null 2>&1; C ping >/dev/null 2>&1; C help >/dev/null 2>&1
LSK_RESUME_NAP=0 C s-drop >/dev/null 2>&1
[[ "$(nth 1)" == *" $V stream s-pass" && "$(nth 2)" == *" $V status" && "$(nth 3)" == *" ping" && "$(nth 4)" == *" help" ]] \
  && grep -q " events 20261212-101010-rabc123 from=" "$T/bin/full.calls" && ! grep -qE "$V (ping|help|events)" "$T/bin/full.calls" \
  && hok "kept: no ping before each request; a query takes $V too; ping, help and a resume (events) never" \
  || hbad "kept announcement: $(calls)"
: > "$T/bin/full.calls"; out="$(C gradle p queue=no s-pass 2>&1)"; rc=$?
[[ $rc == 0 && "$(nth 1)" == *" $V stream gradle p queue=no s-pass" ]] && hok "a word of a feature the SERVER announces (queue=no) is sent" \
  || hbad "queue=no to a new SERVER (exit $rc): $(calls)"
# the released SERVER (it announces nothing): no v=<n>, and a word it does not know is refused here, never sent
mv "$T/bin/pong" "$T/bin/pong.off"; hs; out="$(C s-pass 2>&1)"; rc=$?
[[ $rc == 0 && "$(nth 2)" == *" stream s-pass" && "$(calls)" != *"v="* && "$(cat "$HC")" == none ]] \
  && hok "a SERVER from before the handshake: no protocol word sent; kept as none" || hbad "new with released (exit $rc): $(calls) / $out"
: > "$T/bin/full.calls"
out1="$(C gradle p queue=no s-pass 2>&1)"; rc1=$?; out2="$(C device fakeavd instrument a.b/r root s-dev-pass 2>&1)"; rc2=$?
out3="$(C avd start fakeavd setup=wifi 2>&1)"; rc3=$?; out4="$(C device fakeavd dismiss-dialogs 2>&1)"; rc4=$?
out5="$(C state 20261210-101010-gradle-42 2>&1)"; rc5=$?; out6="$(C errors client 2>&1)"; rc6=$?
out7="$(C avd keep fakeavd for=30 2>&1)"; rc7=$?
[[ $rc1 == 2 && "$out1" == 'REFUSE not sent: the SERVER does not know "queue=no" (it speaks Lanstoke protocol 1, from before that word). Update the SERVER: SERVER: server/install.sh update, or CLIENT: lsk-client.sh update where its user set LSK_REMOTE_UPDATE=on; or send the request without it' \
   && $rc2 == 2 && "$out2" == 'REFUSE not sent: the SERVER does not know "root"'* && $rc3 == 2 && "$out3" == 'REFUSE not sent: the SERVER does not know "setup="'* \
   && $rc4 == 2 && "$out4" == 'REFUSE not sent: the SERVER does not know "dismiss-dialogs"'* && $rc5 == 2 && "$out5" == 'REFUSE not sent: the SERVER does not know "state"'* \
   && $rc6 == 2 && "$out6" == 'REFUSE not sent: the SERVER does not know "errors"'* \
   && $rc7 == 2 && "$out7" == 'REFUSE not sent: the SERVER does not know "avd keep"'* ]] \
   && ! grep -qE "queue=no|root|setup=|dismiss-dialogs|state|errors|keep" "$T/bin/full.calls" \
  && hok "the released SERVER: queue=no, root, setup=, dismiss-dialogs, state, errors and avd keep refused here (exit 2), nothing sent; the SERVER to update named" \
  || hbad "local refusals ($rc1 $rc2 $rc3 $rc4 $rc5 $rc6 $rc7): $out1 | $out2 | $out3 | $out4 | $out5 | $out6 | $out7 | $(calls)"
: > "$T/bin/full.calls"; out="$(C gradle p root s-pass 2>&1)"; rc=$?; out2="$(C gradle p s-pass queue=yes 2>&1)"; rc2=$?
[[ $rc == 0 && "$(nth 1)" == *" stream gradle p root s-pass" && $rc2 == 0 ]] \
  && hok "a feature's word only where that feature reads it: root as a Gradle word, queue=yes, sent to the released SERVER" \
  || hbad "words outside their feature ($rc, $rc2): $(calls) / $out / $out2"
cp "$T/pong.new" "$T/bin/pong"; echo none > "$HC"; : > "$T/bin/full.calls"
out="$(C gradle p queue=no s-pass 2>&1)"; rc=$?
[[ $rc == 0 && "$(ncalls)" == 2 && "$(nth 1)" == *" ping" && "$(nth 2)" == *" $V stream gradle p queue=no s-pass" ]] \
  && hok "a kept announcement never refuses alone: the SERVER asked again (updated since), the word sent" \
  || hbad "refusal from a kept announcement ($rc): $out / $(calls)"
mv "$T/bin/pong" "$T/bin/pong.off"
# rollback: the SERVER went back to the released Lanstoke while its announcement is kept. The refusal of v=<n> proves
# nothing ran: forgotten, asked again, sent once more without it
touch "$T/bin/old.server"; echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"
out="$(C s-pass 2>"$T/hs.err")"; rc=$?
[[ $rc == 0 && "$(ncalls)" == 3 && "$(nth 1)" == *" $V stream s-pass" && "$(nth 2)" == *" ping" && "$(nth 3)" == *" stream s-pass" \
   && "$(nth 3)" != *v=* && "$out" == *"RESULT 20261210-101010-gradle-42 pass"* && "$out" != *REFUSE* && "$(cat "$HC")" == none \
   && "$(cat "$T/hs.err")" == *"no longer takes the protocol word $V"*"nothing ran; sending the request again without it"* ]] \
  && hok "rollback under a kept announcement: refused v=<n>, one ping, sent once more without it; exit 0, no REFUSE shown" \
  || hbad "rollback (exit $rc): $(calls) / $out / $(cat "$T/hs.err")"
echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"; out="$(C gradle p queue=no s-pass 2>&1)"; rc=$?
[[ $rc == 2 && "$(ncalls)" == 2 && "$out" == *'REFUSE not sent: the SERVER does not know "queue=no"'* && "$out" != *"malformed"* ]] \
  && hok "rollback, with a word the released SERVER does not know: refused here after the ping, not sent again" \
  || hbad "rollback with queue=no (exit $rc): $(calls) / $out"
echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"; rm -rf "$T/home/.cache/lsk/detached"
out="$(C --detach gradle p s-slow-detach 2>/dev/null)"; rc=$?
[[ $rc == 0 && "$out" == "ACK 20261210-101010-gradle-50 stream=20261212-101010-r5050aa detached; then: lsk-client.sh wait 20261210-101010-gradle-50" \
   && "$(nth 1)" == *" $V stream gradle p s-slow-detach" && "$(nth 2)" == *" ping" && "$(nth 3)" == *" stream gradle p s-slow-detach" ]] \
  && hok "rollback, --detach: the same, the job detached once" || hbad "rollback --detach (exit $rc): $(calls) / $out"
rm -f "$T/bin/old.server"
# the released gate's other refusal of v=<n>, before anything runs: it counted the word among a request's 60
touch "$T/bin/old.usage"; echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"
out="$(C s-pass 2>/dev/null)"; rc=$?
[[ $rc == 0 && "$(ncalls)" == 3 && "$(nth 1)" == *" $V stream s-pass" && "$(nth 2)" == *" ping" && "$(nth 3)" == *" stream s-pass" \
   && "$(nth 3)" != *v=* && "$out" != *REFUSE* && "$(cat "$HC")" == none ]] \
  && hok "rollback, the released gate's usage refusal of v=<n> (60 words): the same cue, sent once more without it" \
  || hbad "rollback, usage refusal (exit $rc): $(calls) / $out"
mv "$T/bin/pong.off" "$T/bin/pong"; echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"
out="$(C s-pass 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE malformed request. usage: "* && "$(ncalls)" == 2 && "$(nth 2)" == *" ping" ]] \
  && hok "a usage refusal from a SERVER that still takes v=<n>: shown, nothing sent again" || hbad "usage refusal with v (exit $rc): $(calls) / $out"
rm -f "$T/bin/old.usage"
# --detach's resend is one, without v=<n>, even when the recovery's ping gets no answer and the next announces v again
touch "$T/bin/old.server" "$T/bin/ping.failonce"; echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"; rm -rf "$T/home/.cache/lsk/detached"
out="$(C --detach gradle p s-slow-detach 2>/dev/null)"; rc=$?
[[ $rc == 0 && "$out" == "ACK 20261210-101010-gradle-50 "* && "$(ncalls)" == 4 && "$(nth 1)" == *" $V stream gradle p s-slow-detach" \
   && "$(nth 2)" == *" ping" && "$(nth 3)" == *" ping" && "$(nth 4)" == *" stream gradle p s-slow-detach" && "$(nth 4)" != *v=* ]] \
  && hok "rollback, --detach, the recovery's ping lost: sent once more without v=<n>, though the next ping announces it" \
  || hbad "rollback --detach, ping lost (exit $rc): $(calls) / $out"
rm -f "$T/bin/old.server" "$T/bin/ping.failonce"
# a rollback found while a build's answer streams holds for the rest of the run: the wait's polls after the stream
# broke off send no v=<n> again (one recovery a run, not one a poll)
touch "$T/bin/old.server" "$T/bin/ping.failonce"; mv "$T/bin/pong" "$T/bin/pong.off"; echo "${ANN# }" > "$HC"
: > "$T/bin/full.calls"; rm -f "$T/bin/logwait.20261210-101010-gradle-60"
out="$(LSK_WAIT_NAP=0 LSK_RESUME_NAP=0 LSK_RESUME_MIN=0 C build "$T/wt" s-lost 2>"$T/hs.err")"; rc=$?
[[ $rc == 0 && "$out" == *"RESULT 20261210-101010-gradle-60 pass exit=0 61s"* && "$(grep -c ' v=' "$T/bin/full.calls")" == 1 \
   && "$(grep -c "no longer takes the protocol word" "$T/hs.err")" == 1 \
   && "$(grep -c ' log 20261210-101010-gradle-60 2$' "$T/bin/full.calls")" == 3 ]] \
  && hok "a rollback found in a build's stream holds for its wait: one refused v=<n>, then 3 polls without it" \
  || hbad "rollback, then wait's polls (exit $rc): $(calls) / $out / $(cat "$T/hs.err")"
rm -f "$T/bin/old.server" "$T/bin/ping.failonce"; mv "$T/bin/pong.off" "$T/bin/pong"
# lsk-job's ping that never answers holds a push 15 s at most: then the kept announcement stands, as with no answer
touch "$T/bin/ping.hang"; echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"; t0=$SECONDS
out="$(C build "$T/wt" s-pass 2>&1)"; rc=$?; secs=$((SECONDS - t0)); rm -f "$T/bin/ping.hang"
[[ $rc == 0 && $secs -ge 14 && $secs -le 30 && "$(nth 1)" == *" ping" && "$(nth 2)" == *" $V stream gradle wt s-pass" ]] \
  && hok "a ping that never answers holds a push 15 s at most (the build took $secs s), then the kept announcement stands" \
  || hbad "a hung ping before a push (exit $rc, $secs s): $(calls) / $out"
# a SERVER that still announces v refused the request itself: shown, never sent again
hs; echo "${ANN# }" > "$HC"; out="$(C s-unknown-v 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE malformed request. jobs: "* && "$(ncalls)" == 2 && "$(nth 2)" == *" ping" ]] \
  && hok "a refusal by a SERVER that still takes v=<n>: one ping to tell, the REFUSE shown, nothing sent again" \
  || hbad "refusal with v (exit $rc): $(calls) / $out"
: > "$T/bin/full.calls"; out="$(C s-proto 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE protocol: "*"Update the CLIENT"* && "$(ncalls)" == 1 ]] \
  && hok "the gate's REFUSE protocol: shown as it came, exit 2, nothing sent again" || hbad "gate mismatch (exit $rc): $(calls) / $out"
# a mismatch either way: refused here before anything is sent (a push neither), naming the side to update; ping works
echo "PONG srv 2026-12-19T10:00:00+0100 peer=a protocol=3 accepts=3 features=v,state" > "$T/bin/pong"; hs; : > "$T/bin/rsync.calls"
out="$(C s-pass 2>&1)"; rc=$?; out2="$(C build "$T/wt" s-pass 2>&1)"; rc2=$?; out3="$(C ping 2>&1)"; rc3=$?
[[ $rc == 2 && "$out" == "REFUSE not sent: this CLIENT speaks Lanstoke protocol $(pk CLIENT_PROTOCOL); the SERVER (protocol 3) serves CLIENTs of protocol 3 and later. Update the CLIENT: CLIENT: lsk-client.sh update, or git pull in its clone (ping, help and update still work)" \
   && $rc2 == 2 && "$out2" == "REFUSE not sent: this CLIENT"* && $rc3 == 0 && "$out3" == PONG* ]] \
   && ! grep -qE "s-pass|rsync" "$T/bin/full.calls" && [[ ! -s "$T/bin/rsync.calls" ]] \
  && hok "a SERVER that serves only newer CLIENTs: refused here, the CLIENT to update named; build pushes nothing; ping works" \
  || hbad "CLIENT too old ($rc $rc2 $rc3): $out | $out2 | $(calls)"
# a push asks the SERVER in its own run: one that raised its lowest number within the 10 min a fitting announcement
# is kept refuses before the push, not after it
echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"; : > "$T/bin/rsync.calls"
out="$(C build "$T/wt" s-pass 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE not sent: this CLIENT speaks Lanstoke protocol $(pk CLIENT_PROTOCOL); the SERVER (protocol 3) serves CLIENTs of protocol 3 and later."* \
   && "$(ncalls)" == 1 && "$(nth 1)" == *" ping" && ! -s "$T/bin/rsync.calls" && "$(cat "$HC")" == "protocol=3 accepts=3 features=v,state" ]] \
  && hok "a push asks the SERVER afresh: a kept, fitting announcement does not let it through when the SERVER now refuses" \
  || hbad "push with a kept announcement (exit $rc): $(calls) / $out / rsync: $(cat "$T/bin/rsync.calls")"
mkdir -p "$T/p3/client"; cp "$CLI" "$T/p3/client/"; cp "$(dirname "$CLI")/answer-lines.tsv" "$T/p3/client/" 2>/dev/null
sed 's/^CLIENT_ACCEPTS_MIN=.*/CLIENT_ACCEPTS_MIN=3/' "$(dirname "$CLI")/../PROTOCOL" > "$T/p3/PROTOCOL"
cp "$T/pong.new" "$T/bin/pong"; hs
C3() { HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
       LSK_SSH_KEY="$T/home/.ssh/none" bash "$T/p3/client/lsk-client.sh" "$@"; }
out="$(C3 s-pass 2>&1)"; rc=$?; out2="$(C3 version 2>&1)"; rc2=$?
[[ $rc == 2 && "$out" == "REFUSE not sent: the SERVER speaks Lanstoke protocol $(pk SERVER_PROTOCOL); this CLIENT (protocol $(pk CLIENT_PROTOCOL)) works with SERVERs of protocol 3 and later. Update the SERVER: SERVER: server/install.sh update, or CLIENT: lsk-client.sh update where the SERVER's user set LSK_REMOTE_UPDATE=on (ping, help and update still work)" \
   && $rc2 == 2 && "$(tail -1 <<<"$out2")" == "fit: no: the SERVER speaks"*"Update the SERVER: SERVER: server/install.sh update"* ]] && ! grep -q s-pass "$T/bin/full.calls" \
  && hok "a CLIENT that needs a newer SERVER: refused here, the SERVER to update named; version says fit: no (exit 2)" \
  || hbad "SERVER too old ($rc, $rc2): $out | $out2"
# a number with a leading zero, on either side, is read in base 10 (08 is 8): no octal, no error
echo "PONG srv 2026-12-19T10:00:00+0100 peer=a protocol=08 accepts=09 features=v" > "$T/bin/pong"; hs
out="$(C s-pass 2>&1)"; rc=$?
mkdir -p "$T/p8/client"; cp "$CLI" "$T/p8/client/"
sed 's/^CLIENT_PROTOCOL=.*/CLIENT_PROTOCOL=09/; s/^CLIENT_ACCEPTS_MIN=.*/CLIENT_ACCEPTS_MIN=08/' "$(dirname "$CLI")/../PROTOCOL" > "$T/p8/PROTOCOL"
C8() { HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
       LSK_SSH_KEY="$T/home/.ssh/none" bash "$T/p8/client/lsk-client.sh" "$@"; }
hs; out2="$(C8 s-pass 2>&1)"; rc2=$?; out3="$(C8 version 2>&1)"; rc3=$?
[[ $rc == 2 && "$out" == "REFUSE not sent: this CLIENT speaks Lanstoke protocol $(pk CLIENT_PROTOCOL); the SERVER (protocol 8) serves CLIENTs of protocol 9 and later."* \
   && $rc2 == 0 && "$(nth 2)" == *" v=9 stream s-pass" && $rc3 == 0 && "$out3" == "CLIENT: protocol 9, works with SERVERs of protocol 8 and later;"* \
   && "$out$out2$out3" != *"value too great"* && "$out$out2$out3" != *"syntax error"* ]] \
  && hok "leading zeros (08, 09) read in base 10 on both sides: no error, the right fit, v=9 sent" \
  || hbad "leading zeros ($rc $rc2 $rc3): $out | $out2 | $out3 | $(calls)"
cp "$T/pong.new" "$T/bin/pong"
# version: both sides, their ranges and commits, whether they fit
hs; echo abc1234 > "$T/bin/srv.at"; out="$(C version 2>&1)"; rc=$?
[[ $rc == 0 && "$(sed -n 1p <<<"$out")" == "CLIENT: protocol $(pk CLIENT_PROTOCOL), works with SERVERs of protocol $(pk CLIENT_ACCEPTS_MIN) and later; commit "* \
   && "$(sed -n 2p <<<"$out")" == "SERVER: protocol $(pk SERVER_PROTOCOL), serves CLIENTs of protocol $(pk SERVER_ACCEPTS_MIN) and later; commit abc1234; features: $(pk SERVER_FEATURES | tr ',' ' ')" \
   && "$(sed -n 3p <<<"$out")" == "fit: yes; this CLIENT tells it its number ($V)" && "$(ncalls)" == 1 && "$(nth 1)" == *" help" ]] \
  && hok "version: both protocol numbers, ranges and commits; fit: yes (exit 0), from one help request" || hbad "version (exit $rc): $out"
mv "$T/bin/pong" "$T/bin/pong.off"; hs; out="$(C version 2>&1)"; rc=$?
[[ $rc == 0 && "$(sed -n 2p <<<"$out")" == "SERVER: protocol 1 (it announces none: Lanstoke from before the handshake), serves every CLIENT; commit abc1234" \
   && "$(sed -n 3p <<<"$out")" == "fit: yes; this CLIENT sends it no protocol word; refused here before sending, as the SERVER lacks them: state queue-no setups root dismiss-dialogs owner follow errors jobs-kind queue keep reserve" ]] \
  && hok "version, the released SERVER: protocol 1, fits; the words refused here named" || hbad "version, released (exit $rc): $out"
out="$(KEYSCAN_NONE=1 C version 2>&1)"; rc=$?
[[ $rc == 3 && "$(grep -v '^lsk-client: ' <<<"$out" | sed -n 1p)" == "CLIENT: protocol "* \
   && "$(grep -v '^lsk-client: ' <<<"$out" | sed -n 2p)" == "SERVER: no answer about its protocol (exit 3): REFUSE server 'srv-lsk' not found"* ]] \
  && hok "version, no SERVER reached: this CLIENT's side, then why not the SERVER's (exit 3)" || hbad "version, no SERVER (exit $rc): $out"
mv "$T/bin/pong.off" "$T/bin/pong"
# the released CLIENT (commit 2080034) with a SERVER of this PROTOCOL: the announcement at the end of ping's answer and
# of help's last line breaks none of its reading (its update reads the commit with ^lsk-server commit [0-9a-f]+); it
# sends no v=<n>, which this SERVER serves as protocol 1
if git -C "$(dirname "$CLI")/.." cat-file -e 2080034:client/lsk-client.sh 2>/dev/null; then
  mkdir -p "$T/rel/client"; git -C "$(dirname "$CLI")/.." show 2080034:client/lsk-client.sh > "$T/rel/client/lsk-client.sh"
  CR() { HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u LSK_ADDR=10.9.9.9 \
         LSK_SSH_KEY="$T/home/.ssh/none" bash "$T/rel/client/lsk-client.sh" "$@"; }
  hs; echo abc1234 > "$T/bin/srv.at"
  out1="$(CR ping 2>&1)"; rc1=$?; out2="$(CR s-pass 2>&1)"; rc2=$?
  out3="$(CR help 2>&1 | grep -oE '^lsk-server commit [0-9a-f]+' | tail -1)"
  [[ $rc1 == 0 && "$out1" == "PONG "*"$ANN" && $rc2 == 0 && "$out2" == *"RESULT 20261210-101010-gradle-42 pass"* \
     && "$out3" == "lsk-server commit abc1234" && "$(calls)" != *"v="* && ! -e "$HC" ]] \
    && hok "the released CLIENT with a SERVER that announces: ping, a command and help's commit read as before; no v=<n> sent" \
    || hbad "released CLIENT ($rc1 $rc2): $out1 | $out2 | $out3 | $(calls)"
else echo "SKIP the released CLIENT: no git history of commit 2080034 here (a copy from an archive)"; fi
# kept only where allowed: never with LSK_NO_CACHE (install.sh check); forgotten after an update request
hs; LSK_NO_CACHE=1 C s-pass >/dev/null 2>&1
[[ ! -e "$HC" && "$(nth 2)" == *" $V stream s-pass" ]] && hok "LSK_NO_CACHE: the announcement used, never kept" || hbad "LSK_NO_CACHE: $(calls) / $(cat "$HC" 2>&1)"
echo "${ANN# }" > "$HC"; U >/dev/null 2>&1
[[ ! -e "$HC" ]] && hok "update: the kept announcement forgotten (the SERVER's protocol may have changed)" || hbad "update kept: $(cat "$HC")"
echo "protocol=1 accepts=1 features=v" > "$HC"; U --hook >/dev/null 2>&1
[[ "$(cat "$HC" 2>&1)" == "${ANN# }" ]] && hok "update --hook: the kept announcement forgotten, then the hook's own ping's kept" \
  || hbad "update --hook kept: $(cat "$HC" 2>&1)"
echo "not an announcement" > "$HC"; : > "$T/bin/full.calls"; C s-pass >/dev/null 2>&1
[[ "$(nth 1)" == *" ping" && "$(cat "$HC")" == "${ANN# }" ]] && hok "a kept file that is not an announcement is not read: asked again" \
  || hbad "a bad kept file: $(calls)"
hs; cp "$T/pong.new" "$T/bin/pong"; cp "$T/srv.at.keep" "$T/bin/srv.at" 2>/dev/null || rm -f "$T/bin/srv.at"

# ---- M-8: this session's label -------------------------------------------------------------------------------------
# A command carries owner=<label> right after its job word, to a SERVER that announces owner only; a query never.
# LSK_OWNER wins (set and empty: none), else a Claude Code session id's first 8 characters, else none
SID=0123abcd-4567-89ef-0123-456789abcdef
hs; out1="$(LSK_OWNER=sess-1 C gradle p s-pass 2>&1)"; rc1=$?
out2="$(LSK_OWNER=sess-1 C status 2>&1)"; rc2=$?
out3="$(CLAUDE_CODE_SESSION_ID=$SID C avd stop fakeavd s-pass 2>&1)"; rc3=$?
out4="$(CLAUDE_CODE_SESSION_ID=$SID LSK_OWNER= C cancel 20261210-101010-gradle-42 s-pass 2>&1)"; rc4=$?
out5="$(C box stop s-pass 2>&1)"; rc5=$?
[[ $rc1 == 0 && $rc2 == 0 && $rc3 == 0 && $rc4 == 0 && $rc5 == 0 && "$(nth 2)" == *" $V stream gradle owner=sess-1 p s-pass" \
   && "$(nth 3)" == *" $V status" && "$(nth 4)" == *" $V stream avd owner=0123abcd stop fakeavd s-pass" \
   && "$(nth 5)" == *" $V stream cancel 20261210-101010-gradle-42 s-pass" && "$(nth 6)" == *" $V stream box stop s-pass" \
   && "$(grep -c owner= "$T/bin/full.calls")" == 2 ]] \
  && hok "M-8: a command carries owner=<label> after its job word (LSK_OWNER, else the session id's first 8); a query, LSK_OWNER= and no session none" \
  || hbad "M-8: the label sent ($rc1 $rc2 $rc3 $rc4 $rc5): $(calls)"
: > "$T/bin/full.calls"; rm -rf "$T/home/.cache/lsk/detached"
out="$(LSK_OWNER=sess-1 C --detach gradle p s-slow-detach 2>/dev/null)"; rc=$?
[[ $rc == 0 && "$out" == "ACK 20261210-101010-gradle-50 "* && "$(nth 1)" == *" $V stream gradle owner=sess-1 p s-slow-detach" ]] \
  && hok "M-8: --detach: the label after the job word too" || hbad "M-8: --detach (exit $rc): $(calls) / $out"
# M-8 with M-6: avd start with a label: --detach returns at its ACK; a brief answer keeps a refused boot's last stage
: > "$T/bin/full.calls"; rm -rf "$T/home/.cache/lsk/detached"
t0=$SECONDS; out="$(LSK_OWNER=sess-1 C --detach avd start s-avd-detach 2>/dev/null)"; rc=$?; secs=$((SECONDS - t0))
out2="$(LSK_OWNER=sess-1 C --brief avd start bootrefused 2>&1)"; rc2=$?
[[ $rc == 0 && $secs -lt 20 && "$out" == "ACK 20261210-101010-avd-start-80 stream="*" detached; then: lsk-client.sh wait 20261210-101010-avd-start-80" \
   && "$(nth 1)" == *" $V stream avd owner=sess-1 start s-avd-detach" && "$(nth 2)" == *" $V stream avd owner=sess-1 start bootrefused" \
   && $rc2 == 2 && "$(sed -n 2p <<<"$out2")" == "avd bootrefused stage=adb-unauthorized t=10s refuse-at=130s" \
   && "$(sed -n 3p <<<"$out2")" == "REFUSE avd bootrefused stayed "* && "$(wc -l <<<"$out2")" == 6 ]] \
  && hok "M-8, M-6: avd start with a label: --detach returns at its ACK; a brief answer keeps a refused boot's last stage" \
  || hbad "M-8, M-6: avd start with a label (exit $rc, $secs s; brief exit $rc2): $(calls) / $out / $out2"
: > "$T/bin/full.calls"
out1="$(LSK_OWNER=sess-1 C jobs mine 2>&1)"; rc1=$?; out2="$(LSK_OWNER=sess-1 C jobs running mine 2>&1)"; rc2=$?
out3="$(C jobs mine 2>&1)"; rc3=$?; out4="$(LSK_OWNER='two words' C gradle p s-pass 2>&1)"; rc4=$?
[[ $rc1 == 0 && $rc2 == 0 && "$(nth 1)" == *" $V jobs owner=sess-1" && "$(nth 2)" == *" $V jobs running owner=sess-1" && "$(ncalls)" == 2 \
   && $rc3 == 2 && "$out3" == "REFUSE jobs mine: this session has no label (set LSK_OWNER=<label>; a Claude Code session has one)" \
   && $rc4 == 2 && "$out4" == "REFUSE not sent: LSK_OWNER=two words is no label (1 to 32 of A-Z a-z 0-9 . _ -; empty: none)" ]] \
  && hok "M-8: jobs mine is jobs owner=<this session's label>; with no label, or a LSK_OWNER that is none: refused here, nothing sent" \
  || hbad "M-8: jobs mine ($rc1 $rc2 $rc3 $rc4): $(calls) / $out3 / $out4"
# M-12: errors mine carries the session's label right after its job word, as a command does (a query carries none
# otherwise); errors client none; with no label it is refused here
: > "$T/bin/full.calls"
LSK_OWNER=sess-1 C errors mine >/dev/null 2>&1; LSK_OWNER=sess-1 C errors client 5 since=48 >/dev/null 2>&1
out3="$(C errors mine 2>&1)"; rc3=$?
[[ "$(nth 1)" == *" $V errors owner=sess-1 mine" && "$(nth 2)" == *" $V errors client 5 since=48" && "$(ncalls)" == 2 \
   && $rc3 == 2 && "$out3" == "REFUSE errors mine: this session has no label (set LSK_OWNER=<label>; a Claude Code session has one); errors client: all of this CLIENT's" ]] \
  && hok "M-12: errors mine sends errors owner=<this session's label> mine; errors client no label; with no label refused here, nothing sent" \
  || hbad "M-12: errors mine ($rc3): $(calls) / $out3"
# a label is checked byte by byte: under a UTF-8 locale whose ranges take letters such as é (where one has them),
# LSK_OWNER=café is refused here, nothing sent, never sent to be refused as a malformed request
U8=C.UTF-8; for l in en_US.UTF-8 en_US.utf8 en_GB.UTF-8 de_DE.UTF-8; do
  if LC_ALL=$l bash -c '[[ "é" =~ ^[A-Za-z]$ ]]' 2>/dev/null; then U8=$l; break; fi; done
: > "$T/bin/full.calls"
out1="$(LC_ALL=$U8 LSK_OWNER=café C gradle p s-pass 2>&1)"; rc1=$?
out2="$(LC_ALL=$U8 LSK_OWNER=Äb C jobs mine 2>&1)"; rc2=$?
out3="$(LC_ALL=$U8 LSK_OWNER=sess-1 C gradle p s-pass 2>&1)"; rc3=$?
[[ $rc1 == 2 && "$out1" == "REFUSE not sent: LSK_OWNER=café is no label (1 to 32 of A-Z a-z 0-9 . _ -; empty: none)" \
   && $rc2 == 2 && "$out2" == "REFUSE not sent: LSK_OWNER=Äb is no label (1 to 32 of A-Z a-z 0-9 . _ -; empty: none)" \
   && $rc3 == 0 && "$(ncalls)" == 1 && "$(nth 1)" == *" $V stream gradle owner=sess-1 p s-pass" ]] \
  && hok "M-8: under a UTF-8 locale ($U8) LSK_OWNER=café and Äb are no label: refused here, nothing sent; sess-1 goes" \
  || hbad "M-8: a label under $U8 ($rc1 $rc2 $rc3): $(calls) / $out1 / $out2"
# a request at the gate's limit (60 words) goes without the label rather than be refused
: > "$T/bin/full.calls"; words=(); for i in $(seq 1 57); do words+=("t$i"); done
LSK_OWNER=sess-1 C gradle p "${words[@]}" s-pass >/dev/null 2>&1; rc=$?
LSK_OWNER=sess-1 C gradle p "${words[@]:1}" s-pass >/dev/null 2>&1; rc2=$?
[[ $rc == 0 && $rc2 == 0 && "$(nth 1)" == *" $V stream gradle p t1 "*" t57 s-pass" && "$(nth 2)" == *" $V stream gradle owner=sess-1 p t2 "*" t57 s-pass" ]] \
  && hok "M-8: a request of 60 words goes without the label (the gate's limit); one of 59 with it" || hbad "M-8: at the limit ($rc $rc2): $(calls)"
# a SERVER that does not announce owner: no label sent; its words (any-owner, jobs running, jobs mine) refused here
sed 's/,owner//' "$T/pong.new" > "$T/bin/pong"; hs
out1="$(LSK_OWNER=sess-1 C gradle p s-pass 2>&1)"; rc1=$?
out2="$(LSK_OWNER=sess-1 C cancel 20261210-101010-gradle-42 any-owner 2>&1)"; rc2=$?
out3="$(LSK_OWNER=sess-1 C jobs mine 2>&1)"; rc3=$?; out4="$(C avd stop fakeavd any-owner 2>&1)"; rc4=$?
out5="$(C box stop any-owner 2>&1)"; rc5=$?; out6="$(C jobs running 2>&1)"; rc6=$?
[[ "$(cat "$HC")" != *owner* && $rc1 == 0 && "$(nth 2)" == *" $V stream gradle p s-pass" && "$(calls)" != *owner=* && "$(calls)" != *any-owner* \
   && $rc2 == 2 && "$out2" == 'REFUSE not sent: the SERVER does not know "any-owner"'* && $rc3 == 2 && "$out3" == 'REFUSE not sent: the SERVER does not know "owner="'* \
   && $rc4 == 2 && "$out4" == 'REFUSE not sent: the SERVER does not know "any-owner"'* && $rc5 == 2 && "$out5" == 'REFUSE not sent: the SERVER does not know "any-owner"'* \
   && $rc6 == 2 && "$out6" == 'REFUSE not sent: the SERVER does not know "running"'* ]] \
  && hok "M-8: a SERVER that does not announce owner: no label sent; any-owner, jobs mine and jobs running refused here, nothing sent" \
  || hbad "M-8: a SERVER without owner ($rc1 $rc2 $rc3 $rc4 $rc5 $rc6): $(calls) / $out2 / $out3 / $out6"
sed 's/,errors//' "$T/pong.new" > "$T/bin/pong"; hs
out="$(LSK_OWNER=sess-1 C errors mine 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == 'REFUSE not sent: the SERVER does not know "errors"'* && "$(calls)" != *errors* ]] \
  && hok "M-12: a SERVER that does not announce errors: errors mine refused here, nothing sent" || hbad "M-12: a SERVER without errors (exit $rc): $(calls) / $out"
sed 's/,jobs-kind//' "$T/pong.new" > "$T/bin/pong"; hs
out="$(C jobs kind=test 2>&1)"; rc=$?
cp "$T/pong.new" "$T/bin/pong"; hs; C jobs kind=test,gradle >/dev/null 2>&1; rc2=$?
[[ $rc == 2 && "$out" == 'REFUSE not sent: the SERVER does not know "kind="'* && $rc2 == 0 && "$(ncalls)" == 2 \
   && "$(nth 2)" == *" $V jobs kind=test,gradle" ]] \
  && hok "M-13: jobs kind= goes to a SERVER that announces jobs-kind; to one that does not, refused here, nothing sent" \
  || hbad "M-13: jobs kind= ($rc $rc2): $(calls) / $out"
# M-10: reserve emus and reserve release are commands (a stream, the session's label after the job word); reserve list
# a query (neither); to a SERVER that does not announce reserve each is refused here, nothing sent
hs; LSK_OWNER=sess-1 C reserve emus 1 for=20 note=e2e >/dev/null 2>&1; LSK_OWNER=sess-1 C reserve list >/dev/null 2>&1
LSK_OWNER=sess-1 C reserve release r3 >/dev/null 2>&1
[[ "$(ncalls)" == 4 && "$(nth 2)" == *" $V stream reserve owner=sess-1 emus 1 for=20 note=e2e" && "$(nth 3)" == *" $V reserve list" \
   && "$(nth 4)" == *" $V stream reserve owner=sess-1 release r3" ]] \
  && hok "M-10: reserve emus and reserve release go as commands with the session's label; reserve list as a query" \
  || hbad "M-10: reserve as sent: $(calls)"
sed 's/,reserve//' "$T/pong.new" > "$T/bin/pong"; hs
out="$(LSK_OWNER=sess-1 C reserve emus 1 for=20 2>&1)"; rc=$?; out2="$(C reserve list 2>&1)"; rc2=$?
[[ $rc == 2 && "$out" == 'REFUSE not sent: the SERVER does not know "reserve"'* && $rc2 == 2 && "$out2" == 'REFUSE not sent: the SERVER does not know "reserve"'* \
   && "$(calls)" != *reserve* ]] \
  && hok "M-10: a SERVER that does not announce reserve: reserve emus and reserve list refused here, nothing sent" \
  || hbad "M-10: a SERVER without reserve ($rc $rc2): $(calls) / $out / $out2"
cp "$T/pong.new" "$T/bin/pong"
mv "$T/bin/pong" "$T/bin/pong.off"; hs
out="$(LSK_OWNER=sess-1 C gradle p s-pass 2>&1)"; rc=$?
[[ $rc == 0 && "$(nth 2)" == *" stream gradle p s-pass" && "$(calls)" != *owner=* ]] \
  && hok "M-8: the released SERVER (it announces nothing): no label sent" || hbad "M-8: released SERVER (exit $rc): $(calls)"
# a rollback under a kept announcement that lists owner: the request sent once more after the refused v=<n> carries
# no label either (plain and --detach)
touch "$T/bin/old.server"; echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"; rm -rf "$T/home/.cache/lsk/detached"
out="$(LSK_OWNER=sess-1 C gradle p s-pass 2>/dev/null)"; rc=$?
echo "${ANN# }" > "$HC"; out2="$(LSK_OWNER=sess-1 C --detach gradle p s-slow-detach 2>/dev/null)"; rc2=$?
[[ $rc == 0 && "$(nth 1)" == *" $V stream gradle owner=sess-1 p s-pass" && "$(nth 2)" == *" ping" \
   && "$(nth 3)" == *" stream gradle p s-pass" && "$(nth 3)" != *v=* && "$(nth 3)" != *owner=* \
   && $rc2 == 0 && "$out2" == "ACK 20261210-101010-gradle-50 "* && "$(nth 4)" == *" $V stream gradle owner=sess-1 p s-slow-detach" \
   && "$(nth 5)" == *" ping" && "$(nth 6)" == *" stream gradle p s-slow-detach" && "$(nth 6)" != *owner=* && "$(nth 6)" != *v=* ]] \
  && hok "M-8: rollback under a kept announcement: the request sent once more carries neither v=<n> nor the label (also --detach)" \
  || hbad "M-8: rollback with a label ($rc $rc2): $(calls) / $out / $out2"
rm -f "$T/bin/old.server"
hs; cp "$T/pong.new" "$T/bin/pong"

# ---- Step 1.8: a release is built on the SERVER without the key and signed here (sign, release) -------------------
# Throwaway keys only, made here. keytool and jarsigner (and apksigner, zipalign) run through stand-ins that note
# their own command line and their parent's (lsk-sign.py) and whether the passwords came in their environment.
JS="$(command -v jarsigner || true)"; KT="$(command -v keytool || true)"
if [[ -z "$JS" || -z "$KT" ]]; then echo "SKIP sign and release: no jarsigner or keytool on this machine"
else
unset LSK_STORE_PASS LSK_KEY_PASS
# tmp-native: a keystore needs a private folder on a native disk, never $DEV_TMP (NTFS: every file readable by all)
KD="$(mktemp -d /tmp/lsk-signtest.XXXXXX)"; chmod 700 "$KD"; trap 'rm -rf "$T" "$KD"' EXIT
mkshim() {   # <stand-in> <the real tool>
  cat > "$1" <<EOF
#!/usr/bin/env bash
{ tr '\0' ' ' < /proc/\$\$/cmdline; echo; tr '\0' ' ' < /proc/\$PPID/cmdline; echo; } >> "$KD/cmdlines" 2>/dev/null
[[ -z "\${LSK_STORE_PASS:-}" ]] || echo "$(basename "$1")" >> "$KD/env-seen"
exec "$2" "\$@"
EOF
  chmod +x "$1"
}
mkdir -p "$KD/jdk/bin"; mkshim "$KD/jdk/bin/jarsigner" "$JS"; mkshim "$KD/jdk/bin/keytool" "$KT"
SP1="Lsk-St0re-$RANDOM$RANDOM" KP1="Lsk-K3y-$RANDOM$RANDOM" SP2="Lsk-Ec-$RANDOM$RANDOM" BADS=wrong-store-77 BADK=wrong-key-99
mkdir -p "$KD/proj/app/build/outputs/bundle/release" "$KD/loose" "$KD/apk"; : > "$KD/proj/gradlew"
LSK_T_SP="$SP1" LSK_T_KP="$KP1" "$KT" -genkeypair -keystore "$KD/proj/upload.jks" -storetype JKS -storepass:env LSK_T_SP \
  -keypass:env LSK_T_KP -alias upload -keyalg RSA -keysize 2048 -dname CN=lsk-test -validity 10000 >/dev/null 2>&1
LSK_T_SP="$SP2" "$KT" -genkeypair -keystore "$KD/ec.p12" -storetype PKCS12 -storepass:env LSK_T_SP -alias ec -keyalg EC \
  -dname CN=lsk-test-ec -validity 10000 >/dev/null 2>&1
printf 'storeFile=upload.jks\nstorePassword=%s\nkeyAlias=upload\nkeyPassword=%s\n' "$SP1" "$KP1" > "$KD/proj/signing.properties"
printf 'storeFile = proj/upload.jks\nstorePassword: %s\nkeyAlias upload\nkeyPassword=%s\n' "$SP1" "$BADK" > "$KD/badkey.properties"
mkaab() { python3 -I -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    for n, b in (("BundleConfig.pb", b"\x08\x01"), ("base/manifest/AndroidManifest.xml", b"m"), ("base/dex/classes.dex", b"d")):
        z.writestr(n, b)' "$1"; }
sha() { python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$1"; }
names() { python3 -I -c 'import sys, zipfile; print(" ".join(sorted(zipfile.ZipFile(sys.argv[1]).namelist())))' "$1"; }
fp() { LSK_T_SP="$1" "$KT" -J-Duser.language=en -list -v -keystore "$2" -storepass:env LSK_T_SP -alias "$3" 2>/dev/null \
       | sed -n 's/^[[:space:]]*SHA256: //p'; }
S() { JAVA_HOME="$KD/jdk" C "$@" </dev/null 2>&1 | tee -a "$KD/all-out"; return "${PIPESTATUS[0]}"; }   # all output kept
F1="$(fp "$SP1" "$KD/proj/upload.jks" upload)"; F2="$(fp "$SP2" "$KD/ec.p12" ec)"
: > "$T/bin/ssh.calls"
# the key from the project's signing.properties (found walking up from the file), an RSA key with its own key password
A="$KD/proj/app/build/outputs/bundle/release/app-release.aab"; mkaab "$A"; a0="$(sha "$A")"; O="${A%.aab}-signed.aab"
out="$(cd / && S sign "$A")"; rc=$?
[[ $rc == 0 && "$out" == "signed: $O ("*" MB) sha256=$(sha "$O") cert sha256=$F1" && ${#F1} == 95 && "$(sha "$A")" == "$a0" \
   && " $(names "$O") " == *" META-INF/UPLOAD.RSA "* && "$("$JS" -verify "$O" 2>&1)" == *"jar verified"* ]] \
  && echo "PASS sign: a bundle signed with the key of the project's signing.properties (RSA), verified; its input kept" \
  || { echo "FAIL sign from signing.properties (exit $rc): $out"; fails=$((fails + 1)); }
out="$(S sign "$A")"; rc=$?; out2="$(S sign "$A" again)"; rc2=$?
[[ $rc == 2 && "$out" == "$O exists: again replaces it" && $rc2 == 0 && "$out2" == "signed: $O ("* ]] \
  && echo "PASS sign twice: refused (exit 2) while its output is there; again signs it once more" \
  || { echo "FAIL sign twice ($rc, $rc2): $out | $out2"; fails=$((fails + 1)); }
# an EC key from ks=, its store password from LSK_STORE_PASS (a PKCS12 keystore: one password), its only key
out="$(S sign "$O")"; rc=$?
out2="$(LSK_STORE_PASS="$SP2" S sign "$O" ks="$KD/ec.p12" again)"; rc2=$?; O2="${O%.aab}-signed.aab"
[[ $rc == 2 && "$out" == "$O is signed already (a JAR signature: META-INF/UPLOAD.SF, META-INF/UPLOAD.RSA): again"* \
   && $rc2 == 0 && "$out2" == "signed: $O2 ("*" cert sha256=$F2" && " $(names "$O2") " == *" META-INF/EC.EC "* \
   && " $(names "$O2") " != *UPLOAD* && "$("$KT" -printcert -jarfile "$O2" | grep -c '^Signer #')" == 1 ]] \
  && echo "PASS a signed bundle: refused without again; again with an EC key (ks=, LSK_STORE_PASS): only the new signer" \
  || { echo "FAIL signed bundle, EC key ($rc, $rc2): $out | $out2"; fails=$((fails + 1)); }
B="$KD/loose/b.aab"; mkaab "$B"
out="$(LSK_STORE_PASS="$BADS" S sign "$B" ks="$KD/ec.p12")"; rc=$?
out2="$(S sign "$B" props="$KD/badkey.properties")"; rc2=$?
out3="$(S sign "$B" ks="$KD/ec.p12")"; rc3=$?
out4="$(cd "$KD/loose" && S sign b.aab)"; rc4=$?
[[ $rc == 1 && "$out" == "wrong store password for $KD/ec.p12 (from LSK_STORE_PASS)" \
   && $rc2 == 1 && "$out2" == "wrong key password for upload in $KD/proj/upload.jks (keyPassword or LSK_KEY_PASS)" \
   && $rc3 == 1 && "$out3" == "no store password for $KD/ec.p12: storePassword in the properties file, LSK_STORE_PASS, or run it at a terminal" \
   && $rc4 == 1 && "$out4" == "no key found: $KD/loose is in no project (no gradlew or settings.gradle there or above it,"* \
   && ! -e "$KD/loose/b-signed.aab" ]] \
  && echo "PASS sign fails with exit 1 and why: a wrong store password, a wrong key password, none at all, no key found" \
  || { echo "FAIL sign failures ($rc $rc2 $rc3 $rc4): $out | $out2 | $out3 | $out4"; fails=$((fails + 1)); }
# jarsigner -verify -strict exits 4 for a self-signed key, as every upload key is, and for an expired one: only the first passes
LSK_T_SP="$SP2" "$KT" -genkeypair -keystore "$KD/old.p12" -storetype PKCS12 -storepass:env LSK_T_SP -alias old -keyalg RSA \
  -keysize 2048 -dname CN=lsk-test-old -startdate -3y -validity 30 >/dev/null 2>&1
out="$(LSK_STORE_PASS="$SP2" S sign "$B" ks="$KD/old.p12")"; rc=$?
[[ $rc == 1 && "$out" == "verify failed: jarsigner -verify -strict exit 4: This jar contains entries whose signer certificate has expired"* \
   && ! -e "$KD/loose/b-signed.aab" && -z "$(ls -A "$KD/loose" | grep -v '^b\.aab$')" ]] \
  && echo "PASS sign: a key whose certificate has expired fails the verify (exit 1); no file, no temporary file left" \
  || { echo "FAIL expired key (exit $rc): $out"; fails=$((fails + 1)); }
# a CA-issued upload key: keytool -printcert -jarfile lists its whole chain; the signer is the chain's first certificate
kt() { LSK_T_SP="$SP2" "$KT" "$@" -storepass:env LSK_T_SP 2>/dev/null; }
kt -genkeypair -keystore "$KD/ca.p12" -storetype PKCS12 -alias ca -keyalg RSA -keysize 2048 -dname CN=lsk-test-ca -ext bc:c \
  -validity 10000 >/dev/null
kt -genkeypair -keystore "$KD/chain.p12" -storetype PKCS12 -alias up -keyalg RSA -keysize 2048 -dname CN=lsk-test-leaf \
  -validity 10000 >/dev/null
kt -certreq -keystore "$KD/chain.p12" -alias up | kt -gencert -keystore "$KD/ca.p12" -alias ca -rfc -validity 9000 > "$KD/leaf.pem"
kt -exportcert -keystore "$KD/ca.p12" -alias ca -rfc > "$KD/ca.pem"
kt -importcert -keystore "$KD/chain.p12" -alias ca -file "$KD/ca.pem" -noprompt >/dev/null
kt -importcert -keystore "$KD/chain.p12" -alias up -file "$KD/leaf.pem" -noprompt >/dev/null
F3="$(fp "$SP2" "$KD/chain.p12" up | head -1)"; B3="$KD/loose/ca.aab"; mkaab "$B3"
out="$(LSK_STORE_PASS="$SP2" S sign "$B3" ks="$KD/chain.p12")"; rc=$?
[[ $rc == 0 && ${#F3} == 95 && "$out" == "signed: $KD/loose/ca-signed.aab ("*" cert sha256=$F3" \
   && "$("$KT" -printcert -jarfile "$KD/loose/ca-signed.aab" | grep -c 'SHA256:')" == 2 ]] \
  && echo "PASS sign with a CA-issued key (its chain of two in the bundle): the signer is the chain's first certificate" \
  || { echo "FAIL a CA-issued key (exit $rc): $out"; fails=$((fails + 1)); }
# an APK: zipalign and apksigner of the newest build-tools; its test APK made by aapt2 (apksigner reads its manifest)
SDK="${ANDROID_HOME:-$HOME/Android/Sdk}"
BT="$(ls -d "$SDK"/build-tools/*/ 2>/dev/null | sort -V | tail -1)"; BT="${BT%/}"
JAR="$(ls "$SDK"/platforms/*/android.jar 2>/dev/null | sort -V | tail -1)"
if [[ -n "$BT" && -x "$BT/apksigner" && -x "$BT/zipalign" && -x "$BT/aapt2" && -f "$JAR" ]] && "$BT/apksigner" version >/dev/null 2>&1; then
  mkdir -p "$KD/sdk/build-tools/99.0.0"; : > "$KD/sdk/build-tools/99.0.0/package.xml"
  mkshim "$KD/sdk/build-tools/99.0.0/apksigner" "$BT/apksigner"; mkshim "$KD/sdk/build-tools/99.0.0/zipalign" "$BT/zipalign"
  printf '%s\n' '<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.example.tiny">' \
    '<application android:hasCode="false"/></manifest>' > "$KD/apk/AndroidManifest.xml"
  "$BT/aapt2" link -o "$KD/apk/tiny-unsigned.apk" -I "$JAR" --manifest "$KD/apk/AndroidManifest.xml" --min-sdk-version 24 >/dev/null 2>&1
  p0="$(sha "$KD/apk/tiny-unsigned.apk")"; O="$KD/apk/tiny-signed.apk"
  out="$(ANDROID_HOME="$KD/sdk" LSK_STORE_PASS="$SP2" S sign "$KD/apk/tiny-unsigned.apk" ks="$KD/ec.p12" alias=ec)"; rc=$?
  [[ $rc == 0 && "$out" == "signed: $O ("*" MB) sha256=$(sha "$O") cert sha256=$F2" && "$(sha "$KD/apk/tiny-unsigned.apk")" == "$p0" ]] \
     && "$BT/apksigner" verify "$O" >/dev/null 2>&1 && "$BT/zipalign" -c 4 "$O" >/dev/null 2>&1 \
     && grep -q -- "--ks-pass env:LSK_STORE_PASS --key-pass env:LSK_KEY_PASS" "$KD/cmdlines" && grep -qx apksigner "$KD/env-seen" \
    && echo "PASS sign an .apk: aligned, apksigner with the passwords in its environment, verified; app-unsigned.apk -> app-signed.apk" \
    || { echo "FAIL sign an .apk (exit $rc): $out"; fails=$((fails + 1)); }
else echo "SKIP sign an .apk: no build-tools with apksigner, zipalign and aapt2, or no platform's android.jar, in the SDK"; fi
# the passwords: in the tools' environment, never in a command line (theirs or lsk-sign.py's), nor in any output
[[ -s "$KD/cmdlines" ]] && ! grep -qF -e "$SP1" -e "$KP1" -e "$SP2" -e "$BADS" -e "$BADK" "$KD/cmdlines" \
   && grep -q -- "-storepass:env LSK_STORE_PASS -keypass:env LSK_KEY_PASS" "$KD/cmdlines" \
   && grep -qx jarsigner "$KD/env-seen" && grep -qx keytool "$KD/env-seen" \
  && echo "PASS no password in the command line of keytool, jarsigner or apksigner, or of lsk-sign.py: they get them in their environment" \
  || { echo "FAIL a password in a command line, or none in the environment: $(grep -c . "$KD/cmdlines" 2>/dev/null) lines"; fails=$((fails + 1)); }
B2="$KD/loose/x.aab"; mkaab "$B2"
out="$(HOME="$T/home" JAVA_HOME="$KD/jdk" LSK_STORE_PASS="$SP2" bash -x "$CLI" sign "$B2" ks="$KD/ec.p12" </dev/null 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == *"signed: $KD/loose/x-signed.aab"* && "$out" == *"+ exec python3"* && "$out" != *"$SP2"* ]] \
  && ! grep -qF -e "$SP1" -e "$KP1" -e "$SP2" -e "$BADS" -e "$BADK" "$KD/all-out" \
  && echo "PASS no password in any output, nor in bash -x's trace of lsk-client.sh sign" \
  || { echo "FAIL a password in the output or the trace (exit $rc)"; fails=$((fails + 1)); }
out="$(L "$T/bin" --help 2>&1)"; out2="$(L "$T/bin" sign </dev/null 2>&1)"; rc2=$?
[[ "$out" == *"lsk-client.sh sign <file.aab|file.apk>"* && "$out" == *"lsk-client.sh release <local-dir>"* && $rc2 == 2 \
   && "$out2" == "usage: lsk-client.sh sign "* ]] \
  && echo "PASS --help names sign and release; sign needs no SERVER set up (no words: its usage, exit 2)" \
  || { echo "FAIL sign in --help, or sign without setup (exit $rc2): $out2"; fails=$((fails + 1)); }
[[ ! -s "$T/bin/ssh.calls" ]] && echo "PASS sign: no SERVER contacted" || { echo "FAIL sign reached ssh: $(cat "$T/bin/ssh.calls")"; fails=$((fails + 1)); }

# release: push, the build (bundleRelease by default), pull, then each unsigned release bundle signed under signed/
R="$KD/relproj"; RO="$R/.lsk/out/20261210-101010-gradle-42"; PF="$KD/pulled"; mkdir -p "$R"; : > "$R/gradlew"
printf 'storeFile=%s\nstorePassword=%s\nkeyAlias=upload\nkeyPassword=%s\n' "$KD/proj/upload.jks" "$SP1" "$KP1" > "$R/signing.properties"
PO="$PF/relproj/app/build/outputs"
mkdir -p "$PO/bundle/release" "$PO/mapping/release" "$PO/native-debug-symbols/release" "$PO/apk/debug"
mkaab "$PO/bundle/release/app-release.aab"; echo "com.example.A -> a:" > "$PO/mapping/release/mapping.txt"
mkaab "$PO/native-debug-symbols/release/native-debug-symbols.zip"; echo "the job's log" > "$PF/job.log"
: > "$T/bin/ssh.calls"
out="$(RSYNC_PULL_FROM="$PF" S release "$R")"; rc=$?
[[ $rc == 0 && "$(tail -1 "$T/bin/ssh.calls")" == *" gradle relproj bundleRelease" \
   && "$out" == *"signed: $RO/signed/app-release-signed.aab ("*" cert sha256=$F1"* \
   && "$out" == *"mapping: $RO/relproj/app/build/outputs/mapping/release/mapping.txt ("* \
   && "$out" == *"native symbols: $RO/relproj/app/build/outputs/native-debug-symbols/release/native-debug-symbols.zip ("* \
   && "$("$JS" -verify "$RO/signed/app-release-signed.aab" 2>&1)" == *"jar verified"* ]] \
  && echo "PASS release: bundleRelease on the SERVER, the unsigned bundle pulled and signed here; mapping.txt and symbols named" \
  || { echo "FAIL release (exit $rc): $out"; fails=$((fails + 1)); }
# What the SERVER sends is data: a key and its signing.properties it put beside the bundle, or in a project root of its
# own (a gradlew) under the results, never sign. release takes the CLIENT's project's key; so does sign of a pulled
# file (the search starts above .lsk/); under $LSK_OUT (a folder named as a job id) there is no project: ks= or props=
SPX="Lsk-Srv-$RANDOM$RANDOM"; PH="$KD/pulled-hostile"; cp -R "$PF" "$PH"
LSK_T_SP="$SPX" "$KT" -genkeypair -keystore "$KD/srv.p12" -storetype PKCS12 -storepass:env LSK_T_SP -alias srv -keyalg RSA \
  -keysize 2048 -dname CN=lsk-test-srv -validity 10000 >/dev/null 2>&1
for p in "$PH/relproj" "$PH/relproj/app/build/outputs/bundle/release"; do
  cp "$KD/srv.p12" "$p/srv.p12"; : > "$p/gradlew"
  printf 'storeFile=srv.p12\nstorePassword=%s\nkeyAlias=srv\nkeyPassword=%s\n' "$SPX" "$SPX" > "$p/signing.properties"
done
rm -rf "$R/.lsk"; out="$(RSYNC_PULL_FROM="$PH" S release "$R")"; rc=$?
out2="$(S sign "$RO/relproj/app/build/outputs/bundle/release/app-release.aab" out="$KD/o2")"; rc2=$?
LO="$KD/outroot/relproj/20261210-101010-gradle-42"; mkdir -p "$LO"; cp -R "$PH/." "$LO/"
out3="$(S sign "$LO/relproj/app/build/outputs/bundle/release/app-release.aab")"; rc3=$?
[[ $rc == 0 && "$out" == *"signed: $RO/signed/app-release-signed.aab ("*" cert sha256=$F1"* && $rc2 == 0 && "$out2" == *" cert sha256=$F1" \
   && $rc3 == 1 && "$out3" == "no key found: $LO/relproj/app/build/outputs/bundle/release is in no project"* && ! -e "$LO/signed" \
   && ! -e "${LO}/relproj/app/build/outputs/bundle/release/app-release-signed.aab" ]] \
  && echo "PASS a key and signing.properties the SERVER put in the results never sign: release and sign take the project's own; under LSK_OUT, none" \
  || { echo "FAIL a key from the results ($rc, $rc2, $rc3): $out | $out2 | $out3"; fails=$((fails + 1)); }
# results pulled by hand into the project (pull _out/<id> ./out, the usage's own example): a signing.properties and
# key the SERVER put there, beside the bundle and in each folder up to ./out, never sign; sign looks only in the
# project's root and its app/. A project with no key of its own: refused, nothing signed
PP="$KD/pulled-props"; cp -R "$PF" "$PP"; NP="$KD/nokeyproj"; mkdir -p "$NP"; : > "$NP/gradlew"
for p in "$PP" "$PP/relproj" "$PP/relproj/app" "$PP/relproj/app/build/outputs/bundle/release"; do
  cp "$KD/srv.p12" "$p/srv.p12"
  printf 'storeFile=srv.p12\nstorePassword=%s\nkeyAlias=srv\nkeyPassword=%s\n' "$SPX" "$SPX" > "$p/signing.properties"
done
PB=out/relproj/app/build/outputs/bundle/release/app-release.aab
rm -rf "$R/out"; out="$(cd "$R" && RSYNC_PULL_FROM="$PP" S pull _out/20261210-101010-gradle-42 ./out && S sign "$PB")"; rc=$?
out2="$(cd "$NP" && RSYNC_PULL_FROM="$PP" S pull _out/20261210-101010-gradle-42 ./out && S sign "$PB")"; rc2=$?
FX="$(fp "$SPX" "$KD/srv.p12" srv)"
[[ $rc == 0 && "$out" == *"signed: ${PB%.aab}-signed.aab ("*" cert sha256=$F1" && -f "$R/${PB%.aab}-signed.aab" \
   && $rc2 == 1 && "$out2" == *"no key found: no signing.properties or keystore.properties in $NP (its root) or its app/: give ks=<keystore>"* \
   && ! -e "$NP/${PB%.aab}-signed.aab" ]] \
  && echo "PASS sign of results pulled into the project (pull _out/<id> ./out): the SERVER's signing.properties and key there never sign; the project's root does, or nothing" \
  || { echo "FAIL sign of results pulled into ./out ($rc, $rc2; the project's key $F1, the SERVER's $FX): $out | $out2"; fails=$((fails + 1)); }
# belt and braces: a pull through _out leaves .lsk-pulled in the folder it fills (no other pull does); the project
# search starts above that folder, past a gradlew the SERVER put there, and a keystore or properties file in it or
# below it is refused (exit 2), whether ks=, props= or a storeFile names it
for p in "$PP/relproj" "$PP/relproj/app/build/outputs/bundle/release"; do : > "$p/gradlew"; done
P2="$R/out2/${PB#out/}"; SG2="$KD/sgproj"; mkdir -p "$SG2"; : > "$SG2/gradlew"; rm -rf "$R/out2" "$KD/o-pulled" "$KD/ws-pull"
printf 'storeFile=%s\nstorePassword=%s\nkeyAlias=srv\nkeyPassword=%s\n' "$R/out2/relproj/srv.p12" "$SPX" "$SPX" > "$SG2/signing.properties"
out="$(cd "$R" && RSYNC_PULL_FROM="$PP" S pull _out/20261210-101010-gradle-42 ./out2 && S sign "$P2")"; rc=$?
out2="$(LSK_STORE_PASS="$SPX" S sign "$P2" ks="$R/out2/relproj/srv.p12" out="$KD/o-pulled")"; rc2=$?
out3="$(S sign "$P2" props="$R/out2/signing.properties" out="$KD/o-pulled")"; rc3=$?
out4="$(S sign "$P2" project="$SG2" out="$KD/o-pulled")"; rc4=$?
out5="$(S pull wt/app/build "$KD/ws-pull")"; rc5=$?
NOT="which holds what a pull of the SERVER's results brought (.lsk-pulled, .lsk/ or a job's folder), and what the SERVER sends never signs"
[[ $rc == 0 && "$out" == *"signed: ${P2%.aab}-signed.aab ("*" cert sha256=$F1" && -f "$R/out2/.lsk-pulled" \
   && $rc2 == 2 && "$out2" == "no key taken from pulled results: ks=$R/out2/relproj/srv.p12 is in $R/out2, $NOT"* \
   && $rc3 == 2 && "$out3" == "no key taken from pulled results: props=$R/out2/signing.properties is in $R/out2, $NOT"* \
   && $rc4 == 2 && "$out4" == "no key taken from pulled results: $R/out2/relproj/srv.p12 (storeFile in $SG2/signing.properties) is in $R/out2, $NOT"* \
   && $rc5 == 0 && -e "$KD/ws-pull/from-dir" && ! -e "$KD/ws-pull/.lsk-pulled" && -z "$(ls -A "$KD/o-pulled" 2>/dev/null)" ]] \
  && echo "PASS pull of _out leaves .lsk-pulled (no other pull does): the key search starts above it, past a gradlew the SERVER put there; a key or properties file in it is refused (ks=, props=, a storeFile)" \
  || { echo "FAIL .lsk-pulled ($rc, $rc2, $rc3, $rc4, $rc5; the project's key $F1): $out | $out2 | $out3 | $out4 | $(ls -A "$R/out2" "$KD/ws-pull" 2>&1 | tr '\n' ' ')"; fails=$((fails + 1)); }
rm -rf "$R/out" "$R/out2"
rm -rf "$R/.lsk"; : > "$T/bin/ssh.calls"
out="$(RSYNC_PULL_FROM="$PF" LSK_STORE_PASS="$SP1" LSK_KEY_PASS="$KP1" S --full release "$R" relproj2 :app:bundleRelease \
       ks="$KD/proj/upload.jks" alias=upload)"; rc=$?   # --full: the whole answer, as at a terminal
out2="$(S release "$R" bundleRelease)"; rc2=$?
[[ $rc == 0 && "$(cat "$T/bin/ssh.calls")" == *" gradle relproj2 :app:bundleRelease" && "$(cat "$T/bin/ssh.calls")" != *"ks="* \
   && "$out" == *"signed: $RO/signed/app-release-signed.aab ("* && $rc2 == 2 && "$out2" == "release: bundleRelease is a Gradle task"* \
   && "$(grep -cv ' ping$' "$T/bin/ssh.calls")" == 1 && "$(grep -c ' ping$' "$T/bin/ssh.calls")" == 1 && ! -e "$T/bin/pass.seen" ]] \
  && echo "PASS release --full <dir> <project> <task> ks= alias=: the key's words, and LSK_STORE_PASS in ssh's and rsync's environment, stay here; a bare task where the project goes is refused" \
  || { echo "FAIL release with a project and a task ($rc, $rc2): $out | $out2"; fails=$((fails + 1)); }
# a release build that wanted the key: AGP's words, or the JVM's, only in the pulled errors.txt
PE="$KD/pulled-fail"; mkdir -p "$PE"; n=0
for why in "> Keystore file '/home/u/lsk/ws/a/relproj/app/upload.jks' not found for signing config 'release'." \
           "> Keystore file not set for signing config release" \
           '> SigningConfig "release" is missing required property "storePassword".' \
           "> /home/u/lsk/ws/a/relproj/signing.properties (No such file or directory)"; do
  printf '%s\n' "> Task :app:validateSigningRelease FAILED" "* What went wrong:" "Execution failed for task ':app:x'." "$why" > "$PE/errors.txt"
  rm -rf "$R/.lsk"; out="$(RSYNC_PULL_FROM="$PE" S release "$R" relproj :app:bundleRelease r-signing-fail)"; rc=$?
  [[ $rc == 1 && "$out" == *"hint: the release build on srv-lsk wanted the upload key or its properties file"* && "$out" != *"signed:"* ]] && n=$((n + 1))
done
printf '%s\n' "e: file:///p/A.kt:1:1 Unresolved reference 'x'." > "$PE/errors.txt"
rm -rf "$R/.lsk"; out="$(RSYNC_PULL_FROM="$PE" S release "$R" relproj :app:bundleRelease r-signing-fail)"; rc=$?
[[ $n == 4 && $rc == 1 && "$out" != *"hint:"* ]] \
  && echo "PASS release: a build that wanted the key (4 ways AGP or the JVM says it, in the pulled errors.txt): exit 1 and a hint; another failure: none" \
  || { echo "FAIL release signing hint ($n of 4; other failure: exit $rc): $out"; fails=$((fails + 1)); }
PN="$KD/pulled-none"; mkdir -p "$PN"; echo "the job's log" > "$PN/job.log"
rm -rf "$R/.lsk"; out="$(RSYNC_PULL_FROM="$PN" S release "$R")"; rc=$?
[[ $rc == 1 && "$out" == *"release: the build passed but brought back no release .aab or .apk"* ]] \
  && echo "PASS release: a build that brought back no release package (up to date): exit 1, said why" \
  || { echo "FAIL release, nothing back (exit $rc): $out"; fails=$((fails + 1)); }
# the results are where this CLIENT pulled them (the job id it checked): a "LOCAL results:" line of the SERVER's answer
# names no folder to sign in
V="$KD/victim"; mkdir -p "$V/app/build/outputs/bundle/release"; mkaab "$V/app/build/outputs/bundle/release/app-release.aab"
rm -rf "$R/.lsk"; out="$(R_VICTIM="$V" S release "$R" relproj :app:bundleRelease r-local-line)"; rc=$?
[[ $rc == 1 && "$out" == *"release: no results came back from srv-lsk (no job id this CLIENT could check and pull): nothing to sign" \
   && ! -e "$V/signed" && "$out" != *"signed:"* ]] \
  && echo "PASS release: a LOCAL results: line in the SERVER's answer (its job id not one this CLIENT pulls) is not where it signs: exit 1" \
  || { echo "FAIL release, the answer's LOCAL results: line (exit $rc): $out"; fails=$((fails + 1)); }
# a link from the SERVER sends no signed file elsewhere: release pulls with --no-links (the link stays behind);
# lsk-sign.py refuses results whose signed/ is a link; sign writes its output never through a link
OUTS="$KD/outside"; mkdir -p "$OUTS"; PL="$KD/pulled-link"; cp -R "$PF" "$PL"; ln -s "$OUTS" "$PL/signed"
rm -rf "$R/.lsk"; : > "$T/bin/rsync.calls"; out="$(RSYNC_PULL_FROM="$PL" S release "$R")"; rc=$?
RL="$KD/res-link"; cp -R "$PL" "$RL"
out2="$(JAVA_HOME="$KD/jdk" python3 -I "$(dirname "$CLI")/lsk-sign.py" release "$RL" "$R" </dev/null 2>&1)"; rc2=$?
C3="$KD/loose/c.aab"; mkaab "$C3"; ln -s "$OUTS/c.aab" "$KD/loose/c-signed.aab"
out3="$(LSK_STORE_PASS="$SP2" S sign "$C3" ks="$KD/ec.p12")"; rc3=$?
out4="$(LSK_STORE_PASS="$SP2" S sign "$C3" ks="$KD/ec.p12" again)"; rc4=$?
[[ $rc == 0 && "$out" == *"signed: $RO/signed/app-release-signed.aab ("* && -d "$RO/signed" && ! -L "$RO/signed" \
   && "$(grep -F ':_out/' "$T/bin/rsync.calls")" == *"--no-links"* \
   && $rc2 == 1 && "$out2" == "release: $RL/signed (its signed/ folder) is a link or no folder: nothing signed"* \
   && $rc3 == 2 && "$out3" == "$KD/loose/c-signed.aab exists: again replaces it" \
   && $rc4 == 0 && -f "$KD/loose/c-signed.aab" && ! -L "$KD/loose/c-signed.aab" && -z "$(ls -A "$OUTS")" ]] \
  && echo "PASS a link sends no signed file elsewhere: release pulls with --no-links, refuses a linked signed/; sign replaces a link at its output's name, never writes through it" \
  || { echo "FAIL links ($rc, $rc2, $rc3, $rc4): $out | $out2 | $out3 | $out4 | outside: $(ls -A "$OUTS")"; fails=$((fails + 1)); }
# a bundle the build signed itself (the key was on the SERVER): with the upload key, it passes; with another, exit 1
PSG="$KD/pulled-signed"; cp -R "$PF" "$PSG"; PB="$PSG/relproj/app/build/outputs/bundle/release/app-release.aab"; mkaab "$KD/u.aab"
RB="$RO/relproj/app/build/outputs/bundle/release/app-release.aab"
LSK_T_SP="$SP2" "$JS" -keystore "$KD/ec.p12" -storepass:env LSK_T_SP -signedjar "$PB" "$KD/u.aab" ec >/dev/null 2>&1
rm -rf "$R/.lsk"; out="$(RSYNC_PULL_FROM="$PSG" S release "$R")"; rc=$?
LSK_T_SP="$SP1" LSK_T_KP="$KP1" "$JS" -keystore "$KD/proj/upload.jks" -storepass:env LSK_T_SP -keypass:env LSK_T_KP \
  -signedjar "$PB" "$KD/u.aab" upload >/dev/null 2>&1
rm -rf "$R/.lsk"; out2="$(RSYNC_PULL_FROM="$PSG" S release "$R")"; rc2=$?
[[ $rc == 1 && "$out" == *"release: $RB came back signed, but not with the upload key: verify failed: the bundle's signer ($F2) is not upload ($F1); lsk-client.sh sign $RB again signs it with the upload key" \
   && "$out" != *"signed: "* && $rc2 == 0 \
   && "$out2" == *"release: signed by the build already, with the upload key upload (not signed again): $RB cert sha256=$F1"* ]] \
  && echo "PASS release: a bundle signed by the build is checked: the upload key's passes (exit 0), another key's fails (exit 1, sign ... again)" \
  || { echo "FAIL a bundle signed by the build ($rc, $rc2): $out | $out2"; fails=$((fails + 1)); }
# signing words never reach the SERVER: AGP's injected signing properties, keys that name a password, a keystore or an
# alias, the key's own words in another case: refused (exit 2) before anything is sent, the value never shown
: > "$T/bin/ssh.calls"; : > "$T/bin/rsync.calls"; n=0; bad=""
for w in "-Pandroid.injected.signing.store.password=$SPX" "-PANDROID.INJECTED.SIGNING.KEY.ALIAS=srv" "KS=$KD/srv.p12" \
         "storepass=$SPX" "Keypass=$SPX" "env=STORE_PASSWORD=$SPX" "-PstoreFile=$KD/srv.p12" "Alias=srv" \
         "-PMYAPP_STORE_PWD=$SPX" "-Psigning.pw=$SPX" "-Pupload_secret=$SPX"; do
  out="$(S release "$R" relproj :app:bundleRelease "$w")"; rc=$?
  if [[ $rc == 2 && "$out" == *"release: "*" is refused: it would take signing material to the SERVER, which logs every word."* \
        && "$out" != *"$SPX"* && "$out" != *"$KD/srv.p12"* ]]; then n=$((n + 1)); else bad+="$w ($rc): $out | "; fi
done
# over LSK_TRANSPORT=http every word is posted as it is: release and sign are refused before any is
mkdir -p "$KD/httpbin"; printf '#!/usr/bin/env bash\necho "$*" >> "%s/curl.calls"\n' "$KD" > "$KD/httpbin/curl"; chmod +x "$KD/httpbin/curl"
out2="$(HOME="$T/home" PATH="$KD/httpbin:$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_TRANSPORT=http LSK_SERVER=http://10.9.9.9:8765 \
        LSK_TOKEN=t bash "$CLI" release "$R" ks="$KD/proj/upload.jks" </dev/null 2>&1)"; rc2=$?
[[ $n == 11 && ! -s "$T/bin/rsync.calls" && "$(cat "$T/bin/ssh.calls")" != *gradle* \
   && $rc2 == 2 && "$out2" == "release needs the SSH transport (unset LSK_TRANSPORT)"* && ! -e "$KD/curl.calls" ]] \
  && echo "PASS release: signing words (injected signing properties, a key part naming a secret: STORE_PWD, signing.pw, upload_secret; keystores, KS= in any case) refused before anything is sent; over http, release is refused" \
  || { echo "FAIL signing words ($n of 11; http: $rc2): $bad | $out2"; fails=$((fails + 1)); }
# the reader of lsk-sign.py's output leaves (| head): no traceback, exit 141 as SIGPIPE; the file signed before that
# is whole, its work folder gone
C5="$KD/loose/e.aab"; mkaab "$C5"
out="$(JAVA_HOME="$KD/jdk" LSK_STORE_PASS="$SP2" python3 -I - "$(dirname "$CLI")/lsk-sign.py" "$C5" "$KD/ec.p12" <<'PYEOF'
import os, subprocess, sys
r, w = os.pipe(); os.close(r)
p = subprocess.run([sys.executable, "-I", sys.argv[1], "sign", sys.argv[2], "ks=" + sys.argv[3]], stdout=w,
                   stderr=subprocess.PIPE, stdin=subprocess.DEVNULL)
os.close(w); print(p.returncode); sys.stdout.write(p.stderr.decode("utf-8", "replace"))
PYEOF
)"
[[ "$out" == 141 && -f "$KD/loose/e-signed.aab" && -z "$(find "$KD/loose" -name '.lsk-sign-*')" ]] \
   && "$JS" -verify "$KD/loose/e-signed.aab" >/dev/null 2>&1 \
  && echo "PASS lsk-sign.py whose reader left (| head): no traceback, exit 141; the file it signed is whole, its work folder gone" \
  || { echo "FAIL lsk-sign.py, a closed output: $out | $(ls -a "$KD/loose")"; fails=$((fails + 1)); }
# the passwords reach no SERVER lookup either: with no LSK_ADDR, the cached address's shared connection (ssh -O check);
# with none (LSK_SSH_REUSE=0) and a slow link, ssh-keyscan twice and nc; lsk-sign.py still gets them
NA=(env -u LSK_ADDR HOME="$T/home" PATH="$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_ALIAS=srv-lsk LSK_USER=u
    LSK_SSH_KEY="$T/home/.ssh/none" JAVA_HOME="$KD/jdk" RSYNC_PULL_FROM="$PF" LSK_STORE_PASS="$SP1" LSK_KEY_PASS="$KP1")
rm -f "$T/bin/pass.seen"; : > "$T/bin/keyscan.calls"; : > "$T/bin/mux.calls"; mkdir -p "$T/home/.cache/lsk"
printf '10.9.9.9\n' > "$T/home/.cache/lsk/srv-lsk.addr"
rm -rf "$R/.lsk"; out="$("${NA[@]}" bash "$CLI" release "$R" ks="$KD/proj/upload.jks" alias=upload </dev/null 2>&1)"; rc=$?
rm -rf "$R/.lsk"; out2="$("${NA[@]}" LSK_SSH_REUSE=0 KEYSCAN_SLOW=1 bash "$CLI" release "$R" ks="$KD/proj/upload.jks" alias=upload \
                       </dev/null 2>&1)"; rc2=$?
[[ $rc == 0 && "$out" == *"signed: $RO/signed/app-release-signed.aab ("* && $rc2 == 0 && "$out2" == *"signed: $RO/signed/"* \
   && "$(head -1 "$T/bin/mux.calls")" == "1 u@10.9.9.9" && "$(grep -c -- '-T 12' "$T/bin/keyscan.calls")" == 1 \
   && ! -e "$T/bin/pass.seen" ]] \
  && echo "PASS release with no LSK_ADDR: LSK_STORE_PASS and LSK_KEY_PASS reach no ssh -O check, ssh-keyscan, nc, ssh or rsync; lsk-sign.py gets them" \
  || { echo "FAIL the passwords in the SERVER lookup ($rc, $rc2; seen by: $(tr '\n' ' ' < "$T/bin/pass.seen" 2>/dev/null)): $out | $out2"; fails=$((fails + 1)); }
# LSK_OUT: the results, and so the signed bundle, under $LSK_OUT/<the project pushed>/<id>/ (the project's name from
# the build's subshell); a property that only holds "pass" in a word (compassVersion, bypass) is sent as it is; sign over
# http signs here, as on SSH (nothing is posted)
: > "$T/bin/ssh.calls"; LO2="$KD/lskout/relproj2/20261210-101010-gradle-42"
out="$(LSK_OUT="$KD/lskout" RSYNC_PULL_FROM="$PF" S release "$R" relproj2 -PcompassVersion=1 -Pbypass=1 :app:bundleRelease)"; rc=$?
out2="$(HOME="$T/home" PATH="$KD/httpbin:$T/bin:$PATH" LSK_CONF="$T/none.conf" LSK_TRANSPORT=http LSK_SERVER=http://10.9.9.9:8765 \
        LSK_TOKEN=t bash "$CLI" sign "$KD/loose/none.aab" </dev/null 2>&1)"; rc2=$?
[[ $rc == 0 && "$out" == *"signed: $LO2/signed/app-release-signed.aab ("*" cert sha256=$F1"* && -f "$LO2/signed/app-release-signed.aab" \
   && "$(cat "$T/bin/ssh.calls")" == *"gradle relproj2 -PcompassVersion=1 -Pbypass=1 :app:bundleRelease" \
   && $rc2 == 2 && "$out2" == "no such file: $KD/loose/none.aab" && ! -e "$KD/curl.calls" ]] \
  && echo "PASS release with LSK_OUT: signed under \$LSK_OUT/<project>/<id>/signed/; -PcompassVersion= and -Pbypass= sent; sign over http stays here" \
  || { echo "FAIL release with LSK_OUT, a pass-like word, sign over http ($rc, $rc2): $out | $out2 | ssh: $(tail -2 "$T/bin/ssh.calls") | curl: $(cat "$KD/curl.calls" 2>/dev/null)"; fails=$((fails + 1)); }
# again is the CLIENT's word (no Gradle task); out= and project= are sign's: refused before anything is sent; a release
# with no mapping.txt says so; the up-to-date line promises no signed copy
PW="$KD/pulled-nomap"; cp -R "$PF" "$PW"; rm -rf "$PW/relproj/app/build/outputs/mapping"
: > "$T/bin/ssh.calls"; : > "$T/bin/rsync.calls"
rm -rf "$R/.lsk"; out="$(RSYNC_PULL_FROM="$PW" S release "$R" relproj :app:bundleRelease Again)"; rc=$?
out2="$(S release "$R" out="$KD/o4")"; rc2=$?; out3="$(S release "$R" relproj project=x)"; rc3=$?; calls="$(cat "$T/bin/ssh.calls")"
rm -rf "$R/.lsk"; out4="$(RSYNC_PULL_FROM="$PN" S release "$R")"
[[ $rc == 0 && "$calls" == *" gradle relproj :app:bundleRelease" && "$out" == *"signed: $RO/signed/"* \
   && "$out" == *"warning: no mapping.txt came back with this release"* && $rc2 == 2 && "$out2" == "release: out= is sign's word"* \
   && $rc3 == 2 && "$out3" == "release: project= is sign's word"* && "$(grep -cv ' ping$' <<<"$calls")" == 1 \
   && "$(grep -c ' ping$' <<<"$calls")" == 1 \
   && "$out4" == *"lsk-client.sh sign <that job's .aab> signs it"* && "$out4" != *"signed copy"* ]] \
  && echo "PASS release: again stays here (no task), out= and project= refused before sending; no mapping.txt warned; up to date: sign the earlier .aab" \
  || { echo "FAIL release's own words ($rc, $rc2, $rc3): $out | $out2 | $out3 | $out4"; fails=$((fails + 1)); }
# sign: an output over an input of the same command, or two inputs into one output, refused before any key is read
mkdir -p "$KD/d1" "$KD/d2"; mkaab "$KD/d1/x.aab"; mkaab "$KD/d2/x.aab"; mkaab "$KD/d1/x-signed.aab"
out="$(S sign "$KD/d1/x.aab" "$KD/d1/x-signed.aab" again ks="$KD/ec.p12")"; rc=$?
out2="$(S sign "$KD/d1/x.aab" "$KD/d2/x.aab" out="$KD/o3" ks="$KD/ec.p12")"; rc2=$?
[[ $rc == 2 && "$out" == "$KD/d1/x-signed.aab would be written over an input of this command: sign them one at a time" \
   && $rc2 == 2 && "$out2" == "two inputs would both be signed into $KD/o3/x-signed.aab: sign them one at a time, or into out= folders of their own" \
   && ! -e "$KD/o3" && "$(names "$KD/d1/x-signed.aab")" == "BundleConfig.pb base/dex/classes.dex base/manifest/AndroidManifest.xml" ]] \
  && echo "PASS sign: an output over another input, or two inputs into one output, refused (exit 2), nothing written" \
  || { echo "FAIL sign collisions ($rc, $rc2): $out | $out2"; fails=$((fails + 1)); }
# lsk-sign.py itself: its usage (also under -OO), a password asked only with no echo, every password masked however short
out="$(python3 -I "$(dirname "$CLI")/lsk-sign.py" 2>&1)"; rc=$?; out2="$(python3 -I -OO "$(dirname "$CLI")/lsk-sign.py" 2>&1)"; rc2=$?
out3="$(python3 -I -B - "$(dirname "$CLI")/lsk-sign.py" <<'EOF'
import getpass, importlib.util, os, sys, warnings
spec = importlib.util.spec_from_file_location("lsksign", sys.argv[1]); m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
sys.stdin.isatty = lambda: True
real_open = os.open
def no_tty(p, *a):
    if p == "/dev/tty":
        raise OSError(6, "No such device or address")
    return real_open(p, *a)
os.open = no_tty
r1 = m.ask("p: ")                                  # no /dev/tty: None, getpass never called
os.open = real_open
def echoing(prompt, stream=None):                  # getpass when it cannot turn echo off
    warnings.warn("Can not control echo on the terminal.", getpass.GetPassWarning)
    return "typed-with-echo"
getpass.getpass = echoing
os.open = lambda p, *a: real_open("/dev/null", os.O_RDWR) if p == "/dev/tty" else real_open(p, *a)
r2 = m.ask("p: ")
m.SECRETS[:] = ["ab", "abcdef7"]
print(r1, r2, m.mask("x abcdef7 ab y"))
EOF
)"
[[ $rc == 2 && "$out" == "  lsk-sign.py sign <file.aab|file.apk>..."* && "$out" == *"lsk-sign.py release <results-dir>"* && $rc2 == 2 \
   && "$out2" == "$out" && "$out3" == "None None x *** *** y" ]] \
  && echo "PASS lsk-sign.py: its usage (also -OO); no password read without /dev/tty or with echo; short passwords masked too" \
  || { echo "FAIL lsk-sign.py usage, ask, mask ($rc, $rc2): $out | $out2 | $out3"; fails=$((fails + 1)); }
fi

# ---- M-1: every answer a session reads within its cap (answer-caps.tsv: one row, one check) ----------------------
# The long answers are the fake ssh's (above); status and jobs are the real lsk-job's, in a home of their own with stub
# SDK tools (4 AVDs, 6 packages) and 30 finished jobs. Counted as a session's Bash tool gets them: stdout and stderr.
RJ="$T/realjob"; mkdir -p "$RJ/home" "$RJ/lsk/jobs" "$RJ/sdk/emulator" "$RJ/sdk/platform-tools" "$RJ/avd" "$RJ/boxtmp"
printf '#!/usr/bin/env bash\n[[ "$*" == -list-avds ]] && { printf "%%s\\n" e2e_api34 e2e_api35_tablet ui_api33_playstore perf_api36; exit 0; }\nexit 1\n' \
  > "$RJ/sdk/emulator/emulator"
printf '#!/usr/bin/env bash\ncase "$*" in devices|*" devices") echo "List of devices attached"; echo;; start-server|kill-server) ;; *) exit 1;; esac\n' \
  > "$RJ/sdk/platform-tools/adb"
chmod 755 "$RJ/sdk/emulator/emulator" "$RJ/sdk/platform-tools/adb"
for p in platforms/android-34 platforms/android-35 platforms/android-36 build-tools/34.0.0 build-tools/35.0.0 build-tools/36.0.0; do
  mkdir -p "$RJ/sdk/$p"; : > "$RJ/sdk/$p/package.xml"; done
printf 'ANDROID_HOME=%s/sdk\nANDROID_AVD_HOME=%s/avd\nLSK_BOX_TMP_ROOT=%s/boxtmp\nLSK_HOLD=off\n' "$RJ" "$RJ" "$RJ" > "$RJ/lsk.conf"
python3 -I - "$RJ/lsk/jobs" <<'EOF'
import json, sys, time
for i in range(30):          # what jobs lists at most: a CLIENT's 30 newest records, as long as real ones get
    jid = f"20261210-1{i:02d}000-{['gradle', 'test', 'instrument'][i % 3]}-{4000 + i}"
    cmd = [["gradle", "bigapp", ":app:assembleDebug", ":app:testDebugUnitTest", "--tests", "com.example.feature.*"],
           ["test", "bigapp", "e2e_api34", "install=replace", ":app:connectedDebugAndroidTest",
            "-Pandroid.testInstrumentationRunnerArguments.class=com.example.feature2.Screen2Test"],
           ["device", "e2e_api34", "instrument", "com.example.test/androidx.test.runner.AndroidJUnitRunner",
            "class=com.example.feature2.Screen2Test"]][i % 3]
    summary = [f"exit=0 131s tests=212 failed=0 uptodate=40 sha256=7d32956e5664,9f86d0818846",
               f"exit=1 250s tests=200 failed=3 sha256=7d32956e5664,9f86d0818846",
               f"adb_exit=0 tests=200 failed=0 skipped=2 sha256=7d32956e5664,9f86d0818846"][i % 3]
    # each a session's (M-8): one of 8 characters (a Claude Code session's), one of 32 (the most a label has)
    json.dump({"id": jid, "peer": "a", "who": "a", "cmd": cmd, "pid": 1, "start": time.time(), "status": "pass" if i % 3 != 1 else "fail",
               "end": time.time(), "summary": summary, "owner": ["0123abcd", "x" * 32][i % 2]}, open(f"{sys.argv[1]}/{jid}.json", "w"))
EOF
# M-13: results sync against the real lsk-job: a failed test of session crowd-1 behind 10 screenshots of it, which
# alone fill jobs owner=crowd-1: jobs owner=crowd-1 kind=... still lists it, and only it is pulled
python3 -I - "$RJ/lsk/jobs" <<'EOF'
import json, sys, time
def rec(jid, cmd, status, summary):
    json.dump({"id": jid, "peer": "a", "who": "a", "cmd": cmd, "pid": 1, "start": time.time(), "status": status,
               "end": time.time(), "summary": summary, "owner": "crowd-1"}, open(f"{sys.argv[1]}/{jid}.json", "w"))
rec("20261211-100000-test-5000", ["test", "crowdapp", "e2e_api34"], "fail", "exit=1 9s tests=4 failed=1")
for i in range(10):
    rec(f"20261211-1001{i:02d}-screenshot-{5001 + i}", ["device", "e2e_api34", "screenshot"], "pass", "exit=0")
EOF
mkdir -p "$T/crowdapp"; C ping >/dev/null 2>&1
out="$(cd "$T/crowdapp" && LSK_OUT="$T/crowdout" LSK_OWNER=crowd-1 REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" \
       C results sync 2>&1)"; rc=$?
o2="$(LSK_OWNER=crowd-1 REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C jobs mine 2>&1)"
rm -f "$RJ"/lsk/jobs/20261211-*.json
if [[ $rc == 0 && "$out" == "results: 1 pulled, 0 failed to pull" && -d "$T/crowdout/crowdapp/20261211-100000-test-5000" \
      && "$(grep -vc '^#' "$T/crowdout/index.tsv")" == 1 && "$o2" != *test-5000* && "$(wc -l <<<"$o2")" == 10 ]]
then echo "PASS M-13: results sync, the real lsk-job: a test behind 10 screenshots of its session (all jobs mine lists) still comes, alone"
else echo "FAIL M-13: sync behind screenshots (exit $rc): $out | $(cat "$T/crowdout/index.tsv" 2>&1 | tail -2)"; fails=$((fails + 1)); fi
# The project these answers push is a git project as a session's is: git ignores its local Claude settings and its
# release bundles, so push names them (Step 1.7: one line of each push answer). bigign: 40 files git ignores, with long
# names, ten of them in its .lskinclude: each line names a few, in about 160 characters.
for p in bigapp bigign; do
  mkdir -p "$T/$p/.claude" "$T/$p/app/release"; echo x > "$T/$p/gradlew"; echo '{}' > "$T/$p/.claude/settings.json"
  echo 'plugins { }' > "$T/$p/app/build.gradle.kts"
  printf '%s\n' build/ .gradle/ local.properties .lsk/ .claude/settings.local.json app/release/ '*.tmp' > "$T/$p/.gitignore"
  echo '{}' > "$T/$p/.claude/settings.local.json"; echo aab > "$T/$p/app/release/app-release.aab"
  { "${G[@]}" -C "$T/$p" init -q && "${G[@]}" -C "$T/$p" add gradlew .gitignore .claude/settings.json app/build.gradle.kts \
    && "${G[@]}" -C "$T/$p" commit -qm one; } >/dev/null 2>&1
done
for i in $(seq 10 49); do echo t > "$T/bigign/app/generated-by-a-tool-with-a-long-name-file-$i.tmp"; done
echo 'app/generated-by-a-tool-with-a-long-name-file-1?.tmp' > "$T/bigign/.lskinclude"   # sends ten of them: a line more
# state while a test runs (M-5, M-6): the real lsk-job's, in a home of its own: an instrument job that runs (its
# progress file: every text at the length lsk-job cuts it to, the test that runs now 120 characters, the most it
# shows), its AVD, and the most ended jobs state lists (RECENT_MAX, 10), each with words and summary as long as shown
RS="$T/realstate"; mkdir -p "$RS/home" "$RS/lsk/jobs" "$RS/lsk/emus" "$RS/avd" "$RS/boxtmp"; cp -r "$RJ/sdk" "$RS/sdk"
sed "s#$RJ#$RS#g" "$RJ/lsk.conf" > "$RS/lsk.conf"
sleep 900 & RSPID=$!                    # the running job's and its AVD's process: alive while the test asks
state_test() {
  python3 -I - "$RS/lsk" "$RSPID" <<'EOF'
import json, sys, time
home, pid = sys.argv[1], int(sys.argv[2])
st = open(f"/proc/{pid}/stat", "rb").read()
stamp = {"pid": pid, "boot_id": open("/proc/sys/kernel/random/boot_id").read().strip(),
         "ticks": int(st[st.rindex(b")") + 2:].split()[19])}
now, mono = time.time(), time.monotonic()
cls = "com.example.feature.settings.notifications.channels.NotificationChannelImportanceScreenTest"
test = (cls + "#showsEveryChannelWithItsImportance" + "AndPersistsTheChoice" * 3)[:120]
run = "20261210-111111-instrument-4242"
label = "o" * 32                        # M-8: a session's label, the longest it may be, on the job, the AVD, the ended jobs
json.dump({"id": run, "peer": "a", "who": "a", "owner": label, **stamp, "start": now - 200, "mono_start": mono - 200, "status": "running",
           "cmd": ["device", "e2e_api34", "instrument", "com.example.test/androidx.test.runner.AndroidJUnitRunner",
                   f"class={cls}"]}, open(f"{home}/jobs/{run}.json", "w"))
json.dump({"id": run, "kind": "instrument", "peer": "a", "boot_id": stamp["boot_id"], "mono": mono, "phase": "test",
           "phase_mono": mono - 195, "watched": True, "state": "moving", "why": "", "moved_mono": mono - 1,
           "moved": "new output, CPU, disk writes, network", "warned": False, "quiets": 0, "changed_mono": mono - 1,
           "out_mono": mono - 1, "outputs": 1500, "last": ("INSTRUMENTATION_STATUS: class=" + cls)[:160], "unmoved": "",
           "totals": {}, "phases": {}, "tests": {"done": 101, "total": 200, "failed": 3, "skipped": 2, "now": test,
                                                 "now_mono": mono - 12, "moved_mono": mono - 12}},
          open(f"{home}/jobs/{run}.progress", "w"))
json.dump({"avd": "e2e_api34", "peer": "a", "owner": label, **stamp, "port": 5554, "serial": "emulator-5554", "gpu": "swiftshader_indirect",
           "started": now - 400, "last_used": now - 10, "kept_until": now + 7140, "kept_for": 120},   # M-11: kept, the hold left
          open(f"{home}/emus/e2e_api34.json", "w"))
for i in range(10):                     # RECENT_MAX: the newest ended jobs of the last hour
    jid = f"20261210-1100{i:02d}-test-{5000 + i}"
    json.dump({"id": jid, "peer": "a", "who": "a", "owner": label, "pid": 1, "status": "pass" if i % 2 else "fail", "start": now - 3000 + i * 60,
               "end": now - 2900 + i * 60,
               "cmd": ["test", "bigapp", "e2e_api34", "install=replace", ":app:connectedDebugAndroidTest",
                       f"-Pandroid.testInstrumentationRunnerArguments.class={cls}"],
               "summary": "exit=1 250s tests=200 failed=3 sha256=7d32956e5664,9f86d0818846,0a1b2c3d4e5f,5f4e3d2c1b0a,+2 "
                          "uptodate=40 cached=12 tests-not-run=1840 more words past the 120 bytes state shows"},
              open(f"{home}/jobs/{jid}.json", "w"))
usual = 99 * 3600 + 59 * 60             # its ETA at its widest: 5 passing runs of its words a day ago, 99h59m each
for i in range(5):
    jid = f"20261209-1000{i:02d}-instrument-{6000 + i}"
    json.dump({"id": jid, "peer": "a", "who": "a", "owner": label, "pid": 1, "status": "pass", "start": now - 86400 - usual,
               "end": now - 86400, "run_s": usual, "summary": "exit=0",
               "cmd": ["device", "e2e_api34", "instrument", "com.example.test/androidx.test.runner.AndroidJUnitRunner",
                       f"class={cls}"]}, open(f"{home}/jobs/{jid}.json", "w"))
EOF
  mkdir -p "$RS/lsk/locks"                # the index of them, as the reaper's pass makes it (store.sync)
  env -i HOME="$RS/home" PATH=/usr/bin:/bin LANG=C.UTF-8 LSK_HOME="$RS/lsk" LSK_CONF="$RS/lsk.conf" LSK_PEER=_system \
    python3 -I -B - "$(dirname "$(dirname "$CLI")")/server/lsk-job" <<'EOF'
import importlib.machinery, importlib.util, sys
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
spec.loader.exec_module(importlib.util.module_from_spec(spec))
from lsk_job import store
store.sync()
EOF
}
# M-8: a SERVER rolled back to protocol 2 without owner, under a kept announcement that lists it, takes the label for a
# word it does not know and refuses the request before anything runs: after a ping that says so, it is sent once more
# without the label (plain and --detach), that refusal never shown. A SERVER that knows owner: its own refusal shown
# once, as it came. The SERVERs: this tree's lsk-job with no owner, and commit a70ec52's where this clone has it
PV="v=$(pk CLIENT_PROTOCOL)"     # (V names another thing by now)
NOO="$T/noowner"; mkdir -p "$NOO"; cp -R "$(dirname "$(dirname "$CLI")")/server" "$(dirname "$(dirname "$CLI")")/PROTOCOL" "$NOO/"
sed -i 's/^\(SERVER_FEATURES=.*\),owner/\1/' "$NOO/PROTOCOL"; sed -i 's/main(take_owner(argv))/main(argv)/' "$NOO/server/lsk_job/dispatch.py"
rollback_owner() {   # <lsk-job's code> <name>
  local out1 rc1 out2 rc2 c1 c2
  echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"
  out1="$(LSK_OWNER=sess-1 REALJOB="$RJ" REALJOB_CODE="$1" REALJOB_FRAME=1 C box stop 2>&1)"; rc1=$?; c1="$(calls)"
  echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"
  out2="$(LSK_OWNER=sess-1 REALJOB="$RJ" REALJOB_CODE="$1" REALJOB_FRAME=1 C --detach run "$T" device e2e_api34 instrument a.b/c 2>&1)"
  rc2=$?; c2="$(calls)"
  [[ $rc1 == 0 && "$(grep -v '^lsk-client: ' <<<"$out1")" == "box was not running" && "$out1" == *"no longer takes the label word owner=sess-1"* \
     && "$c1" == *" $PV stream box owner=sess-1 stop|"*" ping|"*" $PV stream box stop|" && "$(cat "$HC")" != *owner* \
     && $rc2 == 2 && "$(grep -v '^lsk-client: ' <<<"$out2")" == "REFUSE avd e2e_api34 is not running"* && "$out2" != *"bad avd"* \
     && "$c2" == *" $PV stream device owner=sess-1 e2e_api34 instrument a.b/c|"*" ping|"*" $PV stream device e2e_api34 instrument a.b/c|" ]] \
    && hok "M-8: $2: a labelled command it refused is sent once more without the label after a ping (also --detach); that refusal never shown" \
    || hbad "M-8: rollback to $2 ($rc1 $rc2): $out1 / $c1 / $out2 / $c2"
}
if grep -q 'main(argv)' "$NOO/server/lsk_job/dispatch.py"; then rollback_owner "$NOO" "this tree's lsk-job without owner"
else hbad "M-8: this tree's lsk-job without owner could not be made"; fi
if git -C "$(dirname "$CLI")/.." cat-file -e a70ec52:server/lsk-job 2>/dev/null; then
  mkdir -p "$T/a70"; git -C "$(dirname "$CLI")/.." archive a70ec52 server PROTOCOL | tar -x -C "$T/a70"
  rollback_owner "$T/a70" "the SERVER of commit a70ec52"
else echo "SKIP M-8: rollback to commit a70ec52: no git history of it here"; fi
echo "${ANN# }" > "$HC"; : > "$T/bin/full.calls"
out="$(LSK_OWNER=sess-1 REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" REALJOB_FRAME=1 C cancel 20261210-100000-gradle-4000 2>&1)"; rc=$?
[[ $rc == 2 && "$out" == "REFUSE job is pass" && "$(calls)" == *" $PV stream cancel owner=sess-1 20261210-100000-gradle-4000|"*" ping|" \
   && "$(ncalls)" == 2 && "$(cat "$HC")" == "${ANN# }" ]] \
  && hok "M-8: a SERVER that knows owner: its refusal of a labelled command shown once, as it came (one ping to tell), never sent again" \
  || hbad "M-8: a SERVER's own refusal with a label ($rc, $(ncalls) calls, kept: $(cat "$HC")): $out / $(calls)"
hs
CAPS="$(dirname "$CLI")/tests/answer-caps.tsv"
owner_refusal() {   # [--full]: cancel of a job another session of this CLIENT runs, its label of 32 characters (M-8),
                    # its id the widest a record has: the longest job kind (orchestrate, sdk-install), a 7-digit pid
  local sp jid=20261210-120000-orchestrate-4194303 rc
  sleep 300 & sp=$!
  printf '{"id": "%s", "peer": "a", "who": "a", "cmd": ["device", "e2e_api34", "orchestrate", "a.b.test/androidx.test.runner.AndroidJUnitRunner"], "pid": %d, "start": %d, "status": "running", "owner": "%s"}\n' \
    "$jid" "$sp" "$(( $(date +%s) - 3700 ))" "$(printf 'x%.0s' $(seq 1 32))" > "$RJ/lsk/jobs/$jid.json"
  LSK_OWNER=0123abcd REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C "$@" cancel "$jid"; rc=$?
  kill "$sp" 2>/dev/null; wait "$sp" 2>/dev/null; rm -f "$RJ/lsk/jobs/$jid.json"
  return "$rc"
}
keep_answer() {   # [--full]: avd keep <avd> for=120 (M-11): the real lsk-job, an AVD of the longest name (64 characters)
                  # this session started, the idle limit at 10,000 min
  local rk="$T/realkeep" avd; avd="$(printf 'k%.0s' $(seq 1 64))"
  rm -rf "$rk"; mkdir -p "$rk/home" "$rk/lsk/jobs" "$rk/lsk/emus" "$rk/avd" "$rk/boxtmp"; cp -r "$RJ/sdk" "$rk/sdk"
  printf '#!/usr/bin/env bash\n[[ "$*" == -list-avds ]] && { echo %s; exit 0; }\nexit 1\n' "$avd" > "$rk/sdk/emulator/emulator"
  printf 'ANDROID_HOME=%s/sdk\nANDROID_AVD_HOME=%s/avd\nLSK_BOX_TMP_ROOT=%s/boxtmp\nLSK_HOLD=off\nLSK_EMU_IDLE_MIN=10000\n' "$rk" "$rk" "$rk" > "$rk/lsk.conf"
  python3 -I - "$rk/lsk/emus" "$RSPID" "$avd" <<'EOF'
import json, sys, time
home, pid, avd = sys.argv[1], int(sys.argv[2]), sys.argv[3]
st = open(f"/proc/{pid}/stat", "rb").read()
json.dump({"avd": avd, "peer": "a", "owner": "0123abcd", "pid": pid, "ticks": int(st[st.rindex(b")") + 2:].split()[19]),
           "boot_id": open("/proc/sys/kernel/random/boot_id").read().strip(), "port": 5554, "serial": "emulator-5554",
           "started": time.time() - 400, "last_used": time.time() - 10}, open(f"{home}/{avd}.json", "w"))
EOF
  LSK_OWNER=0123abcd REALJOB="$rk" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C "$@" avd keep "$avd" for=120
}
queue_test() {   # [names]: queue (M-9): the real lsk-job's, in RJ, at its widest: a test of this CLIENT's holds the one
                 # Gradle slot (a 32-character label, a 7-digit pid, 600 min to go), 10 jobs wait in line for it and 10
                 # AVD starts for an AVD slot (each other one of this CLIENT's with such a label, the others of CLIENTs
                 # with 32-character names), both AVD slots taken (one AVD of this CLIENT's, one another CLIENT's);
                 # names: with LSK_QUEUE_NAMES=on (the other CLIENTs by name); reserve: with AVD windows too (M-10:
                 # windows_at field); all of it gone again after the answer
  local hold rc
  [[ "${1:-}" != names ]] || { cp "$RJ/lsk.conf" "$RJ/lsk.conf.q"; printf 'LSK_QUEUE_NAMES=on\n' >> "$RJ/lsk.conf"; }
  mkdir -p "$RJ/lsk/locks" "$RJ/lsk/queue/gradle" "$RJ/lsk/queue/emus" "$RJ/lsk/emus"
  python3 -I -c 'import fcntl, sys, time
f = open(sys.argv[1], "a+"); fcntl.flock(f, fcntl.LOCK_EX); print("held", flush=True); time.sleep(600)' \
    "$RJ/lsk/locks/gradle.lock" > "$T/queue.hold" & hold=$!
  until grep -q held "$T/queue.hold" 2>/dev/null; do sleep 0.05; done
  python3 -I - "$RJ/lsk" "$hold" <<'EOF2'
import json, sys, time
lsk, pid = sys.argv[1], int(sys.argv[2])
stamp = {"pid": pid, "boot_id": open("/proc/sys/kernel/random/boot_id").read().strip(),
         "ticks": int(open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()[19])}
label, run = "x" * 32, "20261210-130000-test-4194303"
open(f"{lsk}/locks/gradle.owner", "w").write(f"a a {run} 12:00:00 owner={label}\n")
json.dump({"id": run, "peer": "a", "cmd": ["test", "bigapp", "e2e_api34"], "status": "running", "start": time.time(),
           "eta_s": 36000, "owner": label, **stamp}, open(f"{lsk}/jobs/{run}.json", "w"))
for i in range(10):
    peer = "a" if i % 2 else "c" * 31 + str(i)
    for kind, jk in (("gradle", "test"), ("emus", "avd-start")):
        jid = f"20261210-13{i:02d}00-{jk}-{4194290 + i}"
        json.dump({"kind": kind, "job": jid, "peer": peer, "owner": label, "jobkind": jk, "eta_s": 36000,
                   "arrived": time.time(), **stamp}, open(f"{lsk}/queue/{kind}/{i + 1:019d}-{jid}.json", "w"))
for i, (avd, peer) in enumerate((("e2e_api35_tablet", "a"), ("e2e_api34", "c" * 32))):
    json.dump({"avd": avd, "peer": peer, "owner": label, "port": 5554 + 2 * i, "serial": f"emulator-{5554 + 2 * i}",
               "started": time.time(), "last_used": time.time(), **stamp}, open(f"{lsk}/emus/{avd}.json", "w"))
EOF2
  [[ "${1:-}" != reserve ]] || windows_at "$RJ/lsk" "$hold" field
  REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C queue; rc=$?
  kill "$hold" 2>/dev/null; wait "$hold" 2>/dev/null
  rm -rf "$RJ/lsk/queue" "$RJ/lsk/emus"/e2e_api3*.json "$RJ/lsk/locks/gradle.owner" "$RJ/lsk/jobs/20261210-130000-test-4194303.json"
  [[ ! -f "$RJ/lsk.conf.q" ]] || mv "$RJ/lsk.conf.q" "$RJ/lsk.conf"
  return "$rc"
}
queued_widest() {   # the widest QUEUED line of a job in line: the real tickets.queued_text (M-9)
  env -i HOME="$RJ/home" PATH=/usr/bin:/bin LANG=C.UTF-8 LSK_HOME="$RJ/lsk" LSK_CONF="$RJ/lsk.conf" LSK_PEER=a \
    python3 -I -B - "$(dirname "$(dirname "$CLI")")/server/lsk-job" <<'EOF2'
import importlib.machinery, importlib.util, sys
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
spec.loader.exec_module(importlib.util.module_from_spec(spec))
from lsk_job import tickets
print("QUEUED " + tickets.queued_text("20261210-120000-orchestrate-4194303", "gradle", 999, 999, 600 * 3600, 99, 600 * 3600,
                                      998, tickets.shown_why("x" * 300)))
EOF2
}
windows_at() {   # <lsk home> <pid> field|state|list: AVD windows (M-10) as wide as lsk-job keeps them, 32-character
                 # labels and CLIENT names, 24-character notes, 10 slots, the widest numbers. field: two of this CLIENT's
                 # and two of another's, open now (the field of queue's AVD line); state: two of this CLIENT's whose short
                 # forms fill state's field (r1, r2, one slot each: 60 bytes) and two of another's; list: 12 of this
                 # CLIENT's (more than a CLIENT may make: the list's byte budget folds them), each open with two
                 # 64-character AVDs of its owner in it, running (pid)
  python3 -I - "$@" <<'EOF2'
import json, os, sys, time
lsk, pid, kind = sys.argv[1], int(sys.argv[2]), sys.argv[3]
st = open(f"/proc/{pid}/stat", "rb").read()
stamp = {"pid": pid, "boot_id": open("/proc/sys/kernel/random/boot_id").read().strip(),
         "ticks": int(st[st.rindex(b")") + 2:].split()[19])}
now, d = time.time(), f"{lsk}/queue/reservations"
os.makedirs(d, exist_ok=True)
def window(n, peer, owner, start, used=(), count=10):
    json.dump({"id": f"r{n}", "peer": peer, "owner": owner, "note": "n" * 24, "count": count, "start": start, "end": start + 1800,
               "made": now, "used": list(used)}, open(f"{d}/r{n}.json", "w"))
if kind == "field":
    for i, peer in enumerate(("a", "a", "c" * 32, "c" * 31 + "d")):
        window(999999990 + i, peer, "x" * 31 + str(i), now - 60)
elif kind == "state":
    for i, peer in enumerate(("a", "a", "c" * 32, "c" * 31 + "d")):
        window(i + 1, peer, "x" * 31 + str(i), now - 60, count=1)
else:
    os.makedirs(f"{lsk}/emus", exist_ok=True)
    for i in range(12):
        avds = ["a" * 61 + f"{i:02d}" + str(k) for k in (1, 2)]
        for a in avds:
            json.dump({"avd": a, "peer": "a", "owner": "x" * 30 + f"{i:02d}", "port": 5560, "serial": "emulator-5560",
                       "started": now, "last_used": now, **stamp}, open(f"{lsk}/emus/{a}.json", "w"))
        window(999999900 + i, "a", "x" * 30 + f"{i:02d}", now - 60, avds)
EOF2
}
reserve_widest() {   # emus|release: reserve emus 10 for=30 in=120 note=<24 characters> of a 32-character label, the
                     # widest number (M-10), LSK_RESERVE=slot (its longer line); release: then reserve release of it
  local rc label note; label="$(printf 'x%.0s' $(seq 1 32))"; note="$(printf 'n%.0s' $(seq 1 24))"
  cp "$RJ/lsk.conf" "$RJ/lsk.conf.r"; printf 'LSK_RESERVE=slot\nLSK_MAX_EMUS=10\n' >> "$RJ/lsk.conf"
  mkdir -p "$RJ/lsk/queue/reservations"; printf '999999998\n' > "$RJ/lsk/queue/reservations/last"
  if [[ "$1" == emus ]]; then
    LSK_OWNER="$label" REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C reserve emus 10 for=30 in=120 note="$note"; rc=$?
  else
    LSK_OWNER="$label" REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C reserve emus 10 for=30 in=120 note="$note" > /dev/null 2>&1
    LSK_OWNER="$label" REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C reserve release r999999999; rc=$?
  fi
  rm -rf "$RJ/lsk/queue/reservations"; mv "$RJ/lsk.conf.r" "$RJ/lsk.conf"
  return "$rc"
}
reserve_list() {   # reserve list (M-10): the real lsk-job, windows_at list, LSK_RESERVE=slot (its longer last line)
  local sp rc
  cp "$RJ/lsk.conf" "$RJ/lsk.conf.r"; printf 'LSK_RESERVE=slot\nLSK_MAX_EMUS=10\n' >> "$RJ/lsk.conf"
  sleep 300 & sp=$!; mkdir -p "$RJ/lsk/emus"
  windows_at "$RJ/lsk" "$sp" list
  REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C reserve list; rc=$?
  kill "$sp" 2>/dev/null; wait "$sp" 2>/dev/null; rm -rf "$RJ/lsk/queue/reservations" "$RJ/lsk/emus"/aaaaaaaa*.json
  mv "$RJ/lsk.conf.r" "$RJ/lsk.conf"
  return "$rc"
}
wide_errors() {   # 12 entries of this CLIENT (a) and session (0123abcd) in errors.log as wide as lsk-job writes them:
                  # the job's words cut at 300 characters, a message of 400 two-byte characters, the widest job id
  local now w i; now="$(date '+%Y-%m-%d %H:%M:%S')"; mkdir -p "$RJ/lsk/logs"
  w="gradle owner=0123abcd $(printf 'a%.0s' $(seq 1 120)) $(printf 'é%.0s' $(seq 1 160))"
  for i in $(seq 10 21); do
    printf '%s\n' "$now lsk-job REFUSE peer=a who=a@ssh:192.0.2.3 id=20261220-1000$i-sdk-install-4194303 job='${w:0:300}': $(printf 'ü%.0s' $(seq 1 400)) | second line" \
      "    a line of the job's own, in $RJ/home/x"
  done >> "$RJ/lsk/logs/errors.log"
}
server_state_widest() {   # lsk-server.sh state (M-16): the real lsk-job as the SERVER's own user with LSK_SERVER_VIEW,
                          # in RJ, at its widest: 40 running jobs of two CLIENTs with 32-character names, 64-character
                          # projects, 32-character labels and the widest ids, 12 AVDs of the longest names, 4 AVD
                          # windows, the queue, 12 wide errors (the last 5 shown): what does not fit is one more: line
  local sp rc; sleep 300 & sp=$!; mkdir -p "$RJ/lsk/emus"
  python3 -I - "$RJ/lsk" "$sp" <<'EOF2'
import json, sys, time
lsk, pid = sys.argv[1], int(sys.argv[2])
st = open(f"/proc/{pid}/stat", "rb").read()
stamp = {"pid": pid, "boot_id": open("/proc/sys/kernel/random/boot_id").read().strip(),
         "ticks": int(st[st.rindex(b")") + 2:].split()[19])}
proj = "SampleNotesApp-" + "x" * 49
for i in range(40):
    peer, kind = ("c" * 31 + str(i % 2)), ["gradle", "test"][i % 2]
    jid = f"20261221-1{i:02d}000-{kind}-{4194000 + i}"
    cmd = [["gradle", proj, ":app:assembleDebug", ":app:testDebugUnitTest", "--tests", "com.example.feature.*"],
           ["test", proj, "e2e_api34", "install=replace", ":app:connectedDebugAndroidTest"]][i % 2]
    json.dump({"id": jid, "peer": peer, "who": peer, "cmd": cmd, "start": time.time() - 600, "status": "running",
               "owner": "x" * 31 + str(i % 10), **stamp}, open(f"{lsk}/jobs/{jid}.json", "w"))
for i in range(12):
    avd = "a" * 62 + f"{i:02d}"
    json.dump({"avd": avd, "peer": "c" * 31 + str(i % 2), "owner": "x" * 32, "port": 5554 + 2 * i,
               "serial": f"emulator-{5554 + 2 * i}", "started": time.time() - 3600, "last_used": time.time() - 600,
               **stamp}, open(f"{lsk}/emus/{avd}.json", "w"))
EOF2
  windows_at "$RJ/lsk" "$sp" field; wide_errors
  env -i HOME="$RJ/home" PATH=/usr/bin:/bin LANG=C.UTF-8 LSK_HOME="$RJ/lsk" LSK_CONF="$RJ/lsk.conf" LSK_PEER=local \
    LSK_SERVER_VIEW=1 python3 -I -B "$(dirname "$(dirname "$CLI")")/server/lsk-job" state; rc=$?
  kill "$sp" 2>/dev/null; wait "$sp" 2>/dev/null
  rm -rf "$RJ/lsk/queue" "$RJ/lsk/emus"/aaaaaaaa*.json "$RJ"/lsk/jobs/20261221-*.json "$RJ/lsk/logs/errors.log"
  return "$rc"
}
CAPRES="$T/capres/$(printf 'a-long-folder-name-on-an-external-disk-%s/' 1 2 3)results"   # a long LSK_OUT
big_index() {   # M-13: a results index of 500 lines, as wide as they come: orchestrate jobs with counts and the longest
                # pid, a 64-character project, a long LSK_OUT, folders that are gone (results 10)
  local i p; p="SampleNotesApp-$(printf 'x%.0s' $(seq 1 49))"; rm -rf "$T/capres"; mkdir -p "$CAPRES"
  for ((i = 1000; i < 1500; i++)); do
    printf '2026-12-10T10:10:10\t20261210-1%05d-orchestrate-419%04d\tfail\t1873\torchestrate\t%s\tsess-1\t5821\t3\tdevice e2e_api34 orchestrate com.example.test/androidx.test.runner.AndroidJUnitRunner\t%s\tgone\n' \
      "$i" "$i" "$p" "$CAPRES/$p/20261210-1$(printf %05d "$i")-orchestrate-419$(printf %04d "$i")"
  done > "$CAPRES/index.tsv"
}
kind_records() {   # M-13: 30 records of builds and tests as wide as they come for jobs kind=... (each row ends in its
                   # project, whole): a 64-character project, a 32-character label, 7-digit pids, the longest summaries
  python3 -I - "$RJ/lsk/jobs" <<'EOF'
import json, sys, time
p = "SampleNotesApp-" + "x" * 49
for i in range(30):
    kind = ["gradle", "test"][i % 2]
    jid = f"20261212-1{i:02d}000-{kind}-{4194000 + i}"
    cmd = [["gradle", p, ":app:assembleDebug", ":app:testDebugUnitTest", "--tests", "com.example.feature.*"],
           ["test", p, "e2e_api34", "install=replace", ":app:connectedDebugAndroidTest"]][i % 2]
    json.dump({"id": jid, "peer": "a", "who": "a", "cmd": cmd, "pid": 1, "start": time.time(), "status": "fail",
               "end": time.time(), "summary": "exit=1 1873s tests=5821 failed=3 uptodate=40 sha256=7d32956e5664,9f86d0818846",
               "owner": "x" * 32}, open(f"{sys.argv[1]}/{jid}.json", "w"))
EOF
}
sync_rows() {   # M-13: 30 ended jobs of this session the index lacks, some with counts (results sync: one line)
  local i; rm -rf "$T/capsync"
  for ((i = 10; i < 40; i++)); do
    printf '20261210-1010%02d-test-%d  fail     a          test SampleNotesApp e2e_api34 owner=0123abcd  exit=1 1873s tests=5821 failed=3\n' "$i" "$i"
  done > "$T/bin/jobs.rows"
  : > "$T/bin/pullfail.20261210-101011-test-11"
}
answer() {   # <answer> <mode>: lsk-client.sh's answer as a session gets it (mode full or brief: --full or --brief)
  local m=(); [[ "$2" == full || "$2" == brief ]] && m=("--$2")
  case "$1" in
    build-pass)          C "${m[@]}" build "$T/bigapp" small-pass;;
    build-fail)          C "${m[@]}" build "$T/bigapp" small-fail;;
    build-large-pass)    C "${m[@]}" build "$T/bigapp" big-pass;;
    build-large-fail)    C "${m[@]}" build "$T/bigapp" big-fail;;
    itest-200-pass)      C "${m[@]}" itest "$T/bigapp" fakeavd it200-pass;;
    itest-200-fail)      C "${m[@]}" itest "$T/bigapp" fakeavd it200-fail;;
    itest-200-nullshots) C "${m[@]}" itest "$T/bigapp" fakeavd it200-nullshots;;
    avd-start)           C "${m[@]}" avd start pixel7_api35;;
    avd-start-refused)   C "${m[@]}" avd start bootrefused;;
    avd-start-takeover)  C "${m[@]}" avd start takenrefused;;
    state-test)          state_test; windows_at "$RS/lsk" "$RSPID" state
                         REALJOB="$RS" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C state; rm -rf "$RS/lsk/queue";;
    instrument-200-pass) C "${m[@]}" device fakeavd instrument com.example.test/androidx.test.runner.AndroidJUnitRunner in200-pass;;
    instrument-200-fail) C "${m[@]}" device fakeavd instrument com.example.test/androidx.test.runner.AndroidJUnitRunner in200-fail;;
    build-ignored)       C "${m[@]}" build "$T/bigign" small-pass;;
    detach)              C "${m[@]}" --detach build "$T/bigapp" s-slow-detach;;
    wait-pass)           LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-50 pull="$T/capwait";;
    wait-fail)           LSK_WAIT_NAP=0 C wait 20261210-101010-gradle-51 pull="$T/capwait";;
    status)              REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C status;;
    jobs)                REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C jobs;;
    jobs-mine)           LSK_OWNER=0123abcd REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C "${m[@]}" jobs mine;;
    jobs-kind)           kind_records; REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C "${m[@]}" jobs kind=gradle,test,instrument,orchestrate
                         rm -f "$RJ"/lsk/jobs/20261212-*.json;;
    errors-mine)         wide_errors; LSK_OWNER=0123abcd REALJOB="$RJ" REALJOB_CODE="$(dirname "$(dirname "$CLI")")" C "${m[@]}" errors mine;;
    results)             big_index; LSK_OUT="$CAPRES" C results;;
    results-sync)        sync_rows; LSK_OUT="$T/capsync" LSK_OWNER=0123abcd C results sync
                         rm -f "$T/bin/jobs.rows" "$T/bin/pullfail.20261210-101011-test-11";;
    owner-refusal)       owner_refusal "${m[@]}";;
    avd-keep)            keep_answer "${m[@]}";;
    watch-mine-warning)  printf '%s\n' "avd $(printf 'k%.0s' $(seq 1 64)) idle=9999m stops-in=10m (avd keep $(printf 'k%.0s' $(seq 1 64)))" > "$T/bin/follow.owner"
                         LSK_OWNER="$(printf 'o%.0s' $(seq 1 32))" C watch mine; rm -f "$T/bin/follow.owner";;
    watch-mine-end)      printf '%s\n' "avd $(printf 'k%.0s' $(seq 1 64)) runs, stops-in=99999m, +1 more (avd keep $(printf 'k%.0s' $(seq 1 64)); state; watch mine again before then)" > "$T/bin/follow.owner"
                         LSK_OWNER="$(printf 'o%.0s' $(seq 1 32))" C watch mine; rm -f "$T/bin/follow.owner";;
    queue)               queue_test;;
    queue-names)         queue_test names;;
    queued)              queued_widest;;
    server-state)        server_state_widest;;
    queue-reserve)       queue_test reserve;;
    reserve)             reserve_widest emus;;
    reserve-release)     reserve_widest release;;
    reserve-list)        reserve_list;;
    watch|wait-stall)    follow_answer "$1";;
    hook-state)          cat "$T/hook-state.txt";;
    brief)               cat "$T/brief.txt";;
    brief-stop)          cat "$T/brief-stop.txt";;
    statusline)          cat "$T/statusline.txt";;
    skill)               cat "$SKILL_DIR/SKILL.md";;
    skill-waiting)       awk '/^## Waiting/ { on = 1 } on && /^## / && !/^## Waiting/ { exit } on' \
                           "$SKILL_DIR/SKILL.md" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}';;
    skill-*)             [[ -f "$SKILL_DIR/${1#skill-}.md" ]] || return 99; cat "$SKILL_DIR/${1#skill-}.md";;   # a file beside SKILL.md, whole
    *)                   return 99;;
  esac
}
follow_answer() {   # watch|wait-stall: the longest watch (a build of 2,000 tasks that installs an SDK and fails 3
                    # unit tests: 4 phases, 7 tenths, 3 failures, 3 stalls (the longest lines) and late, the 18 change
                    # lines a job says at most; its RESULT), and a
                    # wait that returns at a stall; on a SERVER that announces follow; a 7-digit pid in the job's id
  local j=20261210-101010-gradle-1234567 last="> Task :feature200:mergeDebugJavaResourceAndSomeLongerNameOfItsVariantHere" rc
  echo "PONG srv 2026-12-19T10:00:00+0100 peer=a protocol=$(pk SERVER_PROTOCOL) accepts=$(pk SERVER_ACCEPTS_MIN) features=$(pk SERVER_FEATURES)" > "$T/bin/pong"
  rm -f "$T/home/.cache/lsk/srv-lsk.protocol" "$T/bin/follow.$j.hang"
  if [[ "$1" == watch ]]; then
    { echo "job $j phase=queue t=0s"; echo "job $j phase=build t=2s tasks=0/~2000 eta~4m0s"; echo "job $j tasks=200/~2000 t=24s"
      echo "job $j phase=sdk-install t=30s tasks=310/~2000 eta~3m40s"; echo "job $j phase=build t=1m50s tasks=310/~2000 eta~3m40s"
      for i in 2 3 4 5 6 7; do echo "job $j tasks=$((i * 200))/~2000 t=$((i * 24 + 90))s"; done
      for f in 1 2 3; do echo "job $j failed=$f tests=$((f + 40)) t=4m1${f}s"; done
      for q in 1 2 3; do echo "job $j stalled quiet=1${q}m0s phase=build last=${last:0:80}"; done
      echo "job $j late t=13m40s ran=13m40s usual~4m0s"; } > "$T/bin/follow.$j"
    echo "RESULT $j fail exit=1 842s tests=200 failed=3" > "$T/bin/follow.$j.end"
    LSK_OWNER=0123abcd C watch "$j"; rc=$?
  else
    printf '%s
' "job $j phase=build t=2s tasks=0/~2000 eta~4m0s" "job $j stalled quiet=12m0s phase=build last=${last:0:80}" > "$T/bin/follow.$j"
    touch "$T/bin/follow.$j.hang"; rm -rf "$T/home/.cache/lsk/wait/srv-lsk/$j.follow"
    LSK_OWNER=0123abcd C wait "$j"; rc=$?; rm -f "$T/bin/follow.$j.hang"
  fi
  echo "PONG srv 2026-12-19T10:00:00+0100 peer=a$ANN" > "$T/bin/pong"; rm -f "$T/home/.cache/lsk/srv-lsk.protocol"
  return $(( rc == 99 ? 1 : 0 ))
}
cap_check() {   # <answer> <mode> <most lines> <most bytes> [extra line]: PASS or FAIL naming the answer
  local n b rc
  { answer "$1" "$2"; rc=$?; [[ -z "${5:-}" ]] || echo "$5"; } > "$T/answer" 2>&1
  if [[ $rc == 99 ]]; then echo "FAIL answer cap $1: client-test.sh has no check for this row of answer-caps.tsv"; return 1; fi
  n="$(wc -l < "$T/answer" | tr -d ' ')"; b="$(wc -c < "$T/answer" | tr -d ' ')"
  [[ -z "${CT_ANSWERS:-}" || -n "${5:-}" ]] || cp "$T/answer" "$CT_ANSWERS/$1.$2.txt"   # CT_ANSWERS=<dir>: keep each answer
  if (( n <= $3 && b <= $4 )); then echo "PASS answer cap $1 ($2): $n lines <= $3, $b bytes <= $4"
  else echo "FAIL answer cap $1 ($2): $n lines (at most $3), $b bytes (at most $4)"; return 1; fi
}
rows=0
while IFS=$'\t' read -r name mode lines bytes _; do
  [[ -z "$name" || "$name" == \#* ]] && continue
  rows=$((rows + 1)); cap_check "$name" "$mode" "$lines" "$bytes" || fails=$((fails + 1))
done < "$CAPS"
# state-test plays what it should: the running job with its tests, the test that runs now and its ETA at its widest, its
# AVD kept (M-11: stops-in= and kept=), 10 ended jobs; M-10: the cursor alone on its last line, then this CLIENT's AVD
# windows short, filling their field (60 bytes), another CLIENT's not named
out="$(answer state-test full 2>&1)"
if [[ "$out" == *"job 20261210-111111-instrument-4242 running, moving, "*"; tests=101/200 failed=3 skipped=2 now=com.example.feature.settings."*" for=12s; last output "* \
      && "$(grep -c '^job 20261210-1100[0-9]*-test-' <<<"$out")" == 10 \
      && "$(grep -cE '^avd e2e_api34 running as emulator-5554 for a owner=o{32}: up [0-9hms]+, used [0-9hms]+ ago, stops-in=[0-9]+m kept=1h5[89]m$' <<<"$out")" == 1 \
      && "$out" == *"job 20261210-111111-instrument-4242 running, moving, started "*" ago, about 99h"??"m left (usually 99h59m: median of 5 runs, same words): "* \
      && "$(tail -1 <<<"$out")" =~ ^cursor:\ [0-9a-f]{8}\.[0-9]+\;\ reserved\ [0-9:]{5}-[0-9:]{5}\ r1\ yours,\ reserved\ [0-9:]{5}-[0-9:]{5}\ r2\ yours$ ]]
then echo "PASS answer cap state-test: the real state plays a running test's line (its tests, the test now, its widest ETA), its AVD kept (stops-in=, kept=), 10 ended jobs, the cursor and this CLIENT's AVD windows on its last line"
else echo "FAIL answer cap state-test: not the answer it should measure:"; sed 's/^/     /' <<<"$out"; fails=$((fails + 1)); fi
# M-16: lsk-server.sh state plays what it should: the running jobs of both CLIENTs with their CLIENT and project first, the
# AVDs, the queue, the windows of every CLIENT by name, a more: line for what does not fit, the last 5 errors with theirs
out="$(answer server-state - 2>&1)"
if [[ "$(head -1 <<<"$out")" =~ ^job\ 20261221-100000-gradle-4194000\ client=c{31}0\ project=SampleNotesApp-x{49}\ running, \
      && "$out" == *$'\n'"job 20261221-101000-test-4194001 client=$(printf 'c%.0s' $(seq 1 31))1 project=SampleNotesApp-"* \
      && "$(grep -c '^more: +[0-9]* lines (past 40 lines or 5000 bytes)$' <<<"$out")" == 1 \
      && "$(grep -c '^error a owner=0123abcd ' <<<"$out")" == 5 && "$(tail -1 <<<"$out")" == "error a owner=0123abcd "* ]]
then echo "PASS answer cap server-state: the real lsk-server.sh state plays both CLIENTs' running jobs with their CLIENT and project, one more: line for the rest, the last 5 errors"
else echo "FAIL answer cap server-state: not the answer it should measure:"; sed 's/^/     /' <<<"$out"; fails=$((fails + 1)); fi
X31="$(printf 'x%.0s' $(seq 1 31))"; N24="$(printf 'n%.0s' $(seq 1 24))"
kill "$RSPID" 2>/dev/null; wait "$RSPID" 2>/dev/null
# queue plays what it should: the running test with its id, label, time and ETA, the waiting ones counted past what fits;
# another CLIENT's as another CLIENT (S-8), by its name only with LSK_QUEUE_NAMES=on
out="$(answer queue full 2>&1)"; named="$(answer queue-names full 2>&1)"
if [[ "$out" == "queue gradle 1/1: 20261210-130000-test-4194303 yours owner=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx t=0m eta~600m | waiting 10: another CLIENT start~600m, yours owner="*" more"$'
'"queue emus 2/2: e2e_api35_tablet yours owner=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx idle=0m stops-in=60m, 1 AVD of another CLIENT | waiting 10: "*" more | free~?" \
      && "$out" != *bigapp* && "$out" != *-test-4194290* && "$out" != *cccc* \
      && "$named" == "queue gradle 1/1: 20261210-130000-test-4194303 yours owner=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx t=0m eta~600m | waiting 10: CLIENT ccccccccccccccccccccccccccccccc0 start~600m, yours owner="*" more"$'
'"queue emus 2/2: e2e_api35_tablet yours owner=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx idle=0m stops-in=60m, 1 AVD of CLIENT cccccccccccccccccccccccccccccccc | waiting 10: "*" more | free~?" \
      && "$named" != *bigapp* && "$named" != *-test-4194290* ]] && ! grep -q LSK_QUEUE_NAMES "$RJ/lsk.conf"
then echo "PASS answer cap queue: the real queue plays the running test, 10 waiting for each kind of slot (the rest a count), the AVDs; another CLIENT as such, by name with LSK_QUEUE_NAMES=on"
else echo "FAIL answer cap queue: not the answer it should measure:"; sed 's/^/     /' <<<"$out"$'\n--\n'"$named"; fails=$((fails + 1)); fi
# M-10: queue-reserve is queue with the windows as one field of the AVD line; reserve and reserve-release play one line
# each at their widest; reserve-list names as many of 12 windows as its byte budget takes, each with the AVDs in it,
# then a count of the rest, then the mode
qr="$(answer queue-reserve full 2>&1)"; rs="$(answer reserve full 2>&1)"; rr="$(answer reserve-release full 2>&1)"
rl="$(answer reserve-list full 2>&1)"; nrl="$(wc -l <<<"$rl")"; X30="$(printf 'x%.0s' $(seq 1 30))"
if [[ "$(wc -l <<<"$qr")" == 2 && "$(head -1 <<<"$qr")" == "$(head -1 <<<"$out")" \
      && "$(tail -1 <<<"$qr")" == "queue emus 2/2: "*" | free~? | reserved "*" emus=10 r999999990 yours owner=${X31}0 note=$N24, +3 more" \
      && "$rs" == "RESERVED r999999999 emus=10 "*" owner=${X31}x note=$N24 (its slots kept for you while it is open, LSK_RESERVE=slot; it ends at "*" unless an AVD of yours starts in it)" \
      && "$rr" == "released r999999999 emus=10 "*" owner=${X31}x" && $nrl -ge 4 \
      && "$(head -1 <<<"$rl")" == "reserved "*" emus=8 r999999900 yours owner=${X30}00 note=$N24: open until "?????", in it: avd $(printf 'a%.0s' $(seq 1 61))001, +1 more" \
      && "$(sed -n "$((nrl - 1))p" <<<"$rl")" == "reserved: +$((14 - nrl)) more" && "$(tail -1 <<<"$rl")" == "reserve: LSK_RESERVE=slot on "* ]]
then echo "PASS answer cap queue-reserve, reserve, reserve-release, reserve-list: each plays the answer it should measure"
else echo "FAIL M-10's answers: not what they should measure:"; printf '     %s\n' "$qr" "--" "$rs" "$rr" "--" "$rl"; fails=$((fails + 1)); fi
# avd start, brief (M-6): a boot refused while unauthorized shows its last stage before the refusal; a boot that ends
# booted none
out="$(C --brief avd start bootrefused 2>&1)"; rc=$?; out2="$(C --brief avd start pixel7_api35 2>&1)"
if [[ $rc == 2 && "$(sed -n 2p <<<"$out")" == "avd bootrefused stage=adb-unauthorized t=10s refuse-at=130s" && "$(sed -n 3p <<<"$out")" == "REFUSE avd bootrefused stayed "* \
      && "$(wc -l <<<"$out")" == 6 && "$out2" != *" stage="* && "$(tail -1 <<<"$out")" == "brief: 2 lines left out; all in _out/20261210-101010-avd-start-90/job.log"* \
      && "$(C --brief avd start takenrefused 2>&1 | sed -n 2p)" == "avd takenrefused stage=adb-unauthorized t=100s refuse-at=130s" ]]
then echo "PASS avd start, brief: a refused boot shows its last stage before the refusal (after a takeover, the stage said again); one that booted shows none"
else echo "FAIL avd start, brief (exit $rc):"; sed 's/^/     /' <<<"$out"; fails=$((fails + 1)); fi
# every file of the skill has its cap: SKILL.md the row skill, <name>.md beside it the row skill-<name>
for f in "${SKILL_MDS[@]}"; do
  row="skill-$(basename "$f" .md)"; [[ "$row" == skill-SKILL ]] && row=skill
  if awk -F'\t' -v r="$row" '$1 == r { n++ } END { exit n != 1 }' "$CAPS"; then echo "PASS answer cap $row: the skill's $(basename "$f") has its row"
  else echo "FAIL the skill's $(basename "$f") has no row $row in answer-caps.tsv (or more than one)"; fails=$((fails + 1)); fi
done
# a cap holds: one line more than an answer had fails the check, which names the answer
cap_check build-pass full 1000000 1000000 > /dev/null; n="$(wc -l < "$T/answer" | tr -d ' ')"; b="$(wc -c < "$T/answer" | tr -d ' ')"
out="$(cap_check build-pass full "$n" "$b" "one line more")"
if [[ $rows -ge 23 && "$out" == "FAIL answer cap build-pass (full): $((n + 1)) lines (at most $n)"* ]]
then echo "PASS answer caps: $rows rows, each checked; one line over a cap fails the row that names it"
else echo "FAIL answer caps ($rows rows): one line over did not fail as it should: $out"; fails=$((fails + 1)); fi

echo "### $fails failed"
exit $((fails > 0))
