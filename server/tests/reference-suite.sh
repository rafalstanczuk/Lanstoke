#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# reference-suite.sh: the reference suite (ROADMAP Step 0.2), run from a CLIENT: the tests of
# server/tests/reference-app against the SERVER (three cases) or on this CLIENT's own AVD. `--help` says it all.
# No test suite runs it: it reaches the SERVER and drives AVDs, so only a person (or their session) starts it.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="$HERE/reference-app"
REPO="$(cd "$HERE/../.." && pwd)"
PKG=org.example.lskref
RUNNER="$PKG.test/androidx.test.runner.AndroidJUnitRunner"
CLASSES=(NetworkTest ScreenshotTest StartTimeTest NoDialogTest)
UNIT=RobolectricTest
PROJ=lskref                 # the SERVER project of the APKs and the unit test
LOAD_PROJ=lskref-load       # the SERVER project of the build beside the tests (never two jobs in one project)
APK_APP="$PROJ/app/build/outputs/apk/debug/app-debug.apk"
APK_TEST="$PROJ/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk"
LOAD_WAIT_S=300             # how long the build beside may take to reach its first task

usage() {
  cat <<EOF
reference-suite.sh: the reference suite of server/tests/reference-app, run on a CLIENT (ROADMAP Step 0.2)

Its instrumented tests check what failed on a SERVER's AVDs in real use, one class per cause:
  NetworkTest     a default network the guest VALIDATED, a public name that resolves, an HTTPS GET that answers 204
  ScreenshotTest  50 UiAutomation.takeScreenshot() calls in a row, none null
  StartTimeTest   the activity reaches RESUMED within 10 s (the time is reported on every run)
  NoDialogTest    the window with the focus is the app's, not a system dialog's
Its unit test, RobolectricTest, needs Robolectric's android-all jar for SDK 34, fetched over the network the
first time a machine (on the SERVER: a CLIENT's box) runs it.

Usage, on a CLIENT:
  reference-suite.sh server --avd <avd> [--avd2 <avd>] [options]   against the SERVER, through lsk-client.sh
  reference-suite.sh local [--serial <serial>] [options]           on this CLIENT's own running AVD, with Gradle
  reference-suite.sh --help

server: what it sends, in order (each line is lsk-client.sh on this CLIENT; the jobs run on the SERVER):
  1. help | tail -1 and status                       the SERVER's commit and capacity, kept with the results
  2. build <app> assembleDebug assembleDebugAndroidTest       (LSK_PROJECT=$PROJ) both APKs, on the SERVER
  3. build <app> testDebugUnitTest --rerun           the unit test: one verdict line, case "unit"
  4. the cases chosen, in this order, each --runs times:
     idle   avd start <avd>; device <avd> install <apk> replace, for both APKs; then for each test class:
            run <dir> device <avd> instrument $RUNNER class=$PKG.<class>
     build  the same on <avd> while a build runs beside it: build <load-dir> <load-tasks> (LSK_PROJECT=$LOAD_PROJ),
            one after another, from before the first class until the last one ends (then cancel <its job>)
     two    avd start <avd2>; the same on <avd> and on <avd2>, at once
     status before and after each run (the load is in its capacity: line). A case reads build-not-beside when
     the build beside did not start, two-only-one when <avd2> could not be started or set up.
  5. avd stop for each AVD this run booted (not one already running), unless --keep-avds
  Why device instrument and not itest: an itest holds a Gradle slot, and a SERVER often has only one. A build
  could not run beside it, and two itests would run one after the other.

local: Gradle's testDebugUnitTest --rerun and connectedDebugAndroidTest --continue on this CLIENT, on the one
  device adb lists (or --serial), --runs times. It refuses while the holders tool (LSK_HOLD, default
  ~/.claude/tools/holders/hold), where it is installed, shows that AVD or device held (hold take) or used by
  another session (hold list). An AVD that no session started (a terminal's, an IDE's) is let through.

Options:
  --cases idle,build,two   (server) the cases, default all three; two needs --avd2
  --runs N                 each case N times (default 1; the release check runs 3)
  --gpu MODE               (server) avd start's gpu= word, for an AVD this run boots
  --settle S               (server) seconds to wait after an AVD boots, before its first test (default 0: as a
                           session would)
  --load-dir DIR           (server) the project the build beside runs (default: the reference app)
  --load-tasks "T ..."     (server) its Gradle words (default: assembleDebug assembleDebugAndroidTest
                           --rerun-tasks --no-build-cache)
  --out DIR                where verdicts and reports go (default: \${TMPDIR:-/tmp}/lsk-reference-<date>-<time>)
  --keep-avds              (server) leave running the AVDs this run booted
  --dry-run                print what it would run; runs nothing, contacts nothing, writes nothing
  -h, --help

Environment:
  LSK_CLIENT       the lsk-client.sh to use (default: lsk-client.sh on PATH, else this clone's client/lsk-client.sh)
  LSK_HOLD         (local) the holders tool
  LSK_REF_GRADLE   (local) the command that runs Gradle in the app's folder, split on spaces (default ./gradlew);
                   e.g. a resource-limit wrapper of this machine followed by ./gradlew
  ANDROID_HOME     (local) the SDK: its adb, and Gradle's SDK when the app has no local.properties

Output: one line per case, run and test class, also in <out>/verdicts.tsv:
  VERDICT <case> run <n> <avd> <class> PASS|FAIL|NOT RUN|REFUSED|NO RESULT|NO CONNECTION [figures] [-- why]
  figures: validated_ms dns_ms https_ms (NetworkTest), null_shots shots_ms (ScreenshotTest), resumed_ms
  (StartTimeTest), focus_ms (NoDialogTest); -1 where that step failed. Then one line per class over all cases.
Reports, under <out>:
  jobs/<case>-<run>/<job-id>/   each instrument job's pulled results: instrument.txt, logcat.txt, crash.txt, job.log
  jobs/$PROJ/<job-id>/         the builds of the APKs and the unit test (jobs/$LOAD_PROJ/: the builds beside)
  <case>-<run>/                 what lsk-client.sh printed for each class (<class>-<avd>.log), status before and after
  <case>/                       avd start, install and build-beside logs; not-ready-<avd>.txt when an AVD was not set up
  local-<run>/                  local: Gradle's log, its XML results and logcat files, the LskRef logcat lines
  commands.txt, meta.txt        every lsk-client.sh command sent; the settings, this clone's commit, the SERVER's

Exit: 0 every verdict PASS | 1 a verdict is not PASS | 2 usage, or refused before any test | 3 no connection

It changes nothing on the SERVER for good: AVDs boot read-only. The projects $PROJ and $LOAD_PROJ stay in this
CLIENT's workspace there; lsk-client.sh remove $PROJ (and $LOAD_PROJ) deletes them.
EOF
}

die() { echo "reference-suite: $*" >&2; exit 2; }
say() { echo "reference-suite: $*"; }

MODE=""; AVD=""; AVD2=""; SERIAL=""; CASES="idle,build,two"; RUNS=1; GPU=""; SETTLE=0; OUT=""; KEEP=0; DRY=0
LOAD_DIR="$APP"; LOAD_TASKS="assembleDebug assembleDebugAndroidTest --rerun-tasks --no-build-cache"
while (($#)); do
  case "$1" in
    -h|--help) usage; exit 0;;
    server|local) [[ -z "$MODE" ]] || die "one mode only: server or local"; MODE="$1";;
    --avd|--avd2|--serial|--cases|--runs|--gpu|--settle|--load-dir|--load-tasks|--out)
      [[ $# -ge 2 && -n "$2" ]] || die "$1 needs a value (--help)"
      case "$1" in
        --avd) AVD="$2";; --avd2) AVD2="$2";; --serial) SERIAL="$2";; --cases) CASES="$2";; --runs) RUNS="$2";;
        --gpu) GPU="$2";; --settle) SETTLE="$2";; --load-dir) LOAD_DIR="$2";; --load-tasks) LOAD_TASKS="$2";;
        --out) OUT="$2";;
      esac; shift;;
    --keep-avds) KEEP=1;;
    --dry-run) DRY=1;;
    *) die "unknown word: $1 (--help)";;
  esac
  shift
done
[[ -n "$MODE" ]] || { usage >&2; exit 2; }
[[ "$RUNS" =~ ^[0-9]+$ ]] && ((RUNS >= 1 && RUNS <= 20)) || die "--runs takes 1 to 20"
[[ "$SETTLE" =~ ^[0-9]+$ ]] && ((SETTLE <= 600)) || die "--settle takes 0 to 600 seconds"
for w in "$AVD" "$AVD2" "$GPU" "$SERIAL"; do
  [[ -z "$w" || "$w" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$ ]] || die "not a plain name: $w"
done
OUT="${OUT:-${TMPDIR:-/tmp}/lsk-reference-$(date +%Y%m%d-%H%M%S)}"
mk() { ((DRY)) || mkdir -p "$@"; }

if [[ -n "${LSK_CLIENT:-}" ]]; then CLIENT="$LSK_CLIENT"
elif command -v lsk-client.sh >/dev/null 2>&1; then CLIENT="$(command -v lsk-client.sh)"
else CLIENT="$REPO/client/lsk-client.sh"; fi

# The verdicts: python3 reads what a run left (instrument.txt of `am instrument -r`, or Gradle's TEST-*.xml) and
# prints one VERDICT line per class asked for, appending it to verdicts.tsv; exit 0 when each one is PASS.
# summary: one line per class over every case in verdicts.tsv.
read -r -d '' VERDICT_PY <<'PY'
import glob, os, re, sys
FIG = re.compile(r"lskref\.(\w+)\.(\w+)=(-?\d+)")

def first_line(s):
    for l in (s or "").splitlines():
        if l.strip():
            return l.strip()
    return ""

def why(msg):  # "java.lang.AssertionError: network: ..." -> "network: ..."
    return re.sub(r"^(java\.lang\.AssertionError|junit\.framework\.AssertionFailedError): ", "", first_line(msg))

def figures(root, cls):
    found = {}
    files = sorted(glob.glob(os.path.join(root, "**", "*.txt"), recursive=True)) if root and os.path.isdir(root) else []
    # instrument.txt is the run's own output: read last, so its figures win
    files.sort(key=lambda f: os.path.basename(f) == "instrument.txt")
    for f in files:
        with open(f, errors="replace") as fh:
            for m in FIG.finditer(fh.read()):
                if m.group(1) == cls:
                    found[m.group(2)] = m.group(3)
    return " ".join(f"{k}={v}" for k, v in found.items())

def raw(root):  # `am instrument -r`: {class: [(status, why)]} and why the run ended early, if it did
    res, early = {}, ""
    for f in sorted(glob.glob(os.path.join(root, "**", "instrument.txt"), recursive=True)):
        cur, key = {}, None
        for line in open(f, errors="replace").read().splitlines():
            if line.startswith("INSTRUMENTATION_STATUS: "):
                key, _, v = line[len("INSTRUMENTATION_STATUS: "):].partition("=")
                cur[key] = v
            elif line.startswith("INSTRUMENTATION_STATUS_CODE: "):
                code, c = line.split(":", 1)[1].strip(), cur.get("class", "").rsplit(".", 1)[-1]
                if code == "0":
                    res.setdefault(c, []).append(("PASS", ""))
                elif code in ("-1", "-2"):
                    res.setdefault(c, []).append(("FAIL", why(cur.get("stack", "")) or cur.get("test", "")))
                elif code in ("-3", "-4"):
                    res.setdefault(c, []).append(("SKIPPED", "skipped"))
                cur, key = {}, None
            elif line.startswith(("INSTRUMENTATION_RESULT: ", "INSTRUMENTATION_FAILED")):
                k, _, v = line.partition(": ")[2].partition("=")
                if k == "shortMsg" and not early:
                    early = v
                key = None
            elif line.startswith("INSTRUMENTATION_CODE: "):
                key = None
            elif key is not None:
                cur[key] += "\n" + line
    return res, early

def xml(root):
    import xml.etree.ElementTree as ET
    res = {}
    for f in sorted(glob.glob(os.path.join(root, "**", "TEST-*.xml"), recursive=True)):
        try:
            cases = ET.parse(f).getroot().iter("testcase")
        except ET.ParseError:
            continue
        for tc in cases:
            c = (tc.get("classname") or "").rsplit(".", 1)[-1]
            bad = tc.find("failure") if tc.find("failure") is not None else tc.find("error")
            if bad is not None:
                res.setdefault(c, []).append(("FAIL", why(bad.get("message") or bad.text or "") or tc.get("name", "")))
            elif tc.find("skipped") is not None:
                res.setdefault(c, []).append(("SKIPPED", "skipped"))
            else:
                res.setdefault(c, []).append(("PASS", ""))
    return res

def verdicts(a):
    kind, case, run, avd, classes, rc, log, root, tsv = a
    rc, classes = int(rc), classes.split(",")
    text = open(log, errors="replace").read() if log and os.path.isfile(log) else ""
    refuse = next((l for l in text.splitlines() if l.startswith(("REFUSE", "DOWN"))), "")
    res, early = (raw(root) if kind == "instrument" else (xml(root), "")) if root and os.path.isdir(root) else ({}, "")
    result = next((l for l in reversed(text.splitlines()) if l.startswith("RESULT ")), "")
    word = (result.split()[2:3] or [""])[0]                    # RESULT <job-id> pass|fail|aborted ...
    tests = re.search(r" tests=(\d+)", result)
    listed = next((l for l in text.splitlines() if l.startswith("tests: ")), "")
    last = first_line("\n".join(reversed(text.splitlines()[-3:]))) if text else ""
    bad = 0
    for c in classes:
        got = res.get(c, [])
        if rc >= 3:
            v, w = "NO CONNECTION", refuse or last or f"exit {rc}"
        elif rc == 2 and not got:
            v, w = "REFUSED", refuse or last or "refused"
        elif any(s == "FAIL" for s, _ in got):
            v, w = "FAIL", "; ".join(m for s, m in got if s == "FAIL")
        elif got and all(s == "PASS" for s, _ in got):
            v, w = "PASS", ""
        elif got:
            v, w = "NOT RUN", "skipped"
        elif early:                                             # e.g. "Process crashed."
            v, w = "NO RESULT", f"the run ended early: {early}"
        elif tests and tests.group(1) == "0":
            v, w = "NOT RUN", "no test of this class ran: " + result
        # one class per job and its results not read (a pull that failed): the job's own verdict
        elif len(classes) == 1 and word == "pass" and tests:
            v, w = "PASS", "from the RESULT line; its results were not read"
        elif len(classes) == 1 and word == "fail":
            v, w = "FAIL", listed or result
        else:
            v, w = "NO RESULT", result or last or "no results"
        bad += v != "PASS"
        fig = figures(root, c)
        print(f"VERDICT {case} run {run} {avd} {c} {v}" + (f" {fig}" if fig else "") + (f" -- {w}" if w else ""), flush=True)
        if tsv:
            with open(tsv, "a") as fh:
                fh.write("\t".join([case, run, avd, c, v, fig, w.replace("\t", " ")]) + "\n")
    return 1 if bad else 0

def summary(tsv):
    rows = [l.rstrip("\n").split("\t") for l in open(tsv)] if os.path.isfile(tsv) else []
    cases = list(dict.fromkeys(r[0] for r in rows))           # in the order they ran
    rows.sort(key=lambda r: (cases.index(r[0]), int(r[1]), r[2]))
    order = []
    for r in rows:
        if r[3] not in order:
            order.append(r[3])
    for c in order:
        print(f"{c}: " + ", ".join(f"{r[0]}#{r[1]}{'' if r[2] == '-' else ' ' + r[2]} {r[4]}" for r in rows if r[3] == c))
    bad = sum(r[4] != "PASS" for r in rows)
    print(f"{len(rows)} verdicts, {bad} not PASS" if rows else "no verdicts")
    return 1 if bad or not rows else 0

sys.exit(summary(sys.argv[2]) if sys.argv[1] == "summary" else verdicts(sys.argv[1:]))
PY

# verdict <instrument|xml> <case> <run> <avd> <classes,> <rc> <log> <results dir>
verdict() {
  if ((DRY)); then echo "[dry-run] verdicts of $5 for $2 run $3 $4 from ${8:-the pulled results of the job}"; return 0; fi
  python3 -I -c "$VERDICT_PY" "$@" "$OUT/verdicts.tsv"
}

# lsk <project|-> <log> <words...>: lsk-client.sh, results pulled under <out>/jobs (never into the app's folder);
# its output goes to <log>. Returns its exit code: 0 pass, 1 fail, 2 refused, 3+ no connection.
lsk() {
  local p="$1" log="$2"; shift 2
  local show="${p/#-/}"; show="${show:+LSK_PROJECT=$show }lsk-client.sh $*"
  if ((DRY)); then echo "[dry-run] CLIENT: $show"; return 0; fi
  echo "CLIENT: $show" >> "$OUT/commands.txt"
  if [[ "$p" == - ]]; then LSK_OUT="$OUT/jobs" "$CLIENT" "$@" > "$log" 2>&1 < /dev/null
  else LSK_PROJECT="$p" LSK_OUT="$OUT/jobs" "$CLIENT" "$@" > "$log" 2>&1 < /dev/null; fi
}
results_of() { sed -n 's/^LOCAL results: //p' "$1" 2>/dev/null | tail -1 | sed 's:/$::'; }
line_of() { grep -m1 -E "$2" "$1" 2>/dev/null || tail -1 "$1" 2>/dev/null; }
NOCONN=0
no_connection() {   # no_connection <rc> <log>: the SERVER is not reachable; nothing more is sent
  NOCONN=1
  say "no connection to the SERVER (exit $1): $(tail -3 "$2" 2>/dev/null | tr '\n' ' ')"
  exit 3
}

BOOTED=(); LOAD_PID=""; LOAD_DIRLOG=""
CLEANED=0
cleanup() {
  ((CLEANED)) && return; CLEANED=1
  if ((DRY)); then echo "[dry-run] CLIENT: lsk-client.sh avd stop <each AVD this run booted>"; return; fi
  [[ -n "$LOAD_PID" ]] && load_stop
  if ((!KEEP && !NOCONN)); then
    local a
    for a in ${BOOTED[@]+"${BOOTED[@]}"}; do lsk - "$OUT/avd-stop-$a.log" avd stop "$a" && say "avd stop $a (this run booted it)"; done
  elif ((${#BOOTED[@]})); then
    say "still running on the SERVER: ${BOOTED[*]-} (lsk-client.sh avd stop <avd> when done)"
  fi
  BOOTED=()
}

# not_ready <avd> <case dir> <log>: why the tests cannot run on that AVD, for its verdict lines
not_ready() { line_of "$3" '^(REFUSE|DOWN|ERROR|RESULT)' > "$2/not-ready-$1.txt"; }

# avd_up <avd> <case dir>: avd start; an AVD this run booted is stopped at the end
avd_up() {
  local a="$1" log="$2/avd-start-$1.log" rc
  lsk - "$log" avd start "$a" ${GPU:+gpu=$GPU}; rc=$?
  ((DRY)) && return 0
  ((rc >= 3)) && no_connection "$rc" "$log"
  if ((rc != 0)); then not_ready "$a" "$2" "$log"; say "avd start $a: $(cat "$2/not-ready-$a.txt")"; return "$rc"; fi
  if grep -q "^avd $a booted as" "$log"; then
    [[ " ${BOOTED[*]-} " == *" $a "* ]] || BOOTED+=("$a")
    say "$(grep -m1 "^avd $a booted as" "$log")"
    if ((SETTLE)); then say "settling $SETTLE s"; sleep "$SETTLE"; fi
  else
    say "$(line_of "$log" "^avd $a already running")"
  fi
  return 0
}

# install_apks <avd> <case dir>: both APKs from this CLIENT's workspace on the SERVER (the build left them there)
install_apks() {
  local a="$1" apk log rc
  for apk in "$APK_APP" "$APK_TEST"; do
    log="$2/install-$a-$(basename "$apk" .apk).log"
    lsk - "$log" device "$a" install "$apk" replace; rc=$?
    ((DRY)) && continue
    ((rc >= 3)) && no_connection "$rc" "$log"
    if ((rc != 0)); then not_ready "$a" "$2" "$log"; say "install on $a: $(cat "$2/not-ready-$a.txt")"; return "$rc"; fi
  done
}

# classes_on <case> <run> <avd> <run dir> <ready: 0, else the exit code of the step that failed> <case dir>:
# one instrument job per class. Returns 3 when the SERVER could not be reached.
classes_on() {
  local case="$1" run="$2" a="$3" dir="$4" ready="$5" cdir="$6" cls log rc
  for cls in "${CLASSES[@]}"; do
    if ((ready != 0)); then
      [[ -s "$cdir/not-ready-$a.txt" ]] || echo "$a was not ready (exit $ready)" > "$cdir/not-ready-$a.txt"
      verdict instrument "$case" "$run" "$a" "$cls" "$ready" "$cdir/not-ready-$a.txt" ""
      continue
    fi
    log="$dir/$cls-$a.log"
    lsk - "$log" run "$dir" device "$a" instrument "$RUNNER" "class=$PKG.$cls"; rc=$?
    verdict instrument "$case" "$run" "$a" "$cls" "$rc" "$log" "$(results_of "$log")"
    ((rc >= 3)) && return 3
  done
  return 0
}

status_to() {   # status_to <file> <what>: the SERVER's status, kept; says its CPUs and load
  local rc; lsk - "$1" status; rc=$?
  ((DRY)) && return 0
  ((rc >= 3)) && no_connection "$rc" "$1"
  say "$2: $(grep -m1 -oE 'capacity: cpus [0-9]+( \([^)]*\))? +load [0-9.]+' "$1" | tr -s ' ' || echo 'no capacity line')"
}

# The build beside: builds of LOAD_PROJ one after another until <dir>/load.stop exists
load_start() {
  local dir="$1"
  LOAD_DIRLOG="$dir"
  if ((DRY)); then lsk "$LOAD_PROJ" - build "$LOAD_DIR" $LOAD_TASKS; echo "[dry-run] (again and again, until the last class ends)"; return 0; fi
  ( i=0
    while [[ ! -e "$dir/load.stop" ]] && ((i < 100)); do
      i=$((i + 1))
      lsk "$LOAD_PROJ" "$dir/load-$i.log" build "$LOAD_DIR" $LOAD_TASKS
      (($? >= 2)) && break                 # refused or no connection: trying again changes nothing
    done ) &
  LOAD_PID=$!
  local t0=$SECONDS
  while ((SECONDS - t0 < LOAD_WAIT_S)); do
    grep -qE '^> Task ' "$dir/load-1.log" 2>/dev/null && { say "the build beside runs ($LOAD_PROJ: $LOAD_TASKS)"; return 0; }
    if grep -qE '^(RESULT|REFUSE|DOWN)' "$dir/load-1.log" 2>/dev/null || ! kill -0 "$LOAD_PID" 2>/dev/null; then break; fi
    sleep 3
  done
  say "the build beside did not start$( ((SECONDS - t0 >= LOAD_WAIT_S)) && echo " within $LOAD_WAIT_S s"):" \
      "$(line_of "$dir/load-1.log" '^(QUEUED|REFUSE|RESULT|DOWN)')"
  return 1
}
load_stop() {
  ((DRY)) && { echo "[dry-run] CLIENT: lsk-client.sh cancel <the running build's job id>"; return 0; }
  [[ -n "$LOAD_PID" ]] || return 0
  touch "$LOAD_DIRLOG/load.stop"
  local last id n
  n="$(ls "$LOAD_DIRLOG"/load-*.log 2>/dev/null | wc -l)"
  last="$(ls -t "$LOAD_DIRLOG"/load-*.log 2>/dev/null | head -1)"
  id="$(grep -m1 -oE '^ACK [0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+' "$last" 2>/dev/null | cut -d' ' -f2)"
  local cancelled=0
  if [[ -n "$id" ]] && ! grep -q '^RESULT ' "$last"; then
    say "the build beside still ran when the tests ended ($n build(s)); cancel $id"
    ((NOCONN)) || { lsk - "$LOAD_DIRLOG/load-cancel.log" cancel "$id" && cancelled=1; }
  else
    say "the build beside had ended before the tests did ($n build(s))"
    cancelled=1
  fi
  # a cancel that did not go through: stop the loop here (its build ends on the SERVER by itself), never wait
  # for a client that may try to resume for half an hour
  ((cancelled)) || kill $(pgrep -P "$LOAD_PID") "$LOAD_PID" 2>/dev/null
  wait "$LOAD_PID" 2>/dev/null
  LOAD_PID=""
}

server_mode() {
  [[ -n "$AVD" ]] || die "server needs --avd <avd> (lsk-client.sh avd list names them)"
  local want=() c
  for c in ${CASES//,/ }; do
    case "$c" in idle|build|two) want+=("$c");; *) die "--cases takes idle, build and two";; esac
  done
  ((${#want[@]})) || die "--cases takes idle, build and two"
  [[ " ${want[*]} " != *" two "* || -n "$AVD2" ]] || die "the case two needs --avd2 <avd>"
  [[ -z "$AVD2" || "$AVD2" != "$AVD" ]] || die "--avd2 must name another AVD"
  [[ -d "$LOAD_DIR" ]] || die "--load-dir: no folder $LOAD_DIR"
  if ((!DRY)); then
    [[ -x "$CLIENT" ]] || die "no lsk-client.sh: $CLIENT (LSK_CLIENT names one)"
    mk "$OUT"; : > "$OUT/verdicts.tsv"
    { echo "mode: server  avd: $AVD  avd2: ${AVD2:--}  cases: ${want[*]}  runs: $RUNS  gpu: ${GPU:-default}  settle: $SETTLE"
      echo "load: $LOAD_PROJ = $LOAD_DIR: $LOAD_TASKS"
      echo "this clone: $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unknown)  client: $CLIENT"; } > "$OUT/meta.txt"
  fi
  say "results: $OUT$( ((DRY)) && echo ' (dry run: nothing is written or sent)')"
  trap 'cleanup' EXIT
  trap 'exit 130' INT TERM
  local rc
  lsk - "$OUT/help.txt" help; rc=$?
  ((rc >= 3)) && no_connection "$rc" "$OUT/help.txt"
  ((DRY)) || { tail -1 "$OUT/help.txt" >> "$OUT/meta.txt"; say "SERVER: $(tail -1 "$OUT/help.txt")"; }
  status_to "$OUT/status-start.txt" "SERVER at the start"

  # the APKs, built on the SERVER; the device jobs install them from the workspace (an up-to-date build lists none)
  lsk "$PROJ" "$OUT/build-apks.log" build "$APP" assembleDebug assembleDebugAndroidTest; rc=$?
  if ((!DRY)); then
    ((rc >= 3)) && no_connection "$rc" "$OUT/build-apks.log"
    if ((rc != 0)); then
      say "the APKs did not build on the SERVER (exit $rc): $(line_of "$OUT/build-apks.log" '^(REFUSE|RESULT)')"
      say "see $OUT/build-apks.log"; exit $((rc == 2 ? 2 : 1))
    fi
    say "APKs built: $(line_of "$OUT/build-apks.log" '^RESULT ')"
  fi
  # the unit test, a verdict of its own
  lsk "$PROJ" "$OUT/unit.log" build "$APP" testDebugUnitTest --rerun; rc=$?
  ((rc >= 3)) && ((!DRY)) && no_connection "$rc" "$OUT/unit.log"
  verdict xml unit 1 - "$UNIT" "$rc" "$OUT/unit.log" "$(results_of "$OUT/unit.log")"

  local case run cdir dir pid ready ready2 label
  for case in idle build two; do
    [[ " ${want[*]} " == *" $case "* ]] || continue
    say "case $case"
    cdir="$OUT/$case"; mk "$cdir"
    avd_up "$AVD" "$cdir" && install_apks "$AVD" "$cdir"; ready=$?
    ready2=0; [[ "$case" == two ]] && { avd_up "$AVD2" "$cdir" && install_apks "$AVD2" "$cdir"; ready2=$?; }
    label="$case"
    if [[ "$case" == build ]]; then load_start "$cdir" || label="build-not-beside"; fi
    [[ "$case" == two ]] && ((ready2 != 0)) && label="two-only-one"
    for ((run = 1; run <= RUNS; run++)); do
      dir="$OUT/$case-$run"; mk "$dir"
      status_to "$dir/status-before.txt" "case $case run $run, SERVER before"
      if [[ "$case" == two && $DRY == 0 ]]; then        # both AVDs at once; their lines printed after both
        classes_on "$label" "$run" "$AVD" "$dir" "$ready" "$cdir" > "$dir/verdicts-$AVD.txt" &
        pid=$!
        classes_on "$label" "$run" "$AVD2" "$dir" "$ready2" "$cdir" > "$dir/verdicts-$AVD2.txt"; rc=$?
        wait "$pid" || rc=3
        cat "$dir/verdicts-$AVD.txt" "$dir/verdicts-$AVD2.txt"
      elif [[ "$case" == two ]]; then
        classes_on "$label" "$run" "$AVD" "$dir" 0 "$cdir"; classes_on "$label" "$run" "$AVD2" "$dir" 0 "$cdir"; rc=0
      else
        classes_on "$label" "$run" "$AVD" "$dir" "$ready" "$cdir"; rc=$?
      fi
      ((rc >= 3)) && no_connection 3 "$(ls -t "$dir"/*.log | head -1)"
      status_to "$dir/status-after.txt" "case $case run $run, SERVER after"
    done
    [[ "$case" == build ]] && load_stop
  done
  cleanup
  ((DRY)) && return 0
  say "summary ($OUT/verdicts.tsv):"
  python3 -I -c "$VERDICT_PY" summary "$OUT/verdicts.tsv"
}

local_mode() {
  local adb="${ANDROID_HOME:+$ANDROID_HOME/platform-tools/adb}" hold="${LSK_HOLD:-$HOME/.claude/tools/holders/hold}"
  [[ -x "$adb" ]] || adb="$(command -v adb || true)"
  local gradle=(); read -ra gradle <<< "${LSK_REF_GRADLE:-./gradlew}"
  ((${#gradle[@]})) || gradle=(./gradlew)
  if ((DRY)); then
    echo "[dry-run] CLIENT: ${adb:-adb} devices${SERIAL:+ (--serial $SERIAL)}; ${adb:-adb} -s <serial> emu avd name"
    [[ -x "$hold" ]] && echo "[dry-run] CLIENT: $hold list (refuse if that AVD or device is held by another session)"
    for ((run = 1; run <= RUNS; run++)); do
      echo "[dry-run] CLIENT: cd $APP && ANDROID_SERIAL=<serial> ${gradle[*]} --console=plain testDebugUnitTest --rerun connectedDebugAndroidTest --continue"
      echo "[dry-run] CLIENT: ${adb:-adb} -s <serial> logcat -d -v threadtime -T <time the run began> -s LskRef"
      verdict xml unit "$run" - "$UNIT" 0 "" "Gradle's XML, copied to $OUT/local-$run/unit"
      verdict xml local "$run" "<avd>" "$(IFS=,; echo "${CLASSES[*]}")" 0 "" "Gradle's XML and logcat files, copied to $OUT/local-$run"
    done
    return 0
  fi
  [[ -n "$adb" ]] || die "no adb: set ANDROID_HOME"
  [[ -f "$APP/local.properties" || -n "${ANDROID_HOME:-}" ]] || die "Gradle needs the SDK: set ANDROID_HOME"
  local devs; devs="$("$adb" devices | awk 'NR > 1 && $2 == "device" {print $1}')"
  if [[ -n "$SERIAL" ]]; then
    grep -qx "$SERIAL" <<< "$devs" || die "adb lists no device $SERIAL (it lists: ${devs:-none})"
  else
    [[ $(grep -c . <<< "$devs") -eq 1 ]] || die "adb lists $(grep -c . <<< "$devs") devices (${devs//$'\n'/ }): name one with --serial"
    SERIAL="$devs"
  fi
  local name=""
  [[ "$SERIAL" == emulator-* ]] && name="$("$adb" -s "$SERIAL" emu avd name 2>/dev/null | head -1 | tr -d '\r')"
  if [[ -x "$hold" ]]; then
    local held
    held="$("$hold" list 2>/dev/null | awk -v a="avd:$name" -v s="adb:$SERIAL" \
      '($1 == a || $1 == s) && !/\(this session\)/ && (/HELD:/ || $3 != "unknown")')"
    [[ -z "$held" ]] || die "refused: another session holds or uses ${name:-$SERIAL} (hold list): $held"
  fi
  mk "$OUT"; : > "$OUT/verdicts.tsv"
  echo "mode: local  device: $SERIAL  avd: ${name:--}  runs: $RUNS  gradle: ${gradle[*]}" > "$OUT/meta.txt"
  say "results: $OUT"
  local run dir t0 rc
  for ((run = 1; run <= RUNS; run++)); do
    dir="$OUT/local-$run"; mk "$dir"
    rm -rf "$APP/app/build/outputs/androidTest-results" "$APP/app/build/test-results/testDebugUnitTest"
    t0="$("$adb" -s "$SERIAL" shell date "'+%m-%d %H:%M:%S.000'" | tr -d '\r')"
    say "run $run on $SERIAL${name:+ ($name)}: Gradle, see $dir/gradle.log"
    (cd "$APP" && ANDROID_SERIAL="$SERIAL" "${gradle[@]}" --console=plain testDebugUnitTest --rerun \
       connectedDebugAndroidTest --continue) > "$dir/gradle.log" 2>&1 < /dev/null; rc=$?
    cp -r "$APP/app/build/test-results/testDebugUnitTest" "$dir/unit" 2>/dev/null
    cp -r "$APP/app/build/outputs/androidTest-results" "$dir/connected" 2>/dev/null
    cp -r "$APP/app/build/reports/androidTests" "$dir/reports" 2>/dev/null
    "$adb" -s "$SERIAL" logcat -d -v threadtime -T "$t0" -s LskRef > "$dir/lskref-logcat.txt" 2>&1
    grep -E '^(FAILURE|BUILD)|^\* What went wrong' -A2 "$dir/gradle.log" | head -6 > "$dir/gradle-end.txt"
    rc=$((rc == 0 ? 0 : 1))           # Gradle's own code: no connection, no refusal here
    verdict xml unit "$run" - "$UNIT" "$rc" "$dir/gradle-end.txt" "$dir/unit"
    verdict xml local "$run" "${name:-$SERIAL}" "$(IFS=,; echo "${CLASSES[*]}")" "$rc" "$dir/gradle-end.txt" "$dir"
  done
  say "summary ($OUT/verdicts.tsv):"
  python3 -I -c "$VERDICT_PY" summary "$OUT/verdicts.tsv"
}

if [[ "$MODE" == server ]]; then server_mode; else local_mode; fi
