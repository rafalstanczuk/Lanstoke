#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# Tests of server/install.sh and client/install.sh (lib/lsk_setup.py) in a throwaway copy of the
# repo, with a fake HOME and stub sudo, systemctl, sshd, ssh, ssh-keyscan, ip, hostname and java on
# PATH. Answers are typed into a pseudo-terminal (lib/tests/ptyrun.py), as a person would; one
# check runs with no terminal at all. No sudo runs, no package is installed, the real ~/.ssh is never read or written, no host on the network is contacted (the
# only scan probes 127.0.0.x). Prints PASS/FAIL per check.
#   bash lib/tests/install-test.sh
set -u
SRC="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"
trap 'kill "$PONG" 2>/dev/null; rm -rf "$T"' EXIT
PONG=""
PTY="$SRC/lib/tests/ptyrun.py"
R="$T/repo"; B="$T/bin"; S="$T/state"
mkdir -p "$R/lib" "$R/server/tools" "$R/client/skills" "$R/keys/peers" "$R/keys/servers" "$B" "$S"
cp "$SRC/lib/lsk_setup.py" "$R/lib/"
cp "$SRC/server/install.sh" "$SRC/server/lsk-ssh-gate" "$R/server/"
cp "$SRC/server/tools/hold" "$R/server/tools/"
cp "$SRC/client/install.sh" "$SRC/client/lsk-client.sh" "$R/client/"
cp "$SRC/PROTOCOL" "$R/"
cp -r "$SRC/client/skills/lsk-android-remote" "$R/client/skills/"
# the lsk-job stub; while install.sh setup makes an order (LSK_ASKED_BY set), a CLIENT asks for another one
printf '#!/usr/bin/env bash\necho "LSK_PEER=$LSK_PEER $*" >> "%s/lsk-job.log"\n[[ -n "${LSK_ASKED_BY:-}" ]] && echo "avd create late1 system-images/android-34/google_apis/x86_64  # a CLIENT'"'"'s test AVD; asked by late (late) 2026-12-11 23:59" >> "$HOME/lsk/setup-requests.txt"\nexit 0\n' "$S" > "$R/server/lsk-job"
printf '#!/usr/bin/env bash\necho "$*" >> "%s/lsk-server.log"\n' "$S" > "$R/server/lsk-server.sh"
chmod +x "$R/server/lsk-job" "$R/server/lsk-server.sh"

# public-key lines with random key data; no private key is made for the SERVER tests
mkkey() { python3 -I -c 'import base64,os,sys; t=b"ssh-ed25519"
print("ssh-ed25519", base64.b64encode(len(t).to_bytes(4,"big")+t+(32).to_bytes(4,"big")+os.urandom(32)).decode(), *sys.argv[1:])' "$@"; }
blob() { awk '{print $2}' <<<"$1"; }
FOREIGN="$(mkkey someone@elsewhere)"; K1="$(mkkey)"; K2="$(mkkey)"; K3="$(mkkey)"; K4="$(mkkey)"; K5="$(mkkey)"
HOSTKEY="$(mkkey root@srv)"; OTHERHOST="$(mkkey root@impostor)"

# ---- stubs
cat > "$B/sudo" <<EOF
#!/usr/bin/env bash
echo "sudo \$*" >> "$S/sudo.log"
case "\$1 \${2:-}" in
  "tee "*) cat > /dev/null; touch "$S/hardened";;
  "apt-get install"|"dnf install"|"zypper --non-interactive"|"pacman -S")
     [[ -e "$S/install-ok" ]] && printf '#!/bin/sh\n' > "$B/lsk-fake-tool" && chmod +x "$B/lsk-fake-tool";;
esac
exit 0
EOF
cat > "$B/systemctl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "is-active ssh"|"is-active avahi-daemon") echo active;;
  "list-unit-files ssh.service") echo "ssh.service enabled enabled";;
  *) echo inactive; exit 3;;
esac
EOF
cat > "$B/ssh" <<EOF
#!/usr/bin/env bash
if [[ "\$*" == *PubkeyAuthentication=no* ]]; then     # the SERVER's password-login probe
  if [[ -e "$S/hardened" ]]; then echo "u@127.0.0.1: Permission denied (publickey)." >&2
  else echo "u@127.0.0.1: Permission denied (publickey,password)." >&2; fi
  exit 255
fi
[[ -e "$S/accepted" ]] || { echo "acct@127.0.0.1: Permission denied (publickey)." >&2; exit 255; }
[[ -e "$S/downlive" ]] && { echo "DOWN lsk-server is running but did not answer: connection refused (ECONNREFUSED) (its process 4242). Jobs already running go on. Why: ~/lsk/logs/errors.log on the SERVER; if it stays so, ask the SERVER's user to restart it (SERVER: server/lsk-server.sh restart)"; exit 3; }
[[ -e "$S/down" ]] && { echo "DOWN lsk-server is not running on this host: it was stopped (lsk-server.sh stop) or never started. Ask the SERVER's user to start it (SERVER: server/lsk-server.sh start)"; exit 3; }
case "\${@: -1}" in                                       # lsk-client.sh jobs
  ping)   echo "PONG srv\$(cat "$S/announce" 2>/dev/null)";;          # announce: its protocol (ROADMAP Step 2d)
  help)   printf '%s\n' "jobs: ..." "lsk-server commit \$(cat "$S/commit")\$(cat "$S/announce" 2>/dev/null)";;
  status) printf '%s\n' "lsk-server on srv" "local use (this host's own emulators, Gradle, Claude holders): checked with /h/hold";;
esac
EOF
cat > "$B/ssh-keyscan" <<EOF
#!/usr/bin/env bash
echo "\${@: -1} \$(cat "$S/hostkey")"
EOF
printf '#!/bin/sh\necho "2: eth0    inet $(cat "%s/ipaddr") brd x scope global eth0"\necho "3: virbr0    inet 192.168.122.1/24 brd x scope global virbr0"\n' "$S" > "$B/ip"
printf '#!/bin/sh\n[ "$1" = -I ] && echo 10.77.0.5 || echo srv\n' > "$B/hostname"
printf '#!/bin/sh\necho "openjdk version \\"17.0.9\\" 2023-10-17" >&2\n' > "$B/java"
printf '#!/bin/sh\nexit 0\n' > "$B/sshd"
chmod +x "$B"/*
echo "$HOSTKEY" | awk '{print $1, $2}' > "$S/hostkey"
echo "10.77.0.5/24" > "$S/ipaddr"

# fake SDK and AVD folder
mkdir -p "$T/sdk/platform-tools" "$T/sdk/emulator" "$T/avd/Pixel_Test.avd"
printf '#!/bin/sh\nexit 0\n' > "$T/sdk/platform-tools/adb"
printf '#!/bin/sh\n[ "$1" = -accel-check ] && { printf "accel:\\n0\\nKVM (version 12) is installed and usable.\\naccel\\n"; exit 0; }\n[ "$1" = -list-avds ] && for f in "$ANDROID_AVD_HOME"/*.ini; do basename "$f" .ini; done\n' > "$T/sdk/emulator/emulator"
: > "$T/kvm"; chmod 660 "$T/kvm"            # /dev/kvm, in this account's own group: usable
mkdir -p "$T/sdk/cmdline-tools/latest/bin"; printf 'Pkg.Revision=23.0\nPkg.Path=cmdline-tools;23.0\n' > "$T/sdk/cmdline-tools/latest/source.properties"
printf '#!/bin/sh\nexit 0\n' > "$T/sdk/cmdline-tools/latest/bin/android"; cp "$T/sdk/cmdline-tools/latest/bin/android" "$T/sdk/cmdline-tools/latest/bin/avdmanager"
chmod +x "$T/sdk/cmdline-tools/latest/bin/android" "$T/sdk/cmdline-tools/latest/bin/avdmanager"
chmod +x "$T/sdk/platform-tools/adb" "$T/sdk/emulator/emulator"
touch "$T/avd/Pixel_Test.ini"
# JDKs the installer looks for (JDK 17 and 21 are offered when missing)
mkjdk() { mkdir -p "$1/$2/bin"; : > "$1/$2/bin/javac"; printf 'JAVA_VERSION="%s.0.1"\n' "$2" > "$1/$2/release"
  printf '#!/bin/sh\necho "openjdk version \\"%s.0.1\\"" >&2\n' "$2" > "$1/$2/bin/java"; chmod +x "$1/$2/bin/java"; }
mkjdk "$T/jvm" 17; mkjdk "$T/jvm" 21; mkjdk "$T/jvm17" 17
echo "$HOSTKEY" > "$T/ssh_host_ed25519_key.pub"

[[ "$(PATH="$B:$PATH" command -v sudo)" == "$B/sudo" ]] || { echo "FAIL the sudo stub is not first on PATH"; exit 1; }

fails=0
pass() { echo "PASS $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); }
# run <home> <answers, one per line> <side> <args...>: output in $T/out, exit code in $rc
# run <home> <answers> <side> <args...>: answers typed at the terminal; stdin from $STDIN (default
# /dev/null); output in $T/out, the terminal's transcript in $T/tty, exit code in $rc
run() {
  local home="$1" answers="$2" side="$3"; shift 3
  printf '%s' "$answers" > "$T/answers"
  env -u ANDROID_HOME -u ANDROID_SDK_ROOT -u ANDROID_AVD_HOME -u LSK_HOME -u LSK_CONF -u SSH_CONNECTION -u JAVA_HOME -u CLAUDE_CONFIG_DIR \
      HOME="$home" PATH="$B:$PATH" LSK_SETUP_JAVA="$T/jvm/17/bin/java" LSK_SETUP_BOX_RO="/usr/ /opt/ $T/" \
      LSK_HOST_KEY="$T/ssh_host_ed25519_key.pub" \
      LSK_SETUP_JVM_DIR="$T/jvm" LSK_SETUP_KVM_DEV="$T/kvm" \
      ${EXTRA_ENV:-} python3 -I "$PTY" "$T/answers" "$T/tty" "${STDIN:-/dev/null}" "$T/out" -- \
      bash "$R/$side/install.sh" "$@"
  rc=$?
}
expect() {  # expect <name> <want exit> [grep pattern that must appear]...
  local name="$1" want="$2"; shift 2
  local ok=1 p
  [[ "$rc" == "$want" ]] || ok=0
  for p in "$@"; do grep -qE -- "$p" "$T/out" || { ok=0; echo "     missing: $p"; }; done
  if (( ok )); then pass "$name"; else bad "$name (exit $rc, want $want)"; sed 's/^/     /' "$T/out"; fi
}
has()    { if grep -qE -- "$2" "$3"; then pass "$1"; else bad "$1: no '$2' in $3"; fi; }
line()   { if grep -qxF -- "$2" "$3"; then pass "$1"; else bad "$1: no line '$2' in $3"; fi; }   # exact line
hasnt()  { if grep -qE -- "$2" "$3" 2>/dev/null; then bad "$1: '$2' in $3"; else pass "$1"; fi; }
same()   { if [[ "$(md5sum < "$2")" == "$3" ]]; then pass "$1"; else bad "$1: $2 changed"; fi; }
sum()    { md5sum < "$1"; }
unprefixed() { if grep -vqE '^(SERVER|CLIENT) ' "$T/out"; then bad "$1: a line without SERVER/CLIENT"; grep -vE '^(SERVER|CLIENT) ' "$T/out" | sed 's/^/     /'; else pass "$1"; fi; }

# ================================================================ SERVER
H="$T/srvhome"; AK="$H/.ssh/authorized_keys"
mkdir -p "$H/.ssh" "$H/lsk"
GATE="$R/server/lsk-ssh-gate"
{ echo "$FOREIGN"
  echo "command=\"/old/clone/server/lsk-ssh-gate oldpc\",restrict,from=\"10.77.0.0/24\" $K1 lsk:oldpc"
  echo "command=\"$GATE changed\",restrict,from=\"10.77.0.0/24\" $K4 lsk:changed"; } > "$AK"
echo "$K1 oldpc" > "$R/keys/peers/oldpc.pub"
echo "$K2 newpc" > "$R/keys/peers/newpc.pub"
echo "$K3 changed" > "$R/keys/peers/changed.pub"

# 1. a first install: SDK path pasted (a wrong one first), AVD folder, holders tool, CLIENT keys,
#    an older gate line, password login. --no-start: there is no server to start here.
run "$H" "$T/nope
$T/sdk
$T/avd

n
y
y
yes
" server install --no-start
expect "SERVER install: exit 0, every step reported" 0 "is not usable" "AVDs: Pixel_Test" "holders tool installed" \
  "CLIENT oldpc is onboarded" "CLIENT newpc accepted" "CLIENT changed: not accepted" "key lines updated: oldpc" \
  "password login is off" "keys/servers/srv.pub written" "Copy it into each CLIENT's clone \\(keys/servers/\\)" \
  "this SERVER is ready"
unprefixed "SERVER install: every line starts with SERVER"
has "SERVER: keys/servers/srv.pub holds its host key and account" "^ssh-ed25519 $(awk '{print $2}' "$T/ssh_host_ed25519_key.pub" | sed 's/[+/]/./g') ${USER:-.*}@srv$" "$R/keys/servers/srv.pub"
has "SERVER conf: SDK as pasted" "^ANDROID_HOME=$T/sdk$" "$R/lsk.local.conf"
has "SERVER conf: AVD folder" "^ANDROID_AVD_HOME=$T/avd$" "$R/lsk.local.conf"
has "SERVER install: questions were asked at the terminal" "SERVER \? +SERVER Android SDK: paste its folder" "$T/tty"
if [[ -x "$H/.claude/tools/holders/hold" && -e "$H/.claude/tools/holders/.installed-by-lsk" ]]; then pass "SERVER: holders tool installed and marked"; else bad "SERVER: holders tool"; fi
if grep -qxF -- "$FOREIGN" "$AK"; then pass "SERVER: a foreign authorized_keys line is kept byte for byte"; else bad "SERVER: foreign line changed"; fi
line "SERVER: new CLIENT line, gate of this clone, LAN only (no bridge, no loopback)" \
  "command=\"$GATE newpc\",restrict,from=\"10.77.0.0/24\" $K2 lsk:newpc" "$AK"
line "SERVER: older gate path updated" "command=\"$GATE oldpc\",restrict,from=\"10.77.0.0/24\" $K1 lsk:oldpc" "$AK"
line "SERVER: a refused new key leaves the old one" "command=\"$GATE changed\",restrict,from=\"10.77.0.0/24\" $K4 lsk:changed" "$AK"
if grep -qF -- "$(blob "$K3")" "$AK"; then bad "SERVER: the refused new key was added"; else pass "SERVER: the refused new key is not added"; fi
if ls "$H/.ssh"/authorized_keys.bak.* >/dev/null 2>&1; then pass "SERVER: authorized_keys backed up"; else bad "SERVER: no authorized_keys backup"; fi
[[ -d "$H/lsk/ws/newpc/_out" ]] && pass "SERVER: workspace of the new CLIENT" || bad "SERVER: no workspace for newpc"
has "SERVER: password login turned off through sudo" "sudo tee /etc/ssh/sshd_config.d/00-no-password.conf" "$S/sudo.log"
[[ "$(stat -c %a "$AK")" == 600 ]] && pass "SERVER: authorized_keys mode 600" || bad "SERVER: authorized_keys mode $(stat -c %a "$AK")"
# M-19: the live status page is named in one line, never started, never set to start by itself
line "SERVER install: the live status page named, off" "SERVER       Live status page: server/lsk-server.sh view (off until you run it)" "$T/out"
hasnt "SERVER install: no question about the live status page" "[Ll]ive (status page|view)" "$T/tty"
hasnt "SERVER install: lsk-server.sh view never run" "^view" "$S/lsk-server.log"
auto="$(find "$H/.config/systemd" "$H/.config/autostart" "$H/.local/share/systemd" -type f 2>/dev/null; ls "$H/lsk/view.json" 2>/dev/null)"
if [[ -z "$auto" ]] && ! pgrep -f "$R/lib/lsk-view.py" > /dev/null; then pass "SERVER install: no viewer runs, no autostart, no view state"
else bad "SERVER install: a viewer or its autostart: $auto $(pgrep -af "$R/lib/lsk-view.py")"; fi

# 2. check changes nothing and asks nothing
ak="$(sum "$AK")"; cf="$(sum "$R/lsk.local.conf")"; sl="$(sum "$S/sudo.log")"; nb="$(ls "$H/.ssh" | wc -l)"
run "$H" "" server check
expect "SERVER check: exit 0, reports the pending key" 0 "CLIENT changed: a new key" "server: not running"
hasnt "SERVER check: asks nothing" "SERVER \?" "$T/tty"
same "SERVER check: authorized_keys unchanged" "$AK" "$ak"
same "SERVER check: lsk.local.conf unchanged" "$R/lsk.local.conf" "$cf"
same "SERVER check: no sudo" "$S/sudo.log" "$sl"
[[ "$(ls "$H/.ssh" | wc -l)" == "$nb" ]] && pass "SERVER check: no new file in ~/.ssh" || bad "SERVER check: wrote to ~/.ssh"

# 3. install again: only the refused key is asked about; nothing is rewritten
run "$H" "n
" server install --no-start
expect "SERVER install again: exit 0" 0 "this SERVER is ready"
same "SERVER install again: authorized_keys unchanged" "$AK" "$ak"
[[ "$(ls "$H/.ssh" | wc -l)" == "$nb" ]] && pass "SERVER install again: no new backup" || bad "SERVER install again: rewrote authorized_keys"

# 3b. a running server: restarted when lsk.local.conf (or its code) is newer than it, else left alone
P="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
# the stand-in server runs from a file named lsk-server.py: the installer takes server.pid's process for the server only
# when its command line names that
mkdir -p "$T/fakesrv"; cat > "$T/fakesrv/lsk-server.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"PONG srv")
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
python3 -I "$T/fakesrv/lsk-server.py" "$P" & PONG=$!
sleep 0.5
echo "$PONG" > "$H/lsk/server.pid"; touch -d '1 hour ago' "$H/lsk/server.pid"
echo "lsk_port = $P" >> "$R/lsk.local.conf"      # keys in any case
: > "$S/lsk-server.log"
run "$H" "n
" server install
expect "SERVER install: settings newer than the running server: restarted" 0 "lsk.local.conf changed since it started" "server restarted" "server: running, answers"
has "SERVER: restart through lsk-server.sh" "^restart$" "$S/lsk-server.log"
hasnt "SERVER install with the server running: lsk-server.sh view never run" "^view" "$S/lsk-server.log"
touch "$H/lsk/server.pid"; : > "$S/lsk-server.log"
run "$H" "n
" server install
expect "SERVER install: nothing newer: left running" 0 "server: running, answers"
[[ ! -s "$S/lsk-server.log" ]] && pass "SERVER: no restart when nothing changed" || bad "SERVER: restarted for nothing: $(cat "$S/lsk-server.log")"
# server.pid naming a live process that is not lsk-server (its pid given to another since): not the server, never
# reported running, restarted or stopped (a server answering on the port all the same)
sleep 60 & NOTSRV=$!; echo "$NOTSRV" > "$H/lsk/server.pid"; touch -d '1 hour ago' "$H/lsk/server.pid"
run "$H" "" server check
expect "SERVER check: server.pid naming another live process: not running" 0 "server: not running"
: > "$S/lsk-server.log"
run "$H" "n
" server install
has "SERVER install: server.pid naming another process: start, not restart" "^start$" "$S/lsk-server.log"
kill -0 "$NOTSRV" 2>/dev/null && pass "SERVER: the process server.pid wrongly names is left alone" || bad "SERVER: signalled a process that is not lsk-server"
kill "$NOTSRV" 2>/dev/null; wait "$NOTSRV" 2>/dev/null
kill "$PONG"; rm -f "$H/lsk/server.pid"
sed -i '/^lsk_port = /d' "$R/lsk.local.conf"; ak="$(sum "$AK")"

# 3b2. a missing JDK: check says so with the install command and asks nothing; install offers it
EXTRA_ENV="LSK_SETUP_JVM_DIR=$T/jvm17" run "$H" "" server check
expect "SERVER check: a missing JDK 21 is a warning with its install command" 0 "no JDK 21 for Gradle toolchains \\(JDKs here: 17\\).*install with: sudo "
hasnt "SERVER check: the missing JDK asks nothing" "SERVER \\?" "$T/tty"
: > "$S/sudo.log"
EXTRA_ENV="LSK_SETUP_JVM_DIR=$T/jvm17" run "$H" "y
n
" server install --no-start
has "SERVER install: JDK 21 installed after a y" "^sudo .*(jdk-?21|21-openjdk|21-jdk)" "$S/sudo.log"
hasnt "SERVER install: JDK 17, present, not installed" "17" "$S/sudo.log"
ak="$(sum "$AK")"

# 3b3. sizing: check only reports it; install proposes it once, from the CPUs and memory, and saves it
run "$H" "" server check
expect "SERVER check: sizing proposed, not saved" 0 "sizing: install proposes LSK_GRADLE_WORKERS=[0-9]+ LSK_MAX_EMUS=[0-9]+ LSK_MAX_GRADLE=[12] LSK_CPUS_PER_AVD=[1-4] "
hasnt "SERVER check: sizing not saved" "^LSK_MAX_EMUS=" "$R/lsk.local.conf"
run "$H" "n
y
" server install --no-start
has "SERVER install: sizing asked" "SERVER \\? +sizing from this SERVER \\([0-9]+ CPUs" "$T/tty"
has "SERVER install: workers saved after a y" "^LSK_GRADLE_WORKERS=[0-9]+$" "$R/lsk.local.conf"
has "SERVER install: AVDs at once saved after a y" "^LSK_MAX_EMUS=[1-4]$" "$R/lsk.local.conf"
has "SERVER install: Gradle jobs at once saved after a y" "^LSK_MAX_GRADLE=[12]$" "$R/lsk.local.conf"
has "SERVER install: CPUs per AVD saved after a y (L-29)" "^LSK_CPUS_PER_AVD=[1-4]$" "$R/lsk.local.conf"
run "$H" "n
" server install --no-start
expect "SERVER install: sizing set, reported" 0 "sizing: LSK_GRADLE_WORKERS=[0-9]+ LSK_MAX_EMUS=[0-9]+ LSK_MAX_GRADLE=[12] LSK_CPUS_PER_AVD=[1-4] in lsk.local.conf"
hasnt "SERVER install: sizing set, not asked again" "sizing from this SERVER" "$T/tty"
sed -i '/^LSK_MAX_GRADLE=/d' "$R/lsk.local.conf"; sed -i 's/^LSK_MAX_EMUS=.*/lsk_max_emus=1/' "$R/lsk.local.conf"
run "$H" "n
y
" server install --no-start
has "SERVER install: only the missing setting is proposed" "sizing from this SERVER \\([^)]*\\): LSK_MAX_GRADLE=[12] \\(" "$T/tty"
has "SERVER install: a setting the owner changed is kept (its key in lower case counts)" "^lsk_max_emus=1$" "$R/lsk.local.conf"
# the writer: a key in any case is replaced where it stands, every line that sets it (the last one wins when read)
printf '# mine\nlsk_hold = off\nLSK_PORT=1\nLsk_Hold=/x\n' > "$T/cs.conf"
out="$(LSK_CONF="$T/cs.conf" python3 -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import lsk_setup as m
m.conf_set({"LSK_HOLD": "off"}); print(m.read_conf()["LSK_HOLD"])' "$R/lib" 2>&1)"
[[ "$out" == *off && "$(cat "$T/cs.conf")" == $'# mine\nLSK_HOLD=off\nLSK_PORT=1\nLSK_HOLD=off' ]] \
  && pass "conf: conf_set takes a key in any case, sets each line of it, adds none" || bad "conf_set: $out / $(tr '\n' '|' < "$T/cs.conf")"
# L-29: the CPUs counted per AVD, from the CPUs measured (LSK_SETUP_CPUS stands for them): 1 below 4, else a quarter,
# 2 to 4; AVDs at once no more than that rule admits (a first one, then one more only with a build's room beside them)
# nor the memory (64 GB here, then 10 GB); one AVD and a build beside it fit from 2 CPUs
out="$(python3 -I -B -c 'import os, sys; sys.path.insert(0, sys.argv[1]); import lsk_setup as m
for gb, cpus in ((64, (1, 2, 3, 4, 6, 8, 12, 16, 64)), (10, (16,))):
    m.mem_total_gb = lambda gb=gb: gb
    for n in cpus:
        os.environ["LSK_SETUP_CPUS"] = str(n); p, said = m.sizing_proposal(); per = p["LSK_CPUS_PER_AVD"]
        print(n, per, p["LSK_MAX_EMUS"], "avd+build" if 2 * per <= n else "-", said.split(",")[0])' "$R/lib" 2>&1)"
[[ "$out" == $'1 1 1 - 1 CPUs\n2 1 1 avd+build 2 CPUs\n3 1 2 avd+build 3 CPUs\n4 2 1 avd+build 4 CPUs\n6 2 2 avd+build 6 CPUs\n8 2 3 avd+build 8 CPUs\n12 3 3 avd+build 12 CPUs\n16 4 3 avd+build 16 CPUs\n64 4 4 avd+build 64 CPUs\n16 4 1 avd+build 16 CPUs' ]] \
  && pass "sizing: LSK_CPUS_PER_AVD and LSK_MAX_EMUS proposed from the CPUs and memory, coherent with the CPU rule" \
  || bad "sizing, CPUs per AVD and AVDs at once: $(tr '\n' '|' <<< "$out")"
sed -i '/^LSK_CPUS_PER_AVD=/d' "$R/lsk.local.conf"
EXTRA_ENV="LSK_SETUP_CPUS=16" run "$H" "n
y
" server install --no-start
has "SERVER install: a 16-CPU SERVER is proposed 4 CPUs per AVD" "sizing from this SERVER \\(16 CPUs[^)]*\\): LSK_CPUS_PER_AVD=4 \\(" "$T/tty"
has "SERVER install: CPUs per AVD saved after a y" "^LSK_CPUS_PER_AVD=4$" "$R/lsk.local.conf"

# 3b4. sshd without an ed25519 host key: check reports it; install offers sudo ssh-keygen -A after asking
EXTRA_ENV="LSK_HOST_KEY=$T/no_host_key.pub" run "$H" "" server check
expect "SERVER check, no host key: reported" 1 "host key $T/no_host_key.pub"
sl="$(sum "$S/sudo.log")"; EXTRA_ENV="LSK_HOST_KEY=$T/no_host_key.pub" run "$H" "" server check
same "SERVER check, no host key: no sudo" "$S/sudo.log" "$sl"
EXTRA_ENV="LSK_HOST_KEY=$T/no_host_key.pub" run "$H" "n
y
" server install --no-start
has "SERVER install, no host key: asked" "make the missing host keys \\(sudo ssh-keygen -A\\)" "$T/tty"
has "SERVER install, no host key: sudo ssh-keygen -A" "^sudo ssh-keygen -A$" "$S/sudo.log"

# 3b5. KVM: the account belongs in /dev/kvm's group (a desktop login's own access ends with that login)
run "$H" "" server check
expect "SERVER check: KVM usable through the group, and the emulator's accel check" 0 \
  "KVM: $T/kvm usable, .* is in group" "emulator -accel-check: KVM \(version 12\) is installed and usable."
sl="$(sum "$S/sudo.log")"; EXTRA_ENV="LSK_SETUP_KVM_GROUP=lsk-no-such-group" run "$H" "" server check
expect "SERVER check: usable only through the login's own access: the kvm group step named" 0 \
  "works now only through this desktop login's own access.*Usually that means the account is not in the lsk-no-such-group group; fix: sudo usermod -aG lsk-no-such-group .*, then log in again"
same "SERVER check, KVM: no sudo" "$S/sudo.log" "$sl"
chmod 000 "$T/kvm"; EXTRA_ENV="LSK_SETUP_KVM_GROUP=lsk-no-such-group" run "$H" "y
" server install --no-start; chmod 660 "$T/kvm"
has "SERVER install, KVM not usable: asked" "is not usable by .*: emulators cannot start. Usually that means the account is not in the lsk-no-such-group group. Add it now: sudo usermod -aG lsk-no-such-group" "$T/tty"
has "SERVER install, KVM: sudo usermod -aG after a y" "^sudo usermod -aG lsk-no-such-group " "$S/sudo.log"
has "SERVER install, KVM: log in again, then restart Lanstoke" "added .* to group lsk-no-such-group: log in again \(or reboot\), then server/lsk-server.sh restart" "$T/out"
EXTRA_ENV="LSK_SETUP_KVM_DEV=$T/no-kvm" run "$H" "" server check
expect "SERVER check: no /dev/kvm: turn on virtualization" 0 "no $T/no-kvm: emulators cannot start here. Turn on hardware virtualization"

# 3b6. the SDK Command-line Tools (android, avdmanager): a gap is a warning with the exact fix
CT="$T/sdk/cmdline-tools/latest"
run "$H" "" server check
expect "SERVER check: the SDK Command-line Tools found" 0 "SDK Command-line Tools 23.0: android and avdmanager"
chmod -x "$CT/bin/android"; run "$H" "" server check; chmod +x "$CT/bin/android"
expect "SERVER check: an old version without android: update it" 0 \
  "SDK Command-line Tools 23.0 in $CT have no android: CLIENTs cannot use sdk install, avd images or avd create \(builds and the AVDs here work\). Update them: in Android Studio, Tools > SDK Manager, tab SDK Tools: tick Android SDK Command-line Tools \(latest\)" \
  "mv latest latest.old && unzip"
mv "$CT" "$T/ct.keep"; run "$H" "" server check; mv "$T/ct.keep" "$CT"
expect "SERVER check: no Command-line Tools: install them, both ways" 0 \
  "no SDK Command-line Tools in $CT: CLIENTs cannot use" \
  "mkdir -p $T/sdk/cmdline-tools && cd $T/sdk/cmdline-tools && unzip ~/Downloads/commandlinetools-linux-\*_latest.zip && mv cmdline-tools latest"

# 3b7. the JDK Gradle runs on in the box: JAVA_HOME (here a folder in the home, outside /usr and /opt), else
# /usr/bin/java's, else the oldest 17+ in /usr/lib/jvm; every JDK there still counts for toolchains
mkjdk "$T/homejdk" 17; mkjdk "$T/homejdk" 11; NOJ="LSK_SETUP_JAVA=$T/nojava/bin/java"; RO="LSK_SETUP_BOX_RO=/usr/"
unsave() { sed -i '/^LSK_JAVA_HOME=/d' "$R/lsk.local.conf"; }    # a SERVER set up before LSK_JAVA_HOME existed
unsave; EXTRA_ENV="JAVA_HOME=$T/homejdk/17 $NOJ $RO" run "$H" "" server check
expect "SERVER check: JAVA_HOME's JDK 17, outside /usr and /opt: offered, no openjdk asked for" 0 \
  "install would offer JDK 17 at $T/homejdk/17 \(JAVA_HOME\); it is outside /usr and /opt, so the box would mount that one folder read-only" \
  "JDKs for CLIENT projects' Gradle toolchains: 17 21"
hasnt "SERVER check, JAVA_HOME 17: no JDK install offered" "openjdk|no JDK 17" "$T/out"
n0="$(wc -l < "$S/sudo.log")"
EXTRA_ENV="JAVA_HOME=$T/homejdk/17 $NOJ $RO" run "$H" "y
" server install --no-start
has "SERVER install: asked before mounting a JDK from outside /usr and /opt" "Use JDK 17 at $T/homejdk/17 \(JAVA_HOME\)\? It is outside /usr and /opt: the box mounts this one folder read-only" "$T/tty"
has "SERVER install: LSK_JAVA_HOME saved" "^LSK_JAVA_HOME=$T/homejdk/17$" "$R/lsk.local.conf"
if tail -n +"$((n0 + 1))" "$S/sudo.log" | grep -q jdk; then bad "SERVER install, JAVA_HOME 17: a JDK was installed"
else pass "SERVER install, JAVA_HOME 17: no JDK installed"; fi
EXTRA_ENV="$NOJ $RO" run "$H" "" server check
expect "SERVER check: the saved JDK, no question" 0 \
  "Gradle in the box runs on JDK 17 at $T/homejdk/17 \(LSK_JAVA_HOME in lsk.local.conf\); the box mounts it read-only"
unsave; EXTRA_ENV="JAVA_HOME=$T/homejdk/11 $NOJ" run "$H" "" server check
expect "SERVER check: JAVA_HOME at a JDK 11 is not used; the next one is" 0 \
  "JAVA_HOME: $T/homejdk/11 is JDK 11: Gradle in the box needs 17 or newer; not used" \
  "Gradle in the box runs on JDK 17 at $T/jvm/17; install saves it"
JH="$T/jhome"; mkjdk "$T" jhome-17; mv "$T/jhome-17" "$JH"; sed -i 's/jhome-17/17/' "$JH/release" "$JH/bin/java"   # a home that looks like a JDK
EXTRA_ENV="JAVA_HOME=$JH $NOJ" run "$JH" "" server check
has "SERVER check: JAVA_HOME at the home folder itself is never used" \
  "JAVA_HOME: $JH: not used for Gradle: $JH holds $JH, which a CLIENT's box must not see" "$T/out"
EXTRA_ENV="$NOJ LSK_SETUP_JVM_DIR=$T/nojvm" run "$H" "" server check
expect "SERVER check: no JDK 17+ anywhere: the install command" 1 \
  "no JDK 17 or newer for Gradle \(looked at JAVA_HOME, $T/nojava/bin/java and $T/nojvm.*install with: sudo .*17"

# 3c. another fresh home: every key answered N, then check, then no keys at all (at the end)
H2="$T/srvhome2"; mkdir -p "$H2"
run "$H2" "n
n
n
n
" server install --no-start
expect "SERVER: all keys answered N: says to run install again" 0 \
  "CLIENTs changed, newpc, oldpc were not accepted; run server/install.sh again to accept them"
hasnt "SERVER: ... and not the no-key text" "run client/install.sh on a CLIENT" "$T/out"
run "$H2" "" server check
expect "SERVER check, keys pending: names them" 0 "no CLIENT is onboarded yet: run server/install.sh to accept changed, newpc, oldpc"

# 4. a missing tool: check names the install command; install installs it and goes on
EXTRA_ENV="LSK_SETUP_EXTRA_TOOLS=lsk-fake-tool" run "$H" "" server check
expect "SERVER check: a missing tool fails with its install command" 1 "missing: lsk-fake-tool" "install with: sudo [a-z-]+ .*lsk-fake-tool"
touch "$S/install-ok"
EXTRA_ENV="LSK_SETUP_EXTRA_TOOLS=lsk-fake-tool" run "$H" "y
n
" server install --no-start
expect "SERVER install: missing tool installed, then it goes on" 0 "installed lsk-fake-tool" "this SERVER is ready"
rm -f "$B/lsk-fake-tool" "$S/install-ok"

# 5. a private key or junk in keys/peers is never used
echo "the words PRIVATE KEY (test text, not a key)" > "$R/keys/peers/oops.pub"
echo "not a key" > "$R/keys/peers/junk.pub"
run "$H" "" server check
expect "SERVER: a private key and junk in keys/peers are refused" 1 "oops.pub: this is a PRIVATE key" "junk.pub: not an ssh public key"
same "SERVER: ... and authorized_keys is untouched" "$AK" "$ak"
rm -f "$R/keys/peers/oops.pub" "$R/keys/peers/junk.pub"

# 6. add-peer from stdin: needs a typed y; remove-peer revokes
echo "$K5 x" > "$T/k5.pub"
# no terminal at all (a script, an agent): nothing can say y
printf 'y\ny\n' > "$T/yes-on-stdin"
cat "$T/k5.pub" "$T/yes-on-stdin" > "$T/k5-then-y"
setsid -w env HOME="$H" PATH="$B:$PATH" bash "$R/server/install.sh" add-peer viastdin < "$T/k5-then-y" > "$T/out" 2>&1; rc=$?
expect "SERVER add-peer with no terminal (a y on stdin does not count): not accepted" 1 "no terminal to ask on" "not accepted"
hasnt "SERVER add-peer with no terminal: no line" "lsk:viastdin" "$AK"
STDIN="$T/k5.pub" run "$H" "y
" server add-peer local
expect "SERVER add-peer: 'local' is Lanstoke's name for this host's own user, never a CLIENT's" 1 "not 'local'"
hasnt "SERVER add-peer local: no line" "lsk-ssh-gate local\"" "$AK"
mkdir -p "$T/gatehome/logs"
out="$(HOME="$H" LSK_HOME="$T/gatehome" LSK_CONF="$T/none.conf" SSH_ORIGINAL_COMMAND=status SSH_CLIENT="10.77.0.5 1 22" \
  python3 -I "$GATE" local 2>&1)"
if [[ "$out" == "REFUSE 'local' is this host's own user in Lanstoke"* ]]; then pass "SERVER gate: a key named local is refused"
else bad "SERVER gate: a key named local: $out"; fi
has "SERVER gate: the refusal is in errors.log" "lsk-ssh-gate REFUSE peer='local' ssh:10.77.0.5 request='status'" "$T/gatehome/logs/errors.log"
STDIN="$T/k5.pub" run "$H" "" server add-peer viastdin
expect "SERVER add-peer, Enter at the terminal: not accepted" 1 "not accepted"
touch -d '2 days ago' "$AK"
STDIN="$T/k5.pub" run "$H" "y
" server add-peer viastdin
expect "SERVER add-peer with y: accepted" 0 "CLIENT viastdin accepted"
bak="$(ls -t "$H/.ssh"/authorized_keys.bak.* | head -1)"
if [[ $(( $(date +%s) - $(stat -c %Y "$bak") )) -lt 120 && "$(stat -c %a "$bak")" == 600 ]]; then pass "SERVER: the backup is dated now and mode 600"
else bad "SERVER: backup $bak: mtime $(stat -c %y "$bak"), mode $(stat -c %a "$bak")"; fi
has "SERVER add-peer: the done line names the backup" "accepted .*, backup $bak" "$T/out"
line "SERVER add-peer: gate line" "command=\"$GATE viastdin\",restrict,from=\"10.77.0.0/24\" $K5 lsk:viastdin" "$AK"
STDIN="$T/k5.pub" run "$H" "y
" server add-peer bad name
[[ "$rc" != 0 ]] && pass "SERVER add-peer: a second argument that is no file is an error" || bad "SERVER add-peer: 'bad name' accepted"
echo "PRIVATE KEY (test text)" > "$T/notakey"
STDIN="$T/notakey" run "$H" "y
" server add-peer p2
expect "SERVER add-peer: a private key is refused" 1 "PRIVATE key"
run "$H" "y
" server remove-peer viastdin
expect "SERVER remove-peer: revoked" 0 "CLIENT viastdin revoked"
hasnt "SERVER remove-peer: line gone" "lsk:viastdin" "$AK"
has "SERVER remove-peer: its sandbox stopped" "LSK_PEER=viastdin box stop" "$S/lsk-job.log"
if grep -qxF -- "$FOREIGN" "$AK"; then pass "SERVER remove-peer: foreign line kept"; else bad "SERVER remove-peer: foreign line changed"; fi

# 6b. setup: the AVDs CLIENTs asked for (lsk-job wrote them down), each made only after a typed y
mkdir -p "$H/lsk"
{ echo "jdk 29  # a CLIENT's build asked for it (Gradle toolchain or daemon JVM); asked by newpc (newpc) 2026-12-11 22:59"
  echo "avd create t1 system-images/android-35/google_apis/x86_64 device=pixel_4 ram=3072  # a CLIENT's test AVD; asked by newpc (newpc) 2026-12-11 23:00"
  echo "avd create t2 system-images/android-36/google_apis/x86_64  # a CLIENT's test AVD; asked by otherpc (otherpc) 2026-12-11 23:01"
  echo "rm -rf / # not Lanstoke's"; } > "$H/lsk/setup-requests.txt"
run "$H" "" server check
expect "SERVER check: the CLIENTs' requests listed" 0 "a CLIENT asked for: avd create t1 system-images/android-35/google_apis/x86_64 device=pixel_4 ram=3072" \
  "a line Lanstoke did not write: rm -rf /" "server/install.sh setup"
mkdir -p "$H/lsk/logs"
printf '%s lsk-job ERROR peer=newpc who=x job=%s: lsk-job crashed: ValueError()\n    Traceback (most recent call last):\n' \
  "$(date '+%Y-%m-%d %H:%M:%S')" "'status'" > "$H/lsk/logs/errors.log"
printf '2020-01-01 00:00:00 lsk-job REFUSE peer=old who=x job=%s: long ago\n' "'ping'" >> "$H/lsk/logs/errors.log"
run "$H" "" server check
expect "SERVER check: the errors logged this week, crashes warned" 0 "errors logged in the last 7 days \(.*errors.log\): ERROR 1; crashes are in there"
rm -f "$H/lsk/logs/errors.log"
: > "$S/lsk-job.log"; : > "$S/sudo.log"
EXTRA_ENV="LSK_SETUP_JVM_DIR=$T/jvm" run "$H" "y
y
n
" server setup
expect "SERVER setup: y makes one; n, a JDK still missing, a line Lanstoke did not write and a new request stay" 0 "4 request\(s\) left"
has "SERVER setup: a JDK a build asked for, from the package manager after a y" "^sudo .*29" "$S/sudo.log"
has "SERVER setup: a JDK still missing after the install stays asked for" "^jdk 29 " "$H/lsk/setup-requests.txt"
has "SERVER setup: made by lsk-job as this host's user, for the CLIENT that asked" \
  "LSK_PEER=local avd create t1 system-images/android-35/google_apis/x86_64 device=pixel_4 ram=3072" "$S/lsk-job.log"
hasnt "SERVER setup: n makes nothing" "avd create t2" "$S/lsk-job.log"
hasnt "SERVER setup: a line Lanstoke did not write never runs" "rm -rf" "$S/lsk-job.log"
has "SERVER setup: what was not made stays" "avd create t2 " "$H/lsk/setup-requests.txt"
has "SERVER setup: what a CLIENT asked for meanwhile stays" "avd create late1 " "$H/lsk/setup-requests.txt"
hasnt "SERVER setup: what was made is gone" "avd create t1 " "$H/lsk/setup-requests.txt"
STDIN=/dev/null setsid -w env HOME="$H" PATH="$B:$PATH" bash "$R/server/install.sh" setup < /dev/null > "$T/out" 2>&1
has "SERVER setup with no terminal: nothing made" "no terminal to ask on" "$T/out"
has "SERVER install.log: each run, with its commit" "^==== .* server/install.sh setup \(host .*, commit " "$H/lsk/logs/install.log"
has "SERVER install.log: the questions and the answers typed" "^SERVER \?     avd create t1 .* -> 'y'" "$H/lsk/logs/install.log"
has "SERVER install.log: the warnings" "^SERVER warn  JDK 29 is still not in" "$H/lsk/logs/install.log"
rm -f "$H/lsk/setup-requests.txt"

# 7. clean: a plan first, 'yes' to act; only Lanstoke's lines and files go
mkdir -p "$H/lsk/emus" "$T/boxtmp/lsk-box-newpc"
echo '{}' > "$H/lsk/emus/Pixel_Test.json"
echo "LSK_BOX_TMP_ROOT=$T/boxtmp" >> "$R/lsk.local.conf"
ak="$(sum "$AK")"
run "$H" "" server clean
expect "SERVER clean: lists the plan" 0 "remove 3 CLIENT key line" "stop the emulators Lanstoke started: Pixel_Test" \
  "lsk-box-newpc" "delete .*lsk.local.conf" "nothing changed"
same "SERVER clean without --apply: authorized_keys unchanged" "$AK" "$ak"
[[ -d "$H/lsk" && -e "$R/lsk.local.conf" ]] && pass "SERVER clean without --apply: files stay" || bad "SERVER clean without --apply removed files"
run "$H" "y
" server clean --apply
expect "SERVER clean --apply: 'y' is not enough" 1 "nothing changed"
same "SERVER clean --apply with y: authorized_keys unchanged" "$AK" "$ak"
run "$H" "yes
" server clean --apply
expect "SERVER clean --apply with yes: done" 0 "done +remove 3 CLIENT key line.*; backup $H/.ssh/authorized_keys.bak." \
  "deleting $H/lsk \([0-9.,]+[KMGT]?\), this can take minutes" "done +delete $H/lsk "
if [[ "$(cat "$AK")" == "$FOREIGN" ]]; then pass "SERVER clean: only the foreign line is left, byte for byte"; else bad "SERVER clean: authorized_keys is now: $(cat "$AK")"; fi
[[ ! -e "$H/lsk" && ! -e "$R/lsk.local.conf" && ! -e "$T/boxtmp/lsk-box-newpc" ]] && pass "SERVER clean: ~/lsk, the config and the box tmp are gone" || bad "SERVER clean: files left"
[[ -x "$H/.claude/tools/holders/hold" ]] && pass "SERVER clean: the holders tool stays without --remove-hold" || bad "SERVER clean: holders tool removed"
has "SERVER clean: emulators stopped as the local user" "LSK_PEER=local avd stop Pixel_Test" "$S/lsk-job.log"
# the clean above removed lsk.local.conf: without it LSK_BOX_TMP_ROOT is /tmp, and a clean --apply would delete
# this machine's real sandbox folders (/tmp/lsk-box-*), detaching a running box's workspace
echo "LSK_BOX_TMP_ROOT=$T/boxtmp" > "$R/lsk.local.conf"
run "$H" "yes
" server clean --apply --remove-hold
expect "SERVER clean --remove-hold" 0 "delete the holders tool"
hasnt "SERVER clean: never this machine's own sandbox folders" "/tmp/lsk-box-" "$T/out"
[[ ! -e "$H/.claude/tools/holders/hold" ]] && pass "SERVER clean --remove-hold: gone" || bad "SERVER clean --remove-hold: still there"
rm -f "$R/keys/peers/"*.pub
run "$H2" "" server check
# (exit 1: clean above removed lsk.local.conf, so the SDK is not found either)
expect "SERVER check, no key anywhere: says how a CLIENT gets one" 1 "no CLIENT is onboarded yet: run client/install.sh on a CLIENT"

# ================================================================ CLIENT
C="$T/clihome"; mkdir -p "$C/.local/bin"
echo "old copy" > "$C/.local/bin/lsk-client.sh"
echo "127.0.0.1/8" > "$S/ipaddr"            # a LAN scan, if any, stays on this machine
echo "$HOSTKEY" | awk '{print $1, $2, "acct@srv"}' > "$R/keys/servers/srv.pub"
git -C "$R" init -q && git -C "$R" config user.name lsk-test && git -C "$R" config user.email lsk-test@example.invalid
git -C "$R" add -A && git -C "$R" commit -qm base
git -C "$R" rev-parse --short=7 HEAD > "$S/commit"
export LSK_ADDR=127.0.0.1 LSK_MDNS=localhost

# 8. a first install: name, key, key to the repo, host key from the repo, links; the SERVER has not
#    accepted the key yet, so it ends with what to do there. Claude Code's settings (M-14 b, c): a file of the
#    person's own, with 4-space indents; the SessionStart hook answered y, the Stop hook n
mkdir -p "$C/.claude"; cat > "$C/.claude/settings.json" <<'EOF'
{
    "model": "opus",
    "permissions": {"allow": ["Bash(ls:*)"]},
    "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "echo hi"}]}],
              "SessionStart": [{"matcher": "startup", "hooks": [{"type": "command", "command": "echo ś"}]}]},
    "statusLine": {"type": "command", "command": "~/.claude/statusline.sh"}
}
EOF
cp "$C/.claude/settings.json" "$T/settings.before"
run "$C" "mypc
y
$C/proj/.claude/skills
y
n
" client install
expect "CLIENT install, key not accepted yet: says what to do on the SERVER" 1 "key: made" "keys/peers/mypc.pub written" \
  "committed keys/peers/mypc.pub" "pinned as srv-lsk" "server/install.sh update"
unprefixed "CLIENT install: every line starts with CLIENT"
has "CLIENT conf" "^LSK_SERVER_NAME=srv$" "$R/lsk.local.conf"
has "CLIENT conf: account from keys/servers" "^LSK_USER=acct$" "$R/lsk.local.conf"
has "CLIENT conf: skills folder as typed" "^LSK_SKILLS_DIR=$C/proj/.claude/skills$" "$R/lsk.local.conf"
[[ "$(awk '{print $2}' "$R/keys/peers/mypc.pub")" == "$(awk '{print $2}' "$C/.ssh/lsk_srv.pub")" ]] && pass "CLIENT: keys/peers holds the public key" || bad "CLIENT: keys/peers/mypc.pub"
[[ "$(git -C "$R" show --name-only --format= HEAD)" == "keys/peers/mypc.pub" ]] && pass "CLIENT: the commit holds only that file" || bad "CLIENT: commit: $(git -C "$R" show --stat HEAD)"
st="$(git -C "$R" status --porcelain)"
[[ "$st" == "?? lsk.local.conf" ]] && pass "CLIENT: nothing else lands in the clone (the key pair stays in ~/.ssh)" || bad "CLIENT: clone has: $st"
[[ "$(stat -c %a "$C/.ssh/lsk_srv")" == 600 ]] && pass "CLIENT: private key mode 600" || bad "CLIENT: private key mode"
line "CLIENT: host key pinned under the alias" "srv-lsk ssh-ed25519 $(blob "$HOSTKEY")" "$C/.ssh/known_hosts"
[[ "$(readlink "$C/.local/bin/lsk-client.sh")" == "$R/client/lsk-client.sh" ]] && pass "CLIENT: lsk-client.sh linked" || bad "CLIENT: lsk-client.sh link"
ls "$C/.local/bin"/lsk-client.sh.bak.* >/dev/null 2>&1 && pass "CLIENT: the old copy is kept as .bak" || bad "CLIENT: old copy lost"
[[ -e "$C/proj/.claude/skills/lsk-android-remote/SKILL.md" ]] && pass "CLIENT: skill linked where asked" || bad "CLIENT: skill link"
# the whole folder arrives: SKILL.md sends a session to the files beside it (reference.md, results.md)
miss=""; n=0
for f in "$SRC"/client/skills/lsk-android-remote/*; do
  n=$((n + 1)); cmp -s "$f" "$C/proj/.claude/skills/lsk-android-remote/$(basename "$f")" || miss+=" $(basename "$f")"
done
[[ -z "$miss" && $n -ge 3 ]] && pass "CLIENT: every file of the skill's folder arrives through the link ($n)" \
  || bad "CLIENT: the skill's folder: missing or different through the link:${miss:- (only $n files)}"
# M-14 (b, c): each hook offered on its own; y added the SessionStart one, n left the Stop one out (and is kept, so a
# second install does not ask); the person's settings kept as they were, only extended, in their indentation
has "CLIENT: the SessionStart hook offered" "add a SessionStart hook: .* to $C/.claude/settings.json\? \[y/N\]" "$T/tty"
has "CLIENT: the Stop hook offered on its own" "add a Stop hook: .* to $C/.claude/settings.json\? \[y/N\]" "$T/tty"
expect "CLIENT install: y adds the SessionStart hook, n not the Stop one" 1 \
  "done +Claude Code SessionStart hook added to $C/.claude/settings.json: lsk-client.sh brief 2>/dev/null; exit 0" \
  "Claude Code Stop hook: not added"
has "CLIENT conf: the Stop hook's n kept" "^LSK_STOP_HOOK=no$" "$R/lsk.local.conf"
if python3 -I - "$T/settings.before" "$C/.claude/settings.json" <<'EOF'
import json, sys
a, b = (json.load(open(f, encoding="utf-8")) for f in sys.argv[1:3])
added = b["hooks"]["SessionStart"].pop()
assert added == {"hooks": [{"type": "command", "command": "lsk-client.sh brief 2>/dev/null; exit 0", "timeout": 10}]}, added
assert a == b and list(a) == list(b), (a, b)                  # all else as it was, keys in their order
assert "Stop" not in b["hooks"]
EOF
then pass "CLIENT: the settings file kept, its SessionStart hooks extended by one, no Stop hook"
else bad "CLIENT: the settings file: $(cat "$C/.claude/settings.json")"; fi
grep -q '^    "model": "opus",$' "$C/.claude/settings.json" && grep -q '"echo ś"' "$C/.claude/settings.json" \
  && pass "CLIENT: the settings file keeps its 4-space indents and its letters" || bad "CLIENT: settings rewritten: $(head -3 "$C/.claude/settings.json")"
st_sum="$(sum "$C/.claude/settings.json")"

# 9. the SERVER accepted the key: install again asks nothing and reaches it
touch "$S/accepted"; git -C "$R" rev-parse --short=7 HEAD > "$S/commit"
run "$C" "" client install
expect "CLIENT install after acceptance: ready" 0 "SERVER srv answers: PONG" "same commit" "checked with" "this CLIENT is ready" \
  "protocols fit: yes; this CLIENT sends it no protocol word"
hasnt "CLIENT install again: neither hook asked about again (one there, one declined)" "hook" "$T/tty"
same "CLIENT install again: Claude Code's settings unchanged" "$C/.claude/settings.json" "$st_sum"
echo " protocol=3 accepts=3 features=v,state" > "$S/announce"; run "$C" "" client check
expect "CLIENT check: a SERVER that serves only newer CLIENTs fails, naming the CLIENT to update" 1 \
  "protocols fit: no: this CLIENT speaks Lanstoke protocol [0-9]+; the SERVER \(protocol 3\) serves CLIENTs of protocol 3 and later. Update the CLIENT"
echo " protocol=3 accepts=1 features=v,state" > "$S/announce"; rm -f "$C/.cache/lsk/srv-lsk.protocol"; run "$C" "" client check
expect "CLIENT check: a newer SERVER that serves this CLIENT fits" 0 "protocols fit: yes; this CLIENT tells it its number \(v=[0-9]+\)"
hasnt "CLIENT check: the announcement is not kept (check writes nothing)" . "$C/.cache/lsk/srv-lsk.protocol"
rm -f "$S/announce"
hasnt "CLIENT install again: asks nothing" "CLIENT \?" "$T/tty"
touch "$S/down"; run "$C" "" client check
expect "CLIENT check: a stopped lsk-server (DOWN) is named" 1 "Lanstoke is not running there"
rm -f "$S/down"
touch "$S/downlive"; run "$C" "" client check
expect "CLIENT check: a running lsk-server that did not answer is never called stopped" 1 \
  'Lanstoke runs there but did not answer \(connection refused \(ECONNREFUSED\) \(its process 4242\)' "errors.log says why"
hasnt "CLIENT check: ... not 'not running'" "Lanstoke is not running there" "$T/out"
rm -f "$S/downlive"

# 10. check: changes nothing; a SERVER on another commit is reported
cf="$(sum "$R/lsk.local.conf")"; kh="$(sum "$C/.ssh/known_hosts")"; n="$(git -C "$R" rev-list --count HEAD)"
echo 0000000 > "$S/commit"
run "$C" "" client check
expect "CLIENT check: exit 0, names the commit difference" 0 "SERVER runs 0000000"
expect "CLIENT check: the Claude skill's hook (from its frontmatter)" 0 "Claude skill hook: before a session's first Bash command, once: lsk-client.sh update --hook"
expect "CLIENT check: Claude Code's SessionStart hook there, the Stop hook declined" 0 \
  "ok +Claude Code SessionStart hook: in $C/.claude/settings.json \(lsk-client.sh brief;" \
  "Claude Code Stop hook: not in $C/.claude/settings.json \(declined: client/install.sh --reconfigure offers it again\)"
same "CLIENT check: Claude Code's settings unchanged" "$C/.claude/settings.json" "$st_sum"
# a settings file that is no JSON object Claude Code reads: refused with why, left as it is, nothing asked
mkdir -p "$T/brokencfg"; printf '%s\n' '{"hooks": {"SessionStart": [' > "$T/brokencfg/settings.json"; bk="$(sum "$T/brokencfg/settings.json")"
EXTRA_ENV="CLAUDE_CONFIG_DIR=$T/brokencfg" run "$C" "y
y
" client install
expect "CLIENT install, broken settings: refused with why, the install goes on" 0 \
  "warn +Claude Code settings: $T/brokencfg/settings.json is not valid JSON \(.*\): left as it is" "this CLIENT is ready"
same "CLIENT install, broken settings: the file untouched" "$T/brokencfg/settings.json" "$bk"
hasnt "CLIENT install, broken settings: no hook asked about" "hook" "$T/tty"
printf '%s\n' '{"hooks": {"Stop": {"command": "x"}}}' > "$T/brokencfg/settings.json"; bk="$(sum "$T/brokencfg/settings.json")"
EXTRA_ENV="CLAUDE_CONFIG_DIR=$T/brokencfg" run "$C" "" client check
expect "CLIENT check, settings of another shape: named" 0 "\"hooks\".\"Stop\" is not a list: left as it is"
same "CLIENT check, settings of another shape: untouched" "$T/brokencfg/settings.json" "$bk"
# the settings read again right before the write: what Claude Code changed while the person answered stays (LSK_SETUP_
# SETTINGS_RACE, tests only, changes the file between the answer and the write); a file broken in between is left
mkdir -p "$T/racecfg"; printf '%s\n' '{"model": "a"}' > "$T/racecfg/settings.json"
printf '#!/bin/sh\nprintf %%s\\\\n %s > %s\n' "'{\"model\": \"b\", \"theme\": \"x\"}'" "$T/racecfg/settings.json" > "$T/race-b"
printf '#!/bin/sh\necho {broken > %s\n' "$T/racecfg/settings.json" > "$T/race-broken"; chmod +x "$T/race-b" "$T/race-broken"
EXTRA_ENV="CLAUDE_CONFIG_DIR=$T/racecfg LSK_SETUP_SETTINGS_RACE=$T/race-b" run "$C" "y
" client install
python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1]))
assert d["model"] == "b" and d["theme"] == "x" and "lsk-client.sh brief" in d["hooks"]["SessionStart"][0]["hooks"][0]["command"], d' \
  "$T/racecfg/settings.json" 2>/dev/null && pass "CLIENT install: a change made while the person answered is kept, the hook added to it" \
  || bad "CLIENT install, settings changed meanwhile: $(cat "$T/racecfg/settings.json")"
printf '%s\n' '{"model": "a"}' > "$T/racecfg/settings.json"
EXTRA_ENV="CLAUDE_CONFIG_DIR=$T/racecfg LSK_SETUP_SETTINGS_RACE=$T/race-broken" run "$C" "y
" client install
expect "CLIENT install, settings broken while the person answered: named, the install goes on" 0 \
  "warn +Claude Code settings: $T/racecfg/settings.json is not valid JSON .* \(changed since it was read\): left as it is; the SessionStart hook not added" "this CLIENT is ready"
[[ "$(cat "$T/racecfg/settings.json")" == "{broken" && ! -e "$T/racecfg/settings.json.lsk-tmp" ]] && pass "CLIENT install: the file broken meanwhile left as it is" \
  || bad "CLIENT install: the broken file: $(cat "$T/racecfg/settings.json")"
# its mode kept (the temporary file is made with it, never the umask's), nothing left beside it
printf '%s\n' '{}' > "$T/racecfg/settings.json"; chmod 640 "$T/racecfg/settings.json"
EXTRA_ENV="CLAUDE_CONFIG_DIR=$T/racecfg" run "$C" "y
" client install
[[ "$(stat -c %a "$T/racecfg/settings.json")" == 640 && ! -e "$T/racecfg/settings.json.lsk-tmp" ]] && grep -q 'lsk-client.sh brief' "$T/racecfg/settings.json" \
  && pass "CLIENT install: the settings file keeps its mode 640, no temporary file left" || bad "CLIENT install: mode $(stat -c %a "$T/racecfg/settings.json")"
printf '%s\n' '{}' > "$T/racecfg/settings.json"; chmod 600 "$T/racecfg/settings.json"
EXTRA_ENV="CLAUDE_CONFIG_DIR=$T/racecfg" run "$C" "y
" client install
[[ "$(stat -c %a "$T/racecfg/settings.json")" == 600 ]] && pass "CLIENT install: a settings file of mode 600 stays 600" || bad "CLIENT install: 600 became $(stat -c %a "$T/racecfg/settings.json")"
# a settings file that is a link into a folder it cannot write (a read-only store): one warning, the install goes on
mkdir -p "$T/rostore" "$T/rocfg"; printf '%s\n' '{}' > "$T/rostore/settings.json"; ln -sfn "$T/rostore/settings.json" "$T/rocfg/settings.json"
chmod 555 "$T/rostore"; ro="$(sum "$T/rostore/settings.json")"
EXTRA_ENV="CLAUDE_CONFIG_DIR=$T/rocfg" run "$C" "y
" client install
chmod 755 "$T/rostore"
expect "CLIENT install, settings it cannot write: one warning, the install goes on" 0 \
  "warn +Claude Code settings: $T/rocfg/settings.json could not be written \(.*\): the SessionStart hook not added" "this CLIENT is ready"
same "CLIENT install, settings it cannot write: untouched" "$T/rostore/settings.json" "$ro"
[[ ! -e "$T/rostore/settings.json.lsk-tmp" ]] && pass "CLIENT install, settings it cannot write: no temporary file" || bad "CLIENT install: a temporary file left"
same "CLIENT check: lsk.local.conf unchanged" "$R/lsk.local.conf" "$cf"
same "CLIENT check: known_hosts unchanged" "$C/.ssh/known_hosts" "$kh"
[[ "$(git -C "$R" rev-list --count HEAD)" == "$n" ]] && pass "CLIENT check: no commit" || bad "CLIENT check: committed"
EXTRA_ENV="LSK_PEER_NAME=otherpc" run "$C" "" client check
same "CLIENT check with other settings in the environment: lsk.local.conf unchanged" "$R/lsk.local.conf" "$cf"
[[ ! -e "$R/keys/peers/otherpc.pub" ]] && pass "CLIENT check: writes no key file" || bad "CLIENT check: wrote keys/peers/otherpc.pub"

# 11. another host key on the network is never pinned
echo "$OTHERHOST" | awk '{print $1, $2}' > "$S/hostkey"
run "$C" "" client install
expect "CLIENT: a host with another key is not taken for the SERVER" 1 "not found on this network with its known host key"
same "CLIENT: known_hosts unchanged after a wrong key" "$C/.ssh/known_hosts" "$kh"
expect "CLIENT: another key at the SERVER's address: the reinstall steps, never a pin" 1 \
  "shows another host key: $(python3 -I -c 'import base64,hashlib,re,sys; print(re.escape("SHA256:" + base64.b64encode(hashlib.sha256(base64.b64decode(sys.argv[1])).digest()).decode().rstrip("=")))' "$(echo "$OTHERHOST" | awk '{print $2}')")" \
  "copy keys/servers/srv.pub from the SERVER's clone" "asks before replacing the pin"
echo "$HOSTKEY" | awk '{print $1, $2}' > "$S/hostkey"
# ... and a keys/servers file that disagrees with the pin stops it
cp "$R/keys/servers/srv.pub" "$T/srv.pub.keep"
echo "$OTHERHOST" | awk '{print $1, $2, "acct@srv"}' > "$R/keys/servers/srv.pub"
run "$C" "" client check
expect "CLIENT: pin and keys/servers disagree: stops" 1 "differs from keys/servers/srv.pub"
run "$C" "" client install
expect "CLIENT install: keys/servers names a key no host shows: nothing changed" 1 "no host on this network shows the key in the file: nothing changed"
same "CLIENT: known_hosts unchanged when no host shows the file's key" "$C/.ssh/known_hosts" "$kh"
cp "$T/srv.pub.keep" "$R/keys/servers/srv.pub"

# 12. a SERVER the repo does not know: its key is pinned only after a typed y
C2="$T/clihome2"; mkdir -p "$C2"
mv "$R/keys/servers/srv.pub" "$T/srv.pub.keep"; rm -f "$R/lsk.local.conf"
run "$C2" "srv
acct
pc2
n
" client install
expect "CLIENT, unknown SERVER, host key not confirmed: nothing pinned" 1 "host key not confirmed"
[[ ! -e "$C2/.ssh/known_hosts" ]] && pass "CLIENT: nothing pinned without a y" || bad "CLIENT: pinned without a y"
run "$C2" "y
$C2/.claude/skills
y
y
" client install
expect "CLIENT, unknown SERVER, host key confirmed: pinned and recorded" 0 "pinned as srv-lsk" "keys/servers/srv.pub written" "this CLIENT is ready"
python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); assert d == {"hooks": {e: [{"hooks": [{"type": "command", "command": c, "timeout": 10}]}]
  for e, c in (("SessionStart", "lsk-client.sh brief 2>/dev/null; exit 0"), ("Stop", "lsk-client.sh brief --stop 2>/dev/null; exit 0"))}}, d' \
  "$C2/.claude/settings.json" 2>/dev/null && pass "CLIENT: with no settings file, y and y make one with both hooks" || bad "CLIENT: new settings: $(cat "$C2/.claude/settings.json" 2>&1)"
has "CLIENT: keys/servers/srv.pub carries the account" "acct@srv$" "$R/keys/servers/srv.pub"

# --no-git prints the line to paste on the SERVER, and commits nothing
n="$(git -C "$R" rev-list --count HEAD)"
run "$C2" "" client check --no-git
expect "CLIENT --no-git: prints the add-peer line" 0 "server/install.sh add-peer pc2  and paste this line: ssh-ed25519 "
[[ "$(git -C "$R" rev-list --count HEAD)" == "$n" ]] && pass "CLIENT --no-git: no commit" || bad "CLIENT --no-git: committed"

# keys/ ignored, as in the public repository: the key file is written but never committed, and the
# SERVER step is add-peer with the line to paste, never a push
printf 'keys/**\n!keys/README.md\n' > "$R/.gitignore"; git -C "$R" add .gitignore; git -C "$R" commit -qm "keys stay local"
n="$(git -C "$R" rev-list --count HEAD)"; rm -f "$R/keys/peers/pc2.pub" "$S/accepted"
run "$C2" "" client install
expect "CLIENT, keys/ ignored, not accepted yet: add-peer with the line" 1 "keys/peers/pc2.pub written" \
  "server/install.sh add-peer pc2  and paste this line: ssh-ed25519 [A-Za-z0-9+/]+ pc2" "it asks you to accept CLIENT pc2"
hasnt "CLIENT, keys/ ignored: no push or update hint" "git push|install.sh update" "$T/out"
[[ "$(git -C "$R" rev-list --count HEAD)" == "$n" ]] && pass "CLIENT, keys/ ignored: no commit" || bad "CLIENT, keys/ ignored: committed"
[[ -z "$(git -C "$R" status --porcelain -- keys)" ]] && pass "CLIENT, keys/ ignored: git sees no key file" || bad "CLIENT, keys/ ignored: $(git -C "$R" status --porcelain -- keys)"
touch "$S/accepted"

# 12b. the SERVER's OS reinstalled: a new host key and no CLIENT key accepted. The CLIENT keeps its settings
# and key pair; it says to copy the SERVER's new keys/servers file, then replaces the pin after a typed y.
REINST="$(mkkey root@srv-reinstalled)"
echo "$REINST" | awk '{print $1, $2}' > "$S/hostkey"; rm -f "$S/accepted"
kh2="$(sum "$C2/.ssh/known_hosts")"
run "$C2" "" client install
expect "CLIENT, SERVER reinstalled: stops and says which file to copy" 1 "shows another host key" \
  "copy keys/servers/srv.pub from the SERVER's clone" "asks before replacing the pin"
same "CLIENT, SERVER reinstalled: the pin is unchanged" "$C2/.ssh/known_hosts" "$kh2"
echo "$REINST" | awk '{print $1, $2, "acct@srv"}' > "$R/keys/servers/srv.pub"      # the user copies the SERVER's file
run "$C2" "n
" client install
expect "CLIENT, SERVER reinstalled, file copied, n: nothing changed" 1 "was not replaced: nothing changed"
has "CLIENT, SERVER reinstalled: the question names both fingerprints" "shows the host key in keys/servers/srv.pub \\(SHA256:.*pinned to another one \\(SHA256:.*Replace the pin\\?" "$T/tty"
same "CLIENT, SERVER reinstalled, n: the pin is unchanged" "$C2/.ssh/known_hosts" "$kh2"
run "$C2" "y
" client install
expect "CLIENT, SERVER reinstalled, file copied, y: pin replaced, the key file to copy" 1 "old pin for srv-lsk removed" \
  "pinned as srv-lsk" "copy keys/peers/pc2.pub into the SERVER's clone \\(keys/peers/\\), then on the SERVER run server/install.sh" \
  "server/install.sh add-peer pc2  and paste this line: ssh-ed25519 "
if grep -qF "$(echo "$HOSTKEY" | awk '{print $2}')" "$C2/.ssh/known_hosts"; then bad "CLIENT, SERVER reinstalled: the old key is still pinned"
else pass "CLIENT, SERVER reinstalled: the old key is no longer pinned"; fi
if grep -qF "srv-lsk ssh-ed25519 $(echo "$REINST" | awk '{print $2}')" "$C2/.ssh/known_hosts"; then pass "CLIENT, SERVER reinstalled: the new key is pinned"
else bad "CLIENT, SERVER reinstalled: the new key is not in known_hosts"; fi
[[ -e "$C2/.ssh/lsk_srv" ]] && pass "CLIENT, SERVER reinstalled: the same key pair is kept" || bad "CLIENT, SERVER reinstalled: key pair lost"
touch "$S/accepted"
run "$C2" "" client install
expect "CLIENT, SERVER reinstalled, key accepted there: ready" 0 "SERVER srv answers: PONG" "this CLIENT is ready"

# 12c. the SERVER got another host name and runs Lanstoke under another account (README, "When something
# changes"): its new keys/servers file is copied in and the old one deleted; LSK_SERVER_NAME and LSK_USER
# replace the saved answers; a new key pair for that name; keys/peers/pc2.pub replaced after a typed y
cp "$R/lsk.local.conf" "$T/conf.keep"; cp "$R/keys/peers/pc2.pub" "$T/pc2.pub.keep"
mv "$R/keys/servers/srv.pub" "$T/srv.pub.keep2"; rm -f "$S/accepted"
echo "$REINST" | awk '{print $1, $2, "acct2@srvnew"}' > "$R/keys/servers/srvnew.pub"
EXTRA_ENV="LSK_SERVER_NAME=srvnew LSK_USER=acct2" run "$C2" "y
" client install
expect "CLIENT, SERVER renamed: a new key pair, pinned under the new name, the file to copy" 1 \
  "key: made $C2/.ssh/lsk_srvnew" "keys/peers/pc2.pub written" "pinned as srvnew-lsk" \
  "copy keys/peers/pc2.pub into the SERVER's clone"
has "CLIENT, SERVER renamed: asked before replacing keys/peers/pc2.pub" "keys/peers/pc2.pub holds ANOTHER key" "$T/tty"
has "CLIENT, SERVER renamed: lsk.local.conf names the new SERVER" "^LSK_SERVER_NAME=srvnew$" "$R/lsk.local.conf"
has "CLIENT, SERVER renamed: lsk.local.conf has the new account" "^LSK_USER=acct2$" "$R/lsk.local.conf"
[[ "$(awk '{print $2}' "$R/keys/peers/pc2.pub")" == "$(awk '{print $2}' "$C2/.ssh/lsk_srvnew.pub")" ]] \
  && pass "CLIENT, SERVER renamed: keys/peers/pc2.pub holds the new key" || bad "CLIENT, SERVER renamed: keys/peers/pc2.pub"
touch "$S/accepted"
run "$C2" "" client install
expect "CLIENT, SERVER renamed, key accepted there: ready without the variables" 0 "SERVER srvnew answers: PONG" "this CLIENT is ready"
cp "$T/conf.keep" "$R/lsk.local.conf"; cp "$T/pc2.pub.keep" "$R/keys/peers/pc2.pub"
rm -f "$R/keys/servers/srvnew.pub"; mv "$T/srv.pub.keep2" "$R/keys/servers/srv.pub"

# 13. clean: plan, then 'yes'; the key pair stays unless asked
python3 -I - "$C2/.claude/settings.json" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
d["theme"] = "dark"
d["hooks"]["Stop"][0]["hooks"].insert(0, {"type": "command", "command": "echo mine"})
json.dump(d, open(sys.argv[1], "w"), indent=2)
EOF
run "$C2" "" client clean
expect "CLIENT clean: lists the plan" 0 "remove the link" "remove the pinned host key srv-lsk" "server/install.sh remove-peer pc2" "nothing changed" \
  "remove the hooks lsk-client.sh brief and brief --stop from $C2/.claude/settings.json"
run "$C2" "yes
" client clean --apply
expect "CLIENT clean --apply" 0 "done +remove the link"
[[ ! -e "$C2/.local/bin/lsk-client.sh" && ! -e "$C2/.claude/skills/lsk-android-remote" ]] && pass "CLIENT clean: links gone" || bad "CLIENT clean: links left"
if grep -q "srv-lsk" "$C2/.ssh/known_hosts" 2>/dev/null; then bad "CLIENT clean: pin left"; else pass "CLIENT clean: pin gone"; fi
[[ -e "$C2/.ssh/lsk_srv" ]] && pass "CLIENT clean: key pair kept without --remove-key" || bad "CLIENT clean: key removed"
python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1]))
assert d == {"theme": "dark", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo mine"}]}]}}, d' "$C2/.claude/settings.json" 2>/dev/null \
  && pass "CLIENT clean: the two hooks gone from Claude Code's settings, the rest kept" || bad "CLIENT clean: settings: $(cat "$C2/.claude/settings.json")"
[[ -e "$R/client/lsk-client.sh" && -e "$R/client/skills/lsk-android-remote/SKILL.md" ]] && pass "CLIENT clean: the clone's files are untouched" || bad "CLIENT clean: removed repo files"


# ================================================================ machines set up before the rename from lna
# 14. SERVER: check names each old name and moves nothing. install moves the settings (keys renamed) and stops
#     there while a job runs; it offers to stop a box of the old home and stops when that fails; a declined move
#     stops it too. Then the home (its content kept), the CLIENT key lines and the holders mark move. After the
#     pull the old gate no longer exists: the key lines name a file that is gone, as on a real SERVER.
R0="$R"; R="$T/repo-lna"
echo "10.77.0.5/24" > "$S/ipaddr"           # the SERVER's LAN again (the CLIENT tests above use loopback only)
mkdir -p "$R/keys/peers" "$R/keys/servers"; cp -r "$R0/lib" "$R0/server" "$R0/client" "$R/"
H="$T/srvhome-lna"; AK="$H/.ssh/authorized_keys"
mkdir -p "$H/.ssh" "$H/lna/ws/oldpc/_out" "$H/lna/logs" "$H/lna/jobs" "$H/.claude/tools/holders"
echo "token-before" > "$H/lna/server.token"; echo kept > "$H/lna/ws/oldpc/_out/result.txt"
cp "$R/server/tools/hold" "$H/.claude/tools/holders/hold"; touch "$H/.claude/tools/holders/.installed-by-lna"
printf '%s\n' "# This machine's lna setup, written by server/install.sh and client/install.sh." "ANDROID_HOME=$T/sdk" \
  "ANDROID_AVD_HOME=$T/avd" "LNA_JAVA_HOME=$T/jvm/17" "LNA_REMOTE_UPDATE=off" "lna_max_emus=3" \
  "LNA_GRADLE_WORKERS=2" "LNA_MAX_GRADLE=1" > "$R/lna.local.conf"
OLDLINE="command=\"$R/server/lna-ssh-gate oldpc\",restrict,from=\"10.77.0.0/24\" $K1 lna:oldpc"
echo "$OLDLINE" > "$AK"; chmod 600 "$AK"
echo "$K1 oldpc" > "$R/keys/peers/oldpc.pub"
before="$(sum "$R/lna.local.conf")"
EXTRA_ENV="LNA_PORT=1" run "$H" "" server check
has "lna SERVER check: the settings file's old name" "settings: lna.local.conf still has its name" "$T/out"
has "lna SERVER check: the home's old name" "home: $H/lna still has its name" "$T/out"
has "lna SERVER check: the holders mark's old name" "its mark .installed-by-lna still has its name" "$T/out"
has "lna SERVER check: reads the old settings (the JDK from LNA_JAVA_HOME)" "$T/jvm/17" "$T/out"
has "lna SERVER check: an LNA_ variable in the environment is named" "LNA_PORT is set in this environment, and Lanstoke reads only LSK_PORT" "$T/out"
same "lna SERVER check: the settings file is untouched" "$R/lna.local.conf" "$before"
[[ -d "$H/lna" && ! -e "$H/lsk" && ! -e "$R/lsk.local.conf" ]] && pass "lna SERVER check: nothing moved" || bad "lna SERVER check moved something"
# a running job: the settings move, then the run stops; nothing else changes
echo "{\"id\": \"j1\", \"status\": \"running\", \"pid\": $$}" > "$H/lna/jobs/j1.json"
run "$H" "y
" server install --no-start
expect "lna SERVER install, a job runs: the settings moved, then it stops" 1 "settings: lna.local.conf moved to lsk.local.conf" \
  "home: $H/lna not moved while a job runs \\(jobs j1\\)"
[[ -d "$H/lna" && ! -e "$H/lsk" ]] && pass "lna SERVER install, a job runs: ~/lna untouched" || bad "lna SERVER: home moved under a running job"
line "lna SERVER install, a job runs: the key line not touched yet" "$OLDLINE" "$AK"
line "lna SERVER: an old key renamed" "LSK_REMOTE_UPDATE=off" "$R/lsk.local.conf"
line "lna SERVER: an old key in lower case renamed, upper case" "LSK_MAX_EMUS=3" "$R/lsk.local.conf"
hasnt "lna SERVER: no LNA_ key left" "^LNA_|^lna_" "$R/lsk.local.conf"
[[ ! -e "$R/lna.local.conf" && "$(stat -c %a "$R/lsk.local.conf")" == 600 ]] && pass "lna SERVER: the old file gone, the new one mode 600" || bad "lna SERVER: settings files"
ls "$H/.cache/lsk/backups"/lna.local.conf.* >/dev/null 2>&1 && pass "lna SERVER: the old settings file kept as a backup" || bad "lna SERVER: no settings backup"
rm -f "$H/lna/jobs/j1.json"
# a box relay of this home still running (its socket path names the home); one of another home does not count. The
# offered stop goes to lsk-job (a stub here, so the relay stays): the run stops with the commands for this SERVER
mkdir -p "$H/lna/box/oldpc" "$T/elsewhere/box/x"
bash -c 'exec -a "$1" sleep 300' _ "$T/lna-netd $H/lna/box/oldpc/net.sock" & BUSYPID=$!
bash -c 'exec -a "$1" sleep 300' _ "$T/lsk-boxd $T/elsewhere/box/x/box.sock" & OTHERPID=$!
sleep 0.3
run "$H" "y
" server install --no-start
has "lna SERVER install, a box of the old home runs: a stop is offered" "still run: boxes oldpc\\. Stop them now" "$T/tty"
expect "lna SERVER install, a box of the old home still runs: it stops" 1 \
  "not moved, these still run: boxes oldpc\\. Stop them on this SERVER: LSK_HOME=$H/lna LSK_PEER=oldpc $R/server/lsk-job box stop"
has "lna SERVER install: the offered stop went to lsk-job, for that peer, in the old home" "LSK_PEER=oldpc box stop" "$S/lsk-job.log"
hasnt "lna SERVER install: a box of another home is not named" "boxes x|elsewhere" "$T/out"
kill "$BUSYPID" "$OTHERPID" 2>/dev/null; wait "$BUSYPID" "$OTHERPID" 2>/dev/null
# the move declined: the run stops
run "$H" "n
" server install --no-start
expect "lna SERVER install, the move declined: it stops" 1 "home: $H/lna not moved, and Lanstoke uses only $H/lsk: nothing else done"
line "lna SERVER install, declined: the key line not touched" "$OLDLINE" "$AK"
# the server from before the rename still runs (lna-server.py, its pid in the old home): stopped before the move
mkdir -p "$T/oldsrv"; printf 'import time\ntime.sleep(300)\n' > "$T/oldsrv/lna-server.py"
python3 -I "$T/oldsrv/lna-server.py" & OLDSRV=$!; echo "$OLDSRV" > "$H/lna/server.pid"; sleep 0.3
run "$H" "y
y
y
" server install --no-start
has "lna SERVER install, nothing runs: the home moved" "home: $H/lna moved to $H/lsk" "$T/out"
sleep 0.3; st="$(ps -o stat= -p "$OLDSRV" 2>/dev/null | tr -d ' ')"
[[ -z "$st" || "$st" == Z* ]] && [[ ! -e "$H/lsk/server.pid" ]] \
  && pass "lna SERVER install: the old server (lna-server.py) stopped before the move, its pid file gone" \
  || bad "lna SERVER install: the old server still runs ($st) or its pid file moved"
kill "$OLDSRV" 2>/dev/null; wait "$OLDSRV" 2>/dev/null
has "lna SERVER: this run's log follows the home" "this SERVER is ready|CLIENT oldpc" "$H/lsk/logs/install.log"
[[ ! -e "$H/lna" && "$(cat "$H/lsk/server.token")" == token-before && "$(cat "$H/lsk/ws/oldpc/_out/result.txt")" == kept ]] \
  && pass "lna SERVER: the home's token and workspaces kept" || bad "lna SERVER: home content"
line "lna SERVER: the key line runs the new gate, same key, new comment" \
  "command=\"$R/server/lsk-ssh-gate oldpc\",restrict,from=\"10.77.0.0/24\" $K1 lsk:oldpc" "$AK"
[[ -e "$H/.claude/tools/holders/.installed-by-lsk" && ! -e "$H/.claude/tools/holders/.installed-by-lna" ]] \
  && pass "lna SERVER: the holders mark renamed" || bad "lna SERVER: holders mark"
run "$H" "" server check
hasnt "lna SERVER check after the move: no old name left" "still has its name" "$T/out"

# 15. CLIENT: check names each old name; install keeps the key pair made before (no new key, no new y), pins the
#     host key under the new alias, moves the settings and the cache and, once the new links exist, removes the
#     old ones (after the pull they point at files that are gone, as here)
R="$T/repo-lna-c"
echo "127.0.0.1/8" > "$S/ipaddr"
mkdir -p "$R/keys/peers" "$R/keys/servers"; cp -r "$R0/lib" "$R0/server" "$R0/client" "$R/"
cp "$R0/keys/servers/srv.pub" "$R/keys/servers/"
C="$T/clihome-lna"; mkdir -p "$C/.ssh" "$C/.local/bin" "$C/.claude/skills" "$C/.cache/lna"
ssh-keygen -q -t ed25519 -N "" -C oldpc -f "$C/.ssh/lna_srv"            # a throwaway pair, made for this test
cp "$C/.ssh/lna_srv.pub" "$R/keys/peers/oldpc.pub"
SRVKEY="$(awk '{print $2}' "$R/keys/servers/srv.pub")"                # the SERVER's host key as the repo has it now
echo "srv-lna ssh-ed25519 $SRVKEY" > "$C/.ssh/known_hosts"
echo 127.0.0.1 > "$C/.cache/lna/srv-lna.addr"
ln -s "$R/client/lna-client.sh" "$C/.local/bin/lna-client.sh"
ln -s "$R/client/skills/lna-android-remote" "$C/.claude/skills/lna-android-remote"
printf '%s\n' "LNA_SERVER_NAME=srv" "LNA_USER=acct" "LNA_PEER_NAME=oldpc" "LNA_SKILLS_DIR=$C/.claude/skills" > "$R/lna.local.conf"
git -C "$R" init -q && git -C "$R" config user.name lsk-test && git -C "$R" config user.email lsk-test@example.invalid
git -C "$R" add -A && git -C "$R" commit -qm base
run "$C" "" client check
has "lna CLIENT check: the settings file's old name" "settings: lna.local.conf still has its name" "$T/out"
has "lna CLIENT check: the key pair made before is named" "key: $C/.ssh/lna_srv is used" "$T/out"
has "lna CLIENT check: the cache's old name" "cache: $C/.cache/lna still has its name" "$T/out"
has "lna CLIENT check: the old command link" "old link $C/.local/bin/lna-client.sh: still there" "$T/out"
has "lna CLIENT check: the old skill link" "old link $C/.claude/skills/lna-android-remote: still there" "$T/out"
[[ -e "$R/lna.local.conf" && -d "$C/.cache/lna" && -L "$C/.local/bin/lna-client.sh" ]] && pass "lna CLIENT check: nothing moved" || bad "lna CLIENT check moved something"
# an install that stops before the links (the SERVER shows another host key): the old links stay until new ones exist
cp "$S/hostkey" "$S/hostkey.keep"; echo "$OTHERHOST" | awk '{print $1, $2}' > "$S/hostkey"
run "$C" "y
" client install
[[ -L "$C/.local/bin/lna-client.sh" && -L "$C/.claude/skills/lna-android-remote" && "$rc" != 0 ]] \
  && pass "lna CLIENT install, stopped early: the old links stay" || bad "lna CLIENT install stopped early: old links (exit $rc)"
cp "$T/out" "$T/out.first"; mv "$S/hostkey.keep" "$S/hostkey"
run "$C" "y
" client install
expect "lna CLIENT install: ready, with the key pair made before" 0 "pinned as srv-lsk" "this CLIENT is ready" \
  "old link $C/.claude/skills/lna-android-remote removed" "old link $C/.local/bin/lna-client.sh removed"
hasnt "lna CLIENT install: no new key made" "key: made" "$T/out"
[[ ! -e "$C/.ssh/lsk_srv" ]] && pass "lna CLIENT: no second key pair" || bad "lna CLIENT: a new key pair was made"
line "lna CLIENT: the key pair saved by its path" "LSK_SSH_KEY=~/.ssh/lna_srv" "$R/lsk.local.conf"
line "lna CLIENT: the settings keys renamed" "LSK_SERVER_NAME=srv" "$R/lsk.local.conf"
line "lna CLIENT: host key pinned under the new alias" "srv-lsk ssh-ed25519 $SRVKEY" "$C/.ssh/known_hosts"
[[ -f "$C/.cache/lsk/srv-lna.addr" && -f "$C/.cache/lsk/install.log" && ! -e "$C/.cache/lna" ]] && pass "lna CLIENT: the cache moved, this run's log in it" || bad "lna CLIENT: cache"
[[ ! -L "$C/.local/bin/lna-client.sh" && ! -L "$C/.claude/skills/lna-android-remote" ]] \
  && pass "lna CLIENT: both old links gone" || bad "lna CLIENT: old links left"
has "lna CLIENT: the moves were made by the stopped run" "settings: lna.local.conf moved to lsk.local.conf" "$T/out.first"
has "lna CLIENT: the key pair kept by the stopped run" "key: the pair made before the rename stays" "$T/out.first"
[[ "$(readlink "$C/.local/bin/lsk-client.sh")" == "$R/client/lsk-client.sh" && -e "$C/.claude/skills/lsk-android-remote/SKILL.md" ]] \
  && pass "lna CLIENT: the new links made" || bad "lna CLIENT: new links"
run "$C" "" client check
hasnt "lna CLIENT check after the move: no old name left" "still has its name|still there|is used \\(its name" "$T/out"

# 16. clean on a CLIENT that never moved: the old settings file, pin, cache, links and (with --remove-key) key pair go
C="$T/clihome-lna2"; mkdir -p "$C/.ssh" "$C/.local/bin" "$C/.claude/skills" "$C/.cache/lna"
echo "stand-in, not a key" > "$C/.ssh/lna_srv"; echo "stand-in" > "$C/.ssh/lna_srv.pub"
echo "srv-lna ssh-ed25519 $SRVKEY" > "$C/.ssh/known_hosts"; echo x > "$C/.cache/lna/srv-lna.addr"
ln -s "$R/client/lna-client.sh" "$C/.local/bin/lna-client.sh"
ln -s "$R/client/skills/lna-android-remote" "$C/.claude/skills/lna-android-remote"
rm -f "$R/lsk.local.conf"
printf '%s\n' "LNA_SERVER_NAME=srv" "LNA_PEER_NAME=oldpc" "LNA_SKILLS_DIR=$C/.claude/skills" > "$R/lna.local.conf"
run "$C" "yes
" client clean --apply --remove-key
expect "lna CLIENT clean --apply --remove-key" 0 "remove the pinned host key srv-lna" "delete $C/.cache/lsk" \
  "delete the key pair $C/.ssh/lna_srv" "delete $R/lna.local.conf"
[[ ! -e "$C/.local/bin/lna-client.sh" && ! -e "$C/.claude/skills/lna-android-remote" && ! -e "$C/.cache/lna" \
   && ! -e "$C/.ssh/lna_srv" && ! -e "$R/lna.local.conf" ]] && pass "lna CLIENT clean: every old name gone" || bad "lna CLIENT clean: something left"
hasnt "lna CLIENT clean: the old pin gone" "srv-lna" "$C/.ssh/known_hosts"
R="$R0"
echo
if (( fails )); then echo "$fails failed"; exit 1; fi
echo "0 failed"
