#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# local-stack.sh: a whole Lanstoke on this machine, for developing and testing Lanstoke itself. The real
# lsk-client.sh of two simulated CLIENTs (a, b), the real lsk-ssh-gate, lsk-server.py and lsk-job; only sshd is
# replaced, by an `ssh` stand-in that runs the gate as a forced command would. lsk-server listens on a UNIX socket
# (LSK_SOCKET) and on no TCP port (code older than LSK_SOCKET: on a free 127.0.0.1 port behind its token, as that
# code always did). Nothing leaves this machine, and nothing outside the env's folder is used: not ~/.ssh,
# ~/.cache/lsk or ~/lsk, not a real SERVER.
#
#   local-stack.sh up [--ref <git-ref>] [--client-ref <git-ref>]   start it (silent when it is up already); --ref:
#                                   that commit's code (git archive) for the server side, and for the CLIENTs unless
#                                   --client-ref names another; default: this tree, live
#   local-stack.sh up --real [...]  the real mode (below): the real box, this machine's SDK, throwaway AVDs
#   local-stack.sh up --box [...]   the stub mode with the box on (LSK_SANDBOX=1, on this host's network)
#   local-stack.sh @a|@b <words...> lsk-client.sh <words...> as CLIENT a or b, in its own folder (the fixture
#                                   projects tiny, broken, slow, hang, compute, slowfail, tasks; in the real mode also
#                                   reference-app)
#   local-stack.sh status           one line: up or DOWN, the mode, the code, the folder
#   local-stack.sh restart [--ref <git-ref>|--live] [--client-ref <git-ref>|--client-live]
#                                   lsk-server again, on the same files (its jobs go on); with a ref, that code from
#                                   now on: an upgrade or a rollback over records the other code wrote
#   local-stack.sh down [--keep]    stop everything it started (in the real mode first the way Lanstoke stops its
#                                   AVDs and boxes); --keep leaves its files (logs, events, Gradle caches, AVDs)
#   local-stack.sh selftest         fresh envs of its own, the checks of the stack itself, then down: PASS/FAIL lines
#   local-stack.sh real-check [build] [two] [avd] [itest] [barrier] [--ref <git-ref>] [--keep] [--dry-run]
#                                   one run of the real mode in an env of its own (real-<id>): is the machine free,
#                                   up --real, the groups' checks, down (--keep: the env stays, with its Gradle caches
#                                   and throwaway AVD, for the next run). One line a check: PASS, FAIL or NOT RUN, and
#                                   what it proves; NOT RUN when the code under test lacks the feature (found by a
#                                   fixed text of it, never by commit) or the env cannot run it. --dry-run prints each
#                                   check, what it proves and the words it sends, and starts nothing. Exit 0: no FAIL;
#                                   1: a FAIL; 2: refused (not capped, too little disk); 4: NOT STARTED, the machine
#                                   is busy. Transcripts of every client call: <root>/real-<id>.check/
#   local-stack.sh compat-check [upgrade] [switch] [--from <git-ref>] [--to <git-ref>]
#                                   on the stub stack: a SERVER's code changed under its records (upgrade, rollback),
#                                   and CLIENTs and SERVER on different code (switch). Default: from main to this tree
#   local-stack.sh lint [--ref <git-ref>]   whether each fixed text the checks expect is in that code; for this tree,
#                                   also that the features found are the ones it should have (FEATURES_HERE)
#
# The stub mode (up): no box (LSK_SANDBOX=0), and an SDK of stubs: an emulator that knows no AVD (one a check
# names in server/sdk/stub-avds stays up as a sleep) and an adb that answers only for such a stub. status and avd
# list answer; sdk list and avd images refuse (no command-line tools). Gradle runs unboxed and with no resource cap,
# so `gradle` and `test` run only the fixture projects (their gradlew is a script, marked on line 2); anything else
# pushed is refused at the `ssh` stand-in. What it does not test: sshd itself (restrict, from=, its environment), a
# real network, the box, an SDK or AVD. With --ref, help names no commit (an archive is not a git checkout).
#
# The real mode (up --real, real-check): the same whole path, with the real box (LSK_SANDBOX=1, LSK_NETWORK=own:
# lsk-netd is the box's and each AVD's only way out), this machine's Android SDK (LSK_STACK_SDK, else ANDROID_HOME,
# else ~/Android/Sdk), bound read-only as Lanstoke binds it, LSK_SDK_AUTO_INSTALL=off, and an AVD folder of the
# env's own (ANDROID_AVD_HOME inside it) that holds only the throwaway AVDs Lanstoke's own `avd create` makes from
# images already installed. The machine's own AVDs are never listed, started or changed. Gradle runs boxed, so the
# reference app (server/tests/reference-app, recognised by its content, not its name) is accepted besides the
# fixtures; any other project is still refused. The stand-in refuses `sdk install`, an `avd create` whose image is
# not installed (both would write into the machine's SDK), and `update`.
#   It runs only inside a capped scope: a systemd scope named claude-capped-<kind>-..., which a resource wrapper
# (`capped <kind> <command>`) makes; every process the env starts stays in it, with its caps. `up --real` needs one;
# the reference app's builds need kind gradle or emu, and anything that boots an AVD (avd start, test) kind emu.
# Both run only while real-check runs for the env (it checks that the machine is free and takes the hold first):
# after a bare `up --real`, @a avd start, @a itest and @a build reference-app are refused at the stand-in.
# real-check also refuses to start while the holders tool (LSK_STACK_HOLD, default ~/.claude/tools/holders/hold)
# shows another session's AVD, device or build, or while an emulator or a Gradle build that is not the env's runs;
# it takes `hold take avd:<throwaway>` around the boots when it runs from a Claude session. LSK_STACK_SDK=stub gives
# the real mode the stub SDK (for testing the mode itself: the reference app and the AVD groups are NOT RUN).
#   What the real mode cannot prove, and only the real SERVER can: sshd's forced command, the SERVER's own hardware,
# load and memory, its installer, its home's filesystem (Lanstoke's folder here is under LSK_STACK_ROOT, and HOME of
# lsk-job is the env's, so the reach barrier's masks of ~/.ssh, ~/.cache and the like cover the env's home, not this
# account's), and local use first (LSK_HOLD=off: lsk-job would read the check's own hold as local use).
#   Groups: build (status and avd list with the SDK; the reference app built in the real box; artifact hashes; a
# Robolectric test fetching through lsk-netd; cancel during a build), two (CLIENTs a and b: queue=no, QUEUED, counts,
# a box each), avd (avd create of a throwaway AVD, start, what start records, avd list, stop, the stop's reason as
# its owner and another CLIENT see it), itest (itest of the reference app, device instrument, orchestrate, root,
# saved setups, dismiss-dialogs on a dialog the reference app's debug-only BlockActivity raises), barrier (S-10:
# status's probe, a box-side adb's forward and reverse to a socket of the env's own, refused, with nothing reaching
# it; inside the AVD's namespace, no socket under /run or /tmp: only stat and a connect to the env's own canary,
# never a session's socket).
# Say "tested in the local stack" (or "... in its real mode") for what passes here, never "ran on a SERVER".
#
# Settings (environment):
#   LSK_STACK_ID     the env's name (default: one per clone or worktree, from its path); selftest, real-check and
#                    compat-check use their own
#   LSK_STACK_ROOT   where envs live (default: $TMPDIR or /tmp, then lsk-stack-<uid>); a filesystem that keeps
#                    file modes (not NTFS), and short enough for the socket's path (107 bytes). Outside the default,
#                    up takes only a folder that is new or empty (it marks it, then takes it again); down deletes only
#                    an env folder with up's state/mode in it
#   LSK_STACK_SDK    the real mode's SDK (stub: the stub SDK); LSK_STACK_JAVA_HOME its box's JDK (default: the oldest
#                    17+ under /usr/lib/jvm); LSK_STACK_IMAGE real-check's system image (default: an installed
#                    google_apis x86_64 image, API 34 first); LSK_STACK_HOLD the holders tool
#   LSK_STACK_UNCAPPED=1  act as if outside any capped scope (it can only make the stack refuse; selftest uses it)
set -euo pipefail
ME="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
CLONE="$(cd "$(dirname "$0")/../.." && pwd)"
ID="${LSK_STACK_ID:-$(printf '%s' "$CLONE" | sha256sum | cut -c1-8)}"
DEFAULT_BASE="${TMPDIR:-/tmp}/lsk-stack-$(id -u)"
BASE="${LSK_STACK_ROOT:-$DEFAULT_BASE}"
BASE_MARK=".lsk-stack"                 # in a LSK_STACK_ROOT that up took: its envs are this script's
ADDR=192.0.2.10                       # the SERVER's address as the CLIENTs see it (documentation range: no host has it)
PEERS=(a b)
FAKE_KEY="AAAAC3NzaC1lZDI1NTE5AAAAIFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE"   # a host key's public half, made up
MARK="# lsk-stack fixture"
CAP_SCOPE="claude-capped-"            # the cgroup scope a capped wrapper runs a job in: claude-capped-<kind>-<pid>-<time>
HOLD_TOOL="${LSK_STACK_HOLD:-$HOME/.claude/tools/holders/hold}"
REF_SRC="$CLONE/server/tests/reference-app"
REF_X=(-x build -x .gradle -x .kotlin -x .lsk -x .idea -x .cxx -x local.properties -x '*.iml')   # a build's own files

say() { printf 'lsk-stack: %s\n' "$*" >&2; }
refuse() { say "REFUSE $*"; exit 2; }
set_id() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$ ]] || refuse "LSK_STACK_ID must be a plain name"
  ID="$1"; ROOT="$BASE/$ID"; SOCK="$ROOT/run/s"
}
set_id "$ID"

# ---- processes: only those of this env, found by what they carry, never by a name -----------------------
is_ours() {   # <pid>: a process the env started, by what it carries. Its environment's LSK_HOME, HOME or LSK_CONF is in
              # the env's folder (lsk-server, lsk-job and what they start; the CLIENTs, by env -i; a box's processes, whose
              # HOME bwrap sets), or it is bwrap, or a python3 running one of Lanstoke's lsk-* programs, with the env's
              # folder in its arguments (lsk-netd and bwrap carry PATH alone). Never by a working folder, never by a path
              # in any other program's arguments: a `tail -f` of the env's log, a shell in its folder are not the env's.
  local p="$1" a=() x
  { tr '\0' '\n' < "/proc/$p/environ"; } 2>/dev/null | awk -v r="$ROOT/" '
    index($0, "LSK_HOME=" r) == 1 || index($0, "HOME=" r) == 1 || index($0, "LSK_CONF=" r) == 1 { f = 1; exit }
    END { exit !f }' && return 0
  { mapfile -d '' -t a < "/proc/$p/cmdline"; } 2>/dev/null || return 1
  (( ${#a[@]} )) && [[ "${a[*]}" == *"$ROOT/"* ]] || return 1
  [[ "${a[0]##*/}" == bwrap ]] && return 0
  [[ "${a[0]##*/}" == python3* ]] || return 1
  for x in "${a[@]:1:3}"; do [[ "${x##*/}" == lsk-* ]] && return 0; done
  return 1
}
ours() {   # pids of this account's processes that belong to this env, never this script or its callers
  local pid skip=" " p="$BASHPID"
  while [[ -n "$p" && "$p" != 0 && "$p" != 1 ]]; do
    skip+="$p "; p="$(awk '/^PPid:/ { print $2 }' "/proc/$p/status" 2>/dev/null)"
  done
  for pid in $(pgrep -u "$(id -u)"); do [[ "$skip" == *" $pid "* ]] || ! is_ours "$pid" || echo "$pid"; done
  return 0
}
server_pid() {   # the env's lsk-server, if it runs
  local pid; pid="$(cat "$ROOT/state/server.pid" 2>/dev/null)" || return 1
  [[ -n "$pid" ]] && is_ours "$pid" && echo "$pid"
}
scope_kind() {   # [pid]: gradle, emu or light when that process runs inside a capped scope, else nothing
  [[ -n "${LSK_STACK_UNCAPPED:-}" ]] && return 0      # a seam that can only take a scope away (selftest: the refusals)
  { grep -o "${CAP_SCOPE}[a-z]*-" "/proc/${1:-$BASHPID}/cgroup" 2>/dev/null || true; } | head -1 | sed "s/^${CAP_SCOPE}//; s/-\$//"
}
ping_socket() {
  python3 -I -c '
import socket, sys
s = socket.socket(socket.AF_UNIX); s.settimeout(2); s.connect(sys.argv[1])
s.sendall(b"GET /ping HTTP/1.0\r\n\r\n"); sys.exit(0 if b"PONG" in s.recv(4096) + s.recv(4096) else 1)' "$SOCK" 2>/dev/null
}
ping_tcp() {
  python3 -I -c '
import http.client, sys
c = http.client.HTTPConnection("127.0.0.1", int(sys.argv[1]), timeout=2); c.request("GET", "/ping")
sys.exit(0 if b"PONG" in c.getresponse().read() else 1)' "$1" 2>/dev/null
}
answers() { local p; p="$(cat "$ROOT/state/port" 2>/dev/null)"; if [[ "$p" == 1 ]]; then ping_socket; else ping_tcp "$p"; fi; }
free_port() { python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
code_dir() { cat "$ROOT/state/code"; }
code_name() { cat "$ROOT/state/code.name"; }
client_dir() { cat "$ROOT/state/client.code" 2>/dev/null || code_dir; }
client_name() { cat "$ROOT/state/client.name" 2>/dev/null || code_name; }
mode() { cat "$ROOT/state/mode" 2>/dev/null || echo stub; }

# ---- code: this tree, or a commit's (git archive, into the env's code/, once) --------------------------
resolve() {   # <ref|live>: sets R_NAME and R_DIR
  if [[ "$1" == live ]]; then R_NAME=live; R_DIR="$CLONE"; return 0; fi
  local commit; commit="$(git -C "$CLONE" rev-parse --verify --quiet "$1^{commit}")" || refuse "no commit $1"
  R_NAME="${commit:0:7}"; R_DIR="$ROOT/code/$commit"
}
fetch_code() {   # <dir from resolve>
  [[ "$1" == "$CLONE" || -d "$1" ]] && return 0
  mkdir -p "$1.tmp" && git -C "$CLONE" archive "${1##*/}" | tar -x -C "$1.tmp" && mv "$1.tmp" "$1"
}
set_port() {   # the server code's way in: its UNIX socket (1 in state/port), or a free 127.0.0.1 port for code older
  if grep -q LSK_SOCKET "$(code_dir)/server/lsk-ssh-gate"; then echo 1; else free_port; fi > "$ROOT/state/port"
}

# ---- the folder and its files ---------------------------------------------------------------------------
base_ok() {   # up writes into the default root, or into a LSK_STACK_ROOT that is new, empty, or one it marked before
  local b d
  [[ "$BASE" == /* ]] || refuse "LSK_STACK_ROOT must be an absolute path"
  b="$(realpath -m "$BASE")"; d="$(realpath -m "$DEFAULT_BASE")"
  [[ "$b" == "$d" || "$b" == "$d"/* || ! -e "$BASE" || -f "$BASE/$BASE_MARK" ]] && return 0
  [[ -d "$BASE" && -z "$(ls -A "$BASE" 2>/dev/null)" ]] && return 0
  refuse "LSK_STACK_ROOT=$BASE holds files that are not the stack's: name a new or empty folder (up writes there and down deletes there)"
}
take_base() { base_ok; private_dir "$BASE"; : > "$BASE/$BASE_MARK"; }
base_tidy() {   # the root, once no env is left in it (its mark too)
  [[ -z "$(ls -A "$BASE" 2>/dev/null | grep -vxF "$BASE_MARK")" ]] || return 0
  rm -f "$BASE/$BASE_MARK"; rmdir "$BASE" 2>/dev/null || true
}
private_dir() {   # <dir>: a 0700 folder of this account's that keeps its mode (not a link, not NTFS)
  mkdir -p -m 700 "$1"
  [[ ! -L "$1" && -O "$1" ]] || refuse "$1 is a link or another account's"
  chmod 700 "$1"
  [[ "$(stat -c %a "$1")" == 700 ]] || refuse "$1: its filesystem does not keep file modes (NTFS?): set LSK_STACK_ROOT"
}

machine_sdk() {   # the real mode's SDK: LSK_STACK_SDK, ANDROID_HOME, ~/Android/Sdk (stub: the env's stub SDK)
  local s="${LSK_STACK_SDK:-${ANDROID_HOME:-$HOME/Android/Sdk}}"
  [[ "$s" == stub ]] && { echo stub; return 0; }
  [[ -x "$s/platform-tools/adb" && -x "$s/emulator/emulator" ]] || return 1
  realpath "$s"
}
jdk17() {   # the box's JDK in the real mode: LSK_STACK_JAVA_HOME, else the oldest 17+ under /usr/lib/jvm (the installer's
            # rule, without JAVA_HOME and /usr/bin/java, which may be older here)
  if [[ -n "${LSK_STACK_JAVA_HOME:-}" ]]; then realpath "$LSK_STACK_JAVA_HOME"; return 0; fi
  local d v best="" bv=999
  for d in /usr/lib/jvm/*/; do
    d="$(realpath "$d")"; [[ -x "$d/bin/javac" && -f "$d/release" ]] || continue
    v="$(sed -n 's/^JAVA_VERSION="\([0-9]*\).*/\1/p' "$d/release")"
    [[ "$v" =~ ^[0-9]+$ ]] && (( v >= 17 && v < bv )) && { best="$d"; bv="$v"; }
  done
  [[ -n "$best" ]] && echo "$best"
}

write_fakes() {   # <mode> <box: '' or shared>
  local mode="$1" box="$2" sdk="$ROOT/server/sdk" n=100 p
  mkdir -p "$ROOT/bin" "$ROOT/log" "$ROOT/state"; private_dir "$ROOT/run"   # lsk-server's socket folder: 0700
  # ssh: what sshd and an authorized_keys line (command="lsk-ssh-gate <peer>") would do, for this env only
  cat > "$ROOT/bin/ssh" <<EOF
#!/usr/bin/env bash
ROOT="$ROOT"; ADDR="$ADDR"; FAKE_KEY="$FAKE_KEY"
EOF
  cat >> "$ROOT/bin/ssh" <<'EOF'
log() { printf '%s %s\n' "$(date +%T)" "$*" >> "$ROOT/log/ssh.log"; }
deny() { log "DENY $1"; echo "ssh (lsk-stack): $1" >&2; exit 255; }
key=""; user=""; alias=""; known=""; ctl=""; args=("$@"); i=0
opt() {
  case "$1" in
    HostKeyAlias=*) alias="${1#*=}";;
    UserKnownHostsFile=*) known="${1#*=}";;
    IdentitiesOnly=*|BatchMode=*|ConnectTimeout=*|StrictHostKeyChecking=*|ServerAlive*=*|Control*=*) ;;
    *) deny "an -o option this stand-in does not know: $1";;
  esac
}
while (( i < ${#args[@]} )); do
  a="${args[i]}"
  case "$a" in
    -i) key="${args[i+1]:-}"; i=$((i + 2));;
    -l) user="${args[i+1]:-}"; i=$((i + 2));;
    -o) opt "${args[i+1]:-}"; i=$((i + 2));;
    -o?*) opt "${a#-o}"; i=$((i + 1));;
    -O) ctl="${args[i+1]:-}"; i=$((i + 2));;
    -[46TtnqxakNCAs]) i=$((i + 1));;
    --) i=$((i + 1)); break;;
    -*) deny "an option this stand-in does not know: $a";;
    *) break;;
  esac
done
host="${args[i]:-}"; i=$((i + 1))
[[ "$host" == *@* ]] && { user="${host%@*}"; host="${host#*@}"; }
if [[ -n "$ctl" ]]; then           # no shared connection is ever open here: as ssh says when there is none
  log "-O $ctl $host"; echo "Control socket connect: No such file or directory" >&2; exit 255
fi
[[ "$host" == "$ADDR" ]] || deny "connect to host $host port 22: no route (lsk-stack answers only at $ADDR)"
[[ "$alias" == lsk-stack && -n "$known" ]] \
  && ssh-keygen -F lsk-stack -f "$known" 2>/dev/null | grep -q "ssh-ed25519 $FAKE_KEY" || deny "Host key verification failed."
peer="$(awk -v k="$key" '$1 == k { print $2 }' "$ROOT/state/keys")"; cip="$(awk -v k="$key" '$1 == k { print $3 }' "$ROOT/state/keys")"
[[ "$user" == stack && -n "$peer" ]] || deny "$user@$host: Permission denied (publickey)"
cmd="${args[*]:i}"
[[ -n "$cmd" ]] || deny "no command: this key's line runs only lsk-ssh-gate"
log "peer=$peer $cmd"
read -ra w <<<"$cmd"                # read: no glob expansion of a word like *
if ! said="$("$ROOT/bin/stack-admit" "$peer" "${w[@]}")"; then
  log "DENY $said"; echo "$said"; exit 2
fi
port="$(cat "$ROOT/state/port")"; sock=(); [[ "$port" == 1 ]] && sock=(LSK_SOCKET="$ROOT/run/s")
cd "$ROOT/server/home"
exec env -i HOME="$ROOT/server/home" PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 USER="$(id -un)" \
  LSK_HOME="$ROOT/server/lsk" LSK_CONF="$ROOT/server/lsk.conf" "${sock[@]}" LSK_PORT="$port" \
  SSH_ORIGINAL_COMMAND="$cmd" SSH_CLIENT="$cip 50000 22" SSH_CONNECTION="$cip 50000 $ADDR 22" \
  python3 -I -B "$(cat "$ROOT/state/code")/server/lsk-ssh-gate" "$peer"
EOF
  # stack-admit <peer> <words...>: what the env lets reach the gate (exit 0), else one REFUSE line (exit 2)
  cat > "$ROOT/bin/stack-admit" <<EOF
#!/usr/bin/env bash
ROOT="$ROOT"; MARK="$MARK"; CAP_SCOPE="$CAP_SCOPE"; REF_X=(${REF_X[*]@Q})
EOF
  cat >> "$ROOT/bin/stack-admit" <<'EOF'
peer="$1"; shift; w=("$@")
mode="$(cat "$ROOT/state/mode")"; sdkkind="${ADMIT_SDK_KIND:-$(cat "$ROOT/state/sdk.kind")}"; sdk="$(cat "$ROOT/state/sdk")"
no() { echo "REFUSE lsk-stack: $*"; exit 2; }
kind() {   # the capped scope lsk-server runs in (every job runs there too): gradle, emu, light, or none
  local pid; pid="$(cat "$ROOT/state/server.pid" 2>/dev/null)"
  [[ -n "${ADMIT_KIND:-}" ]] && { echo "$ADMIT_KIND"; return; }
  grep -o "${CAP_SCOPE}[a-z]*-" "/proc/$pid/cgroup" 2>/dev/null | head -1 | sed "s/^${CAP_SCOPE}//; s/-\$//"
}
fixture() { [[ "$(sed -n 2p "$1/gradlew" 2>/dev/null)" == "$MARK"* ]]; }
under_check() {   # local-stack.sh real-check runs for this env now: it checked that the machine is free, holds the AVD
  [[ -n "${ADMIT_UNDER_CHECK:-}" ]] && { [[ "$ADMIT_UNDER_CHECK" == 1 ]]; return; }
  local pid; pid="$(cat "$ROOT/state/real-check" 2>/dev/null)"
  [[ "$pid" =~ ^[0-9]+$ ]] && { tr '\0' ' ' < "/proc/$pid/cmdline"; } 2>/dev/null | grep -q "local-stack.sh real-check"
}
refapp() { [[ -d "$ROOT/refapp" ]] && diff -rq "${REF_X[@]}" "$ROOT/refapp" "$1" >/dev/null 2>&1; }
boots=""
i=0                                        # the job's word: the first, or the one after the gate's prefixes, v=<n> (the
[[ "${w[i]:-}" =~ ^v=[0-9]+$ ]] && i=$((i + 1))   # CLIENT's protocol number, ROADMAP Step 2d) then stream; any later
[[ "${w[i]:-}" == stream ]] && i=$((i + 1))       # word is the job's argument (a Gradle task named test boots nothing)
case "${w[i]:-}" in
  update) no "update is not for the local stack (it would move a clone)";;
  gradle|test)
    [[ "${w[i]}" == test ]] && boots=1
    p="$ROOT/server/lsk/ws/$peer/${w[i+1]:-}"
    if [[ -n "${w[i+1]:-}" && "${w[i+1]}" != */* && -f "$p/gradlew" ]] && ! fixture "$p"; then   # (no such project: lsk-job says so)
      if [[ "$mode" == real ]] && refapp "$p"; then
        [[ "$sdkkind" == machine ]] || no "${w[i+1]}: the reference app builds only with this machine's SDK (the env has the stub SDK)"
        [[ "$(kind)" =~ ^(gradle|emu)$ ]] || no "${w[i+1]}: a real Gradle build runs only while the stack is up inside a capped gradle or emu scope (it is in: $(kind || true))"
        under_check || no "${w[i+1]}: a real Gradle build runs here only under local-stack.sh real-check, which first checks that the machine is free"
      else
        [[ "$mode" == real && "${w[i+1]}" == reference-app && -d "$ROOT/refapp" ]] \
          && no "reference-app differs from the reference app this env accepts: $(diff -rq "${REF_X[@]}" "$ROOT/refapp" "$p" 2>&1 | head -3 | sed "s#$ROOT/##g" | tr '\n' ';')"
        no "${w[i+1]} is not one of its fixture projects$([[ "$mode" == real ]] && echo " or the reference app") (Gradle runs here $([[ "$mode" == real ]] && echo "on this machine's own resources" || echo "with no box and no resource cap"))"
      fi
    fi;;
  sdk) [[ "$mode" == real && "${w[i+1]:-}" == install ]] && no "sdk install would write into this machine's SDK; install by hand, outside the stack";;
  avd)
    case "${w[i+1]:-}" in
      start|wipe|uninstall) boots=1;;
      create) img="${w[i+3]:-}"
        [[ "$mode" != real || "$sdkkind" != machine || ( "$img" =~ ^system-images/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ \
           && -f "$sdk/$img/system.img" && -f "$sdk/$img/source.properties" ) ]] \
          || no "avd create: $img is not installed in this machine's SDK, and the stack never downloads into it";;
    esac;;
esac
if [[ -n "$boots" && "$mode" == real && "$sdkkind" == machine ]]; then
  [[ "$(kind)" == emu ]] || no "an AVD boots only while the stack is up inside a capped emu scope (it is in: $(kind || echo none))"
  under_check || no "an AVD boots here only under local-stack.sh real-check, which first checks that the machine is free and takes the hold"
fi
exit 0
EOF
  # ssh-keyscan, nc: only the env's address answers, with the pinned key. ip: no LAN, so no scan ever runs.
  printf '#!/usr/bin/env bash\necho "$(date +%%T) keyscan $*" >> "%s/log/ssh.log"\n[[ "${@: -1}" == %s ]] && echo "%s ssh-ed25519 %s"\nexit 0\n' \
    "$ROOT" "$ADDR" "$ADDR" "$FAKE_KEY" > "$ROOT/bin/ssh-keyscan"
  printf '#!/usr/bin/env bash\necho "$(date +%%T) nc $*" >> "%s/log/ssh.log"\n[[ " $* " == *" %s "* ]]\n' "$ROOT" "$ADDR" > "$ROOT/bin/nc"
  printf '#!/usr/bin/env bash\necho "$(date +%%T) TRIPWIRE ip $*" >> "%s/log/ssh.log"\n' "$ROOT" > "$ROOT/bin/ip"
  # getent: the env's address is its own name (LSK_MDNS); any other name would be a lookup on the real network
  printf '#!/usr/bin/env bash\n[[ "$1 ${2:-}" == "ahostsv4 %s" ]] && { echo "%s STREAM %s"; exit 0; }\necho "$(date +%%T) TRIPWIRE getent $*" >> "%s/log/ssh.log"\nexit 2\n' \
    "$ADDR" "$ADDR" "$ADDR" "$ROOT" > "$ROOT/bin/getent"
  chmod 755 "$ROOT/bin/"*
  : > "$ROOT/state/keys"
  for p in "${PEERS[@]}"; do
    n=$((n + 1))
    mkdir -p "$ROOT/peer/$p/home/.ssh" "$ROOT/peer/$p/work"
    echo "lsk-stack ssh-ed25519 $FAKE_KEY" > "$ROOT/peer/$p/home/.ssh/known_hosts"
    # the key's path is what the stand-in knows a CLIENT by; no key file exists (no key is ever made)
    echo "$ROOT/peer/$p/home/.ssh/lsk_stack $p 192.0.2.$n" >> "$ROOT/state/keys"
    printf 'LSK_SERVER_NAME=lsk-stack\nLSK_ALIAS=lsk-stack\nLSK_USER=stack\nLSK_MDNS=%s\nLSK_SSH_KEY=~/.ssh/lsk_stack\n' "$ADDR" \
      > "$ROOT/peer/$p/client.conf"
    fixtures "$ROOT/peer/$p/work"
  done
  mkdir -p "$ROOT/server/home" "$ROOT/server/lsk" "$ROOT/server/boxtmp" "$ROOT/server/avd" \
           "$sdk/emulator" "$sdk/platform-tools"
  # an SDK of stubs (not the smoke test's fake SDK): an emulator that knows only the AVDs a check names in
  # stub-avds, kept up as a sleep (with the emulator's arguments), and an adb that answers for such a stub alone.
  cat > "$sdk/emulator/emulator" <<'EOF'
#!/usr/bin/env bash
D="$(cd "$(dirname "$0")/.." && pwd)"
[[ "$*" == -list-avds ]] && { cat "$D/stub-avds" 2>/dev/null; exit 0; }
avd=""; port=""; prev=""
for a in "$@"; do case "$prev" in -avd) avd="$a";; -port) port="$a";; esac; prev="$a"; done
if [[ -n "$avd" && "$port" =~ ^[0-9]+$ ]] && grep -qxF "$avd" "$D/stub-avds" 2>/dev/null; then
  mkdir -p "$D/run"; echo $$ > "$D/run/$port.pid"
  echo "INFO    | Increasing RAM size to 2560MB"           # as an emulator logs it when it raises a phone's RAM
  # a sleep that keeps the emulator's command line (-avd <name>), as a real emulator's process shows it
  exec /usr/bin/python3 -I -c 'import time; time.sleep(100000)' "$@"
fi
echo "lsk-stack: no AVD here (emulator $*)" >&2; exit 1
EOF
  cat > "$sdk/platform-tools/adb" <<'EOF'
#!/usr/bin/env bash
D="$(cd "$(dirname "$0")/.." && pwd)"; serial=""
[[ "${1:-}" == -s ]] && { serial="${2:-}"; shift 2; }
up() { local f; for f in "$D"/run/*.pid; do [[ -e "$f" ]] && kill -0 "$(cat "$f")" 2>/dev/null && echo "emulator-$(basename "$f" .pid)"; done; return 0; }
case "$*" in
  devices|*" devices") echo "List of devices attached"; for s in $(up); do printf '%s\tdevice\n' "$s"; done; echo; exit 0;;
  start-server|kill-server) exit 0;;
esac
[[ -n "$serial" && " $(up | tr '\n' ' ') " == *" $serial "* ]] || { echo "lsk-stack: no device here (adb $*)" >&2; exit 1; }
case "$*" in
  get-state) echo device;;
  "shell getprop sys.boot_completed") echo 1;;
  "shell getprop ro.build.version.sdk") echo 34;;
  "shell id") echo "uid=2000(shell) gid=2000(shell) groups=2000(shell)";;
  "emu kill") kill "$(cat "$D/run/${serial#emulator-}.pid")" 2>/dev/null; echo OK;;
  shell\ *|logcat\ *|exec-out\ *) exit 0;;      # any other guest request: done, nothing to say (no app, no screen)
  *) echo "lsk-stack: the stub adb does not do: adb $*" >&2; exit 1;;
esac
EOF
  chmod 755 "$sdk/emulator/emulator" "$sdk/platform-tools/adb"
  if [[ "$mode" == real ]]; then
    cat > "$ROOT/server/lsk.conf" <<EOF
ANDROID_HOME=$(cat "$ROOT/state/sdk")
ANDROID_AVD_HOME=$ROOT/server/avd
LSK_BOX_TMP_ROOT=$ROOT/server/boxtmp
LSK_JAVA_HOME=$(cat "$ROOT/state/jdk")
LSK_SANDBOX=1
LSK_NETWORK=own
LSK_HOLD=off
LSK_REMOTE_UPDATE=off
LSK_SDK_AUTO_INSTALL=off
LSK_AVD_CREATE=on
LSK_AVD_CREATE_MAX=2
LSK_AVD_MIN_FREE_GB=10
LSK_MAX_EMUS=1
LSK_MAX_GRADLE=1
LSK_QUEUE_MIN=5
LSK_EMU_IDLE_MIN=120
LSK_BOX_IDLE_MIN=120
EOF
    # the reference app as this tree has it, without a build's files: what the stand-in accepts as the reference app
    rm -rf "$ROOT/refapp.tmp" && mkdir -p "$ROOT/refapp.tmp"
    tar -C "$REF_SRC" --exclude=build --exclude=.gradle --exclude=.kotlin --exclude=.lsk --exclude=.idea --exclude=.cxx \
      --exclude=local.properties --exclude='*.iml' -cf - . | tar -x -C "$ROOT/refapp.tmp"
    rm -rf "$ROOT/refapp" && mv "$ROOT/refapp.tmp" "$ROOT/refapp"
  else
    # the stub stack's jobs take no CPU, memory or time: no admission counts this machine's load or memory for them
    # (LSK_CPUS_PER_AVD=0, the MB keys at 1), or two runs side by side refuse each other's builds
    cat > "$ROOT/server/lsk.conf" <<EOF
ANDROID_HOME=$sdk
ANDROID_AVD_HOME=$ROOT/server/avd
LSK_BOX_TMP_ROOT=$ROOT/server/boxtmp
LSK_SANDBOX=$([[ -n "$box" ]] && echo 1 || echo 0)
LSK_NETWORK=shared
LSK_HOLD=off
LSK_REMOTE_UPDATE=off
LSK_AVD_CREATE=off
LSK_QUEUE_MIN=0
LSK_MAX_GRADLE=4
LSK_GRADLE_MIN_MB=1
LSK_EMU_MIN_MB=1
LSK_EMU_OVERHEAD_MB=1
LSK_EMU_SETTLE_S=0
LSK_CPUS_PER_AVD=0
LSK_EMU_IDLE_MIN=100000
EOF
    [[ -n "$box" ]] && echo "LSK_JAVA_HOME=$(cat "$ROOT/state/jdk")" >> "$ROOT/server/lsk.conf"
  fi
  return 0
}

stub_avd() {   # <name>: an AVD the stub emulator knows (a folder with a config.ini, as avdmanager would make)
  local d="$ROOT/server/avd/$1.avd"
  mkdir -p "$d"
  grep -qxF "$1" "$ROOT/server/sdk/stub-avds" 2>/dev/null || echo "$1" >> "$ROOT/server/sdk/stub-avds"
  printf 'avd.ini.encoding=UTF-8\npath=%s\ntarget=android-34\n' "$d" > "$ROOT/server/avd/$1.ini"
  printf 'image.sysdir.1=system-images/android-34/google_apis/x86_64/\nhw.device.name=pixel_4\nhw.ramSize=1024\nhw.lcd.width=1080\nhw.lcd.height=2280\nhw.lcd.density=440\n' \
    > "$d/config.ini"
}

fixtures() {   # <work dir>: the fixture projects, each only where it is missing (a session may change one)
  local w="$1"
  if [[ ! -d "$w/tiny" ]]; then
    mkdir -p "$w/tiny/app"
    echo 'rootProject.name = "tiny"' > "$w/tiny/settings.gradle.kts"
    printf '#!/usr/bin/env bash\n%s: a build that passes and makes one APK (a script: no Gradle, no SDK)\n' "$MARK" > "$w/tiny/gradlew"
    cat >> "$w/tiny/gradlew" <<'EOF'
for t in preBuild compileDebugKotlin dexBuilderDebug packageDebug assembleDebug; do echo "> Task :app:$t"; done
mkdir -p app/build/outputs/apk/debug
printf 'lsk-stack fixture APK, built with: %s\n' "$*" > app/build/outputs/apk/debug/app-debug.apk
echo
echo "BUILD SUCCESSFUL in 1s"
echo "5 actionable tasks: 5 executed"
EOF
  fi
  if [[ ! -d "$w/slow" ]]; then
    mkdir -p "$w/slow/app"
    echo 'rootProject.name = "slow"' > "$w/slow/settings.gradle.kts"
    printf '#!/usr/bin/env bash\n%s: a build that takes -Psleep=<s> seconds (default 30), a task line each second\n' "$MARK" > "$w/slow/gradlew"
    cat >> "$w/slow/gradlew" <<'EOF'
n=30; for a in "$@"; do [[ "$a" =~ ^-Psleep=([0-9]+)$ ]] && n="${BASH_REMATCH[1]}"; done
for ((i = 1; i <= n; i++)); do echo "> Task :app:slowStep$i"; sleep 1; done
echo
echo "BUILD SUCCESSFUL in ${n}s"
EOF
  fi
  if [[ ! -d "$w/broken" ]]; then
    mkdir -p "$w/broken/app/src/main/java"
    echo 'rootProject.name = "broken"' > "$w/broken/settings.gradle.kts"
    printf '#!/usr/bin/env bash\n%s: a build that fails with two Kotlin errors\n' "$MARK" > "$w/broken/gradlew"
    cat >> "$w/broken/gradlew" <<'EOF'
echo "> Task :app:preBuild"
echo "> Task :app:compileDebugKotlin FAILED"
src="file://$PWD/app/src/main/java/Main.kt"
echo "e: $src:3:5 Unresolved reference 'missingCall'." >&2
echo "e: $src:7:12 Type mismatch: inferred type is String but Int was expected." >&2
{ echo; echo "FAILURE: Build failed with an exception."; echo; echo "* What went wrong:"
  echo "Execution failed for task ':app:compileDebugKotlin'."; } >&2
echo
echo "BUILD FAILED in 1s"
exit 1
EOF
  fi
  if [[ ! -d "$w/hang" ]]; then          # W-1: a build that hangs at configuration: no output, CPU or writes
    mkdir -p "$w/hang"; echo 'rootProject.name = "hang"' > "$w/hang/settings.gradle.kts"
    printf '#!/usr/bin/env bash\n%s: a build that hangs at configuration\necho "> Configure project :app"\nexec sleep 600\n' \
      "$MARK" > "$w/hang/gradlew"
  fi
  if [[ ! -d "$w/compute" ]]; then       # W-1: a build that computes for 8 s and says nothing meanwhile
    mkdir -p "$w/compute"; echo 'rootProject.name = "compute"' > "$w/compute/settings.gradle.kts"
    printf '#!/usr/bin/env bash\n%s: a build that computes silently for 8 s\n%s\n' "$MARK" \
      'echo "> Task :app:compileDebugKotlin"; end=$((SECONDS + 8)); while (( SECONDS < end )); do :; done; echo "BUILD SUCCESSFUL in 8s"' \
      > "$w/compute/gradlew"
  fi
  if [[ ! -d "$w/tasks" ]]; then         # M-3: a build of 2,000 tasks in about 4 s (watch: at most 20 lines for it)
    mkdir -p "$w/tasks"; echo 'rootProject.name = "tasks"' > "$w/tasks/settings.gradle.kts"
    printf '#!/usr/bin/env bash\n%s: a build of 2,000 tasks in about 4 s\n%s\n' "$MARK" \
      'for ((i = 1; i <= 2000; i++)); do echo "> Task :app:t$i"; (( i % 100 )) || sleep 0.2; done; echo "BUILD SUCCESSFUL in 4s"' \
      > "$w/tasks/gradlew"
  fi
  if [[ ! -d "$w/slowfail" ]]; then      # a build that fails after 8 s: its RESULT comes while lsk-server is stopped
    mkdir -p "$w/slowfail"; echo 'rootProject.name = "slowfail"' > "$w/slowfail/settings.gradle.kts"
    printf '#!/usr/bin/env bash\n%s: a build that fails after 8 s\n%s\n' "$MARK" \
      'echo "> Task :app:preBuild"; sleep 8; echo "> Task :app:compileDebugKotlin FAILED"; echo "BUILD FAILED in 8s"; exit 1' \
      > "$w/slowfail/gradlew"
  fi
  chmod 755 "$w"/*/gradlew
}

# ---- up, down, restart, status --------------------------------------------------------------------------
start_server() {
  local code port pid sock=()
  code="$(code_dir)"; port="$(cat "$ROOT/state/port")"
  [[ "$port" == 1 ]] && sock=(LSK_SOCKET="$SOCK")
  rm -f "$ROOT/state/server.pid"
  (cd "$ROOT/server/home" && exec env -i HOME="$ROOT/server/home" PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
     USER="$(id -un)" LSK_HOME="$ROOT/server/lsk" LSK_CONF="$ROOT/server/lsk.conf" "${sock[@]}" LSK_PORT="$port" \
     ${QUIET_S:+LSK_WATCH_QUIET_S=$QUIET_S} ${BEAT_S:+LSK_BEAT_S=$BEAT_S} setsid python3 -I -B "$code/server/lsk-server.py" >> "$ROOT/log/server.out" 2>&1 < /dev/null) &
  pid=$!
  echo "$pid" > "$ROOT/state/server.pid"
  for _ in $(seq 1 50); do answers && return 0; kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
  say "DOWN lsk-server did not start: $(tail -2 "$ROOT/log/server.out" | tr '\n' ' ')"
  exit 3
}

lsk_job_as() {   # <peer> <words...>: lsk-job itself, as that CLIENT (local: the SERVER's user), with the env's settings
  local peer="$1"; shift
  (cd "$ROOT/server/home" && env -i HOME="$ROOT/server/home" PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
     USER="$(id -un)" LSK_HOME="$ROOT/server/lsk" LSK_CONF="$ROOT/server/lsk.conf" LSK_PEER="$peer" LSK_WHO="$peer@lsk-stack" \
     timeout 120 python3 -I -B "$(code_dir)/server/lsk-job" "$@")
}
record_ours() {   # <AVD record>: its pid is a process of this env (is_ours) that started when the record says it did:
                  # never a pid that another program took over since (avd stop of code before S-5 would signal it)
  local pid st
  read -r pid st < <(python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); print(d.get("pid", ""), d.get("started", ""))' "$1" 2>/dev/null) || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] && is_ours "$pid" || return 1
  [[ -z "$st" ]] && return 0
  python3 -I -c '
import os, sys
pid, rec = sys.argv[1], float(sys.argv[2])
ticks = int(open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()[19])
btime = next(int(l.split()[1]) for l in open("/proc/stat") if l.startswith("btime "))
sys.exit(0 if abs(btime + ticks / os.sysconf("SC_CLK_TCK") - rec) < 30 else 1)' "$pid" "$st" 2>/dev/null
}
stop_lanstoke() {   # what Lanstoke started for the env, stopped the way it stops them: each AVD, then each box
  local f p
  [[ -f "$ROOT/state/code" && -d "$(code_dir)/server" ]] || return 0
  for f in "$ROOT"/server/lsk/emus/*.json; do      # a record whose pid is not the env's AVD now: nothing to stop
    if [[ -e "$f" ]] && record_ours "$f"; then lsk_job_as local avd stop "$(basename "$f" .json)" >/dev/null 2>&1 || true; fi
  done
  for p in "${PEERS[@]}"; do
    if [[ -S "$ROOT/server/lsk/box/$p/box.sock" ]]; then lsk_job_as "$p" box stop >/dev/null 2>&1 || true; fi
  done
  return 0
}
stop_server() {   # lsk-server only (its jobs go on). CONT after TERM: a stopped (SIGSTOP) one keeps the TERM pending
  local pid
  pid="$(server_pid)" && { kill "$pid" 2>/dev/null || true; kill -CONT "$pid" 2>/dev/null || true
                           for _ in $(seq 1 25); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done; }
  return 0
}
restart_server() {   # lsk-server again (its jobs go on); QUIET_S, BEAT_S: LSK_WATCH_QUIET_S, LSK_BEAT_S in its environment
  stop_server; start_server
}
stop_all() {   # lsk-server, its jobs (each in a session of its own) and every process of this env
  local pid f
  stop_lanstoke
  stop_server
  pid="$(cat "$ROOT/state/canary.pid" 2>/dev/null || true)"     # real-check's canary: by its recorded pid, if still that program
  if [[ "$pid" =~ ^[0-9]+$ ]] && { tr '\0' ' ' < "/proc/$pid/cmdline"; } 2>/dev/null | grep -qF "$ROOT/canary/rev.sock"; then
    kill "$pid" 2>/dev/null || true
  fi
  for f in "$ROOT"/server/lsk/jobs/*.json; do
    [[ -e "$f" ]] || continue
    pid="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' "$f" 2>/dev/null)" || continue
    if is_ours "$pid"; then kill -9 -- "-$pid" 2>/dev/null || true; fi    # (set -e: a group already gone stops nothing)
  done
  for _ in 1 2 3; do           # a namespace's processes go with its init; one more pass for what a dying parent left
    pid="$(ours)"; [[ -n "$pid" ]] || break
    kill -9 $pid 2>/dev/null || true; sleep 0.5
  done
  rm -f "$ROOT/state/server.pid"
}

cmd_up() {
  local mode=stub ref="" cref="" box="" sdk="" kind
  while (( $# )); do
    case "$1" in
      --real) mode=real; shift;;
      --box) box=shared; shift;;               # the stub mode with the box on, on this host's network (compat-check)
      --ref) ref="${2:?usage: up --ref <git-ref>}"; shift 2;;
      --client-ref) cref="${2:?usage: up --client-ref <git-ref>}"; shift 2;;
      *) refuse "usage: up [--real] [--ref <git-ref>] [--client-ref <git-ref>]";;
    esac
  done
  resolve "${ref:-live}"; local sname="$R_NAME" sdir="$R_DIR"
  resolve "${cref:-${ref:-live}}"; local cname="$R_NAME" cdir="$R_DIR"
  if server_pid >/dev/null; then
    [[ "$(code_name)" == "$sname" && "$(client_name)" == "$cname" && "$(mode)" == "$mode" ]] \
      || refuse "up already: mode=$(mode) code=$(code_name) client=$(client_name); local-stack.sh down first, or restart --ref"
    return 0
  fi
  if [[ "$mode" == real ]]; then
    kind="$(scope_kind)"
    [[ -n "$kind" ]] || refuse "up --real runs only inside a capped scope (capped emu|gradle|light <command>): every job of the env runs in lsk-server's scope"
    sdk="$(machine_sdk)" || refuse "no Android SDK with adb and the emulator at ${LSK_STACK_SDK:-${ANDROID_HOME:-$HOME/Android/Sdk}} (LSK_STACK_SDK)"
    [[ -n "$(jdk17)" ]] || refuse "no JDK 17 or newer under /usr/lib/jvm for the box (LSK_STACK_JAVA_HOME)"
  fi
  (( ${#SOCK} <= 107 )) || refuse "the socket's path is ${#SOCK} bytes, over 107: set LSK_STACK_ROOT to a shorter folder"
  take_base
  [[ ! -e "$ROOT" || -f "$ROOT/state/mode" || -z "$(ls -A "$ROOT" 2>/dev/null)" ]] \
    || refuse "$ROOT holds files but no state/mode: not an env of this script's; left as is"
  private_dir "$ROOT"
  [[ ! -f "$ROOT/state/mode" || "$(mode)" == "$mode" ]] \
    || refuse "$ROOT holds a $(mode) env (kept); local-stack.sh down first"
  mkdir -p "$ROOT/state"
  echo "$mode" > "$ROOT/state/mode"           # first: down deletes only a folder that has it
  fetch_code "$sdir"; fetch_code "$cdir"
  [[ -f "$sdir/server/lsk-ssh-gate" && -f "$cdir/client/lsk-client.sh" ]] || refuse "$sname or $cname has no Lanstoke code"
  if [[ "$mode" == real ]]; then
    if [[ "$sdk" == stub ]]; then echo "$ROOT/server/sdk" > "$ROOT/state/sdk"; echo stub > "$ROOT/state/sdk.kind"
    else echo "$sdk" > "$ROOT/state/sdk"; echo machine > "$ROOT/state/sdk.kind"; fi
  else
    echo "$ROOT/server/sdk" > "$ROOT/state/sdk"; echo stub > "$ROOT/state/sdk.kind"
  fi
  [[ "$mode" == real || -n "$box" ]] && { jdk17 > "$ROOT/state/jdk" || refuse "no JDK 17 or newer under /usr/lib/jvm"; }
  echo "$box" > "$ROOT/state/box"
  write_fakes "$mode" "$box"
  echo "$sdir" > "$ROOT/state/code"; echo "$sname" > "$ROOT/state/code.name"
  echo "$cdir" > "$ROOT/state/client.code"; echo "$cname" > "$ROOT/state/client.name"
  set_port
  start_server
  say "up id=$ID mode=$mode$([[ -n "$box" ]] && echo "+box") code=$sname client=$cname dir=$ROOT$([[ "$(cat "$ROOT/state/port")" != 1 ]] && echo " port=127.0.0.1:$(cat "$ROOT/state/port")")"
}

cmd_restart() {
  local ref="" cref=""
  while (( $# )); do
    case "$1" in
      --ref) ref="${2:?usage: restart --ref <git-ref>}"; shift 2;;
      --live) ref=live; shift;;
      --client-ref) cref="${2:?usage: restart --client-ref <git-ref>}"; shift 2;;
      --client-live) cref=live; shift;;
      *) refuse "usage: restart [--ref <git-ref>|--live] [--client-ref <git-ref>|--client-live]";;
    esac
  done
  [[ -f "$ROOT/state/code" ]] || { echo "DOWN lsk-stack $ID: local-stack.sh up"; exit 3; }
  stop_server                                       # its jobs go on
  if [[ -n "$ref" ]]; then
    resolve "$ref"; fetch_code "$R_DIR"; echo "$R_DIR" > "$ROOT/state/code"; echo "$R_NAME" > "$ROOT/state/code.name"
  fi
  if [[ -n "$cref" ]]; then
    resolve "$cref"; fetch_code "$R_DIR"; echo "$R_DIR" > "$ROOT/state/client.code"; echo "$R_NAME" > "$ROOT/state/client.name"
  fi
  set_port
  start_server
  say "restarted id=$ID code=$(code_name) client=$(client_name)"
}

cmd_down() {
  [[ -d "$ROOT" ]] || return 0
  if [[ ! -f "$ROOT/state/mode" ]]; then           # not up's: an empty folder goes, anything else stays as it is
    rmdir "$ROOT" 2>/dev/null && { base_tidy; say "down"; return 0; }
    refuse "$ROOT has no state/mode: not an env of this script's; left as is"
  fi
  stop_all
  if [[ "${1:-}" == --keep ]]; then say "down kept=$ROOT"
  else
    chmod -R u+rwX "$ROOT" 2>/dev/null || true      # folders lsk-emud made read-only, a Gradle cache's own modes
    rm -rf "$ROOT"; base_tidy; say "down"
  fi
}

cmd_status() {
  local pid
  if pid="$(server_pid)" && answers; then
    echo "up id=$ID mode=$(mode) code=$(code_name) client=$(client_name) server=$pid dir=$ROOT"
  else echo "DOWN lsk-stack $ID: local-stack.sh up"; return 3; fi
}

# ---- a CLIENT -------------------------------------------------------------------------------------------
inside() {   # <path>: whether it resolves inside the CLIENT's folder
  local r; r="$(realpath -m -- "$1")"
  [[ "$r" == "$ROOT/peer/$PEER" || "$r" == "$ROOT/peer/$PEER/"* ]]
}
cmd_client() {
  PEER="$1"; shift
  [[ " ${PEERS[*]} " == *" $PEER "* ]] || refuse "no CLIENT $PEER here (${PEERS[*]})"
  [[ -f "$ROOT/state/code" ]] || { echo "DOWN lsk-stack $ID: local-stack.sh up"; exit 3; }
  cd "$ROOT/peer/$PEER/work"
  local w=("$@") paths=() i
  while [[ "${w[0]:-}" =~ ^--(full|brief|detach)$ ]]; do w=("${w[@]:1}"); done   # the client's leading options
  case "${w[0]:-}" in
    update|check|hook|--addr) refuse "${w[0]} is not for the local stack (it reaches the real clone or network)";;
    push|build|itest|run) paths=("${w[1]:-.}");;
    pull|shot) paths=("${w[2]:-.}");;
    wait) for i in "${w[@]:2}"; do [[ "$i" == pull=* ]] && paths+=("${i#pull=}"); done;;
    install) for ((i = 2; i < ${#w[@]}; i++)); do [[ "${w[i]}" =~ ^(queryable|replace)$ ]] || paths+=("${w[i]}"); done;;
  esac
  for i in "${paths[@]}"; do inside "$i" || refuse "$i is outside CLIENT $PEER's folder ($ROOT/peer/$PEER)"; done
  # LSK_OWNER: a session's label (M-8), the one setting of the caller's that goes through
  exec env -i HOME="$ROOT/peer/$PEER/home" PATH="$ROOT/bin:/usr/local/bin:/usr/bin:/bin" LANG=C.UTF-8 TERM=dumb \
    USER="$(id -un)" LSK_CONF="$ROOT/peer/$PEER/client.conf" LSK_ADDR="$ADDR" ${LSK_OWNER+"LSK_OWNER=$LSK_OWNER"} \
    bash "$(client_dir)/client/lsk-client.sh" "$@"
}

# ---- selftest -------------------------------------------------------------------------------------------
selftest_down() {
  local i
  for i in "selftest-$$" "st-$$" "real-st-$$" "st-words-$$" "st-tcp-$$"; do LSK_STACK_ID="$i" bash "$ME" down >/dev/null 2>&1; done
  rm -rf "$BASE/st-fake-$$" "$BASE/real-st-$$.check" "${TMPDIR:-/tmp}/lsk-st-foreign-$$"; base_tidy
}
cmd_selftest() {
  local fails=0 out rc sid id t0 bpid bid hid cid st
  set +e                                # every check runs, whatever the one before it gave
  set_id "selftest-$$"; export LSK_STACK_ID="$ID"
  trap 'selftest_down' EXIT      # Ctrl-C or a kill included: every env the selftest brings up, and its scratch folders
  pass() { echo "PASS $1"; }
  fail() { echo "FAIL $1"; fails=$((fails + 1)); }
  S() { bash "$ME" "$@"; }
  S up 2>/dev/null && [[ -S "$SOCK" ]] && pass "up: lsk-server answers on the env's socket" || fail "up: $(tail -3 "$ROOT/log/server.out" 2>&1)"
  out="$(S @a ping 2>&1)"; rc=$?
  [[ $rc == 0 && "$out" == PONG* ]] && pass "CLIENT a: ping through the real client, the ssh stand-in and the gate" || fail "ping (exit $rc): $out"
  out="$(S @a status 2>&1)"; rc=$?
  # no crash: no line that starts with ERROR (status's errors 24h: line names the kind ERROR, M-12)
  [[ $rc == 0 && "$out" != *Traceback* ]] && ! grep -q '^ERROR' <<<"$out" && pass "status answers (an SDK with no AVD)" \
    || fail "status (exit $rc): $(grep -m1 '^ERROR' <<<"$out" || tail -1 <<<"$out")"
  [[ "$(cat "$ROOT/peer/a/home/.cache/lsk/lsk-stack.addr" 2>&1)" == "$ADDR" ]] \
    && pass "the client's cache is in the env's home, not the real one" || fail "no address cache in the env's home"
  out="$(S @a build tiny assembleDebug 2>&1)"; rc=$?
  if [[ $rc == 0 && -n "$(find "$ROOT/peer/a/work/tiny/.lsk/out" -name app-debug.apk 2>/dev/null)" ]]
  then pass "build tiny: pushed, built, and its APK pulled into the project's .lsk/out"
  else fail "build tiny (exit $rc): $(tail -3 <<<"$out" | tr '\n' '|')"; fi
  out="$(S @a build tiny queue=no assembleDebug 2>&1)"; rc=$?
  [[ $rc == 0 && "$out" == *"RESULT "*" pass "* ]] \
    && pass "build tiny queue=no: through the client, the gate and lsk-server; nothing busy, so it builds (L-22)" \
    || fail "build tiny queue=no (exit $rc): $(tail -3 <<<"$out" | tr '\n' '|')"
  out="$(S @a build broken assembleDebug 2>&1)"; rc=$?
  [[ $rc == 1 && "$out" == *"Unresolved reference 'missingCall'"* ]] && pass "build broken: exit 1, with the compiler's errors" \
    || fail "build broken (exit $rc): $(tail -3 <<<"$out" | tr '\n' '|')"
  out="$(S @a build tiny lsk-stack=word assembleDebug 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"REFUSE gradle argument not allowed: lsk-stack=word"* ]] \
    && pass "a word lsk-job does not know is refused before Gradle (exit 2): what an older SERVER does with a newer word" \
    || fail "tiny lsk-stack=word (exit $rc): $(tail -2 <<<"$out" | tr '\n' '|')"
  out="$(S @a --detach build tiny assembleDebug 2>/dev/null)"; rc=$?; id="$(sed -n 's/^ACK \([^ ]*\) stream=.* detached; .*/\1/p' <<<"$out")"
  if [[ $rc == 0 && -n "$id" ]] && out="$(S @a wait "$id" 2>&1)" && [[ "$out" == "RESULT $id pass "*$'\nLOCAL results: '* ]]
  then pass "--detach build tiny: one line at the ACK; wait: its RESULT line, the results pulled"
  else fail "--detach / wait (exit $rc, id ${id:-none}): $(tr '\n' '|' <<<"$out")"; fi
  # M-3 step 2: watch and wait on follow (one connection; the SERVER writes only what changes). A build of 2,000
  # tasks, once before (the task count its tenths are told against), then detached and watched; another one waited for
  S @a build tasks assembleDebug >/dev/null 2>&1
  out="$(S @a --detach build tasks assembleDebug 2>/dev/null)"; id="$(sed -n 's/^ACK \([^ ]*\) stream=.* detached; .*/\1/p' <<<"$out")"
  out="$(S @a watch "$id" 2>&1)"; rc=$?
  if [[ $rc == 0 && -n "$id" && $(wc -l <<<"$out") -le 20 && "$(tail -1 <<<"$out")" == "RESULT $id pass "* ]] \
     && grep -qE "^job $id phase=build t=[0-9]+s tasks=0/~2000" <<<"$out" && ! grep -qv -e "^job $id " -e "^RESULT $id " <<<"$out"
  then pass "watch on a detached build of 2,000 tasks: its change lines only, then its RESULT ($(wc -l <<<"$out") lines, at most 20)"
  else fail "watch (exit $rc, id ${id:-none}): $(tr '\n' '|' <<<"$out")"; fi
  out="$(S @a --detach build tasks assembleDebug 2>/dev/null)"; id="$(sed -n 's/^ACK \([^ ]*\) stream=.* detached; .*/\1/p' <<<"$out")"
  out="$(S @b wait "$id" 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == "REFUSE job $id is not yours" ]] && pass "wait on another CLIENT's job: refused in one line (exit 2)" \
    || fail "b's wait on a's job (exit $rc): $out"
  out="$(S @a wait "$id" 2>&1)"; rc=$?
  if [[ $rc == 0 && "$out" == "RESULT $id pass "*$'\nLOCAL results: '* ]] && grep -q "FOLLOW a@ssh:[^ ]* $id$" "$ROOT/server/lsk/logs/server.log" \
     && ! grep -qE "JOB start a@ssh:[^ ]* log $id 2( |$)" "$ROOT/server/lsk/logs/server.log"
  then pass "wait on a SERVER that announces follow: one follow connection, no log polls; its RESULT, the results pulled"
  else fail "wait on follow (exit $rc): $(tr '\n' '|' <<<"$out")"; fi
  t0=$SECONDS; out="$(S @a wait "$id" 2>&1)"; rc=$?
  [[ $rc == 0 && "$out" == "RESULT $id pass "* && $((SECONDS - t0)) -le 5 ]] && pass "wait on a job that ended: its RESULT at once ($((SECONDS - t0)) s)" \
    || fail "wait, ended (exit $rc, $((SECONDS - t0)) s): $out"
  mkdir -p "$ROOT/peer/a/work/other"
  printf '#!/usr/bin/env bash\ntouch "%s/ran-other"\n' "$ROOT" > "$ROOT/peer/a/work/other/gradlew"; chmod 755 "$ROOT/peer/a/work/other/gradlew"
  out="$(S @a build other assembleDebug 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"not one of its fixture projects"* && ! -e "$ROOT/ran-other" ]] \
    && pass "a project that is not a fixture: pushed, but never built here" || fail "non-fixture (exit $rc): $(tail -2 <<<"$out" | tr '\n' '|')"
  sid="$(ls -t "$ROOT"/server/lsk/events/*.log 2>/dev/null | head -1)"; sid="$(basename "$sid" .log)"
  out="$(S @b events "$sid" from=0 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"is not yours"* ]] && pass "CLIENT b cannot read CLIENT a's stream" || fail "b reads a's stream $sid (exit $rc): $out"
  [[ "$(S @a projects 2>&1)" == *tiny* && "$(S @b projects 2>&1)" != *tiny* ]] \
    && pass "CLIENT b's workspace holds none of a's projects" || fail "b's projects: $(S @b projects 2>&1)"
  out="$(S @a update 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"not for the local stack"* ]] && pass "update is refused (it would move the real clone)" || fail "update (exit $rc): $out"
  out="$(S @a push / 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"outside CLIENT a's folder"* ]] && pass "a local path outside the CLIENT's folder is refused" || fail "push / (exit $rc): $out"
  out="$(S @a --brief --full build / 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"outside CLIENT a's folder"* ]] && pass "the client's leading options do not hide a path from that check" \
    || fail "--brief --full build / (exit $rc): $out"
  out="$(S @a --brief build broken assembleDebug 2>&1)"; rc=$?
  [[ $rc == 1 && "$out" == *"Unresolved reference 'missingCall'"* && "$out" == *$'\nbrief: '*" left out; all in _out/"* && "$out" != *"> Task :app:preBuild"* ]] \
    && pass "build broken, --brief: exit 1, the compiler's error, no task that passed, a count of what was left out" \
    || fail "--brief build broken (exit $rc): $(tail -3 <<<"$out" | tr '\n' '|')"
  # state (M-4) through the real client, the gate and lsk-server: a's own jobs in full, b sees none of them
  bid="$(sed -n 's/^brief: .*all in _out\/\([^/]*\)\/job.log.*/\1/p' <<<"$out" | tail -1)"
  out="$(S @a state 2>&1)"; rc=$?
  [[ $rc == 0 && -n "$bid" && "$out" == *"job $bid fail "*", ended "*" ago: gradle broken "* && "$out" == *$'\n'"cursor: "* ]] \
    && pass "state: a's ended build, then the cursor" || fail "state as a (exit $rc, id '$bid'): $out"
  out="$(S @b state 2>&1)"; rc=$?
  [[ $rc == 0 && "$out" != *"$bid"* && "$out" != *broken* && "$out" == *"other CLIENTs: 0 jobs running, "* ]] \
    && pass "state as b: none of a's jobs, other CLIENTs only counted" || fail "state as b (exit $rc): $out"
  # W-1 and wait (Step 2c) on a real chain, unboxed: a build that hangs at configuration reads quiet in state, and
  # wait returns at it (exit 10, quiet:); cancelled, the next wait reads its end. A build that computes silently
  # reads moving and is never quiet. The quiet limit is 3 s here, for these two only: lsk-server runs again with
  # LSK_WATCH_QUIET_S=3 in its environment (a test setup's; lsk.local.conf's minutes are at least one)
  QUIET_S=3 restart_server
  out="$(S @a --detach build hang assembleDebug 2>/dev/null)"; hid="$(sed -n 's/^ACK \([^ ]*\) stream=.* detached; .*/\1/p' <<<"$out")"
  sleep 6; out="$(S @a state 2>&1)"
  [[ -n "$hid" && "$out" == *"job $hid running, quiet, "*"; build "*", quiet "*": no new output, CPU, disk writes or network; last output "*"> Configure project :app"* ]] \
    && pass "a build that hangs at configuration: state reads it quiet in its build phase, with its last output" \
    || fail "hang in state (id ${hid:-none}): $out"
  # (a SERVER that announces follow, M-3 step 2: the stall line the job wrote, in the state line's place)
  out="$(S @a wait "$hid" max=1 2>&1)"; rc=$?
  [[ $rc == 10 && ( "$out" == "job $hid running, quiet, "*$'\n'"quiet: $hid still runs on "* \
     || "$out" == "job $hid stalled quiet="*" phase=build last=> Configure project :app"$'\n'"quiet: $hid still runs on "* ) ]] \
    && pass "wait at the hanging build: its state line (on follow: its stall line), then quiet:, exit 10" || fail "wait at a hang (exit $rc): $out"
  S @a cancel "$hid" >/dev/null 2>&1
  out="$(S @a wait "$hid" max=1 2>&1)"; rc=$?
  [[ $rc == 1 && "$out" == "RESULT $hid aborted "* ]] && pass "cancelled, the next wait passes that quiet and reads its end: aborted, exit 1" \
    || fail "wait after cancel (exit $rc): $out"
  out="$(S @a --detach build compute assembleDebug 2>/dev/null)"; cid="$(sed -n 's/^ACK \([^ ]*\) stream=.* detached; .*/\1/p' <<<"$out")"
  sleep 5; st="$(S @a state "$cid" 2>&1)"
  out="$(S @a wait "$cid" max=1 2>&1)"; rc=$?
  [[ -n "$cid" && "$st" == "job $cid running, moving, "*"; build "*"moved "*"cpu "* && $rc == 0 && "$out" == "RESULT $cid pass "* ]] \
    && pass "a build that computes silently: state reads it moving (CPU), never quiet; wait reads its pass" \
    || fail "compute (id ${cid:-none}, exit $rc): $st | $out"
  ! grep -q "^quiet: " "$ROOT/server/lsk/logs/$cid.log" 2>/dev/null && pass "... and its log has no quiet: line" \
    || fail "the silent computation was called quiet: $(grep '^quiet: ' "$ROOT/server/lsk/logs/$cid.log")"
  restart_server                                     # the usual quiet limit again
  # a build's answer while lsk-server hangs (SIGSTOP; heartbeat every 0.5 s, LSK_GATE_HUNG_S=2): the real gate says
  # HUNG on stderr, the real client resumes from the event file's byte each time, and once lsk-server runs again it
  # reads the failed build's RESULT (exit 1); what it showed first is the event file's lines, none twice, none lost
  cp "$ROOT/server/lsk.conf" "$ROOT/lsk.conf.keep"; echo "LSK_GATE_HUNG_S=2" >> "$ROOT/server/lsk.conf"
  BEAT_S=0.5 restart_server
  S @a --full build slowfail assembleDebug > "$ROOT/sf.out" 2> "$ROOT/sf.err" & bpid=$!
  for _ in $(seq 1 50); do grep -q '^> Task :app:preBuild' "$ROOT/sf.out" 2>/dev/null && break; sleep 0.2; done
  kill -STOP "$(server_pid)"
  for _ in $(seq 1 120); do (( $(grep -c 'connection lost' "$ROOT/sf.err") >= 2 )) && break; sleep 0.25; done
  kill -CONT "$(server_pid)"
  wait "$bpid"; rc=$?
  sid="$(sed -n 's/.* of \([0-9]*-[0-9]*-r[0-9a-f]*\); resuming.*/\1/p' "$ROOT/sf.err" | head -1)"
  if [[ $rc == 1 && -n "$sid" && "$(grep -c 'connection lost' "$ROOT/sf.err")" -ge 2 && "$(grep -c '^HUNG lsk-server ' "$ROOT/sf.err")" -ge 1 ]] \
      && ! grep -q HUNG "$ROOT/sf.out" && [[ -n "$(grep -vE '^(STREAM|END) ' "$ROOT/server/lsk/events/$sid.log")" ]] \
      && diff <(grep -vE '^(STREAM|END) ' "$ROOT/server/lsk/events/$sid.log") \
              <(head -n "$(grep -cvE '^(STREAM|END) ' "$ROOT/server/lsk/events/$sid.log")" "$ROOT/sf.out") >/dev/null
  then pass "a build's answer through a hung lsk-server: HUNG on stderr, resumed at the right byte, its failed RESULT read (exit 1)"
  else fail "answer through a hung lsk-server (exit $rc, sid ${sid:-none}): $(tr '\n' '|' < "$ROOT/sf.err" | cut -c1-600) / $(tr '\n' '|' < "$ROOT/sf.out")"; fi
  cp "$ROOT/lsk.conf.keep" "$ROOT/server/lsk.conf"; restart_server
  # the stub AVD: an avd start and stop through the whole path, on the stub emulator and adb
  stub_avd stubavd
  out="$(S @a avd start stubavd 2>&1)"; rc=$?
  [[ $rc == 0 && "$out" == *"booted as emulator-"* ]] && pass "avd start of the stub AVD: booted, through the whole path" \
    || fail "avd start stubavd (exit $rc): $(tail -2 <<<"$out" | tr '\n' '|')"
  out="$(S @a avd stop stubavd 2>&1)"; rc=$?
  [[ $rc == 0 && "$out" == *"stopped stubavd"* ]] && pass "avd stop of the stub AVD" || fail "avd stop stubavd (exit $rc): $out"
  "$ROOT/bin/ssh" -i "$ROOT/peer/a/home/.ssh/lsk_stack" -o HostKeyAlias=lsk-stack -o "UserKnownHostsFile=$ROOT/peer/a/home/.ssh/known_hosts" \
    stack@198.51.100.7 ping >/dev/null 2>&1; rc=$?
  [[ $rc == 255 ]] && pass "the ssh stand-in reaches no other address (exit 255)" || fail "the stand-in answered another address (exit $rc)"
  "$ROOT/bin/ssh" -i /nonexistent/key -o HostKeyAlias=lsk-stack -o "UserKnownHostsFile=$ROOT/peer/a/home/.ssh/known_hosts" \
    "stack@$ADDR" ping >/dev/null 2>&1; rc=$?
  [[ $rc == 255 ]] && pass "an unknown key is refused (exit 255)" || fail "an unknown key got in (exit $rc)"
  ! grep -q TRIPWIRE "$ROOT/log/ssh.log" && pass "no LAN scan and no name lookup was tried" || fail "tried: $(grep TRIPWIRE "$ROOT/log/ssh.log" | head -1)"
  # a hung lsk-server (stopped with SIGSTOP): the real client gets HUNG through the gate, exit 3; running again, PONG
  kill -STOP "$(server_pid)"
  out="$(S @a ping 2>&1)"; rc=$?
  [[ $rc == 3 && "$out" == *"HUNG lsk-server on this host runs (pid $(server_pid)) but does not answer"* ]] \
    && pass "a hung lsk-server: the client says HUNG, exit 3" || fail "hung lsk-server (exit $rc): $out"
  kill -CONT "$(server_pid)"
  out="$(S @a ping 2>&1)"; rc=$?
  [[ $rc == 0 && "$out" == PONG* ]] && pass "running again: PONG" || fail "after CONT (exit $rc): $out"
  local by1 by2 by3 st p                # bystanders: a process in the env's folder, one with its log in its arguments,
  (cd "$ROOT/log" && exec sleep 600) & by1=$!
  tail -f "$ROOT/log/server.out" > /dev/null 2>&1 & by2=$!
  setsid sleep 600 & by3=$!             # and a group leader whose pid an AVD record of the env names (a pid taken over)
  stub_avd stackfake; mkdir -p "$ROOT/server/lsk/emus"
  python3 -I -c 'import json, sys, time; t = time.time(); open(sys.argv[1], "w").write(json.dumps({"avd": "stackfake", "peer": "local",
    "pid": int(sys.argv[2]), "port": 5590, "serial": "emulator-5590", "started": t, "last_used": t}))' "$ROOT/server/lsk/emus/stackfake.json" "$by3"
  S down >/dev/null 2>&1
  [[ ! -e "$ROOT" && -z "$(ours)" ]] && pass "down: no process and no file of the env is left" || fail "down left: $(ours | tr '\n' ' ') $(ls -d "$ROOT" 2>/dev/null)"
  st=""; for p in "$by1" "$by2" "$by3"; do st+="$(kill -0 "$p" 2>/dev/null && echo alive || echo killed) "; done
  [[ "$st" == "alive alive alive " ]] \
    && pass "down leaves alone what the env did not start: a process in its folder, a tail -f of its log, the pid an AVD record names" \
    || fail "down killed a bystander (in the folder, tail -f, the record's pid): $st"
  kill "$by1" "$by2" "$by3" 2>/dev/null; wait "$by1" "$by2" "$by3" 2>/dev/null
  local foreign="${TMPDIR:-/tmp}/lsk-st-foreign-$$"     # a LSK_STACK_ROOT with files of something else's
  mkdir -p "$foreign/other"; echo keep > "$foreign/other/file"
  out="$(LSK_STACK_ROOT="$foreign" LSK_STACK_ID=st bash "$ME" up 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"holds files that are not the stack's"* && -f "$foreign/other/file" && ! -e "$foreign/st" ]] \
    && pass "up refuses a LSK_STACK_ROOT that holds other files, and writes nothing there" || fail "up in a foreign folder (exit $rc): $out"
  out="$(LSK_STACK_ROOT="$foreign" LSK_STACK_ID=other bash "$ME" down 2>&1)"; rc=$?
  [[ $rc == 2 && "$out" == *"no state/mode"* && -f "$foreign/other/file" ]] \
    && pass "down refuses a folder with no state/mode in it, and deletes nothing" || fail "down of a foreign folder (exit $rc): $out"
  rm -rf "$foreign"
  selftest_real
  selftest_words
  selftest_compat
  selftest_down; trap - EXIT
  echo "$fails failed"
  [[ $fails == 0 ]]
}

case "${1:-}" in
  up) shift; cmd_up "$@";;
  down) shift; cmd_down "$@";;
  restart) shift; cmd_restart "$@";;
  status) cmd_status;;
  selftest) . "$(dirname "$ME")/local-stack-checks.sh"; cmd_selftest;;
  real-check) shift; . "$(dirname "$ME")/local-stack-checks.sh"; cmd_real_check "$@";;
  compat-check) shift; . "$(dirname "$ME")/local-stack-checks.sh"; cmd_compat_check "$@";;
  lint) shift; . "$(dirname "$ME")/local-stack-checks.sh"; cmd_lint "$@";;
  @*) p="${1#@}"; shift; cmd_client "$p" "$@";;
  -h|--help|help) awk 'NR > 3 && /^#/ { sub(/^# ?/, ""); print; next } NR > 3 { exit }' "$0";;
  *) awk 'NR > 3 && /^#/ { sub(/^# ?/, ""); print; next } NR > 3 { exit }' "$0" >&2; exit 2;;
esac; exit $?   # on the case's line: bash reads no more of this file (a run outlives an edit of it)
