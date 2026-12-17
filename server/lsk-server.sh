#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# Control the LAN job server:
#   lsk-server.sh start|stop|restart|status|where|logs|errors [n]|token|fg|keys|peers|add-key <peer.pub> <peer-name>|del-key <peer-name>
# Default transport is SSH: peers connect with a pinned key (add-key) whose
# forced command is lsk-ssh-gate -> this server on 127.0.0.1.
#   start    run in background (nohup), pid in ~/lsk/server.pid
#   logs     follow ~/lsk/logs/server.log (requests) + server.out (stdout/stderr)
#   errors   the last n (80) entries of ~/lsk/logs/errors.log: refusals, failures, crashes with tracebacks
#   fg       run in the foreground (Ctrl-C to stop)
# Settings (environment, then <repo>/lsk.local.conf written by server/install.sh; KEY=VALUE lines,
# never executed, keys in any case):
#   LSK_BIND (127.0.0.1; 0.0.0.0 = also accept direct LAN HTTP with token)  LSK_PORT (8765)
#   LSK_ALLOW (default: this host's LAN /24s)  ANDROID_HOME  ANDROID_AVD_HOME  LSK_HOME (~/lsk)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$HERE")"

read_conf() {  # <file>: export the known keys it sets, unless the environment has them (never sourced or executed);
  [[ -f "$1" ]] || return 0   # a key set twice takes its last line, as lsk-job reads it
  local k v; local -A got=()
  while IFS='=' read -r k v; do
    k="${k//[[:space:]]/}"; k="${k^^}"; v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
    [[ "$k" =~ ^(LSK_HOME|LSK_BIND|LSK_PORT|LSK_ALLOW|ANDROID_HOME|ANDROID_AVD_HOME)$ ]] || continue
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

running() { [[ -f "$PIDF" ]] && kill -0 "$(cat "$PIDF")" 2>/dev/null; }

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
      pid="$(cat "$PIDF")"; kill "$pid"; rm -f "$PIDF"
      for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done   # restart binds the port next
      echo stopped
    else echo "not running"; rm -f "$PIDF"; fi;;
  restart) "$0" stop; "$0" start;;
  status)
    if running; then echo "running pid $(cat "$PIDF")"; else echo "not running"; fi
    tail -n 5 "$LOG" 2>/dev/null || true;;
  logs) mkdir -p "$LSK_HOME/logs"; touch "$LOG" "$OUT"; exec tail -n 50 -F "$LOG" "$OUT";;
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
    printf 'command="%s %s",restrict,from="%s" %s %s Lanstoke:%s\n' "$GATE" "$name" "$SUBNET" "$kt" "$kb" "$name" >>"$AK"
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
    grep -v "lsk-ssh-gate.* lsk:${name}\$" "$(ls -t "$AK".bak.* | head -1)" >"$AK" || true; chmod 600 "$AK"
    LSK_PEER="$name" "$HERE/lsk-job" box stop || true
    echo "removed Lanstoke key(s) for '$name' (backup kept). Its workspace stays in ~/lsk/ws/$name (delete by hand if wanted)";;
  fg) mkdir -p "$LSK_HOME/logs"; exec python3 -I -u "$HERE/lsk-server.py";;
  *) echo "usage: $0 start|stop|restart|status|where|logs|token|fg|keys|peers|add-key <peer.pub> <name>|del-key <name>"; exit 2;;
esac
