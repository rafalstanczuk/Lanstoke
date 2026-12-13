#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
# Tests of server/install.sh and client/install.sh (lib/lna_setup.py) in a throwaway copy of the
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
cp "$SRC/lib/lna_setup.py" "$R/lib/"
cp "$SRC/server/install.sh" "$SRC/server/lna-ssh-gate" "$R/server/"
cp "$SRC/server/tools/hold" "$R/server/tools/"
cp "$SRC/client/install.sh" "$SRC/client/lna-client.sh" "$R/client/"
cp -r "$SRC/client/skills/lna-android-remote" "$R/client/skills/"
# the lna-job stub; while install.sh setup makes an order (LNA_ASKED_BY set), a CLIENT asks for another one
printf '#!/usr/bin/env bash\necho "LNA_PEER=$LNA_PEER $*" >> "%s/lna-job.log"\n[[ -n "${LNA_ASKED_BY:-}" ]] && echo "avd create late1 system-images/android-34/google_apis/x86_64  # a CLIENT'"'"'s test AVD; asked by late (late) 2026-12-11 23:59" >> "$HOME/lna/setup-requests.txt"\nexit 0\n' "$S" > "$R/server/lna-job"
printf '#!/usr/bin/env bash\necho "$*" >> "%s/lna-server.log"\n' "$S" > "$R/server/lna-server.sh"
chmod +x "$R/server/lna-job" "$R/server/lna-server.sh"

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
     [[ -e "$S/install-ok" ]] && printf '#!/bin/sh\n' > "$B/lna-fake-tool" && chmod +x "$B/lna-fake-tool";;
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
[[ -e "$S/down" ]] && { echo "DOWN lna-server is not running on this host: it was stopped (lna-server.sh stop) or never started. Ask the SERVER's user to start it (SERVER: server/lna-server.sh start)"; exit 3; }
case "\${@: -1}" in                                       # lna-client.sh jobs
  ping)   echo "PONG srv";;
  help)   printf '%s\n' "jobs: ..." "lna-server commit \$(cat "$S/commit")";;
  status) printf '%s\n' "lna-server on srv" "local use (this host's own emulators, Gradle, Claude holders): checked with /h/hold";;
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
  env -u ANDROID_HOME -u ANDROID_SDK_ROOT -u ANDROID_AVD_HOME -u LNA_HOME -u LNA_CONF -u SSH_CONNECTION -u JAVA_HOME \
      HOME="$home" PATH="$B:$PATH" LNA_SETUP_JAVA="$T/jvm/17/bin/java" LNA_SETUP_BOX_RO="/usr/ /opt/ $T/" \
      LNA_HOST_KEY="$T/ssh_host_ed25519_key.pub" \
      LNA_SETUP_JVM_DIR="$T/jvm" LNA_SETUP_KVM_DEV="$T/kvm" \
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
mkdir -p "$H/.ssh" "$H/lna"
GATE="$R/server/lna-ssh-gate"
{ echo "$FOREIGN"
  echo "command=\"/old/clone/server/lna-ssh-gate oldpc\",restrict,from=\"10.77.0.0/24\" $K1 lna:oldpc"
  echo "command=\"$GATE changed\",restrict,from=\"10.77.0.0/24\" $K4 lna:changed"; } > "$AK"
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
has "SERVER conf: SDK as pasted" "^ANDROID_HOME=$T/sdk$" "$R/lna.local.conf"
has "SERVER conf: AVD folder" "^ANDROID_AVD_HOME=$T/avd$" "$R/lna.local.conf"
has "SERVER install: questions were asked at the terminal" "SERVER \? +SERVER Android SDK: paste its folder" "$T/tty"
if [[ -x "$H/.claude/tools/holders/hold" && -e "$H/.claude/tools/holders/.installed-by-lna" ]]; then pass "SERVER: holders tool installed and marked"; else bad "SERVER: holders tool"; fi
if grep -qxF -- "$FOREIGN" "$AK"; then pass "SERVER: a foreign authorized_keys line is kept byte for byte"; else bad "SERVER: foreign line changed"; fi
line "SERVER: new CLIENT line, gate of this clone, LAN only (no bridge, no loopback)" \
  "command=\"$GATE newpc\",restrict,from=\"10.77.0.0/24\" $K2 lna:newpc" "$AK"
line "SERVER: older gate path updated" "command=\"$GATE oldpc\",restrict,from=\"10.77.0.0/24\" $K1 lna:oldpc" "$AK"
line "SERVER: a refused new key leaves the old one" "command=\"$GATE changed\",restrict,from=\"10.77.0.0/24\" $K4 lna:changed" "$AK"
if grep -qF -- "$(blob "$K3")" "$AK"; then bad "SERVER: the refused new key was added"; else pass "SERVER: the refused new key is not added"; fi
if ls "$H/.ssh"/authorized_keys.bak.* >/dev/null 2>&1; then pass "SERVER: authorized_keys backed up"; else bad "SERVER: no authorized_keys backup"; fi
[[ -d "$H/lna/ws/newpc/_out" ]] && pass "SERVER: workspace of the new CLIENT" || bad "SERVER: no workspace for newpc"
has "SERVER: password login turned off through sudo" "sudo tee /etc/ssh/sshd_config.d/00-no-password.conf" "$S/sudo.log"
[[ "$(stat -c %a "$AK")" == 600 ]] && pass "SERVER: authorized_keys mode 600" || bad "SERVER: authorized_keys mode $(stat -c %a "$AK")"

# 2. check changes nothing and asks nothing
ak="$(sum "$AK")"; cf="$(sum "$R/lna.local.conf")"; sl="$(sum "$S/sudo.log")"; nb="$(ls "$H/.ssh" | wc -l)"
run "$H" "" server check
expect "SERVER check: exit 0, reports the pending key" 0 "CLIENT changed: a new key" "server: not running"
hasnt "SERVER check: asks nothing" "SERVER \?" "$T/tty"
same "SERVER check: authorized_keys unchanged" "$AK" "$ak"
same "SERVER check: lna.local.conf unchanged" "$R/lna.local.conf" "$cf"
same "SERVER check: no sudo" "$S/sudo.log" "$sl"
[[ "$(ls "$H/.ssh" | wc -l)" == "$nb" ]] && pass "SERVER check: no new file in ~/.ssh" || bad "SERVER check: wrote to ~/.ssh"

# 3. install again: only the refused key is asked about; nothing is rewritten
run "$H" "n
" server install --no-start
expect "SERVER install again: exit 0" 0 "this SERVER is ready"
same "SERVER install again: authorized_keys unchanged" "$AK" "$ak"
[[ "$(ls "$H/.ssh" | wc -l)" == "$nb" ]] && pass "SERVER install again: no new backup" || bad "SERVER install again: rewrote authorized_keys"

# 3b. a running server: restarted when lna.local.conf (or its code) is newer than it, else left alone
P="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
python3 -I -c 'import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"PONG srv")
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()' "$P" & PONG=$!
sleep 0.5
echo "$PONG" > "$H/lna/server.pid"; touch -d '1 hour ago' "$H/lna/server.pid"
echo "lna_port = $P" >> "$R/lna.local.conf"      # keys in any case
: > "$S/lna-server.log"
run "$H" "n
" server install
expect "SERVER install: settings newer than the running server: restarted" 0 "lna.local.conf changed since it started" "server restarted" "server: running, answers"
has "SERVER: restart through lna-server.sh" "^restart$" "$S/lna-server.log"
touch "$H/lna/server.pid"; : > "$S/lna-server.log"
run "$H" "n
" server install
expect "SERVER install: nothing newer: left running" 0 "server: running, answers"
[[ ! -s "$S/lna-server.log" ]] && pass "SERVER: no restart when nothing changed" || bad "SERVER: restarted for nothing: $(cat "$S/lna-server.log")"
kill "$PONG"; rm -f "$H/lna/server.pid"
sed -i '/^lna_port = /d' "$R/lna.local.conf"; ak="$(sum "$AK")"

# 3b2. a missing JDK: check says so with the install command and asks nothing; install offers it
EXTRA_ENV="LNA_SETUP_JVM_DIR=$T/jvm17" run "$H" "" server check
expect "SERVER check: a missing JDK 21 is a warning with its install command" 0 "no JDK 21 for Gradle toolchains \\(JDKs here: 17\\).*install with: sudo "
hasnt "SERVER check: the missing JDK asks nothing" "SERVER \\?" "$T/tty"
: > "$S/sudo.log"
EXTRA_ENV="LNA_SETUP_JVM_DIR=$T/jvm17" run "$H" "y
n
" server install --no-start
has "SERVER install: JDK 21 installed after a y" "^sudo .*(jdk-?21|21-openjdk|21-jdk)" "$S/sudo.log"
hasnt "SERVER install: JDK 17, present, not installed" "17" "$S/sudo.log"
ak="$(sum "$AK")"

# 3b3. sizing: check only reports it; install proposes it once, from the CPUs and memory, and saves it
run "$H" "" server check
expect "SERVER check: sizing proposed, not saved" 0 "sizing: install proposes LNA_GRADLE_WORKERS=[0-9]+ LNA_MAX_EMUS=[0-9]+ LNA_MAX_GRADLE=[12] "
hasnt "SERVER check: sizing not saved" "^LNA_MAX_EMUS=" "$R/lna.local.conf"
run "$H" "n
y
" server install --no-start
has "SERVER install: sizing asked" "SERVER \\? +sizing from this SERVER \\([0-9]+ CPUs" "$T/tty"
has "SERVER install: workers saved after a y" "^LNA_GRADLE_WORKERS=[0-9]+$" "$R/lna.local.conf"
has "SERVER install: AVDs at once saved after a y" "^LNA_MAX_EMUS=[1-4]$" "$R/lna.local.conf"
has "SERVER install: Gradle jobs at once saved after a y" "^LNA_MAX_GRADLE=[12]$" "$R/lna.local.conf"
run "$H" "n
" server install --no-start
expect "SERVER install: sizing set, reported" 0 "sizing: LNA_GRADLE_WORKERS=[0-9]+ LNA_MAX_EMUS=[0-9]+ LNA_MAX_GRADLE=[12] in lna.local.conf"
hasnt "SERVER install: sizing set, not asked again" "sizing from this SERVER" "$T/tty"
sed -i '/^LNA_MAX_GRADLE=/d' "$R/lna.local.conf"; sed -i 's/^LNA_MAX_EMUS=.*/lna_max_emus=1/' "$R/lna.local.conf"
run "$H" "n
y
" server install --no-start
has "SERVER install: only the missing setting is proposed" "sizing from this SERVER \\([^)]*\\): LNA_MAX_GRADLE=[12] \\(" "$T/tty"
has "SERVER install: a setting the owner changed is kept (its key in lower case counts)" "^lna_max_emus=1$" "$R/lna.local.conf"
# the writer: a key in any case is replaced where it stands, every line that sets it (the last one wins when read)
printf '# mine\nlna_hold = off\nLNA_PORT=1\nLna_Hold=/x\n' > "$T/cs.conf"
out="$(LNA_CONF="$T/cs.conf" python3 -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import lna_setup as m
m.conf_set({"LNA_HOLD": "off"}); print(m.read_conf()["LNA_HOLD"])' "$R/lib" 2>&1)"
[[ "$out" == *off && "$(cat "$T/cs.conf")" == $'# mine\nLNA_HOLD=off\nLNA_PORT=1\nLNA_HOLD=off' ]] \
  && pass "conf: conf_set takes a key in any case, sets each line of it, adds none" || bad "conf_set: $out / $(tr '\n' '|' < "$T/cs.conf")"

# 3b4. sshd without an ed25519 host key: check reports it; install offers sudo ssh-keygen -A after asking
EXTRA_ENV="LNA_HOST_KEY=$T/no_host_key.pub" run "$H" "" server check
expect "SERVER check, no host key: reported" 1 "host key $T/no_host_key.pub"
sl="$(sum "$S/sudo.log")"; EXTRA_ENV="LNA_HOST_KEY=$T/no_host_key.pub" run "$H" "" server check
same "SERVER check, no host key: no sudo" "$S/sudo.log" "$sl"
EXTRA_ENV="LNA_HOST_KEY=$T/no_host_key.pub" run "$H" "n
y
" server install --no-start
has "SERVER install, no host key: asked" "make the missing host keys \\(sudo ssh-keygen -A\\)" "$T/tty"
has "SERVER install, no host key: sudo ssh-keygen -A" "^sudo ssh-keygen -A$" "$S/sudo.log"

# 3b5. KVM: the account belongs in /dev/kvm's group (a desktop login's own access ends with that login)
run "$H" "" server check
expect "SERVER check: KVM usable through the group, and the emulator's accel check" 0 \
  "KVM: $T/kvm usable, .* is in group" "emulator -accel-check: KVM \(version 12\) is installed and usable."
sl="$(sum "$S/sudo.log")"; EXTRA_ENV="LNA_SETUP_KVM_GROUP=lna-no-such-group" run "$H" "" server check
expect "SERVER check: usable only through the login's own access: the kvm group step named" 0 \
  "works now only through this desktop login's own access.*Usually that means the account is not in the lna-no-such-group group; fix: sudo usermod -aG lna-no-such-group .*, then log in again"
same "SERVER check, KVM: no sudo" "$S/sudo.log" "$sl"
chmod 000 "$T/kvm"; EXTRA_ENV="LNA_SETUP_KVM_GROUP=lna-no-such-group" run "$H" "y
" server install --no-start; chmod 660 "$T/kvm"
has "SERVER install, KVM not usable: asked" "is not usable by .*: emulators cannot start. Usually that means the account is not in the lna-no-such-group group. Add it now: sudo usermod -aG lna-no-such-group" "$T/tty"
has "SERVER install, KVM: sudo usermod -aG after a y" "^sudo usermod -aG lna-no-such-group " "$S/sudo.log"
has "SERVER install, KVM: log in again, then restart lna" "added .* to group lna-no-such-group: log in again \(or reboot\), then server/lna-server.sh restart" "$T/out"
EXTRA_ENV="LNA_SETUP_KVM_DEV=$T/no-kvm" run "$H" "" server check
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
mkjdk "$T/homejdk" 17; mkjdk "$T/homejdk" 11; NOJ="LNA_SETUP_JAVA=$T/nojava/bin/java"; RO="LNA_SETUP_BOX_RO=/usr/"
unsave() { sed -i '/^LNA_JAVA_HOME=/d' "$R/lna.local.conf"; }    # a SERVER set up before LNA_JAVA_HOME existed
unsave; EXTRA_ENV="JAVA_HOME=$T/homejdk/17 $NOJ $RO" run "$H" "" server check
expect "SERVER check: JAVA_HOME's JDK 17, outside /usr and /opt: offered, no openjdk asked for" 0 \
  "install would offer JDK 17 at $T/homejdk/17 \(JAVA_HOME\); it is outside /usr and /opt, so the box would mount that one folder read-only" \
  "JDKs for CLIENT projects' Gradle toolchains: 17 21"
hasnt "SERVER check, JAVA_HOME 17: no JDK install offered" "openjdk|no JDK 17" "$T/out"
n0="$(wc -l < "$S/sudo.log")"
EXTRA_ENV="JAVA_HOME=$T/homejdk/17 $NOJ $RO" run "$H" "y
" server install --no-start
has "SERVER install: asked before mounting a JDK from outside /usr and /opt" "Use JDK 17 at $T/homejdk/17 \(JAVA_HOME\)\? It is outside /usr and /opt: the box mounts this one folder read-only" "$T/tty"
has "SERVER install: LNA_JAVA_HOME saved" "^LNA_JAVA_HOME=$T/homejdk/17$" "$R/lna.local.conf"
if tail -n +"$((n0 + 1))" "$S/sudo.log" | grep -q jdk; then bad "SERVER install, JAVA_HOME 17: a JDK was installed"
else pass "SERVER install, JAVA_HOME 17: no JDK installed"; fi
EXTRA_ENV="$NOJ $RO" run "$H" "" server check
expect "SERVER check: the saved JDK, no question" 0 \
  "Gradle in the box runs on JDK 17 at $T/homejdk/17 \(LNA_JAVA_HOME in lna.local.conf\); the box mounts it read-only"
unsave; EXTRA_ENV="JAVA_HOME=$T/homejdk/11 $NOJ" run "$H" "" server check
expect "SERVER check: JAVA_HOME at a JDK 11 is not used; the next one is" 0 \
  "JAVA_HOME: $T/homejdk/11 is JDK 11: Gradle in the box needs 17 or newer; not used" \
  "Gradle in the box runs on JDK 17 at $T/jvm/17; install saves it"
JH="$T/jhome"; mkjdk "$T" jhome-17; mv "$T/jhome-17" "$JH"; sed -i 's/jhome-17/17/' "$JH/release" "$JH/bin/java"   # a home that looks like a JDK
EXTRA_ENV="JAVA_HOME=$JH $NOJ" run "$JH" "" server check
has "SERVER check: JAVA_HOME at the home folder itself is never used" \
  "JAVA_HOME: $JH: not used for Gradle: $JH holds $JH, which a CLIENT's box must not see" "$T/out"
EXTRA_ENV="$NOJ LNA_SETUP_JVM_DIR=$T/nojvm" run "$H" "" server check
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
EXTRA_ENV="LNA_SETUP_EXTRA_TOOLS=lna-fake-tool" run "$H" "" server check
expect "SERVER check: a missing tool fails with its install command" 1 "missing: lna-fake-tool" "install with: sudo [a-z-]+ .*lna-fake-tool"
touch "$S/install-ok"
EXTRA_ENV="LNA_SETUP_EXTRA_TOOLS=lna-fake-tool" run "$H" "y
n
" server install --no-start
expect "SERVER install: missing tool installed, then it goes on" 0 "installed lna-fake-tool" "this SERVER is ready"
rm -f "$B/lna-fake-tool" "$S/install-ok"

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
hasnt "SERVER add-peer with no terminal: no line" "lna:viastdin" "$AK"
STDIN="$T/k5.pub" run "$H" "y
" server add-peer local
expect "SERVER add-peer: 'local' is lna's name for this host's own user, never a CLIENT's" 1 "not 'local'"
hasnt "SERVER add-peer local: no line" "lna-ssh-gate local\"" "$AK"
mkdir -p "$T/gatehome/logs"
out="$(HOME="$H" LNA_HOME="$T/gatehome" LNA_CONF="$T/none.conf" SSH_ORIGINAL_COMMAND=status SSH_CLIENT="10.77.0.5 1 22" \
  python3 -I "$GATE" local 2>&1)"
if [[ "$out" == "REFUSE 'local' is this host's own user in lna"* ]]; then pass "SERVER gate: a key named local is refused"
else bad "SERVER gate: a key named local: $out"; fi
has "SERVER gate: the refusal is in errors.log" "lna-ssh-gate REFUSE peer='local' ssh:10.77.0.5 request='status'" "$T/gatehome/logs/errors.log"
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
line "SERVER add-peer: gate line" "command=\"$GATE viastdin\",restrict,from=\"10.77.0.0/24\" $K5 lna:viastdin" "$AK"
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
hasnt "SERVER remove-peer: line gone" "lna:viastdin" "$AK"
has "SERVER remove-peer: its sandbox stopped" "LNA_PEER=viastdin box stop" "$S/lna-job.log"
if grep -qxF -- "$FOREIGN" "$AK"; then pass "SERVER remove-peer: foreign line kept"; else bad "SERVER remove-peer: foreign line changed"; fi

# 6b. setup: the AVDs CLIENTs asked for (lna-job wrote them down), each made only after a typed y
mkdir -p "$H/lna"
{ echo "jdk 29  # a CLIENT's build asked for it (Gradle toolchain or daemon JVM); asked by newpc (newpc) 2026-12-11 22:59"
  echo "avd create t1 system-images/android-35/google_apis/x86_64 device=pixel_4 ram=3072  # a CLIENT's test AVD; asked by newpc (newpc) 2026-12-11 23:00"
  echo "avd create t2 system-images/android-36/google_apis/x86_64  # a CLIENT's test AVD; asked by otherpc (otherpc) 2026-12-11 23:01"
  echo "rm -rf / # not lna's"; } > "$H/lna/setup-requests.txt"
run "$H" "" server check
expect "SERVER check: the CLIENTs' requests listed" 0 "a CLIENT asked for: avd create t1 system-images/android-35/google_apis/x86_64 device=pixel_4 ram=3072" \
  "a line lna did not write: rm -rf /" "server/install.sh setup"
mkdir -p "$H/lna/logs"
printf '%s lna-job ERROR peer=newpc who=x job=%s: lna-job crashed: ValueError()\n    Traceback (most recent call last):\n' \
  "$(date '+%Y-%m-%d %H:%M:%S')" "'status'" > "$H/lna/logs/errors.log"
printf '2020-01-01 00:00:00 lna-job REFUSE peer=old who=x job=%s: long ago\n' "'ping'" >> "$H/lna/logs/errors.log"
run "$H" "" server check
expect "SERVER check: the errors logged this week, crashes warned" 0 "errors logged in the last 7 days \(.*errors.log\): ERROR 1; crashes are in there"
rm -f "$H/lna/logs/errors.log"
: > "$S/lna-job.log"; : > "$S/sudo.log"
EXTRA_ENV="LNA_SETUP_JVM_DIR=$T/jvm" run "$H" "y
y
n
" server setup
expect "SERVER setup: y makes one; n, a JDK still missing, a line lna did not write and a new request stay" 0 "4 request\(s\) left"
has "SERVER setup: a JDK a build asked for, from the package manager after a y" "^sudo .*29" "$S/sudo.log"
has "SERVER setup: a JDK still missing after the install stays asked for" "^jdk 29 " "$H/lna/setup-requests.txt"
has "SERVER setup: made by lna-job as this host's user, for the CLIENT that asked" \
  "LNA_PEER=local avd create t1 system-images/android-35/google_apis/x86_64 device=pixel_4 ram=3072" "$S/lna-job.log"
hasnt "SERVER setup: n makes nothing" "avd create t2" "$S/lna-job.log"
hasnt "SERVER setup: a line lna did not write never runs" "rm -rf" "$S/lna-job.log"
has "SERVER setup: what was not made stays" "avd create t2 " "$H/lna/setup-requests.txt"
has "SERVER setup: what a CLIENT asked for meanwhile stays" "avd create late1 " "$H/lna/setup-requests.txt"
hasnt "SERVER setup: what was made is gone" "avd create t1 " "$H/lna/setup-requests.txt"
STDIN=/dev/null setsid -w env HOME="$H" PATH="$B:$PATH" bash "$R/server/install.sh" setup < /dev/null > "$T/out" 2>&1
has "SERVER setup with no terminal: nothing made" "no terminal to ask on" "$T/out"
has "SERVER install.log: each run, with its commit" "^==== .* server/install.sh setup \(host .*, commit " "$H/lna/logs/install.log"
has "SERVER install.log: the questions and the answers typed" "^SERVER \?     avd create t1 .* -> 'y'" "$H/lna/logs/install.log"
has "SERVER install.log: the warnings" "^SERVER warn  JDK 29 is still not in" "$H/lna/logs/install.log"
rm -f "$H/lna/setup-requests.txt"

# 7. clean: a plan first, 'yes' to act; only lna's lines and files go
mkdir -p "$H/lna/emus" "$T/boxtmp/lna-box-newpc"
echo '{}' > "$H/lna/emus/Pixel_Test.json"
echo "LNA_BOX_TMP_ROOT=$T/boxtmp" >> "$R/lna.local.conf"
ak="$(sum "$AK")"
run "$H" "" server clean
expect "SERVER clean: lists the plan" 0 "remove 3 CLIENT key line" "stop the emulators lna started: Pixel_Test" \
  "lna-box-newpc" "delete .*lna.local.conf" "nothing changed"
same "SERVER clean without --apply: authorized_keys unchanged" "$AK" "$ak"
[[ -d "$H/lna" && -e "$R/lna.local.conf" ]] && pass "SERVER clean without --apply: files stay" || bad "SERVER clean without --apply removed files"
run "$H" "y
" server clean --apply
expect "SERVER clean --apply: 'y' is not enough" 1 "nothing changed"
same "SERVER clean --apply with y: authorized_keys unchanged" "$AK" "$ak"
run "$H" "yes
" server clean --apply
expect "SERVER clean --apply with yes: done" 0 "done +remove 3 CLIENT key line.*; backup $H/.ssh/authorized_keys.bak." \
  "deleting $H/lna \([0-9.,]+[KMGT]?\), this can take minutes" "done +delete $H/lna "
if [[ "$(cat "$AK")" == "$FOREIGN" ]]; then pass "SERVER clean: only the foreign line is left, byte for byte"; else bad "SERVER clean: authorized_keys is now: $(cat "$AK")"; fi
[[ ! -e "$H/lna" && ! -e "$R/lna.local.conf" && ! -e "$T/boxtmp/lna-box-newpc" ]] && pass "SERVER clean: ~/lna, the config and the box tmp are gone" || bad "SERVER clean: files left"
[[ -x "$H/.claude/tools/holders/hold" ]] && pass "SERVER clean: the holders tool stays without --remove-hold" || bad "SERVER clean: holders tool removed"
has "SERVER clean: emulators stopped as the local user" "LNA_PEER=local avd stop Pixel_Test" "$S/lna-job.log"
# the clean above removed lna.local.conf: without it LNA_BOX_TMP_ROOT is /tmp, and a clean --apply would delete
# this machine's real sandbox folders (/tmp/lna-box-*), detaching a running box's workspace
echo "LNA_BOX_TMP_ROOT=$T/boxtmp" > "$R/lna.local.conf"
run "$H" "yes
" server clean --apply --remove-hold
expect "SERVER clean --remove-hold" 0 "delete the holders tool"
hasnt "SERVER clean: never this machine's own sandbox folders" "/tmp/lna-box-" "$T/out"
[[ ! -e "$H/.claude/tools/holders/hold" ]] && pass "SERVER clean --remove-hold: gone" || bad "SERVER clean --remove-hold: still there"
rm -f "$R/keys/peers/"*.pub
run "$H2" "" server check
# (exit 1: clean above removed lna.local.conf, so the SDK is not found either)
expect "SERVER check, no key anywhere: says how a CLIENT gets one" 1 "no CLIENT is onboarded yet: run client/install.sh on a CLIENT"

# ================================================================ CLIENT
C="$T/clihome"; mkdir -p "$C/.local/bin"
echo "old copy" > "$C/.local/bin/lna-client.sh"
echo "127.0.0.1/8" > "$S/ipaddr"            # a LAN scan, if any, stays on this machine
echo "$HOSTKEY" | awk '{print $1, $2, "acct@srv"}' > "$R/keys/servers/srv.pub"
git -C "$R" init -q && git -C "$R" config user.name lna-test && git -C "$R" config user.email lna-test@example.invalid
git -C "$R" add -A && git -C "$R" commit -qm base
git -C "$R" rev-parse --short=7 HEAD > "$S/commit"
export LNA_ADDR=127.0.0.1 LNA_MDNS=localhost

# 8. a first install: name, key, key to the repo, host key from the repo, links; the SERVER has not
#    accepted the key yet, so it ends with what to do there
run "$C" "mypc
y
$C/proj/.claude/skills
" client install
expect "CLIENT install, key not accepted yet: says what to do on the SERVER" 1 "key: made" "keys/peers/mypc.pub written" \
  "committed keys/peers/mypc.pub" "pinned as srv-lna" "server/install.sh update"
unprefixed "CLIENT install: every line starts with CLIENT"
has "CLIENT conf" "^LNA_SERVER_NAME=srv$" "$R/lna.local.conf"
has "CLIENT conf: account from keys/servers" "^LNA_USER=acct$" "$R/lna.local.conf"
has "CLIENT conf: skills folder as typed" "^LNA_SKILLS_DIR=$C/proj/.claude/skills$" "$R/lna.local.conf"
[[ "$(awk '{print $2}' "$R/keys/peers/mypc.pub")" == "$(awk '{print $2}' "$C/.ssh/lna_srv.pub")" ]] && pass "CLIENT: keys/peers holds the public key" || bad "CLIENT: keys/peers/mypc.pub"
[[ "$(git -C "$R" show --name-only --format= HEAD)" == "keys/peers/mypc.pub" ]] && pass "CLIENT: the commit holds only that file" || bad "CLIENT: commit: $(git -C "$R" show --stat HEAD)"
st="$(git -C "$R" status --porcelain)"
[[ "$st" == "?? lna.local.conf" ]] && pass "CLIENT: nothing else lands in the clone (the key pair stays in ~/.ssh)" || bad "CLIENT: clone has: $st"
[[ "$(stat -c %a "$C/.ssh/lna_srv")" == 600 ]] && pass "CLIENT: private key mode 600" || bad "CLIENT: private key mode"
line "CLIENT: host key pinned under the alias" "srv-lna ssh-ed25519 $(blob "$HOSTKEY")" "$C/.ssh/known_hosts"
[[ "$(readlink "$C/.local/bin/lna-client.sh")" == "$R/client/lna-client.sh" ]] && pass "CLIENT: lna-client.sh linked" || bad "CLIENT: lna-client.sh link"
ls "$C/.local/bin"/lna-client.sh.bak.* >/dev/null 2>&1 && pass "CLIENT: the old copy is kept as .bak" || bad "CLIENT: old copy lost"
[[ -e "$C/proj/.claude/skills/lna-android-remote/SKILL.md" ]] && pass "CLIENT: skill linked where asked" || bad "CLIENT: skill link"

# 9. the SERVER accepted the key: install again asks nothing and reaches it
touch "$S/accepted"; git -C "$R" rev-parse --short=7 HEAD > "$S/commit"
run "$C" "" client install
expect "CLIENT install after acceptance: ready" 0 "SERVER srv answers: PONG" "same commit" "checked with" "this CLIENT is ready"
hasnt "CLIENT install again: asks nothing" "CLIENT \?" "$T/tty"
touch "$S/down"; run "$C" "" client check
expect "CLIENT check: a stopped lna-server (DOWN) is named" 1 "lna is not running there"
rm -f "$S/down"

# 10. check: changes nothing; a SERVER on another commit is reported
cf="$(sum "$R/lna.local.conf")"; kh="$(sum "$C/.ssh/known_hosts")"; n="$(git -C "$R" rev-list --count HEAD)"
echo 0000000 > "$S/commit"
run "$C" "" client check
expect "CLIENT check: exit 0, names the commit difference" 0 "SERVER runs 0000000"
expect "CLIENT check: the Claude skill's hook (from its frontmatter)" 0 "Claude skill hook: before a session's first Bash command, once: lna-client.sh update --hook"
same "CLIENT check: lna.local.conf unchanged" "$R/lna.local.conf" "$cf"
same "CLIENT check: known_hosts unchanged" "$C/.ssh/known_hosts" "$kh"
[[ "$(git -C "$R" rev-list --count HEAD)" == "$n" ]] && pass "CLIENT check: no commit" || bad "CLIENT check: committed"
EXTRA_ENV="LNA_PEER_NAME=otherpc" run "$C" "" client check
same "CLIENT check with other settings in the environment: lna.local.conf unchanged" "$R/lna.local.conf" "$cf"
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
mv "$R/keys/servers/srv.pub" "$T/srv.pub.keep"; rm -f "$R/lna.local.conf"
run "$C2" "srv
acct
pc2
n
" client install
expect "CLIENT, unknown SERVER, host key not confirmed: nothing pinned" 1 "host key not confirmed"
[[ ! -e "$C2/.ssh/known_hosts" ]] && pass "CLIENT: nothing pinned without a y" || bad "CLIENT: pinned without a y"
run "$C2" "y
$C2/.claude/skills
" client install
expect "CLIENT, unknown SERVER, host key confirmed: pinned and recorded" 0 "pinned as srv-lna" "keys/servers/srv.pub written" "this CLIENT is ready"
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
expect "CLIENT, SERVER reinstalled, file copied, y: pin replaced, the key file to copy" 1 "old pin for srv-lna removed" \
  "pinned as srv-lna" "copy keys/peers/pc2.pub into the SERVER's clone \\(keys/peers/\\), then on the SERVER run server/install.sh" \
  "server/install.sh add-peer pc2  and paste this line: ssh-ed25519 "
if grep -qF "$(echo "$HOSTKEY" | awk '{print $2}')" "$C2/.ssh/known_hosts"; then bad "CLIENT, SERVER reinstalled: the old key is still pinned"
else pass "CLIENT, SERVER reinstalled: the old key is no longer pinned"; fi
if grep -qF "srv-lna ssh-ed25519 $(echo "$REINST" | awk '{print $2}')" "$C2/.ssh/known_hosts"; then pass "CLIENT, SERVER reinstalled: the new key is pinned"
else bad "CLIENT, SERVER reinstalled: the new key is not in known_hosts"; fi
[[ -e "$C2/.ssh/lna_srv" ]] && pass "CLIENT, SERVER reinstalled: the same key pair is kept" || bad "CLIENT, SERVER reinstalled: key pair lost"
touch "$S/accepted"
run "$C2" "" client install
expect "CLIENT, SERVER reinstalled, key accepted there: ready" 0 "SERVER srv answers: PONG" "this CLIENT is ready"

# 12c. the SERVER got another host name and runs lna under another account (README, "When something
# changes"): its new keys/servers file is copied in and the old one deleted; LNA_SERVER_NAME and LNA_USER
# replace the saved answers; a new key pair for that name; keys/peers/pc2.pub replaced after a typed y
cp "$R/lna.local.conf" "$T/conf.keep"; cp "$R/keys/peers/pc2.pub" "$T/pc2.pub.keep"
mv "$R/keys/servers/srv.pub" "$T/srv.pub.keep2"; rm -f "$S/accepted"
echo "$REINST" | awk '{print $1, $2, "acct2@srvnew"}' > "$R/keys/servers/srvnew.pub"
EXTRA_ENV="LNA_SERVER_NAME=srvnew LNA_USER=acct2" run "$C2" "y
" client install
expect "CLIENT, SERVER renamed: a new key pair, pinned under the new name, the file to copy" 1 \
  "key: made $C2/.ssh/lna_srvnew" "keys/peers/pc2.pub written" "pinned as srvnew-lna" \
  "copy keys/peers/pc2.pub into the SERVER's clone"
has "CLIENT, SERVER renamed: asked before replacing keys/peers/pc2.pub" "keys/peers/pc2.pub holds ANOTHER key" "$T/tty"
has "CLIENT, SERVER renamed: lna.local.conf names the new SERVER" "^LNA_SERVER_NAME=srvnew$" "$R/lna.local.conf"
has "CLIENT, SERVER renamed: lna.local.conf has the new account" "^LNA_USER=acct2$" "$R/lna.local.conf"
[[ "$(awk '{print $2}' "$R/keys/peers/pc2.pub")" == "$(awk '{print $2}' "$C2/.ssh/lna_srvnew.pub")" ]] \
  && pass "CLIENT, SERVER renamed: keys/peers/pc2.pub holds the new key" || bad "CLIENT, SERVER renamed: keys/peers/pc2.pub"
touch "$S/accepted"
run "$C2" "" client install
expect "CLIENT, SERVER renamed, key accepted there: ready without the variables" 0 "SERVER srvnew answers: PONG" "this CLIENT is ready"
cp "$T/conf.keep" "$R/lna.local.conf"; cp "$T/pc2.pub.keep" "$R/keys/peers/pc2.pub"
rm -f "$R/keys/servers/srvnew.pub"; mv "$T/srv.pub.keep2" "$R/keys/servers/srv.pub"

# 13. clean: plan, then 'yes'; the key pair stays unless asked
run "$C2" "" client clean
expect "CLIENT clean: lists the plan" 0 "remove the link" "remove the pinned host key srv-lna" "server/install.sh remove-peer pc2" "nothing changed"
run "$C2" "yes
" client clean --apply
expect "CLIENT clean --apply" 0 "done +remove the link"
[[ ! -e "$C2/.local/bin/lna-client.sh" && ! -e "$C2/.claude/skills/lna-android-remote" ]] && pass "CLIENT clean: links gone" || bad "CLIENT clean: links left"
if grep -q "srv-lna" "$C2/.ssh/known_hosts" 2>/dev/null; then bad "CLIENT clean: pin left"; else pass "CLIENT clean: pin gone"; fi
[[ -e "$C2/.ssh/lna_srv" ]] && pass "CLIENT clean: key pair kept without --remove-key" || bad "CLIENT clean: key removed"
[[ -e "$R/client/lna-client.sh" && -e "$R/client/skills/lna-android-remote/SKILL.md" ]] && pass "CLIENT clean: the clone's files are untouched" || bad "CLIENT clean: removed repo files"

echo
if (( fails )); then echo "$fails failed"; exit 1; fi
echo "0 failed"
