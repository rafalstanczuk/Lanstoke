#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# lsk-client.sh: client for a Lanstoke Android build server, over SSH. Set up by client/install.sh.
#
# Jobs (run on the server; see `lsk-client.sh help`):
#   lsk-client.sh ping | status | help | projects | jobs | log <id> | cancel <id>
#   lsk-client.sh gradle <project> <tasks/flags...>
#   lsk-client.sh test <project> <avd> [tasks/flags...]
#   lsk-client.sh avd list|start|stop|wipe <avd> | avd uninstall <avd> <package> | avd images
#   lsk-client.sh avd create <name> <system-image> [device=..] [ram=..] [data=..] ... | avd delete <name>
#   lsk-client.sh device <avd> install <ws-path.apk>|screenshot|ui-dump|logcat|tap|text|key|launch|...
#   lsk-client.sh sdk list [filter] | sdk install <package> | box stop | clean <project> | events <stream-id> from=<n>
#   lsk-client.sh remove <project> | remove _out [<job-id>] | remove _in      (your own files on the SERVER)
# Data (rsync over the same SSH key, jailed to your workspace on the server):
#   lsk-client.sh push <local-project-dir> [project]   code up (incremental, --delete; build dirs excluded)
#   lsk-client.sh pull <workspace-path> <local-dir>    results down, e.g. pull _out/<job-id> ./out
# One-step (push + run + pull results to <dir>/.lsk/out/<job-id>/, or with LSK_OUT set to
# $LSK_OUT/<project>/<job-id>/):
#   lsk-client.sh build <local-dir> <gradle tasks/flags...>
#   lsk-client.sh itest <local-dir> <avd> [tasks/flags...]
#   lsk-client.sh shot  <avd> <local-dir>
#   lsk-client.sh install <avd> [queryable] [replace] <local.apk>...   upload APKs built here (to _in/) and install them
#                                                (queryable: --force-queryable, for the Orchestrator's two APKs)
#   lsk-client.sh run <local-dir> <job words...>  any job, then pull its _out/<id> (logs, errors.txt, logcat.txt)
#   lsk-client.sh --where | --addr <server-ip> <...>
#   lsk-client.sh update [--hook]   this CLIENT's clone, then the SERVER, each to what is pushed (fast-forward only;
#                                   the SERVER only where its user set LSK_REMOTE_UPDATE=on)
#   lsk-client.sh update --check    where this clone and the SERVER stand against what is pushed; moves nothing
# On this CLIENT, no SERVER needed: what the Claude skill and its hook give a session, for a person
#   lsk-client.sh --help | -h       this text: every command here, the settings, the exit codes
#   lsk-client.sh skill             the instructions the Claude skill gives a session (its SKILL.md)
#   lsk-client.sh check             client/install.sh check (reads only): tools, key, host key, links, the skill
#                                   and its hook, the SERVER, its commit and whether it takes update
#   lsk-client.sh hook              runs the skill's hook the way Claude Code does (once a session, before the
#                                   first Bash command) and shows what it would tell the session; like update,
#                                   it may move this clone and the SERVER
#
# Exit codes: 0 pass | 1 job failed, aborted or crashed | 2 refused | 3+ no connection (ssh's own code;
#   3 with a DOWN line: the SERVER answers but lsk-server is stopped there, its user can start it).
#
# Optional <project>/.lskignore: extra rsync exclude patterns for push.
# LSK_PUSH_GIT=1 also sends .git/ (needed only if the build reads git).
#
# IP addresses may change (DHCP). The server is identified by its SSH HOST KEY,
# pinned once in ~/.ssh/known_hosts under the alias "$LSK_ALIAS" (client/install.sh
# does it), never by its IP. Address lookup order:
#   1. --addr <ip> or $LSK_ADDR, if given
#   2. last address that worked (~/.cache/lsk/<alias>.addr)
#   3. mDNS name $LSK_MDNS (default <server>.local), IPv4
#   4. scan of this laptop's local /24 network(s) for port 22
# A candidate is used only if its host key matches the pinned key.
#
# Settings: <repo>/lsk.local.conf (written by client/install.sh; the environment wins); every key: SETTINGS.md
#   LSK_SERVER_NAME=<server>  LSK_USER=<account on the server>
#   derived unless set: LSK_ALIAS=<server>-lsk  LSK_MDNS=<server>.local  LSK_SSH_KEY=~/.ssh/lsk_<server>
#   LSK_CONF=<other config file, environment only>  LSK_ADDR=<ip, environment only, as --addr>
#   LSK_OUT=<dir, optional>: where the one-step commands put results, outside the project tree
#   LSK_PROJECT=<name, environment only>: the SERVER project build/itest use; default: the folder's name
#     (two checkouts in folders with one name would otherwise share one SERVER project)
# HTTP (opt-in, only if the host set LSK_BIND=0.0.0.0):
#   LSK_TRANSPORT=http LSK_SERVER=http://<ip>:8765 LSK_TOKEN=<token>

# The whole script is one { ... exit; } block, so bash reads all of it before it runs any of it:
# a git pull that rewrites this file while a long job runs cannot change what this run does.
{
set -euo pipefail

if [[ "${1:-}" == --addr ]]; then
  [[ "${2:-}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || { echo "usage: $0 --addr <server-ipv4> <job> [args...]"; exit 2; }
  LSK_ADDR="$2"; shift 2
fi

# This script is usually a symlink into the clone: find the clone, then its lsk.local.conf.
SELF="$(python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "${BASH_SOURCE[0]}")"
LSK_CONF="${LSK_CONF:-$(dirname "$(dirname "$SELF")")/lsk.local.conf}"
conf_get() {   # KEY -> its value in lsk.local.conf (KEY=VALUE lines, never executed, the key in any case), or empty
  [[ -f "$LSK_CONF" ]] || return 0
  awk -v k="$1" '{ i = index($0, "="); if (i < 2) next; key = substr($0, 1, i - 1); gsub(/[ \t]/, "", key)
                   if (toupper(key) == toupper(k)) { v = substr($0, i + 1); gsub(/^[ \t]+|[ \t]+$/, "", v) } }
                 END { print v }' "$LSK_CONF"
}
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }   # switches take 1/0 or on/off, in any case
SERVER_NAME="${LSK_SERVER_NAME:-$(conf_get LSK_SERVER_NAME)}"
ALIAS="${LSK_ALIAS:-$(conf_get LSK_ALIAS)}";     ALIAS="${ALIAS:-${SERVER_NAME:+$SERVER_NAME-lsk}}"
MDNS="${LSK_MDNS:-$(conf_get LSK_MDNS)}";        MDNS="${MDNS:-${SERVER_NAME:+$SERVER_NAME.local}}"
USERN="${LSK_USER:-$(conf_get LSK_USER)}"
KEY="${LSK_SSH_KEY:-$(conf_get LSK_SSH_KEY)}";   KEY="${KEY:-${SERVER_NAME:+$HOME/.ssh/lsk_$SERVER_NAME}}"
[[ "$KEY" == "~/"* ]] && KEY="$HOME/${KEY#"~/"}"
CACHE="$HOME/.cache/lsk/$ALIAS.addr"
OUT_ROOT="${LSK_OUT:-$(conf_get LSK_OUT)}"; [[ "$OUT_ROOT" == "~/"* ]] && OUT_ROOT="$HOME/${OUT_ROOT#"~/"}"
KNOWN="$HOME/.ssh/known_hosts"
NOSTREAM="$HOME/.cache/lsk/$ALIAS.nostream"     # this SERVER refused the word "stream" (a SERVER from before)
# Short requests (queries, quick device actions) share one SSH connection, kept 60 s after the last one:
# about 0.1 s each instead of a new handshake. LSK_SSH_REUSE=0 (or off) turns it off. The socket is in a 0700 folder.
REUSE="$(lower "${LSK_SSH_REUSE:-$(conf_get LSK_SSH_REUSE)}")"; case "$REUSE" in 0|off) REUSE=0;; *) REUSE=1;; esac
CM_DIR="$HOME/.cache/lsk/cm"

log() { printf 'lsk-client: %s\n' "$*" >&2; }

# ---- words answered on this CLIENT alone, before any SERVER is looked for ------------------------------
SKILL_MD="$(dirname "$(dirname "$SELF")")/client/skills/lsk-android-remote/SKILL.md"
usage() {   # this script's header: every command, the settings, the exit codes
  awk 'NR > 3 && /^#/ { sub(/^# ?/, ""); print; next } NR > 3 { exit }' "$SELF"
  echo; echo "The SERVER's jobs in detail: lsk-client.sh help (its last line names the commit the SERVER runs)."
}
skill_hook() {   # the hook command in the skill's frontmatter (YAML, single-quoted), or empty
  awk '/^---$/ { n++; next } n == 1 && /^ *command: / { sub(/^ *command: */, ""); print; exit }' "$SKILL_MD" \
    | sed -e "s/^'//" -e "s/'\$//" -e "s/''/'/g"
}
case "${1:-}" in
  -h|--help) usage; exit 0;;
  "") usage; exit 2;;
  skill) [[ -f "$SKILL_MD" ]] || { echo "no skill at $SKILL_MD"; exit 1; }
         awk 'NR == 1 && /^---$/ { fm = 1; next } fm && /^---$/ { fm = 0; next } !fm && (on || NF) { on = 1; print }' "$SKILL_MD"; exit 0;;
  check) exec "$(dirname "$(dirname "$SELF")")/client/install.sh" check;;
  hook)
    cmd="$(skill_hook)"
    [[ -n "$cmd" ]] || { echo "the skill has no hook command ($SKILL_MD)"; exit 1; }
    echo "the skill's hook (PreToolUse, matcher Bash, once a session): $cmd"
    w="$(command -v lsk-client.sh || true)"
    if [[ -z "$w" ]]; then echo "lsk-client.sh is not on PATH: the hook finds nothing to run (client/install.sh links it)"
    else echo "lsk-client.sh on PATH: $w$([[ "$(python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$w")" == "$SELF" ]] \
           || echo " (another copy than this one: $SELF)")"; fi
    echo "running it as Claude Code would ..."
    out="$(printf '%s' '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"true"}}' | sh -c "$cmd")" \
      && rc=0 || rc=$?
    if [[ -z "$out" ]]; then echo "it ends with exit $rc and tells the session nothing: this CLIENT and the SERVER run one commit, nothing moved"
    else printf '%s' "$out" | python3 -I -c 'import json, sys
try:
    d = json.load(sys.stdin)
    print("it ends with exit %s and tells the session:" % sys.argv[1])
    print("  " + d["hookSpecificOutput"]["additionalContext"].rstrip().replace("\n", "\n  "))
except (ValueError, KeyError, TypeError):
    print("it ends with exit %s; its output is not the JSON Claude Code expects:" % sys.argv[1]); sys.stdout.flush()
    sys.exit(1)' "$rc" || printf '%s\n' "$out"; fi
    exit 0;;
esac

pinned_key() {   # base64 blob of the pinned ed25519 host key, or empty
  { ssh-keygen -F "$ALIAS" -f "$KNOWN" 2>/dev/null || true; } | awk '!/^#/ && $2=="ssh-ed25519" {print $3; exit}'
}

key_matches() {  # addr [seconds] -> 0 if the host at addr presents the pinned key
  local got
  got=$( { ssh-keyscan -4 -T "${2:-3}" -t ed25519 "$1" 2>/dev/null || true; } | awk '$2=="ssh-ed25519" {print $3; exit}')
  [[ -n "$got" && "$got" == "$PINNED" ]]
}

resolve4() {     # name -> IPv4 (Linux getent, macOS dscacheutil, or python3)
  local n="$1" a=""
  a=$(getent ahostsv4 "$n" 2>/dev/null | awk '{print $1; exit}') || true
  [[ -z "$a" ]] && a=$(dscacheutil -q host -a name "$n" 2>/dev/null | awk '/^ip_address:/ {print $2; exit}') || true
  [[ -z "$a" ]] && a=$(python3 -I -c 'import socket,sys; print(socket.getaddrinfo(sys.argv[1],22,socket.AF_INET)[0][4][0])' "$n" 2>/dev/null) || true
  printf '%s' "$a"
}

local_prefixes() {  # "192.168.1" style /24 prefixes of this laptop's LAN addresses
  # VM and container bridges (virbr0 is 192.168.122.x) only cost scan time; ifconfig only without ip.
  if command -v ip >/dev/null 2>&1; then
    ip -4 -o addr show scope global 2>/dev/null |
      awk '$2 !~ /^(virbr|docker|br-|veth|vboxnet|vmnet|lxcbr|lxdbr|podman|cni)/ {split($4,a,"/"); print a[1]}'
  else
    ifconfig 2>/dev/null | awk '$1=="inet" && $2!="127.0.0.1" {sub("addr:","",$2); print $2}'
  fi | awk -F. 'NF==4 {print $1"."$2"."$3}' | sort -u
}

scan() {         # print hosts with port 22 open on the local /24s
  local p
  for p in $(local_prefixes); do
    log "scanning $p.0/24 for ssh ..."
    seq 1 254 | xargs -P 64 -I{} sh -c "nc -z -w 1 $p.{} 22 >/dev/null 2>&1 && echo $p.{}" || true
  done
}

find_server() {
  local c known
  known=("${LSK_ADDR:-}" "$(cat "$CACHE" 2>/dev/null || true)")
  for c in "${known[@]}" "$(resolve4 "$MDNS")"; do
    [[ -n "$c" ]] && key_matches "$c" && { echo "$c"; return 0; }
  done
  # A slow link (Wi-Fi saving power, a busy SERVER) can miss those 3 s while the SERVER is there: a known
  # address whose port 22 answers gets one longer try before the scan (P-2).
  for c in "${known[@]}"; do
    [[ -n "$c" ]] && nc -z -w 2 "$c" 22 >/dev/null 2>&1 && key_matches "$c" 12 && { echo "$c"; return 0; }
  done
  for c in $(scan); do
    key_matches "$c" && { echo "$c"; return 0; }
  done
  return 1
}

# ---- HTTP transport (opt-in) -------------------------------------------------
if [[ "${LSK_TRANSPORT:-ssh}" == http ]]; then
  job="${1:?usage: $0 <job> [args...]}"; shift
  SERVER="${LSK_SERVER:?set LSK_SERVER=http://<ip>:8765}"
  if [[ "$job" == ping ]]; then exec curl -sS --max-time 10 "$SERVER/ping"; fi
  TOKEN="${LSK_TOKEN:-$(cat "$HOME/.config/lsk/token" 2>/dev/null || true)}"
  [[ -n "$TOKEN" ]] || { echo "no token: set LSK_TOKEN or ~/.config/lsk/token"; exit 2; }
  body=$(python3 -I -c 'import json,sys; print(json.dumps({"job":sys.argv[1],"args":sys.argv[2:]}))' "$job" "$@")
  exec curl -sS -N --max-time 7200 -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' --data-binary "$body" "$SERVER/job"
fi

# ---- SSH transport (default) -------------------------------------------------
[[ -n "$ALIAS" && -n "$USERN" ]] || {
  echo "no server set up for this laptop (no LSK_SERVER_NAME/LSK_USER in $LSK_CONF): run client/install.sh"; exit 3; }
PINNED="$(pinned_key)"
[[ -n "$PINNED" ]] || { echo "no pinned host key for '$ALIAS' in ~/.ssh/known_hosts: run client/install.sh"; exit 3; }

SSH_OPTS=(-4 -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10
          -o HostKeyAlias="$ALIAS" -o UserKnownHostsFile="$KNOWN" -o StrictHostKeyChecking=yes
          -o ServerAliveInterval=15 -o ServerAliveCountMax=4)
MUX_OPTS=()
if [[ "$REUSE" == 1 ]]; then
  mkdir -p "$CM_DIR" && chmod 700 "$CM_DIR"
  MUX_OPTS=(-o ControlMaster=auto -o "ControlPath=$CM_DIR/%C" -o ControlPersist=60)
fi
mux_alive() {      # addr -> 0 if a shared connection to it is open (the SERVER's key was checked when it opened)
  [[ -n "$1" ]] && (( ${#MUX_OPTS[@]} )) && ssh "${SSH_OPTS[@]}" "${MUX_OPTS[@]}" -O check "$USERN@$1" >/dev/null 2>&1
}
c="$(cat "$CACHE" 2>/dev/null || true)"
if [[ -z "${LSK_ADDR:-}" ]] && mux_alive "$c"; then
  ADDR="$c"
else
  NOT_FOUND="REFUSE server '$ALIAS' not found on the local network (is it on, and on this network?)"
  # update goes on without it: this CLIENT's own clone is updated all the same
  ADDR="$(find_server)" || { [[ "${1:-}" == update ]] || { echo "$NOT_FOUND"; exit 3; }; ADDR=""; }
fi
[[ -n "${LSK_NO_CACHE:-}" ]] || { mkdir -p "$(dirname "$CACHE")"; printf '%s\n' "$ADDR" >"$CACHE"; }
SSH_CMD="ssh $(printf '%q ' "${SSH_OPTS[@]}")"
REMOTE="$USERN@$ADDR"

check_words() {
  local w
  for w in "$@"; do
    [[ "$w" =~ ^[A-Za-z0-9._:=,/@+*#$%-]{1,256}$ ]] || { echo "bad word: $w (letters, digits and ._:=,/@+*#\$%- only)"; exit 2; }
  done
}
# Queries only read on the SERVER (lsk-server.py's is_query): one that never got through is sent again.
is_query() {
  [[ "$1" =~ ^(ping|help|status|projects|jobs|log|events)$ ]] ||
    [[ "$1" == avd && "${2:-}" =~ ^(list|images|log)$ ]] || [[ "$1" == sdk && "${2:-}" == list ]]
}

short_request() {  # queries and quick device actions: these share one SSH connection
  is_query "$@" || [[ "$1" == device && ! "${3:-}" =~ ^(instrument|orchestrate|reboot)$ ]]
}

reconnect() {      # find the SERVER again after a dropped connection; a shared one to the old address is closed
  local a
  (( ${#MUX_OPTS[@]} )) && ssh "${SSH_OPTS[@]}" "${MUX_OPTS[@]}" -O exit "$REMOTE" >/dev/null 2>&1
  a="$(find_server)" || return 1
  ADDR="$a"; REMOTE="$USERN@$ADDR"
  [[ -n "${LSK_NO_CACHE:-}" ]] || printf '%s\n' "$ADDR" >"$CACHE"
}

refresh_addr() {   # a resume (in a job's own subshell) may have found the SERVER at a new address: use it
  local a
  [[ -n "${LSK_NO_CACHE:-}" ]] && return 0
  a="$(cat "$CACHE" 2>/dev/null || true)"
  [[ -n "$a" && "$a" != "$ADDR" ]] && { ADDR="$a"; REMOTE="$USERN@$ADDR"; }
  return 0
}

first_line_filter() {  # <flag-file>: passes the answer on. A first line saying the SERVER does not know the
                       # word "stream" (a SERVER from before resumable answers: no "events" among its jobs)
                       # is swallowed instead, and <flag-file> made.
  local first
  if IFS= read -r first; then
    if [[ "$first" == "REFUSE malformed request. jobs: "* && " ${first#*jobs: } " != *" events "* ]]; then
      : >"$1"; cat >/dev/null; return 0
    fi
    printf '%s\n' "$first"
  else
    printf '%s' "$first"; return 0
  fi
  cat
}

SID_SED='s/^STREAM \([0-9]\{8\}-[0-9]\{6\}-r[0-9a-f]\{6\}\)$/\1/p'
end_fragment() {   # <raw-file> <stream-id>: drop an END line the link cut short (it is not the job's output; counted,
                   # it would put from= past the event file). Kept, it costs one more resume and a mangled line.
  local part
  [[ -n "$(tail -c 1 "$1")" ]] || return 0               # the file ends with a whole line
  part="$(tail -n 1 "$1")"
  (( ${#part} >= 4 )) && [[ "END $2 exit=" == "$part"* ]] || return 0
  head -c "$(( $(wc -c <"$1") - ${#part} ))" "$1" >"$1.cut" && mv "$1.cut" "$1"
}

stream_job() {   # <raw-file> <job words...>: the job's whole answer on stdout. A command's answer starts with
                 # "STREAM <id>" and ends with "END <id> exit=<n>" (lsk-server.py). When the connection drops
                 # before END, the SERVER is found again and the rest asked for from the bytes already here
                 # (events <id> from=<n>), for up to LSK_RESUME_MIN minutes (30). A command is never sent
                 # twice; a query that never got through is, up to 3 times. Returns ssh's last exit code,
                 # 0 once a command's answer is complete.
  local raw="$1" rc sid n tries=0 nap="${LSK_RESUME_NAP:-5}" t0=$SECONDS limit=$(( ${LSK_RESUME_MIN:-30} * 60 ))
  local mux=() pre=(stream)
  shift
  short_request "$@" && mux=(${MUX_OPTS[@]+"${MUX_OPTS[@]}"})
  # a query's answer is never framed; nor is any answer of a SERVER that refused the word lately
  if is_query "$@" || [[ -n "$(find "$NOSTREAM" -mmin -10 2>/dev/null)" ]]; then pre=(); fi
  ssh "${SSH_OPTS[@]}" ${mux[@]+"${mux[@]}"} -T "$REMOTE" ${pre[@]+"${pre[@]}"} "$@" 2>"$raw.err" |
    first_line_filter "$raw.old" | tee "$raw"; rc=${PIPESTATUS[0]}
  cat "$raw.err" >&2
  # a shared connection that refused a new session (sshd's MaxSessions): the request never reached the
  # SERVER, so it goes again on a connection of its own
  if (( rc == 255 )) && [[ ! -s "$raw" ]] && (( ${#mux[@]} )) &&
     grep -qiE 'session request failed|session open refused|administratively prohibited' "$raw.err"; then
    log "the shared SSH connection refused the request (it never reached $ALIAS): sending it on its own connection"
    mux=()
    ssh "${SSH_OPTS[@]}" -T "$REMOTE" ${pre[@]+"${pre[@]}"} "$@" | first_line_filter "$raw.old" | tee "$raw"; rc=${PIPESTATUS[0]}
  fi
  rm -f "$raw.err"
  if [[ -e "$raw.old" ]]; then           # a SERVER from before: the job as it was always sent
    rm -f "$raw.old"; : >"$NOSTREAM"
    ssh "${SSH_OPTS[@]}" ${mux[@]+"${mux[@]}"} -T "$REMOTE" "$@"; return
  fi
  sid="$(head -1 "$raw" | sed -n "$SID_SED")"
  if [[ -z "$sid" ]]; then               # a query, a refusal, or no answer at all
    while (( rc == 255 )) && [[ ! -s "$raw" ]] && is_query "$@" && (( ++tries <= 3 )); do
      log "connection failed (ssh exit 255); sending the query again ..."
      sleep "$nap"; reconnect || continue
      ssh "${SSH_OPTS[@]}" -T "$REMOTE" "$@" | tee "$raw"; rc=${PIPESTATUS[0]}
    done
    if (( rc == 255 )) && [[ ! -s "$raw" ]] && ! is_query "$@"; then
      log "no answer: the command may or may not have reached $ALIAS; lsk-client.sh jobs shows what runs there"
    fi
    return "$rc"
  fi
  until [[ "$(tail -1 "$raw")" == "END $sid exit="* ]]; do
    end_fragment "$raw" "$sid"
    n="$(wc -c <"$raw" | tr -d ' ')"
    if (( SECONDS - t0 > limit )); then
      log "lost the answer of $sid for ${LSK_RESUME_MIN:-30} min; it may still run on $ALIAS. The rest: lsk-client.sh events $sid from=$n"
      return 255
    fi
    log "connection lost (exit $rc) at byte $n of $sid; resuming ..."
    sleep "$nap"; (( nap < 30 )) && nap=$(( nap * 2 ))
    reconnect || { rc=255; continue; }
    ssh "${SSH_OPTS[@]}" -T "$REMOTE" events "$sid" "from=$n" | tee -a "$raw"; rc=${PIPESTATUS[0]}
    (( rc == 2 )) && return 2            # REFUSE: the answer is gone (kept 3 days) or not this CLIENT's
  done
  return 0
}

# Exit code of a job, read from the server's answer (its own exit code does not travel back):
#   0 pass | 1 fail or aborted | 2 refused | 3+ the connection itself failed (ssh's code).
# The last "RESULT <id> pass|fail|aborted ..." line decides ("aborted refused: ..." counts as 2).
# Quick device actions and sdk install have no job id: "RESULT device <action> pass|fail exit=<n>",
# "RESULT sdk install <package> pass|fail"; they decide the same way.
# Without one, a REFUSE as the final line gives 2, an "ERROR lsk-job ..." line (a crash, logged with its
# traceback in the SERVER's ~/lsk/logs/errors.log) gives 1. Build logs share the stream, so a REFUSE or
# RESULT word inside them counts only in these exact positions. Output is passed on unchanged, but for the
# "STREAM <id>" and "END <id> exit=<n>" lines that frame a resumable answer.
RESULT_RE='^RESULT [0-9]+-[0-9]+-[a-z-]+-[0-9]+ (pass|fail|aborted)( |$)'
DEVICE_RESULT_RE='^RESULT device [a-z-]+ (pass|fail)( |$)'
SDK_RESULT_RE='^RESULT sdk install [A-Za-z0-9._/-]+ (pass|fail)( |$)'
job() {
  check_words "$@"
  local st raw rc v had_e=0 replay=0
  # log <id> replays a job's log, RESULT line included: that is the old job's verdict, not this request's
  [[ "${1:-}" == log ]] && replay=1
  st="$(mktemp)"; raw="$(mktemp)"; [[ $- == *e* ]] && had_e=1
  set +e
  stream_job "$raw" "$@" |
    awk -v st="$st" -v re="$RESULT_RE" -v dre="$DEVICE_RESULT_RE" -v sre="$SDK_RESULT_RE" -v replay="$replay" -v verb="$1" '
    function verdict(v, w) { have = 1; r = (v == "pass") ? 0 : ((v == "aborted" && w == "refused:") ? 2 : 1) }
    /^STREAM [0-9]+-[0-9]+-r[0-9a-f]+$/ || /^END [0-9]+-[0-9]+-r[0-9a-f]+ exit=/ { next }
    { print; fflush(); last = $0 }
    !replay && $0 ~ re  { verdict($3, $4) }
    !replay && $0 ~ dre { verdict($4, "") }
    !replay && $0 ~ sre { verdict($5, "") }
    END { if (!have) r = (last ~ /^REFUSE /) ? 2 : ((last ~ /^ERROR lsk-job /) ? 1 : 0); print r > st
          if (last ~ /^REFUSE malformed request\. jobs: / && index(" " substr(last, 33) " ", " " verb " ") == 0)
            print "lsk-client: the SERVER does not know \"" verb "\": it may run older Lanstoke code than this CLIENT; " \
                  "lsk-client.sh update brings both to what is pushed" > "/dev/stderr" }'
  rc=${PIPESTATUS[0]}
  (( had_e )) && set -e
  rm -f "$raw" "$raw.old"; refresh_addr
  v="$(cat "$st" 2>/dev/null || true)"; rm -f "$st"
  (( rc != 0 )) && return "$rc"
  [[ "$v" =~ ^[0-9]$ ]] && return "$v"
  return 0
}

# Files never sent to the server (its own build dirs are kept => incremental builds).
EXCLUDES=(--exclude=build/ --exclude=.gradle/ --exclude=.kotlin/ --exclude=.idea/ --exclude=.cxx/
          --exclude=.externalNativeBuild/ --exclude=captures/ --exclude=local.properties
          --exclude='*.iml' --exclude=.DS_Store --exclude=.lsk/ --exclude=_out/)
case "$(lower "${LSK_PUSH_GIT:-0}")" in 1|on) ;; *) EXCLUDES+=(--exclude=.git/);; esac

push() {   # push <local-dir> [project]
  local dir="${1:?usage: push <local-project-dir> [project-name]}" name="${2:-}"
  [[ -f "$dir/gradlew" ]] || { echo "not a Gradle project (no gradlew): $dir"; exit 2; }
  [[ -n "$name" ]] || name="$(basename "$(cd "$dir" && pwd)")"
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { echo "bad project name: $name"; exit 2; }
  # A project set up before the rename (when Lanstoke was lna) keeps what never goes to the SERVER in .lnaignore:
  # it is not read any more, so nothing is sent until it has its new name (else its secrets would go up).
  if [[ -e "$dir/.lnaignore" || -e "$dir/.lna" ]]; then
    echo "REFUSE nothing sent: $dir has .lnaignore or .lna/ (their names from before the rename to Lanstoke)," \
         "which this CLIENT no longer reads. Rename them: mv .lnaignore .lskignore; mv .lna .lsk; and list .lsk/ in" \
         "the project's .gitignore (or .git/info/exclude) where .lna/ is listed"
    exit 2
  fi
  local extra=()
  [[ -f "$dir/.lskignore" ]] && extra+=(--exclude-from="$dir/.lskignore")
  log "push $dir -> $ALIAS:$name"
  rsync -az --delete --stats "${EXCLUDES[@]}" "${extra[@]}" -e "$SSH_CMD" "$dir/" "$REMOTE:$name/" \
    | grep -E '^(Number of regular files transferred|Total transferred file size|Total bytes sent)' >&2
  PUSHED="$name"
}

pull() {   # pull <remote-path-in-workspace> <local-dir>
  local src="${1:?usage: pull <path, e.g. _out/<job-id>> <local-dir>}" dst="${2:?usage: pull <path> <local-dir>}"
  [[ "$src" =~ ^[A-Za-z0-9._/-]{1,300}$ && ! "$src" =~ (^|/)\.\.(/|$) ]] || { echo "bad remote path: $src"; exit 2; }
  mkdir -p "$dst"; refresh_addr
  local err; err="$(mktemp)"
  if ! rsync -az -e "$SSH_CMD" "$REMOTE:$src/" "$dst/" 2>"$err"; then
    if grep -q 'Not a directory' "$err"; then          # a single file: copy it into <local-dir>
      rsync -az -e "$SSH_CMD" "$REMOTE:$src" "$dst/" || { rm -f "$err"; exit 3; }
    else
      cat "$err" >&2; rm -f "$err"; exit 3
    fi
  fi
  rm -f "$err"
  log "pulled $ALIAS:$src -> $dst"
}

local_out() {      # <local-dir> <job-id> -> where that job's results go on this machine
  if [[ -n "$OUT_ROOT" ]]; then
    local proj="${PUSHED:-}"
    [[ -n "$proj" ]] || proj="$(basename "$( (cd "$1" 2>/dev/null && pwd) || printf '%s' "$1")")"
    printf '%s/%s/%s' "$OUT_ROOT" "$proj" "$2"
  else
    printf '%s/.lsk/out/%s' "$1" "$2"
  fi
}

run_and_pull() {   # run a job, stream it, then pull its _out/<id> into local_out <dir> <id>
  local dir="$1"; shift
  local tmp; tmp="$(mktemp)"
  set +e; job "$@" | tee "$tmp"; local rc=${PIPESTATUS[0]}; set -e
  # grep finds nothing for a job refused before it got an id, and a screenshot prints no ACK:
  # "|| true", or pipefail and set -e would end the script here, silently, with exit 1.
  local id; id="$( { grep -oE '^RESULT [0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+' "$tmp" || true; } | tail -1 | cut -d' ' -f2)"
  local ack; ack="$( { grep -oE '^ACK [0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+' "$tmp" || true; } | tail -1 | cut -d' ' -f2)"
  rm -f "$tmp"
  if [[ -z "$id" && -n "$ack" ]]; then   # the stream dropped, the job runs on: wait for it on the server
    log "stream ended before RESULT; waiting for $ack on the server"
    local st
    while st="$(job jobs | awk -v j="$ack" '$1 == j {print $2}')"; [[ "$st" == running ]]; do sleep 20; done
    log "$ack ended: ${st:-unknown}"
    id="$ack"; [[ "$st" == pass ]] && rc=0 || rc=1
  fi
  if [[ -n "$id" ]]; then
    local to; to="$(local_out "$dir" "$id")"
    pull "_out/$id" "$to"
    echo "LOCAL results: $to/"
  fi
  return "$rc"
}

# update [--hook]: this CLIENT's clone, then the SERVER (its request update), each to what is pushed.
# The clone moves only by a fast-forward of the branch it tracks, never over local changes or commits of its
# own; client/install.sh never runs from here (a change to it is named). --hook (the skill's hook, once a
# session): a JSON note for Claude when something changed or the two differ; never fails, never blocks.
CLONE="$(dirname "$(dirname "$SELF")")"
TMO="$(command -v timeout || command -v gtimeout || true)"
update_clone() {   # [1: look only] sets CLIENT_AT, CLIENT_MOVED, CLIENT_AHEAD
  local look="${1:-0}" g=(git -C "$CLONE") up old ahead behind inst dirty
  CLIENT_AT="?" CLIENT_MOVED=0 CLIENT_AHEAD=0
  if ! "${g[@]}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then echo "CLIENT: $CLONE is not a git clone: not updated"; return 0; fi
  CLIENT_AT="$("${g[@]}" rev-parse --short=7 HEAD)"
  if ! up="$("${g[@]}" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)"; then
    echo "CLIENT: $CLONE tracks no remote branch: not updated"; return 0; fi
  if ! GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=20" \
       ${TMO:+"$TMO" 120} "${g[@]}" fetch --quiet </dev/null >/dev/null 2>&1; then
    echo "CLIENT: git fetch in $CLONE failed: not updated"; return 0; fi
  ahead="$("${g[@]}" rev-list --count '@{u}..HEAD')"; behind="$("${g[@]}" rev-list --count 'HEAD..@{u}')"; CLIENT_AHEAD="$ahead"
  if [[ "$behind" == 0 ]]; then
    echo "CLIENT: $CLONE is at $CLIENT_AT, the newest of $up$([[ $ahead == 0 ]] || echo " and $ahead commit(s) not pushed yet")"
    return 0
  fi
  dirty="$("${g[@]}" status --porcelain --untracked-files=no)"
  if (( look )); then
    echo "CLIENT: $CLONE is at $CLIENT_AT, $behind commit(s) behind $up$(
      if [[ -n "$dirty" ]]; then echo ": it has local changes, so update would leave it"
      elif [[ "$ahead" != 0 ]]; then echo ": it has $ahead commit(s) of its own, so update would leave it"
      else echo ": lsk-client.sh update takes them"; fi)"
    return 0
  fi
  if [[ -n "$dirty" ]]; then
    echo "CLIENT: $CLONE has local changes: not updated ($behind new commit(s) on $up)"; return 0; fi
  if [[ "$ahead" != 0 ]]; then
    echo "CLIENT: $CLONE has $ahead commit(s) $up has not: not updated ($behind new commit(s) on $up)"; return 0; fi
  old="$("${g[@]}" rev-parse HEAD)"
  if ! "${g[@]}" merge --ff-only --quiet '@{u}' </dev/null >/dev/null 2>&1; then
    echo "CLIENT: git merge --ff-only in $CLONE failed: not updated"; return 0; fi
  CLIENT_AT="$("${g[@]}" rev-parse --short=7 HEAD)"; CLIENT_MOVED=1
  echo "CLIENT: updated $CLONE from ${old:0:7} to $CLIENT_AT ($behind commit(s) of $up)"
  inst="$("${g[@]}" diff --name-only "$old" HEAD -- lib client/install.sh | tr '\n' ' ')"
  [[ -z "$inst" ]] || echo "CLIENT: the installer changed (${inst% }): run client/install.sh update here, at a terminal, for its own steps"
  return 0
}
update_all() {     # [--hook | --check]
  local hook=0 look=0 note srv rc=0 at moved=0
  case "${1:-}" in
    --hook) hook=1;; --check) look=1;; "") ;;
    *) echo "usage: update [--check | --hook]   (--check: where this clone and the SERVER stand; moves nothing)"; return 2;;
  esac
  note="$(mktemp)"; srv="$(mktemp)"
  update_clone "$look" > "$note"
  (( hook )) || cat "$note"
  if [[ -z "$ADDR" ]]; then echo "$NOT_FOUND" > "$srv"; rc=3
  elif (( look )); then              # its commit, when lsk-server started, whether it takes update from CLIENTs
    set +e; { job status 2>&1 | grep -E '^(update from CLIENTs|lsk-server:)'; job help 2>&1 | tail -1; } > "$srv"; set -e
  else set +e; job update > "$srv" 2>&1; rc=$?; set -e; fi
  if (( look )); then sed 's/^/SERVER: /' "$srv"; elif (( ! hook )); then cat "$srv"; fi
  grep -q '^updated ' "$srv" && moved=1
  at="$( { grep -oE '^lsk-server commit [0-9a-f]+' "$srv" || true; } | tail -1 | cut -d' ' -f3)"
  if [[ -z "$at" ]] && (( rc < 3 )); then     # refused: what it runs now (unreachable: no second search)
    at="$( { job help 2>/dev/null | grep -oE '^lsk-server commit [0-9a-f]+' || true; } | tail -1 | cut -d' ' -f3)"
  fi
  if grep -q '^REFUSE malformed request\. jobs: ' "$srv" && ! grep -qE '^REFUSE malformed request\. jobs: (.* )?update( |$)' "$srv"; then
    echo "REFUSE its Lanstoke does not know update yet: its user runs server/install.sh update there once" > "$srv"
  fi
  {
    if (( hook )); then
      cat "$note"
      { grep -E '^(updated|REFUSE|DOWN|ERROR|lsk-server restarts|the installer|running boxes)' "$srv" || true; } | sed 's/^/SERVER: /'
    fi
    if [[ -z "$at" ]]; then echo "SERVER: no answer about its commit$( (( rc < 3 )) || echo " (not reached: exit $rc)")"
    elif [[ "$at" == "$CLIENT_AT" ]]; then echo "CLIENT and SERVER both run $at"
    else echo "SERVER runs $at, this CLIENT $CLIENT_AT$( (( CLIENT_AHEAD == 0 )) || echo ": this CLIENT has commits not pushed yet (pushing is the user's; then lsk-client.sh update)")"
    fi
  } > "$note.sum"
  if (( hook )); then
    if (( CLIENT_MOVED || moved )) || ! grep -q '^CLIENT and SERVER both run' "$note.sum"; then
      python3 -I -c 'import json, sys
print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext":
    "Lanstoke update (the lsk-android-remote skill, once a session: this CLIENT and its SERVER, to what is pushed):\n"
    + sys.stdin.read()}}))' < "$note.sum"
    fi
    rc=0
  else
    cat "$note.sum"
  fi
  rm -f "$note" "$note.sum" "$srv"
  return "$rc"
}

case "${1:-}" in
  --where) echo "$ALIAS is at $ADDR (host key verified)";;
  push)  shift; push "$@";;
  pull)  shift; pull "$@";;
  build) # build <local-dir> <gradle tasks/flags...>   = push + gradle + pull results
         shift; d="${1:?usage: build <local-dir> <gradle tasks/flags...>}"; shift
         push "$d" "${LSK_PROJECT:-}"; run_and_pull "$d" gradle "$PUSHED" "$@";;
  itest) # itest <local-dir> <avd> [gradle tasks/flags...]  = push + test on avd + pull results
         shift; d="${1:?usage: itest <local-dir> <avd> [tasks/flags...]}"; avd="${2:?usage: itest <local-dir> <avd>}"; shift 2
         push "$d" "${LSK_PROJECT:-}"; run_and_pull "$d" test "$PUSHED" "$avd" "$@";;
  run)   # run <local-dir> <job words...>  = any job (device ... instrument/logcat/pull, log ...) + pull its _out/<id>
         shift; d="${1:?usage: run <local-dir> <job words...>}"; shift
         [[ $# -ge 1 ]] || { echo "usage: run <local-dir> <job words...>"; exit 2; }
         run_and_pull "$d" "$@";;
  install) # install <avd> [queryable] [replace] <local.apk>...  = upload APKs built here to _in/ in your workspace + install each
         # replace: the same app signed with another key is uninstalled for this session first (L-18)
         shift; avd="${1:?usage: install <avd> [queryable] [replace] <local.apk>...}"; shift
         q=(); while [[ "${1:-}" == queryable || "${1:-}" == replace ]]; do [[ " ${q[*]-} " == *" $1 "* ]] || q+=("$1"); shift; done
         [[ $# -ge 1 ]] || { echo "usage: install <avd> [queryable] [replace] <local.apk>..."; exit 2; }
         for f in "$@"; do
           b="$(basename "$f")"
           [[ -f "$f" && "$b" =~ ^[A-Za-z0-9._-]{1,120}\.apk$ ]] || { echo "not an .apk with a plain name: $f"; exit 2; }
         done
         rsync -az -e "$SSH_CMD" "$@" "$REMOTE:_in/"
         for f in "$@"; do job device "$avd" install "_in/$(basename "$f")" ${q[@]+"${q[@]}"}; done;;
  update) shift; update_all "$@";;
  shot)  # shot <avd> <local-dir>   = screenshot + pull
         shift; avd="${1:?usage: shot <avd> <local-dir>}"; d="${2:?usage: shot <avd> <local-dir>}"
         run_and_pull "$d" device "$avd" screenshot;;
  *)     job "$@";;
esac
exit
}
