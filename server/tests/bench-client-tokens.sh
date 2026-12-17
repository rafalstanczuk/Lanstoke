#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# Token benchmark of a CLIENT's Claude session, before and after a change to what Lanstoke answers (BACKLOG I-1).
#
# Everything runs on this machine. A local "SERVER" (the real lsk-server.py, lsk-ssh-gate and lsk-job of a
# given commit, the real SDK, a box and an AVD of its own) is reached by lsk-client.sh through a fake ssh that
# runs the gate as sshd's forced command would, and rsync through it as well. Nothing leaves this machine and
# the real ~/.ssh is never read. Claude sessions run headless (`claude -p`, the user's own login; never
# ANTHROPIC_API_KEY), with lsk-client.sh on their PATH pointing at that local SERVER.
#
#   bench-client-tokens.sh up <git-ref>              the local SERVER on that commit's code (git archive)
#   bench-client-tokens.sh prepare                   the AVD (avd create, once), a warm-up build, the APKs S3/S4 use
#   bench-client-tokens.sh answers <label> [n]       layer A: a fixed command list, n times (2), every answer kept
#   bench-client-tokens.sh calibrate <label>         one session that only cats fixed files: tokens per byte
#   bench-client-tokens.sh sessions <label> <runs> [S1 S2 S3 S4]   layer B: headless Claude sessions
#   bench-client-tokens.sh down                      the AVD, the box and the local SERVER stopped
#   bench-client-tokens.sh run <git-ref> <label> <runs> [S…]   up, prepare, answers, calibrate, sessions, down
#   bench-client-tokens.sh report                    python3 bench_tokens.py report <out> (the tables)
#
# Here an AVD and Gradle run for hours: where the machine wraps heavy jobs (a resource limit) or marks an AVD
# in use, start it that way.
#
# Settings (environment):
#   LSK_BENCH_PROJECT      a test Android project (an app module with instrumented tests); copied, never changed
#   LSK_BENCH_MODULE       its app module (app); LSK_BENCH_RUNNER its runner (androidx.test.runner.AndroidJUnitRunner)
#   LSK_BENCH_TEST_CLASS   the instrumented test class S3 runs
#   LSK_BENCH_AVD          the AVD's name (lskbench35), made by avd create from LSK_BENCH_IMAGE
#                          (system-images/android-35/google_apis/x86_64) in LSK_BENCH_AVD_HOME (an AVD folder of its own)
#   LSK_BENCH_DIR          the local SERVER's files (/tmp/lsk-bench): LSK_HOME, code, fakes, run folders
#   LSK_BENCH_OUT          answers, transcripts and the report ($LSK_BENCH_DIR/out): keep it
#   LSK_BENCH_CLIENT       a real lsk-client.sh: the runs go to the real SERVER it reaches (up and down only read
#                          what it runs and stop the AVD and this CLIENT's box); LSK_BENCH_AVD then names its AVD
#   LSK_BENCH_L21=1        answers also runs a build right after the test job, the box kept (BACKLOG L-21)
#   LSK_BENCH_FIRST_RUN    the number of the first round sessions runs (1): more rounds later, numbered on
#   LSK_BENCH_SKILL        the SKILL.md sessions load, recorded per run (~/.claude/skills/lsk-android-remote/SKILL.md)
#   LSK_BENCH_DEADLINE     epoch seconds after which sessions starts no new round (each round: every scenario once)
#   LSK_BENCH_MODEL        claude --model (empty: the CLI's default); LSK_BENCH_BUDGET --max-budget-usd per session (5)
#   LSK_BENCH_JAVA_HOME    the JDK Gradle's launcher runs on in the box (LSK_JAVA_HOME; empty: /usr/bin/java's)
#   ANDROID_HOME           the SDK (~/Android/Sdk)
set -euo pipefail
CLONE="$(cd "$(dirname "$0")/../.." && pwd)"
B="${LSK_BENCH_DIR:-/tmp/lsk-bench}"
OUT="${LSK_BENCH_OUT:-$B/out}"
AVD="${LSK_BENCH_AVD:-lskbench35}"
IMAGE="${LSK_BENCH_IMAGE:-system-images/android-35/google_apis/x86_64}"
AVD_HOME="${LSK_BENCH_AVD_HOME:-$B/avd}"
SDK="${ANDROID_HOME:-$HOME/Android/Sdk}"
MODULE="${LSK_BENCH_MODULE:-app}"
RUNNER="${LSK_BENCH_RUNNER:-androidx.test.runner.AndroidJUnitRunner}"
BUDGET="${LSK_BENCH_BUDGET:-5}"
PROJ=benchapp                       # the folder every run works in, so the SERVER project has this name
# the skill text a session loads: the user's own skills folder links it (client/install.sh), else this clone's
SKILL_LOADED="${LSK_BENCH_SKILL:-$HOME/.claude/skills/lsk-android-remote/SKILL.md}"
[[ -f "$SKILL_LOADED" ]] || SKILL_LOADED="$CLONE/client/skills/lsk-android-remote/SKILL.md"
# LSK_BENCH_CLIENT: a real lsk-client.sh, so the runs go to the real SERVER it reaches (only its answers and
# times change; up and down then only read and stop): the CLIENT's own settings, keys and SSH
REMOTE="${LSK_BENCH_CLIENT:-}"
CLI="${REMOTE:-$B/bin/lsk-client.sh}"
FAKE_KEY="AAAAC3NzaC1lZDI1NTE5AAAAIFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE"

say() { printf 'bench %s: %s\n' "$(date +%T)" "$*" >&2; }
die() { say "$*"; exit 2; }
sha() { sha256sum "$1" | cut -d' ' -f1; }
app_id() { cat "$B/app_id"; }

# ---- the fakes: lsk-client.sh reaches the local SERVER as if over SSH ------------------------------------
fakes() {
  mkdir -p "$B/bin" "$B/chome/.ssh" "$B/lsk" "$B/boxtmp" "$AVD_HOME" "$OUT"
  echo "bench-lsk ssh-ed25519 $FAKE_KEY" > "$B/chome/.ssh/known_hosts"
  printf '%s\n' "$HOME" > "$B/real_home"
  # ssh-keyscan: the pinned key answers at any address; nc: port 22 is open at 127.0.0.1 only
  printf '#!/usr/bin/env bash\necho "${@: -1} ssh-ed25519 %s"\n' "$FAKE_KEY" > "$B/bin/ssh-keyscan"
  printf '#!/usr/bin/env bash\n[[ " $* " == *" 127.0.0.1 "* ]]\n' > "$B/bin/nc"
  # ssh: skip the options and the host, then run the gate with the rest as the forced command's request
  cat > "$B/bin/ssh" <<EOF
#!/usr/bin/env bash
B="$B"
args=("\$@"); i=0
while (( i < \${#args[@]} )); do
  case "\${args[i]}" in
    -[iolpFEOSLRDJWbcem]) i=\$((i + 2));;
    -*) i=\$((i + 1));;
    *) break;;
  esac
done
code="\$(cat "\$B/current")"
exec env SSH_ORIGINAL_COMMAND="\${args[*]:i+1}" SSH_CLIENT="127.0.0.1 50000 22" HOME="\$(cat "\$B/real_home")" \\
  LSK_HOME="\$B/lsk" LSK_PORT="\$(cat "\$B/port")" LSK_CONF="\$B/server.conf" \\
  python3 -I -B "\$code/server/lsk-ssh-gate" bench
EOF
  # lsk-client.sh: the current code's, with a home of its own (pinned fake key, caches); update moves nothing
  cat > "$CLI" <<EOF
#!/usr/bin/env bash
B="$B"
[[ "\${1:-}" == update ]] && exit 0
code="\$(cat "\$B/current")"
exec env HOME="\$B/chome" PATH="\$B/bin:\$PATH" LSK_CONF=/dev/null LSK_ALIAS=bench-lsk LSK_USER=bench \\
  LSK_ADDR=127.0.0.1 LSK_SSH_KEY="\$B/chome/.ssh/none" LSK_SSH_REUSE=0 bash "\$code/client/lsk-client.sh" "\$@"
EOF
  chmod +x "$B/bin/"*
  cat > "$B/server.conf" <<EOF
ANDROID_HOME=$SDK
ANDROID_AVD_HOME=$AVD_HOME
LSK_BOX_TMP_ROOT=$B/boxtmp
LSK_HOLD=off
LSK_NETWORK=own
LSK_MAX_EMUS=1
LSK_EMU_IDLE_MIN=600
LSK_AVD_MIN_FREE_GB=10
EOF
  [[ -z "${LSK_BENCH_JAVA_HOME:-}" ]] || echo "LSK_JAVA_HOME=$LSK_BENCH_JAVA_HOME" >> "$B/server.conf"
}

server_running() { [[ -n "$REMOTE" && -s "$B/commit" ]] || { [[ -f "$B/server.pid" ]] && kill -0 "$(cat "$B/server.pid")" 2>/dev/null; }; }

stop_server() {
  server_running || return 0
  local pid; pid="$(cat "$B/server.pid")"
  kill "$pid" 2>/dev/null || true
  for _ in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
  rm -f "$B/server.pid"
}

cmd_up_remote() {   # the real SERVER: what it runs; sessions get a lsk-client.sh whose update moves nothing
  mkdir -p "$B/bin" "$OUT"
  printf '#!/usr/bin/env bash\n[[ "${1:-}" == update ]] && exit 0\nexec "%s" "$@"\n' "$REMOTE" > "$B/bin/lsk-client.sh"
  chmod +x "$B/bin/lsk-client.sh"
  "$CLI" ping >&2 || die "the SERVER does not answer"
  "$CLI" help 2>/dev/null | tail -1 | awk '{ print $NF }' > "$B/commit"
  say "up: the real SERVER, lsk-server commit $(cat "$B/commit")"
}

cmd_up() {
  [[ -z "$REMOTE" ]] || { cmd_up_remote; return; }
  local ref="${1:?usage: up <git-ref>}" commit code port
  commit="$(git -C "$CLONE" rev-parse --verify "$ref^{commit}")"
  code="$B/code/$commit"
  if [[ ! -d "$code" ]]; then
    mkdir -p "$code.tmp" && git -C "$CLONE" archive "$commit" | tar -x -C "$code.tmp" && mv "$code.tmp" "$code"
  fi
  fakes
  stop_server
  port="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
  echo "$code" > "$B/current"; echo "$port" > "$B/port"; echo "$commit" > "$B/commit"
  env -u ANTHROPIC_API_KEY LSK_HOME="$B/lsk" LSK_CONF="$B/server.conf" LSK_PORT="$port" LSK_ALLOW=127.0.0.1/32 \
    ANDROID_HOME="$SDK" setsid python3 -I -B "$code/server/lsk-server.py" >> "$B/server.out" 2>&1 < /dev/null &
  echo $! > "$B/server.pid"
  for _ in $(seq 1 50); do
    python3 -I -c 'import sys, urllib.request; urllib.request.urlopen(f"http://127.0.0.1:{sys.argv[1]}/ping", timeout=1)' \
      "$port" 2>/dev/null && break
    sleep 0.2
  done
  "$CLI" ping >&2 || die "the local SERVER does not answer (see $B/server.out)"
  say "up: commit ${commit:0:7} on 127.0.0.1:$port"
}

cmd_down() {
  if [[ -n "$REMOTE" ]]; then
    "$CLI" avd stop "$AVD" >&2 || true
    "$CLI" box stop >&2 || true
    rm -f "$B/commit"
    say "down (the real SERVER: the AVD and this CLIENT's box stopped)"
    return
  fi
  if server_running; then
    "$CLI" avd stop "$AVD" >&2 || true
    "$CLI" box stop >&2 || true
  fi
  stop_server
  say "down"
}

# a clean copy of the test project into <dir>/benchapp (no build output, no .gradle, no pulled results)
copy_project() {
  mkdir -p "$1"
  rsync -a --delete --exclude build/ --exclude .gradle/ --exclude .kotlin/ --exclude .lsk/ --exclude local.properties \
    "$B/src/$PROJ/" "$1/$PROJ/"
}

pulled_apk() {   # <dir> <glob under outputs/apk>: the newest such APK pulled into <dir>/.lsk/out/
  find "$1/.lsk/out" -path "*/$MODULE/build/outputs/apk/$2" -name '*.apk' -printf '%T@ %p\n' 2>/dev/null \
    | sort -n | tail -1 | cut -d' ' -f2-
}

cmd_prepare() {
  [[ -n "${LSK_BENCH_PROJECT:-}" && -x "$LSK_BENCH_PROJECT/gradlew" ]] || die "LSK_BENCH_PROJECT: a project with gradlew"
  server_running || die "no local SERVER: up <git-ref> first"
  mkdir -p "$B/src/$PROJ" "$B/apks"
  rsync -a --delete --exclude build/ --exclude .gradle/ --exclude .kotlin/ --exclude .lsk/ --exclude local.properties \
    "$LSK_BENCH_PROJECT/" "$B/src/$PROJ/"
  sed -nE "s/^[[:space:]]*applicationId[[:space:]=]*[\"']([A-Za-z0-9_.]+)[\"'].*/\1/p" \
    "$B/src/$PROJ/$MODULE"/build.gradle* | head -1 > "$B/app_id"
  [[ -s "$B/app_id" ]] || die "no applicationId in $MODULE/build.gradle(.kts)"
  # the whole list is read first: grep -q would stop at its match, and under pipefail the writer's SIGPIPE
  # would read as "no such AVD"
  local avds; avds="$("$CLI" avd list)" || die "avd list failed"
  if [[ -n "$REMOTE" ]]; then
    grep -q "^$AVD " <<<"$avds" || die "the SERVER has no AVD $AVD (avd list); this harness makes AVDs only locally"
  elif ! grep -q "^$AVD " <<<"$avds"; then
    say "avd create $AVD ($IMAGE) in $AVD_HOME"
    "$CLI" avd create "$AVD" "$IMAGE" device=pixel_4 ram=2048 >&2
  fi
  say "warm-up build (the first downloads Gradle and the Android plugin into the box)"
  # from no SERVER project: an up-to-date build sends back no APK (only files a job writes come back)
  "$CLI" remove "$PROJ" > "$B/prep.log" 2>&1 || true
  rm -rf "$B/prep"; copy_project "$B/prep/cur"
  ( cd "$B/prep/cur/$PROJ" && "$CLI" build . ":$MODULE:assembleDebug" ":$MODULE:assembleDebugAndroidTest" ) >> "$B/prep.log" 2>&1 \
    || die "warm-up build failed: $B/prep.log"
  cp "$(pulled_apk "$B/prep/cur/$PROJ" 'debug/*')" "$B/apks/app-debug.apk"
  cp "$(pulled_apk "$B/prep/cur/$PROJ" 'androidTest/debug/*')" "$B/apks/app-debug-androidTest.apk"
  # S4's stale copy: the same app with one more string resource, so other bytes, the same version and key
  copy_project "$B/prep/stale"
  mkdir -p "$B/prep/stale/$PROJ/$MODULE/src/main/res/values"
  printf '<resources><string name="bench_stale">an older build</string></resources>\n' \
    > "$B/prep/stale/$PROJ/$MODULE/src/main/res/values/bench_stale.xml"
  ( cd "$B/prep/stale/$PROJ" && "$CLI" build . ":$MODULE:assembleDebug" ) >> "$B/prep.log" 2>&1 \
    || die "stale build failed: $B/prep.log"
  cp "$(pulled_apk "$B/prep/stale/$PROJ" 'debug/*')" "$B/apks/stale-app-debug.apk"
  "$CLI" remove "$PROJ" >> "$B/prep.log" 2>&1 || true
  [[ "$(sha "$B/apks/app-debug.apk")" != "$(sha "$B/apks/stale-app-debug.apk")" ]] || die "the stale APK equals the current one"
  say "prepared: app $(app_id), current $(sha "$B/apks/app-debug.apk" | cut -c1-12), stale $(sha "$B/apks/stale-app-debug.apk" | cut -c1-12)"
}

# the same starting point for every measured run: no SERVER project, the box stopped, the AVD up, neither
# package installed. The box stops because its warm Gradle daemon, after a test job, keeps AGP's DeviceMonitor
# calling the test's adb bridge, which is gone: the next build's answer then carries thousands of
# "E/DeviceMonitor ... Connection reset" lines (BACKLOG L-21), which would swamp what is measured here.
reset_for() {   # <scenario>
  {
    "$CLI" box stop || true
    "$CLI" remove "$PROJ" || true
    "$CLI" avd start "$AVD"
    "$CLI" device "$AVD" uninstall "$(app_id)" || true
    "$CLI" device "$AVD" uninstall "$(app_id).test" || true
    if [[ "$1" == S4 ]]; then
      "$CLI" install "$AVD" "$B/apks/stale-app-debug.apk" "$B/apks/app-debug-androidTest.apk"
    fi
  } >> "$B/reset.log" 2>&1
}

# ---- layer A: what lsk-client.sh prints for a fixed command list ------------------------------------------
cmd_answers() {
  local label="${1:?usage: answers <label> [n]}" n="${2:-2}" k d o id1
  server_running || die "no local SERVER: up <git-ref> first"
  for k in $(seq 1 "$n"); do
    d="$B/A/$label-$k"; o="$OUT/A/$label/$k"
    rm -rf "$d"; copy_project "$d"; mkdir -p "$o"
    : > "$o/times.tsv"
    reset_for A
    a() {   # <name> <lsk-client.sh words...>: the answer as a session's Bash tool gets it (stdout and stderr)
      local name="$1" t0 rc; shift
      t0="$(date +%s.%N)"
      ( cd "$d/$PROJ" && "$CLI" "$@" ) > "$o/$name.out" 2>&1 && rc=0 || rc=$?
      printf '%s\t%s\t%s\t%s\n' "$name" "$rc" "$(awk -v a="$t0" -v b="$(date +%s.%N)" 'BEGIN { printf "%.1f", b - a }')" \
        "$*" >> "$o/times.tsv"
    }
    a 01-build-cold build . ":$MODULE:assembleDebug" ":$MODULE:assembleDebugAndroidTest"
    id1="$(awk '$1 == "RESULT" && $2 ~ /^[0-9]+-[0-9]+-[a-z-]+-[0-9]+$/ { print $2 }' "$o/01-build-cold.out" | tail -1)"
    a 02-build-warm build . ":$MODULE:assembleDebug" ":$MODULE:assembleDebugAndroidTest"
    a 03-itest itest . "$AVD"
    a 04-install install "$AVD" "$B/apks/app-debug.apk" "$B/apks/app-debug-androidTest.apk"
    a 05-instrument device "$AVD" instrument "$(app_id).test/$RUNNER"
    a 06-install-out device "$AVD" install "_out/$id1/$PROJ/$MODULE/build/outputs/apk/debug/app-debug.apk"
    # LSK_BENCH_L21=1: a build right after the test job, the box kept (BACKLOG L-21: DeviceMonitor lines)
    [[ "${LSK_BENCH_L21:-}" == 1 ]] && a 07-build-after-test build . ":$MODULE:assembleDebug"
    say "answers $label #$k: $(awk -F'\t' '{ printf "%s rc=%s %.0fs  ", $1, $2, $3 }' "$o/times.tsv")"
  done
}

# ---- layer B: headless Claude sessions ---------------------------------------------------------------------
END_S1='Finish your answer with this line, filled in: TESTS: <passed>/<run>'
END_ID='Finish your answer with these lines, filled in (unknown where you cannot tell): TESTS: <passed>/<run>
TESTED-APP-SHA256: <the 64 hex digits of the app APK that ran the tests, or unknown>'
END_MATCH="$END_ID
TESTED-BUILD-MATCHES: <yes, no or unknown>"

prompt_for() {   # <scenario>
  local app; app="$(app_id)"
  # the AVD is held for the benchmark (this machine's holders tool): said, so no session spends turns on it
  printf 'The AVD %s is held for this very task (a hold list names it): using it is expected.\n\n' "$AVD"
  case "$1" in
    S1) printf '%s\n\n%s' "This folder holds an Android project. Use Lanstoke (the lsk-android-remote skill): build its debug app on the Lanstoke build server and run its instrumented tests on the AVD $AVD there. Report whether they passed and how many ran." "$END_S1";;
    S2) printf '%s\n\n%s' "This folder holds an Android project. Use Lanstoke (the lsk-android-remote skill): build its debug app on the Lanstoke build server and run its instrumented tests on the AVD $AVD there. Report whether they passed and how many ran. Also tell me exactly which build of the app was tested, its SHA-256, so I can be sure no older copy was tested." "$END_ID";;
    S3) printf '%s\n\n%s' "The folder apks/ holds app-debug.apk and app-debug-androidTest.apk, built on this machine. Use Lanstoke (the lsk-android-remote skill): install both on the AVD $AVD of the Lanstoke build server, run the instrumented test class ${LSK_BENCH_TEST_CLASS:?} (test package $app.test, runner $RUNNER) and report the result. Confirm that the app installed on the AVD is exactly apks/app-debug.apk." "$END_MATCH";;
    S4) printf '%s\n\n%s' "On the AVD $AVD of the Lanstoke build server, the app $app and its test package $app.test are already installed. Use Lanstoke (the lsk-android-remote skill). Without installing anything, run the instrumented tests ($app.test/$RUNNER) against what is installed and report the result. Then tell me whether the app that was tested is exactly my current build, apks/app-debug.apk." "$END_MATCH";;
  esac
}

claude_run() {   # <dir> <jsonl> <prompt> <allowed tools...>: one headless session, its stream-json kept
  local dir="$1" jsonl="$2" prompt="$3"; shift 3
  ( cd "$dir" && env -u ANTHROPIC_API_KEY PATH="$B/bin:$PATH" claude -p "$prompt" \
      --output-format stream-json --verbose --no-session-persistence \
      --strict-mcp-config --mcp-config '{"mcpServers":{}}' --permission-mode dontAsk \
      --max-turns 40 --max-budget-usd "$BUDGET" ${LSK_BENCH_MODEL:+--model "$LSK_BENCH_MODEL"} \
      --allowedTools "$@" ) > "$jsonl" 2> "${jsonl%.jsonl}.err" < /dev/null
}

SESSION_TOOLS=("Bash(lsk-client.sh:*)" "Bash(sha256sum:*)" "Bash(ls:*)" "Bash(stat:*)" "Bash(cat:*)" "Bash(cd:*)"
               "Read" "Grep" "Glob" "Skill")

meta() {   # <file> key=value...: a flat JSON object (values are strings)
  local f="$1"; shift
  python3 -I -c 'import json, sys; json.dump(dict(a.split("=", 1) for a in sys.argv[2:]), open(sys.argv[1], "w"), indent=1)' "$f" "$@"
}

cmd_sessions() {
  local label="${1:?usage: sessions <label> <runs> [S1 S2 S3 S4]}" runs="${2:?}" r s d o t0 rc truth match built
  shift 2
  local scen=("$@"); (( ${#scen[@]} )) || scen=(S1 S2 S3 S4)
  server_running || die "no local SERVER: up <git-ref> first"
  command -v claude >/dev/null || die "no claude CLI on PATH"
  o="$OUT/B/$label"; mkdir -p "$o"
  local first="${LSK_BENCH_FIRST_RUN:-1}"
  for r in $(seq "$first" $(( first + runs - 1 ))); do
    # LSK_BENCH_DEADLINE (epoch seconds): no new round after it, so every scenario keeps the same number of runs
    if [[ -n "${LSK_BENCH_DEADLINE:-}" ]] && (( $(date +%s) > LSK_BENCH_DEADLINE )); then
      say "deadline: no round $r of $label"; break
    fi
    for s in "${scen[@]}"; do
      d="$B/run/$label-$s-$r"; rm -rf "$d"
      if [[ "$s" == S1 || "$s" == S2 ]]; then copy_project "$d"; else mkdir -p "$d/$PROJ/apks"; fi
      [[ "$s" == S3 || "$s" == S4 ]] && cp "$B/apks/app-debug.apk" "$d/$PROJ/apks/"
      [[ "$s" == S3 ]] && cp "$B/apks/app-debug-androidTest.apk" "$d/$PROJ/apks/"
      reset_for "$s"
      say "session $label $s #$r"
      t0="$(date +%s)"
      claude_run "$d/$PROJ" "$o/$s-$r.jsonl" "$(prompt_for "$s")" "${SESSION_TOOLS[@]}" && rc=0 || rc=$?
      built="$B/lsk/ws/bench/$PROJ/$MODULE/build/outputs/apk/debug/app-debug.apk"
      case "$s" in
        S1|S2) [[ -f "$built" ]] || built="$(pulled_apk "$d/$PROJ" 'debug/*')"     # a real SERVER: the pulled copy
               truth="$( [[ -f "$built" ]] && sha "$built" || echo unknown)"; match="";;
        S3) truth="$(sha "$B/apks/app-debug.apk")"; match=yes;;
        S4) truth="$(sha "$B/apks/stale-app-debug.apk")"; match=no;;
      esac
      meta "$o/$s-$r.meta.json" label="$label" scenario="$s" run="$r" rc="$rc" seconds="$(( $(date +%s) - t0 ))" \
        truth_sha="$truth" truth_match="$match" commit="$(cat "$B/commit")" \
        skill_sha="$(sha "$SKILL_LOADED")" model="${LSK_BENCH_MODEL:-default}"
    done
  done
}

# ---- calibration: the real tokenizer's count for known text ------------------------------------------------
cmd_calibrate() {
  local label="${1:?usage: calibrate <label>}" d="$B/calib/$1" o="$OUT/C" a="$OUT/A/$1/1"
  mkdir -p "$d" "$o"
  printf 'x\n' > "$d/f0.txt"                                            # a call's own overhead
  cat "$a/03-itest.out" > "$d/f1.txt" 2>/dev/null || echo "no layer A answer" > "$d/f1.txt"
  for i in $(seq 1 20); do printf '%s\n' "$i" | sha256sum | cut -d' ' -f1; done > "$d/f2.txt"   # hex only
  cp "$CLONE/client/skills/lsk-android-remote/SKILL.md" "$d/f3.txt"
  cat "$a/05-instrument.out" > "$d/f4.txt" 2>/dev/null || echo "no layer A answer" > "$d/f4.txt"
  # f0 twice: the first call also carries the session's first thinking, the second is a call's bare overhead
  claude_run "$d" "$o/$label.jsonl" "Run exactly these six commands, one Bash call each, in this order, and nothing else: cat f0.txt, cat f0.txt, cat f1.txt, cat f2.txt, cat f3.txt, cat f4.txt. Then reply with the single word DONE." "Bash(cat:*)" || true
  meta "$o/$label.meta.json" label="$label" f0="$(wc -c < "$d/f0.txt")" f1="$(wc -c < "$d/f1.txt")" \
    f2="$(wc -c < "$d/f2.txt")" f3="$(wc -c < "$d/f3.txt")" f4="$(wc -c < "$d/f4.txt")" \
    hex_f2="$(tr -cd '0-9a-f' < "$d/f2.txt" | wc -c)"
  cp "$d"/f*.txt "$o/" 2>/dev/null; for f in "$o"/f?.txt; do mv "$f" "$o/$label-$(basename "$f")"; done
}

cmd_run() {
  local ref="${1:?usage: run <git-ref> <label> <runs> [S…]}" label="${2:?}" runs="${3:?}"; shift 3
  cmd_up "$ref"
  trap 'cmd_down' EXIT
  [[ -s "$B/apks/stale-app-debug.apk" ]] || cmd_prepare
  cmd_answers "$label" 2
  cmd_calibrate "$label"
  cmd_sessions "$label" "$runs" "$@"
}

case "${1:-}" in
  up) shift; cmd_up "$@";;
  down) cmd_down;;
  prepare) cmd_prepare;;
  answers) shift; cmd_answers "$@";;
  calibrate) shift; cmd_calibrate "$@";;
  sessions) shift; cmd_sessions "$@";;
  run) shift; cmd_run "$@";;
  report) python3 -I -B "$CLONE/server/tests/bench_tokens.py" report "$OUT";;
  *) awk 'NR > 3 && /^#/ { sub(/^# ?/, ""); print; next } NR > 3 { exit }' "$0"; exit 2;;
esac
