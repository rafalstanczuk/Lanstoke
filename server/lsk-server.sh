#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# Control the LAN job server:
#   lsk-server.sh start|stop|restart|status|state|top|view|where|logs|errors [n]|token|fg|keys|peers|add-key <peer.pub> <peer-name>|del-key <peer-name>
# Default transport is SSH: peers connect with a pinned key (add-key) whose
# forced command is lsk-ssh-gate -> this server on 127.0.0.1.
#   start    run in background (nohup), pid in ~/lsk/server.pid
#   logs     follow ~/lsk/logs/server.log (requests) + server.out (stdout/stderr)
#   errors   the last n (80) entries of ~/lsk/logs/errors.log: refusals, failures, crashes with tracebacks
#   state    what runs for every CLIENT, once: a line per job, AVD and box, the queue, AVD windows, the last 5 errors
#   top      the same, again every 2 s (Ctrl-C to stop); a stop of the server writes it into server.log once
#   view [--open [--yes]] | view stop | view url | view status
#            the live status page (M-19): a process of its own on 127.0.0.1 only, behind a token in its URL, at the
#            lowest priority; it reads only, works only while a page is connected and ends LSK_VIEW_IDLE_MIN (30) min
#            after the last one closed. Prints its URL; --open asks before it opens a browser (Enter: not now)
#   fg       run in the foreground (Ctrl-C to stop)
# Settings (environment, then <repo>/lsk.local.conf written by server/install.sh; KEY=VALUE lines,
# never executed, keys in any case):
#   LSK_BIND (127.0.0.1; 0.0.0.0 = also accept direct LAN HTTP with token)  LSK_PORT (8765)
#   LSK_ALLOW (default: this host's LAN /24s)  ANDROID_HOME  ANDROID_AVD_HOME  LSK_HOME (~/lsk)
#   LSK_VIEW_IDLE_MIN (30)  LSK_VIEW_OPEN (never: view --open opens nothing, asks nothing)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$HERE")"

read_conf() {  # <file>: export the known keys it sets, unless the environment has them (never sourced or executed);
  [[ -f "$1" ]] || return 0   # a key set twice takes its last line, as lsk-job reads it
  local k v; local -A got=()
  while IFS='=' read -r k v; do
    k="${k//[[:space:]]/}"; k="${k^^}"; v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
    [[ "$k" =~ ^(LSK_HOME|LSK_BIND|LSK_PORT|LSK_ALLOW|ANDROID_HOME|ANDROID_AVD_HOME|LSK_VIEW_IDLE_MIN)$ ]] || continue
    [[ "$v" == "~/"* ]] && v="$HOME/${v#"~/"}"
    got[$k]="$v"
  done < <(grep -E '^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=' "$1" || true)
  for k in "${!got[@]}"; do [[ -n "${!k+x}" ]] || export "$k=${got[$k]}"; done
}
read_conf "${LSK_CONF:-$REPO/lsk.local.conf}"
export LSK_HOME="${LSK_HOME:-$HOME/lsk}"      # lsk-server.py and lsk-job use the same one
PIDF="$LSK_HOME/server.pid"
OUT="$LSK_HOME/logs/server.out"
LOG="$LSK_HOME/logs/server.log"
# only the commands that write logs create ~/lsk: status, stop and the rest leave a cleaned host clean

AK="$HOME/.ssh/authorized_keys"
GATE="$HERE/lsk-ssh-gate"
# Peers are limited to this host's CURRENT LAN /24(s) unless LSK_ALLOW is set.
# DHCP may change addresses inside the subnet; that is fine. A different
# network (other router) needs: server/install.sh (it offers to update the keys), or LSK_ALLOW.
cur_subnets() {  # this host's LAN /24s, without VM and container bridges (as server/install.sh)
  ip -4 -o addr show scope global | awk '$2 !~ /^(virbr|docker|br-|veth|vboxnet|vmnet|lxcbr|lxdbr|podman|cni)/ {
    split($4,a,"/"); split(a[1],o,"."); print o[1]"."o[2]"."o[3]".0/24"}' | sort -u | paste -sd, -; }
SUBNET="${LSK_ALLOW:-$(cur_subnets)}"; SUBNET="${SUBNET//,127.0.0.1\/32/}"
export LSK_ALLOW="${LSK_ALLOW:-$SUBNET,127.0.0.1/32}"      # who may reach the server directly (SSH arrives from 127.0.0.1)
where() {
  echo "name: $(hostname).local (mDNS)   ipv4: $(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9.]+$' | paste -sd' ' -)"
  echo "ssh host key: $(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2, $NF}')"
  echo "peer keys allowed from: $SUBNET"
}

is_server() {   # <pid>: a live process that runs lsk-server.py (its command line names it): never a pid the system
                # gave another process since the server ended and left server.pid (lib/lsk_setup.py checks it the same way)
  [[ "${1:-}" =~ ^[1-9][0-9]*$ ]] && kill -0 "$1" 2>/dev/null || return 1
  tr '\0' '\n' 2>/dev/null < "/proc/$1/cmdline" | grep -qE '(^|/)lsk-server\.py$'
}
running() { [[ -f "$PIDF" ]] && is_server "$(cat "$PIDF" 2>/dev/null)"; }

case "${1:-}" in
  start)
    if running; then echo "already running (pid $(cat "$PIDF"))"; exit 0; fi
    mkdir -p "$LSK_HOME/logs"
    # its own session: a closed terminal, or the end of the command or session that started it,
    # does not reach it through the process group (setsid keeps the pid: no fork here)
    nohup setsid python3 -I -u "$HERE/lsk-server.py" >>"$OUT" 2>&1 </dev/null &
    echo $! >"$PIDF"
    sleep 1
    if running; then
      echo "started pid $(cat "$PIDF") on ${LSK_BIND:-127.0.0.1}:${LSK_PORT:-8765}"
      echo "ssh:  sshd $(systemctl is-active ssh 2>/dev/null || echo '?'), peers: $( (grep -c 'lsk-ssh-gate' "$AK" 2>/dev/null) || true) key(s)"
      echo "logs: $LOG"
      where
    else
      echo "failed to start; see $OUT"; tail -n 20 "$OUT"; exit 1
    fi;;
  stop)
    if running; then
      # who asked: the log then tells this stop from a kill or a crash
      printf '%s INFO stop requested by lsk-server.sh stop (parent: %s, tty: %s)\n' "$(date '+%F %T,000')" \
        "$(ps -o comm= -p "$PPID" 2>/dev/null || echo '?')" "$(tty -s && tty || echo none)" >>"$LOG"
      # CONT: a stopped (SIGSTOP, HUNG) server keeps a TERM pending until it runs again
      pid="$(cat "$PIDF")"; kill "$pid"; kill -CONT "$pid" 2>/dev/null; rm -f "$PIDF"
      # restart binds the port next; the server writes what ran into its log first (at most 3 s: lsk-server.py)
      for _ in $(seq 80); do is_server "$pid" || break; sleep 0.1; done
      echo stopped
    else echo "not running$( [[ -f "$PIDF" ]] && echo " (server.pid names pid $(head -c 20 "$PIDF"), not lsk-server: nothing signalled)")"; rm -f "$PIDF"; fi;;
  restart) "$0" stop; "$0" start;;
  status)
    if running; then echo "running pid $(cat "$PIDF")"; else echo "not running"; fi
    tail -n 5 "$LOG" 2>/dev/null || true;;
  logs) mkdir -p "$LSK_HOME/logs"; touch "$LOG" "$OUT"; exec tail -n 50 -F "$LOG" "$OUT";;
  state|top)
    # M-16: lsk-job's view of every CLIENT, this host's own user's (local) alone: lsk-server.py and lsk-ssh-gate drop
    # LSK_SERVER_VIEW, so no CLIENT's request has it. It reads the records and starts nothing
    [[ -d "$LSK_HOME" ]] || { echo "nothing runs: $LSK_HOME does not exist"; exit 0; }
    view() { env -u LSK_WHO LSK_PEER=local LSK_SERVER_VIEW=1 "$HERE/lsk-job" state; }
    [[ "$1" == state ]] && { view; exit; }
    trap 'exit 0' INT TERM
    while :; do o="$(view 2>&1)"; printf '\033[H\033[2J%s\n' "$o"; sleep 2; done;;
  view)
    # M-19: the live status page, started here only (never by lsk-server, install.sh, a CLIENT, a timer or a reboot): a
    # process of its own, nice 19 and the idle I/O class, on 127.0.0.1 only; lib/lsk-view.py says what it reads
    VPY="$REPO/lib/lsk-view.py" VS="$LSK_HOME/view.json"
    vctl() { python3 -I "$VPY" ctl "$VS" "$@"; }
    case "${2:-}" in
      stop|status) [[ $# == 2 ]] || { echo "usage: $0 view [--open [--yes]] | view stop | view url | view status"; exit 2; }
                   vctl "$2"; exit;;
      url) vctl url || { echo "view: not running (server/lsk-server.sh view starts it)"; exit 1; }; exit 0;;
    esac
    for w in "${@:2}"; do [[ "$w" == --open || "$w" == --yes ]] || { echo "usage: $0 view [--open [--yes]] | view stop | view url | view status"; exit 2; }; done
    if ! vctl url >/dev/null; then
      idle="${LSK_VIEW_IDLE_MIN:-30}"; [[ "$idle" =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo "view: LSK_VIEW_IDLE_MIN=$idle is no number of minutes"; exit 2; }
      mkdir -p "$LSK_HOME/logs"
      low=(nice -n 19); command -v ionice >/dev/null 2>&1 && low+=(ionice -c 3)
      nohup setsid "${low[@]}" python3 -I "$VPY" serve server --state "$VS" --idle-min "$idle" --home "$LSK_HOME" \
        --job "$HERE/lsk-job" >>"$LSK_HOME/logs/view.out" 2>&1 </dev/null &
      vctl wait >/dev/null || { echo "view: failed to start; see $LSK_HOME/logs/view.out"; tail -n 5 "$LSK_HOME/logs/view.out"; exit 1; }
    fi
    vctl show --side SERVER --conf "${LSK_CONF:-$REPO/lsk.local.conf}" "${@:2}"; exit;;
  errors) # every refusal, failure and crash (lsk-job, lsk-server, lsk-ssh-gate), with tracebacks
    f="$LSK_HOME/logs/errors.log"; [[ -f "$f" ]] || { echo "no errors logged ($f)"; exit 0; }
    exec tail -n "${2:-80}" "$f";;
  token) cat "$LSK_HOME/server.token";;
  keys)
    grep -n 'lsk-ssh-gate' "$AK" 2>/dev/null | sed -E 's/(ssh-[a-z0-9]+ [A-Za-z0-9+\/]{12})[^ ]* /\1... /' || echo "no peer keys";;
  add-key)
    pub="${2:?usage: add-key <peer.pub> <peer-name>}"; name="${3:?usage: add-key <peer.pub> <peer-name>}"
    [[ "$name" =~ ^[A-Za-z0-9._-]{1,32}$ ]] || { echo "bad peer name"; exit 2; }
    read -r kt kb _ < "$pub"
    [[ "$kt" =~ ^(ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa)$ && "$kb" =~ ^[A-Za-z0-9+/=]+$ ]] || { echo "not an ssh public key: $pub"; exit 2; }
    grep -qF "$kb" "$AK" 2>/dev/null && { echo "key already in $AK"; exit 1; }
    mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
    printf 'command="%s %s",restrict,from="%s" %s %s lsk:%s\n' "$GATE" "$name" "$SUBNET" "$kt" "$kb" "$name" >>"$AK"
    chmod 600 "$AK"
    mkdir -p "$LSK_HOME/ws/$name/_out"
    echo "added peer '$name': Lanstoke jobs + rsync into ~/lsk/ws/$name only, from $SUBNET. Test from the peer:"
    echo "  lsk-client.sh ping      (finds $(hostname).local / scans the LAN; see client/CLIENT-SETUP.md)";;
  where) where;;
  peers)  ls "$LSK_HOME/ws" 2>/dev/null; du -sh "$LSK_HOME"/ws/* "$LSK_HOME"/box/* 2>/dev/null || true;;
  del-key)
    name="${2:?usage: del-key <peer-name>}"
    [[ "$name" =~ ^[A-Za-z0-9._-]{1,32}$ ]] || { echo "bad peer name"; exit 2; }
    cp "$AK" "$AK.bak.$(date +%s)"
    grep -vE "lsk-ssh-gate.* (lsk|Lanstoke):${name//./\\.}\$" "$(ls -t "$AK".bak.* | head -1)" >"$AK" || true; chmod 600 "$AK"
    LSK_PEER="$name" "$HERE/lsk-job" box stop || true
    echo "removed Lanstoke key(s) for '$name' (backup kept). Its workspace stays in ~/lsk/ws/$name (delete by hand if wanted)";;
  fg) mkdir -p "$LSK_HOME/logs"; exec python3 -I -u "$HERE/lsk-server.py";;
  *) echo "usage: $0 start|stop|restart|status|state|top|view|where|logs|errors [n]|token|fg|keys|peers|add-key <peer.pub> <name>|del-key <name>"; exit 2;;
esac
