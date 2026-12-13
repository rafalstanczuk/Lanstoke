#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
# Smoke test of lna-job without a server, an emulator or SSH: a fake SDK (adb + emulator)
# in a temp LNA_HOME, a fake running emulator owned by peer "lnatest". Prints PASS/FAIL per check.
# Needs python3, java, jq and pgrep (no SDK, server or SSH):  bash server/tests/smoke-fake-sdk.sh
set -u
JOB="$(cd "$(dirname "$0")/.." && pwd)/lna-job"
T="$(mktemp -d)"
trap 'kill "$SPID" ${PINGPID:-} 2>/dev/null; pkill -f "lna-boxd $T/" 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/home/lna/emus" "$T/sdk/platform-tools" "$T/sdk/emulator" "$T/sdk/cmdline-tools/latest/bin" "$T/tmproot"
# the fakes below live on this host's network; the section "network of their own" tests LNA_NETWORK=own
printf 'LNA_BOX_TMP_ROOT=%s\nLNA_EMU_MIN_MB=1\nLNA_NETWORK=shared\n' "$T/tmproot" > "$T/local.conf"

cat > "$T/sdk/emulator/emulator" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == -list-avds ]]; then         # and every AVD the fake avdmanager made
  echo fakeavd; echo localavd
  for f in "$ANDROID_AVD_HOME"/*.ini; do n="$(basename "$f" .ini)"; [[ -e "$f" && $n != fakeavd ]] && echo "$n"; done
  exit 0
fi
echo "EMU $*" >> "$(dirname "$0")/emulator.calls"
# an AVD whose skin folder is gone: the real emulator's words, then exit 1 (BACKLOG L-13)
[[ " $* " == *" -avd skinavd "* ]] && { echo "INFO         | Checking system compatibility:"; echo "ERROR        | unknown skin name 'pixel_2_xl'"; exit 1; }
grep -qs start-server "$(dirname "$0")/../platform-tools/adb.calls" && echo "ADB-UP" >> "$(dirname "$0")/emulator.calls"
# in a network of its own (lna-emud started it with -http-proxy): whether this host's listener is reachable,
# then a console on its -port until "kill"
if [[ " $* " == *" -http-proxy "* ]]; then
  port=""; prev=""; for a in "$@"; do [[ "$prev" == -port ]] && port="$a"; prev="$a"; done
  exec python3 -I "$(dirname "$0")/fake-console.py" "$port" "$(dirname "$0")/emulator.calls" "$(cat "$(dirname "$0")/host.port" 2>/dev/null || echo 0)"
fi
# a launched AVD that keeps running until adb emu kill (the fake adb kills the pid in emulator.pid)
[[ -e "$(dirname "$0")/emulator.stay" ]] && { echo $$ > "$(dirname "$0")/emulator.pid"; exec sleep 30; }
exit 0
EOF
cat > "$T/sdk/platform-tools/adb" <<'EOF'
#!/usr/bin/env bash
echo "ADB $*" >> "$(dirname "$0")/adb.calls"
# an AVD's own adb server (lna-emud: -L localfilesystem:<sock> server nodaemon); a client with -L answers as below
if [[ "$1" == -L ]]; then
  [[ "$3 $4" == "server nodaemon" ]] && exec python3 -I "$(dirname "$0")/fake-adb-server.py" "${2#localfilesystem:}"
  shift 2
fi
[[ -e "$(dirname "$0")/adb.fail" ]] && { echo "error: device offline"; exit 1; }
if [[ "$1" == devices ]]; then        # every port's state: adb.state, else device
  echo "List of devices attached"; st="$(cat "$(dirname "$0")/adb.state" 2>/dev/null || echo device)"
  for p in $(seq 5554 2 5584); do   # adb.absent: ports no emulator answers on (one that exited at once)
    grep -qsx "$p" "$(dirname "$0")/adb.absent" || printf 'emulator-%s\t%s\n' "$p" "$st"; done; exit 0
fi
shift 2
case "$1 $2" in
  "shell getprop") [[ "$3" == ro.build.version.sdk ]] && echo 34 || echo 1;;
  "shell pm") if [[ "$3" == path ]]; then
      [[ -e "$(dirname "$0")/adb.nopkg" ]] && exit 1
      [[ -e "$(dirname "$0")/adb.badpath" ]] && { echo "package:/data/app/x;id/base.apk"; exit 0; }
      echo "package:/data/app/~~Ab1-_==/$4-Zx9==/base.apk"
    else echo "ok $*"; fi;;
  "shell am"|"shell CLASSPATH="*) printf '%s\n' \
    "INSTRUMENTATION_STATUS: class=a.B" "INSTRUMENTATION_STATUS: test=ok1" "INSTRUMENTATION_STATUS_CODE: 0" \
    "INSTRUMENTATION_STATUS: class=a.B" "INSTRUMENTATION_STATUS: test=bad" "INSTRUMENTATION_STATUS_CODE: -2" \
    "INSTRUMENTATION_STATUS: class=a.B" "INSTRUMENTATION_STATUS: test=gated" "INSTRUMENTATION_STATUS_CODE: -4" \
    "INSTRUMENTATION_CODE: -1";;
  "pull "*) mkdir -p "$3"; echo pulled > "$3/file.txt";;
  "uninstall "*) echo Success;;
  "emu kill") kill "$(cat "$(dirname "$0")/../emulator/emulator.pid" 2>/dev/null)" 2>/dev/null; echo OK;;
  "logcat -b") if [[ "$*" == *crash*-d* ]]; then echo "E AndroidRuntime: FATAL EXCEPTION: main"; else echo "ok $*"; fi;;
  *) echo "ok $*";;
esac
EOF
cat > "$T/sdk/cmdline-tools/latest/bin/android" <<'EOF'
#!/usr/bin/env bash
# like the real tool, a package it cannot find (android-98) is only reported: exit 0
sdk=""; for a in "$@"; do [[ "$a" == --sdk=* ]] && sdk="${a#--sdk=}"; done
echo "ANDROID $*" >> "$(dirname "$0")/android.calls"
case "$*" in
  *" sdk list --all") printf 'Installed packages:\n'; printf '  %s   1.0.0   A package\n' cmake/3.31.6 platforms/android-33
      printf '\nAvailable packages:\n'; printf '  %s   1.0.0   An image\n' system-images/android-35/google_apis/x86_64 \
      system-images/android-35/google_apis/arm64-v8a system-images/android-36/google_apis_playstore/x86_64
      printf '  %s   1.0.0   A package\n' ndk/27.0.1 platforms/android-36;;
  *" install system-images/android-99/"*) echo "Failed to find package";;     # exit 0, nothing installed
  *" install system-images/"*) d="$sdk/${*: -1}"; mkdir -p "$d"; : > "$d/system.img"
      echo Pkg.Revision=1 > "$d/source.properties"; echo "Installed";;
  *" install platforms/android-99") echo "Failed to find package platforms/android-99"; exit 1;;
  *" install platforms/android-98") echo "Package platforms/android-98 not found.";;
  *" install platforms/android-97") mkdir -p "$sdk/platforms/android-97/.installer"; echo "Interrupted";;  # broken off
  *" install "*) [[ -e "$sdk/${*: -1}" ]] && { echo "Package directory already exists"; exit 1; }
      mkdir -p "$sdk/${*: -1}"; echo '<?xml version="1.0"?>' > "$sdk/${*: -1}/package.xml"; echo "Installed";;
esac
EOF
# lna-job's own look for Gradle wrappers (pgrep) finds the pids in pgrep.pids, nothing else on this machine
printf '#!/bin/sh\ncat "$(dirname "$0")/pgrep.pids" 2>/dev/null\n' > "$T/sdk/platform-tools/pgrep"
# the SDK's avdmanager: its device profiles, and a new AVD (its .ini in ANDROID_AVD_HOME, its folder at -p)
cat > "$T/sdk/cmdline-tools/latest/bin/avdmanager" <<'EOF'
#!/usr/bin/env bash
echo "AVDM $*" >> "$(dirname "$0")/avdmanager.calls"
if [[ "$1 $2" == "list device" ]]; then printf 'medium_phone\npixel_4\npixel_7\n'; exit 0; fi
[[ "$1 $2" == "create avd" ]] || exit 1
shift 2; n=""; k=""; p=""; d=""
while [[ $# -gt 0 ]]; do case "$1" in -n) n=$2; shift;; -k) k=$2; shift;; -p) p=$2; shift;; -d) d=$2; shift;; esac; shift; done
read -r answer; [[ "$answer" == no ]] || exit 3                  # the custom hardware profile question
mkdir -p "$p"
printf 'image.sysdir.1=%s/\nhw.device.name=%s\nhw.ramSize=2048\ndisk.dataPartition.size=6G\nhw.keyboard=no\n' \
  "${k//;//}" "${d:-medium_phone}" > "$p/config.ini"
printf 'path=%s\n' "$p" > "$ANDROID_AVD_HOME/$n.ini"
echo "created $n"
EOF
# an AVD's own adb server, as far as lna needs it: a UNIX socket that answers host:version
cat > "$T/sdk/platform-tools/fake-adb-server.py" <<'EOF'
import os, socket, sys, threading
path = sys.argv[1]
try:
    os.unlink(path)
except FileNotFoundError:
    pass
srv = socket.socket(socket.AF_UNIX); srv.bind(path); srv.listen(16)
def one(c):
    with c:
        try:
            n = int(c.recv(4, socket.MSG_WAITALL), 16); req = c.recv(n, socket.MSG_WAITALL)
            c.sendall(b"OKAY0004002a" if req == b"host:version" else b"FAIL0007unknown")
        except (OSError, ValueError):
            pass
while True:
    c, _ = srv.accept(); threading.Thread(target=one, args=(c,), daemon=True).start()
EOF
# an emulator console (inside the AVD's namespace): records each word; kill ends it. First, whether this host's
# listener on host.port is reachable from here (it must not be)
cat > "$T/sdk/emulator/fake-console.py" <<'EOF'
import socket, sys
port, calls, hostport = int(sys.argv[1]), sys.argv[2], int(sys.argv[3])
def note(s):
    with open(calls, "a") as f: f.write(s + "\n")
if hostport:
    note("HOSTREACH " + ("yes" if socket.socket().connect_ex(("127.0.0.1", hostport)) == 0 else "no"))
srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); srv.bind(("127.0.0.1", port)); srv.listen(4)
while True:
    c, _ = srv.accept(); f = c.makefile("rwb")
    f.write(b"Android Console: type 'help' for a list of commands\r\nOK\r\n"); f.flush()
    for line in f:
        word = line.decode().strip(); note("CONSOLE " + word)
        f.write(b"OK: killing emulator, bye bye\r\n" if word == "kill" else b"OK\r\n"); f.flush()
        if word == "kill":
            sys.exit(0)
    c.close()
EOF
chmod +x "$T/sdk/emulator/emulator" "$T/sdk/platform-tools/adb" "$T/sdk/cmdline-tools/latest/bin/android" "$T/sdk/platform-tools/pgrep" \
  "$T/sdk/cmdline-tools/latest/bin/avdmanager"
sleep 600 & SPID=$!
printf '{"avd":"fakeavd","peer":"lnatest","pid":%s,"port":5554,"serial":"emulator-5554","started":0,"last_used":0}' \
  "$SPID" > "$T/home/lna/emus/fakeavd.json"

fails=0
J() { HOME="$T/home" LNA_HOME="$T/home/lna" LNA_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
      LNA_PEER=lnatest python3 -I "$JOB" "$@" 2>&1; }
# what avd list and status read: the emulator's version, an AVD's .ini, config.ini and its image's revision
printf 'Pkg.Revision=37.3.10\n' > "$T/sdk/emulator/source.properties"
mkdir -p "$T/avdhome/fakeavd.avd" "$T/sdk/system-images/android-36/google_apis/x86_64"
printf 'path=%s\n' "$T/avdhome/fakeavd.avd" > "$T/avdhome/fakeavd.ini"
printf 'image.sysdir.1=system-images/android-36/google_apis/x86_64/\n' > "$T/avdhome/fakeavd.avd/config.ini"
printf 'Pkg.Revision=7\n' > "$T/sdk/system-images/android-36/google_apis/x86_64/source.properties"
check() {  # check <name> <expected exit> <grep pattern or -> <job words...>
  local name="$1" want="$2" pat="$3"; shift 3
  local out rc; out="$(J "$@")"; rc=$?
  if [[ "$rc" == "$want" && ( "$pat" == - || "$out" == *"$pat"* ) ]]; then echo "PASS $name"
  else echo "FAIL $name (exit $rc, want $want, pattern '$pat')"; echo "$out" | tail -5 | sed 's/^/     /'; fails=$((fails + 1)); fi
}
check "instrument counts and fails on a failure" 1 "tests=3 failed=1 skipped=1" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner class=a.B#m stage0=true
check "instrument prints device crashes"        1 "FATAL EXCEPTION" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner
check "instrument refuses shell syntax"         2 "REFUSE" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner 'class=$(id)'
check "orchestrate counts and fails on a failure" 1 "tests=3 failed=1 skipped=1" \
  device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner class=a.B#m clearPackageData=true
if grep -qF "shell CLASSPATH=/data/app/~~Ab1-_==/androidx.test.services-Zx9==/base.apk app_process / androidx.test.services.shellexecutor.ShellMain am instrument -r -w -e class a.B#m -e clearPackageData true -e targetInstrumentation a.b.test/androidx.test.runner.AndroidJUnitRunner androidx.test.orchestrator/.AndroidTestOrchestrator" "$T/sdk/platform-tools/adb.calls"
then echo "PASS orchestrate: the documented command, the services path read by lna-job"
else echo "FAIL orchestrate command: $(grep CLASSPATH "$T/sdk/platform-tools/adb.calls" | tail -1)"; fails=$((fails + 1)); fi
check "orchestrate refuses targetInstrumentation=" 2 "REFUSE bad instrumentation argument" \
  device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner targetInstrumentation=x.y/z
touch "$T/sdk/platform-tools/adb.nopkg"
check "orchestrate without the Orchestrator's APKs: refused" 2 "orchestrate needs androidx.test.orchestrator" \
  device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner
rm "$T/sdk/platform-tools/adb.nopkg"; touch "$T/sdk/platform-tools/adb.badpath"
check "orchestrate: a services path with shell syntax is refused" 2 "orchestrate needs" \
  device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner
rm "$T/sdk/platform-tools/adb.badpath"
mkdir -p "$T/home/lna/ws/lnatest/_in"; echo apk > "$T/home/lna/ws/lnatest/_in/o.apk"
check "install queryable on API 34: --force-queryable" 0 "install --force-queryable -r -t -g" device fakeavd install _in/o.apk queryable
check "install without queryable: no --force-queryable" 0 "ok install -r -t -g" device fakeavd install _in/o.apk
check "install with another word refused"       2 "REFUSE usage: device <avd> install" device fakeavd install _in/o.apk -d
check "shell runs a listed command"             0 "set-pin 1234" device fakeavd shell locksettings set-pin 1234
check "shell refuses an unlisted command"       2 "REFUSE" device fakeavd shell rm -rf /sdcard
check "shell refuses a ; word"                  2 "REFUSE" device fakeavd shell input 'text;id'
check "finger 3 touches and lifts"               0 "finger remove" device fakeavd finger 3
check "finger 11 refused"                       2 "REFUSE" device fakeavd finger 11
check "reboot waits for boot"                   0 "rebooted" device fakeavd reboot
check "pull from /sdcard"                       0 "pulled/" device fakeavd pull /sdcard/Download/probe.txt
check "pull from /etc refused"                  2 "REFUSE" device fakeavd pull /etc/passwd
check "pull through .. refused"                 2 "REFUSE" device fakeavd pull /sdcard/../data
check "logcat crash buffer"                     0 "FATAL EXCEPTION" device fakeavd logcat 100 crash
check "logcat filter specs"                     0 "MyApp:D *:S" device fakeavd logcat 100 MyApp:D '*:S'
check "logcat bad filter refused"               2 "REFUSE" device fakeavd logcat 'x;y'
check "logcat-clear"                            0 "-b all -c" device fakeavd logcat-clear
check "logcat-size 16M"                         0 "logcat -G 16M" device fakeavd logcat-size 16M
check "logcat-size 512M refused"                2 "REFUSE usage: device <avd> logcat-size" device fakeavd logcat-size 512M
check "logcat-size 32K refused"                 2 "REFUSE" device fakeavd logcat-size 32K
check "logcat-size without a unit refused"      2 "REFUSE" device fakeavd logcat-size 16
check "clear-outputs removes TestStorage's outputs only" 0 "shell rm -rf /sdcard/googletest/test_outputfiles" device fakeavd clear-outputs
check "clear-outputs takes no path"             2 "REFUSE" device fakeavd clear-outputs /sdcard
check "avd log"                                 0 "(no emulator log)" avd log fakeavd 5
check "avd list: the AVD's system image and revision" 0 "fakeavd  running emulator-5554 peer=lnatest gpu=swiftshader_indirect  image android-36/google_apis/x86_64 r7" avd list
check "avd list: the emulator's version"        0 "emulator 37.3.10" avd list
mkdir -p "$T/sdk/ndk/28.2.13676358" "$T/sdk/cmake/3.31.6"
for d in ndk/28.2.13676358 cmake/3.31.6; do echo "Pkg.Revision=${d#*/}" > "$T/sdk/$d/source.properties"; done
check "status: the sdk line lists the NDK and CMake" 0 "ndk: 28.2.13676358  cmake: 3.31.6" status
check "status: one capacity line"               0 "capacity: cpus $(nproc)  load " status
check "status: the capacity line ends with what can start now" 0 "running (a new one needs 1 MB)  can start now: gradle 1, emulators 1" status
check "status: the emulator's version and GPU mode" 0 "emulator: 37.3.10; AVDs start headless" status
check "avd start gpu=host refused"              2 "REFUSE usage: avd start <avd> [gpu=" avd start fakeavd gpu=host
check "avd start: running with another GPU mode refused" 2 "runs with gpu=swiftshader_indirect; avd stop fakeavd first" \
  avd start fakeavd gpu=swiftshader
check "avd start: running with the GPU mode asked: reused" 0 "already running" avd start fakeavd gpu=swiftshader_indirect
check "help names the checkout's commit"        0 "lna-server commit " help
# a failed action exits non-zero (the CLIENT reads the RESULT line; a local caller the exit code)
check "tap passes"                              0 "RESULT device tap pass exit=0" device fakeavd tap 10 20
check "sdk install passes"                      0 "RESULT sdk install platforms/android-36 pass" sdk install platforms/android-36
check "sdk install fails -> 1"                  1 "RESULT sdk install platforms/android-99 fail" sdk install platforms/android-99
check "sdk install: 'not found' with exit 0 -> 1" 1 "RESULT sdk install platforms/android-98 fail" sdk install platforms/android-98
touch "$T/sdk/platform-tools/adb.fail"
check "tap fails -> 1"                          1 "RESULT device tap fail exit=1" device fakeavd tap 10 20
check "screenshot fails -> 1"                   1 " fail exit=1" device fakeavd screenshot
check "pull fails -> 1"                         1 " fail exit=1" device fakeavd pull /sdcard/Download/probe.txt
rm "$T/sdk/platform-tools/adb.fail"
# A caller that goes away mid-job (client dropped, server restarted): the job still ends and saves its outputs.
J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner class=a.B#m | head -c 1 >/dev/null
sleep 1
last="$(ls -t "$T/home/lna/jobs" | head -1)"
if grep -q '"status": "fail"' "$T/home/lna/jobs/$last" && [[ -f "$T/home/lna/ws/lnatest/_out/${last%.json}/job.log" ]]
then echo "PASS a job whose caller went away still ends, with job.log"
else echo "FAIL a job whose caller went away: $(cat "$T/home/lna/jobs/$last")"; fails=$((fails + 1)); fi

# lna-server.sh: read-only commands never create ~/lna (a host cleaned by install.sh clean stays clean)
mkdir -p "$T/fresh"
for c in status stop; do
  out="$(env -u LNA_HOME HOME="$T/fresh" LNA_CONF="$T/none.conf" bash "$(dirname "$JOB")/lna-server.sh" "$c" 2>&1)"
  if [[ "$out" == "not running" && ! -e "$T/fresh/lna" ]]; then echo "PASS lna-server.sh $c on a clean host creates nothing"
  else echo "FAIL lna-server.sh $c: '$out', ~/lna $( [[ -e "$T/fresh/lna" ]] && echo created || echo absent)"; fails=$((fails + 1)); fi
done

# Local use (the holders tool). Its default path is under $HOME, here the temp home, so the
# machine's real tool is never called. First without a tool, then with a fake that logs each call.
check "status: local use not checked without a holders tool" 0 "NOT checked: no holders tool" status
cp "$T/local.conf" "$T/lna.conf.base"
cat > "$T/fakehold" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
echo "HOLD $* sid=[${CLAUDE_CODE_SESSION_ID:-}${HOLD_SESSION_ID:-}${CLAUDE_PID:-}${HOLDERS_DIR:-}]" >> "$d/hold.calls"
[[ -e "$d/hold.fail" ]] && exit 3
f="$d/busy-${2//[^A-Za-z0-9]/_}"; [[ -e "$f" ]] && cat "$f"
exit 0
EOF
chmod +x "$T/fakehold"
printf 'LNA_HOLD=%s\n' "$T/fakehold" >> "$T/local.conf"
check "status: local use checked with the tool"  0 "checked with $T/fakehold" status
cp "$T/local.conf" "$T/local.keep"; printf '# a later line wins; blanks around = are fine\nLNA_HOLD = off\n' >> "$T/local.conf"
check "lna.local.conf: LNA_HOLD=off turns it off" 0 "NOT checked (LNA_HOLD=off)" status
cp "$T/local.keep" "$T/local.conf"
: > "$T/hold.calls"
check "avd lna already runs: reused"            0 "already running" avd start fakeavd
if [[ ! -s "$T/hold.calls" ]]; then echo "PASS holders tool not asked for an AVD lna runs itself"
else echo "FAIL holders tool asked for lna's own AVD: $(cat "$T/hold.calls")"; fails=$((fails + 1)); fi
printf 'avd:localavd|unknown||/home/u/LocalProj|emulator qemu pid 42 on emulator-5556\n' > "$T/busy-avd_localavd"
: > "$T/sdk/emulator/emulator.calls"
check "avd in local use: refused"               2 "busy: $(hostname)/avd:localavd in local use: emulator qemu pid 42 on emulator-5556 (no Claude session, project LocalProj)" \
  avd start localavd
if ! grep -q -- "-avd localavd" "$T/sdk/emulator/emulator.calls"; then echo "PASS a refused AVD is never launched"
else echo "FAIL a refused AVD was launched"; fails=$((fails + 1)); fi
out="$(CLAUDE_CODE_SESSION_ID=leak HOLD_SESSION_ID=leak CLAUDE_PID=1 HOLDERS_DIR=/leak J avd start localavd)"
if grep -q "sid=\[\]" "$T/hold.calls" && ! grep -q leak "$T/hold.calls"; then echo "PASS session variables never reach the holders tool"
else echo "FAIL session variables reached the holders tool: $(tail -1 "$T/hold.calls")"; fails=$((fails + 1)); fi
rm "$T/busy-avd_localavd"
# a local emulator's port (5556) is taken; lna's own fake emulator holds 5554
python3 -I -c 'import socket,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 5556)); s.listen(); time.sleep(60)' 2>/dev/null & LPID=$!
sleep 0.5
: > "$T/sdk/emulator/emulator.calls"
# the fake emulator exits at once; whether lna sees it exit or boot first is a race, both are fine
out="$(J avd start localavd)"; rc=$?
if [[ "$out" == *"starting avd localavd"* && ( "$rc" == 0 || "$rc" == 2 ) ]]; then echo "PASS free AVD goes on to launch"
else echo "FAIL free AVD goes on to launch (exit $rc)"; echo "$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
kill "$LPID" 2>/dev/null
if grep -q -- "-avd localavd -port " "$T/sdk/emulator/emulator.calls" && ! grep -qE -- "-port (5554|5556) " "$T/sdk/emulator/emulator.calls"
then echo "PASS a new emulator skips ports in use ($(grep -oE -- '-port [0-9]+' "$T/sdk/emulator/emulator.calls"))"
else echo "FAIL emulator port: $(cat "$T/sdk/emulator/emulator.calls")"; fails=$((fails + 1)); fi
: > "$T/sdk/emulator/emulator.calls"; J avd start localavd gpu=swiftshader >/dev/null
if grep -q -- "-avd localavd .*-gpu swiftshader -read-only" "$T/sdk/emulator/emulator.calls"; then echo "PASS avd start gpu=swiftshader launches with it"
else echo "FAIL avd start gpu=swiftshader: $(cat "$T/sdk/emulator/emulator.calls")"; fails=$((fails + 1)); fi
touch "$T/hold.fail"
check "holders tool failing: refused"           2 "cannot check local use of avd:localavd" avd start localavd
rm "$T/hold.fail"
# avd wipe: only an AVD the owner lists in LNA_WIPE_AVDS (lna.local.conf), never one an emulator runs
: > "$T/sdk/emulator/emulator.calls"
check "avd wipe: none listed: refused"          2 "may not be changed by avd wipe from a CLIENT: $(hostname)'s user lists the AVDs that may in LNA_WIPE_AVDS (lna.local.conf); none are listed" \
  avd wipe localavd
check "status: no AVD may be wiped"             0 "a CLIENT may wipe (avd wipe): none" status
printf 'LNA_WIPE_AVDS=fakeavd\n' >> "$T/local.conf"
check "avd wipe: an AVD not listed refused"     2 "avd localavd may not be changed by avd wipe from a CLIENT" avd wipe localavd
printf '# a later line wins\nLNA_WIPE_AVDS = fakeavd, localavd\n' >> "$T/local.conf"
check "avd list: the AVDs that may be wiped"    0 "localavd  stopped  disk 0.0 GB (never booted)  needs 1024 MB to run  wipe allowed" avd list
check "status: the AVDs that may be wiped"      0 "a CLIENT may wipe (avd wipe): fakeavd localavd" status
check "avd wipe: an AVD running for me refused" 2 "avd fakeavd is running for you: avd stop fakeavd first" avd wipe fakeavd
out="$(HOME="$T/home" LNA_HOME="$T/home/lna" LNA_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
      LNA_PEER=otherpeer python3 -I "$JOB" avd wipe fakeavd 2>&1)"; rc=$?
if [[ $rc == 2 && "$out" == *"busy: $(hostname)/avd:fakeavd in use by lnatest"* ]]; then echo "PASS avd wipe: an AVD running for another CLIENT refused"
else echo "FAIL avd wipe for another CLIENT's AVD (exit $rc): $out"; fails=$((fails + 1)); fi
printf 'avd:localavd|unknown||/home/u/LocalProj|emulator qemu pid 42 on emulator-5556\n' > "$T/busy-avd_localavd"
check "avd wipe: an AVD in local use refused"   2 "busy: $(hostname)/avd:localavd in local use" avd wipe localavd
rm "$T/busy-avd_localavd"
# an emulator on the AVD that neither lna nor the holders tool knows (LNA_HOLD=off): found in /proc
printf 'LNA_HOLD=off\n' >> "$T/local.conf"
( exec -a qemu-system-x86_64 python3 -I -c 'import time; time.sleep(30)' -avd localavd ) & QPID=$!
sleep 0.5
check "avd wipe: an AVD an emulator runs outside lna refused" 2 "runs outside lna (emulator pid $QPID); an AVD is never changed for good under a running emulator" \
  avd wipe localavd
kill "$QPID" 2>/dev/null; wait "$QPID" 2>/dev/null
cp "$T/local.keep" "$T/local.conf"
if ! grep -q -- "-wipe-data" "$T/sdk/emulator/emulator.calls"; then echo "PASS avd wipe: a refused wipe never launches the AVD"
else echo "FAIL avd wipe: a refused wipe launched: $(cat "$T/sdk/emulator/emulator.calls")"; fails=$((fails + 1)); fi
if [[ ! -e "$T/home/lna/logs/avd-changes.log" ]]; then echo "PASS avd wipe: nothing logged as changed by a refusal"
else echo "FAIL avd wipe: avd-changes.log written by a refusal"; fails=$((fails + 1)); fi
# avd uninstall: the same guard, its own list (LNA_UNINSTALL_AVDS)
check "avd uninstall: none listed: refused"     2 "may not be changed by avd uninstall from a CLIENT: $(hostname)'s user lists the AVDs that may in LNA_UNINSTALL_AVDS (lna.local.conf); none are listed" \
  avd uninstall localavd com.example.app
check "avd uninstall: a bad package refused"    2 "usage: avd uninstall <avd> <package>" avd uninstall localavd 'not;a-package'
check "avd uninstall: one package only"         2 - avd uninstall localavd com.example.app extra
# avd list / images / create / delete: reuse first, then a new AVD within the host's limits
I35=system-images/android-35/google_apis/x86_64
# the SDK Command-line Tools: without android, a refusal with words (never a crash) and a status line
check "status: the SDK command-line tools"      0 "sdk command-line tools: (android, avdmanager)" status
chmod -x "$T/sdk/cmdline-tools/latest/bin/android"
check "status: a missing android tool named"    0 "sdk command-line tools: no android in $T/sdk/cmdline-tools/latest/bin" status
check "avd images without the android tool: refused" 2 "avd images needs the Android SDK Command-line Tools (latest) on $(hostname), and $T/sdk/cmdline-tools/latest/bin has no android: nothing done" avd images
check "sdk list without it: refused"            2 "sdk list needs the Android SDK Command-line Tools" sdk list
check "sdk install without it: refused"         2 "sdk install needs the Android SDK Command-line Tools" sdk install platforms/android-35
check "avd create without it: refused"          2 "avd create needs the Android SDK Command-line Tools" avd create t9 "$I35"
chmod +x "$T/sdk/cmdline-tools/latest/bin/android"
check "sdk list: the tool's own headings, installed first" 0 "Installed packages:
  cmake/3.31.6  1.0.0  A package
  platforms/android-33  1.0.0  A package  (not found in this SDK)" sdk list
check "sdk list: system images left out (avd images lists them)" 0 "Available packages:
  ndk/27.0.1  1.0.0  A package
  platforms/android-36" sdk list
check "sdk list <filter>: each heading stays, says when none match" 0 "Installed packages: none matching 'ndk'
Available packages:
  ndk/27.0.1  1.0.0  A package" sdk list ndk
if grep -q 'ERROR lna-job' "$T/home/lna/logs/errors.log" 2>/dev/null; then echo "FAIL the command-line tools checks: a crash was logged"; fails=$((fails + 1))
else echo "PASS the command-line tools checks: refusals, no crash"; fi
check "avd list: settings, disk and the memory to run" 0 "needs 1024 MB to run" avd list
check "avd list: avd create is on by default"   0 "avd create: on  made by CLIENTs 0/4" avd list
check "status: update from CLIENTs is off by default" 0 "update from CLIENTs: off (only" status
check "status: lna-server's start, none here"   0 "lna-server: no running server found in its pid file" status
if command -v bwrap >/dev/null && bwrap --ro-bind / / --unshare-net true 2>/dev/null; then
  check "status: networks of their own probed (bwrap --unshare-net works here)" 0 "a network of their own possible here: box yes, AVD " status
else
  check "status: networks of their own probed (no bwrap --unshare-net here)" 0 "a network of their own possible here: box no (" status
fi
cp "$T/local.conf" "$T/local.keep2"; printf 'lna_remote_update = ON\n' >> "$T/local.conf"
check "settings: keys and on/off in any case (lna_remote_update = ON is on)" 0 "update from CLIENTs: on (lna-client.sh update takes what is pushed)" status
cp "$T/local.keep2" "$T/local.conf"; printf 'LNA_SANDBOX=ON\n' >> "$T/local.conf"
check "settings: LNA_SANDBOX=ON keeps the sandbox on (only 0 or off turn it off)" 0 "sandbox: on (bubblewrap box per peer)" status
cp "$T/local.keep2" "$T/local.conf"; printf 'Lna_Sandbox=Off\n' >> "$T/local.conf"
check "settings: Lna_Sandbox=Off turns it off"  0 "sandbox: OFF" status
cp "$T/local.keep2" "$T/local.conf"; printf 'LNA_AVD_CREATE=Off\n' >> "$T/local.conf"
check "avd list: whether avd create is on"      0 "avd create: off (orders are written down for $(hostname)'s user)" avd list
check "avd create: off: the order is written down" 2 "has turned avd create off (LNA_AVD_CREATE=off in lna.local.conf): not created; the order is written down" \
  avd create t1 "$I35" device=pixel_4 ram=3072
check "avd create: the same order once"         2 "already written down" avd create t1 "$I35" device=pixel_4 ram=3072
if [[ "$(grep -c "^avd create t1 $I35 device=pixel_4 ram=3072  # a CLIENT's test AVD; asked by lnatest" "$T/home/lna/setup-requests.txt")" == 1 ]]
then echo "PASS avd create: setup-requests.txt holds the order once, with who asked"
else echo "FAIL avd create: setup-requests.txt: $(cat "$T/home/lna/setup-requests.txt" 2>&1)"; fails=$((fails + 1)); fi
check "avd create: a bad image refused"         2 "usage: avd create <name> system-images/android-N/<tag>/<abi>" avd create t1 'android-35;x86_64'
check "avd create: an image for another CPU refused" 2 "runs x86_64 or x86 system images, not arm64-v8a" \
  avd create t1 system-images/android-35/google_apis/arm64-v8a
check "avd create: a setting out of range refused" 2 "ram must be 1024-16384" avd create t1 "$I35" ram=99
check "avd create: an unknown setting refused"  2 "usage: avd create" avd create t1 "$I35" gpu=host
check "avd create: an existing name refused"    2 "avd fakeavd already exists" avd create fakeavd "$I35"
check "avd create: an AVD that fits is reused, not made" 2 "avd fakeavd on $(hostname) already has system-images/android-36/google_apis/x86_64: use it (avd start fakeavd)" \
  avd create t2 system-images/android-36/google_apis/x86_64
cp "$T/local.keep2" "$T/local.conf"; printf 'LNA_AVD_MIN_FREE_GB=99999999\n' >> "$T/local.conf"
check "avd create: no room left: refused"       2 "not enough disk on $(hostname) for this AVD" avd create t1 "$I35"
printf 'LNA_AVD_MIN_FREE_GB=0\n' >> "$T/local.conf"
check "avd create: an unknown device profile refused" 2 "no device profile pixel_99" avd create t1 "$I35" device=pixel_99
check "avd create: an image that does not download" 2 "was not installed (no system.img after the download); nothing created" \
  avd create t1 system-images/android-99/google_apis/x86_64
check "avd create: downloads the image, makes the AVD, sets its settings" 0 "created avd t1 on $(hostname): device=pixel_4 ram=3072 data=4096M cores=2 keyboard=yes" \
  avd create t1 "$I35" device=pixel_4 ram=3072 data=4096 cores=2 keyboard=yes
if grep -q "install $I35" "$T/sdk/cmdline-tools/latest/bin/android.calls" \
   && grep -q -- "create avd -n t1 -k system-images;android-35;google_apis;x86_64 -p $T/avdhome/t1.avd -d pixel_4" "$T/sdk/cmdline-tools/latest/bin/avdmanager.calls" \
   && [[ -f "$T/home/lna/created/t1.json" ]] && grep -q " t1 avd create t1 $I35" "$T/home/lna/logs/avd-changes.log"
then echo "PASS avd create: the SDK tools ran with the image, name, folder and profile; recorded and logged"
else echo "FAIL avd create: calls/record: $(tail -2 "$T/sdk/cmdline-tools/latest/bin/avdmanager.calls")"; fails=$((fails + 1)); fi
check "avd list: made by the CLIENT, may be wiped and changed" 0 "made by lnatest (avd create)  wipe allowed  uninstall allowed" avd list
check "avd list: its own memory to run (RAM + 1 GB)" 0 "needs 4096 MB to run" avd list
check "avd create: the same AVD again is refused: reuse it" 2 "avd t1 on $(hostname) already has $I35, device pixel_4 and these settings: use it" \
  avd create t3 "$I35" device=pixel_4 ram=3072
check "avd images: installed, downloadable, profiles" 0 "device profiles (device=): medium_phone pixel_4 pixel_7" avd images
check "avd images: what is installed needs no download" 0 "no download): $I35" avd images android-35
check "avd images: only this CPU's images to download" 0 "(1-2 GB each): system-images/android-36/google_apis_playstore/x86_64" avd images
printf 'LNA_AVD_CREATE_MAX=1\n' >> "$T/local.conf"
check "avd create: at most LNA_AVD_CREATE_MAX made by CLIENTs" 2 "already has 1 AVDs made by CLIENTs (max 1): t1(lnatest)" \
  avd create t4 "$I35" ram=4096
check "status: avd create and the disk"         0 "avd create: on  made by CLIENTs 1/1  disk free GB: SDK" status
check "avd delete: an AVD not made by avd create refused" 2 "avd fakeavd was not made by avd create" avd delete fakeavd
out="$(HOME="$T/home" LNA_HOME="$T/home/lna" LNA_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LNA_PEER=otherpeer python3 -I "$JOB" avd delete t1 2>&1)"
if [[ "$out" == *"avd t1 was made by lnatest: only that CLIENT deletes it"* ]]; then echo "PASS avd delete: another CLIENT's AVD refused"
else echo "FAIL avd delete: another CLIENT: $out"; fails=$((fails + 1)); fi
check "avd delete: removes its folder and .ini"  0 "deleted avd t1" avd delete t1
if [[ ! -e "$T/avdhome/t1.avd" && ! -e "$T/avdhome/t1.ini" && ! -e "$T/home/lna/created/t1.json" ]]; then echo "PASS avd delete: nothing of t1 left"
else echo "FAIL avd delete: t1 left behind"; fails=$((fails + 1)); fi
cp "$T/local.keep2" "$T/local.conf"
# this host's user makes a written-down order (server/install.sh setup): LNA_AVD_CREATE off, made for the CLIENT
printf 'LNA_AVD_CREATE=off\nLNA_AVD_MIN_FREE_GB=0\n' >> "$T/local.conf"
out="$(HOME="$T/home" LNA_HOME="$T/home/lna" LNA_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LNA_PEER=local LNA_ASKED_BY=newpc python3 -I "$JOB" avd create t5 "$I35" ram=2048 2>&1)"
if [[ "$out" == *"created avd t5"* ]] && grep -q '"peer": "newpc"' "$T/home/lna/created/t5.json"
then echo "PASS avd create by this host's user (setup): made with avd create off, for the CLIENT that asked"
else echo "FAIL avd create by this host's user: $out"; fails=$((fails + 1)); fi
check "avd list: made for the CLIENT that asked" 0 "made by newpc (avd create)" avd list
check "avd wipe: another CLIENT's AVD refused"  2 "avd t5 was made for newpc (avd create): only that CLIENT changes it for good" avd wipe t5
rm -rf "$T/avdhome/t5.avd" "$T/avdhome/t5.ini"          # deleted by hand on the SERVER (Device Manager)
check "avd create: an AVD deleted by hand no longer counts" 0 "made by CLIENTs 0/" avd list
cp "$T/local.keep2" "$T/local.conf"
mkdir -p "$T/home/lna/ws/lnatest/GProj"
printf '#!/usr/bin/env bash\necho "GRADLEW $*" >> "%s/gradlew.calls"\necho "BUILD SUCCESSFUL"\n' "$T" \
  > "$T/home/lna/ws/lnatest/GProj/gradlew"
printf 'LNA_SANDBOX=0\nLNA_QUEUE_MIN=0\n' >> "$T/local.conf"
printf 'gradle|1234abcd-0000|99|/home/u/LocalProj|gradle chain pid 77 in /home/u/LocalProj\n' > "$T/busy-gradle"
check "gradle in local use: refused after the wait, job aborted" 2 "busy: $(hostname)/gradle in local use: gradle chain pid 77" \
  gradle GProj :app:assembleDebug
if [[ ! -e "$T/gradlew.calls" ]]; then echo "PASS a refused build never runs gradlew"
else echo "FAIL a refused build ran gradlew"; fails=$((fails + 1)); fi
last="$(ls -t "$T/home/lna/jobs" | head -1)"
if grep -q '"status": "aborted"' "$T/home/lna/jobs/$last"; then echo "PASS the refused build ends as aborted"
else echo "FAIL the refused build's record: $(cat "$T/home/lna/jobs/$last")"; fails=$((fails + 1)); fi
rm "$T/busy-gradle"
check "gradle with no local use runs"           0 "RESULT" gradle GProj :app:assembleDebug
if tail -1 "$T/gradlew.calls" | grep -qE -- "--max-workers=[0-9]+$"; then echo "PASS gradle: a build without --max-workers gets one sized now"
else echo "FAIL gradle workers: $(tail -1 "$T/gradlew.calls")"; fails=$((fails + 1)); fi
J gradle GProj :app:assembleDebug --max-workers=1 >/dev/null
if [[ "$(tail -1 "$T/gradlew.calls" | grep -o -- '--max-workers=[0-9]*')" == "--max-workers=1" ]]; then echo "PASS gradle: the caller's --max-workers is kept, once"
else echo "FAIL gradle caller's workers: $(tail -1 "$T/gradlew.calls")"; fails=$((fails + 1)); fi
mkdir -p "$T/home/lna/ws/lnatest/EProj"
printf '#!/usr/bin/env bash\necho "GRADLEW $*" >> "%s/gradlew.calls"\necho "FIXTURES=${FIXTURES:-unset} HOME=$HOME"\necho "BUILD SUCCESSFUL"\n' "$T" \
  > "$T/home/lna/ws/lnatest/EProj/gradlew"
check "gradle: env= reaches the build"              0 "FIXTURES=src/x HOME=$T/home/lna/box/lnatest/home" gradle EProj env=FIXTURES=src/x :a:test
if ! tail -1 "$T/gradlew.calls" | grep -q 'env='; then echo "PASS gradle: env words are not passed to gradlew"
else echo "FAIL gradle: env word reached gradlew: $(tail -1 "$T/gradlew.calls")"; fails=$((fails + 1)); fi
check "gradle: env=HOME refused"                   2 "REFUSE env HOME not allowed" gradle EProj env=HOME=/tmp :a:test
check "test: env= words alone keep the default task" 0 "FIXTURES=src/y" test EProj fakeavd env=FIXTURES=src/y
if tail -1 "$T/gradlew.calls" | grep -q -- "connectedDebugAndroidTest"; then echo "PASS test: the default task runs beside env words"
else echo "FAIL test default task with env: $(tail -1 "$T/gradlew.calls")"; fails=$((fails + 1)); fi
# SDK packages: installed means package.xml (or source.properties); a folder an install left with only
# .installer is "unfinished": not listed as installed, moved aside (sdk-half/) before installing it again,
# never while it may still be written (changed in the last 30 minutes)
mkdir -p "$T/sdk/platforms/android-40/.installer" "$T/sdk/platforms/android-41/.installer"
touch -d 2020-01-01 "$T/sdk/platforms/android-40/.installer" "$T/sdk/platforms/android-40"
out="$(J status)"
if [[ "$out" == *"unfinished installs, not usable: platforms/android-40 platforms/android-41"* \
      && "$(grep '^sdk: platforms:' <<< "$out")" != *android-40* ]]
then echo "PASS status: unfinished SDK installs are named apart, not as installed"
else echo "FAIL status, unfinished SDK installs: $(grep '^sdk' <<< "$out")"; fails=$((fails + 1)); fi
check "status: sdk auto install on by default"      0 "sdk auto install: on" status
check "sdk install: an unfinished one is moved aside and installed" 0 "RESULT sdk install platforms/android-40 pass" \
  sdk install platforms/android-40
if ls -d "$T/home/lna/sdk-half/platforms_android-40."*/.installer >/dev/null 2>&1 && [[ -f "$T/sdk/platforms/android-40/package.xml" ]]
then echo "PASS sdk install: the unfinished folder is kept in sdk-half/, the package is complete"
else echo "FAIL sdk install of an unfinished package: $(ls -R "$T/home/lna/sdk-half" "$T/sdk/platforms/android-40" 2>&1 | head)"; fails=$((fails + 1)); fi
check "sdk install: one being installed now is left alone" 1 "being installed on $(hostname) right now" \
  sdk install platforms/android-41
check "sdk install: a broken-off install fails"   1 "the SDK has only an unfinished platforms/android-97" sdk install platforms/android-97
check "sdk install: an installed one is not installed again" 0 "platforms/android-40: already installed" sdk install platforms/android-40
rm -rf "$T/sdk/platforms/android-41" "$T/sdk/platforms/android-97"
# a build that lacks an SDK package: named, and with LNA_SDK_AUTO_INSTALL=on (default) installed, then built again
mkdir -p "$T/home/lna/ws/lnatest/SdkProj"
cat > "$T/home/lna/ws/lnatest/SdkProj/gradlew" <<EOF
#!/bin/sh
echo "SDKBUILD" >> "$T/sdkbuild.calls"
if [ -f "\$ANDROID_HOME/platforms/android-50/package.xml" ] && [ -z "\$NEED_NDK" ]; then echo "BUILD SUCCESSFUL"; exit 0; fi
echo "FAILURE: Build failed with an exception."
echo "* What went wrong:"
echo "Could not determine the dependencies of task ':app:compileDebugJavaWithJavac'."
echo "> Failed to install the following SDK components:"
if [ -n "\$NEED_NDK" ]; then echo "      ndk;27.0.1 NDK (Side by side) 27.0.1"; else echo "      platforms;android-50 Android SDK Platform 50"; fi
echo "  The SDK directory is not writable (\$ANDROID_HOME)"
echo "BUILD FAILED in 1s"
exit 1
EOF
cp "$T/local.conf" "$T/local.keep3"; echo "LNA_SDK_AUTO_INSTALL=off" >> "$T/local.conf"
check "gradle: a missing SDK package is named, with how to get it" 1 \
  "missing on $(hostname): the build needs platforms/android-50, which $(hostname)'s SDK does not have. The box's SDK is read-only" \
  gradle SdkProj :app:assembleDebug
check "gradle: with auto install off it says so"  1 "LNA_SDK_AUTO_INSTALL is off" gradle SdkProj :app:assembleDebug
[[ -e "$T/sdk/platforms/android-50" ]] && { echo "FAIL auto install off: the package was installed"; fails=$((fails + 1)); } \
  || echo "PASS gradle: with auto install off nothing is installed"
cp "$T/local.keep3" "$T/local.conf"; rm -f "$T/sdkbuild.calls"
check "gradle: auto install installs the missing platform" 0 "platforms/android-50: installed" gradle SdkProj :app:assembleDebug
if [[ "$(grep -c SDKBUILD "$T/sdkbuild.calls")" == 2 && -f "$T/sdk/platforms/android-50/package.xml" ]] \
   && grep -q "building again" "$T/home/lna/logs/$(ls -t "$T/home/lna/logs" | grep -m1 'gradle')"
then echo "PASS gradle: built again once, after the install"
else echo "FAIL gradle auto install: $(cat "$T/sdkbuild.calls" 2>&1)"; fails=$((fails + 1)); fi
last="$(ls -t "$T/home/lna/jobs" | head -1)"
if grep -q '"status": "pass"' "$T/home/lna/jobs/$last"; then echo "PASS gradle: the job passes after the second build"
else echo "FAIL gradle auto install record: $(cat "$T/home/lna/jobs/$last")"; fails=$((fails + 1)); fi
rm -f "$T/sdkbuild.calls"
check "gradle: an NDK is not installed by a build, only named" 1 "the build needs ndk/27.0.1" \
  gradle SdkProj env=NEED_NDK=1 :app:assembleDebug
if [[ "$(grep -c SDKBUILD "$T/sdkbuild.calls")" == 1 && ! -e "$T/sdk/ndk/27.0.1" ]]; then echo "PASS gradle: no install, no second build for an NDK"
else echo "FAIL gradle NDK: $(cat "$T/sdkbuild.calls")"; fails=$((fails + 1)); fi
mkdir -p "$T/home/lna/ws/lnatest/TProj"
printf '#!/bin/sh\necho "Unable to download toolchain matching the requirements ({languageVersion=29})"\nexit 1\n' \
  > "$T/home/lna/ws/lnatest/TProj/gradlew"
check "gradle: a missing JDK gets a hint naming the box's JDKs" 1 "hint: the build wants a JDK the box does not have" \
  gradle TProj :app:assembleDebug
check "gradle: a missing JDK is written down for the SERVER's user" 1 "missing: jdk 29, already written down for $(hostname)'s user" \
  gradle TProj :app:assembleDebug
if [[ "$(grep -c "^jdk 29  # a CLIENT's build asked for it" "$T/home/lna/setup-requests.txt")" == 1 ]]
then echo "PASS gradle: setup-requests.txt holds the JDK once"
else echo "FAIL gradle: setup-requests.txt: $(cat "$T/home/lna/setup-requests.txt")"; fails=$((fails + 1)); fi
# Local use beside lna's own builds: hold names only its first match; when that is an lna build (a dir in
# the workspaces), lna-job looks for other Gradle wrappers itself.
printf 'gradle|unknown||?|gradle chain pid 99999 in %s\n' "$(realpath "$T/home/lna/ws/lnatest/SlowProj" 2>/dev/null || echo "$T/home/lna/ws/lnatest/SlowProj")" > "$T/busy-gradle"
check "gradle: another lna build is not local use" 0 "RESULT" gradle GProj :app:assembleDebug
mkdir -p "$T/elsewhere"; (cd "$T/elsewhere" && exec sleep 30) & LOCALPID=$!
sleep 0.3; echo "$LOCALPID" > "$T/sdk/platform-tools/pgrep.pids"
check "gradle: a local build behind lna's own is local use" 2 "in local use: gradle chain pid $LOCALPID in $T/elsewhere" \
  gradle GProj :app:assembleDebug
kill "$LOCALPID" 2>/dev/null; rm -f "$T/sdk/platform-tools/pgrep.pids" "$T/busy-gradle"
# Gradle slots (LNA_MAX_GRADLE) and the project lock
mkdir -p "$T/home/lna/ws/lnatest/SlowProj"
printf '#!/bin/sh\ntouch "%s/slow.started"\nsleep 4\necho BUILD SUCCESSFUL\n' "$T" > "$T/home/lna/ws/lnatest/SlowProj/gradlew"
slow() { rm -f "$T/slow.started"; J gradle SlowProj :a:b > "$T/slow.out" & SLOW=$!
         for _ in $(seq 1 50); do [[ -e "$T/slow.started" ]] && break; sleep 0.2; done; }
cp "$T/local.conf" "$T/local.slots"; printf 'LNA_MAX_GRADLE=2\nLNA_GRADLE_MIN_MB=1\n' >> "$T/local.conf"
slow
check "slots: a second build runs beside the first (LNA_MAX_GRADLE=2)" 0 " pass exit=0" gradle GProj :app:assembleDebug
check "slots: never two jobs in one project"   2 "busy: $(hostname)/proj@lnatest@SlowProj held by lnatest" gradle SlowProj :a:b
check "slots: status counts the running build" 0 "gradle jobs 1/2 running" status
wait "$SLOW"; if grep -q " pass exit=0" "$T/slow.out"; then echo "PASS slots: the first build ends normally"
else echo "FAIL slots: first build: $(tail -2 "$T/slow.out")"; fails=$((fails + 1)); fi
printf 'LNA_GRADLE_MIN_MB=99999999\n' >> "$T/local.conf"
slow
check "slots: a build beside another needs LNA_GRADLE_MIN_MB" 2 "a build beside them needs 99999999 MB" gradle GProj :app:assembleDebug
wait "$SLOW"
cp "$T/local.slots" "$T/local.conf"
slow
check "slots: one slot (the default): the second build is refused" 2 "busy: $(hostname)/gradle held by lnatest" gradle GProj :app:assembleDebug
wait "$SLOW"
cp "$T/lna.conf.base" "$T/local.conf"
# remove: a project, the results of finished jobs, uploads; never while it builds, never through a link
W="$T/home/lna/ws/lnatest"
cp "$T/local.slots" "$T/local.conf"          # no sandbox here, as for the slot checks
slow
SID="$(python3 -I -c 'import glob, json, sys
print(next(d["id"] for d in map(lambda f: json.load(open(f)), glob.glob(sys.argv[1] + "/*.json")) if d["status"] == "running"))' \
  "$T/home/lna/jobs")"
check "remove: refused while a job builds in the project" 2 "busy: $(hostname)/proj@lnatest@SlowProj" remove SlowProj
check "remove _out <a running job>: refused"   2 "job $SID is running" remove _out "$SID"
check "remove _out: the finished jobs' results go" 0 "kept those of your running jobs: $SID" remove _out
wait "$SLOW"
if [[ "$(ls "$W/_out")" == "$SID" ]] && grep -q "^RESULT $SID pass" "$W/_out/$SID/job.log"
then echo "PASS remove _out: a running job's folder stays; its job.log ends with its RESULT"
else echo "FAIL remove _out: $(ls "$W/_out" | head -3) $(tail -2 "$W/_out/$SID/job.log" 2>&1)"; fails=$((fails + 1)); fi
mkdir -p "$W/RmProj/app/build" "$T/home/lna/pushed/lnatest"; head -c 3000000 /dev/zero > "$W/RmProj/app/build/big"
touch "$T/home/lna/pushed/lnatest/RmProj"
check "remove: a project, with its size"       0 "removed project RmProj from your workspace on $(hostname) (3 MB)" remove RmProj
if [[ ! -e "$W/RmProj" && ! -e "$T/home/lna/pushed/lnatest/RmProj" ]]; then echo "PASS remove: the project and its push stamp are gone"
else echo "FAIL remove: RmProj is still there"; fails=$((fails + 1)); fi
check "remove: no such project"                2 "no project 'RmProj'" remove RmProj
check "remove: not a project name"             2 "usage: remove" remove ../GProj
check "remove: _out takes one job id at most"  2 "usage: remove" remove _out a b
check "remove: _in takes no more words"        2 "usage: remove" remove _in x
mkdir -p "$T/victim"; echo keep > "$T/victim/keep"; ln -s "$T/victim" "$W/LinkProj"
check "remove: a project that is a symlink: only the link goes" 0 "removed the link LinkProj" remove LinkProj
mv "$W/_out" "$W/_out.real"; ln -s "$T/victim" "$W/_out"
check "remove _out: a symlink is refused"      2 "_out is a symlink" remove _out
rm "$W/_out"; mv "$W/_out.real" "$W/_out"
if [[ -e "$T/victim/keep" ]]; then echo "PASS remove: nothing behind a link was deleted"
else echo "FAIL remove: deleted through a link"; fails=$((fails + 1)); fi
mkdir -p "$W/_in"; echo x > "$W/_in/a.apk"
check "remove _in: uploads"                    0 "upload(s) from _in/" remove _in
if [[ -z "$(ls -A "$W/_in")" ]]; then echo "PASS remove _in: _in is empty"; else echo "FAIL remove _in: $(ls "$W/_in")"; fails=$((fails + 1)); fi
cp "$T/lna.conf.base" "$T/local.conf"

HOME="$T/home" LNA_HOME="$T/home/lna" LNA_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LNA_PEER=lnatest python3 -I -B - "$JOB" <<'PY' || fails=$((fails + 1))
import importlib, importlib.machinery, importlib.util, os, sys, time, types
spec = importlib.util.spec_from_loader("lnajob", importlib.machinery.SourceFileLoader("lnajob", sys.argv[1]))
entry = importlib.util.module_from_spec(spec); spec.loader.exec_module(entry)   # loads the package lna_job
MODS = [importlib.import_module(f"lna_job.{n}") for n in sys.modules["lna_job"].MODULES]
class Modules:
    """m.<name>: lna-job's name, read from and patched in the one module that defines it, so a patch
    reaches every caller (the modules call each other as <module>.<name>)."""
    def _home(self, name):
        for mod in MODS:
            if name in vars(mod) and not isinstance(vars(mod)[name], types.ModuleType):
                return mod
        for mod in MODS:                     # a standard module (m.time.sleep = ...): one object everywhere
            if name in vars(mod):
                return mod
        raise AttributeError(name)
    def __getattr__(self, name):
        return getattr(self._home(name), name)
    def __setattr__(self, name, value):
        setattr(self._home(name), name, value)
m = Modules()
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name); bad += 0 if cond else 1
proj = m.WS / "Proj"; (proj / "app" / "build" / "outputs" / "apk").mkdir(parents=True)
(proj / "gradlew").write_text("")
(proj / "app" / "build" / "outputs" / "apk" / "in-tree.apk").write_text("x")
root = m.box_tmp() / "myapp-build-abc"
(root / "app-android" / "outputs" / "apk" / "full" / "debug").mkdir(parents=True)
(root / "app-android" / "outputs" / "apk" / "full" / "debug" / "app.apk").write_text("apk")
(root / "app-android" / "intermediates" / "deep" / "a" / "b" / "test-results").mkdir(parents=True)
(root / "core-lib" / "test-results" / "test").mkdir(parents=True)
(root / "core-lib" / "test-results" / "test" / "TEST-x.xml").write_text(
    '<testsuite name="x" tests="5" failures="1" errors="0"><testcase name="t1" classname="a.X"><failure/></testcase></testsuite>')
os.symlink("/etc", root / "evil")
m.JOB_ID = "test-job"; (m.OUT / m.JOB_ID).mkdir(parents=True, exist_ok=True)
names = sorted(str(n) for _, n in m.build_dirs(proj))
ok("build dirs: in-tree and relocated, no deep or symlinked ones",
   names == ["Proj/app/build", "_tmp/myapp-build-abc/app-android", "_tmp/myapp-build-abc/core-lib"])
arts = m.collect(proj, time.time() - 5)
ok("collect returns both APKs", len(arts) == 2 and any("_tmp/myapp-build-abc/app-android" in a for a in arts))
ok("test summary reads the relocated XML", m.test_summary(proj, time.time() - 5) == (5, 1, ["a.X#t1"]))
ok("gradle args drop --console=plain, keep --max-workers",
   m.gradle_args(["--console=plain", "--max-workers=2", ":app:test"]) == ["--max-workers=2", ":app:test"])
env, rest = m.split_env(["env=FIXTURES=src/x", ":a:test", "env=MODE=fast"])
ok("env words: split from the gradle words", env == {"FIXTURES": "src/x", "MODE": "fast"} and rest == [":a:test"])
for w in ("env=PATH=/x", "env=HOME=/x", "env=TMPDIR=/x", "env=JAVA_TOOL_OPTIONS=-x", "env=LD_PRELOAD=/x",
          "env=ANDROID_SERIAL=emulator-5556", "env=GRADLE_OPTS=-x", "env=ADB_VENDOR_KEYS=/x", "env=LNA_PEER=x",
          "env=lower=x", "env=A", "env=A=b c"):
    try:
        m.split_env([w]); ok(f"env word refused: {w}", False)
    except m.Refuse:
        pass
ok("env words: the box's own, JVM, loader, adb and lna names refused", True)
be = m.box_env(None, {"FOO": "1", "HOME": "/x"})
ok("env words: kept, and the box's own settings win", be["FOO"] == "1" and be["HOME"] != "/x")
try:
    m.split_env([f"env=V{i}=x" for i in range(17)]); ok("env words: at most 16", False)
except m.Refuse:
    ok("env words: at most 16", True)
ok("gradle args: a bare -P<name> (a switch) and --rerun are kept",
   m.gradle_args(["-Pdesktop", ":a:test", "--rerun", "-Pk=v"]) == ["-Pdesktop", ":a:test", "--rerun", "-Pk=v"])
try:
    m.gradle_args(["-Pa;b", ":a:b"]); ok("a bad -P word refused with the accepted form", False)
except m.Refuse as e:
    ok("a bad -P word refused with the accepted form", "-P<name> or -P<name>=<value>" in str(e))
try:
    m.gradle_args(["--max-workers=999", ":a:b"]); ok("--max-workers above the CPU count refused", False)
except m.Refuse:
    ok("--max-workers above the CPU count refused", True)
os.chmod(m.BOX_TMP, 0o755); m.box_tmp()
ok("box /tmp forced back to 0700", (os.stat(m.BOX_TMP).st_mode & 0o777) == 0o700)
log = ("> Task :x:compileKotlin FAILED\ne: file:///A.kt:1:1 Unresolved reference 'foo'.\nw: file:///B.kt:1:1 deprecated\n"
       "T > m FAILED\nFAILURE: Build failed with an exception.\n\n* What went wrong:\nExecution failed for task ':x'.\n"
       "> Compilation error.\n\n* Try:\n> Run with --stacktrace\nBUILD FAILED in 1s")
_, errs = m.build_errors(log)
ok("build errors keep e:, the failed task and test, the What went wrong block",
   any(l.startswith("e: ") for l in errs) and "T > m FAILED" in errs and "> Compilation error." in errs)
ok("build errors drop warnings and the Try block", not any(l.startswith(("w: ", "> Run with")) for l in errs))
seq, said = ["gradle chain pid 7", "gradle chain pid 7", ""], []
m.local_user = lambda res: seq.pop(0)
m.say = lambda *a: said.append(" ".join(map(str, a)))
m.time.sleep = lambda s: None
m.wait_local("gradle", 600)
ok("local use: one QUEUED line while busy, goes on when free", sum("QUEUED" in s for s in said) == 1 and not seq)
# Gradle slots in one process: two slots, a third refused; a stale .owner without its lock is not a build
m.CONF.update(LNA_MAX_GRADLE="2", LNA_GRADLE_MIN_MB="1")
(m.LOCKS / "gradle-2.owner").write_text("ghost x - 00:00:00\n")
ok("slots: a leftover .owner file alone is not a running build", m.building_peers() == [])
with m.GradleSlot(0) as a, m.GradleSlot(0) as b:
    ok("slots: two slots taken", {a.name, b.name} == {"gradle", "gradle-2"} and m.building_peers() == ["lnatest", "lnatest"])
    try:
        with m.GradleSlot(0):
            ok("slots: a third is refused", False)
    except m.Refuse as e:
        ok("slots: a third is refused, naming the holders", "held by lnatest" in str(e))
ok("slots: released", m.building_peers() == [])
# can start now: what the capacity line tells a CLIENT it may send at once (one emulator runs: fakeavd)
keep = dict(m.CONF), m.mem_avail_mb, m.local_user
m.CONF.update(LNA_MAX_GRADLE="2", LNA_GRADLE_MIN_MB="4000", LNA_MAX_EMUS="3", LNA_EMU_MIN_MB="3000")
m.local_user = lambda res: ""
def now(mb):
    m.mem_avail_mb = lambda: mb
    return m.capacity().split("can start now: ")[1]
ok("can start now: plenty of memory: every free slot", now(100000) == "gradle 2, emulators 2")
ok("can start now: memory for one build beside another, one emulator", now(5000) == "gradle 1 (memory), emulators 1 (memory)")
ok("can start now: an idle host starts its first build whatever the memory", now(1000) == "gradle 1 (memory), emulators 0 (memory)")
with m.GradleSlot(0):
    ok("can start now: a build running, memory for the next", now(100000) == "gradle 1, emulators 2")
    ok("can start now: a build running, too little memory beside it", now(3000) == "gradle 0 (memory), emulators 1 (memory)")
    m.mem_avail_mb = lambda: 100000
    with m.GradleSlot(0):
        ok("can start now: every Gradle slot taken", now(100000) == "gradle 0 (slots full), emulators 2")
m.CONF.update(LNA_MAX_EMUS="1")
ok("can start now: every emulator slot taken", now(100000).endswith("emulators 0 (slots full)"))
m.local_user = lambda res: "gradle chain pid 7 in /home/u/P (no Claude session known)"
ok("can start now: this host's own Gradle running: no build", now(100000).startswith("gradle 0 (local use), "))
def failing(res):
    raise m.Refuse("cannot check local use of gradle")
m.local_user = failing
ok("can start now: the local-use check failing: no build", now(100000).startswith("gradle 0 (local use not checked), "))
m.CONF.clear(); m.CONF.update(keep[0]); m.mem_avail_mb, m.local_user = keep[1], lambda res: ""
said.clear()
with m.Lock("proj@other@SecretProj"), m.Lock("proj@lnatest@MyProj"):
    m.status()
ok("status: my project lock shown, another peer's project name never", "proj@lnatest@MyProj" in "\n".join(said)
   and "SecretProj" not in "\n".join(said))
m.CONF.update(LNA_MAX_GRADLE="1")
# a serial no AVD of lna runs as (it stopped mid-job): never this host's adb server, where another emulator may
# have taken that serial; no console word either
(m.SDK / "platform-tools" / "adb.calls").write_text("")
try:
    m.adb_argv("emulator-5590", "shell", "input", "keyevent", "82")
    ok("adb for a serial lna does not run: refused", False)
except m.Refuse as e:
    ok("adb for a serial lna does not run: refused, never this host's server", "no AVD of lna runs as emulator-5590" in str(e)
       and m.adb_state("emulator-5590") == "" and m.console("emulator-5590", "kill")[0] == 1
       and "emulator-5590" not in (m.SDK / "platform-tools" / "adb.calls").read_text())
# an AVD whose guest never accepts this host's adb key: refused with the cause, stopped, not 10 min of waiting
(m.SDK / "platform-tools" / "adb.state").write_text("unauthorized\n")
(m.SDK / "emulator" / "emulator.stay").write_text("")
m.AUTH_WAIT_S = 0
m.local_user = lambda res: ""
for f in ("platform-tools/adb.calls", "emulator/emulator.calls"):
    (m.SDK / f).write_text("")
try:
    keep_wipe = m.CONF["LNA_WIPE_AVDS"]
    m.CONF["LNA_WIPE_AVDS"] = ""
    try:
        m.emu_start("localavd")
        ok("avd start: a device that stays unauthorized is refused", False)
    except m.Refuse as e:
        ok("avd start: a device that stays unauthorized is refused, named, and stopped",
           "device unauthorized" in str(e) and not (m.EMUS / "localavd.json").exists())
        ok("avd start: unauthorized, wipe not allowed: the SERVER's user is named for the fix",
           "The SERVER's user makes the AVD on this host, or wipes its data once" in str(e))
        launches = [l for l in (m.SDK / "emulator" / "emulator.calls").read_text().splitlines() if l.startswith("EMU ")]
        ok("avd start: unauthorized: one boot, then the refusal (a second boot with -skip-adb-auth did not help for real)",
           len(launches) == 1 and "-skip-adb-auth" not in launches[0] and "skip-adb-auth" not in str(e))
    m.CONF["LNA_WIPE_AVDS"] = "localavd"
    try:
        m.emu_start("localavd")
        ok("avd start: unauthorized, wipe allowed: refused", False)
    except m.Refuse as e:
        ok("avd start: unauthorized, wipe allowed: the refusal names avd wipe <avd>",
           "You may wipe it: avd wipe localavd (erases its data" in str(e))
    m.CONF["LNA_WIPE_AVDS"] = keep_wipe
finally:
    for f in ("platform-tools/adb.state", "emulator/emulator.stay"):
        (m.SDK / f).unlink(missing_ok=True)
emu_calls = (m.SDK / "emulator" / "emulator.calls").read_text()
ok("avd start: adb's server runs before the AVD is launched", "-avd localavd" in emu_calls and "ADB-UP" in emu_calls)
ok("avd start: read-only and cold (no snapshot load or save), never -wipe-data",
   all(f in emu_calls for f in ("-read-only", "-no-snapshot-load", "-no-snapshot-save")) and "-wipe-data" not in emu_calls)
# avd wipe: a listed, stopped AVD: snapshots removed, -wipe-data, logged, booted once, stopped
m.CONF["LNA_WIPE_AVDS"] = "localavd"
snap = m.avd_dir("localavd") / "snapshots" / "default_boot"
snap.mkdir(parents=True); (snap / "snapshot.pb").write_text("x")
(m.SDK / "emulator" / "emulator.stay").write_text("")
(m.SDK / "emulator" / "emulator.calls").write_text("")
said.clear()
try:
    m.avd_wipe("localavd")
    wipe_err = ""
except m.Refuse as e:
    wipe_err = str(e)
finally:
    (m.SDK / "emulator" / "emulator.stay").unlink()
emu_calls = (m.SDK / "emulator" / "emulator.calls").read_text()
ok("avd wipe: launched -read-only, cold and -wipe-data",
   all(f in emu_calls for f in ("-avd localavd", "-read-only", "-no-snapshot-load", "-no-snapshot-save", "-wipe-data")))
ok("avd wipe: the AVD's snapshots removed", not snap.parent.exists())
wl = (m.LOGS / "avd-changes.log").read_text() if (m.LOGS / "avd-changes.log").exists() else ""
ok("avd wipe: logged with the CLIENT and the AVD", "lnatest" in wl and " localavd wipe " in wl)
ok("avd wipe: booted once, then stopped", not wipe_err and not (m.EMUS / "localavd.json").exists()
   and any("wiped avd localavd" in s for s in said))
# while a wipe boots, nobody drives or reuses the AVD
m.emu_save("localavd", {"avd": "localavd", "peer": "lnatest", "pid": os.getpid(), "port": 5560,
                        "serial": "emulator-5560", "started": 0, "last_used": 0, "change": "wipe"})
for name, fn in (("device actions", lambda: m.my_emu("localavd")), ("avd start / test", lambda: m.emu_start("localavd"))):
    try:
        fn()
        ok(f"avd wipe: {name} refused while it boots", False)
    except m.Refuse as e:
        ok(f"avd wipe: {name} refused while it boots", "being changed for good" in str(e))
(m.EMUS / "localavd.json").unlink()
# avd uninstall: a listed, stopped AVD boots writable once; the app goes, then the snapshots
m.CONF["LNA_UNINSTALL_AVDS"] = "localavd"
def uninstall_run(installed):
    snap.mkdir(parents=True, exist_ok=True); (snap / "snapshot.pb").write_text("x")
    (m.SDK / "emulator" / "emulator.stay").write_text("")
    (m.SDK / "platform-tools" / "adb.nopkg").unlink(missing_ok=True)
    if not installed:
        (m.SDK / "platform-tools" / "adb.nopkg").write_text("")
    for f in ("emulator/emulator.calls", "platform-tools/adb.calls"):
        (m.SDK / f).write_text("")
    said.clear()
    try:
        m.avd_uninstall("localavd", "com.example.app")
        return ""
    except m.Refuse as e:
        return str(e)
    finally:
        (m.SDK / "emulator" / "emulator.stay").unlink()
        (m.SDK / "platform-tools" / "adb.nopkg").unlink(missing_ok=True)
err = uninstall_run(True)
emu_calls = (m.SDK / "emulator" / "emulator.calls").read_text()
adb_calls = (m.SDK / "platform-tools" / "adb.calls").read_text()
ok("avd uninstall: boots writable (no -read-only), cold, never -wipe-data",
   "-avd localavd" in emu_calls and "-read-only" not in emu_calls and "-wipe-data" not in emu_calls
   and "-no-snapshot-load" in emu_calls and "-no-snapshot-save" in emu_calls)
ok("avd uninstall: adb uninstall, then a guest sync", "uninstall com.example.app" in adb_calls and "shell sync" in adb_calls)
ok("avd uninstall: done, stopped, snapshots removed, logged",
   not err and not (m.EMUS / "localavd.json").exists() and not snap.parent.exists()
   and " localavd uninstall com.example.app " in (m.LOGS / "avd-changes.log").read_text()
   and any("uninstalled com.example.app from avd localavd for good" in s for s in said))
n_log = (m.LOGS / "avd-changes.log").read_text().count("uninstall")
err = uninstall_run(False)
ok("avd uninstall: an app not installed: refused, stopped, snapshots kept, nothing logged",
   "is not installed on avd localavd; its apps are unchanged" in err and not (m.EMUS / "localavd.json").exists()
   and snap.exists() and (m.LOGS / "avd-changes.log").read_text().count("uninstall") == n_log
   and "uninstall com.example.app" not in (m.SDK / "platform-tools" / "adb.calls").read_text())
real_emu_stop = m.emu_stop
m.emu_stop = lambda avd, **k: (m.EMUS / f"{avd}.json").unlink(missing_ok=True) or ("killed" if k.get("wait_s") == 120 else True)
err = uninstall_run(True)
m.emu_stop = real_emu_stop
ok("avd uninstall: an emulator that had to be killed: reported as possibly damaged, snapshots kept",
   "did not quit within 2 minutes and was killed" in err and snap.exists())
# an AVD with much RAM needs that much free before it starts (its hw.ramSize + 1 GB), not just LNA_EMU_MIN_MB
cfg = m.avd_dir("localavd") / "config.ini"
cfg.parent.mkdir(parents=True, exist_ok=True); cfg.write_text("hw.ramSize=4G\n")
real_avail, real_box_stop = m.mem_avail_mb, m.box_stop
m.mem_avail_mb, m.box_stop = (lambda: 4500), (lambda: False)
try:
    m.ensure_emu_memory("localavd"); err = ""
except m.Refuse as e:
    err = str(e)
ok("avd start: an AVD's own RAM counts (4G + 1 GB > 4500 MB available)", "an emulator of avd localavd needs 5120 MB" in err)
m.mem_avail_mb, m.box_stop = real_avail, real_box_stop
cfg.unlink()
# JDKs the box can see: a JDK with javac and a release file, listed once (a symlink to it is the same one)
jvm = m.HOME / "jvm"
for name, ver, javac in (("jdk-17", "17.0.9", True), ("jre-21", "21.0.1", False), ("jdk-8", "1.8.0_402", True)):
    (jvm / name / "bin").mkdir(parents=True)
    (jvm / name / "release").write_text(f'IMPLEMENTOR="x"\nJAVA_VERSION="{ver}"\n')
    if javac:
        (jvm / name / "bin" / "javac").write_text("")
os.symlink(jvm / "jdk-17", jvm / "default-java")
(jvm / "jdk-17" / "bin" / "java").write_text("#!/bin/sh\n"); os.chmod(jvm / "jdk-17" / "bin" / "java", 0o755)
m.CONF["LNA_JAVA_HOME"] = str(jvm / "default-java")          # its real path is jdk-17: listed once
m.JDK_ROOTS, m.BOX_RO = [jvm], (str(m.HOME) + "/",)
ok("jdks: JDKs with javac, each once, with their major", m.jdks() == [(8, str(jvm / "jdk-8")), (17, str(jvm / "jdk-17"))])
gp = m.BOX / "home" / ".gradle" / "gradle.properties"
gp.parent.mkdir(parents=True, exist_ok=True); gp.write_text("old\n")
m.write_box_props()
ok("box gradle.properties rewritten, with the JDK paths",
   "old" not in gp.read_text() and f"org.gradle.java.installations.paths={jvm}/jdk-8,{jvm}/jdk-17\n" in gp.read_text())
m.BOX_RO = ("/nowhere/",)
ok("jdks: outside what the box mounts, only the JDK Gradle runs on (mounted for it)", m.jdks() == [(17, str(jvm / "jdk-17"))])
ok("java_home: LNA_JAVA_HOME, its real path", m.java_home() == str(jvm / "jdk-17"))
e = m.box_env_vars()
ok("box env: JAVA_HOME and PATH start from LNA_JAVA_HOME",
   e is None or (e["JAVA_HOME"] == str(jvm / "jdk-17") and e["PATH"].startswith(f"{jvm}/jdk-17/bin:")))
def refusal(f):
    try:
        f(); return ""
    except m.Refuse as x:
        return str(x)
m.CONF["LNA_JAVA_HOME"] = str(jvm / "jre-21")
ok("java_home: a folder without bin/java refused with words", "has no bin/java" in refusal(m.java_home))
ok("status: the java line says so instead of crashing", "no JDK for Gradle" in m.java_line())
hb = m.HOME / "bin"; hb.mkdir(exist_ok=True); (hb / "java").write_text("#!/bin/sh\n"); os.chmod(hb / "java", 0o755)
m.CONF["LNA_JAVA_HOME"] = str(m.HOME)                          # the test's own home ($T/home), with a bin/java
ok("java_home: the home folder itself refused, never mounted", "a CLIENT's box must not see" in refusal(m.java_home))
(hb / "java").unlink()
ok("mount guard: nor what holds it, nor ~/.ssh or the lna home",
   "holds" in m.mount_refusal("/") and m.mount_refusal(m.HOME / ".ssh" / "x") and m.mount_refusal(m.LNA)
   and m.mount_refusal(jvm / "jdk-17") == "")
m.CONF["LNA_JAVA_HOME"] = ""
# a project that pins org.gradle.java.home (a path on the CLIENT): this host's JDK of that major, or a refusal
m.BOX_RO = (str(m.HOME) + "/",)
pp = m.WS / "PinProj"; pp.mkdir(parents=True, exist_ok=True)
def pin(line):
    (pp / "gradle.properties").write_text(f"org.gradle.daemon=true\n{line}\n")
pin(f"org.gradle.java.home={jvm}/jdk-17")
ok("java home pin: a JDK the box has: left as it is", m.java_home_arg(pp) == [])
said.clear(); pin("org.gradle.java.home=/nonexistent/jvm/java-17-openjdk-amd64")
ok("java home pin: a CLIENT's path, JDK 17 here: -D with it, said",
   m.java_home_arg(pp) == [f"-Dorg.gradle.java.home={jvm}/jdk-17"] and any("java home: the project pins" in s for s in said))
pin("org.gradle.java.home=/nonexistent/java-11-openjdk")
r = refusal(lambda: m.java_home_arg(pp))
ok("java home pin: no JDK of that major: refused, named, written down for the host's user",
   "has no JDK 11" in r and "/nonexistent/java-11-openjdk" in r and "jdk 11" in m.REQUESTS.read_text())
pin("org.gradle.java.home=/opt/some-ide/jbr")
ok("java home pin: a path that names no version: refused", "cannot tell its Java version" in refusal(lambda: m.java_home_arg(pp)))
pin("# org.gradle.java.home=/nonexistent/java-11-openjdk")
ok("java home pin: a commented-out line pins nothing", m.java_home_arg(pp) == [])
# without the sandbox, a command that prints nothing still ends at its deadline
keep_sb = m.CONF["LNA_SANDBOX"]; m.CONF["LNA_SANDBOX"] = "0"
t0 = time.time(); rc = m.box_run(["sh", "-c", "sleep 30"], str(m.HOME), dict(os.environ), 1)
ok("box_run without the sandbox: a silent command is stopped at its deadline (124)", rc == 124 and time.time() - t0 < 10)
m.CONF["LNA_SANDBOX"] = keep_sb
# sdk list: a long answer is cut at whole lines; installed first, the newest available kept, the cut said
big = ("Installed packages:\n" + "".join(f"  platforms/android-{i}   1   P\n" for i in range(10, 20))
       + "\nAvailable packages:\n" + "".join(f"  ndk/{i}.0.0   1   NDK {'x' * 60}\n" for i in range(200)))
real_run = m.run
m.run = lambda argv, timeout=60, **kw: types.SimpleNamespace(stdout=big, stderr="", returncode=0)
txt = m.sdk_list("")
m.run = real_run
ok("sdk list: cut at whole lines, installed kept, the newest available kept, the cut said",
   len(txt) < 6500 and "platforms/android-10 " in txt and "ndk/199.0.0" in txt and "ndk/0.0.0" not in txt
   and "more lines not shown" in txt.splitlines()[-1])
# ZFS: the ARC above its minimum counts as available memory
arc = m.HOME / "arcstats"
arc.write_text("13 1 0x01 123 33456 1 2\nname type data\nhits 4 100\nc_min 4 1073741824\nsize 4 3221225472\n")
m.ARCSTATS = arc
ok("zfs: the ARC above c_min can be freed (2048 MB)", m.zfs_cache_mb() == 2048)
base = m.mem_avail_mb(); m.ARCSTATS = m.HOME / "none"
ok("memory available adds the freeable ZFS cache", abs(base - m.mem_avail_mb() - 2048) < 64)
ok("zfs: none without ZFS", m.zfs_cache_mb() == 0)
# workers for a build that names none: CPUs minus the load, 1..LNA_GRADLE_WORKERS (3 by default)
m.os.cpu_count = lambda: 8
for la, want in ((2.5, 3), (6.2, 1), (9.0, 1)):
    m.os.getloadavg = lambda la=la: (la, 0.0, 0.0)
    ok(f"workers: 8 CPUs, load {la} -> {want}", m.job_workers()[0] == want)
sys.exit(1 if bad else 0)
PY

# lna-boxd on its own (no sandbox needed): the caller closing its side stops a command that prints
# nothing, at once. Never send it {"exit":1} here: outside a box it must not kill(-1) (it only exits).
python3 -I -B - "$(dirname "$JOB")/lna-boxd" "$T" <<'PY' || fails=$((fails + 1))
import json, os, socket, struct, subprocess, sys, time
boxd, T = sys.argv[1], sys.argv[2]
sock = f"{T}/boxd.sock"
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name); bad += 0 if cond else 1
d = subprocess.Popen([sys.executable, "-I", boxd, sock, "3600"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
def frame(s):
    hdr = b""
    while len(hdr) < 5:
        c = s.recv(5 - len(hdr))
        if not c:
            return None, None
        hdr += c
    n, data = struct.unpack(">I", hdr[1:])[0], b""
    while len(data) < n:
        data += s.recv(n - len(data))
    return hdr[:1], data
def start(script):
    s = socket.socket(socket.AF_UNIX); s.settimeout(30); s.connect(sock)
    s.sendall((json.dumps({"argv": ["sh", "-c", script], "cwd": T, "env": {"PATH": "/usr/bin:/bin"}}) + "\n").encode())
    return s, frame(s)
def alive(pid):
    try:
        with open(f"/proc/{pid}/stat") as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError:
        return False
def until_x(s):
    try:
        while True:
            k, data = frame(s)
            if k in (None, b"X"):
                return data
    except socket.timeout:
        return b"no exit frame in 30s"
try:
    for _ in range(50):
        if os.path.exists(sock):
            break
        time.sleep(0.1)
    s, first = start("echo hi; exit 3")
    ok("boxd: output, then the exit code", first == (b"O", b"hi\n") and until_x(s) == b"3")
    s.close()
    s, first = start(f"echo $$ > {T}/quiet.pid; echo started; exec sleep 3011")
    pid = int(open(f"{T}/quiet.pid").read())
    t0 = time.time(); s.shutdown(socket.SHUT_WR); x = until_x(s); dt = time.time() - t0
    ok(f"boxd: half-close stops a quiet command at once ({dt:.1f}s, exit {x})", dt < 5 and not alive(pid) and x == b"-15")
    s.close()
    s, first = start(f"echo $$ > {T}/gone.pid; echo started; exec sleep 3012")
    pid = int(open(f"{T}/gone.pid").read())
    s.close()
    for _ in range(50):
        if not alive(pid):
            break
        time.sleep(0.1)
    ok("boxd: a caller that went away stops the command", not alive(pid))
    s, first = start(f"echo $$ > {T}/stubborn.pid; trap '' TERM; echo started; while :; do sleep 1; done")
    pid = int(open(f"{T}/stubborn.pid").read())
    t0 = time.time(); s.shutdown(socket.SHUT_WR); x = until_x(s); dt = time.time() - t0
    ok(f"boxd: a command that ignores TERM is killed after ~10s ({dt:.1f}s, exit {x})",
       9 <= dt < 15 and not alive(pid) and x == b"-9")
    s.close()
finally:
    d.kill()
    for name in ("quiet", "gone", "stubborn"):   # each command leads its own process group
        try:
            os.killpg(int(open(f"{T}/{name}.pid").read()), 9)
        except (OSError, ValueError):
            pass
sys.exit(1 if bad else 0)
PY

# A real box (bubblewrap), where this machine can run one: cancel stops a quiet build before the gradle
# lock is free, and box stop answers only once the box has exited.
if command -v bwrap >/dev/null && bwrap --ro-bind / / --unshare-pid true 2>/dev/null; then
  cp "$T/lna.conf.base" "$T/local.conf"; printf 'LNA_QUEUE_MIN=0\n' >> "$T/local.conf"
  mkdir -p "$T/home/lna/ws/lnatest/BoxProj"
  printf '#!/bin/sh\necho GO\nexec sleep 3013\n' > "$T/home/lna/ws/lnatest/BoxProj/gradlew"
  J gradle BoxProj :app:assembleDebug > "$T/box-job.out" & BJ=$!
  for _ in $(seq 1 300); do grep -q '^GO' "$T/box-job.out" && break; sleep 0.2; done
  id="$(grep -oE '^ACK [0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+' "$T/box-job.out" | cut -d' ' -f2)"
  if [[ -n "$id" ]] && grep -q '^GO' "$T/box-job.out"; then
    t0=$(date +%s); J cancel "$id" >/dev/null; order=""
    for _ in $(seq 1 300); do
      if [[ ! -e "$T/home/lna/locks/gradle.owner" ]]; then
        if pgrep -f "sleep 3013" >/dev/null; then order="lock free while the command ran"; else order=ok; fi
        break
      fi
      sleep 0.1
    done
    wait "$BJ"; rc=$?; dt=$(( $(date +%s) - t0 ))
    if [[ "$order" == ok && $rc == 1 ]] && grep -q "^RESULT $id aborted exit=130" "$T/box-job.out" && (( dt < 15 ))
    then echo "PASS box: cancel stops a quiet command, then frees the lock (${dt}s)"
    else echo "FAIL box: cancel (order: ${order:-lock never freed}, exit $rc, ${dt}s)"; tail -5 "$T/box-job.out" | sed 's/^/     /'; fails=$((fails + 1)); fi
  else
    echo "FAIL box: the test build never started"; tail -5 "$T/box-job.out" | sed 's/^/     /'; fails=$((fails + 1)); kill "$BJ" 2>/dev/null
  fi
  printf 'LNA_GRADLE_MAX_MIN=0\n' >> "$T/local.conf"      # the time cap, reached at once
  out="$(J gradle BoxProj :app:assembleDebug)"; rc=$?
  if [[ $rc == 1 && "$out" == *" aborted exit=124 "* ]] && ! pgrep -f "sleep 3013" >/dev/null
  then echo "PASS box: the time cap stops the command before the job ends"
  else echo "FAIL box: time cap (exit $rc, command $(pgrep -f 'sleep 3013' >/dev/null && echo alive || echo gone))"; echo "$out" | tail -3 | sed 's/^/     /'; fails=$((fails + 1)); fi
  out="$(J box stop)"; st="$(J status)"
  if [[ "$out" == "box stopped"* && "$st" == *"your box: stopped"* ]] && ! pgrep -f "lna-boxd $T/" >/dev/null
  then echo "PASS box stop answers once the box has exited"
  else echo "FAIL box stop: '$out'; status: $(grep -o 'your box: [a-z]*' <<<"$st"); boxd $(pgrep -f "lna-boxd $T/" >/dev/null && echo alive || echo gone)"; fails=$((fails + 1)); fi
  # a JDK outside /usr and /opt (LNA_JAVA_HOME): the box mounts that folder read-only and Gradle gets it
  XJ="$T/xjdk/jdk-17"; mkdir -p "$XJ/bin"; printf 'JAVA_VERSION="17.0.9"\n' > "$XJ/release"; : > "$XJ/bin/javac"
  printf '#!/bin/sh\necho "openjdk version \\"17.0.9-lnatest\\""\n' > "$XJ/bin/java"; chmod +x "$XJ/bin/java"
  cp "$T/lna.conf.base" "$T/local.conf"; printf 'LNA_QUEUE_MIN=0\nLNA_JAVA_HOME=%s\n' "$XJ" >> "$T/local.conf"
  mkdir -p "$T/home/lna/ws/lnatest/JdkProj"
  printf '#!/bin/sh\necho "JH=$JAVA_HOME"; "$JAVA_HOME/bin/java" -version; java -version; touch "$JAVA_HOME/w" 2>/dev/null && echo WRITABLE; echo BUILD SUCCESSFUL\n' \
    > "$T/home/lna/ws/lnatest/JdkProj/gradlew"
  out="$(J gradle JdkProj :a:b)"; rc=$?
  if [[ $rc == 0 && "$out" == *"JH=$XJ"* && "$(grep -c 'version "17.0.9-lnatest"' <<<"$out")" == 2 && "$out" != *WRITABLE* ]]
  then echo "PASS box: a JDK outside /usr and /opt is mounted read-only; JAVA_HOME and java are that JDK"
  else echo "FAIL box: LNA_JAVA_HOME (exit $rc)"; echo "$out" | tail -6 | sed 's/^/     /'; fails=$((fails + 1)); fi
  st="$(J status)"
  if [[ "$st" == *"java: openjdk version \"17.0.9-lnatest\"  (Gradle's launcher in the box: $XJ, mounted read-only)"* ]]
  then echo "PASS status: the java line names LNA_JAVA_HOME's JDK"; else echo "FAIL status java line: $(grep '^java:' <<<"$st")"; fails=$((fails + 1)); fi
  J box stop >/dev/null
  mkdir -p "$T/home/bin"; cp "$XJ/bin/java" "$T/home/bin/java"       # the test's own home, made to look like a JDK
  printf 'LNA_JAVA_HOME=%s\n' "$T/home" >> "$T/local.conf"
  out="$(J gradle JdkProj :a:b)"; rc=$?; rm -f "$T/home/bin/java"
  if [[ $rc == 2 && "$out" == *"a CLIENT's box must not see"* && "$out" != *BUILD* ]]
  then echo "PASS box: LNA_JAVA_HOME at the home folder is refused, no box started"
  else echo "FAIL box: LNA_JAVA_HOME at the home folder (exit $rc)"; echo "$out" | tail -3 | sed 's/^/     /'; fails=$((fails + 1)); fi
  J box stop >/dev/null
  # two builds of one CLIENT at once (two slots), its box stopped: one box starts, both builds pass
  cp "$T/lna.conf.base" "$T/local.conf"; printf 'LNA_MAX_GRADLE=2\nLNA_GRADLE_MIN_MB=1\nLNA_QUEUE_MIN=1\n' >> "$T/local.conf"
  for p in BoxA BoxB; do
    mkdir -p "$T/home/lna/ws/lnatest/$p"
    printf '#!/bin/sh\necho GO\nsleep 2\necho BUILD SUCCESSFUL\n' > "$T/home/lna/ws/lnatest/$p/gradlew"
  done
  J gradle BoxA :a:b > "$T/boxa.out" & A=$!; J gradle BoxB :a:b > "$T/boxb.out" & B=$!
  sleep 1; nbox="$(pgrep -fc "^/usr/bin/python3 -I .*lna-boxd $T/")"     # bwrap's own two processes not counted
  wait "$A"; ra=$?; wait "$B"; rb=$?
  if [[ $ra == 0 && $rb == 0 && "$nbox" == 1 ]]; then echo "PASS box: two builds of one CLIENT at once share one box, both pass"
  else echo "FAIL box: two builds at once (exit $ra/$rb, boxes $nbox)"; tail -n 3 "$T/boxa.out" "$T/boxb.out" | sed 's/^/     /'; fails=$((fails + 1)); fi
  J box stop >/dev/null
  cp "$T/lna.conf.base" "$T/local.conf"
else
  echo "SKIP box: cancel and box stop in a real box (no working bwrap here)"
fi

# ---- a network of their own (LNA_NETWORK=own, S-1 and S-3): the real lna-netd, bwrap and lna-emud around the fakes
if bwrap --bind / / --dev-bind /dev /dev --tmpfs /dev/bus --proc /proc --unshare-user --unshare-pid --unshare-net \
     --cap-add CAP_NET_BIND_SERVICE true 2>/dev/null; then
  cp "$T/lna.conf.base" "$T/local.conf"; printf 'LNA_NETWORK=own\nLNA_QUEUE_MIN=0\n' >> "$T/local.conf"
  # a listener on this host's loopback: nothing in a box or AVD of its own network may reach it
  python3 -I -c 'import socket,sys,time; s=socket.socket(); s.bind(("127.0.0.1",0)); s.listen(); open(sys.argv[1],"w").write(str(s.getsockname()[1])); time.sleep(900)' \
    "$T/sdk/emulator/host.port" & HLP=$!
  for _ in $(seq 50); do [[ -s "$T/sdk/emulator/host.port" ]] && break; sleep 0.1; done; HP="$(cat "$T/sdk/emulator/host.port")"
  : > "$T/sdk/emulator/emulator.calls"; : > "$T/sdk/platform-tools/adb.calls"
  RD="$T/home/lna/emus/localavd.d"
  out="$(J avd start localavd)"; rc=$?
  st="$(cat "$T/home/lna/emus/localavd.json" 2>/dev/null)"
  if [[ $rc == 0 && "$out" == *"In a network of its own"* && "$out" == *"booted as emulator-"* && "$st" == *"\"adb\": \"$RD/adb.sock\""* \
        && -e "$RD/ready" && "$(stat -c %a "$RD")" == 500 ]]
  then echo "PASS own network: avd start runs the AVD in a namespace of its own (lna-emud ready, its folder read-only)"
  else echo "FAIL own network: avd start (exit $rc): $(tail -3 <<<"$out")"; fails=$((fails + 1)); fi
  if grep -q -- "-avd localavd .* -http-proxy http://127.0.0.1:3128 -dns-server 127.0.0.53" "$T/sdk/emulator/emulator.calls" \
     && grep -q "^HOSTREACH no" "$T/sdk/emulator/emulator.calls" && grep -q -- "-L localfilesystem:$RD/adb.sock -s emulator-" "$T/sdk/platform-tools/adb.calls" \
     && ! grep -q start-server "$T/sdk/platform-tools/adb.calls"
  then echo "PASS own network: the emulator gets the filter's proxy and DNS, cannot reach this host, and lna's adb calls use its own server"
  else echo "FAIL own network: emulator or adb calls"; grep -E 'localavd|HOSTREACH' "$T/sdk/emulator/emulator.calls" | sed 's/^/     /'
       grep -E 'start-server|-L' "$T/sdk/platform-tools/adb.calls" | head -3 | sed 's/^/     /'; fails=$((fails + 1)); fi
  check "own network: status shows it, and the AVD's network" 0 "network=own" status
  check "own network: status names the setting"  0 "network: own (LNA_NETWORK): each box and AVD started from now on" status
  out="$(J device localavd finger 1)"; rc=$?
  if [[ $rc == 0 ]] && grep -q "^CONSOLE finger touch 1" "$T/sdk/emulator/emulator.calls" && grep -q "^CONSOLE finger remove" "$T/sdk/emulator/emulator.calls"
  then echo "PASS own network: finger goes to the console inside the namespace (lna-emud's control socket)"
  else echo "FAIL own network: finger (exit $rc): $out"; fails=$((fails + 1)); fi
  chmod 0700 "$RD"
  check "own network: no adb call while the AVD's own server is not ready" 2 "its own adb server is not ready" device localavd screenshot
  chmod 0500 "$RD"
  # test: the box (a network of its own) reaches this AVD's own adb server through the job's bridge, nothing of this host
  mkdir -p "$T/home/lna/ws/lnatest/NetProj"
  cat > "$T/home/lna/ws/lnatest/NetProj/gradlew" <<'EOF'
#!/bin/sh
echo "PROXYENV $https_proxy"
grep -q '^systemProp.https.proxyHost=127.0.0.1' "$GRADLE_USER_HOME/gradle.properties" && echo "PROPS ok"
python3 -I - "$HOSTPORT" <<'PY'
import socket, sys
try:
    s = socket.create_connection(("127.0.0.1", 5037), timeout=3); s.sendall(b"000chost:version"); print("ADB", s.recv(4).decode() or "closed")
except OSError as e:
    print("ADB", "no", type(e).__name__)
print("HOST", "yes" if socket.socket().connect_ex(("127.0.0.1", int(sys.argv[1]))) == 0 else "no")
s = socket.create_connection(("127.0.0.1", 3128), timeout=5); s.sendall(b"CONNECT 127.0.0.1:5037 HTTP/1.1\r\n\r\n")
print("PROXY", s.recv(64).decode().split("\r\n")[0])
PY
echo BUILD SUCCESSFUL
EOF
  out="$(J test NetProj localavd "env=HOSTPORT=$HP")"; rc=$?
  if [[ $rc == 0 && "$out" == *"PROXYENV http://127.0.0.1:3128"* && "$out" == *"PROPS ok"* && "$out" == *"ADB OKAY"* \
        && "$out" == *"HOST no"* && "$out" == *"PROXY HTTP/1.1 403 Forbidden"* && "$out" == *"network of its own"* ]] \
     && [[ ! -e "$T/home/lna/box/lnatest/adb.sock" ]] && grep -q "REFUSED 127.0.0.1:5037" "$T/home/lna/logs/net-box-lnatest.log"
  then echo "PASS own network: a test's box reaches its AVD's own adb server through the job's bridge, not this host; the filter refuses this host"
  else echo "FAIL own network: test (exit $rc)"; grep -E 'PROXYENV|PROPS|ADB|HOST|PROXY|REFUSE|box for' <<<"$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
  out="$(J gradle NetProj :a:b "env=HOSTPORT=$HP")"
  [[ "$out" == *"ADB closed"* || "$out" == *"ADB no"* ]] && echo "PASS own network: a plain gradle job's box finds no adb server (no test, no bridge)" \
    || { echo "FAIL own network: adb in a plain gradle job: $(grep ADB <<<"$out")"; fails=$((fails + 1)); }
  check "own network: env= never sets the proxy" 2 "env HTTPS_PROXY not allowed" gradle NetProj :a:b env=HTTPS_PROXY=http://x:1
  # a box on this host's network that cannot restart (another build of this CLIENT runs in it): a test on an AVD
  # of its own network is refused, never run against this host's adb server
  printf 'LNA_MAX_GRADLE=2\nLNA_GRADLE_MIN_MB=1\n' >> "$T/local.conf"
  mkdir -p "$T/home/lna/ws/lnatest/SlowProj"; printf '#!/bin/sh\necho SLOWGO\nsleep 6\necho BUILD SUCCESSFUL\n' > "$T/home/lna/ws/lnatest/SlowProj/gradlew"
  J gradle SlowProj :a > "$T/slow.out" & SLOW=$!
  for _ in $(seq 100); do grep -q '^SLOWGO' "$T/slow.out" && break; sleep 0.1; done
  printf 'shared' > "$T/home/lna/boxnet/lnatest.mode"
  out="$(J test NetProj localavd "env=HOSTPORT=$HP")"; rc=$?
  wait "$SLOW"; printf 'own' > "$T/home/lna/boxnet/lnatest.mode"
  if [[ $rc == 2 && "$out" == *"it changes when it next starts"* && "$out" == *"your box runs on this host's network and the AVD as emulator-"*"on a network of its own: a test cannot cross them"* ]]
  then echo "PASS own network: a box that cannot restart keeps its network, and a test across the two is refused"
  else echo "FAIL own network: test across networks (exit $rc): $(grep -E 'REFUSE|box|ADB' <<<"$out" | tr '\n' '|')"; fails=$((fails + 1)); fi
  # a box on this host's network (started before LNA_NETWORK=own) restarts at the next job, then has the proxy
  printf 'shared' > "$T/home/lna/boxnet/lnatest.mode"
  mkdir -p "$T/home/lna/ws/lnatest/EnvOnly"; printf '#!/bin/sh\necho "PROXYENV=${https_proxy:-none}"\n' > "$T/home/lna/ws/lnatest/EnvOnly/gradlew"
  out="$(J gradle EnvOnly :a)"
  if [[ "$out" == *"your box ran on this host's network"*"restarting it"* && "$out" == *"PROXYENV=http://127.0.0.1:3128"* \
        && "$(cat "$T/home/lna/boxnet/lnatest.mode")" == own && ! -e "$T/home/lna/box/lnatest/net.mode" ]]
  then echo "PASS own network: a box on this host's network restarts at the next job, which gets the proxy"
  else echo "FAIL own network: box restart for the network: $(grep -E 'box|PROXYENV' <<<"$out" | tr '\n' '|')"; fails=$((fails + 1)); fi
  printf 'LNA_NETWORK=shared\n' >> "$T/local.conf"
  check "own network: an AVD in a network of its own while LNA_NETWORK=shared: test refused, the fix named" 2 \
    "avd localavd runs on a network of its own (started before LNA_NETWORK=shared took effect" test NetProj localavd
  printf 'LNA_NETWORK=own\n' >> "$T/local.conf"
  out="$(J avd stop localavd)"; rc=$?; sleep 1
  if [[ $rc == 0 ]] && grep -q "^CONSOLE kill" "$T/sdk/emulator/emulator.calls" && [[ ! -e "$RD" ]] \
     && ! pgrep -f "$T/home/lna/emus/localavd.d" >/dev/null && grep -q "network down" "$T/home/lna/logs/net-avd-localavd.log"
  then echo "PASS own network: avd stop sends kill on the console inside; the namespace, its adb server and lna-netd are gone"
  else echo "FAIL own network: avd stop (exit $rc): $out; left: $(pgrep -af "$T/home/lna/emus/localavd.d" | head -2)"; fails=$((fails + 1)); fi
  # lna-job writes the box's gradle.properties from outside, as this host's user: a link the box put at the file
  # or at its folder is replaced, never followed
  J box stop >/dev/null
  G="$T/home/lna/box/lnatest/home/.gradle"; echo keep > "$T/sentinel"; mkdir -p "$T/outside"; echo keep > "$T/outside/gradle.properties"
  rm -f "$G/gradle.properties"; ln -s "$T/sentinel" "$G/gradle.properties"
  J gradle EnvOnly :a >/dev/null; J box stop >/dev/null
  if [[ "$(cat "$T/sentinel")" == keep && -f "$G/gradle.properties" && ! -L "$G/gradle.properties" ]] && grep -q '^org.gradle.daemon=true' "$G/gradle.properties"
  then echo "PASS box: a link at gradle.properties is replaced, its target untouched"
  else echo "FAIL box: gradle.properties link (sentinel: $(head -1 "$T/sentinel"))"; fails=$((fails + 1)); fi
  rm -rf "$G"; ln -s "$T/outside" "$G"
  J gradle EnvOnly :a >/dev/null; J box stop >/dev/null
  if [[ "$(cat "$T/outside/gradle.properties")" == keep && -d "$G" && ! -L "$G" && -f "$G/gradle.properties" ]]
  then echo "PASS box: a link at the box's .gradle folder is replaced by a folder, the folder it named untouched"
  else echo "FAIL box: .gradle link (outside: $(head -1 "$T/outside/gradle.properties"))"; fails=$((fails + 1)); fi
  kill "$HLP" 2>/dev/null
  cp "$T/lna.conf.base" "$T/local.conf"
else
  echo "SKIP own network: no bwrap with a user namespace here"
fi

# lna-ssh-gate with a real rsync and rrsync: a project push that ends well is dated, since the folder
# keeps the CLIENT's own times; downloads and uploads to _in/ are not.
if command -v rsync >/dev/null && [[ -x /usr/bin/rrsync ]]; then
  port="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
  python3 -I -c 'import sys, http.server as h
class P(h.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"PONG")
    def log_message(self, *a): pass
h.HTTPServer(("127.0.0.1", int(sys.argv[1])), P).serve_forever()' "$port" & PINGPID=$!
  cat > "$T/gate-ssh" <<EOF
#!/usr/bin/env bash
# stands in for ssh + sshd: the remote command reaches the gate as SSH_ORIGINAL_COMMAND
while [[ \$# -gt 0 && "\$1" != rsync ]]; do shift; done
SSH_ORIGINAL_COMMAND="\$*" SSH_CLIENT="10.0.0.9 5000 22" exec python3 -I "$(dirname "$JOB")/lna-ssh-gate" lnatest
EOF
  chmod +x "$T/gate-ssh"
  mkdir -p "$T/src/GateProj" "$T/down"; echo x > "$T/src/GateProj/gradlew"; touch -d 2020-01-01 "$T/src/GateProj"
  sleep 0.5
  G() { HOME="$T/home" LNA_HOME="$T/home/lna" LNA_CONF="$T/local.conf" LNA_PORT="$port" rsync -a -e "$T/gate-ssh" "$@" 2>&1; }
  out="$(G --delete "$T/src/GateProj/" x:GateProj/)"; rc=$?
  if [[ $rc == 0 && -f "$T/home/lna/ws/lnatest/GateProj/gradlew" && -f "$T/home/lna/pushed/lnatest/GateProj" ]]
  then echo "PASS gate: a project push goes through rrsync and is dated"
  else echo "FAIL gate: project push (exit $rc): $out"; fails=$((fails + 1)); fi
  check "projects: the push time, not the CLIENT's folder date" 0 "GateProj  (pushed $(date +%Y-%m-%d)" projects
  check "projects: a project pushed before dating says so"     0 "GProj  (push time unknown" projects
  G "$T/src/GateProj/gradlew" x:_in/ >/dev/null; G x:GateProj/gradlew "$T/down/" >/dev/null
  if [[ -f "$T/down/gradlew" && "$(ls "$T/home/lna/pushed/lnatest")" == GateProj ]]
  then echo "PASS gate: a download and an upload to _in/ are not dated"
  else echo "FAIL gate: stamps after download/_in: $(ls "$T/home/lna/pushed/lnatest")"; fails=$((fails + 1)); fi
else
  echo "SKIP gate: real rsync push (no rsync or /usr/bin/rrsync here)"
fi

# L-12: a stopped server gives DOWN (exit 3) saying how it ended; the server logs why it stops
dport="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
GD() { SSH_ORIGINAL_COMMAND="$1" SSH_CLIENT="10.0.0.9 5000 22" HOME="$T/home" LNA_HOME="$T/dhome" \
       LNA_CONF="$T/none.conf" LNA_PORT="$dport" python3 -I "$(dirname "$JOB")/lna-ssh-gate" lnatest 2>&1; }
mkdir -p "$T/dhome/logs"; rm -f "$T/dhome/server.pid"
out="$(GD ping)"; rc=$?
if [[ $rc == 3 && "$out" == "DOWN lna-server is not running on this host: it was stopped"* ]]
then echo "PASS gate: a stopped server gives DOWN, exit 3"; else echo "FAIL gate down (exit $rc): $out"; fails=$((fails + 1)); fi
sh -c 'exit 0' & dead=$!; wait "$dead"; echo "$dead" > "$T/dhome/server.pid"
out="$(GD "rsync --server -logDtpre.iLsfxCIvu . P/")"; rc=$?
if [[ $rc == 3 && "$out" == *"ended without lna-server.sh stop"* ]]
then echo "PASS gate: a server that ended without stop is named so (rsync too)"; else echo "FAIL gate down, pid left (exit $rc): $out"; fails=$((fails + 1)); fi
rm -f "$T/dhome/server.pid"
LNA_HOME="$T/dhome" LNA_PORT="$dport" python3 -I "$(dirname "$JOB")/lna-server.py" >/dev/null 2>&1 & SRV=$!
for _ in $(seq 50); do GD ping 2>/dev/null | grep -q PONG && break; sleep 0.1; done
python3 -I -c 'import http.client, sys; c = http.client.HTTPConnection("127.0.0.1", int(sys.argv[1]), timeout=5)
c.request("POST", "/job", "{}", {"Authorization": "Bearer wrong"}); c.getresponse().read()' "$dport" 2>/dev/null
kill -HUP "$SRV"; sleep 0.3; kill -TERM "$SRV"; wait "$SRV"
if grep -q "SIGHUP received: ignored" "$T/dhome/logs/server.log" && grep -q "stopping on SIGTERM" "$T/dhome/logs/server.log" \
   && tail -n 1 "$T/dhome/logs/server.log" | grep -q "stopped$"
then echo "PASS server: logs SIGHUP (ignored) and why it stops"; else echo "FAIL server stop log: $(tail -n 4 "$T/dhome/logs/server.log")"; fails=$((fails + 1)); fi

# errors.log: every refusal, failure and crash, with the caller and the job's words, for fixing later
E="$T/home/lna/logs/errors.log"
if grep -q "lna-job REFUSE peer=lnatest .*job='avd wipe localavd': avd localavd may not be changed by avd wipe" "$E"
then echo "PASS errors.log: a refusal, with the CLIENT and the job"; else echo "FAIL errors.log: no refusal entry"; fails=$((fails + 1)); fi
if grep -A40 "lna-job FAIL peer=lnatest .*job='gradle TProj :app:assembleDebug': exit 1; job log" "$E" | grep -q "^    RESULT .* fail exit=1"
then echo "PASS errors.log: a failed job, with its job log and its last lines"; else echo "FAIL errors.log: no FAIL entry for TProj"; fails=$((fails + 1)); fi
printf 'LNA_MAX_EMUS=not-a-number\n' > "$T/crash.conf"
out="$(HOME="$T/home" LNA_HOME="$T/home/lna" LNA_CONF="$T/crash.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LNA_PEER=lnatest python3 -I "$JOB" status 2>&1)"; rc=$?
if [[ $rc == 1 && "$out" == *"ERROR lna-job failed: ValueError("*"the traceback is logged in"* ]] \
   && grep -A60 "lna-job ERROR peer=lnatest .*job='status': lna-job failed: ValueError" "$E" | grep -q "^    Traceback (most recent call last):"
then echo "PASS errors.log: a crash is reported in one line and logged with its traceback"
else echo "FAIL errors.log: crash (exit $rc): $(echo "$out" | tail -2)"; fails=$((fails + 1)); fi
if ! grep -vqE '^([0-9]{4}-[0-9]{2}-[0-9]{2} |    )' "$E"; then echo "PASS errors.log: every line is an entry or indented under one"
else echo "FAIL errors.log: a stray line: $(grep -vE '^([0-9]{4}-[0-9]{2}-[0-9]{2} |    )' "$E" | head -2)"; fails=$((fails + 1)); fi
check "status: the errors of the last day, by kind" 0 "errors logged on $(hostname) in the last 24 h ($T/home/lna/logs/errors.log): ERROR 1, FAIL" status
if grep -q "lna-ssh-gate DOWN peer='lnatest' ssh:10.0.0.9 request='ping': DOWN lna-server is not running" "$T/dhome/logs/errors.log" \
   && grep -q "lna-server DENY: bad or missing token" "$T/dhome/logs/errors.log"
then echo "PASS errors.log: the gate's DOWN and the server's DENY"
else echo "FAIL errors.log (gate/server): $(cat "$T/dhome/logs/errors.log" 2>&1 | tail -3)"; fails=$((fails + 1)); fi
mkdir -p "$T/biglog/logs"; head -c 6000000 /dev/zero | tr '\0' 'x' > "$T/biglog/logs/errors.log"
HOME="$T/home" LNA_HOME="$T/biglog" LNA_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LNA_PEER=lnatest python3 -I "$JOB" avd wipe nosuchavd >/dev/null 2>&1
if [[ "$(stat -c %s "$T/biglog/logs/errors.log.1")" -ge 6000000 && "$(cat "$T/biglog/logs/errors.log")" == *"REFUSE peer=lnatest"*"nosuchavd"* ]]
then echo "PASS errors.log: moved to errors.log.1 past 5 MB"; else echo "FAIL errors.log rotation"; fails=$((fails + 1)); fi

# avd start names why the emulator exited (BACKLOG L-13): an AVD made in Android Studio whose skin folder is gone
mkdir -p "$T/avdhome/skinavd.avd" "$T/sdk/skins/pixel_2_xl"
printf 'path=%s\n' "$T/avdhome/skinavd.avd" > "$T/avdhome/skinavd.ini"
printf 'image.sysdir.1=system-images/android-36/google_apis/x86_64/\nskin.name=pixel_2_xl\nskin.path=%s\n' "$T/gone/skins/pixel_2_xl" \
  > "$T/avdhome/skinavd.avd/config.ini"
echo "an earlier start: ERROR        | not this one" > "$T/home/lna/logs/emu-skinavd.log"
seq 5554 2 5584 > "$T/sdk/platform-tools/adb.absent"
out="$(J avd start skinavd)"; rc=$?; rm -f "$T/sdk/platform-tools/adb.absent"
if [[ $rc == 2 && "$out" == *"avd skinavd did not start: the emulator exited (code 1): unknown skin name 'pixel_2_xl'. Its config.ini names the skin pixel_2_xl at $T/gone/skins/pixel_2_xl, which is not on $(hostname) ($T/sdk/skins/pixel_2_xl is: set skin.path to it in that config.ini). Only $(hostname)'s user can fix that AVD"*"Meanwhile use another AVD from avd list; log: "* \
      && "$out" != *"not this one"* && ! -e "$T/home/lna/emus/skinavd.json" ]]
then echo "PASS avd start: an emulator that exits names its cause (a skin folder that is gone) and who fixes it"
else echo "FAIL avd start: emulator exit cause (exit $rc): $out"; fails=$((fails + 1)); fi
rm -rf "$T/avdhome/skinavd.avd" "$T/avdhome/skinavd.ini"

# SETTINGS.md names every key lna reads from lna.local.conf: lna-job's, lna-server.sh's, the gate's, the client's, the installers'
R="$(dirname "$(dirname "$JOB")")"
keys="$( { grep -oE '"(LNA|ANDROID)_[A-Z_]+": ' "$R/server/lna_job/settings.py" | tr -d '": '
           grep -oE '\^\([A-Z_|]+\)\$' "$R/server/lna-server.sh" | tr -d '^()$' | tr '|' '\n'
           grep -oE 'conf\("LNA_[A-Z_]+' "$R/server/lna-ssh-gate" | cut -d'"' -f2
           grep -oE 'conf_get LNA_[A-Z_]+' "$R/client/lna-client.sh" | cut -d' ' -f2
           grep -oE 'conf\.get\("(LNA|ANDROID)_[A-Z_]+' "$R/lib/lna_setup.py" | cut -d'"' -f2; } | sort -u)"
missing="$(for k in $keys; do grep -q "\`$k\`" "$R/SETTINGS.md" || echo "$k"; done)"
if [[ $(wc -w <<<"$keys") -ge 35 && -z "$missing" ]]; then echo "PASS SETTINGS.md: all $(wc -w <<<"$keys") keys lna reads are there"
else echo "FAIL SETTINGS.md: $(wc -w <<<"$keys") keys found; missing: $(echo $missing)"; fails=$((fails + 1)); fi

# The CLIENT skill names everything a CLIENT can ask for: every job, job word, device action, shell command, logcat
# buffer, Gradle word, avd create setting, GPU mode, sdk install package and lna-client.sh command, read from the code
out="$(python3 -I "$R/server/tests/skill-coverage.py" "$R" 2>&1)"; rc=$?
if [[ $rc == 0 ]]; then echo "PASS skill: $(tail -1 <<<"$out"), each named in the CLIENT skill"
else echo "FAIL skill: the CLIENT skill lacks what the code takes (exit $rc):"; echo "$out"; fails=$((fails + 1)); fi

echo "### $fails failed"
exit $((fails > 0))
