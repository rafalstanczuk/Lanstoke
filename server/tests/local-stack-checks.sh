# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# local-stack-checks.sh: sourced by local-stack.sh, never run on its own. real-check (the real mode's checks),
# compat-check (code that changes under records, and CLIENTs and SERVER on different code), lint, and the selftest's
# parts for both. Each check prints one line: PASS, FAIL or NOT RUN, its name and what it proves; a FAIL adds what was
# seen. A check of a feature that is still being built looks for the feature in the code under test (a fixed text of
# it), never at the commit, and prints NOT RUN while the code lacks it.

CK_PASS=0; CK_FAIL=0; CK_NOTRUN=0; CK_N=0; CK_DIR=""
declare -A PROVES=()
proves() { PROVES[$1]="$2"; }
ok() { CK_PASS=$((CK_PASS + 1)); echo "PASS    $1: ${PROVES[$1]:-}${2:+ [$2]}"; }
bad() { CK_FAIL=$((CK_FAIL + 1)); echo "FAIL    $1: ${PROVES[$1]:-}"; echo "        seen: $(printf '%s' "$2" | tr '\n' '|' | cut -c1-600)"; }
notrun() { CK_NOTRUN=$((CK_NOTRUN + 1)); echo "NOT RUN $1: ${PROVES[$1]:-} -- $2"; }
info() { echo "INFO    $*"; }
verdict() { if eval "$2"; then ok "$1" "${4:-}"; else bad "$1" "$3"; fi; }   # <id> <test> <seen on failure> [note]

bg_cl() {   # <peer> <seconds> <client words...>: lsk-client.sh in the background (any client, --detach or not); sets
            # BGF (its transcript), BGP (its pid) and BG_ID (the job's id, once its ACK line came, within 60 s)
  local peer="$1" t="$2"; shift 2
  [[ "${1:-}" != --brief ]] && grep -q -- '--full' "$(client_dir)/client/lsk-client.sh" && set -- --full "$@"
  CK_N=$((CK_N + 1)); BGF="$CK_DIR/$(printf '%03d' "$CK_N")-$peer-bg.out"
  printf '$ @%s %s &\n' "$peer" "$*" > "$BGF"
  timeout -k 20 "$t" bash "$ME" "@$peer" "$@" >> "$BGF" 2>&1 &
  BGP=$!; BG_ID=""
  for _ in $(seq 1 120); do BG_ID="$(ack_id "$(cat "$BGF")")"; [[ -n "$BG_ID" ]] && break; kill -0 "$BGP" 2>/dev/null || break; sleep 0.5; done
}
cl() {   # <peer> <seconds> <client words...>: lsk-client.sh as that CLIENT; sets OUT, RC, OUTF (the transcript)
  local peer="$1" t="$2"; shift 2
  CK_N=$((CK_N + 1)); OUTF="$CK_DIR/$(printf '%03d' "$CK_N")-$peer.out"
  [[ "${1:-}" != --brief ]] && grep -q -- '--full' "$(client_dir)/client/lsk-client.sh" && set -- --full "$@"   # every line
  printf '$ @%s %s\n' "$peer" "$*" > "$OUTF"
  timeout -k 20 "$t" bash "$ME" "@$peer" "$@" >> "$OUTF" 2>&1; RC=$?
  OUT="$(tail -n +2 "$OUTF")"
}
ack_id() { grep -oE '^ACK [0-9]{8}-[0-9]{6}-[A-Za-z0-9-]+' <<<"$1" | tail -1 | cut -d' ' -f2; }
sid_of() {   # <job id>: its stream (the event file whose lsk-job said ACK <id>; the client shows no STREAM line)
  local f; f="$(grep -l "^ACK $1 " "$ROOT"/server/lsk/events/*.log 2>/dev/null | head -1)"; [[ -n "$f" ]] && basename "$f" .log
}
events_rest() {   # <stream id> <byte>: whether OUT is that stream's file from that byte (the frame lines aside)
  [[ "$(tail -c +"$(($2 + 1))" "$ROOT/server/lsk/events/$1.log" | grep -avE '^(STREAM|END) ')" == "$(grep -avE '^(STREAM|END) ' <<<"$OUT")" ]]
}
fullopt() { grep -q -- '--full' "$(client_dir)/client/lsk-client.sh" && echo --full; return 0; }

feat() {   # [<code dir>] <name>: whether that code (default: the server side under test) has the feature, by a fixed text
  local d s c
  if [[ $# == 2 ]]; then d="$1"; shift; else d="$(code_dir)"; fi
  s="$d/server"; c="$d/client/lsk-client.sh"
  case "$1" in
    queue_no) grep -qF '"queue=no"' "$s/lsk_job/dispatch.py";;
    s8_stop) grep -qF 'its last run, ' "$s/lsk_job/emu.py";;               # S-8: another CLIENT's stop, without who or why
    s8_counts) grep -qF 'other CLIENTs: ' "$s/lsk_job/overview.py";;         # S-8: other CLIENTs' work as counts
    s5) grep -qF 'def signal_recorded' "$s/lsk_job/jobio.py";;
    adopt) grep -qF 'def stamp_old_job' "$s/lsk_job/jobs.py";;              # S-5: cancel adopts a released version's job
    pidns) grep -qF 'def record_pidns' "$s/lsk_job/jobio.py";;
    measured_ram) grep -qF 'def keep_measured_ram' "$s/lsk_job/avds.py";;
    settle) grep -qF 'def settle(' "$s/lsk_job/emu.py";;
    versions) grep -qF 'webview=' "$s/lsk_job/emu.py";;
    l38) grep -qF 'robolectric.dependency.proxy' "$s/lsk_job/box.py";;
    root) grep -qF 'class RootRun' "$s/lsk_job/devices.py";;
    setups) [[ -f "$s/lsk_job/setups.py" ]];;
    dismiss) grep -qF 'def dismiss_dialogs' "$s/lsk_job/devices.py";;
    tested_itest) grep -qF 'tested builds' "$s/lsk_job/gradle.py";;
    bridge) grep -qF "is not offered to a box's adb" "$s/lsk_job/box.py";;
    avd_view) grep -qF 'def avd_view' "$s/lsk_job/reach.py" 2>/dev/null;;       # S-10: an AVD's chain in a view of its own
    audit) grep -qF 'def audit(' "$s/lsk_job/reach.py" 2>/dev/null;;            # S-10: each start audited in its view
    barrier_status) grep -qF 'def status_line' "$s/lsk_job/reach.py" 2>/dev/null;;
    hung) grep -qF 'HUNG' "$s/lsk-ssh-gate";;
    state_job) grep -qF '"state"' "$s/lsk-server.py";;
    detach) grep -qF -- '--detach' "$c";;
    wait) grep -qE '^ *wait\)' "$c";;
    state_cmd) grep -qF 'lsk-client.sh state ' "$c";;           # its usage line (state is sent as it is, no case of its own)
    handshake) grep -qE '^ *version\)' "$c";;                  # ROADMAP 2d: lsk-client.sh version
    queue_line) grep -qF 'def queued_text' "$s/lsk_job/tickets.py" 2>/dev/null;;   # M-9: QUEUED <job-id> pos=<n>/<of>
    follow) grep -qF '"follow"' "$s/lsk-server.py";;           # M-3 step 2: the query follow, served by lsk-server
    watch) grep -qE '^ *watch\)' "$c";;                        # M-3 step 2: lsk-client.sh watch
    *) return 1;;
  esac
}

# ---- lint: the fixed texts the checks look for, and where the code says them --------------------------------
FEATURES=(queue_no s8_stop s8_counts s5 adopt pidns measured_ram settle versions l38 root setups dismiss tested_itest bridge
          avd_view audit barrier_status hung state_job detach wait state_cmd handshake queue_line follow watch)
# The features this tree has, as feat finds them. lint fails when it finds another set: a reworded text would otherwise
# turn its checks into NOT RUN unseen. A change that brings a feature in (a merge of a step) adds its name here, one
# that takes it out removes it; feat's line is changed along with any text it looks for.
FEATURES_HERE="queue_no s8_counts s8_stop s5 adopt pidns measured_ram settle versions l38 root setups dismiss hung state_job detach wait state_cmd bridge avd_view audit barrier_status handshake queue_line follow watch"
# <check>|<file under the code>|<fixed text>|<feature: checked only when the code has it>
LITERALS='build.status|server/lsk_job/overview.py|jdks the box sees|
build.status|server/lsk_job/overview.py|capacity: cpus|
build.box|server/lsk_job/box.py|started (sandbox|
build.artifact|server/lsk_job/gradle.py|artifact: |
build.artifact|server/lsk_job/gradle.py|sha256=|
build.cancel|server/lsk_job/jobio.py|RESULT|
avd.images|server/lsk_job/avds.py|system images installed on|
avd.create|server/lsk_job/avds.py|created avd |
avd.start|server/lsk_job/emu.py| booted as |
avd.start|server/lsk-netd|(public addresses only)|
avd.needs|server/lsk_job/avds.py|MB to run|
avd.ram|server/lsk_job/avds.py|measured at its last boot|measured_ram
avd.settled|server/lsk_job/emu.py|, settled after |settle
avd.versions|server/lsk_job/emu.py|webview=|versions
avd.stop|server/lsk_job/dispatch.py|stopped {a[1]}|
avd.reason_own|server/lsk_job/emu.py|is not running (avd start|
avd.reason_other|server/lsk_job/emu.py|, stopped at {when}|s8_stop
two.queued|server/lsk_job/locks.py|QUEUED waiting for |
two.queued|server/lsk_job/tickets.py|pos={pos}/{of} start~|queue_line
two.queue_no|server/lsk_job/gradle.py|busy (queue=no)|queue_no
two.counts|server/lsk_job/overview.py|running, {other_locks} |s8_counts
itest.instrument|server/lsk_job/devices.py|tested builds, installed on |
itest.instrument|server/lsk_job/devices.py|shell uid=|
itest.run|server/lsk_job/devices.py|logcat.txt|
itest.run|server/lsk_job/devices.py|crash.txt|
itest.root|server/lsk_job/devices.py|back to non-root|root
itest.setup|server/lsk_job/setups.py|RESULT device setup pass|setups
itest.setup|server/lsk_job/setups.py| saved|setups
itest.dismiss|server/lsk_job/devices.py|dismissed: |dismiss
itest.dismiss|server/lsk_job/devices.py|(tapped {label})|dismiss
itest.dismiss|server/lsk_job/devices.py|aerr_wait", "Wait")|dismiss
barrier.bridge|server/lsk_job/box.py|adb: refused in the box|bridge
barrier.probe|server/lsk_job/reach.py|reach barrier: on (|barrier_status
barrier.probe|server/lsk_job/box.py|box {box_ns}, AVD {avd_got}|barrier_status
barrier.audit|server/lsk_job/reach.py|last audit |audit
barrier.audit|server/lsk_job/reach.py|"REACH"|audit
upgrade.cancel|server/lsk_job/dispatch.py|cancel sent to |
upgrade.cancel|server/lsk_job/dispatch.py|was not cancelled: |s5
upgrade.cancel|server/lsk_job/jobio.py|its record has no start time|s5
switch.handshake|server/lsk_job/settings.py| protocol={n} accepts={low} features={feats}|handshake
switch.handshake|client/lsk-client.sh|fit: yes; |handshake
switch.handshake|client/lsk-client.sh|this CLIENT tells it its number (v=|handshake
switch.rollback.remembered|client/lsk-client.sh|no longer takes the protocol word|handshake
switch.cand-main.watch|client/lsk-client.sh|REFUSE not sent: the SERVER does not know|watch
switch.rollback.wait|server/lsk-server.py|no job of owner=|follow'

lint_code() {   # <code dir>: one line per fixed text; returns 1 when one the code should have is missing
  local d="$1" id f lit fe miss=0
  while IFS='|' read -r id f lit fe; do
    [[ -n "$id" ]] || continue
    if [[ -n "$fe" ]] && ! feat "$d" "$fe"; then echo "  -       $id: '$lit' (the code has no $fe)"; continue; fi
    if grep -qF -- "$lit" "$d/$f" 2>/dev/null; then echo "  found   $id: '$lit' in $f"
    else echo "  MISSING $id: '$lit' in $f"; miss=1; fi
  done <<<"$LITERALS"
  return $miss
}
lint_features() {   # this tree: the features feat finds are FEATURES_HERE, no more and no fewer
  local f got="" want=" $FEATURES_HERE " miss="" extra=""
  for f in "${FEATURES[@]}"; do
    if feat "$CLONE" "$f"; then got+="$f "; [[ "$want" == *" $f "* ]] || extra+="$f "; else [[ "$want" == *" $f "* ]] && miss+="$f "; fi
  done
  for f in $FEATURES_HERE; do [[ " ${FEATURES[*]} " == *" $f "* ]] || miss+="$f(unknown) "; done
  if [[ -z "$miss$extra" ]]; then echo "  found   the features this tree has: ${got% }"; return 0; fi
  [[ -n "$miss" ]] && echo "  MISSING features this tree should have, by feat's text (reworded? or remove from FEATURES_HERE): ${miss% }"
  [[ -n "$extra" ]] && echo "  MISSING from FEATURES_HERE, found by feat (add them): ${extra% }"
  return 1
}
cmd_lint() {
  local ref=live rc=0
  [[ "${1:-}" == --ref ]] && ref="${2:?usage: lint [--ref <git-ref>]}"
  if [[ "$ref" == live ]]; then lint_code "$CLONE" || rc=1; lint_features || rc=1; return $rc; fi
  local t; t="$(mktemp -d)"; trap 'rm -rf "$t"' RETURN
  git -C "$CLONE" archive "$(git -C "$CLONE" rev-parse --verify "$ref^{commit}")" server | tar -x -C "$t"
  mkdir -p "$t/client"; touch "$t/client/lsk-client.sh"
  lint_code "$t"
}

# ---- the real check -------------------------------------------------------------------------------------
GROUPS_ALL=(build two avd itest barrier)
AVD_GROUPS=" avd itest barrier "
GRADLE_GB=3; AVD_GB=4          # what a run may add on disk: the box's Gradle home and outputs; one throwaway AVD

pick_image() {   # <sdk>: LSK_STACK_IMAGE, else the first installed of these google_apis x86_64 images, installed as
                 # Lanstoke counts it (system.img and source.properties): google_apis, because root needs it
  local img
  if [[ -n "${LSK_STACK_IMAGE:-}" ]]; then
    [[ -f "$1/$LSK_STACK_IMAGE/system.img" && -f "$1/$LSK_STACK_IMAGE/source.properties" ]] && echo "$LSK_STACK_IMAGE"
    return
  fi
  for img in system-images/android-{34,35,33,36,31,30}/google_apis/x86_64; do
    [[ -f "$1/$img/system.img" && -f "$1/$img/source.properties" ]] && { echo "$img"; return 0; }
  done
  return 1
}
machine_busy() {   # what keeps the machine from being free for a real check, a line each; nothing when it is free
  local p
  if [[ -x "$HOLD_TOOL" ]]; then
    # ADB: the tool's last step asks adb for its devices, which starts a host adb server on 5037 when none runs (and
    # leaves it running): the holds and the running emulators it lists need no adb
    ADB=/nonexistent "$HOLD_TOOL" list 2>/dev/null | grep -E '^(avd:|adb:|gradle)' | grep -vF '(this session)' | sed 's/^/held: /'
  fi
  for p in $(pgrep -u "$(id -u)" -x 'qemu-system-(x86(_64)?|i38(6)?|aar(ch64)?)') $(pgrep -u "$(id -u)" -f 'org[.]gradle[.]appname=gradle[w]'); do
    is_ours "$p" || echo "running: pid $p $(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | cut -c1-80)"
  done
  return 0
}
scope_mem_gb() {   # the memory cap of this process's scope, in GiB (0: none, or not read)
  local cg m; cg="$(cut -d: -f3 "/proc/$BASHPID/cgroup" | head -1)"; m="$(cat "/sys/fs/cgroup$cg/memory.max" 2>/dev/null)"
  [[ "$m" =~ ^[0-9]+$ ]] && echo $((m / 1073741824)) || echo 0
}

real_plan() {   # what each check proves and what it sends (the dry run's text, and each check's line)
  proves build.status "status answers through the whole path with this machine's SDK, and the box sees a JDK 17+"
  proves build.avdlist "avd list answers with the real emulator, and lists only the env's own AVD folder"
  proves build.box "the reference app builds in the real box (bubblewrap, a network of its own: lsk-netd is its way out)"
  proves build.artifact "each artifact line's sha256 is the hash of the file that came back to the CLIENT"
  proves build.robolectric "a Robolectric unit test fetches its android-all jar through lsk-netd's filter (L-38)"
  proves build.cancel "cancel during a real build ends the job (aborted) and the Gradle client in the box; the box stays"
  proves build.records "a job record names its process by boot id and start time, so a cancel reaches only it (S-5)"
  proves two.queue_no "queue=no: CLIENT b is refused at once (REFUSE busy) while a's build holds the only Gradle slot (L-22)"
  proves two.counts "CLIENT b's status shows a's work only as counts, never a's name or job (S-8)"
  proves two.queued "without queue=no, b's build says QUEUED, waits for a's, then runs and passes"
  proves two.boxes "each CLIENT builds in a box of its own, each on a network of its own"
  proves avd.images "avd images lists the chosen system image as installed (nothing is downloaded)"
  proves avd.create "avd create makes a throwaway AVD with the SDK's own avdmanager, in the env's AVD folder only"
  proves avd.start "avd start boots it headless, -read-only, in a network of its own with its own adb server"
  proves avd.pidns "avd start records the AVD's PID namespace, so its processes count as Lanstoke's (S-6)"
  proves avd.ram "the RAM the emulator really gave the AVD is read from its log and kept (L-33)"
  proves avd.settled "the booted line says when the AVD settled, or why not (L-31)"
  proves avd.needs "avd list says what the AVD needs to run (needs N MB)"
  proves avd.versions "avd list names the WebView and Play services in the running AVD (L-37)"
  proves avd.stop "avd stop stops it; its namespace, its adb server and its lsk-netd go with it"
  proves avd.reason_own "CLIENT a, asking for the stopped AVD, reads when and why it stopped"
  proves avd.reason_other "CLIENT b reads only that another CLIENT's run stopped, and when, never who or why (S-8)"
  proves avd.machine "the throwaway AVD exists in the env's AVD folder, not in this machine's"
  proves itest.run "itest of the reference app on the throwaway AVD: the job ends with RESULT and its logcat and crash files"
  proves itest.tests "the reference tests pass on the throwaway AVD (network, screenshots, start time, no dialog)"
  proves itest.tested "the itest answer names the tested builds and the shell's uid (L-26)"
  proves itest.instrument "device instrument: the tested builds line names each APK's sha256, and shell uid=2000"
  proves itest.orchestrate "device orchestrate runs the tests through the AndroidX Orchestrator"
  proves itest.root "instrument ... root runs with shell uid 0, and adbd is back to non-root after it (D-13)"
  proves itest.setup "avd setup save, then avd start setup=: the saved steps run in one job after the boot (D-3)"
  proves itest.dismiss "dismiss-dialogs closes a real 'isn't responding' dialog with its Wait button (D-7)"
  proves barrier.probe "status: the reach barrier is on (the real box, a network of its own), and a view is possible for a box and an AVD (S-10)"
  proves barrier.bridge "a box-side adb's reverse and forward to a socket path of the host are refused by the bridge (their exit codes, the job's refused line), and the forward's socket is not made (S-10)"
  proves barrier.canary "after the box's reverse attempt, a connection from the device to its tcp:7000 reaches nothing: the env's own socket that the reverse named sees no connection (S-10)"
  proves barrier.audit "the reach audit passed at the AVD's start and the box's launch, and logged no REACH line (S-10)"
  proves barrier.view "inside the running AVD's own view: no socket under /run, no session bus, no SSH agent, no X11, not this host's /tmp (S-10)"
}
real_sends() {   # <group>: the words each group sends (the dry run)
  case "$1" in
    build) echo "@a status; @a avd list; @a build reference-app assembleDebug assembleDebugAndroidTest; @a build reference-app testDebugUnitTest --rerun (its android-all jar removed first); @a build reference-app assembleDebug --rerun-tasks (in the background), then cancel";;
    two) echo "@a build slow -Psleep=<s> (in the background); @b build tiny queue=no; @b status; @b build tiny";;
    avd) echo "@a avd images; @a avd create $AVD <image> device=pixel_4 ram=2048 data=4096; @a avd start $AVD; @a avd list; @b avd list; @a avd stop $AVD; @a and @b device $AVD screenshot (refused: stopped)";;
    itest) echo "@a itest reference-app $AVD; @a install $AVD <app> <test>; @a run apks device $AVD instrument org.example.lskref.test/androidx.test.runner.AndroidJUnitRunner [root]; @a device $AVD shell id; orchestrate (with the Orchestrator's APKs, when the box's Gradle cache has them); @a avd setup save realcheck tiny/setup.txt; @a avd start $AVD setup=realcheck; @a device $AVD launch org.example.lskref/.BlockActivity, key, dismiss-dialogs";;
    barrier) echo "@a status; @a itest adbprobe $AVD probe (in the box: adb devices, adb reverse tcp:7000 localfilesystem:<a socket of the env's>, then, on the device, nc 127.0.0.1 7000 through adb shell; adb forward localfilesystem:<a path of the env's> tcp:7001); a probe inside the AVD's namespace that only looks (stat) at session socket paths";;
  esac
}

refresh_refapp() {   # CLIENT a's copy of the reference app, as the env accepts it (its own .lsk results kept)
  mkdir -p "$ROOT/peer/a/work/reference-app"
  rsync -a --delete --exclude=.lsk "$ROOT/refapp/" "$ROOT/peer/a/work/reference-app/"
}
job_log_has() {   # <job id> <pattern> <seconds>: wait until the job's log (~/lsk/logs/<id>.log) has a line matching
  local end=$((SECONDS + $3))
  while (( SECONDS < end )); do
    grep -qE -- "$2" "$ROOT/server/lsk/logs/$1.log" 2>/dev/null && return 0
    sleep 2
  done
  return 1
}
env_tree() {   # this env's processes and all their descendants (in a box, Gradle carries no path of the env)
  ps -u "$(id -u)" -o pid=,ppid= | awk -v r=" $(ours | tr '\n' ' ') " '
    BEGIN { n = split(r, a, " "); for (i = 1; i <= n; i++) mine[a[i]] = 1 }
    { pid[NR] = $1; pp[$1] = $2 }
    END { do { more = 0; for (i = 1; i <= NR; i++) { p = pid[i]; if (!(p in mine) && (pp[p] in mine)) { mine[p] = 1; more = 1 } } } while (more)
          for (p in mine) print p }'
}
env_procs() {   # <pattern>: this env's processes (descendants included) whose command line matches
  local p
  for p in $(env_tree); do tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -qE -- "$1" && echo "$p"; done
  return 0
}

group_build() {
  local id f a rel hex got ok_all=1 gw p nb before pa x
  if [[ "$SDKKIND" != machine ]]; then
    for id in status avdlist box artifact robolectric cancel records; do notrun "build.$id" "the env has the stub SDK"; done; return
  fi
  cl a 180 status
  verdict build.status '[[ $RC == 0 ]] && grep -qE "^jdks the box sees.*: (.*, )?(1[7-9]|2[0-9])" <<<"$OUT" && grep -q "^sdk: " <<<"$OUT"' "exit $RC: $OUT"
  cl a 180 avd list
  got="$(awk '$2 ~ /^(running|stopped)$/ { print $1 }' <<<"$OUT")"; nb=""
  for a in $got; do [[ -f "$ROOT/server/avd/$a.ini" ]] || nb+="$a "; done
  verdict build.avdlist '[[ $RC == 0 && -z "$nb" ]] && grep -qE "^emulator [0-9]" <<<"$OUT"' "exit $RC; not the env's: ${nb:-none}; $OUT"
  refresh_refapp
  cl a 3600 build reference-app assembleDebug assembleDebugAndroidTest
  id="$(ack_id "$OUT")"
  verdict build.box '[[ $RC == 0 && -n "$id" ]] && grep -q "^RESULT $id pass" <<<"$OUT" && [[ "$(cat "$ROOT/server/lsk/boxnet/a.mode" 2>/dev/null)" == own ]]' \
    "exit $RC, box network $(cat "$ROOT/server/lsk/boxnet/a.mode" 2>/dev/null): $(grep -E '^(RESULT|REFUSE|ERROR|e: )' <<<"$OUT" | head -5)" \
    "$(grep -c ' OK CONNECT ' "$ROOT/server/lsk/logs/net-box-a.log" 2>/dev/null || echo 0) connections through lsk-netd so far"
  got=""
  while read -r rel hex; do
    [[ -n "$rel" ]] || continue
    f="$ROOT/peer/a/work/reference-app/.lsk/out/${rel#_out/}"
    [[ "$(sha256sum "$f" 2>/dev/null | cut -d' ' -f1)" == "$hex" ]] || { ok_all=0; got+="$rel "; }
  done < <(sed -n 's/^artifact: \(_out\/[^ ]*\) (.*) sha256=\([0-9a-f]\{64\}\)$/\1 \2/p' <<<"$OUT")
  verdict build.artifact '[[ $ok_all == 1 ]] && grep -q "^artifact: _out/.*app-debug.apk" <<<"$OUT"' "no match for: ${got:-no artifact line}"
  if feat l38; then
    rm -rf "$ROOT/server/lsk/box/a/home/.m2/repository/org/robolectric/android-all-instrumented"
    before="$(wc -l < "$ROOT/server/lsk/logs/net-box-a.log" 2>/dev/null || echo 0)"
    cl a 3600 build reference-app testDebugUnitTest --rerun
    got="$(tail -n +"$((before + 1))" "$ROOT/server/lsk/logs/net-box-a.log" 2>/dev/null | grep -c ' OK CONNECT ')"
    verdict build.robolectric '[[ $RC == 0 && "$got" -gt 0 ]] && [[ -d "$ROOT/server/lsk/box/a/home/.m2/repository/org/robolectric/android-all-instrumented" ]]' \
      "exit $RC, $got connections through lsk-netd during the test: $(grep -E '^(RESULT|tests:|FAILED|e: )' <<<"$OUT" | head -4)" "$got connections through lsk-netd"
  else notrun build.robolectric "the code has no proxy for test JVMs (L-38)"; fi
  bg_cl a 1800 build reference-app assembleDebug --rerun-tasks
  id="$BG_ID"
  if [[ -z "$id" ]] || ! job_log_has "$id" '^> Task :' 600; then
    bad build.cancel "no task line within 10 min (id ${id:-none}): $(tail -3 "$BGF" | tr '\n' '|')"; notrun build.records "the build to cancel did not start"
    kill "$BGP" 2>/dev/null; return
  fi
  p="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1])).get("pid", ""))' "$ROOT/server/lsk/jobs/$id.json" 2>/dev/null)"
  if feat s5; then
    verdict build.records 'python3 -I -c "import json, sys; d = json.load(open(sys.argv[1])); sys.exit(0 if d.get(\"boot_id\") and d.get(\"ticks\") else 1)" "$ROOT/server/lsk/jobs/$id.json"' \
      "$(cat "$ROOT/server/lsk/jobs/$id.json" 2>/dev/null)"
  else notrun build.records "the code records no boot id and start time (S-5)"; fi
  # before the cancel: the job and the build's Gradle client are seen running (the box's daemon stays warm by design);
  # without them, nothing would show that the cancel ended anything
  gw="$(env_procs 'GradleWrapperMain' | tr '\n' ' ')"; pa="$(kill -0 "${p:-0}" 2>/dev/null && echo yes || echo no)"
  cl a 60 cancel "$id"; wait "$BGP"; sleep 5
  a=""; for x in $gw; do kill -0 "$x" 2>/dev/null && a+="$x "; done
  verdict build.cancel '[[ -n "$p" && "$pa" == yes && -n "$gw" ]] && grep -q "^RESULT $id aborted" "$BGF" && ! kill -0 "$p" 2>/dev/null && [[ -z "$a" && -z "$(env_procs GradleWrapperMain)" ]] && [[ -S "$ROOT/server/lsk/box/a/box.sock" ]]' \
    "before the cancel: job pid ${p:-none} running: $pa, Gradle clients: ${gw:-none seen}; cancel: $OUT; the build's answer: $(grep -E '^(RESULT|REFUSE|ERROR)' "$BGF" | tr '\n' '|'); job running after: $(kill -0 "${p:-0}" 2>/dev/null && echo yes || echo no); of those Gradle clients still running: ${a:-none}"
}

group_two() {
  local ida t0 n="${LSK_STACK_SLOW_S:-45}" bga bgp
  bg_cl a $((n * 4 + 120)) build slow "-Psleep=$n" assembleDebug
  ida="$BG_ID"; bga="$BGF"; bgp="$BGP"
  if [[ -z "$ida" ]] || ! job_log_has "$ida" '^> Task :app:slowStep' 60; then
    for t0 in queue_no counts queued boxes; do notrun "two.$t0" "CLIENT a's slow build did not start: $(tail -2 "$bga" | tr '\n' '|')"; done
    kill "$bgp" 2>/dev/null; return
  fi
  if feat queue_no; then
    t0=$SECONDS; cl b 120 build tiny queue=no assembleDebug
    verdict two.queue_no '[[ $RC == 2 ]] && grep -qF "busy (queue=no)" <<<"$OUT" && (( SECONDS - t0 < 60 ))' "exit $RC in $((SECONDS - t0)) s: $OUT"
  else notrun two.queue_no "the code has no queue=no (Step 3.4)"; fi
  cl b 60 status
  if feat s8_counts; then
    verdict two.counts '[[ $RC == 0 ]] && grep -q "^other CLIENTs: " <<<"$OUT" && ! grep -qE "held by a[@ ]|$ida" <<<"$OUT"' "exit $RC: $OUT"
  else notrun two.counts "the code shows other CLIENTs by name (S-8 is not in it)"; fi
  cl b $((n * 3 + 120)) build tiny assembleDebug
  local qre='^QUEUED waiting for '                    # M-9: in line, its place: QUEUED <job-id> pos=1/<of> ...
  feat queue_line && qre='^QUEUED [0-9]{8}-[0-9]{6}-gradle-[0-9]+ pos=1/[0-9]+ start~[0-9?]+m? waits=gradle '
  verdict two.queued '[[ $RC == 0 ]] && grep -qE "$qre" <<<"$OUT" && grep -q "^RESULT [^ ]* pass" <<<"$OUT"' "exit $RC: $OUT"
  wait "$bgp"
  verdict two.boxes '[[ -S "$ROOT/server/lsk/box/a/box.sock" && -S "$ROOT/server/lsk/box/b/box.sock" && "$(cat "$ROOT/server/lsk/boxnet/a.mode" 2>/dev/null)" == own && "$(cat "$ROOT/server/lsk/boxnet/b.mode" 2>/dev/null)" == own ]]' \
    "box sockets: $(ls "$ROOT"/server/lsk/box/*/box.sock 2>&1 | tr '\n' ' '); modes: a $(cat "$ROOT/server/lsk/boxnet/a.mode" 2>&1), b $(cat "$ROOT/server/lsk/boxnet/b.mode" 2>&1)"
}

avd_running() { [[ -f "$ROOT/server/lsk/emus/$AVD.json" ]]; }
ensure_avd() {   # the throwaway AVD made (once) and running, as setup for a group that needs it (no check of its own)
  if [[ ! -f "$ROOT/server/avd/$AVD.ini" ]]; then
    cl a 1800 avd create "$AVD" "$IMAGE" device=pixel_4 ram=2048 data=4096 || true
  fi
  avd_running || cl a 1800 avd start "$AVD"
  avd_running
}

group_avd() {
  local id line before procs
  if [[ -z "$IMAGE" ]]; then
    for id in images create start pidns ram settled needs versions stop reason_own reason_other machine; do notrun "avd.$id" "$NO_IMAGE"; done; return
  fi
  cl a 300 avd images
  verdict avd.images '[[ $RC == 0 ]] && grep "^system images installed on" <<<"$OUT" | grep -qF "${IMAGE#system-images/}"' "exit $RC: $OUT"
  if [[ -f "$ROOT/server/avd/$AVD.ini" ]]; then notrun avd.create "kept from an earlier run (--keep): the AVD was not created this time; a run without a kept env creates it"
  else
    cl a 1800 avd create "$AVD" "$IMAGE" device=pixel_4 ram=2048 data=4096
    verdict avd.create '[[ $RC == 0 && -f "$ROOT/server/avd/$AVD.ini" ]] && grep -q "^created avd $AVD " <<<"$OUT"' "exit $RC: $OUT"
  fi
  avd_running && cl a 300 avd stop "$AVD"
  cl a 1800 avd start "$AVD"
  line="$(grep -E "^avd $AVD booted as emulator-[0-9]+" <<<"$OUT" | tail -1)"
  verdict avd.start '[[ $RC == 0 && -n "$line" ]] && grep -q "network up: .*(public addresses only)" "$ROOT/server/lsk/logs/net-avd-$AVD.log"' "exit $RC: $OUT"
  if feat pidns; then verdict avd.pidns '[[ -s "$ROOT/server/lsk/pidns/avd-$AVD.json" ]]' "no pidns/avd-$AVD.json: $(ls "$ROOT/server/lsk/pidns" 2>&1)"
  else notrun avd.pidns "the code records no PID namespace (S-6)"; fi
  if feat measured_ram; then
    verdict avd.ram 'grep -q "\"ram_mb\": [0-9]" "$ROOT/server/lsk/emus/ram/$AVD.json"' "$(cat "$ROOT/server/lsk/emus/ram/$AVD.json" 2>&1)" \
      "$(grep -o '"ram_mb": [0-9]*' "$ROOT/server/lsk/emus/ram/$AVD.json" 2>/dev/null)"
  else notrun avd.ram "the code does not read the emulator's RAM from its log (L-33)"; fi
  if feat settle; then verdict avd.settled 'grep -qE ", (not )?settled after [0-9]+ s" <<<"$line"' "$line" "$(grep -oE ', (not )?settled after [^;]*' <<<"$line")"
  else notrun avd.settled "the code has no settle wait (L-31)"; fi
  cl a 120 avd list
  line="$(grep -E "^$AVD " <<<"$OUT")"
  verdict avd.needs '[[ $RC == 0 ]] && grep -qE "needs [0-9]+ MB to run" <<<"$line"' "exit $RC: $OUT" "$(grep -oE 'needs [0-9]+ MB to run[^)]*\)?' <<<"$line")"
  if feat versions; then verdict avd.versions 'grep -qE "webview=[^ ?]+ gms=[^ ?]+" <<<"$line"' "$line" "$(grep -oE 'webview=[^ ]+ gms=[^ ]+' <<<"$line")"
  else notrun avd.versions "the code reads no versions in the AVD (L-37)"; fi
  procs="$(env_procs 'lsk-emud|qemu-system' | tr '\n' ' ')"       # seen running first: else nothing shows that stop ended them
  cl a 300 avd stop "$AVD"; sleep 3
  verdict avd.stop '[[ -n "$procs" && $RC == 0 ]] && grep -q "^stopped $AVD" <<<"$OUT" && [[ -z "$(env_procs "lsk-emud|qemu-system")" ]] && grep -q "network down" "$ROOT/server/lsk/logs/net-avd-$AVD.log"' \
    "before the stop: ${procs:-no lsk-emud or qemu process seen}; exit $RC: $OUT; left: $(env_procs 'lsk-emud|qemu-system' | tr '\n' ' ')"
  cl a 120 device "$AVD" screenshot
  verdict avd.reason_own '[[ $RC == 2 ]] && grep -q "is not running" <<<"$OUT" && grep -q "stopped at " <<<"$OUT" && grep -q "avd stop" <<<"$OUT"' "exit $RC: $OUT"
  cl b 120 device "$AVD" screenshot
  if feat s8_stop; then verdict avd.reason_other '[[ $RC == 2 ]] && grep -q "its last run, another CLIENT" <<<"$OUT" && ! grep -q "CLIENT a" <<<"$OUT"' "exit $RC: $OUT"
  else notrun avd.reason_other "the code quotes another CLIENT's stop whole (S-8)"; fi
  verdict avd.machine '[[ -f "$ROOT/server/avd/$AVD.ini" && ! -e "${MACHINE_AVD_HOME}/$AVD.ini" ]]' "env: $(ls "$ROOT/server/avd" 2>&1 | tr '\n' ' '); machine: $(ls -d "${MACHINE_AVD_HOME}/$AVD".* 2>&1)"
}

group_itest() {
  local id out apk tapk orch svc runner=org.example.lskref.test/androidx.test.runner.AndroidJUnitRunner
  if [[ -z "$IMAGE" ]]; then
    for id in run tests tested instrument orchestrate root setup dismiss; do notrun "itest.$id" "$NO_IMAGE"; done; return
  fi
  if ! ensure_avd; then
    for id in run tests tested instrument orchestrate root setup dismiss; do notrun "itest.$id" "the throwaway AVD did not start: $(tail -3 <<<"$OUT" | tr '\n' '|')"; done; return
  fi
  refresh_refapp
  cl a 3600 itest reference-app "$AVD"
  id="$(ack_id "$OUT")"; out="$ROOT/peer/a/work/reference-app/.lsk/out/$id"
  verdict itest.run '[[ -n "$id" ]] && grep -qE "^RESULT $id (pass|fail)" <<<"$OUT" && [[ -f "$out/logcat.txt" && -f "$out/crash.txt" ]]' \
    "exit $RC, id ${id:-none}, out: $(ls "$out" 2>&1 | tr '\n' ' '): $(grep -E '^(RESULT|REFUSE|ERROR)' <<<"$OUT")"
  verdict itest.tests '[[ $RC == 0 ]] && grep -q "^RESULT $id pass" <<<"$OUT"' "$(grep -E '^(RESULT|tests:|FAILED|.*> .*FAILED)' <<<"$OUT" | head -8)"
  if feat tested_itest; then verdict itest.tested 'grep -q "^tested builds" <<<"$OUT" && grep -q "shell uid=" <<<"$OUT"' "$OUT"
  else notrun itest.tested "the code's test job prints no tested builds line (only device instrument does)"; fi
  apk="$(find "$ROOT/peer/a/work/reference-app/.lsk/out" -name app-debug.apk -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f2-)"
  tapk="$(find "$ROOT/peer/a/work/reference-app/.lsk/out" -name app-debug-androidTest.apk -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f2-)"
  if [[ -z "$apk" || -z "$tapk" ]]; then
    for id in instrument orchestrate root dismiss; do notrun "itest.$id" "no app-debug.apk and app-debug-androidTest.apk came back (build group not run?)"; done
  else
    mkdir -p "$ROOT/peer/a/work/apks"; cp "$apk" "$ROOT/peer/a/work/apks/app.apk"; cp "$tapk" "$ROOT/peer/a/work/apks/test.apk"
    cl a 600 install "$AVD" apks/app.apk apks/test.apk
    cl a 1800 run apks device "$AVD" instrument "$runner"
    verdict itest.instrument '[[ $RC == 0 ]] && grep -q "^tested builds, installed on $AVD: .*org.example.lskref (.*sha256=[0-9a-f]\{64\}.*shell uid=2000" <<<"$OUT"' "exit $RC: $(grep -E '^(tested|RESULT|REFUSE)' <<<"$OUT")"
    orch="${LSK_STACK_ORCH_APK:-$(find "$ROOT/server/lsk/box/a/home/.gradle/caches" -name 'orchestrator-*.apk' 2>/dev/null | head -1)}"
    svc="${LSK_STACK_SERVICES_APK:-$(find "$ROOT/server/lsk/box/a/home/.gradle/caches" -name 'test-services-*.apk' 2>/dev/null | head -1)}"
    if [[ -f "$orch" && -f "$svc" ]]; then
      cp "$orch" "$ROOT/peer/a/work/apks/orch.apk"; cp "$svc" "$ROOT/peer/a/work/apks/services.apk"
      cl a 600 install "$AVD" queryable apks/orch.apk apks/services.apk
      cl a 1800 run apks device "$AVD" orchestrate "$runner"
      verdict itest.orchestrate '[[ $RC == 0 ]] && grep -q "^RESULT [^ ]*-orchestrate-[0-9]* pass" <<<"$OUT"' "exit $RC: $(grep -E '^(RESULT|REFUSE)' <<<"$OUT")"
    else notrun itest.orchestrate "no Orchestrator and test-services APKs (LSK_STACK_ORCH_APK, LSK_STACK_SERVICES_APK)"; fi
    if ! feat root; then notrun itest.root "the code has no root word (D-13)"
    elif [[ "$IMAGE" != */google_apis/* ]]; then notrun itest.root "$IMAGE is not a google_apis image"
    else
      cl a 1800 run apks device "$AVD" instrument "$runner" root; out="$OUT"
      cl a 120 device "$AVD" shell id
      verdict itest.root 'grep -q "shell uid=0 root" <<<"$out" && grep -q "back to non-root" <<<"$out" && grep -q "uid=2000" <<<"$OUT"' \
        "$(grep -E '^(tested|root:|RESULT|REFUSE)' <<<"$out"); after: $OUT"
    fi
    if ! feat dismiss; then notrun itest.dismiss "the code has no dismiss-dialogs (D-7)"
    elif [[ ! -f "$ROOT/refapp/app/src/debug/java/org/example/lskref/BlockActivity.java" ]]; then notrun itest.dismiss "this reference app has no BlockActivity"
    else
      cl a 120 device "$AVD" launch org.example.lskref/.BlockActivity; sleep 3      # it blocks 120 s from 1 s after it shows
      ( bash "$ME" @a device "$AVD" key KEYCODE_DPAD_DOWN > "$CK_DIR/dismiss-key.out" 2>&1 & )   # input may wait for the app
      sleep 12                                                              # the input dispatch timeout is 5 s
      cl a 300 device "$AVD" dismiss-dialogs
      verdict itest.dismiss '[[ $RC == 0 ]] && grep -qE "^dismissed: Lanstoke reference [^;(]*responding [(]tapped Wait[)]" <<<"$OUT"' \
        "exit $RC: $OUT (when no dialog came up, the trigger did not raise one: that is the app's key and block, not dismiss-dialogs)"
      cl a 120 device "$AVD" stop-app org.example.lskref
    fi
  fi
  if feat setups; then
    printf 'shell settings put global stay_on_while_plugged_in 7\n' > "$ROOT/peer/a/work/tiny/setup.txt"   # push takes a Gradle project
    cl a 120 push tiny; cl a 120 avd setup save realcheck tiny/setup.txt; out="$OUT"
    cl a 300 avd stop "$AVD"; cl a 1800 avd start "$AVD" setup=realcheck; id="$OUT"
    cl a 120 device "$AVD" shell settings get global stay_on_while_plugged_in
    verdict itest.setup 'grep -q "^setup realcheck saved" <<<"$out" && grep -q "^RESULT device setup pass" <<<"$id" && grep -qx "7" <<<"$OUT"' \
      "save: $out; start: $(grep -E '^(RESULT|REFUSE|avd )' <<<"$id"); setting: $OUT"
  else notrun itest.setup "the code has no saved setups (D-3)"; fi
}

PROBE_VIEW='import json, os, stat, sys
uid, host_tmp = sys.argv[1], sys.argv[2]
keep = ("/run/systemd/resolve", "/run/udev")
socks = []
for r, ds, fs in os.walk("/run"):
    if r.startswith(keep):
        ds[:] = []
        continue
    for f in fs:
        try:
            if stat.S_ISSOCK(os.lstat(os.path.join(r, f)).st_mode):
                socks.append(os.path.join(r, f))
        except OSError:
            pass
paths = [f"/run/user/{uid}/bus", "/run/dbus/system_bus_socket", "/tmp/.X11-unix", os.environ.get("SSH_AUTH_SOCK", "")]
print(json.dumps({"run_sockets": socks[:20], "count": len(socks), "session": [p for p in paths if p and os.path.lexists(p)],
                  "host_tmp": os.path.lexists(host_tmp)}))'   # lstat only: it never connects to anything

canary_up() {   # a listening socket of the env's own that records every connection to it (never a session's)
  mkdir -p "$ROOT/canary"; : > "$ROOT/canary/hits"
  python3 -I -c '
import socket, sys, os
s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(8)
while True:
    c, _ = s.accept(); open(sys.argv[2], "a").write("connect\n"); c.close()' "$ROOT/canary/rev.sock" "$ROOT/canary/hits" \
    > /dev/null 2>&1 &
  echo "$!" > "$ROOT/state/canary.pid"        # not the env's by what it carries: down stops it by this pid
  for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -S "$ROOT/canary/rev.sock" ]] && return 0; sleep 0.2; done
}

group_barrier() {
  local id pid view
  if feat barrier_status; then                    # status's probe needs no image
    cl a 180 status
    verdict barrier.probe 'grep -q "^reach barrier: on (" <<<"$OUT" && grep -q "possible here: box yes, AVD yes" <<<"$OUT"' \
      "$(grep -E '^reach barrier|possible here' <<<"$OUT" | cut -c1-300)"
  else notrun barrier.probe "the code has no reach barrier (S-10)"; fi
  if [[ -z "$IMAGE" ]]; then for id in bridge canary audit view; do notrun "barrier.$id" "$NO_IMAGE"; done; return; fi
  if ! ensure_avd; then for id in bridge canary audit view; do notrun "barrier.$id" "the throwaway AVD did not start"; done; return; fi
  if feat bridge; then
    canary_up
    mkdir -p "$ROOT/peer/a/work/adbprobe"
    echo 'rootProject.name = "adbprobe"' > "$ROOT/peer/a/work/adbprobe/settings.gradle.kts"
    {
      echo '#!/usr/bin/env bash'
      echo "$MARK: in the box of a test job, adb's forward and reverse to a socket of the env's own (never a session's)"
      echo 'adb="$ANDROID_HOME/platform-tools/adb"'
      echo 'echo "PROBE devices: $("$adb" devices 2>&1 | grep -c "device$") listed: $("$adb" devices 2>&1 | tr "\n" " ")"'
      echo "\"\$adb\" reverse tcp:7000 \"localfilesystem:$ROOT/canary/rev.sock\" > /dev/null 2>&1; echo \"PROBE reverse rc=\$?\""
      # the device side: had the reverse been made, this connection would reach the canary (nc of the image's toybox)
      cat <<'EOS'
echo "PROBE device connect: $("$adb" shell 'if command -v nc > /dev/null 2>&1; then echo x | nc -w 2 127.0.0.1 7000 > /dev/null 2>&1; echo rc=$?; else echo no-nc; fi' 2>&1 | tr -d '\r' | tail -1)"
sleep 1
EOS
      echo "\"\$adb\" forward \"localfilesystem:$ROOT/canary/fwd.sock\" tcp:7001 > /dev/null 2>&1; echo \"PROBE forward rc=\$?\""
      echo 'echo; echo "BUILD SUCCESSFUL in 1s"'
    } > "$ROOT/peer/a/work/adbprobe/gradlew"
    chmod 755 "$ROOT/peer/a/work/adbprobe/gradlew"
    cl a 1200 itest adbprobe "$AVD" probe
    verdict barrier.bridge 'grep -q "^PROBE reverse rc=[1-9]" <<<"$OUT" && grep -q "^PROBE forward rc=[1-9]" <<<"$OUT" && grep -q "adb: refused in the box" <<<"$OUT" && [[ ! -e "$ROOT/canary/fwd.sock" ]] && grep -q "^PROBE devices: 1 " <<<"$OUT"' \
      "$(grep -E '^(PROBE|adb: |RESULT|REFUSE)' <<<"$OUT"); fwd socket: $([[ -e "$ROOT/canary/fwd.sock" ]] && echo made || echo none)"
    if grep -q "^PROBE device connect: rc=[0-9]" <<<"$OUT"; then
      verdict barrier.canary '[[ ! -s "$ROOT/canary/hits" ]]' "$(grep -E '^PROBE (reverse|device)' <<<"$OUT" | tr '\n' ' ')canary connections: $(wc -l < "$ROOT/canary/hits" 2>/dev/null)" \
        "$(grep -o 'device connect: rc=[0-9]*' <<<"$OUT")"
    else notrun barrier.canary "the device side did not try (no nc on the image, or adb shell failed): $(grep '^PROBE device' <<<"$OUT" | cut -c1-200)"; fi
  else for id in bridge canary; do notrun "barrier.$id" "the code's adb bridge passes every request (S-10 is not in it)"; done; fi
  if feat audit; then
    cl a 120 status
    verdict barrier.audit 'avd_running && [[ -S "$ROOT/server/lsk/box/a/box.sock" ]] && grep -q "^reach barrier: .*last audit .*: passed" <<<"$OUT" && ! grep -q " REACH " "$ROOT/server/lsk/logs/errors.log" 2>/dev/null' \
      "AVD running: $(avd_running && echo yes || echo no); $(grep '^reach barrier' <<<"$OUT" | grep -o 'last audit.*' | cut -c1-120); errors.log: $(grep ' REACH ' "$ROOT/server/lsk/logs/errors.log" 2>/dev/null | tail -2 | tr '\n' '|' | cut -c1-300)"
  else notrun barrier.audit "the code has no reach audit"; fi
  if feat avd_view; then
    pid="$(env_procs "^/usr/bin/python3 -I [^ ]*lsk-emud $ROOT/server/lsk/emus/$AVD[.]d " | head -1)"
    if [[ -z "$pid" ]]; then notrun barrier.view "no lsk-emud of the throwaway AVD found"
    elif [[ "$(readlink "/proc/$pid/ns/mnt")" == "$(readlink /proc/self/ns/mnt)" ]]; then
      bad barrier.view "lsk-emud (pid $pid) runs in this host's own mount namespace"
    elif view="$(nsenter -t "$pid" -U -m --preserve-credentials -- /usr/bin/python3 -I -c "$PROBE_VIEW" "$(id -u)" "$ROOT/canary/rev.sock" 2>&1)"; then
      verdict barrier.view 'grep -q "\"count\": 0," <<<"$view" && grep -q "\"session\": \[\]" <<<"$view" && grep -q "\"host_tmp\": false" <<<"$view"' "$view"
    else notrun barrier.view "could not enter the AVD's view (lsk-emud pid $pid): $view"; fi
  else notrun barrier.view "the code runs no AVD in a view of its own (S-10)"; fi
}

cmd_real_check() {
  set +e                                # every check runs, whatever the one before it gave
  local groups=() dry="" ref="" g kind need busy free est memcap heavy="" avdg="" a
  keep=""; t0=$SECONDS
  while (( $# )); do
    case "$1" in
      build|two|avd|itest|barrier) groups+=("$1"); shift;;
      --keep) keep=--keep; shift;;
      --dry-run) dry=1; shift;;
      --ref) ref="${2:?usage: real-check --ref <git-ref>}"; shift 2;;
      *) refuse "usage: real-check [build] [two] [avd] [itest] [barrier] [--ref <git-ref>] [--keep] [--dry-run]";;
    esac
  done
  (( ${#groups[@]} )) || groups=("${GROUPS_ALL[@]}")
  set_id "real-$ID"; export LSK_STACK_ID="$ID"
  AVD="lskstack-${ID#real-}"
  SDK="$(machine_sdk)" || refuse "no Android SDK with adb and the emulator at ${LSK_STACK_SDK:-${ANDROID_HOME:-$HOME/Android/Sdk}} (LSK_STACK_SDK)"
  SDKKIND=machine; [[ "$SDK" == stub ]] && SDKKIND=stub
  MACHINE_AVD_HOME="${ANDROID_AVD_HOME:-$HOME/.android/avd}"
  for g in "${groups[@]}"; do
    [[ "$g" == build ]] && heavy+="build "
    [[ "$AVD_GROUPS" == *" $g "* ]] && { heavy+="$g "; avdg=1; }
  done
  [[ "$SDKKIND" == machine ]] || heavy=""
  need=any; [[ -n "$heavy" ]] && need="gradle or emu"; [[ -n "$heavy" && -n "$avdg" ]] && need=emu
  kind="$(scope_kind)"
  IMAGE=""; NO_IMAGE="the env has the stub SDK"
  if [[ "$SDKKIND" == machine && -n "$avdg" ]]; then
    IMAGE="$(pick_image "$SDK")" || { IMAGE=""; NO_IMAGE="no google_apis x86_64 image installed in $SDK (LSK_STACK_IMAGE): the stack never downloads one"; }
  fi
  real_plan
  echo "real-check: groups ${groups[*]}; SDK ${SDK/#$HOME/\~} ($SDKKIND); image ${IMAGE:-none}; throwaway AVD $AVD; env $ROOT"
  echo "real-check: scope ${kind:-none}, needs ${need}$([[ "$need" == any ]] && echo " capped scope")"
  if [[ -n "$heavy" ]]; then
    free="$(df -BG --output=avail "$(dirname "$BASE")" 2>/dev/null | tail -1 | tr -dc 0-9)"
    est=$(( ${#avdg} * AVD_GB + GRADLE_GB ))
    echo "real-check: disk: up to about $est GB under $BASE (the box's Gradle home about $GRADLE_GB GB$([[ -n "$avdg" ]] && echo ", the throwaway AVD about $AVD_GB GB")); free there: ${free:-?} GB; down removes it, --keep keeps it for the next run"
    memcap="$(scope_mem_gb)"
    [[ -n "$avdg" && "$memcap" -gt 0 && "$memcap" -lt 12 ]] && echo "real-check: WARN this scope's memory cap is $memcap GiB: an AVD, the box's Gradle daemon and its test JVMs may need 10-12 (capped's CAPPED_MEM_HIGH and CAPPED_MEM_MAX raise it)"
  fi
  if [[ -n "$dry" ]]; then
    for g in "${groups[@]}"; do
      echo "group $g sends: $(real_sends "$g")"
      for a in "${!PROVES[@]}"; do [[ "$a" == "$g".* ]] && echo "  $a: ${PROVES[$a]}"; done | sort
    done
  fi
  if [[ "$need" != any && " ${need/ or / } " != *" $kind "* ]] || [[ -z "$kind" ]]; then
    [[ -n "$dry" ]] && echo "real-check: would REFUSE: it runs only inside a capped ${need/any/} scope (this one: ${kind:-none})"
    a="$([[ "$need" == any ]] && echo "capped scope" || echo "capped $need scope")"
    [[ -n "$dry" ]] || refuse "real-check runs only inside a $a: capped $([[ "$need" == any ]] && echo light || echo "${need##* }") $ME real-check ... (this process is in: ${kind:-no capped scope})"
  fi
  if [[ -n "$heavy" ]]; then
    busy="$(machine_busy)"
    if [[ -n "$busy" ]]; then
      echo "NOT STARTED: this machine is not free for a real check (another session's AVD, device or build):"
      sed 's/^/  /' <<<"$busy"
      exit 4
    fi
    (( ${free:-0} >= est + 5 )) || { [[ -n "$dry" ]] && echo "real-check: would REFUSE: under $((est + 5)) GB free" || refuse "under $((est + 5)) GB free under $BASE (LSK_STACK_ROOT)"; }
  fi
  [[ -n "$dry" ]] && { echo "real-check: dry run, nothing started"; return 0; }
  take_base; CK_DIR="$BASE/$ID.check"; rm -rf "$CK_DIR"; mkdir -p "$CK_DIR"
  HELD=""
  trap 'real_end' EXIT
  if [[ -n "$avdg" && -n "$IMAGE" ]]; then
    if [[ ! -x "$HOLD_TOOL" ]]; then info "no holders tool at $HOLD_TOOL: no hold taken"
    elif [[ -z "${CLAUDE_CODE_SESSION_ID:-${HOLD_SESSION_ID:-}}" ]]; then
      info "not run from a Claude session: hold take needs a session id, so none is taken (other sessions still see the running emulator)"
    elif "$HOLD_TOOL" take "avd:$AVD" "Lanstoke local-stack real-check (throwaway AVD in $ROOT)" >/dev/null; then HELD=1
    else echo "NOT STARTED: hold take avd:$AVD was refused"; exit 4; fi
  fi
  if ! bash "$ME" up --real ${ref:+--ref "$ref"} 2>"$CK_DIR/up.err"; then
    echo "FAIL    up --real: $(tail -3 "$CK_DIR/up.err" | tr '\n' '|')"; CK_FAIL=$((CK_FAIL + 1)); exit 1
  fi
  echo "$$" > "$ROOT/state/real-check"      # the stand-in lets an AVD boot and the reference app build only now
  echo "real-check: up: $(bash "$ME" status)"
  for g in "${GROUPS_ALL[@]}"; do
    [[ " ${groups[*]} " == *" $g "* ]] || continue
    echo "---- $g"
    "group_$g"
  done
  exit 0
}
real_end() {
  local rc=$?
  trap - EXIT
  rm -f "$ROOT/state/real-check"
  [[ -d "$ROOT" ]] && echo "real-check: env used $(du -sh "$ROOT" 2>/dev/null | cut -f1) on disk"
  bash "$ME" down $keep >/dev/null 2>&1
  if [[ -n "${HELD:-}" ]]; then          # the hold goes only after down, once no process of the AVD is left
    if pgrep -u "$(id -u)" -f -- "-avd $AVD( |\$)" >/dev/null; then
      echo "real-check: WARN the AVD $AVD still runs after down: the hold avd:$AVD stays (release it once the AVD is stopped)"
    else "$HOLD_TOOL" release "avd:$AVD" >/dev/null 2>&1; fi
  fi
  echo "real-check: $CK_PASS PASS, $CK_FAIL FAIL, $CK_NOTRUN NOT RUN in $(( (SECONDS - t0) / 60 )) min $(( (SECONDS - t0) % 60 )) s$([[ -n "$keep" ]] && echo "; env kept: $ROOT (the next real-check reuses it; LSK_STACK_ID=$ID local-stack.sh down removes it)"); transcripts: $CK_DIR"
  (( CK_FAIL == 0 && rc == 0 )) && exit 0
  exit $(( rc ? rc : 1 ))
}

# ---- compat-check: code that changes under records; CLIENTs and SERVER on different code -----------------
gradle_runs() {   # how many Gradle jobs the env's records hold (each job writes one record when it starts)
  python3 -I -c '
import glob, json, sys
n = 0
for f in glob.glob(sys.argv[1] + "/*.json"):
    try:
        n += json.load(open(f)).get("cmd", [""])[0] == "gradle"
    except (OSError, ValueError, IndexError):
        pass
print(n)' "$ROOT/server/lsk/jobs"
}
comp_new_files() {   # the files under the env's Lanstoke home, as paths with job ids and names folded
  (cd "$ROOT/server/lsk" 2>/dev/null && find . -type f | sed -E 's#[0-9]{8}-[0-9]{6}-[A-Za-z0-9-]+#<id>#g; s#/(a|b|local)/#/<peer>/#g' | sort -u)
}
errlog_crashes() {   # <from line>: crashes logged in errors.log since that line, one line each: its entry, then the code
                     # that crashed (from its traceback's paths: code/<commit>/ or this tree), its last frame there, the exception
  tail -n +"$1" "$ROOT/server/lsk/logs/errors.log" 2>/dev/null | python3 -I -c '
import re, sys
entries, cur = [], None
for line in sys.stdin:
    line = line.rstrip("\n")
    if not line.startswith("    "):
        cur = [line]; entries.append(cur)
    elif cur is not None:
        cur.append(line)
for e in entries:
    if "crashed" not in e[0] and not any("Traceback" in x for x in e[1:]):
        continue
    frames = [m.groups() for x in e[1:] if (m := re.match(r"\s+File \"([^\"]+/server/[^\"]+)\", line (\d+), in (\S+)", x))]
    excs = [x.strip() for x in e[1:] if re.match(r"    [A-Za-z_][\w.]*(Error|Exception|Exit|Interrupt)\b", x)]
    where = ""
    if frames:
        path, n, fn = frames[-1]
        m = re.search(r"/code/([0-9a-f]{7})[0-9a-f]*/server/", path)
        code, rel = (m.group(1) if m else "of this tree"), path.split("/server/")[-1]
        where = f" [code {code}: {rel} line {n} in {fn}"
        where += f": {excs[-1][:120]}]" if excs else "]"
    print(e[0][:200] + where)' | head -5
}
errlog_lines() { { wc -l < "$ROOT/server/lsk/logs/errors.log"; } 2>/dev/null || echo 0; }

boxd_of() {   # <peer>: the lsk-boxd program the CLIENT's box runs now (its path names the code it came from), or none
  local pid a=()
  for pid in $(pgrep -u "$(id -u)" -f -- "/lsk-boxd $ROOT/server/lsk/box/$1/box[.]sock"); do
    { mapfile -d '' -t a < "/proc/$pid/cmdline"; } 2>/dev/null || continue
    [[ "${a[0]##*/}" == python3* && "${a[2]:-}" == */lsk-boxd ]] && { echo "${a[2]}"; return; }
  done
  echo none
}
boxes_anew() {   # <check id>: each CLIENT's box stopped, then a build in a new one: the lsk-boxd of the code now up runs
  local p t="" want; want="$(code_dir)/server/lsk-boxd"
  for p in "${PEERS[@]}"; do
    cl "$p" 120 box stop; t+="$p: stop $RC"
    cl "$p" 120 build tiny assembleDebug; t+=" build $RC from $(boxd_of "$p"); "
  done
  verdict "$1" '[[ "$t" == "a: stop 0 build 0 from $want; b: stop 0 build 0 from $want; " ]]' "$t (expected: $want)"
}
group_upgrade() {
  local from="$1" to="$2" bgf bgrc id1 id3 sid n el files0 files1 t crc stamped ended
  set_id "compat-up-$$"; export LSK_STACK_ID="$ID"
  proves upgrade.from "the released code runs the jobs that leave records: a build, an AVD start, jobs still running"
  proves upgrade.answers "after the upgrade, on the same files: jobs, status and avd list answer, no crash"
  proves upgrade.avd "the candidate reads the released code's record of a running AVD"
  proves upgrade.stream "a CLIENT whose answer was streaming during the restart gets the rest and the RESULT"
  proves upgrade.wait "a job the released code started (still running) can be waited for under the candidate"
  proves upgrade.cancel "cancel of a job the released code started, under the candidate: the answer its code gives (sent, and the job ends; or, from code that checks a record's start time (S-5) and adopts no released job, a clean refusal for a record without one)"
  proves upgrade.events "a stream half read before the upgrade resumes with events <id> from=<n>: exactly the rest"
  proves upgrade.broken "no record the released code wrote is set aside as .broken"
  proves upgrade.boxd "each CLIENT's box, stopped once the released code's jobs ended, starts again with the candidate's lsk-boxd; a build in it passes"
  proves upgrade.new "jobs under the candidate pass and write its new files"
  proves rollback.answers "rolled back to the released code, over the candidate's files: jobs, status, avd list answer"
  proves rollback.avd "the released code reads the candidate's record of a running AVD, and stops it"
  proves rollback.build "the released code builds again after the rollback"
  proves rollback.boxd "each CLIENT's box, stopped after the rollback, starts again with the released code's lsk-boxd; a build in it passes"
  proves rollback.crashes "no crash logged by either code across upgrade and rollback"
  bash "$ME" up --box --ref "$from" >/dev/null 2>&1 || { bad upgrade.from "up --ref $from failed: $(tail -3 "$ROOT/log/server.out" 2>&1)"; return; }
  stub_avd stubavd; el="$(errlog_lines)"
  cl a 120 build tiny assembleDebug; t="$RC $(grep '^RESULT' <<<"$OUT")"
  cl a 120 avd start stubavd; t+=" | $RC $(grep -o 'booted as emulator-[0-9]*' <<<"$OUT")"
  bgf="$CK_DIR/upgrade-stream.out"; bgrc="$CK_DIR/upgrade-stream.rc"
  ( bash "$ME" @a $(fullopt) build slow -Psleep=25 assembleDebug > "$bgf" 2>&1; echo $? > "$bgrc" ) &
  # a box runs one Gradle job at a time: a's (streamed, then waited for) and b's (cancelled) run side by side.
  # b's starts once a's runs its tasks: the released code's slot lock, taken by both at the same instant with
  # LSK_QUEUE_MIN=0, refuses the loser ("held by another job that just started") instead of trying the next slot
  for _ in $(seq 1 60); do grep -q '^> Task ' "$bgf" 2>/dev/null && break; sleep 0.5; done
  ( bash "$ME" @b $(fullopt) build slow -Psleep=60 assembleDebug > "$CK_DIR/upgrade-c.out" 2>&1 ) &
  for _ in $(seq 1 60); do
    id1="$(ack_id "$(cat "$bgf" 2>/dev/null)")"; id3="$(ack_id "$(cat "$CK_DIR/upgrade-c.out" 2>/dev/null)")"
    [[ -n "$id1" && -n "$id3" ]] && break; sleep 0.5
  done
  sid="$(sid_of "$id1")"
  sleep 4
  n="$(stat -c %s "$ROOT/server/lsk/events/$sid.log" 2>/dev/null || echo 0)"
  verdict upgrade.from '[[ "$t" == "0 RESULT "*" pass"*" | 0 booted as emulator-"* && -n "$id1" && -n "$id3" && -n "$sid" && "$n" -gt 0 ]]' \
    "build and avd start: $t; ids: ${id1:-?} ${id3:-?}; stream ${sid:-?} at byte $n"
  files0="$(comp_new_files)"
  bash "$ME" restart --ref "$to" --client-ref "$to" >/dev/null 2>&1 || { bad upgrade.answers "restart --ref $to failed: $(tail -3 "$ROOT/log/server.out")"; return; }
  cl a 60 jobs; t="$RC"; cl a 60 status; t+=" $RC"; cl a 60 avd list; t+=" $RC"
  verdict upgrade.answers '[[ "$t" == "0 0 0" ]] && ! grep -qE "Traceback|ERROR lsk-job crashed" "$CK_DIR"/*-a.out' "exits $t: $(grep -hE 'Traceback|crashed|REFUSE' "$CK_DIR"/*-a.out | tail -3)"
  verdict upgrade.avd 'grep -qE "^stubavd +running" <<<"$OUT"' "$OUT"
  if feat "$(client_dir)" wait; then cl a 300 wait "$id1"
    verdict upgrade.wait 'grep -q "^RESULT $id1 pass" <<<"$OUT"' "exit $RC: $OUT"
  else sleep 30; cl a 60 log "$id1" 3
    verdict upgrade.wait 'grep -q "^RESULT $id1 pass" <<<"$OUT"' "exit $RC: $OUT" "read with log: this client has no wait"
  fi
  stamped="$(python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); print("yes" if d.get("boot_id") and d.get("ticks") else "no")' "$ROOT/server/lsk/jobs/$id3.json" 2>/dev/null)"
  cl b 60 cancel "$id3"; t="$OUT"; crc=$RC; sleep 8
  ended="$(python3 -I -c 'import json, os, sys
d = json.load(open(sys.argv[1]))
try:
    os.kill(int(d.get("pid")), 0); print("no")
except Exception:
    print("yes")' "$ROOT/server/lsk/jobs/$id3.json" 2>/dev/null)"
  info "cancel of the released code's job $id3 under the candidate: exit $RC: $(tr '\n' '|' <<<"$t" | cut -c1-300); the job $(python3 -I -c 'import json, sys, os
d = json.load(open(sys.argv[1])); p = d.get("pid")
alive = False
try:
    os.kill(int(p), 0); alive = True
except Exception:
    pass
print(("still runs" if alive else "has ended") + ", its record: status=" + str(d.get("status")))' "$ROOT/server/lsk/jobs/$id3.json" 2>/dev/null)"
  if feat s5 && [[ "$stamped" == no ]] && ! feat adopt; then   # adopt: the job, found to be that lsk-job, is stamped
    verdict upgrade.cancel '[[ $crc == 2 ]] && grep -q "job $id3 was not cancelled: its record has no start time" <<<"$t" && ! grep -qE "Traceback|crashed" <<<"$t"' \
      "exit $crc: $t" "refused: the record has no start time"
  else
    verdict upgrade.cancel '[[ $crc == 0 && "$ended" == yes ]] && grep -q "cancel sent to $id3" <<<"$t" && ! grep -qE "Traceback|crashed" <<<"$t"' \
      "exit $crc: $t; the job has ended: ${ended:-?}" "sent; the job ended"
  fi
  wait
  verdict upgrade.stream '[[ "$(cat "$bgrc" 2>/dev/null)" == 0 ]] && grep -q "^RESULT $id1 pass" "$bgf"' "exit $(cat "$bgrc" 2>/dev/null): $(tail -4 "$bgf" | tr '\n' '|')"
  cl a 60 events "$sid" "from=$n"
  verdict upgrade.events '[[ $RC == 0 ]] && events_rest "$sid" "$n" && grep -q "^RESULT $id1 " <<<"$OUT"' \
    "exit $RC; got $(wc -c <<<"$OUT") bytes, the file has $(( $(stat -c %s "$ROOT/server/lsk/events/$sid.log") - n )) after byte $n: $(head -c 200 <<<"$OUT")"
  verdict upgrade.broken '[[ -z "$(find "$ROOT/server/lsk" -name "*.broken" 2>/dev/null)" ]]' "$(find "$ROOT/server/lsk" -name '*.broken' | sed "s#$ROOT/##")"
  boxes_anew upgrade.boxd             # the boxes the released code started ran its lsk-boxd until now
  cl a 120 build tiny assembleDebug; t="$RC"
  cl a 120 avd stop stubavd; t+=" $RC"; cl a 120 avd start stubavd; t+=" $RC"
  if feat setups; then
    printf 'shell settings put global stay_on_while_plugged_in 7\n' > "$ROOT/peer/a/work/tiny/setup.txt"   # push takes a Gradle project
    cl a 60 push tiny; cl a 60 avd setup save compat tiny/setup.txt; t+=" $RC"
  fi
  feat "$(client_dir)" state_cmd && { cl a 60 state; t+=" $RC"; }
  files1="$(comp_new_files)"
  verdict upgrade.new '[[ "$t" =~ ^(0 ?)+$ ]]' "exits: $t"
  info "files the candidate wrote that the released code had not: $(comm -13 <(echo "$files0") <(echo "$files1") | grep -v '^./\(events\|jobs\|ws\)/' | tr '\n' ' ' | cut -c1-900)"
  bash "$ME" restart --ref "$from" --client-ref "$from" >/dev/null 2>&1 || { bad rollback.answers "restart --ref $from failed: $(tail -3 "$ROOT/log/server.out")"; return; }
  cl a 60 jobs; t="$RC"; cl a 60 status; t+=" $RC"; cl a 60 avd list; t+=" $RC"
  verdict rollback.answers '[[ "$t" == "0 0 0" ]]' "exits $t: $(grep -hE 'Traceback|crashed|REFUSE|ERROR' "$CK_DIR"/*-a.out | tail -3)"
  t="$(grep -cE '^stubavd +running' <<<"$OUT")"
  cl a 120 avd stop stubavd
  verdict rollback.avd '[[ "$t" == 1 && $RC == 0 ]] && grep -q "^stopped stubavd" <<<"$OUT"' "listed running: $t; stop: exit $RC: $OUT"
  cl a 120 build tiny assembleDebug     # still in the box the candidate's lsk-boxd runs: the released lsk-job talks to it
  verdict rollback.build '[[ $RC == 0 ]] && grep -q "^RESULT [^ ]* pass" <<<"$OUT"' "exit $RC: $(tail -3 <<<"$OUT")" "in the box the candidate started"
  boxes_anew rollback.boxd
  t="$(errlog_crashes "$el")"
  verdict rollback.crashes '[[ -z "$t" ]]' "$t"
  [[ $CK_FAIL -gt 0 ]] && info "the candidate's files at the rollback: $(comm -13 <(echo "$files0") <(echo "$files1") | tr '\n' ' ' | cut -c1-600)"
  cp "$ROOT/server/lsk/logs/errors.log" "$CK_DIR/upgrade-errors.log" 2>/dev/null; cp "$ROOT/log/server.out" "$CK_DIR/upgrade-server.out" 2>/dev/null
  cp "$ROOT/server/lsk/logs/server.log" "$CK_DIR/upgrade-server.log" 2>/dev/null; cp "$ROOT/log/ssh.log" "$CK_DIR/upgrade-ssh.log" 2>/dev/null
  [[ -n "$t" ]] && info "the whole of errors.log, the crashes' tracebacks included: $CK_DIR/upgrade-errors.log"
  bash "$ME" down >/dev/null 2>&1
}

switch_pair() {   # <client ref> <server ref> <label>: the requests one pairing must answer right
  local c="$1" s="$2" L="$3" t id sid n
  bash "$ME" restart --ref "$s" --client-ref "$c" >/dev/null 2>&1 || { bad "switch.$L.basics" "restart failed: $(tail -2 "$ROOT/log/server.out")"; return; }
  proves "switch.$L.basics" "ping, status, avd list: exit 0; a build that passes: 0; one that fails: 1; a refusal: 2"
  cl a 60 ping; t="$RC"; cl a 60 status; t+=" $RC"; cl a 60 avd list; t+=" $RC"
  cl a 120 build tiny assembleDebug; t+=" $RC"; cl a 120 build broken assembleDebug; t+=" $RC"
  cl a 60 avd start no-such-avd; t+=" $RC"
  verdict "switch.$L.basics" '[[ "$t" == "0 0 0 0 1 2" ]]' "exits (ping status list pass fail refuse): $t"
  proves "switch.$L.down" "lsk-server stopped: exit 3 with a DOWN line, no hang; started again: exit 0"
  kill "$(server_pid)" 2>/dev/null; sleep 1
  cl a 90 ping; t="$RC $(head -1 <<<"$OUT" | cut -c1-60)"
  bash "$ME" restart >/dev/null 2>&1; cl a 60 ping
  verdict "switch.$L.down" '[[ "$t" == "3 DOWN"* && $RC == 0 ]]' "down: $t; after the restart: exit $RC"
  if [[ "$c" != "$s" ]]; then
    proves "switch.$L.events" "a stream half read resumes with events <id> from=<n>: exactly the rest"
    cl a 120 build slow -Psleep=3 assembleDebug
    sid="$(sid_of "$(ack_id "$OUT")")"; n=40
    cl a 60 events "$sid" "from=$n"
    verdict "switch.$L.events" '[[ $RC == 0 && -n "$sid" ]] && events_rest "$sid" "$n"' "stream ${sid:-?}: exit $RC: $(head -c 200 <<<"$OUT")"
  fi
}

group_switch() {
  local from="$1" to="$2" F T t id before after sl
  set_id "compat-sw-$$"; export LSK_STACK_ID="$ID"
  bash "$ME" up --ref "$from" >/dev/null 2>&1 || { bad switch.up "up --ref $from failed"; return; }
  resolve "$from"; F="$R_DIR"; resolve "$to"; T="$R_DIR"; fetch_code "$T"
  switch_pair "$from" "$from" main-main
  switch_pair "$from" "$to" main-cand
  # a main CLIENT with the candidate SERVER: HUNG, where the candidate's heartbeat is in
  proves switch.main-cand.hung "a hung lsk-server (stopped, alive) gives the released CLIENT exit 3 within the gate's wait, not a hang"
  if feat "$T" hung; then
    kill -STOP "$(server_pid)"; cl a 240 status; t="$RC $(grep -m1 -oE 'HUNG|DOWN' <<<"$OUT")"; kill -CONT "$(server_pid)"
    verdict switch.main-cand.hung '[[ "$t" == "3 HUNG" || "$t" == "3 DOWN" ]]' "exit and line: $t: $(head -2 <<<"$OUT")"
  else notrun switch.main-cand.hung "the candidate has no heartbeat (Step 2c)"; fi
  switch_pair "$to" "$from" cand-main
  # the candidate's new words, sent to the released SERVER
  proves switch.cand-main.queue_no "queue=no to the released SERVER: a clean REFUSE (exit 2), never a build that takes it for a task"
  if feat "$T" queue_no; then cl a 120 build tiny queue=no assembleDebug
    verdict switch.cand-main.queue_no '[[ $RC == 2 ]] && grep -q "^REFUSE" <<<"$OUT"' "exit $RC: $(grep -E '^(REFUSE|RESULT|\* What)' <<<"$OUT" | head -3)"
  else notrun switch.cand-main.queue_no "the candidate has no queue=no yet"; fi
  proves switch.cand-main.state "state to the released SERVER: a clean REFUSE (exit 2), no hang"
  if feat "$T" state_cmd || feat "$T" state_job; then cl a 120 state
    verdict switch.cand-main.state '[[ $RC == 2 ]] && grep -q "^REFUSE" <<<"$OUT"' "exit $RC: $(head -3 <<<"$OUT")"
  else notrun switch.cand-main.state "the candidate has no state yet (Step 2c)"; fi
  proves switch.cand-main.detach "--detach and wait with the released SERVER: one ACK line, then the RESULT"
  if feat "$T" detach && feat "$T" wait; then
    cl a 120 --detach build tiny assembleDebug; id="$(ack_id "$OUT")"; cl a 120 wait "$id"
    verdict switch.cand-main.detach '[[ $RC == 0 && -n "$id" ]] && grep -q "^RESULT $id pass" <<<"$OUT"' "exit $RC, id ${id:-none}: $OUT"
  else notrun switch.cand-main.detach "the candidate's client has no --detach and wait"; fi
  proves switch.cand-main.watch "watch to the released SERVER (no follow): refused here in one line (exit 2), nothing sent"
  if feat "$T" watch && ! feat "$F" follow; then
    cl a 120 --detach build tiny assembleDebug; id="$(ack_id "$OUT")"; cl a 60 watch "$id"
    verdict switch.cand-main.watch '[[ $RC == 2 && -n "$id" ]] && [[ "$OUT" == "REFUSE not sent: the SERVER does not know \"follow\""* ]]' "exit $RC, id ${id:-none}: $OUT"
  else notrun switch.cand-main.watch "the candidate has no watch, or the released SERVER has follow"; fi
  switch_pair "$to" "$to" cand-cand
  # the handshake (ROADMAP 2d), by feature: the candidate's client has lsk-client.sh version
  proves switch.handshake "lsk-client.sh version: both sides' protocol numbers and commits, they fit (exit 0), the CLIENT tells its number"
  if feat "$T" handshake; then cl a 60 version
    verdict switch.handshake '[[ $RC == 0 ]] && grep -qE "^CLIENT: protocol [0-9]+, works with SERVERs of protocol [0-9]+ and later; commit " <<<"$OUT" \
      && grep -qE "^SERVER: protocol [0-9]+, serves CLIENTs of protocol [0-9]+ and later; commit [^ ]+; features: v " <<<"$OUT" \
      && grep -qE "^fit: yes; this CLIENT tells it its number \(v=[0-9]+\)" <<<"$OUT"' "exit $RC: $OUT"
  else notrun switch.handshake "the candidate has no handshake yet (no lsk-client.sh version; ROADMAP 2d)"; fi
  # the rollback, under a CLIENT that has just spoken with the candidate SERVER (and keeps its announcement, with 2d)
  proves switch.rollback "SERVER rolled back to main under a candidate CLIENT: every request works, none runs twice, none is refused for good"
  proves switch.rollback.remembered "with the handshake: the CLIENT that kept the candidate's announcement sends no word the released SERVER refuses"
  cl a 60 ping
  feat "$T" handshake && cl a 60 version          # the candidate's announcement, kept by the CLIENT (10 min)
  bash "$ME" restart --ref "$from" --client-ref "$to" >/dev/null 2>&1
  before="$(gradle_runs)"; id=""; sl="$(wc -l < "$ROOT/log/ssh.log")"
  cl a 60 ping; t="$RC"; id+="$OUT"; cl a 60 status; t+=" $RC"; id+="$OUT"
  cl a 120 build tiny assembleDebug; t+=" $RC"; id+="$OUT"; cl a 120 build tiny assembleDebug; t+=" $RC"; id+="$OUT"
  after="$(gradle_runs)"
  verdict switch.rollback '[[ "$t" == "0 0 0 0" && $((after - before)) == 2 ]]' "exits $t; Gradle job records added: $((after - before)) (two builds sent)"
  if feat "$T" handshake; then
    # what reached the released SERVER after the rollback: the first request under the kept announcement led with
    # v=<n> (status: ping never does), was refused before anything ran, then one ping and the same request without it;
    # no v=<n> after that
    sl="$(tail -n +"$((sl + 1))" "$ROOT/log/ssh.log" | sed -nE 's/^[0-9:]+ peer=a (.*)$/\1/p' | grep -vE '^rsync ')"
    verdict switch.rollback.remembered '[[ "$t" == "0 0 0 0" && $((after - before)) == 2 ]] && ! grep -q "^REFUSE" <<<"$id" \
      && grep -q "no longer takes the protocol word" <<<"$id" && [[ "$(grep -c "^v=" <<<"$sl")" == 1 ]] \
      && [[ "$(grep -A2 "^v=" <<<"$sl" | tr "\n" "|")" =~ ^v=[0-9]+\ status\|ping\|status\|$ ]]' \
      "exits $t: $(grep '^REFUSE' <<<"$id" | head -2); requests: $(tr '\n' '|' <<<"$sl")"
  else notrun switch.rollback.remembered "no handshake yet: the CLIENT remembers nothing (ROADMAP 2d)"; fi
  # wait under a kept announcement that names follow, the SERVER rolled back to one without it: the RESULT all the same
  proves switch.rollback.wait "wait after the rollback, the candidate's announcement (follow) kept: its RESULT, by asking as before"
  if feat "$T" follow && feat "$T" watch && ! feat "$F" follow; then
    bash "$ME" restart --ref "$to" --client-ref "$to" >/dev/null 2>&1; cl a 60 version
    bash "$ME" restart --ref "$from" --client-ref "$to" >/dev/null 2>&1
    cl a 120 --detach build tiny assembleDebug; id="$(ack_id "$OUT")"; cl a 120 wait "$id"
    verdict switch.rollback.wait '[[ $RC == 0 && -n "$id" ]] && grep -q "^RESULT $id pass" <<<"$OUT" && ! grep -q "^REFUSE" <<<"$OUT"' \
      "exit $RC, id ${id:-none}: $OUT"
  else notrun switch.rollback.wait "the candidate has no follow, or the released SERVER has it"; fi
  bash "$ME" down >/dev/null 2>&1
}

compat_down() { local i; for i in "compat-up-$$" "compat-sw-$$"; do LSK_STACK_ID="$i" bash "$ME" down >/dev/null 2>&1; done; }
cmd_compat_check() {
  set +e
  local groups=() from=main to=live g t0=$SECONDS fname tname
  while (( $# )); do
    case "$1" in
      upgrade|switch) groups+=("$1"); shift;;
      --from) from="${2:?usage: compat-check --from <git-ref>}"; shift 2;;
      --to) to="${2:?usage: compat-check --to <git-ref>}"; shift 2;;
      *) refuse "usage: compat-check [upgrade] [switch] [--from <git-ref>] [--to <git-ref>]";;
    esac
  done
  (( ${#groups[@]} )) || groups=(upgrade switch)
  fname="$(git -C "$CLONE" rev-parse --short "$from^{commit}")" || refuse "no commit $from"
  [[ "$to" == live ]] && tname=live || tname="$(git -C "$CLONE" rev-parse --short "$to^{commit}")" || refuse "no commit $to"
  take_base; CK_DIR="$BASE/compat-$$.check"; mkdir -p "$CK_DIR"
  echo "compat-check: groups ${groups[*]}; from $from ($fname) to $to ($tname); stub SDK, fixtures; transcripts: $CK_DIR"
  trap 'compat_down' EXIT
  for g in "${groups[@]}"; do echo "---- $g"; "group_$g" "$from" "$to"; done
  compat_down; trap - EXIT                # a group that stopped early leaves its env up: down it too
  echo "compat-check: $CK_PASS PASS, $CK_FAIL FAIL, $CK_NOTRUN NOT RUN in $((SECONDS - t0)) s"
  (( CK_FAIL == 0 ))
}

# ---- the selftest's parts for the real mode and the compat plumbing -------------------------------------
selftest_real() {   # the real mode's own plumbing with the stub SDK: the real box and lsk-netd, no real build, no AVD
  local out rc fake="$BASE/st-fake-$$" sid="st-$$"
  take_base                                   # the root went with the selftest's env: marked again before $fake is in it
  mkdir -p "$fake/sdk/platform-tools" "$fake/sdk/emulator"
  printf '#!/bin/sh\nexit 0\n' > "$fake/sdk/platform-tools/adb"; cp "$fake/sdk/platform-tools/adb" "$fake/sdk/emulator/emulator"
  printf '#!/bin/sh\n[ "$1" = list ] && echo "avd:someavd                  session 12345678  someproject  -- HELD: a test"\nexit 0\n' > "$fake/hold"
  chmod 755 "$fake/sdk/platform-tools/adb" "$fake/sdk/emulator/emulator" "$fake/hold"
  if [[ -z "$(scope_kind)" ]]; then           # not inside a capped scope (a contributor's machine): the refusals only
    out="$(LSK_STACK_ID="$sid" LSK_STACK_SDK=stub bash "$ME" up --real 2>&1)"; rc=$?
    [[ $rc == 2 && "$out" == *"runs only inside a capped scope"* ]] && pass "up --real outside a capped scope: refused" || fail "up --real uncapped (exit $rc): $out"
    out="$(LSK_STACK_ID="$sid" LSK_STACK_SDK=stub bash "$ME" real-check two 2>&1)"; rc=$?
    [[ $rc == 2 && "$out" == *"runs only inside a capped"* ]] && pass "real-check outside a capped scope: refused" || fail "real-check uncapped (exit $rc): $(tail -2 <<<"$out")"
    echo "SKIP the real mode's own checks: they run only inside a capped scope (capped light local-stack.sh selftest)"
    rm -rf "$fake"; return 0
  fi
  out="$(LSK_STACK_UNCAPPED=1 LSK_STACK_ID="$sid" LSK_STACK_SDK=stub bash "$ME" up --real 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"runs only inside a capped scope"* ]] && pass "up --real outside a capped scope: refused" || fail "up --real uncapped (exit $rc): $out"
  out="$(LSK_STACK_UNCAPPED=1 LSK_STACK_ID="$sid" LSK_STACK_SDK=stub bash "$ME" real-check two 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"runs only inside a capped"* ]] && pass "real-check outside a capped scope: refused" || fail "real-check uncapped (exit $rc): $(tail -2 <<<"$out")"
  out="$(LSK_STACK_ID="$sid" LSK_STACK_SDK="$fake/sdk" LSK_STACK_HOLD=/nonexistent bash "$ME" real-check avd 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"runs only inside a capped emu scope"* ]] && pass "real-check avd with a machine SDK inside a light scope: refused (needs emu)" \
    || fail "real-check avd under light (exit $rc): $(tail -2 <<<"$out")"
  out="$(LSK_STACK_ID="$sid" LSK_STACK_SDK="$fake/sdk" LSK_STACK_HOLD="$fake/hold" bash "$ME" real-check --dry-run build 2>&1)"; rc=$?
  [[ $rc == 4 && "$out" == *"NOT STARTED"*"held: avd:someavd"* && "$out" == *"build.cancel: "* ]] \
    && pass "real-check --dry-run: the plan, then NOT STARTED (exit 4) while another session holds an AVD" || fail "dry run, busy (exit $rc): $(tail -4 <<<"$out")"
  out="$(LSK_STACK_ID="$sid" LSK_STACK_SDK=stub LSK_STACK_SLOW_S=12 bash "$ME" real-check --keep 2>&1)"; rc=$?
  if [[ $rc == 0 && "$out" == *"PASS    two.queued"* && "$out" == *"PASS    two.boxes"* && "$out" == *"NOT RUN build.box"* \
        && "$out" == *"NOT RUN avd.start"* && "$out" == *"NOT RUN barrier.bridge"* && "$out" == *" 0 FAIL, "* ]]
  then pass "real-check with the stub SDK: two runs in two real boxes (lsk-netd), the SDK groups NOT RUN, no FAIL"
  else fail "real-check --keep, stub SDK (exit $rc): $(grep -E '^(FAIL|real-check)|seen:' <<<"$out" | head -6 | tr '\n' '|')"; fi
  local R="$BASE/real-$sid"
  [[ -d "$R/server/lsk" && -z "$(ROOT="$R" ours)" ]] && pass "--keep: the env's files stay, none of its processes (boxes, lsk-netd) do" \
    || fail "--keep: files $(ls -d "$R" 2>&1), processes: $(ROOT="$R" ours | tr '\n' ' ')"
  if [[ -x "$R/bin/stack-admit" ]] && LSK_STACK_ID="real-$sid" LSK_STACK_SDK=stub bash "$ME" up --real >/dev/null 2>&1; then
    # the reference app as the client pushes it (its rsync, its excludes), then a build's files in it
    mkdir -p "$R/peer/a/work/reference-app"; rsync -a --exclude=.lsk "$R/refapp/" "$R/peer/a/work/reference-app/"
    out="$(LSK_STACK_ID="real-$sid" bash "$ME" @a push reference-app 2>&1)" || fail "push reference-app: $(tail -2 <<<"$out")"
    mkdir -p "$R/server/lsk/ws/a/reference-app/app/build"; touch "$R/server/lsk/ws/a/reference-app/app/build/x"
    a() { ADMIT_SDK_KIND="$1" ADMIT_KIND="$2" ADMIT_UNDER_CHECK="${U:-1}" "$R/bin/stack-admit" a "${@:3}"; }
    [[ "$(a machine emu gradle reference-app assembleDebug)" == "" ]] && pass "up --real over a kept env; the reference app, pushed by the client, is admitted (by content, its build files aside) inside an emu scope" \
      || fail "reference app not admitted: $(a machine emu gradle reference-app assembleDebug)"
    [[ "$(a machine light gradle reference-app assembleDebug)" == *"capped gradle or emu"* ]] && pass "... but not inside a light scope" || fail "light: $(a machine light gradle reference-app x)"
    [[ "$(U=0 a machine emu gradle reference-app assembleDebug)" == *"only under local-stack.sh real-check"* \
       && "$(U=0 a machine emu avd start someavd)" == *"only under local-stack.sh real-check"* \
       && "$(a machine emu avd start someavd)" == "" && "$(ADMIT_SDK_KIND=machine ADMIT_KIND=emu "$R/bin/stack-admit" a avd start someavd)" == *"only under local-stack.sh real-check"* ]] \
      && pass "... nor, like an AVD boot, outside a running real-check (after a bare up --real)" || fail "outside real-check: $(U=0 a machine emu avd start someavd)"
    [[ "$(a stub emu gradle reference-app assembleDebug)" == *"this machine's SDK"* ]] && pass "... nor with the stub SDK" || fail "stub: $(a stub emu gradle reference-app x)"
    echo changed >> "$R/server/lsk/ws/a/reference-app/settings.gradle.kts"
    [[ "$(a machine emu stream gradle reference-app assembleDebug)" == *"differs from the reference app this env accepts: "*"settings.gradle.kts"* ]] \
      && pass "a changed copy of the reference app is refused, naming the file that differs" || fail "changed copy: $(a machine emu gradle reference-app x)"
    [[ "$(a machine emu sdk install platforms/android-36)" == *"sdk install would write"* ]] && pass "sdk install is refused in the real mode" || fail "sdk install admitted"
    [[ "$(a machine emu avd create t system-images/android-99/google_apis/x86_64)" == *"is not installed"* ]] \
      && pass "avd create of an image that is not installed is refused (no download into the machine's SDK)" || fail "avd create of a missing image admitted"
    [[ "$(a machine gradle avd start someavd)" == *"capped emu scope"* && "$(a machine gradle test tiny someavd)" == *"capped emu scope"* ]] \
      && pass "avd start and test (they boot an AVD) are refused outside an emu scope" || fail "a boot outside emu admitted: $(a machine gradle avd start x)"
    [[ "$(a machine gradle gradle tiny test)" == "" && "$(a machine gradle stream gradle tiny testDebugUnitTest test)" == "" \
       && "$(a machine gradle stream test tiny someavd)" == *"capped emu scope"* && "$(a machine gradle v=2 gradle tiny test)" == "" \
       && "$(a machine gradle v=2 stream test tiny someavd)" == *"capped emu scope"* ]] \
      && pass "a Gradle task named test is a build, not an AVD boot (only the job's own word counts, after v=<n> and stream)" \
      || fail "gradle ... test: $(a machine gradle gradle tiny test) / v=2: $(a machine gradle v=2 stream test tiny someavd)"
  else fail "no stack-admit in the kept env, or up --real over it failed"; fi
  LSK_STACK_ID="real-$sid" bash "$ME" down >/dev/null 2>&1
  [[ ! -e "$R" && -z "$(ROOT="$R" ours)" ]] && pass "down after --keep: no file and no process of the env" || fail "down left: $(ls -d "$R" 2>&1)"
  rm -rf "$fake" "$BASE/real-$sid.check"
  out="$(cmd_lint 2>&1)"; rc=$?
  [[ $rc == 0 ]] && pass "lint: every fixed text a check looks for is in this tree's code ($(grep -c '^  found' <<<"$out") found), and feat finds the features this tree has" \
    || fail "lint: $(grep MISSING <<<"$out" | head -3 | tr '\n' '|')"
  out="$(FEATURES_HERE="${FEATURES_HERE#* } nosuch"; lint_features 2>&1)"; rc=$?
  [[ $rc == 1 && "$out" == *"should have"*"nosuch(unknown)"* && "$out" == *"add them): ${FEATURES_HERE%% *}"* ]] \
    && pass "lint fails when feat finds a feature set other than the one this tree should have (a reworded text, a new step)" \
    || fail "lint with a wrong feature set (exit $rc): $out"
}

selftest_words() {   # the words real-check sends pass lsk-job's own filters (stub stack: none may be refused as a word)
  local sid="st-words-$$" out rc bad="" w line
  LSK_STACK_ID="$sid" bash "$ME" up >/dev/null 2>&1 || { fail "words: up"; return; }
  ( set_id "$sid"; stub_avd stubavd; printf 'shell settings put global stay_on_while_plugged_in 7\n' > "$ROOT/peer/a/work/tiny/setup.txt"
    w="$ROOT/peer/a/work"; mkdir -p "$w/apks" "$w/adbprobe"        # the folders real-check sends: APKs, and the probe
    for f in app test orch services; do echo "not an APK" > "$w/apks/$f.apk"; done
    echo 'rootProject.name = "adbprobe"' > "$w/adbprobe/settings.gradle.kts"
    printf '#!/usr/bin/env bash\n%s: the words of the barrier probe (it runs no adb here)\necho; echo "BUILD SUCCESSFUL in 1s"\n' "$MARK" > "$w/adbprobe/gradlew"
    chmod 755 "$w/adbprobe/gradlew" )
  while IFS= read -r line; do
    [[ -n "$line" && "$line" != "#"* ]] || continue
    read -ra w <<<"$line"
    out="$(LSK_STACK_ID="$sid" timeout 120 bash "$ME" @a "${w[@]}" 2>&1)"; rc=$?
    # a word refused before its words were read (the AVD not running) shows nothing about them
    [[ "$out" == *"REFUSE avd stubavd is not running"* ]] && bad+="[$line: the AVD was not running, so its words were not read] "
    grep -qE "argument not allowed|REFUSE usage|^usage: |Traceback| must be [0-9]" <<<"$out" && bad+="[$line: exit $rc: $(grep -m1 -E 'argument|usage|Traceback|must be' <<<"$out" | cut -c1-120)] "
    # avd create: its words parsed (they come first), it stops only where the stub stack has create off
    [[ "$line" == "avd create "* && "$out" != *"turned avd create off"* ]] && bad+="[$line: exit $rc: $(tail -1 <<<"$out" | cut -c1-120)] "
  done <<'WORDS'
# (orchestrate before instrument ... root: the stub adb has no root, so Lanstoke stops the AVD after that run;
# itest starts it again)
build tiny assembleDebug assembleDebugAndroidTest
build tiny testDebugUnitTest --rerun
build tiny assembleDebug --rerun-tasks
avd create stubnew system-images/android-34/google_apis/x86_64 device=pixel_4 ram=2048 data=4096
avd start stubavd
install stubavd apks/app.apk apks/test.apk
install stubavd queryable apks/orch.apk apks/services.apk
run apks device stubavd orchestrate org.example.lskref.test/androidx.test.runner.AndroidJUnitRunner
run apks device stubavd instrument org.example.lskref.test/androidx.test.runner.AndroidJUnitRunner root
itest adbprobe stubavd probe
device stubavd launch org.example.lskref/.BlockActivity
device stubavd key KEYCODE_DPAD_DOWN
device stubavd dismiss-dialogs
device stubavd stop-app org.example.lskref
device stubavd shell id
device stubavd shell settings get global stay_on_while_plugged_in
run tiny device stubavd instrument org.example.lskref.test/androidx.test.runner.AndroidJUnitRunner
push tiny
avd setup save realcheck tiny/setup.txt
avd stop stubavd
avd start stubavd setup=realcheck
avd stop stubavd
WORDS
  [[ -z "$bad" ]] && pass "every word real-check sends passes lsk-job's own filters (Gradle words, avd create's sizes, install, instrument with root, orchestrate, the probe's itest, device actions, setups)" || fail "words refused: $bad"
  out="$(LSK_STACK_ID="$sid" bash "$ME" @a device stubavd screenshot 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"is not running"*"stopped at"* ]] && pass "a stopped AVD's refusal names when it stopped (what avd.reason_own reads)" \
    || fail "screenshot of a stopped AVD (exit $rc): $out"
  LSK_STACK_ID="$sid" bash "$ME" down >/dev/null 2>&1
}

selftest_compat() {   # the plumbing compat-check needs: code without LSK_SOCKET (a free loopback port), restart --ref
  local sid="st-tcp-$$" out rc old
  old="$(git -C "$CLONE" log --format=%H --reverse -S LSK_SOCKET -- server/lsk-ssh-gate 2>/dev/null | head -1)"   # the gate learns it
  old="${old:+$(git -C "$CLONE" rev-parse --verify --quiet "$old^")}"
  if [[ -z "$old" ]]; then echo "SKIP no commit older than LSK_SOCKET in this clone"; return; fi
  LSK_STACK_ID="$sid" bash "$ME" up --ref "$old" >/dev/null 2>&1
  out="$(LSK_STACK_ID="$sid" bash "$ME" @a ping 2>&1)"; rc=$?
  [[ $rc == 0 && "$out" == PONG* && "$(cat "$BASE/$sid/state/port")" != 1 ]] \
    && pass "code older than LSK_SOCKET runs on a free 127.0.0.1 port behind its token" || fail "old code (exit $rc): $out"
  LSK_STACK_ID="$sid" bash "$ME" restart --live >/dev/null 2>&1
  out="$(LSK_STACK_ID="$sid" bash "$ME" @a ping 2>&1)"; rc=$?
  [[ $rc == 0 && "$out" == PONG* && "$(cat "$BASE/$sid/state/port")" == 1 ]] \
    && pass "restart --live on the same files: this tree's code, on the UNIX socket" || fail "restart --live (exit $rc): $out"
  LSK_STACK_ID="$sid" bash "$ME" down >/dev/null 2>&1
}
