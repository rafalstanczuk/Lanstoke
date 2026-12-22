#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# lsk-client.sh: client for a Lanstoke Android build server, over SSH. Set up by client/install.sh.
#
# Jobs (run on the server; see `lsk-client.sh help`):
#   lsk-client.sh ping | status | help | projects | jobs [mine|owner=<label>] [running] [kind=<kind>,...] | log <id>
#                                   | cancel <id>
#   lsk-client.sh state [<id>] [after=<cursor>]   your jobs (moving, quiet: its phase, quiet time, ETA), AVDs, box
#   lsk-client.sh queue                 the Gradle and AVD slots: what runs, what waits in line, when it may start
#   lsk-client.sh errors mine|client [<n>] [since=<hours>]   your refusals, failures and crashes the SERVER logged,
#                                   newest first: mine, this session's (its label); client, all of this CLIENT's
#   lsk-client.sh gradle <project> <tasks/flags...>
#   lsk-client.sh test <project> <avd> [tasks/flags...]
#   lsk-client.sh avd list|start|stop|wipe <avd> | avd uninstall <avd> <package> | avd images
#     avd start <avd> queue=<min>: no AVD slot free: wait in line up to that long, not refused at once
#     avd keep <avd> [for=<min>]: a use of your running AVD, so its idle stop (stops-in= in state, avd list) moves
#     avd stop, box stop and cancel of what another session of this CLIENT started: refused; add any-owner to go on
#   lsk-client.sh avd create <name> <system-image> [device=..] [ram=..] [data=..] ... | avd delete <name>
#   lsk-client.sh device <avd> install <ws-path.apk>|screenshot|ui-dump|logcat|tap|text|key|launch|...
#   lsk-client.sh sdk list [filter] | sdk install <package> | box stop | clean <project> | events <stream-id> from=<n>
#   lsk-client.sh remove <project> | remove _out [<job-id>] | remove _in      (your own files on the SERVER)
# Data (rsync over the same SSH key, jailed to your workspace on the server):
#   lsk-client.sh push <local-project-dir> [project]   code up (incremental, --delete; build dirs excluded)
#   lsk-client.sh pull <workspace-path> <local-dir>    results down, e.g. pull _out/<job-id> ./out (_out: no links)
# One-step (push + run + pull results to <dir>/.lsk/out/<job-id>/, or with LSK_OUT set to
# $LSK_OUT/<project>/<job-id>/):
#   lsk-client.sh build <local-dir> <gradle tasks/flags...>
#   lsk-client.sh itest <local-dir> <avd> [tasks/flags...]
#   lsk-client.sh shot  <avd> <local-dir>
#   lsk-client.sh install <avd> [queryable] [replace] <local.apk>...   upload APKs built here (to _in/) and install them
#                                                (queryable: --force-queryable, for the Orchestrator's two APKs)
#   lsk-client.sh run <local-dir> <job words...>  any job, then pull its _out/<id> (logs, errors.txt, logcat.txt)
#   lsk-client.sh release <local-dir> [project] [gradle words...] [ks=..] [alias=..] [props=..] [again]   a release on
#                                   the SERVER, without the key (bundleRelease unless a task is named; a task right
#                                   after <local-dir> in its :app: form), pulled, then each unsigned release .aab/.apk
#                                   signed here into .lsk/out/<id>/signed/ (as sign); names mapping.txt and the native
#                                   debug symbols. Exit: the build's code if it fails, 1 if signing fails, 0 all signed
#   lsk-client.sh --where | --addr <server-ip> <...>
#   lsk-client.sh --full <...> | --brief <...>   every line of a build's or a test's answer, or the brief one: the
#                                   verdict, artifacts, tests, the first error lines and where the rest is (the
#                                   default: brief when stdout is not a terminal, as for a Claude session; LSK_ANSWER)
#   lsk-client.sh --detach <build|itest|gradle|test|device <avd> instrument|avd start <avd>|run ...>   returns at
#                                   the job's ACK, in one line; the job goes on on the SERVER
#   lsk-client.sh wait <job-id> [max=<min>] [pull=<dir>]   nothing until the job ends, then its RESULT line (a
#                                   failure: 5 error lines); pulls a detached one-step command's results, or to <dir>;
#                                   a job that turned quiet: its state line and quiet:, exit 10. On a SERVER that
#                                   announces follow: one quiet connection, nothing asked again and again; several
#                                   ids (at most 4, no pull=): each one's answer as it ends, the worst exit
#   lsk-client.sh watch [<job-id>|mine]   one line per change of the job (mine: of each build, test, AVD start and SDK
#                                   install of this session's label), the moment the SERVER writes it, until it
#                                   ends; then its RESULT line (mine: then a line that none runs; meanwhile, once, 10
#                                   min before an idle stop of an AVD this label started: avd <avd> idle=<n>m
#                                   stops-in=<n>m (avd keep <avd>); before the last line, one line of such AVDs still
#                                   up, the first to stop: avd <avd> runs, stops-in=<n>m[, +<k> more] (avd keep <avd>
#                                   [; state]; watch mine again before then)). At most 19 lines
#                                   for a job's whole life; each line whole and on its own (made for a tool
#                                   that turns each line into an event, as Claude Code's Monitor). Exit as wait's
#   lsk-client.sh results sync      pulls the ended jobs of this session (else of this CLIENT) that the results
#                                   index lacks, once each, as run . <job> would here: results: N pulled, M failed
#   lsk-client.sh update [--hook]   this CLIENT's clone, then the SERVER, each to what is pushed (fast-forward only;
#                                   the SERVER only where its user set LSK_REMOTE_UPDATE=on)
#   lsk-client.sh update --check    where this clone and the SERVER stand against what is pushed; moves nothing
#   lsk-client.sh version           both sides' protocol numbers, the range each serves, their commits, whether they
#                                   fit (PROTOCOL in the clone; exit 2 when they do not)
# On this CLIENT, no SERVER needed: what the Claude skill and its hook give a session, for a person
#   lsk-client.sh --help | -h       this text: every command here, the settings, the exit codes
#   lsk-client.sh results [<n>] [mine] [fail] [project=<name>]   the results index: the newest n (10) jobs whose
#                                   results were pulled here, one line each: <verdict> <secs>s [tests=N failed=M]
#                                   [(gone)] <project>/<job-id>/ ((gone): its folder is not there). Each pull
#                                   adds its job to $LSK_OUT/index.tsv, else <dir>/.lsk/out/index.tsv (read here:
#                                   <dir> the current folder); LATEST beside the project's folders names its newest
#   lsk-client.sh skill [<name>]    the instructions the Claude skill gives a session (its SKILL.md), then the names
#                                   of the files beside it; with a name (reference, results): that file
#   lsk-client.sh check             client/install.sh check (reads only): tools, key, host key, links, the skill
#                                   and its hook, the SERVER, its commit and whether it takes update
#   lsk-client.sh hook              runs the skill's hook the way Claude Code does (once a session, before the
#                                   first Bash command) and shows what it would tell the session; like update,
#                                   it may move this clone and the SERVER. Then whether Claude Code's settings hold
#                                   the two hooks below, and what each would say now
# For Claude Code's settings (client/install.sh offers the hooks; the status line is the person's own command):
#   lsk-client.sh brief             a SessionStart hook: one line (JSON) telling a new session what of this CLIENT
#                                   runs, waits or is reserved on the SERVER; nothing when nothing does, or when the
#                                   SERVER does not answer within 5 s. Asks state; never moves anything
#   lsk-client.sh brief --stop      a Stop hook: one line shown to the person when this session leaves an AVD up or a
#                                   job running there, once for each change; the session stops all the same
#   lsk-client.sh statusline        one segment of at most 60 characters for a status line: lsk g<gradle slots> e<AVD
#                                   slots> | job <time>~<left> | avd <n> (stops <m>m); lsk free, lsk ? (the SERVER did
#                                   not answer the last try), nothing with no SERVER set up. Reads what ~/.cache/lsk/ keeps, never the
#                                   network; when that is 30 s old it asks state (and queue) in the background
#   lsk-client.sh view [--open [--yes]]   a live status page of this CLIENT's work on the SERVER, on this machine's
#                                   127.0.0.1 only, behind a token in its URL: one line with that URL (the same while
#                                   it runs), never a browser by itself. --open asks first at a terminal (Enter: not
#                                   now; N: never again, LSK_VIEW_OPEN=never); with no terminal only with --yes, after
#                                   a person said yes. While a page is open it asks state at most once per 10 s;
#                                   with none it asks nothing and ends LSK_VIEW_IDLE_MIN (30) min after the last
#                                   one closed. view stop | view url | view status
#   lsk-client.sh sign <file.aab|file.apk>... [ks=<keystore>] [alias=<alias>] [props=<file>] [again] [out=<dir>]
#                                   [project=<dir>]   signs a release
#                                   bundle (jarsigner) or APK (zipalign, apksigner) with the upload key, into
#                                   <name>-signed.aab|apk beside it, and verifies it; sends nothing. The key: ks= and
#                                   alias=, else the project's signing.properties or keystore.properties (storeFile,
#                                   storePassword, keyAlias, keyPassword). Passwords: that file, else LSK_STORE_PASS and
#                                   LSK_KEY_PASS, else typed at a terminal; never in a command line. again: a signed
#                                   file, or one whose output exists. Exit 1 when it fails, 2 refused
#
# Exit codes: 0 pass | 1 job failed, aborted or crashed | 2 refused | 3+ no connection (ssh's own code;
#   3 with a DOWN line: the SERVER answers but lsk-server is stopped there, its user can start it; 3 with a HUNG
#   line: lsk-server's process runs there but does not answer, its user restarts it; 255 none)
#   | 10 still running: wait at its max or at a quiet job (its watcher's line, then quiet:), or a one-step command
#   whose answer broke off, at LSK_RUN_WAIT_MIN (then: wait <job-id>) | 141 this command's own output was closed (| head): it stopped reading,
#   a job goes on on the SERVER.
#
# Optional <project>/.lskignore: extra rsync exclude patterns for push (a git worktree without one: its main tree's).
# LSK_PUSH_GIT=1 also sends .git (the folder, or a git worktree's file; needed only if the build reads git).
# Release signing material and secrets are never sent, in any case: *.jks *.keystore (not debug.keystore) *.p12 *.pfx
#   *.bks *.pem *.key keystore.properties signing.properties secrets.properties .env .env.* (push names them; a copy
#   an earlier push left on the SERVER goes, but for one that .lskignore excludes, or a folder of it: remove
#   <project>, then push). A line of .lskignore that is only "!" is ignored. LSK_PUSH_SIGNING=1 sends them.
# What git ignores is not sent either (git ls-files -o -i --exclude-standard, in the project and in each submodule and
#   nested repository: untracked and ignored; push names it, and a copy an earlier push left on the SERVER goes, but
#   for one in a folder .lskignore excludes, which rsync keeps whole, or one of over 10,000 paths .lskignore could
#   keep there, too many to name to rsync: push says so; remove <project>, then push).
#   Optional <project>/.lskinclude (a git worktree without one: its main tree's): what a build needs though git ignores
#   it, one path or rsync-style pattern per line, # comments (a folder only by one that ends in / or /***; push names
#   what it sends); never signing material. LSK_PUSH_IGNORED=1 sends all of it. With no .git in the project or above
#   it, push sends as before and says it could not ask git; with one there that git cannot use, or in a folder git
#   ignores, nothing.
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
#   LSK_ANSWER=auto|brief|full: a build's or a test's answer (auto: brief when stdout is not a terminal)
#   LSK_VIEW_OPEN=never: view --open never opens a browser nor asks; LSK_VIEW_IDLE_MIN=<minutes, 30>: view's end
#   LSK_ADDR_KNOWN_ONLY=1 (environment only): only the address this CLIENT knows, no mDNS or scan; else nothing
#   LSK_OWNER=<label, environment only>: this session's label on the SERVER (1 to 32 of A-Z a-z 0-9 . _ -; empty:
#     none); default: the first 8 characters of CLAUDE_CODE_SESSION_ID. What this CLIENT says, no permission
#   LSK_STORE_PASS, LSK_KEY_PASS=<environment only>: the upload key's passwords for sign and release when the
#     properties file has none (the key password defaults to the store's); only keytool, jarsigner and apksigner get them
# HTTP (opt-in, only if the host set LSK_BIND=0.0.0.0):
#   LSK_TRANSPORT=http LSK_SERVER=http://<ip>:8765 LSK_TOKEN=<token>

# The whole script is one { ... exit; } block, so bash reads all of it before it runs any of it:
# a git pull that rewrites this file while a long job runs cannot change what this run does.
{
set -euo pipefail

# leading options, in any order: --addr <ipv4>, --full or --brief (the answer, M-2), --detach (M-3)
ANSWER_OPT="" DETACH=0
while :; do
  case "${1:-}" in
    --addr) [[ "${2:-}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || { echo "usage: $0 --addr <server-ipv4> <job> [args...]"; exit 2; }
            LSK_ADDR="$2"; shift 2;;
    --full|--brief) ANSWER_OPT="${1#--}"; shift;;
    --detach) DETACH=1; shift;;
    *) break;;
  esac
done

# M-15: statusline, for Claude Code's status line, which runs it after each message: one segment from what
# ~/.cache/lsk/ holds, opening no connection, within 50 ms. So it is answered here, before this script reads anything
# else (python, the SERVER's lookup), with its own short reading of the three settings it needs: the environment, then
# lsk.local.conf (a key's last line, the key in any case, as conf_get below reads it). statusline --refresh: below.
if [[ "${1:-}" == statusline && $# == 1 ]]; then
  [[ "${LSK_TRANSPORT:-ssh}" == ssh ]] || exit 0
  sl_self="${BASH_SOURCE[0]}"
  while [[ -L "$sl_self" ]]; do
    sl_to="$(readlink "$sl_self")"; [[ "$sl_to" == /* || "$sl_self" != */* ]] || sl_to="${sl_self%/*}/$sl_to"; sl_self="$sl_to"
  done
  sl_dir=.; [[ "$sl_self" != */* ]] || sl_dir="${sl_self%/*}"
  sl_conf="${LSK_CONF:-$sl_dir/../lsk.local.conf}" sl_server="" sl_alias="" sl_user=""
  if [[ -f "$sl_conf" ]]; then
    shopt -s nocasematch
    while IFS= read -r sl_l || [[ -n "$sl_l" ]]; do
      sl_k="${sl_l%%=*}"; [[ "$sl_k" != "$sl_l" && -n "$sl_k" ]] || continue
      sl_k="${sl_k//[$' \t']/}"; sl_v="${sl_l#*=}"; sl_v="${sl_v#"${sl_v%%[!$' \t']*}"}"; sl_v="${sl_v%"${sl_v##*[!$' \t']}"}"
      case "$sl_k" in lsk_server_name) sl_server="$sl_v";; lsk_alias) sl_alias="$sl_v";; lsk_user) sl_user="$sl_v";; esac
    done < "$sl_conf"
    shopt -u nocasematch
  fi
  sl_server="${LSK_SERVER_NAME:-$sl_server}" sl_alias="${LSK_ALIAS:-$sl_alias}" sl_user="${LSK_USER:-$sl_user}"
  sl_alias="${sl_alias:-${sl_server:+$sl_server-lsk}}"
  [[ -n "$sl_alias" && -n "$sl_user" ]] || exit 0                 # no Lanstoke setup here: nothing at all
  # this session's label (M-8): LSK_OWNER (set and empty: none), else the first 8 characters of the session_id Claude
  # Code gives the command on stdin, else of CLAUDE_CODE_SESSION_ID. With none, all of this CLIENT's is its own
  sl_in="" sl_sid=""; [[ -t 0 ]] || { IFS= read -r -d '' -t 1 sl_in || true; }
  sl_re='"session_id"[[:space:]]*:[[:space:]]*"([A-Za-z0-9._-]+)"'
  [[ ! "$sl_in" =~ $sl_re ]] || sl_sid="${BASH_REMATCH[1]}"
  if [[ -n "${LSK_OWNER+set}" ]]; then sl_o="$LSK_OWNER"; else sl_o="${sl_sid:-${CLAUDE_CODE_SESSION_ID:-}}"; sl_o="${sl_o:0:8}"; fi
  export LC_ALL=C; [[ "$sl_o" =~ ^[A-Za-z0-9._-]{1,32}$ ]] || sl_o=""
  sl_c="$HOME/.cache/lsk"; sl_st="$sl_c/$sl_alias.state"; sl_q="$sl_c/$sl_alias.queue"
  [[ -f "$sl_st" ]] || sl_st=/dev/null; [[ -f "$sl_q" ]] || sl_q=/dev/null
  # a failed try of the last refresh (its time), if any: lsk ? when no answer was kept since
  sl_fail=0; { read -r sl_fail < "$sl_c/$sl_alias.fail"; } 2>/dev/null || true; [[ "$sl_fail" =~ ^[0-9]+$ ]] || sl_fail=0
  sl_rc=0; awk -v mode=statusline -v owner="$sl_o" -v failed="$sl_fail" -f "$sl_dir/lsk-state.awk" "$sl_st" "$sl_q" 2>/dev/null || sl_rc=$?
  # due (nothing kept, or kept 30 s ago or more): one refresh at a time (the lock folder, which the refresh removes;
  # one a killed refresh left goes after 2 min), at most one start in 30 s (the try stamp, read under the lock)
  if (( sl_rc == 3 )) && { [[ -d "$sl_c" ]] || mkdir -p "$sl_c" 2>/dev/null; }; then
    sl_lock="$sl_c/$sl_alias.refresh"
    if mkdir "$sl_lock" 2>/dev/null || { [[ -n "$(find "$sl_lock" -maxdepth 0 -mmin +2 2>/dev/null)" ]] \
         && rmdir "$sl_lock" 2>/dev/null && mkdir "$sl_lock" 2>/dev/null; }; then
      sl_now="$(date +%s)" sl_try=0; { read -r sl_try < "$sl_c/$sl_alias.try"; } 2>/dev/null || true
      if [[ "$sl_try" =~ ^[0-9]+$ ]] && (( sl_now - sl_try < 30 )); then rmdir "$sl_lock" 2>/dev/null || true
      else
        echo "$sl_now" > "$sl_c/$sl_alias.try" 2>/dev/null || true
        # in a session of its own where setsid is (Linux): Claude Code may stop the status line's command, never this
        if command -v setsid >/dev/null 2>&1; then setsid "$BASH" "$sl_self" statusline --refresh </dev/null >/dev/null 2>&1 &
        else "$BASH" "$sl_self" statusline --refresh </dev/null >/dev/null 2>&1 & fi
      fi
    fi
  fi
  exit 0
fi
# the refresh holds the lock folder statusline took for it: gone at its end, however it ends. A refresh that ends
# without state's answer kept (no SERVER found, no answer, a broken one: SL_OK unset) stamps <alias>.fail with the time
[[ "${1:-} ${2:-}" != "statusline --refresh" ]] || trap '[[ "${SL_OK:-0}" == 1 || -z "${ALIAS:-}" || -n "${LSK_NO_CACHE:-}" ]] \
  || { date +%s > "$HOME/.cache/lsk/$ALIAS.fail"; } 2>/dev/null; rmdir "$HOME/.cache/lsk/${ALIAS:-}.refresh" 2>/dev/null || true' EXIT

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
# The protocol (ROADMAP Step 2d): PROTOCOL in this clone holds this CLIENT's number, the lowest SERVER number it works
# with, and the features a SERVER took on after protocol 1. A SERVER announces its own at the end of ping's answer and
# of help's last line (protocol=<n> accepts=<n> features=<list>; none: Lanstoke from before, protocol 1), which is kept
# for 10 min in ANN_CACHE. This CLIENT tells its number (the leading word v=<n>) only to a SERVER that lists v.
PROTO_FILE="$(dirname "$(dirname "$SELF")")/PROTOCOL"
proto_get() {   # <KEY> <ERE>: its value in PROTOCOL when the whole of it matches, else empty (never executed)
  local v="" re="^($2)\$"
  [[ -f "$PROTO_FILE" ]] && v="$(awk -v k="$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { print v }' "$PROTO_FILE")"
  [[ "$v" =~ $re ]] && printf '%s' "$v"
  return 0
}
CLIENT_PROTOCOL="$(proto_get CLIENT_PROTOCOL '[0-9]{1,6}')"
CLIENT_ACCEPTS_MIN="$(proto_get CLIENT_ACCEPTS_MIN '[0-9]{1,6}')"
# base 10 (10#): a number written with a leading zero (08) is no octal, nor an error, in (( ))
[[ -z "$CLIENT_PROTOCOL" ]] || CLIENT_PROTOCOL=$((10#$CLIENT_PROTOCOL))
[[ -z "$CLIENT_ACCEPTS_MIN" ]] || CLIENT_ACCEPTS_MIN=$((10#$CLIENT_ACCEPTS_MIN))
KNOWN_FEATURES="$(proto_get SERVER_FEATURES '[a-z0-9,-]{0,200}')"
ANN_CACHE="$HOME/.cache/lsk/$ALIAS.protocol"
# M-8: this session's label. A command (never a query) carries owner=<label> right after its job word to a SERVER
# that announces owner; it keeps this CLIENT's sessions apart there (jobs mine; avd stop, box stop and cancel of
# another's are refused unless any-owner). LSK_OWNER (set and empty: none), else a Claude Code session's id, its
# first 8 characters (agents of one session share it: each sets its own LSK_OWNER), else none
OWNER_RE='^[A-Za-z0-9._-]{1,32}$'
is_label() { local LC_ALL=C; [[ "$1" =~ $OWNER_RE ]]; }   # byte by byte: in a UTF-8 locale [A-Za-z] takes é
no_label() { echo "REFUSE not sent: LSK_OWNER=${OWNER:0:40} is no label (1 to 32 of A-Z a-z 0-9 . _ -; empty: none)"; }
if [[ -n "${LSK_OWNER+set}" ]]; then OWNER="$LSK_OWNER"; else OWNER="${CLAUDE_CODE_SESSION_ID:-}"; OWNER="${OWNER:0:8}"
  is_label "$OWNER" || OWNER=""; fi

log() { printf 'lsk-client: %s\n' "$*" >&2; }
TMO="$(command -v timeout || command -v gtimeout || true)"   # a time limit for a command (bounded, update)
bounded() {   # <seconds> <command...>: the command, stopped after <seconds>: by timeout (gtimeout), else a watchdog
  local s="$1" p w rc; shift
  if [[ -n "$TMO" ]]; then "$TMO" "$s" "$@"; return; fi
  "$@" & p=$!
  { sleep "$s"; kill "$p"; } >/dev/null 2>&1 & w=$!
  wait "$p" && rc=0 || rc=$?
  kill "$w" 2>/dev/null; return "$rc"
}

# Brief answers (M-2). A brief answer of a build, a test or an AVD's boot (gradle, test, build, itest, device <avd>
# instrument or orchestrate, avd start, and run with those) keeps the lines client/answer-lines.tsv names: ACK, QUEUED,
# REFUSE, DOWN, HUNG, ERROR, RESULT, artifact:, tests:, the AVD's boot, hints, the first ERR_BRIEF lines of the errors
# block and the first CRASH_BRIEF of the crash block, each with a pointer to the rest; of a boot's stage lines only
# the last, for a boot that did not end booted (M-6); of an am instrument run's FAILED lines the first FAILED_BRIEF,
# with their reasons while FAILED_WHYS bytes last (M-5); a last line counts what was left out and
# names _out/<job-id>/job.log, which holds all of it. The one-step commands leave out rsync's counts and the
# "pulled" line too. The exit code is the same either way: it is read from the whole answer.
# --full or --brief, else LSK_ANSWER (environment or lsk.local.conf: auto, brief or full), else ANSWER_DEFAULT;
# auto: brief when stdout is not a terminal (a Claude session, a pipe, a file), full at a terminal.
ANSWER_DEFAULT=auto   # decision D-8 (the maintainer's): auto, or full to make brief answers opt-in
ANSWER_LINES="$(dirname "$SELF")/answer-lines.tsv"
ERR_LIMIT=80 CRASH_LIMIT=40     # lsk-job's own limits for the two blocks (client/tests/answer-lines.py compares)
ERR_BRIEF=10 CRASH_BRIEF=5      # what a brief answer shows of them
# the FAILED lines of an am instrument run (M-5) a brief answer shows: 3 at most (2 when more failed: the tests: line
# then names them all), with their stack's first line while these bytes last (each cut to FAILED_WHY), else the name
FAILED_BRIEF=3 FAILED_WHYS=180 FAILED_WHY=100
ANSWER="${ANSWER_OPT:-$(lower "${LSK_ANSWER:-$(conf_get LSK_ANSWER)}")}"; ANSWER="${ANSWER:-$ANSWER_DEFAULT}"
case "$ANSWER" in auto|brief|full) ;; *) log "LSK_ANSWER=$ANSWER is not auto, brief or full: $ANSWER_DEFAULT"; ANSWER="$ANSWER_DEFAULT";; esac
if [[ "$ANSWER" == brief ]] || { [[ "$ANSWER" == auto ]] && [[ ! -t 1 ]]; }; then BRIEF=1; else BRIEF=0; fi
BRIEF_COPY=0   # set by the one-step commands in a brief answer: push and pull say less

# ---- words answered on this CLIENT alone, before any SERVER is looked for ------------------------------
SKILL_DIR="$(dirname "$(dirname "$SELF")")/client/skills/lsk-android-remote"
SKILL_MD="$SKILL_DIR/SKILL.md"
SIGN_PY="$(dirname "$SELF")/lsk-sign.py"   # sign, and release's signing: the passwords stay in it, never in bash
RESULTS_PY="$(dirname "$SELF")/lsk-results.py"   # the results index (M-13): add, show, and results sync's plan
usage() {   # this script's header: every command, the settings, the exit codes
  awk 'NR > 3 && /^#/ { sub(/^# ?/, ""); print; next } NR > 3 { exit }' "$SELF"
  echo; echo "The SERVER's jobs in detail: lsk-client.sh help (its last line names the commit the SERVER runs)."
}
skill_hook() {   # the hook command in the skill's frontmatter (YAML, single-quoted), or empty
  awk '/^---$/ { n++; next } n == 1 && /^ *command: / { sub(/^ *command: */, ""); print; exit }' "$SKILL_MD" \
    | sed -e "s/^'//" -e "s/'\$//" -e "s/''/'/g"
}
# M-14 (b, c), M-15: state's answer, read in short by one reader (the skill's hook, brief, brief --stop, statusline)
STATE_AWK="$(dirname "$SELF")/lsk-state.awk"
SETTINGS_JSON="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"   # Claude Code's user settings: the hooks install.sh offers
said_name() { local s="${1//[^A-Za-z0-9._-]/_}"; printf '%s' "${s:0:100}"; }   # a session's id as a file name (NTFS too)
brief_cmd() {   # brief [--stop] (M-14 b, c): what a SessionStart hook (with --stop, a Stop hook) of Claude Code prints:
                # one line as the JSON it reads, or nothing. Never fails; at most 5 s: brief --fetch asks the SERVER and
                # is stopped after 4 s. No answer (no setup, not found, DOWN, HUNG, no state, too slow): nothing
  local stop=0 in="" sid="" o="$OWNER" f out key said re='"session_id"[[:space:]]*:[[:space:]]*"([A-Za-z0-9._-]+)"'
  case "$*" in --stop) stop=1;; "") ;; *) echo "usage: brief [--stop]"; return 2;; esac
  [[ "${LSK_TRANSPORT:-ssh}" == ssh ]] || return 0
  [[ -t 0 ]] || { IFS= read -r -d '' -t 1 in || true; }       # the hook's input, for its session_id
  [[ ! "$in" =~ $re ]] || sid="${BASH_REMATCH[1]}"
  # this session's label: LSK_OWNER, else CLAUDE_CODE_SESSION_ID's first 8 characters (Claude Code gives a hook the
  # session's id there and in its input), else the input's
  [[ -n "${LSK_OWNER+set}" || -n "$o" ]] || o="${sid:0:8}"
  is_label "$o" || o=""
  if (( stop )); then
    [[ -n "$o" ]] || return 0                                   # no label: nothing there is this session's
    [[ -e "$HOME/.cache/lsk/owners/label-$o" ]] || return 0     # it sent no command from here: it left nothing running
  fi
  f="$(mktemp)" || return 0
  if bounded 4 "$BASH" "$SELF" brief --fetch < /dev/null > "$f" 2>/dev/null; then
    if (( ! stop )); then
      awk -v mode=brief -v owner="$o" -v event=SessionStart -f "$STATE_AWK" "$f" 2>/dev/null || true
    else
      # once a session and state: the key of what it said last is kept under the session's id; a new key is said
      out="$(awk -v mode=stop -v owner="$o" -f "$STATE_AWK" "$f" 2>/dev/null)" || out=""
      key="${out%%$'\n'*}" said="$HOME/.cache/lsk/said/$(said_name "${sid:-${CLAUDE_CODE_SESSION_ID:-label-$o}}").stop"
      # only a whole answer (its cursor line) says what is left; a failed one keeps the key said last
      if grep -q '^cursor: ' "$f" && [[ "$(cat "$said" 2>/dev/null)" != "$key" ]]; then
        [[ "$out" != *$'\n'* ]] || printf '%s\n' "${out#*$'\n'}"
        { mkdir -p "${said%/*}" && printf '%s\n' "$key" > "$said"
          find "${said%/*}" "$HOME/.cache/lsk/owners" -type f -mtime +14 -exec rm -f {} +; } 2>/dev/null || true
      fi
    fi
  fi
  rm -f "$f"
  return 0
}
view_cmd() {   # view [--open [--yes]] | view stop|url|status (M-18): the live status page on this CLIENT's 127.0.0.1
               # (lib/lsk-view.py), started or reused, its URL in one line; opened only after a yes. Nothing goes over
               # SSH here: the page's own process asks state (statusline --refresh) while a page is connected
  local vpy vs idle w low=() use="usage: view [--open [--yes]] | view stop | view url | view status"
  vpy="$(dirname "$(dirname "$SELF")")/lib/lsk-view.py" vs="$HOME/.cache/lsk/$ALIAS.view.json"
  [[ -n "$ALIAS" && -n "$USERN" ]] || {
    echo "no server set up for this laptop (no LSK_SERVER_NAME/LSK_USER in $LSK_CONF): run client/install.sh"; return 3; }
  case "${1:-}" in
    stop|status|url)
      [[ $# == 1 ]] || { echo "$use"; return 2; }
      [[ "$1" != url ]] || { python3 -I "$vpy" ctl "$vs" url || { echo "view: not running (lsk-client.sh view starts it)"; return 1; }; return 0; }
      python3 -I "$vpy" ctl "$vs" "$1"; return;;
  esac
  for w in "$@"; do [[ "$w" == --open || "$w" == --yes ]] || { echo "$use"; return 2; }; done
  if ! python3 -I "$vpy" ctl "$vs" url > /dev/null; then
    idle="${LSK_VIEW_IDLE_MIN:-$(conf_get LSK_VIEW_IDLE_MIN)}"; idle="${idle:-30}"
    [[ "$idle" =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo "view: LSK_VIEW_IDLE_MIN=$idle is no number of minutes"; return 2; }
    mkdir -p "$HOME/.cache/lsk"
    ! command -v setsid > /dev/null 2>&1 || low=(setsid)     # its own session: a closed terminal does not end it
    nohup ${low[@]+"${low[@]}"} nice -n 10 python3 -I "$vpy" serve client --state "$vs" --idle-min "$idle" --client "$SELF" \
      --cache "$HOME/.cache/lsk" --alias "$ALIAS" --out-root "$OUT_ROOT" >> "$HOME/.cache/lsk/$ALIAS.view.out" 2>&1 < /dev/null &
    python3 -I "$vpy" ctl "$vs" wait > /dev/null || { echo "view: failed to start; see ~/.cache/lsk/$ALIAS.view.out"; return 1; }
  fi
  python3 -I "$vpy" ctl "$vs" show --side CLIENT --conf "$LSK_CONF" "$@"
}
case "${1:-}" in
  -h|--help) usage; exit 0;;
  "") usage; exit 2;;
  skill) [[ -f "$SKILL_MD" ]] || { echo "no skill at $SKILL_MD"; exit 1; }
         beside=(); for f in "$SKILL_DIR"/*.md; do [[ "$f" == "$SKILL_MD" || ! -f "$f" ]] || beside+=("$(basename "$f" .md)"); done
         # skill <name>: a file of the skill's folder by its name (reference, results.md), never a path
         n="${2:-}"; n="${n%.md}"
         if [[ $# -gt 2 || ( $# == 2 && ( ! "$n" =~ ^[A-Za-z0-9_-]+$ || ! -f "$SKILL_DIR/$n.md" ) ) ]]; then
           why="no such file of the skill"; [[ $# == 2 ]] || why="one name at most"
           echo "$why: ${*:2} (lsk-client.sh skill [<name>]: $(IFS='|'; echo "${beside[*]:-}"))"; exit 2
         fi
         [[ $# == 2 && "$n" != SKILL ]] && { cat "$SKILL_DIR/$n.md"; exit 0; }
         awk 'NR == 1 && /^---$/ { fm = 1; next } fm && /^---$/ { fm = 0; next } !fm && (on || NF) { on = 1; print }' "$SKILL_MD"
         (( ${#beside[@]} == 0 )) || echo "the skill's other files, read when it sends a session there: $(printf '%s.md ' "${beside[@]}")(lsk-client.sh skill <name>)"
         exit 0;;
  check) exec "$(dirname "$(dirname "$SELF")")/client/install.sh" check;;
  results) # results [<n>] [mine] [fail] [project=<name>]: the results index, read here with no SSH (M-13); results
           # sync reaches the SERVER: below
         [[ "${2:-}" == sync ]] || exec python3 -I "$RESULTS_PY" show "${OUT_ROOT:--}" "${OWNER:--}" "${@:2}";;
  sign)  shift; exec python3 -I "$SIGN_PY" sign "$@";;
  view)  shift; view_cmd "$@"; exit;;     # M-18: this CLIENT's live status page; no SSH here
  brief) [[ "${2:-}" == --fetch && $# == 2 ]] || { brief_cmd "${@:2}"; exit; };;   # brief --fetch: below, after the lookup
  statusline) [[ "${2:-}" == --refresh && $# == 2 ]] || { echo "usage: statusline"; exit 2; };;   # statusline: at the top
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
    if [[ -z "$out" ]]; then echo "it ends with exit $rc and tells the session nothing: this CLIENT and the SERVER run one commit, nothing moved, nothing of this CLIENT's runs there"
    else printf '%s' "$out" | python3 -I -c 'import json, sys
try:
    d = json.load(sys.stdin)
    print("it ends with exit %s and tells the session:" % sys.argv[1])
    print("  " + d["hookSpecificOutput"]["additionalContext"].rstrip().replace("\n", "\n  "))
except (ValueError, KeyError, TypeError):
    print("it ends with exit %s; its output is not the JSON Claude Code expects:" % sys.argv[1]); sys.stdout.flush()
    sys.exit(1)' "$rc" || printf '%s\n' "$out"; fi
    # M-14 (b, c): the hooks client/install.sh offers to put in Claude Code's settings: there or not, and what each
    # would say now (brief --stop as a session of its own, lsk-hook-preview, which it said nothing to yet)
    have="$(python3 -I -c 'import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        d = json.load(f)
    h = d.get("hooks", {}) if isinstance(d, dict) else None
    if not isinstance(h, dict):
        raise ValueError
except FileNotFoundError:
    print("none none"); sys.exit()
except (OSError, ValueError, UnicodeDecodeError):
    print("broken broken"); sys.exit()
def has(event, stop):
    for group in h.get(event) or []:
        for one in (group.get("hooks") or []) if isinstance(group, dict) else []:
            c = one.get("command", "") if isinstance(one, dict) else ""
            if isinstance(c, str) and "lsk-client.sh brief" in c and ("--stop" in c) == stop:
                return "yes"
    return "no"
print(has("SessionStart", False), has("Stop", True))' "$SETTINGS_JSON")"
    for ev in SessionStart Stop; do
      if [[ "$ev" == Stop ]]; then a=" --stop" there="${have#* }"; else a="" there="${have%% *}"; fi
      case "$there" in
        yes) there="in $SETTINGS_JSON";;
        broken) there="$SETTINGS_JSON is no JSON settings file Claude Code reads";;
        *) there="not in $SETTINGS_JSON (client/install.sh offers it)";;
      esac
      echo "the $ev hook (lsk-client.sh brief$a): $there"
      rm -f "$HOME/.cache/lsk/said/lsk-hook-preview.stop"
      out="$(printf '{"hook_event_name":"%s","session_id":"lsk-hook-preview"}' "$ev" | "$BASH" "$SELF" brief$a 2>/dev/null)" || true
      rm -f "$HOME/.cache/lsk/said/lsk-hook-preview.stop"
      if [[ -z "$out" && "$ev" == Stop ]]; then
        echo "  it says nothing now: this session (label ${OWNER:-none: LSK_OWNER, CLAUDE_CODE_SESSION_ID}) leaves nothing running there"
      elif [[ -z "$out" ]]; then echo "  it says nothing now: nothing of this CLIENT runs there, or the SERVER did not answer within 5 s"
      else printf '%s' "$out" | python3 -I -c 'import json, sys
d = json.load(sys.stdin)
print("  it shows the person: " + d["systemMessage"] if "systemMessage" in d else
      "  it tells the session: " + d["hookSpecificOutput"]["additionalContext"])' 2>/dev/null || printf '  %s\n' "$out"; fi
    done
    exit 0;;
esac
# release: the upload key's passwords, when this shell has them, reach no SERVER lookup (ssh -O check, ssh-keyscan,
# nc), no ssh and no rsync: unexported here, before any of them runs; release_cmd hands them to lsk-sign.py by name
[[ "${1:-}" != release ]] || export -n LSK_STORE_PASS LSK_KEY_PASS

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
  case "$job" in   # this transport posts every word as it is (sign, answered above, never gets here)
    brief|statusline) exit 0;;   # a hook, the status line: they read state over SSH only, and say nothing here
    release) echo "release needs the SSH transport (unset LSK_TRANSPORT): over http every word would be posted to the" \
                  "SERVER, the key's words with them"; exit 2;;
  esac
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
elif [[ "${1:-} ${2:-}" == "brief --fetch" || "${1:-} ${2:-}" == "statusline --refresh" || "${LSK_ADDR_KNOWN_ONLY:-}" == 1 ]]; then
  # a hook, the status line: only the address this CLIENT knows (LSK_ADDR, the kept one) when it presents the SERVER's
  # key within 2 s; else nothing, quietly (never mDNS or a scan at each session's start; the next command finds it).
  # LSK_ADDR_KNOWN_ONLY=1: the same for any command (view's page sets it for what it asks)
  ADDR="${LSK_ADDR:-$c}"; [[ -n "$ADDR" ]] && key_matches "$ADDR" 2 || exit 0
else
  NOT_FOUND="REFUSE server '$ALIAS' not found on the local network (is it on, and on this network?)"
  # update goes on without it: this CLIENT's own clone is updated all the same; version tells this CLIENT's side
  ADDR="$(find_server)" || { [[ "${1:-}" =~ ^(update|version)$ ]] || { echo "$NOT_FOUND"; exit 3; }; ADDR=""; }
fi
[[ -n "${LSK_NO_CACHE:-}" ]] || { mkdir -p "$(dirname "$CACHE")"; printf '%s\n' "$ADDR" >"$CACHE"; }
SSH_CMD="ssh $(printf '%q ' "${SSH_OPTS[@]}")"
REMOTE="$USERN@$ADDR"

check_words() {   # each word: 1 to 256 of these characters (as the gate and lsk-server check); a refusal names the rule
  local w why LC_ALL=C   # byte by byte: in a UTF-8 locale [A-Za-z] takes letters such as é
  for w in "$@"; do
    [[ "$w" =~ ^[A-Za-z0-9._:=,/@+*#$%-]{1,256}$ ]] && continue
    why=""
    [[ "$w" =~ ^[A-Za-z0-9._:=,/@+*#$%-]*$ ]] || why="letters, digits and ._:=,/@+*#\$%- only"
    (( ${#w} <= 256 )) || why="${why:+$why; }${#w} characters; at most 256"
    [[ -n "$w" ]] || why="an empty word; at least 1 character"
    (( ${#w} <= 80 )) || w="${w:0:60}..."
    echo "bad word: $w ($why)"; exit 2
  done
}
# Queries only read on the SERVER (lsk-server.py's is_query): one that never got through is sent again.
is_query() {
  [[ "$1" =~ ^(ping|help|status|projects|jobs|log|events|state|follow|errors|queue)$ ]] ||
    [[ "$1" == avd && "${2:-}" =~ ^(list|images|log)$ ]] || [[ "$1" == sdk && "${2:-}" == list ]] ||
    [[ "$1" == reserve && "${2:-}" == list ]]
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

# ---- the protocol (ROADMAP Step 2d) -------------------------------------------------------------------------
# What the SERVER announced: ANN is "protocol=<n> accepts=<n> features=<list>", or none (a SERVER from before the
# handshake, protocol 1), or empty (not known in this run); ANN_FRESH=1 once a ping of this run said it. Only what was
# said in this run refuses a request here: a kept announcement may let a word through, never hold one back (the SERVER
# may have been updated since). A rollback under a kept one costs one refused try, before anything runs (stream_job);
# NOV=1 from then on: this run sends no v=<n> again, whatever a later ping announces (one resend, never a loop).
ANN="" ANN_FRESH=0 VWORD=() NOV=0 OWORD=()
ANN_RE='^protocol=[0-9]{1,6} accepts=[0-9]{1,6} features=[a-z0-9,-]{0,200}$'
ann_from() {   # <a PONG line, or help's last line>: ANN from its last three words
  local a
  a="$(sed -nE 's/.* (protocol=[0-9]{1,6} accepts=[0-9]{1,6} features=[a-z0-9,-]{0,200})$/\1/p' <<<"$1" | head -1)"
  [[ "$a" =~ $ANN_RE ]] || a=none
  ANN="$a"
}
ann_keep() {   # ANN into ANN_CACHE (not with LSK_NO_CACHE: install.sh check writes nothing)
  [[ -n "${LSK_NO_CACHE:-}" ]] && return 0
  { mkdir -p "$(dirname "$ANN_CACHE")" && printf '%s\n' "$ANN" > "$ANN_CACHE"; } 2>/dev/null || true
}
ann_cached() {   # ANN from ANN_CACHE when it is younger than 10 min and well formed; 1 when not
  local a
  [[ -n "$(find "$ANN_CACHE" -mmin -10 2>/dev/null)" ]] || return 1
  a="$(head -1 "$ANN_CACHE" 2>/dev/null)" || return 1
  [[ "$a" == none || "$a" =~ $ANN_RE ]] || return 1
  ANN="$a"
}
ann_ask() {   # ping now, for at most 15 s: ANN from its answer, kept; 1 when no PONG came (DOWN, HUNG, no connection, no
              # answer in time: the request itself says why). A push or a request never waits longer on it
  local out
  out="$( { bounded 15 ssh "${SSH_OPTS[@]}" ${MUX_OPTS[@]+"${MUX_OPTS[@]}"} -T "$REMOTE" ping 2>/dev/null || true; } | head -1)"
  [[ "$out" == "PONG "* ]] || return 1
  ann_from "$out"; ANN_FRESH=1; ann_keep
}
ann_forget() { rm -f "$ANN_CACHE"; ANN="" ANN_FRESH=0; }
ann_field() {   # <protocol|accepts|features>: its value in ANN (protocol 1, accepts 1 and no features for none)
  if [[ "$ANN" != protocol=* ]]; then case "$1" in features) echo "";; *) echo 1;; esac; return 0; fi
  sed -nE "s/.*(^| )$1=([^ ]*).*/\\2/p" <<<"$ANN"
}
ann_has() { [[ "$ANN" == protocol=* && ",$(ann_field features)," == *",$1,"* ]]; }
proto_misfit() {   # why this CLIENT and the SERVER (ANN) do not fit, naming the side to update and how; empty: they fit.
                   # A SERVER that announces nothing is Lanstoke from before, which fits: only a declared number is refused
  local s a
  [[ "$ANN" == protocol=* ]] || return 0
  s="$(ann_field protocol)"; a="$(ann_field accepts)"; s=$((10#$s)); a=$((10#$a))
  if [[ -n "$CLIENT_ACCEPTS_MIN" ]] && (( 10#$s < 10#$CLIENT_ACCEPTS_MIN )); then
    echo "the SERVER speaks Lanstoke protocol $s; this CLIENT (protocol ${CLIENT_PROTOCOL:-?}) works with SERVERs of protocol" \
         "$CLIENT_ACCEPTS_MIN and later. Update the SERVER: SERVER: server/install.sh update, or CLIENT: lsk-client.sh update" \
         "where the SERVER's user set LSK_REMOTE_UPDATE=on"
  elif [[ -n "$CLIENT_PROTOCOL" ]] && (( 10#$CLIENT_PROTOCOL < 10#$a )); then
    echo "this CLIENT speaks Lanstoke protocol $CLIENT_PROTOCOL; the SERVER (protocol $s) serves CLIENTs of protocol $a and" \
         "later. Update the CLIENT: CLIENT: lsk-client.sh update, or git pull in its clone"
  fi
}
need() { echo "$1 $2"; }
needed() {   # <job words...>: "<feature> <word>" for each word only a SERVER with that feature knows (PROTOCOL's
             # SERVER_FEATURES but v: protocol-surface.py holds the two lists together), by its place in the request
  local w
  case "${1:-}" in
    state) need state state;;
    queue) need queue queue;;
    reserve) need reserve reserve;;
    follow) need follow follow;;
    errors) need errors errors;;
    jobs) for w in "${@:2}"; do if [[ "$w" == owner=* ]]; then need owner owner=; elif [[ "$w" == running ]]; then need owner running
          elif [[ "$w" == kind=* ]]; then need jobs-kind kind=; fi; done;;
    cancel) if [[ "${3:-}" == any-owner ]]; then need owner any-owner; fi;;
    box) if [[ "${3:-}" == any-owner ]]; then need owner any-owner; fi;;
    gradle) for w in "${@:3}"; do [[ "$w" != queue=no ]] || need queue-no queue=no; done;;
    test) for w in "${@:4}"; do [[ "$w" != queue=no ]] || need queue-no queue=no; done;;
    avd) if [[ "${2:-}" == setup ]]; then need setups "avd setup"; fi
         if [[ "${2:-}" == keep ]]; then need keep "avd keep"; fi
         if [[ "${2:-}" == stop && "${4:-}" == any-owner ]]; then need owner any-owner; fi
         if [[ "${2:-}" == start ]]; then for w in "${@:4}"; do [[ "$w" != setup=* ]] || need setups "setup="
                                                               [[ "$w" != queue=* ]] || need queue "queue="; done; fi;;
    device) if [[ "${3:-}" == dismiss-dialogs ]]; then need dismiss-dialogs dismiss-dialogs; fi
            if [[ "${3:-}" =~ ^(instrument|orchestrate)$ ]]; then for w in "${@:5}"; do [[ "$w" != root ]] || need root root; done; fi;;
  esac
  return 0
}
unknown_word() {   # <needed lines>: the first word whose feature the SERVER (ANN) lacks, or nothing
  local f w
  while read -r f w; do [[ -z "$f" ]] || ann_has "$f" || { printf '%s' "$w"; return 0; }; done <<<"$1"
  return 0
}
proto_gate() {   # <job words...> | push: before a request goes (and before a push, whose rsync no gate sees): this CLIENT
                 # and the SERVER fit, and the SERVER knows each word that needs a feature; else one REFUSE line, exit 2,
                 # nothing sent. Sets VWORD, the leading word to send (none for ping, help, update and events, which no
                 # SERVER refuses for a number). A command and a word of a feature ask the SERVER (ping) when nothing
                 # is kept; a query uses what is kept; a push always asks once in its run (a kept announcement may
                 # predate a SERVER that raised its lowest number: refused before the push, not after it)
  local need why w kept=""
  VWORD=() OWORD=()
  case "${1:-}" in ping|help|update|events) return 0;; esac
  if [[ -n "$OWNER" ]] && ! is_label "$OWNER"; then no_label; return 2; fi
  need="$(needed "$@")"
  # a rollback found in a subshell of this run (a stream, a wait's poll) forgot the announcement there and kept what
  # the SERVER said then: what this shell holds is stale once the kept file says otherwise (so one recovery a run)
  if [[ -n "$ANN" && -z "${LSK_NO_CACHE:-}" ]]; then
    { read -r kept < "$ANN_CACHE"; } 2>/dev/null || true
    [[ "$kept" == "$ANN" ]] || ANN="" ANN_FRESH=0
  fi
  [[ -n "$ANN" ]] || ann_cached || true
  if [[ "$1" == push ]] && (( ! ANN_FRESH )); then ann_ask || [[ -n "$ANN" ]] || return 0
  elif [[ -z "$ANN" ]] && { [[ -n "$need" ]] || ! is_query "$@"; }; then ann_ask || return 0; fi
  [[ -n "$ANN" ]] || return 0
  if (( ! ANN_FRESH )) && [[ -n "$(proto_misfit)$(unknown_word "$need")" ]]; then ann_ask || return 0; fi
  why="$(proto_misfit)"
  if [[ -n "$why" ]]; then echo "REFUSE not sent: $why (ping, help and update still work)"; return 2; fi
  w="$(unknown_word "$need")"
  if [[ -n "$w" ]]; then
    echo "REFUSE not sent: the SERVER does not know \"$w\" (it speaks Lanstoke protocol $(ann_field protocol), from before" \
         "that word). Update the SERVER: SERVER: server/install.sh update, or CLIENT: lsk-client.sh update where its user" \
         "set LSK_REMOTE_UPDATE=on; or send the request without it"
    return 2
  fi
  if (( ! NOV )) && [[ "$1" != push && -n "$CLIENT_PROTOCOL" ]] && ann_has v; then VWORD=("v=$CLIENT_PROTOCOL"); fi
  # M-8: the label goes with a command, after its job word; not with a request at the gate's limits (60 words, 4000
  # bytes, stream counted), which then goes without it
  if [[ -n "$OWNER" && "$1" != push ]] && ! is_query "$@" && ann_has owner && owner_fits "$@"; then OWORD=("owner=$OWNER")
    # M-14 (c): this label sent a command from here: only then may its session's Stop hook (brief --stop) ask state
    { mkdir -p "$HOME/.cache/lsk/owners" && : > "$HOME/.cache/lsk/owners/label-$OWNER"; } 2>/dev/null || true
  fi
  return 0
}
owner_fits() {   # <job words...>: whether the request keeps to the gate's limits with owner=<label> in it
  local IFS=' ' req
  req="stream $* owner=$OWNER"
  (( $# < 60 && ${#req} <= 4000 ))
}
refused_word() {   # <file>: whether it holds only a refusal a SERVER from before the handshake gives a request that led
                   # with v=<n>, before anything ran: its lsk-server took the word for a job it does not know (jobs:),
                   # or its gate counted it against the request's limits, 60 words and 4000 bytes (usage:)
  local line
  (( $(wc -l < "$1") == 1 )) || return 1         # (( )): macOS's wc pads the count with blanks
  line="$(cat "$1")"
  [[ "$line" == "REFUSE malformed request. jobs: "* || "$line" == "REFUSE malformed request. usage: "* ]]
}

first_line_filter() {  # <flag-file> [<refused-file> [<label-file>]]: passes the answer on. A first line saying the
                       # SERVER does not know the word "stream" (a SERVER from before resumable answers: no "events"
                       # among its jobs) is swallowed instead, and <flag-file> made. With <refused-file> (the request
                       # led with the protocol word v=<n>), a first line "REFUSE malformed request. ..." and all after
                       # it go there instead: so a SERVER from before the handshake refuses that word, before anything
                       # runs. With <label-file> (M-8: the request carried owner=<label> under a kept announcement), a
                       # refusal before any other line of the job (after STREAM <id>) goes there with all after it.
  local first second
  if IFS= read -r first; then
    if [[ -n "${2:-}" && "$first" == "REFUSE malformed request. "* ]]; then
      { printf '%s\n' "$first"; cat; } >"$2"; return 0
    fi
    if [[ -n "${3:-}" && "$first" == "REFUSE "* && "$first" != "REFUSE malformed request. "* ]]; then
      { printf '%s\n' "$first"; cat; } >"$3"; return 0      # an answer not framed (a SERVER from before streams)
    fi
    if [[ -n "${3:-}" && "$first" == "STREAM "* ]]; then
      if ! IFS= read -r second; then printf '%s\n%s' "$first" "$second"; return 0; fi    # cut short: as it came
      if [[ "$second" == "REFUSE "* ]]; then { printf '%s\n' "$first" "$second"; cat; } >"$3"; return 0; fi
      printf '%s\n' "$first"; first="$second"
    fi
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
gate_lines_out() {   # <file>: drops the DOWN and HUNG lines a gate put in a part of a resumable answer (a released gate
                     # writes DOWN on stdout; this one writes both on stderr there), and the newline right before
                     # one: they are not the event file's bytes, and counted they would put from= past it (a RESULT
                     # line could be skipped). A gate line ends what a gate sends; a newline that was the answer's
                     # own comes again with the resume.
  python3 -I -c 'import re, sys
p = sys.argv[1]
with open(p, "rb") as f:
    b = f.read()
out = []
for seg in re.split(rb"(?<=\n)", b):
    if seg.startswith((b"DOWN lsk-server ", b"HUNG lsk-server ")):
        if out and out[-1].endswith(b"\n"):
            out[-1] = out[-1][:-1]
        continue
    out.append(seg)
c = b"".join(out)
if c != b:
    with open(p, "wb") as f:
        f.write(c)' "$1"
}

end_fragment() {   # <raw-file> <stream-id>: drop an END line the link cut short (it is not the job's output; counted,
                   # it would put from= past the event file). Kept, it costs one more resume and a mangled line.
  local part
  [[ -n "$(tail -c 1 "$1")" ]] || return 0               # the file ends with a whole line
  part="$(tail -n 1 "$1")"
  (( ${#part} >= 4 )) && [[ "END $2 exit=" == "$part"* ]] || return 0
  head -c "$(( $(wc -c <"$1") - ${#part} ))" "$1" >"$1.cut" && mv "$1.cut" "$1"
}

# This command's own output closed (a reader such as `head -1` went away, L-30): at the next line it writes there
# (at once while Gradle prints; in a brief answer, at the next line it keeps), it ends with GONE, the shell's code
# for SIGPIPE, and never resumes, polls, pulls or cancels; a command goes on on the SERVER. Seen as
# tee_out ending with 3: tee itself goes on silently where SIGPIPE is ignored (a parent may have ignored it, and
# then no child here can take it back), until the whole answer is read.
GONE=141
QUERY_RETRY=1   # 0: a query that got no answer is not sent again (wait, in its last minute)
tee_out() {   # <file> [a]: stdin to <file> (appended with a) and to stdout, byte for byte, as tee; but ends at once,
              # with 3, when stdout is closed
  python3 -I -c 'import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL)   # Ctrl-C ends it as it ends tee, with no traceback
f = open(sys.argv[1], "ab" if len(sys.argv) > 2 else "wb", buffering=0)
while True:
    b = os.read(0, 65536)
    if not b:
        break
    f.write(b)
    v = memoryview(b)
    while v:
        try:
            v = v[os.write(1, v):]
        except BrokenPipeError:
            sys.exit(3)' "$@"
}
gone() {   # <raw-file>: for a command (a framed answer), one note on stderr, which may be closed too: it goes on
  local sid id
  sid="$( { head -1 "$1" 2>/dev/null || true; } | sed -n "$SID_SED")"
  id="$( { grep -m1 -oE '^ACK [0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+' "$1" 2>/dev/null || true; } | cut -d' ' -f2)"
  rm -f "$1.err"
  [[ -n "$sid" ]] || return 0
  if [[ -n "$id" ]]; then log "output closed: stopped reading; $id goes on on $ALIAS (lsk-client.sh log $id)" || true
  else log "output closed: stopped reading; the command goes on on $ALIAS (lsk-client.sh events $sid from=0)" || true; fi
}

stream_job() {   # <raw-file> <job words...>: the job's whole answer on stdout. A command's answer starts with
                 # "STREAM <id>" and ends with "END <id> exit=<n>" (lsk-server.py). When the connection drops
                 # before END, the SERVER is found again and the rest asked for from the bytes already here
                 # (events <id> from=<n>), for up to LSK_RESUME_MIN minutes (30). A command is never sent
                 # twice; a query that never got through is, up to 3 times. Returns ssh's last exit code,
                 # 0 once a command's answer is complete, or $GONE as soon as this command's own output is closed
                 # (L-30): then nothing is resumed or sent again, and nothing is cancelled on the SERVER.
  local raw="$1" rc sid n tries=0 nap="${LSK_RESUME_NAP:-5}" t0=$SECONDS limit=$(( ${LSK_RESUME_MIN:-30} * 60 ))
  local mux=() pre=(stream) ps nov="" noo=""
  shift
  short_request "$@" && mux=(${MUX_OPTS[@]+"${MUX_OPTS[@]}"})
  # a query's answer is never framed; nor is any answer of a SERVER that refused the word lately
  if is_query "$@" || [[ -n "$(find "$NOSTREAM" -mmin -10 2>/dev/null)" ]]; then pre=(); fi
  # VWORD (proto_gate): this CLIENT's protocol number, first; a refusal of it goes to $raw.nov, never to stdout
  # OWORD (proto_gate): this session's label, right after the job word (M-8); under a kept announcement, a refusal
  # before the job said anything goes to $raw.noo (a SERVER rolled back to one that does not know the word)
  (( ${#VWORD[@]} )) && nov="$raw.nov"
  (( ${#OWORD[@]} && ! ANN_FRESH )) && noo="$raw.noo"
  ssh "${SSH_OPTS[@]}" ${mux[@]+"${mux[@]}"} -T "$REMOTE" ${VWORD[@]+"${VWORD[@]}"} ${pre[@]+"${pre[@]}"} "$1" ${OWORD[@]+"${OWORD[@]}"} "${@:2}" 2>"$raw.err" |
    first_line_filter "$raw.old" "$nov" "$noo" | tee_out "$raw"; ps=("${PIPESTATUS[@]}"); rc=${ps[0]}
  (( ps[2] == 0 )) || { gone "$raw"; return $GONE; }
  cat "$raw.err" >&2
  # a shared connection that refused a new session (sshd's MaxSessions): the request never reached the
  # SERVER, so it goes again on a connection of its own
  if (( rc == 255 )) && [[ ! -s "$raw" ]] && (( ${#mux[@]} )) &&
     grep -qiE 'session request failed|session open refused|administratively prohibited' "$raw.err"; then
    log "the shared SSH connection refused the request (it never reached $ALIAS): sending it on its own connection"
    mux=()
    ssh "${SSH_OPTS[@]}" -T "$REMOTE" ${VWORD[@]+"${VWORD[@]}"} ${pre[@]+"${pre[@]}"} "$1" ${OWORD[@]+"${OWORD[@]}"} "${@:2}" |
      first_line_filter "$raw.old" "$nov" "$noo" | tee_out "$raw"
    ps=("${PIPESTATUS[@]}"); rc=${ps[0]}; (( ps[2] == 0 )) || { gone "$raw"; return $GONE; }
  fi
  rm -f "$raw.err"
  if [[ -e "$raw.nov" ]]; then           # the SERVER refused the request that led with VWORD
    if (( rc == 2 )) && refused_word "$raw.nov"; then
      # a SERVER from before the handshake takes v=<n> for a job it does not know, before anything runs; one that
      # still announces v refused the request itself
      ann_forget; ann_ask || true
      if ! ann_has v; then
        rm -f "$raw.nov"
        log "$ALIAS no longer takes the protocol word ${VWORD[0]} (it runs older Lanstoke than it announced): nothing ran; sending the request again without it"
        NOV=1; proto_gate "$@" || return 2   # a word that SERVER does not know: refused here now; no v=<n>
        stream_job "$raw" "$@"; return
      fi
    fi
    cat "$raw.nov"; rm -f "$raw.nov"; return "$rc"
  fi
  if [[ -e "$raw.noo" ]]; then           # the SERVER refused a request with the label before the job said anything
    ann_forget
    if ann_ask && ! ann_has owner; then  # a SERVER rolled back under a kept announcement: the word was the refusal
      rm -f "$raw.noo"
      log "$ALIAS no longer takes the label word ${OWORD[0]} (it runs older Lanstoke than it announced): nothing ran; sending the request again without it"
      proto_gate "$@" || return 2        # a word that SERVER does not know (any-owner): refused here now
      stream_job "$raw" "$@"; return     # its announcement is fresh now: no label, one resend, never a loop
    fi
    tee_out "$raw" <"$raw.noo"; ps=("${PIPESTATUS[@]}"); rm -f "$raw.noo"    # its own refusal, as it came
    (( ps[0] == 0 )) || { gone "$raw"; return $GONE; }
  fi
  if [[ -e "$raw.old" ]]; then           # a SERVER from before: the job as it was always sent
    rm -f "$raw.old"; : >"$NOSTREAM"
    ssh "${SSH_OPTS[@]}" ${mux[@]+"${mux[@]}"} -T "$REMOTE" "$1" ${OWORD[@]+"${OWORD[@]}"} "${@:2}"; return
  fi
  sid="$(head -1 "$raw" | sed -n "$SID_SED")"
  if [[ -z "$sid" ]]; then               # a query, a refusal, or no answer at all
    while (( rc == 255 && QUERY_RETRY )) && [[ ! -s "$raw" ]] && is_query "$@" && (( ++tries <= 3 )); do
      log "connection failed (ssh exit 255); sending the query again ..."
      sleep "$nap"; reconnect || continue
      ssh "${SSH_OPTS[@]}" -T "$REMOTE" "$@" | tee_out "$raw"; ps=("${PIPESTATUS[@]}"); rc=${ps[0]}
      (( ps[1] == 0 )) || { gone "$raw"; return $GONE; }
    done
    if (( rc == 255 )) && [[ ! -s "$raw" ]] && ! is_query "$@"; then
      log "no answer: the command may or may not have reached $ALIAS; lsk-client.sh jobs shows what runs there"
    fi
    return "$rc"
  fi
  gate_lines_out "$raw"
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
    ssh "${SSH_OPTS[@]}" -T "$REMOTE" events "$sid" "from=$n" | tee_out "$raw.part"; ps=("${PIPESTATUS[@]}"); rc=${ps[0]}
    gate_lines_out "$raw.part"; cat "$raw.part" >>"$raw"; rm -f "$raw.part"
    (( ps[1] == 0 )) || { gone "$raw"; return $GONE; }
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
SDKLIST_RESULT_RE='^RESULT sdk list (pass|fail)( |$)'   # a list the SDK tool stalled on (L-27)
keep_re() {   # the keep patterns of answer-lines.tsv as one ERE, or nothing (then answers are full)
  [[ -f "$ANSWER_LINES" ]] || return 0
  awk -F'\t' '$1 == "keep" && $2 != "" && $2 !~ /^@/ { printf "%s%s", s, $2; s = "|" }' "$ANSWER_LINES"
}
job() {
  # M-8: mine is this session's label: jobs owner=<label>; errors mine (M-12) carries it as a command does, right after
  # its job word (a query carries none otherwise)
  if [[ "${1:-}" == jobs && " ${*:2} " == *" mine "* ]] || [[ "${1:-}" == errors && "${2:-}" == mine ]]; then
    if [[ -z "$OWNER" ]]; then
      echo "REFUSE $1 mine: this session has no label (set LSK_OWNER=<label>; a Claude Code session has one)$( [[ "$1" == jobs ]] \
        || echo "; errors client: all of this CLIENT's")"; return 2
    fi
    is_label "$OWNER" || { no_label; return 2; }
    local mw=() w
    if [[ "$1" == errors ]]; then mw=(errors "owner=$OWNER" "${@:2}")
    else for w in "$@"; do if [[ "$w" == mine ]]; then mw+=("owner=$OWNER"); else mw+=("$w"); fi; done; fi
    set -- "${mw[@]}"
  fi
  check_words "$@"
  proto_gate "$@" || return $?          # ROADMAP Step 2d: refused here, nothing sent; sets VWORD
  local st raw rc v had_e=0 replay=0 brief=0 keep="" ps
  # log <id> replays a job's log, RESULT line included: that is the old job's verdict, not this request's
  [[ "${1:-}" == log ]] && replay=1
  # a brief answer: a build's, a test's or an AVD's boot's (M-2, M-6); every other answer is whole
  if (( BRIEF )) && { [[ "${1:-}" =~ ^(gradle|test)$ ]] || [[ "${1:-}" == device && "${3:-}" =~ ^(instrument|orchestrate)$ ]] \
                      || [[ "${1:-}" == avd && "${2:-}" == start ]]; }; then
    keep="$(keep_re)"
    if [[ -n "$keep" ]]; then brief=1; else log "no $ANSWER_LINES: a full answer"; fi
  fi
  st="$(mktemp)"; raw="$(mktemp)"; [[ $- == *e* ]] && had_e=1
  set +e
  stream_job "$raw" "$@" |
    LSK_KEEP_RE="$keep" awk -v st="$st" -v re="$RESULT_RE" -v dre="$DEVICE_RESULT_RE" -v sre="$SDK_RESULT_RE" -v lre="$SDKLIST_RESULT_RE" \
      -v replay="$replay" -v verb="$1" -v brief="$brief" -v elim="$ERR_LIMIT" -v clim="$CRASH_LIMIT" \
      -v ebrief="$ERR_BRIEF" -v cbrief="$CRASH_BRIEF" -v fmax="$FAILED_BRIEF" -v whys="$FAILED_WHYS" -v whymax="$FAILED_WHY" '
    function verdict(v, w) { have = 1; r = (v == "pass") ? 0 : ((v == "aborted" && w == "refused:") ? 2 : 1) }
    function out(l) { print l; fflush() }
    function failed(l,  i, why) {       # a FAILED line: with its reason while the bytes last, else its name
      left--; i = index(l, ": ")
      if (i > 0) { why = substr(l, i + 2); if (length(why) > whymax) why = substr(why, 1, whymax - 3) "..."
                   if (length(why) <= whys) { whys -= length(why); l = substr(l, 1, i - 1) ": " why } else l = substr(l, 1, i - 1) }
      out(l) }
    function point() { if (more > 0) out("... " more " more line" (more > 1 ? "s" : "") " in " path); blk = 0; more = 0 }
    BEGIN { keep = "^(" ENVIRON["LSK_KEEP_RE"] ")" }
    /^STREAM [0-9]+-[0-9]+-r[0-9a-f]+$/ || /^END [0-9]+-[0-9]+-r[0-9a-f]+ exit=/ { next }
    { last = $0 }
    !replay && $0 ~ re  { verdict($3, $4) }
    !replay && $0 ~ dre { verdict($4, "") }
    !replay && $0 ~ sre { verdict($5, "") }
    !replay && $0 ~ lre { verdict($4, "") }
    !brief { out($0); next }
    # brief: a block of the errors or the device crashes shows its first lines; its header tells its length. A
    # line that ends a job (RESULT, detail, a refusal, DOWN or HUNG, a crash) ends it too, whatever the header said; DOWN
    # and ERROR as Lanstoke writes them only: an error line of a tool in the block may start with ERROR
    blk > 0 && ($0 ~ re || $0 ~ dre || $0 ~ sre || $0 ~ lre || /^(detail: results in workspace |REFUSE |(DOWN|HUNG) lsk-server |ERROR lsk-(job|server) )/) { point() }
    blk > 0 { blk--; if (shown < lim) { out($0); shown++ } else left++
              if (blk == 0) point(); next }
    # the stage lines of a boot (M-6) are left out; the last one is kept for a boot that did not end booted: shown
    # before the line that ends it (a refusal, a crash, DOWN or HUNG, RESULT, or the end of the answer), dropped at the
    # booted line
    /^avd [^ ]+ stage=[a-z-]+ t=/ { held = $0; left++; next }
    held != "" && /^avd [^ ]+ (booted as|already running as) / { held = "" }
    held != "" && ($0 ~ re || /^(REFUSE |ERROR lsk-(job|server) |(DOWN|HUNG) lsk-server )/) { out(held); left--; held = "" }
    # the FAILED lines of an am instrument run (M-5): the first fmax - 1 at once, the next held until the run ended
    # (its crash block, device logs, tests:, RESULT) and no more failed (else it stays out, and the tests: line, which
    # names them all, is kept); the tests: line is left out when the FAILED lines named every failure
    /^FAILED [^ ]/ { nf++; left++
                     if (nf < fmax) failed($0); else if (nf == fmax) fheld = $0; else fheld = ""
                     next }
    fheld != "" && ($0 ~ re || /^(tests: |device crashes |device logs: |REFUSE |ERROR lsk-(job|server) |(DOWN|HUNG) lsk-server )/) {
      if (!(/^tests: / && $4 + 0 > nf)) failed(fheld); fheld = "" }
    /^tests: [0-9]+ run, [0-9]+ failed: / && nf > 0 && $4 + 0 == nf && nf <= fmax { left++; next }
    /^ACK [0-9]+-[0-9]+-[a-z-]+-[0-9]+ / && id == "" { id = $2 }
    /^errors \([0-9]+ lines, all in _out\/[^ ]+\/errors\.txt\):$/ || /^device crashes \([0-9]+ lines, all in _out\/[^ ]+\/crash\.txt\):$/ {
      n = ($1 == "errors") ? $2 : $3; sub(/^\(/, "", n); n += 0
      path = $NF; sub(/\):$/, "", path)
      if ($1 == "errors") { blk = (n > elim) ? elim + 1 : n; lim = ebrief } else { blk = (n > clim) ? clim : n; lim = cbrief }
      shown = 0; more = (n > lim) ? n - lim : 0
      out($0); if (blk == 0) point(); next }
    $0 ~ keep { out($0); next }
    { left++ }
    END { if (blk > 0) point()
          if (held != "") { out(held); left-- }
          if (fheld != "") failed(fheld)
          if (brief && left) out("brief: " left " line" (left > 1 ? "s" : "") " left out" (id != "" ? "; all in _out/" id "/job.log (lsk-client.sh log " id " <lines>)" : "; --full shows them"))
          if (!have) r = (last ~ /^REFUSE /) ? 2 : ((last ~ /^ERROR lsk-job /) ? 1 : 0); print r > st
          if (last ~ /^REFUSE malformed request\. jobs: / && index(" " substr(last, 33) " ", " " verb " ") == 0)
            print "lsk-client: the SERVER does not know \"" verb "\": it may run older Lanstoke code than this CLIENT; " \
                  "lsk-client.sh update brings both to what is pushed" > "/dev/stderr" }'
  # an answer short enough to be read whole before the reader closed: the stream ended well (0), but awk died on
  # its write (SIGPIPE) before it wrote the verdict
  ps=("${PIPESTATUS[@]}"); rc=${ps[0]}; (( rc == 0 && ps[1] != 0 )) && rc=$GONE
  (( had_e )) && set -e
  # state's and queue's whole answers are what statusline reads too (M-15): kept as statusline --refresh keeps them
  if (( rc == 0 && $# == 1 )) && [[ "$1" =~ ^(state|queue)$ ]]; then keep_answer "$1" "$raw"; fi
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
PRUNE=(build .gradle .kotlin .idea .cxx .externalNativeBuild captures .lsk _out)   # the folders above
# .git, a folder or (in a git worktree or a submodule) a file that holds this CLIENT's path to the repository
case "$(lower "${LSK_PUSH_GIT:-0}")" in 1|on) ;; *) EXCLUDES+=(--exclude=.git); PRUNE+=(.git);; esac
# Release signing material and secrets stay on this CLIENT (L-23): the SERVER builds a release without its key, and
# release signs it here (Step 1.8). Names in any case (Upload.JKS too). debug.keystore is not one: Android's debug key has a well-known
# password and projects commit it on purpose. Hidden on this side only (H), never protected on the SERVER's (R): a
# copy an earlier push left there goes with the next push (--delete), where an --exclude, or the project's .lskignore,
# would keep it there for good. These rules come before .lskignore's, so its `+ *.jks` cannot send one. Not inside a
# folder that .lskignore excludes: rsync keeps such a folder on the SERVER whole and never looks into it.
# LSK_PUSH_SIGNING=1 (environment only) sends them, and push names what it sent.
SIGNING=('*.jks' '*.keystore' '*.p12' '*.pfx' '*.bks' '*.pem' '*.key' keystore.properties signing.properties
         secrets.properties .env '.env.*')
case "$(lower "${LSK_PUSH_SIGNING:-0}")" in 1|on) PUSH_SIGNING=1;; *) PUSH_SIGNING=0;; esac
# What git ignores stays on this CLIENT too (Step 1.7): API secrets, password files, local Claude settings, release
# bundles, which no list of names can catch. In a git work tree push holds back what
# `git ls-files -o -i --exclude-standard --directory` lists (untracked and ignored: a file git tracks is sent, though a
# pattern names it), there and in each submodule (mode 160000 in `git ls-files -s`) and nested repository (a folder with
# its own .git, which `git ls-files -o` lists) in it, as SIGNING does: hidden on this side, never protected on the
# SERVER's, so a copy an earlier push left there goes with the next one; but not in a folder .lskignore excludes, which
# rsync keeps whole on the SERVER and never looks into, nor past 10,000 paths .lskignore could keep there (a file it
# excludes, a folder): push says so. EXCLUDES and SIGNING come first: the SERVER's build dirs stay, and push does not
# name again what they hold back. Its rules come before .lskignore's, by name, so a + line there sends none of it, nor
# what sits beside a path .lskinclude names in a folder git ignores (8 or more files of one ending in a folder where
# nothing else ends so: one rule, /f/*.tmp; rsync matches each file against each rule). Git answers before rsync reads
# the folders: a file made in between is not held back. .lskinclude (found as .lskignore is) names what a build needs
# though git ignores it: one path or rsync-style pattern per line, # comments. A pattern decides on what git lists (a
# file it ignores, or a folder it ignores whole), and sends a folder only if it ends in / or /***; in such a folder,
# what git ignores by a pattern of its own (apikeys.properties, ignored everywhere) stays unless a line that does not
# send the folder names it. A path that exists is found inside a folder git ignores whole too. Push names what
# .lskinclude sends. It never sends what EXCLUDES, SIGNING or .lskignore hold back. LSK_PUSH_IGNORED=1 (environment
# only) sends what git ignores, and push names it. With no .git (a folder or a file) in the project or a folder above
# it, push sends as before and says it could not ask git. With one there, nothing is sent when git cannot list what it
# ignores (no git, a moved or damaged repository, core.bare) or git ignores the project's folder itself, or a submodule
# or nested repository in it that git cannot read, or a path git ignores is so long that its rule passes 4,000 bytes
# (rsync would drop the rule, and send the path).
case "$(lower "${LSK_PUSH_IGNORED:-0}")" in 1|on) PUSH_IGNORED=1;; *) PUSH_IGNORED=0;; esac
# git of the folder's own repository, whatever git variables this shell has (a git hook's, or git -c's)
GIT_OWN=(-u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_CEILING_DIRECTORIES
         -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT)
for gv in $(compgen -e); do case "$gv" in GIT_CONFIG_KEY_*|GIT_CONFIG_VALUE_*) GIT_OWN+=(-u "$gv");; esac; done
# IGNORED_PY <dir> <hold|send> <.lskinclude or ""> <.lskignore or ""> <project> <out dir> <signing hold|send>
# <EXCLUDES patterns...> -- <signing files...>: asks git, writes <out dir>/r (R rules, when .lskignore could protect
# them) and <out dir>/h (H rules), and prints the lines push logs. Exit 2 with a REFUSE line: nothing is to be sent.
IGNORED_PY='
import os, re, subprocess, sys
from fnmatch import translate
d, mode, inc, ign, name, out, sigmode = sys.argv[1:8]
rest = sys.argv[8:]
k = rest.index("--")
sig = set(rest[k + 1:])
def own_rx(ps):
    return re.compile("|".join(translate(p.rstrip("/")) for p in ps) or "(?!)")
own_dir, own_any = own_rx([p for p in rest[:k] if p.endswith("/")]), own_rx([p for p in rest[:k] if not p.endswith("/")])
def say(line, rc=0):
    if line:
        sys.stdout.buffer.write(os.fsencode(line) + b"\n")
    sys.exit(rc)
def dotgit():        # the .git (a folder, or the file of a git worktree or a submodule) in d or in a folder above it
    p = os.path.realpath(d)
    while not os.path.lexists(os.path.join(p, ".git")):
        if os.path.dirname(p) == p:
            return None
        p = os.path.dirname(p)
    return os.path.join(p, ".git")
dg = dotgit()
if dg is None:       # no git work tree here: nothing to ask, sent as before
    say("not in a git work tree: push could not ask git what it ignores" if mode == "hold" else "")
def cannot(why, at=None):   # a .git is there, but git cannot say what it ignores: nothing is sent (or, asked to,
    if mode == "hold":      # all of it)
        say("REFUSE nothing sent: push could not ask git what it ignores (%s; %s is there); fix that, or "
            "LSK_PUSH_IGNORED=1 sends what git ignores" % (why, at or dg), 2)
    say("sent (git ignores them, LSK_PUSH_IGNORED=1): push could not ask git which (%s)" % why)
def whole():         # git ignores this folder itself (or a folder above it): all of it
    if mode == "hold":
        say("REFUSE nothing sent: git ignores this whole folder (%s is there); LSK_PUSH_IGNORED=1 sends it" % dg, 2)
    say("sent (git ignores them, LSK_PUSH_IGNORED=1): all of this folder (git ignores it whole)")
env = dict((k, v) for k, v in os.environ.items()   # git in English (its message is read below), of this folder alone
           if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_CEILING_DIRECTORIES",
                        "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT", "LANGUAGE")
           and not k.startswith(("GIT_CONFIG_KEY_", "GIT_CONFIG_VALUE_")))
env["LC_ALL"] = "C"
def git(*a):
    return subprocess.run(["git", "-C", d] + list(a), stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
try:
    g = git("ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory")
except OSError:
    cannot("no git on this CLIENT")
if g.returncode:
    if git("check-ignore", "-q", ".").returncode == 0:   # deeper in an ignored folder, ls-files fails
        whole()
    cannot("git: " + (os.fsdecode(g.stderr).strip().splitlines() or ["exit %d" % g.returncode])[0].replace("fatal: ", "", 1))
ents = [os.fsdecode(e) for e in g.stdout.split(b"\0") if e]
if "./" in ents:
    whole()
def parts(e):
    return e.rstrip("/").split("/")
def topmost(es):     # git lists a folder whose entries it all ignores, and each entry: the folder alone
    ds = set(e for e in es if e.endswith("/"))
    return [e for e in es if not any("/".join(parts(e)[:i]) + "/" in ds for i in range(1, len(parts(e))))]
def own(e):          # held back already by EXCLUDES, which keep it on the SERVER
    p = parts(e)
    return any(own_any.match(c) or ((i < len(p) - 1 or e.endswith("/")) and own_dir.match(c)) for i, c in enumerate(p))
def run(root, *a):   # git in the repository folder root (a path from d, "" for d): its NUL-separated answer
    try:
        g = subprocess.run(["git", "-C", os.path.join(d, root), "--literal-pathspecs"] + list(a),
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    except OSError:
        cannot("no git on this CLIENT")
    if g.returncode:
        cannot("git in %s: %s" % (root or ".", (os.fsdecode(g.stderr).strip().splitlines() or ["exit %d" % g.returncode])[0]
                                  .replace("fatal: ", "", 1)), os.path.join(d, root, ".git"))
    return [os.fsdecode(e) for e in g.stdout.split(b"\0") if e]
def repos(root, x=(), where=()):   # the repositories in the repository folder root (or in its folders where, which git
    out = []                       # ignores, asked with x): each nested one (git lists it as a folder) and each
    for e in run(root, "ls-files", "-z", "-o", "--exclude-standard", *x, "--", *where):   # submodule (mode 160000)
        if e.endswith("/"):
            out.append(root + e)
    for e in () if where else run(root, "ls-files", "-z", "-s"):
        f = root + e.split("\t", 1)[1] + "/"
        if e.startswith("160000 ") and os.path.lexists(os.path.join(d, f, ".git")):
            out.append(f)
        elif e.startswith("160000 ") and os.path.isdir(os.path.join(d, f)) and os.listdir(os.path.join(d, f)):
            cannot("%s: a submodule with files but no .git" % f, os.path.join(d, f))
    return out
def scan(root):      # what git ignores in the repository folder root and in each repository in it, as (path, root)
    es = [(root + e, root) for e in topmost(run(root, "ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory"))]
    for r in repos(root):
        es += scan(r)
    return es
ents = [(e, "") for e in topmost(ents)]
for r in repos(""):
    ents += scan(r)
top = [e for e, r in ents if not own(e) and e not in sig]   # SIGNING holds back, or sends and names, sig
def tell(head, es):  # the line push logs: counts, then the first paths (in byte order), at most 8 in about 160 characters
    es = sorted(es, key=os.fsencode)
    n = sum(1 for e in es if not e.endswith("/"))
    m = len(es) - n
    what = " and ".join(x for x in ("%d file%s" % (n, "s" * (n != 1)) if n else "",
                                    "%d folder%s" % (m, "s" * (m != 1)) if m else "") if x)
    names, size = [], 0
    for e in es:
        v = re.sub(r"[\x00-\x1f\x7f]", "?", e)
        v = v if len(v) <= 160 else "\u2026" + v[-159:]
        if len(names) == 8 or (names and size + len(v) > 160):
            break
        names.append(v)
        size += len(v) + 2
    return "%s: %s: %s%s" % (head, what, ", ".join(names), ", \u2026" if len(names) < len(es) else "") if es else ""
def pat(p, tail=""): # an anchored rsync pattern for the path p alone, then tail: \ * ? [ escaped in a pattern with a
                     # wildcard (rsync reads \ as itself in one without); CR and LF, which end a rule, as ?
    if re.search(r"[*?\[\r\n]", p) or re.search(r"[*?\[]", tail):
        p = re.sub(r"[\\*?\[]", lambda x: "\\" + x.group(0), p).replace("\r", "?").replace("\n", "?")
    return "/" + p + tail
# -- patterns, as the wildmatch of rsync reads them (client-test.sh holds them against the real rsync) --
def B(s):            # a name or a pattern as rsync matches it: byte by byte (? is one byte of an UTF-8 letter)
    return os.fsencode(s).decode("latin-1")
CLS = {"alnum": "0-9A-Za-z", "alpha": "A-Za-z", "blank": " \\t", "cntrl": "\\x00-\\x1f\\x7f", "digit": "0-9",
       "graph": "\\x21-\\x7e", "lower": "a-z", "print": "\\x20-\\x7e", "punct": "\\x21-\\x2f\\x3a-\\x40\\x5b-\\x60\\x7b-\\x7e",
       "space": "\\t-\\r ", "upper": "A-Z", "xdigit": "0-9A-Fa-f"}
def bracket(p, i):   # the [...] at p[i] as (a regex, the index after it); None: rsync matches nothing (no closing ],
    i += 1           # an unknown [:class:])
    neg = p[i:i + 1] in ("!", "^")
    i += neg
    o, prev, first = [], None, True
    while True:
        if i >= len(p):
            return None
        c = p[i]
        if c == "]" and not first:
            break
        first = False
        if c == "\\":
            if i + 1 >= len(p):
                return None
            c = p[i + 1]
            o.append("\\x%02x" % ord(c))
            prev, i = c, i + 2
        elif c == "-" and prev is not None and i + 1 < len(p) and p[i + 1] != "]":
            hi, i = p[i + 1], i + 2
            if hi == "\\":
                if i >= len(p):
                    return None
                hi, i = p[i], i + 1
            if prev <= hi:
                o.append("\\x%02x-\\x%02x" % (ord(prev), ord(hi)))
            prev = None
        elif c == "[" and p[i + 1:i + 2] == ":":
            k = p.find("]", i + 2)
            if k < 0:
                return None
            if k - i - 3 < 0 or p[k - 1] != ":":   # no ":]": a plain [
                o.append("\\x5b")
                prev, i = c, i + 1
                continue
            if p[i + 2:k - 1] not in CLS:
                return None
            o.append(CLS[p[i + 2:k - 1]])
            prev, i = None, k + 1
        else:
            o.append("\\x%02x" % ord(c))
            prev, i = c, i + 1
    body = "".join(o)
    if neg:
        return "[^/" + body + "]", i + 1
    return ("(?!/)[" + body + "]" if body else "(?!)"), i + 1
def rx(p):           # an rsync wildcard pattern as a regex: * ? [...] in a name, ** across folders, \ escapes; None:
    o, i = [], 0     # it matches nothing
    while i < len(p):
        c = p[i]
        if c == "\\":
            if i + 1 == len(p):
                return None
            o.append(re.escape(p[i + 1]))
            i += 2
        elif c == "*":
            j = i
            while j < len(p) and p[j] == "*":
                j += 1
            o.append(".*" if j - i > 1 else "[^/]*")
            i = j
        elif c == "[":
            b = bracket(p, i)
            if b is None:
                return None
            o.append(b[0])
            i = b[1]
        else:
            o.append("[^/]" if c == "?" else re.escape(c))
            i += 1
    return "".join(o)
def matcher(l):      # a pattern of .lskinclude or .lskignore as rsync reads it: / anchors it, a trailing / takes folders
                     # only, one with no / (but a trailing one) and no ** matches a name, dir/*** the folder dir (not a
                     # file of that name) and all in it. None: it matches nothing
    l = B(l)
    core = l.strip("/")
    if not core:
        return None
    whole, lead, n = l.startswith("/") or "/" in core or "**" in core, "", 0
    if not l.startswith("/") and "**" in core:   # a floating pattern with ** matches at any folder, a leading **/ at none
        lead = "(?:.*/)?"
        core = core[3:] if core.startswith("**/") else core
    elif not l.startswith("/") and whole:        # one with a / (even in [...]) takes the last names of the path, one more
        n = core.count("/") + 1                  # than it has /
    tail = re.search(r"[*?\[]", core) and core.endswith("/***")
    r = (rx(core[:-4]) if tail else rx(core)) if re.search(r"[*?\[]", core) else re.escape(core)
    if r is None:
        return None
    r, inside = re.compile(lead + r, re.S), re.compile(lead + r + "/.*", re.S)
    def m(e):
        isdir, t = e.endswith("/"), B(e).rstrip("/")
        if l.endswith("/") and not isdir:
            return False
        t = t if whole else t.rsplit("/", 1)[-1]
        if n:
            if t.count("/") + 1 < n:
                return False
            t = "/".join(t.split("/")[-n:])
        return (isdir or not tail) and r.fullmatch(t) is not None or bool(tail) and inside.fullmatch(t) is not None
    return m
lrules = []          # .lskignore as rsync reads it (a CR ends a line too; a lone ! is left out, as push does): + and -
if ign:              # lines, a bare pattern excludes; # and ; lines are comments
    with open(ign, "rb") as f:
        for l in re.split(rb"[\r\n]", f.read()):
            l = os.fsdecode(l)
            if l and l[0] not in "#;" and not re.fullmatch(r"\s*!\s*", l):
                x, l = (False, l[2:]) if l.startswith("+ ") else (True, l[2:]) if l.startswith("- ") else (True, l)
                if matcher(l):
                    lrules.append((x, matcher(l)))
def lsk(e):          # how .lskignore takes e: the folder above it that it excludes (rsync never looks in there), or e if
    q = parts(e)     # it excludes e, or None (the first rule that matches decides, folder by folder from the top)
    for i in range(1, len(q) + 1):
        f = "/".join(q[:i]) + "/" * (i < len(q) or e.endswith("/"))
        for x, m in lrules:
            if m(f):
                if x:
                    return f
                break
    return None
# -- end of patterns --
if mode == "send":   # all of it goes but what .lskignore excludes
    say(tell("sent (git ignores them, LSK_PUSH_IGNORED=1)", [e for e in top if lsk(e) is None]))
lines = []
if inc:
    with open(inc, "rb") as f:
        for l in re.split(rb"[\r\n]", f.read()):
            l = os.fsdecode(l).strip(" \t")
            if l and not l.startswith("#"):
                lines.append(l)
ms = [(m, l.endswith("/") or l.endswith("/***")) for l, m in ((l, matcher(l)) for l in lines) if m]
# the paths .lskinclude names (and, with LSK_PUSH_SIGNING=1, the signing files): one inside a folder git ignores whole
# opens that folder, and the folders down to it
plain = [l.strip("/") + "/" * l.endswith("/") for l in lines if not re.search(r"[*?\[]", l)]
plain += sorted(sig) if sigmode == "send" else []
plain = [p for p in plain if not set(p.rstrip("/").split("/")) & {"", ".", ".."} and not own(p)
         and not (sigmode == "hold" and p in sig) and os.path.lexists(os.path.join(d, p))
         and (not p.endswith("/") or os.path.isdir(os.path.join(d, p)))]
held, sent, pfx = [], [], []
def inside(f, root): # what git ignores inside f, a folder .lskinclude sends whole (in the repository folder root), by a
                     # pattern of its own (not the one that ignores f): git asked again, with f and the folders down to
                     # it not ignored (-x !/path/); and what each repository in f ignores. f may be one itself
    if os.path.lexists(os.path.join(d, f, ".git")):
        return scan(f)
    if root == "" and not pfx:       # where d is in its work tree: -x reads a path from there
        pfx.append("".join(run("", "rev-parse", "--show-prefix")).rstrip("\n"))
    rel, x = f[len(root):], []
    q = parts(rel)
    for i in range(1, len(q) + 1):
        x += ["-x", "!/" + re.sub(r"([^A-Za-z0-9/\x80-\U0010ffff])", r"\\\1",
                                  (pfx[0] if root == "" else "") + "/".join(q[:i])) + "/"]
    es = [root + e for e in run(root, "ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory", *x, "--", rel)]
    out = [(e, root) for e in topmost([e for e in es if e.startswith(f) and e != f])]
    for r in repos(root, x, [rel]):
        out += scan(r)
    return out
def classify(e, root, skip=frozenset()):   # e: what git ignores (in the repository folder root). .lskinclude sends
    if own(e) or e in sig:   # it (no rule; a folder only by a pattern that ends in / or /***, and what git ignores in
        return               # it alone by one that does not send the folder), or it opens (each entry in it decided
    by = set(i for i, (m, whole) in enumerate(ms)   # alone), or it is held back. EXCLUDES and SIGNING decide on theirs
             if i not in skip and (whole or not e.endswith("/")) and m(e))
    if by:
        sent.append(e)
        for i, r in inside(e, root) if e.endswith("/") and not os.path.islink(os.path.join(d, e[:-1])) else ():
            classify(i, r, skip | by)
        return
    if e.endswith("/") and any(p.startswith(e) for p in plain) and not os.path.islink(os.path.join(d, e[:-1])):
        for c in sorted(os.scandir(os.path.join(d, e)), key=lambda c: c.name):
            classify(e + c.name + "/" * c.is_dir(follow_symlinks=False), root, skip)
        return
    held.append(e)
for e, r in ents:
    classify(e, r)
def w(name, rules):  # rsync drops a rule longer than about 4 KB, and would send the path: nothing is sent then
    rules = list(dict.fromkeys(rules))
    for r in rules:
        if len(os.fsencode(r)) > 4000:
            v = r.split(" ", 1)[1][1:]
            v = re.sub(r"[\x00-\x1f\x7f]", "?", re.sub(r"\\(.)", r"\1", v) if re.search(r"[*?\[]", v) else v)
            say("REFUSE nothing sent: a path git ignores makes an rsync rule of %d bytes (at most 4000), which rsync "
                "would drop: \u2026%s; shorten it, or LSK_PUSH_IGNORED=1 sends it" % (len(os.fsencode(r)), v[-60:]), 2)
    with open(os.path.join(out, name), "w", encoding="utf-8", errors="surrogateescape", newline="\n") as f:
        f.writelines(r + "\n" for r in rules)
def esc(p):          # a name in an rsync pattern with a wildcard: \ * ? [ escaped; CR and LF, which end a rule, as ?
    return re.sub(r"[\\*?\[]", lambda x: "\\" + x.group(0), p).replace("\r", "?").replace("\n", "?")
def hides(held):     # the H rules for what is held back: each by name, but where 8 or more files of one folder share an
    rules, at = [], {}   # ending (*.tmp) that nothing else there has, one rule for them all (rsync matches each file
    for e in held:       # against each rule: 100,000 rules on 100,000 files took a minute)
        at.setdefault(e.rstrip("/").rpartition("/")[0], []).append(e)
    for f, es in at.items():
        kinds, rest = {}, None
        for e in es:
            n = e.rsplit("/", 1)[-1]
            kinds.setdefault(n.rpartition(".")[2] if not e.endswith("/") and "." in n.lstrip(".") else None, []).append(e)
        for k, ks in kinds.items():   # (a plain ending, a folder with no CR or LF: rsync reads it as it is)
            if k is not None and len(ks) >= 8 and re.fullmatch(r"[0-9A-Za-z_+~-]{1,16}", k) and not re.search(r"[\r\n]", f):
                if rest is None:   # the names in f that are not held back: none may end in .k
                    mine = set(e.rstrip("/").rsplit("/", 1)[-1] for e in es)
                    try:
                        rest = [c.name for c in os.scandir(os.path.join(d, f)) if c.name not in mine]
                    except OSError:
                        rest = ["." + x for x in kinds if x]
                if not any(r.endswith("." + k) for r in rest):
                    rules.append("H /" + (esc(f) + "/" if f else "") + "*." + esc(k))
                    continue
            rules += ["H " + (pat(e[:-1], "/") if e.endswith("/") else pat(e)) for e in ks]
    return rules
# hidden on this side and, where .lskignore could protect a copy on the SERVER, at risk there: a file it excludes, a
# folder (what is in it there, push cannot see) if there is a .lskignore; elsewhere rsync deletes an old copy anyway.
# These rules come before .lskignore, so none of its + lines sends what git ignores. Past 10,000 at-risk rules (rsync
# matches each file against each rule: 100,000 took 90 s) push names none, and says what may stay
risk, many = [e for e in held if lsk(e) == e or ign and e.endswith("/")], ""
if len(risk) > 10000:
    risk, many = [], ("old copies on the SERVER of %d paths git ignores may stay there (.lskignore could keep them, "
                      "and they are too many to name to rsync): if an earlier push sent them, lsk-client.sh remove %s, "
                      "then push" % (len(risk), name))
w("r", [r for e in risk for r in (["R " + pat(e[:-1], "/"), "R " + pat(e[:-1], "/**")] if e.endswith("/")
                                  else ["R " + pat(e)])])
w("h", hides(held))
# a folder .lskignore excludes is kept whole on the SERVER: rsync never looks into it, so a copy an earlier push left
# there of what is held back (git ignores it, or it is signing material) stays; push can only say so
kept = sorted(set(x for e in held + (sorted(sig) if sigmode == "hold" else []) for x in [lsk(e)] if x and x != e),
              key=os.fsencode) if lrules else []
say("\n".join(x for x in (tell("sent (.lskinclude)", [e for e in sent if lsk(e) is None]),
                          tell("not sent (git ignores them; .lskinclude sends one)", held),
                          "earlier copies of what push holds back under %s%s stay on the SERVER (.lskignore keeps %s there): "
                          "lsk-client.sh remove %s, then push" % (", ".join(kept[:3]), ", \u2026" * (len(kept) > 3),
                                                                 "that folder" if len(kept) == 1 else "those folders", name)
                          if kept else "", many) if x))
'

anycase() {   # <rsync pattern>: the same, each letter as [xX] (rsync's patterns know no case-blind match)
  awk '{ o = ""; for (i = 1; i <= length($0); i++) { c = substr($0, i, 1)
           o = o ((c ~ /[A-Za-z]/) ? "[" tolower(c) toupper(c) "]" : c) }; print o }' <<<"$1"
}

signing_rules() {   # the rsync H and R rules for SIGNING, in any case, *.keystore but debug.keystore
  local p k q
  for p in "${SIGNING[@]}"; do
    if [[ "$p" == '*.keystore' ]]; then   # a name of 5 letters before .keystore is held back unless it is debug
      k="$(anycase .keystore)"
      for q in "$k" "?$k" "??$k" "???$k" "????$k" "??????*$k" "[!dD]????$k" "?[!eE]???$k" "??[!bB]??$k" \
               "???[!uU]?$k" "????[!gG]$k"; do printf '%s\n' "H $q" "R $q"; done
    else q="$(anycase "$p")"; printf '%s\n' "H $q" "R $q"; fi
  done
}

signing_files() {   # <dir>: the files there that SIGNING names (any case; not debug.keystore), outside the folders push
                    # never sends
  local p names=() prune=()
  for p in "${SIGNING[@]}"; do names+=(-o -iname "$p"); done
  for p in "${PRUNE[@]}"; do prune+=(-o -name "$p"); done
  (cd "$1" && find . -type d \( "${prune[@]:1}" \) -prune -o -type f \( "${names[@]:1}" \) ! -iname debug.keystore -print \
     2>/dev/null) | sed 's#^\./##' | LC_ALL=C sort
}

lsk_file() {   # <dir> <name>: the .lskignore or .lskinclude push reads: the project's own; in a git worktree without
               # one, its main working tree's (the folder that holds the git common dir), at the same place in the tree
  [[ -f "$1/$2" ]] && { printf '%s' "$1/$2"; return 0; }
  local common prefix
  common="$(env "${GIT_OWN[@]}" git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 0
  prefix="$(env "${GIT_OWN[@]}" git -C "$1" rev-parse --show-prefix 2>/dev/null)" || return 0
  [[ "$(basename "$common")" == .git && -f "$(dirname "$common")/$prefix$2" ]] || return 0
  printf '%s' "$(dirname "$common")/$prefix$2"
}

read_from() {   # <name> <the file push reads, or empty> <dir>: how the push line names it
  if [[ -z "$2" ]]; then echo "no $1"
  elif [[ "$2" == "$3/$1" ]]; then echo "$1: $2"
  else echo "$1 of the main working tree: $2"; fi
}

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
  proto_gate push || exit $?            # rsync passes no gate: this CLIENT checks the protocol itself (Step 2d)
  local rules=() ign inc p f sig=() list gi line rc=0
  if (( ! PUSH_SIGNING )); then while IFS= read -r p; do rules+=(--filter="$p"); done < <(signing_rules); fi
  ign="$(lsk_file "$dir" .lskignore)"; inc="$(lsk_file "$dir" .lskinclude)"
  log "push $dir -> $ALIAS:$name ($(read_from .lskignore "$ign" "$dir")${inc:+; $(read_from .lskinclude "$inc" "$dir")})"
  # .lskignore is read through a filter: a line that is only "!" would clear every rule before it (the signing
  # rules, .git/, build/). rsync ends a line at a CR too (a file saved with CR or CRLF line ends): so does the filter
  [[ -z "$ign" ]] || ! tr '\r' '\n' < "$ign" | grep -E '^[[:space:]]*![[:space:]]*$' >/dev/null \
    || log ".lskignore: a lone '!' line ignored (it would clear the signing rules)"
  while IFS= read -r f; do sig+=("$f"); done < <(signing_files "$dir")
  if (( ${#sig[@]} )); then
    list="$(printf '%s, ' "${sig[@]:0:10}")"; list="${list%, }"
    (( ${#sig[@]} <= 10 )) || list+=" and $(( ${#sig[@]} - 10 )) more"
    if (( PUSH_SIGNING )); then log "sent (signing material, LSK_PUSH_SIGNING=1): $list"
    else log "not sent (signing material; LSK_PUSH_SIGNING=1 sends it): $list"; fi
  fi
  # what git ignores: its rules are in files written before rsync starts, so a helper that failed sends nothing
  local gmode=hold smode=hold
  if (( PUSH_IGNORED )); then gmode=send; fi
  if (( PUSH_SIGNING )); then smode=send; fi
  gi="$(mktemp -d)"; : > "$gi/r"; : > "$gi/h"
  line="$(env "${GIT_OWN[@]}" python3 -I -c "$IGNORED_PY" "$dir" "$gmode" "$inc" "$ign" "$name" "$gi" "$smode" \
            "${EXCLUDES[@]#--exclude=}" -- ${sig[@]+"${sig[@]}"})" || rc=$?
  if (( rc )); then
    rm -rf "$gi"
    if [[ "$line" == REFUSE* ]]; then echo "$line"
    else echo "REFUSE nothing sent: push could not work out what git ignores (its helper failed: exit $rc)"; fi
    exit 2
  fi
  while IFS= read -r p; do [[ -z "$p" ]] || log "$p"; done <<<"$line"
  # rsync reads its rules in this order, the first that matches wins: EXCLUDES (kept on the SERVER), SIGNING, what git
  # ignores at risk on the SERVER (before .lskignore, whose excludes would protect a copy there) and hidden, by name
  # (before .lskignore, whose + lines would send it), then .lskignore: it wins over .lskinclude, which only leaves
  # out the rules for what it names
  rsync -az --delete --stats "${EXCLUDES[@]}" ${rules[@]+"${rules[@]}"} --filter=". $gi/r" --filter=". $gi/h" \
        --exclude-from=<([[ -z "$ign" ]] || tr '\r' '\n' < "$ign" | grep -vE '^[[:space:]]*![[:space:]]*$' || true) \
        -e "$SSH_CMD" "$dir/" "$REMOTE:$name/" \
    | grep -E '^(Number of regular files transferred|Total transferred file size|Total bytes sent)' \
    | if (( BRIEF_COPY )); then cat >/dev/null; else cat >&2; fi || rc=$?
  rm -rf "$gi"
  (( rc == 0 )) || exit "$rc"
  PUSHED="$name"
}

pull() {   # pull <remote-path-in-workspace> <local-dir>
  local src="${1:?usage: pull <path, e.g. _out/<job-id>> <local-dir>}" dst="${2:?usage: pull <path> <local-dir>}"
  [[ "$src" =~ ^[A-Za-z0-9._/-]{1,300}$ && ! "$src" =~ (^|/)\.\.(/|$) ]] || { echo "bad remote path: $src"; exit 2; }
  # results (a path through _out): no symbolic link comes. lsk-job makes none there; one the SERVER put there could
  # point at a file of this CLIENT (a key in ~/.ssh) that whoever reads the results would follow. Other paths keep theirs.
  local nolinks=""; [[ "/$src/" != */_out/* ]] || nolinks=1
  # results folders (.lsk/out) writable by this user alone: 022 added to the umask, never one stricter loosened
  ( umask "$(printf '%04o' $(( 8#$(umask) | 8#022 )))"; mkdir -p "$dst" ); refresh_addr
  # and a mark in the folder they fill (before they come, so a pull cut short leaves it too): lsk-sign.py takes no key
  # or properties file from there or below it, and starts the project search above it (a gradlew there is the SERVER's)
  if [[ -n "$nolinks" && ! -e "$dst/.lsk-pulled" && ! -L "$dst/.lsk-pulled" ]]; then
    printf '%s\n' "results pulled from $ALIAS ($src): this folder holds what the SERVER sent; lsk-client.sh sign takes no key from it" \
      > "$dst/.lsk-pulled"
  fi
  local err; err="$(mktemp)"
  if ! rsync -az ${nolinks:+--no-links} -e "$SSH_CMD" "$REMOTE:$src/" "$dst/" 2>"$err"; then
    if grep -q 'Not a directory' "$err"; then          # a single file: copy it into <local-dir>
      rsync -az ${nolinks:+--no-links} -e "$SSH_CMD" "$REMOTE:$src" "$dst/" || { rm -f "$err"; exit 3; }
    else
      cat "$err" >&2; rm -f "$err"; exit 3
    fi
  fi
  rm -f "$err"
  (( BRIEF_COPY )) || log "pulled $ALIAS:$src -> $dst"
}

index_add() {   # <job-id> <folder> <project|-> <now|job> <RESULT line> [<job word>...]: the job's line in the results
                # index (M-13: lsk-results.py add; LSK_OUT's, else the .lsk/out the folder is in). Never fails the command
  local owner="-" rc=0; is_label "$OWNER" && owner="$OWNER"
  python3 -I "$RESULTS_PY" add "${OUT_ROOT:--}" "$1" "$2" "${3:--}" "$owner" "$4" "${5:--}" "${@:6}" || rc=$?
  (( rc == 0 || rc == 3 )) || log "the results index did not take $1 (lsk-client.sh results reads it)"   # 3: it said
}
SYNC_KINDS="gradle,test,instrument,orchestrate"   # the jobs results sync indexes: builds (build, release) and tests
                                                   # (itest, instrument, orchestrate), never an AVD's start or a shot
results_sync() {   # results sync (M-13): the ended builds and tests of this session (jobs owner=<label> kind=...; with
                   # no label, this CLIENT's) that the results index lacks, pulled once each where run . <job> would put
                   # them here, the oldest first; one line. Each row of jobs kind= ends in its job's project, whole. A
                   # SERVER from before kind=: its newest 30 jobs, chosen here; a project jobs cut is matched to those
                   # projects lists, whole
  [[ $# == 0 ]] || { echo "usage: lsk-client.sh results sync"; exit 2; }
  local rows rc=0 plan here_p how="project=" want="-" pulled=0 failed=0 gone=0 other=0 id folder proj owner res words new perr
  [[ -n "$ANN" ]] || ann_cached || ann_ask || true
  if ann_has jobs-kind; then
    if is_label "$OWNER"; then rows="$(job jobs "owner=$OWNER" "kind=$SYNC_KINDS" 2>/dev/null)" || rc=$?; want="$OWNER"
    else rows="$(job jobs "kind=$SYNC_KINDS" 2>/dev/null)" || rc=$?; fi
  fi
  if ! ann_has jobs-kind || [[ $rc == 2 && "$rows" == REFUSE* ]]; then   # (a SERVER rolled back under a kept word)
    rc=0; want="-"; rows="$(job jobs 2>/dev/null)" || rc=$?
    if is_label "$OWNER" && ann_has owner; then want="$OWNER"; fi       # its rows name their labels
    # the names of the projects the SERVER holds for this CLIENT ("<name>  (pushed ...)"), whole
    how="known=$( { job projects 2>/dev/null || true; } | awk '$2 ~ /^\(push/ && $1 ~ /^[A-Za-z0-9][A-Za-z0-9._-]*$/ \
                   && length($1) <= 64 { printf "%s%s", s, $1; s = "," }')"
  fi
  (( rc == 0 )) || { echo "results sync: no list of jobs from $ALIAS: $(head -1 <<<"$rows" | cut -c1-80)"; return "$rc"; }
  here_p="${LSK_PROJECT:--}"     # else the project folder's name, found from here (lsk-results.py project_root)
  plan="$(printf '%s\n' "$rows" | python3 -I "$RESULTS_PY" plan "${OUT_ROOT:--}" "$want" "$here_p" "$SYNC_KINDS" "$how")" \
    || return $?
  while IFS=$'\t' read -r id folder proj owner res words; do
    [[ "$id" == other ]] && { other="$folder"; continue; }
    [[ "$id" =~ $JOB_ID_RE && -n "$folder" ]] || continue
    new=1; [[ -e "$folder" || -L "$folder" ]] && new=0
    if perr="$( { ( BRIEF_COPY=1; pull "_out/$id" "$folder" ) >/dev/null; } 2>&1 )"; then
      OWNER="$owner" index_add "$id" "$folder" "$proj" job "$res" "$words" 2>/dev/null || true   # the row's label
      pulled=$((pulled + 1))
      continue
    fi
    # a folder this pull made that holds only the mark pull wrote first: nothing came, none is left; any other keeps
    # its mark (lsk-sign.py takes no key from below it)
    if (( new )) && [[ ! -L "$folder" && "$(ls -A "$folder" 2>/dev/null)" == .lsk-pulled ]]; then
      rm -f "$folder/.lsk-pulled"; rmdir "$folder" 2>/dev/null || true
    fi
    # none of it on the SERVER (remove _out, or before it the reaper): indexed as such, once, never asked again
    if grep -qE '(change_dir|link_stat) .*No such file or directory' <<<"$perr"; then
      OWNER="$owner" index_add "$id" "$folder" "$proj" gone "$res" "$words" 2>/dev/null || true
      gone=$((gone + 1))
    else failed=$((failed + 1)); fi
  done <<<"$plan"
  echo "results: $pulled pulled, $failed failed to pull$( (( gone == 0 )) || echo ", $gone gone on the SERVER")$( (( other == 0 )) \
    || echo "; $other of other projects: sync in their folders")"
}
local_out() {      # <local-dir> <job-id> -> where that job's results go on this machine. With no LSK_OUT: <dir>/.lsk/out/,
                   # the folder lsk-results.py's project_root finds from anywhere below <dir> (results, results sync)
  if [[ -n "$OUT_ROOT" ]]; then
    local proj="${PUSHED:-}"
    [[ -n "$proj" ]] || proj="$(basename "$( (cd "$1" 2>/dev/null && pwd) || printf '%s' "$1")")"
    printf '%s/%s/%s' "$OUT_ROOT" "$proj" "$2"
  else
    printf '%s/.lsk/out/%s' "$1" "$2"
  fi
}

# ---- send now, read the verdict later (M-3) ------------------------------------------------------------------
# --detach <command>: a build's, a test's or an AVD's boot's (avd start) command returns once the SERVER has taken it
# (its ACK line, after the AVD's boot for a test); the job goes on there, as after a dropped connection. One line:
#   ACK <job-id> stream=<stream-id> detached; then: lsk-client.sh wait <job-id>
# or, with no ACK within LSK_DETACH_WAIT seconds (20: an AVD boots, or the job waits its turn), the stream's id:
#   detached: stream <stream-id> (no job id yet: ...); then: lsk-client.sh wait <stream-id>
# A one-step command (build, itest, run) pushes first and notes where its results go, for wait.
# wait <job-id>|<stream-id> [max=<min>] [pull=<dir>]: for a stream, reads its answer (events) up to the ACK first;
# prints nothing until the job ends, then its RESULT line; on a failure the first 5 lines of its errors and where
# the rest is; after a detached one-step command, or with pull=, it pulls _out/<job-id> as they do (LOCAL
# results:). It asks `log <job-id> 2` every LSK_WAIT_NAP seconds (20) over the shared connection, and
# `state <job-id>` at once and then now and then: a job whose lsk-job died ends the wait, and so does one that turned
# quiet (its watcher: nothing of it moved for LSK_WATCH_QUIET_MIN on the SERVER): state's line for it, then a quiet:
# line, exit 10. The next wait on it passes that quiet (state after=<cursor>, kept in ~/.cache/lsk/wait/) and returns
# at its end or at a new quiet. A SERVER from before state: jobs instead, no quiet return. A SERVER that announces
# follow (M-3 step 2): wait asks none of that, it reads follow <job-id> on one connection (follow_run below), which
# says the job's end, its death or a stall (its watcher's quiet: that line, then quiet:, exit 10; the next wait
# goes on after it); with this CLIENT's 4 followers taken, as before, at once. Exit codes: a job's (0, 1, 2), 10 still
# running after max minutes (9: within a tool call's 10 min) or quiet, 3 DOWN or HUNG or 255 when no answer came
# (never 10 then: the SERVER's FOLLOWING line says it was reached). Several ids: wait_many.
DETACHED="$HOME/.cache/lsk/detached/$ALIAS"
WAIT_CUR="$HOME/.cache/lsk/wait/$ALIAS"         # wait's cursor per job: state after it, past a quiet already told
NOSTATE="$HOME/.cache/lsk/$ALIAS.nostate"       # this SERVER refused the job "state" (a SERVER from before)
STILL_RUNNING=10   # decision D-9 (the maintainer's): the exit code of wait for a job that runs on at its max
QUIET=11           # wait_end's own code for a job that turned quiet; wait exits $STILL_RUNNING then
JOB_ID_RE='^[0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+$'

verdict_of() {   # <RESULT line>: the exit code it means, as job() reads it
  awk -v re="$RESULT_RE" '$0 ~ re { print ($3 == "pass") ? 0 : (($3 == "aborted" && $4 == "refused:") ? 2 : 1); exit }
                          END { if (NR == 0) print 1 }' <<<"$1"
}

# A request read in the background up to the line that settles it (an ACK, a refusal, DOWN or HUNG, a crash): --detach, and
# wait <stream-id>. Ctrl-C or TERM meanwhile ends that ssh and removes its files; the command goes on on the SERVER.
SETTLE_RE='^(ACK [0-9]+-[0-9]+-[a-z-]+-[0-9]+ |REFUSE |DOWN |HUNG |ERROR )'
STREAM_ID_RE='^[0-9]{8}-[0-9]{6}-r[0-9a-f]{6}$'
BG_PID="" BG_OUT="" BG_NOTE=""
bg_stop() {    # <exit code>: the trap of INT (130) and TERM (143) while a background request runs
  local sid=""
  trap - INT TERM
  [[ -z "$BG_PID" ]] || kill "$BG_PID" 2>/dev/null || true
  if [[ -n "$BG_OUT" ]]; then
    sid="$( { head -1 "$BG_OUT" 2>/dev/null || true; } | sed -n "$SID_SED")"; rm -f "$BG_OUT" "$BG_OUT.err"
  fi
  [[ -z "$BG_NOTE" ]] || log "$BG_NOTE${sid:+ (its answer: lsk-client.sh events $sid from=0)}" || true
  exit "$1"
}
bg_start() {   # <words...>: sends them in the background; the answer goes to $BG_OUT
  BG_OUT="$(mktemp)"; trap 'bg_stop 130' INT; trap 'bg_stop 143' TERM
  ssh "${SSH_OPTS[@]}" -T "$REMOTE" "$@" </dev/null >"$BG_OUT" 2>"$BG_OUT.err" & BG_PID=$!
}
bg_settle() {  # <seconds, -1: no limit>: sets SETTLE_LINE. Returns 0 settled, 1 the answer ended unsettled, 10 not
               # settled within <seconds> (at least 2: what the SERVER has at once is read)
  local t0=$SECONDS lim="$1"
  (( lim < 0 || lim >= 2 )) || lim=2
  while :; do
    SETTLE_LINE="$(grep -m1 -E "$SETTLE_RE" "$BG_OUT" || true)"; [[ -z "$SETTLE_LINE" ]] || return 0
    if ! kill -0 "$BG_PID" 2>/dev/null; then
      SETTLE_LINE="$(grep -m1 -E "$SETTLE_RE" "$BG_OUT" || true)"; [[ -n "$SETTLE_LINE" ]] && return 0; return 1
    fi
    (( lim < 0 || SECONDS - t0 < lim )) || return 10
    sleep 0.2
  done
}
bg_leave() {   # the background request is left here (its answer no longer read)
  kill "$BG_PID" 2>/dev/null || true; wait "$BG_PID" 2>/dev/null || true
  rm -f "$BG_OUT" "$BG_OUT.err"; trap - INT TERM; BG_PID="" BG_OUT="" BG_NOTE=""
}
bg_show() {    # the background request read to its end: prints it (no STREAM/END frames); returns ssh's code
  local rc
  wait "$BG_PID" && rc=0 || rc=$?
  grep -vE '^(STREAM|END) [0-9]+-[0-9]+-r' "$BG_OUT" || true; cat "$BG_OUT.err" >&2
  rm -f "$BG_OUT" "$BG_OUT.err"; trap - INT TERM; BG_PID="" BG_OUT="" BG_NOTE=""
  return "$rc"
}

detach_job() {   # <local dir for wait's pull, or ""> <job words...>
  local dir="$1" rc sid id
  shift; check_words "$@"
  proto_gate "$@" || return $?
  if [[ -n "$(find "$NOSTREAM" -mmin -10 2>/dev/null)" ]]; then
    echo "--detach: $ALIAS runs Lanstoke from before resumable answers, where a job may end with its connection;" \
         "send it without --detach (lsk-client.sh update brings the SERVER to what is pushed)"; exit 2
  fi
  [[ -z "$dir" ]] || dir="$(cd "$dir" && pwd)"
  BG_NOTE="interrupted before the ACK: the command may or may not have reached $ALIAS; lsk-client.sh jobs shows what runs there"
  bg_start ${VWORD[@]+"${VWORD[@]}"} stream "$1" ${OWORD[@]+"${OWORD[@]}"} "${@:2}"
  # the ACK line, a refusal, or the end of the answer; the job does not depend on this connection. A test's ACK
  # comes after its AVD's boot, and a job may wait in the queue: after LSK_DETACH_WAIT seconds (20) it leaves at
  # the stream's first line instead (wait <stream-id> reads the ACK later)
  bg_settle "${LSK_DETACH_WAIT:-20}" && rc=0 || rc=$?
  sid="$(head -1 "$BG_OUT" | sed -n "$SID_SED")"
  if (( rc == 10 )) && [[ -z "$sid" ]]; then bg_settle -1 && rc=0 || rc=$?; sid="$(head -1 "$BG_OUT" | sed -n "$SID_SED")"; fi
  if [[ "$SETTLE_LINE" == ACK* ]]; then
    bg_leave; id="$(cut -d' ' -f2 <<<"$SETTLE_LINE")"
    if [[ -n "$dir" ]]; then mkdir -p "$DETACHED" && local_out "$dir" "$id" > "$DETACHED/$id"; fi
    echo "ACK $id stream=${sid:-none} detached; then: lsk-client.sh wait $id"; return 0
  fi
  if (( rc == 10 )); then   # no job id yet: wait <stream-id> learns it; a one-step command notes where results go
    bg_leave
    if [[ -n "$dir" ]]; then mkdir -p "$DETACHED" && dirname "$(local_out "$dir" x)" > "$DETACHED/$sid"; fi
    echo "detached: stream $sid (no job id yet: an AVD boots or the job waits its turn); then: lsk-client.sh wait $sid"
    return 0
  fi
  if (( ${#VWORD[@]} )) && [[ "$SETTLE_LINE" == "REFUSE malformed request. "* ]]; then
    wait "$BG_PID" && rc=0 || rc=$?      # as stream_job: a SERVER from before the handshake refused the word VWORD
    if (( rc == 2 )) && refused_word "$BG_OUT"; then
      ann_forget; ann_ask || true
      if ! ann_has v; then
        bg_leave
        log "$ALIAS no longer takes the protocol word ${VWORD[0]} (it runs older Lanstoke than it announced): nothing ran; sending the request again without it"
        NOV=1; detach_job "$dir" "$@"; return     # its proto_gate sets no v=<n> again: one resend, never a loop
      fi
    fi
    BG_NOTE=""; grep -vE '^(STREAM|END) [0-9]+-[0-9]+-r' "$BG_OUT" || true; cat "$BG_OUT.err" >&2; bg_leave; return 2
  fi
  if (( ${#OWORD[@]} && ! ANN_FRESH )) && [[ "$SETTLE_LINE" == REFUSE* ]]; then   # as stream_job: the label refused
    ann_forget
    if ann_ask && ! ann_has owner; then
      bg_leave
      log "$ALIAS no longer takes the label word ${OWORD[0]} (it runs older Lanstoke than it announced): nothing ran; sending the request again without it"
      detach_job "$dir" "$@"; return     # its proto_gate sends no label now: one resend, never a loop
    fi
  fi
  BG_NOTE=""; bg_show && rc=0 || rc=$?
  case "$SETTLE_LINE" in REFUSE*) return 2;; DOWN*|HUNG*) return 3;; ERROR*) return 1;; esac
  log "no ACK: the command may or may not have reached $ALIAS; lsk-client.sh jobs shows what runs there${sid:+ (its answer: lsk-client.sh events $sid from=0)}"
  return $(( rc ? rc : 255 ))
}

wait_ack() {   # <stream-id> <max seconds>: reads that stream (events <stream-id> from=0) up to its ACK and sets WAIT_ID;
               # the pull record of a detached one-step command moves from the stream to the job. Returns 0; else
               # prints what came instead: 2 refused (a stream not yours, or gone), 3 DOWN or HUNG, 1 a crash, 10 no ACK at
               # max, or ssh's code when no answer came
  local sid="$1" max="$2" rc base
  WAIT_ID=""
  bg_start events "$sid" from=0
  bg_settle "$max" && rc=0 || rc=$?
  if [[ "$SETTLE_LINE" == ACK* ]]; then
    bg_leave; WAIT_ID="$(cut -d' ' -f2 <<<"$SETTLE_LINE")"
    if base="$(cat "$DETACHED/$sid" 2>/dev/null)"; then printf '%s/%s\n' "$base" "$WAIT_ID" > "$DETACHED/$WAIT_ID"; rm -f "$DETACHED/$sid"; fi
    return 0
  fi
  if (( rc == 10 )); then
    bg_leave; echo "still running: stream $sid on $ALIAS, no job id yet after $(( max / 60 )) min (lsk-client.sh wait $sid waits on)"
    return "$STILL_RUNNING"
  fi
  bg_show && rc=0 || rc=$?
  case "$SETTLE_LINE" in REFUSE*) return 2;; DOWN*|HUNG*) return 3;; ERROR*) return 1;; esac
  log "no ACK in the answer of stream $sid (exit $rc); lsk-client.sh events $sid from=0 shows it"
  return $(( rc ? rc : 1 ))
}

job_status() {   # <job-id>: sets ST (running, quiet, died, pass, fail, aborted; empty: no answer) from state <job-id>
                 # after wait's cursor for it, ST_LINE (state's line) and ST_CURSOR; from jobs on a SERVER from before
  local id="$1" out cur rc
  ST="" ST_LINE="" ST_CURSOR=""
  if [[ -z "$(find "$NOSTATE" -mmin -10 2>/dev/null)" ]]; then
    cur="$(cat "$WAIT_CUR/$id" 2>/dev/null)" || cur=""
    [[ "$cur" =~ ^[0-9a-f]{8}\.[0-9]{1,15}$ ]] || cur=""
    out="$(job state "$id" ${cur:+"after=$cur"} 2>/dev/null)" && rc=0 || rc=$?
    if (( rc == 0 )); then
      ST_CURSOR="$(sed -n -E 's/^cursor: ([0-9a-f]+\.[0-9]+)([; ].*)?$/\1/p' <<<"$out" | tail -1)"   # alone, or ; <windows>
      ST_LINE="$(grep -E "^job $id " <<<"$out" | head -1)" || ST_LINE=""
      case "$ST_LINE" in
        "")                          ST=running;;    # nothing changed after the cursor: it runs, as at the last quiet
        "job $id running, quiet, "*) ST=quiet;;
        "job $id running, "*)        ST=running;;
        "job $id died: "*)           ST=died;;
        *)                           ST="$(cut -d' ' -f3 <<<"$ST_LINE")";;
      esac
      return 0
    fi
    [[ "$out" != "REFUSE malformed request. jobs: "* && "$out" != 'REFUSE not sent: the SERVER does not know "state"'* ]] \
      && return 0
    mkdir -p "$(dirname "$NOSTATE")" && : > "$NOSTATE"
  fi
  ST="$(job jobs 2>/dev/null | awk -v j="$id" '$1 == j { print $2 }')" || ST=""
}

wait_end() {   # <job-id> <max seconds, -1: no max> [quiet]: asks log <job-id> 2 until the job's RESULT and detail
               # lines. Sets WAIT_RESULT. Returns 0 ended, 1 its lsk-job died or it ended with no RESULT line in its log
               # (what the log ends with in WAIT_RESULT), 2 refused (printed), $STILL_RUNNING at max after an answer
               # that it runs, with quiet=1 $QUIET when state says it turned quiet (its line in WAIT_RESULT, the cursor
               # in WAIT_CURSOR), or the last poll's code (3 DOWN or HUNG, printed; 255) when no answer came for
               # LSK_RESUME_MIN minutes or at max. Prints nothing else. Ends at max: no reconnect scan in its last minute.
  local id="$1" max="$2" quiet="${3:-0}" t0=$SECONDS ok=$SECONDS n=0 two rc st nap="${LSK_WAIT_NAP:-20}" rest
  local lost=$(( ${LSK_RESUME_MIN:-30} * 60 )) QUERY_RETRY=1
  WAIT_RESULT=""
  while :; do
    (( max < 0 || max - (SECONDS - t0) >= 60 )) || QUERY_RETRY=0
    two="$(job log "$id" 2 2>/dev/null)" && rc=0 || rc=$?
    if (( rc == 2 )); then echo "$two"; return 2; fi
    if (( rc == 0 )); then
      ok=$SECONDS
      if [[ "$(head -1 <<<"$two")" =~ ^RESULT\ $id\ (pass|fail|aborted)( |$) && "$(sed -n 2p <<<"$two")" == "detail: "* ]]; then
        WAIT_RESULT="$(head -1 <<<"$two")"; return 0
      fi
      # Not RESULT and detail: state at once and then now and then, for a job that is no longer running: one whose
      # lsk-job was killed never writes RESULT (died); one whose RESULT is followed by more lines (a refusal of
      # several lines) has its detail line last, the line job_end writes last. And for one that turned quiet
      st=""
      if [[ "$(tail -1 <<<"$two")" == "detail: results in workspace _out/$id/"* ]]; then st=ended
      elif (( n++ == 0 || n % 6 == 0 )); then job_status "$id"; st="$ST"; fi
      if [[ "$st" == quiet ]]; then
        if (( quiet )); then WAIT_RESULT="$ST_LINE"; WAIT_CURSOR="$ST_CURSOR"; return "$QUIET"; fi
        st=running
      fi
      if [[ "$st" == died ]]; then WAIT_RESULT="died: $id ended on $ALIAS without a verdict (its lsk-job was stopped); lsk-client.sh log $id"; return 1; fi
      if [[ -n "$st" && "$st" != running ]]; then
        two="$(job log "$id" 60 2>/dev/null)" || two=""
        WAIT_RESULT="$(grep -E "^RESULT $id (pass|fail|aborted)( |\$)" <<<"$two" | tail -1)" || WAIT_RESULT=""
        [[ -z "$WAIT_RESULT" ]] || return 0
        WAIT_RESULT="ended: $id ($st on $ALIAS) has no RESULT line in the end of its log, which says:"$'\n'"$(tail -5 <<<"$two")"
        return 1
      fi
      # still running only as the SERVER said it last
      if (( max >= 0 && SECONDS - t0 >= max )); then return "$STILL_RUNNING"; fi
    else   # no answer (3 DOWN or HUNG, 255 unreachable): its line, and no "still running" that nobody said
      if (( SECONDS - ok >= lost )) || (( max >= 0 && SECONDS - t0 >= max )); then
        [[ -z "$two" ]] || echo "$two"
        log "no answer from $ALIAS for $(( (SECONDS - ok) / 60 )) min (exit $rc); $id may still run there: lsk-client.sh wait $id"
        return "$rc"
      fi
    fi
    rest=$nap; (( max < 0 || max - (SECONDS - t0) >= nap )) || rest=$(( max - (SECONDS - t0) ))
    (( rest <= 0 )) || sleep "$rest"
  done
}

tree_pids() {  # <pid>...: each, and all its processes below it
  local p
  for p in "$@"; do echo "$p"; tree_pids $(pgrep -P "$p" 2>/dev/null); done
}
WM_TMP="" WM_PIDS=()
rm_tree() {   # <dir>: gone, also one that turned unwritable meanwhile; never an error
  rm -rf "$1" 2>/dev/null || { chmod -R u+w "$1" 2>/dev/null; rm -rf "$1" 2>/dev/null; } || true
}
wait_many_stop() {   # <exit code>: the trap of INT (130), TERM (143) and HUP (129) in wait_many: each of its waits ends
                     # with its reader and ssh (no follower left on the SERVER), then their files go. A SIGKILL leaves
                     # its waits running until their max= (nothing can catch it)
  trap - INT TERM HUP
  kill -TERM $(tree_pids ${WM_PIDS[@]+"${WM_PIDS[@]}"}) 2>/dev/null || true
  wait 2>/dev/null || true
  rm_tree "$WM_TMP"
  exit "$1"
}
wait_many() {  # <max minutes> <id>...: each id's wait at once (on follow where the SERVER announces it), each one's
               # answer printed whole as it ends; exit 0 all passed, else 1 one failed, 2 one refused, 3 or 255 no
               # answer, 10 one still runs (wait again for it: its line says), 143, 129 or 137 one was stopped (TERM, HUP,
               # KILL): a stop is never hidden by a later no answer
  local max="$1" tmp i rc worst=0 left ended=()
  shift
  tmp="$(mktemp -d 2>/dev/null)" \
    || { log "no temporary folder for the waits (mktemp -d in ${TMPDIR:-/tmp} failed): nothing was waited for (exit 3)"; return 3; }
  WM_TMP="$tmp"; WM_PIDS=()
  trap 'wait_many_stop 130' INT; trap 'wait_many_stop 143' TERM; trap 'wait_many_stop 129' HUP
  proto_gate follow "$1" >/dev/null 2>&1 || true      # the announcement once, for each wait below
  i=0
  for id in "$@"; do
    # its end, however it ends (a failed job under errexit, a pull's exit 3), marked by its EXIT trap (a TERM or a
    # HUP: their exit, never the 0 of no command yet); its exit is the shell's own (wait), the mark only says when,
    # and one it cannot write changes nothing. Its answer's files made here, before it starts: a folder that turns
    # unwritable later still takes what it writes into them
    : > "$tmp/$i.out" 2>/dev/null || true; : > "$tmp/$i.err" 2>/dev/null || true
    ( trap "{ echo \$? > '$tmp/$i.rc.tmp' && mv '$tmp/$i.rc.tmp' '$tmp/$i.rc'; } 2>/dev/null || true" EXIT
      trap "exit 143" TERM; trap "exit 129" HUP
      [[ -e "$tmp/$i.out" && -e "$tmp/$i.err" ]] || exit 3        # nowhere to put its answer: no answer
      wait_cmd "$id" "max=$max" > "$tmp/$i.out" 2> "$tmp/$i.err" ) &
    WM_PIDS+=("$!"); i=$((i + 1))
  done
  left=$#
  while (( left > 0 )); do
    for ((i = 0; i < $#; i++)); do
      [[ -z "${ended[$i]:-}" ]] || continue
      # ended: its mark is there, or it is gone without one (killed; a folder it could no longer write)
      [[ -e "$tmp/$i.rc" ]] || ! kill -0 "${WM_PIDS[$i]}" 2>/dev/null || continue
      rc=0; wait "${WM_PIDS[$i]}" || rc=$?                 # its exit, as the shell kept it
      cat "$tmp/$i.out" 2>/dev/null || true; cat "$tmp/$i.err" >&2 2>/dev/null || true
      ended[$i]=1; left=$((left - 1))
      case "$rc" in
        0) ;;
        1) worst=1;;
        2) (( worst == 1 )) || worst=2;;
        10) (( worst != 0 )) || worst=10;;
        *) (( worst == 1 || worst == 2 || worst == 129 || worst == 137 || worst == 143 )) || worst=$rc;;
      esac
    done
    (( left == 0 )) || sleep 1
  done
  wait
  trap - INT TERM HUP
  rm_tree "$tmp"
  return "$worst"
}
wait_cmd() {   # wait <job-id>|<stream-id>... [max=<min>] [pull=<dir>]
  local id="" ids=() max=9 to="" w rc v errs n t0=$SECONDS left
  for w in "$@"; do
    case "$w" in
      max=*)  [[ "${w#max=}" =~ ^[0-9]{1,4}$ ]] || { echo "bad word: $w (max=<minutes>, 0 to 9999)"; exit 2; }; max=$(( 10#${w#max=} ));;
      pull=*) to="${w#pull=}"; [[ -n "$to" ]] || { echo "bad word: $w (pull=<local-dir>)"; exit 2; };;
      *)      [[ "$w" =~ $JOB_ID_RE || "$w" =~ $STREAM_ID_RE ]] \
                || { echo "usage: wait <job-id>|<stream-id>... [max=<min>] [pull=<dir>]   (the id from ACK, or from detached: stream)"; exit 2; }
              [[ " ${ids[*]-} " == *" $w "* ]] || ids+=("$w");;
    esac
  done
  if (( ${#ids[@]} == 0 )); then
    echo "usage: wait <job-id>|<stream-id>... [max=<min>] [pull=<dir>]   (the id from ACK, or from detached: stream)"; exit 2
  fi
  if (( ${#ids[@]} > 1 )); then
    (( ${#ids[@]} <= 4 )) || { echo "usage: wait takes at most 4 ids at once (this CLIENT's followers on the SERVER)"; exit 2; }
    [[ -z "$to" ]] || { echo "usage: pull=<dir> takes one id (several: each pulls where its --detach said)"; exit 2; }
    wait_many "$max" "${ids[@]}"; return
  fi
  id="${ids[0]}"
  if [[ "$id" =~ $STREAM_ID_RE ]]; then   # detached before its ACK: the job id first
    wait_ack "$id" $(( max * 60 )) && rc=0 || rc=$?
    (( rc == 0 )) || return "$rc"
    id="$WAIT_ID"
  fi
  [[ -n "$to" ]] || to="$(cat "$DETACHED/$id" 2>/dev/null || true)"
  left=$(( max * 60 - (SECONDS - t0) )); (( left > 0 )) || left=0
  rc=-1 FOLLOW_TAKEN=0
  if proto_gate follow "$id" >/dev/null 2>&1 && ann_has follow; then
    follow_wait "$id" "$left" && rc=0 || rc=$?
    (( ! FOLLOW_TAKEN )) || rc=-1
  fi
  if (( rc == -1 )); then      # asked as before: in what is left of max (follow may have taken some)
    left=$(( max * 60 - (SECONDS - t0) )); (( left > 0 )) || left=0
    wait_end "$id" "$left" 1 && rc=0 || rc=$?
  fi
  case "$rc" in
    0) v="$(verdict_of "$WAIT_RESULT")";;
    1) v=1;;
    "$STILL_RUNNING") echo "still running: $id on $ALIAS after $max min (lsk-client.sh wait $id waits on)"; return "$rc";;
    "$QUIET")   # the next wait passes this quiet: state after its cursor
      [[ -z "$WAIT_CURSOR" ]] || { mkdir -p "$WAIT_CUR" && echo "$WAIT_CURSOR" > "$WAIT_CUR/$id"; }
      echo "$WAIT_RESULT"
      echo "quiet: $id still runs on $ALIAS, but nothing of it moved for a while (its line above); lsk-client.sh wait $id waits on past this quiet, cancel $id stops it"
      return "$STILL_RUNNING";;
    *) return "$rc";;
  esac
  rm -f "$WAIT_CUR/$id"
  echo "$WAIT_RESULT"
  if (( v != 0 )); then   # the first 5 lines of its errors (else of its crashes), read from the end of its log
    errs="$(job log "$id" 200 2>/dev/null | awk '
      /^(errors|device crashes) \([0-9]+ lines, all in _out\/[^ ]+\.txt\):$/ { k = ($1 == "errors") ? "e" : "c"
        n[k] = ($1 == "errors") ? $2 : $3; sub(/^\(/, "", n[k]); n[k] += 0; p[k] = $NF; sub(/\):$/, "", p[k]); got[k] = 0; cur = k; next }
      cur != "" && got[cur] < 5 && got[cur] < n[cur] { l[cur, ++got[cur]] = $0; next }
      { cur = "" }
      END { k = ("e" in n) ? "e" : (("c" in n) ? "c" : ""); if (k == "") exit
            for (i = 1; i <= got[k]; i++) print l[k, i]
            if (n[k] > got[k]) print "... " n[k] - got[k] " more line" (n[k] - got[k] > 1 ? "s" : "") " in " p[k] }')" || errs=""
    [[ -z "$errs" ]] || printf '%s\n' "$errs"
  fi
  if [[ -n "$to" ]]; then
    BRIEF_COPY=1; pull "_out/$id" "$to"; echo "LOCAL results: $to/"
    rm -f "$DETACHED/$id"
    index_add "$id" "$to" - now "$WAIT_RESULT"      # M-13 (its words: not known here)
  fi
  return "$v"
}

# ---- follow (M-3 step 2): watch, and wait on a SERVER that announces follow ---------------------------------------
# follow <job-id> | follow owner=<label> holds one connection the SERVER writes to only when something of the job
# changes (its phase, each tenth of its tasks or tests, a failed test, a stall, late, its AVD's stage), then its
# RESULT line (or that it died); owner=: each running build, test, AVD start and SDK install of that label, then the
# line "no job of owner=<label> runs here now" (M-11, with idle, to a SERVER that announces keep: of an AVD the label
# started, once, "avd <avd> idle=<n>m stops-in=<n>m (avd keep <avd>)" before its idle stop, and before that last line
# one line of those still up, "avd <avd> runs, stops-in=<n>m[, +<k> more] (...)": printed, kept nowhere). FOLLOW_PY runs the ssh and reads its answer: each whole line, the
# moment it comes, into a state file (the bytes of each job's change lines, its end) and, for watch, to stdout in
# one write; a line cut short is left for the resume, which asks from those bytes (from=), so no line comes twice.
# The SERVER's first line, FOLLOWING <what>, says it took the follow; its empty lines (one a minute while nothing
# changes) keep a link alive: both are read past. A wait stops at a stall (exit 11 here). Its exit: ssh's, 10 at the
# deadline once a whole line came (else, FIRST_S later, 255: no answer), 11 a stall, 141 stdout closed, 130 a signal
# (its ssh ends with it); and when whoever ran it went away, it ends its ssh too.
FOLLOWED="$HOME/.cache/lsk/follow/$ALIAS"       # watch's state files: a watch run again goes on after the last one
FOLLOW_PY='
import json, os, re, select, signal, subprocess, sys, time
mode, state, err, deadline = sys.argv[1:5]
deadline = float(deadline)
if deadline > 0:        # max=0 too: the time for one answer (a job that ended gives its RESULT at once)
    deadline = max(deadline, time.time() + 5)
FIRST_S = 15            # FOLLOWING may come this much after the deadline: ssh connects in 10 s at most, then the gate
seen = False            # a whole line came (FOLLOWING first): the SERVER took it; the deadline: the job still runs
try:
    with open(state) as f:
        st = json.load(f)
    assert isinstance(st, dict) and isinstance(st.get("offs", {}), dict) and isinstance(st.get("done", {}), dict)
except (OSError, ValueError, AssertionError):
    st = {}
offs, done = st.setdefault("offs", {}), st.setdefault("done", {})
st.pop("said", None)
st.pop("stall", None)
CHANGE = re.compile(rb"^(job|RESULT) ([0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+) ")
END = re.compile(rb"^(RESULT [^ ]+ |job [^ ]+ died: )")
# M-11 (follow owner= idle): an AVD of the label about to idle out; at the end, one still up and its time left
WARN = re.compile(rb"^avd [^ ]+ (idle=[0-9]+m stops-in=[0-9]+m |runs[,( ])")
def save():
    with open(state + ".tmp", "w") as f:
        json.dump(st, f)
    os.replace(state + ".tmp", state)
def out(b):
    v = memoryview(b)
    while v:
        v = v[os.write(1, v):]
p = subprocess.Popen(sys.argv[5:], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=open(err, "wb"))
def stop(*_):
    p.kill()
    os._exit(130)
SIGS = (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)
for s in SIGS:
    signal.signal(s, stop)
parent, fd, buf = os.getppid(), p.stdout.fileno(), b""
while True:
    left = deadline + (0 if seen else FIRST_S) - time.time() if deadline > 0 else 5
    if left <= 0:
        p.kill(); p.wait(); sys.exit(10 if seen else 255)
    if not select.select([fd], [], [], min(5, left))[0]:
        if os.getppid() != parent:
            p.kill(); sys.exit(1)
        continue
    chunk = os.read(fd, 65536)
    if not chunk:
        break
    buf += chunk
    while b"\n" in buf:
        line, buf = buf.split(b"\n", 1)
        line += b"\n"
        seen = True             # any whole line: the SERVER answered (one from before FOLLOWING sends none)
        if line == b"\n" or line.startswith(b"FOLLOWING "):
            continue
        m = CHANGE.match(line)
        jid = m.group(2).decode() if m else None
        if jid in done:
            continue
        text = line.decode(errors="replace").rstrip("\n")
        ends = line.startswith(b"no job of owner=")
        warn = not jid and WARN.match(line) is not None     # said by the SERVER: printed, never kept
        # printed, then taken, with no signal between: a line that could not be printed is not taken (the next
        # watch prints it), and one printed is never printed again
        signal.pthread_sigmask(signal.SIG_BLOCK, SIGS)
        if mode == "watch" and (jid or ends or warn):
            try:
                out(line)
            except BrokenPipeError:
                p.kill(); sys.exit(141)
        if jid and END.match(line):
            done[jid] = text
        elif jid:
            offs[jid] = offs.get(jid, 0) + len(line)
        elif ends:
            st["end"] = text
        elif not warn:
            st["said"] = text
        save()
        signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGS)
        if mode == "wait" and jid and b" stalled quiet=" in line and not END.match(line):
            st["stall"] = text; save(); p.kill(); p.wait(); sys.exit(11)
sys.exit(p.wait())
'
follow_froms() {   # <state-file> [owner]: the words from= of a resume, from the bytes of each job's lines in it
  python3 -I -c 'import json, sys
try:
    st = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    sys.exit(0)
offs, done = st.get("offs") or {}, st.get("done") or {}
for j, n in offs.items():
    if j not in done and isinstance(n, int) and n > 0:
        print(f"from={j}:{n}" if len(sys.argv) > 2 else f"from={n}")' "$@"
}
follow_get() {     # <state-file> <key> [job-id]: what the state file holds: done (of the job, or any), end, said, stall
  python3 -I -c 'import json, sys
try:
    st = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    sys.exit(0)
v = st.get(sys.argv[2])
if isinstance(v, dict):
    v = v.get(sys.argv[3]) if len(sys.argv) > 3 else "\n".join(v.values())
print(v or "", end="")' "$@"
}
follow_run() {   # <watch|wait> <state-file> <max seconds, -1: none> <follow words...>: follow, resumed after a cut for up
                 # to LSK_RESUME_MIN minutes without contact, or to max. Contact: an answer that brought a line, or a
                 # connection that held a minute. Returns 0 the answer is whole (its end in the state file), 2 refused
                 # (the line said; a resume after a cut takes its own old follower's place on the SERVER, by its fid=,
                 # so this CLIENT's four followers taken is a refusal too), 10 at max, 11 a stall (wait), 141 stdout
                 # closed, else ssh's
                 # last code (255: no answer) after LSK_RESUME_MIN or at max
  local mode="$1" st="$2" max="$3" rc t1 ok=$SECONDS nap="${LSK_RESUME_NAP:-5}" lost=$(( ${LSK_RESUME_MIN:-30} * 60 ))
  local froms deadline=0 tries=0 said w own="" fid
  shift 3
  (( max < 0 )) || deadline=$(( $(date +%s) + max ))
  # this follower's own id, the same in each of its resumes: the SERVER lets a resume take the place of its follower
  # before the cut (one it may not have seen go), and never another's
  fid="$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" || fid=""; [[ "$fid" =~ ^[0-9a-f]{16}$ ]] || fid=""
  [[ "$1" != owner=* ]] || own=owner
  while :; do
    froms=(); while IFS= read -r w; do froms+=("$w"); done < <(follow_froms "$st" $own)
    t1=$SECONDS
    python3 -I -c "$FOLLOW_PY" "$mode" "$st" "$st.err" "$deadline" \
      ssh "${SSH_OPTS[@]}" -T "$REMOTE" ${VWORD[@]+"${VWORD[@]}"} follow "$@" ${froms[@]+"${froms[@]}"} ${fid:+"fid=$fid"} \
      && rc=0 || rc=$?
    case "$rc" in 10|11|130|141) rm -f "$st.err"; return "$rc";; esac
    if [[ "$1" == owner=* ]]; then [[ -z "$(follow_get "$st" end)" ]] || { rm -f "$st.err"; return 0; }
    else [[ -z "$(follow_get "$st" done "$1")" ]] || { rm -f "$st.err"; return 0; }; fi
    said="$(follow_get "$st" said)"
    if (( rc == 2 )) && [[ -n "$said" ]]; then rm -f "$st.err"; return 2
    elif (( SECONDS - t1 >= 60 )) || [[ "$(follow_froms "$st" $own)" != "$(printf '%s\n' ${froms[@]+"${froms[@]}"})" ]]; then
      ok=$SECONDS                     # contact: a line came, or the connection held a while
    fi
    if (( SECONDS - ok >= lost )) || (( deadline > 0 && $(date +%s) >= deadline )); then
      cat "$st.err" >&2 2>/dev/null; rm -f "$st.err"
      if (( SECONDS - ok >= lost )); then
        said="no answer from $ALIAS for $(( (SECONDS - ok) / 60 )) min (exit $rc); lsk-client.sh watch or wait goes on where it was"
      else said="no whole answer from $ALIAS by the time max= gave (exit $rc); lsk-client.sh wait goes on where it was"; fi
      # watch: on stdout, as its change lines (Monitor makes events of stdout lines only)
      if [[ "$mode" == watch ]]; then log "$said" 2>&1; else log "$said"; fi
      (( rc )) && return "$rc"; return 255
    fi
    grep -hE '^(DOWN|HUNG) ' "$st.err" >&2 2>/dev/null || true
    log "follow: connection lost (exit $rc); resuming ..."
    sleep "$nap"; (( nap < 30 )) && nap=$(( nap * 2 )); tries=$(( tries + 1 ))
    if (( rc == 255 )); then reconnect || true; fi
  done
}
watch_cmd() {   # watch [<job-id>|mine]
  local what="${1:-mine}" st rc res words
  (( $# <= 1 )) || { echo "usage: watch [<job-id>|mine]   (mine, the default: this session's label's jobs)"; return 2; }
  if [[ "$what" == mine ]]; then
    if [[ -z "$OWNER" ]]; then
      echo "REFUSE watch mine: this session has no label (set LSK_OWNER=<label>; a Claude Code session has one); watch <job-id>"
      return 2
    fi
    is_label "$OWNER" || { no_label; return 2; }
    words=("owner=$OWNER"); st="$FOLLOWED/$OWNER.mine"
  elif [[ "$what" =~ $JOB_ID_RE ]]; then words=("$what"); st="$FOLLOWED/${OWNER:--}.$what"
  else echo "usage: watch [<job-id>|mine]   (the id from ACK)"; return 2; fi
  proto_gate follow "${words[@]}" || return $?
  # M-11: mine, to a SERVER with keep: the idle stops of the label's AVDs too (idle), which this CLIENT prints
  if [[ "$what" == mine ]] && ann_has keep; then words+=(idle); fi
  mkdir -p "$FOLLOWED"
  follow_run watch "$st" -1 "${words[@]}" && rc=0 || rc=$?
  if (( rc == 2 )) && [[ "${words[*]: -1}" == idle && "$(follow_get "$st" said)" == "REFUSE usage: follow "* ]] \
     && (( ! ANN_FRESH )); then           # a SERVER rolled back under a kept announcement: asked again; one that
    ann_forget; ann_ask || true            # no longer announces keep is followed once more, without idle
    proto_gate follow "${words[@]:0:1}" || return $?
    if ! ann_has keep; then unset 'words[1]'; follow_run watch "$st" -1 "${words[@]}" && rc=0 || rc=$?; fi
  fi
  if (( rc == 2 )); then
    res="$(follow_get "$st" said)"
    if [[ "$res" == "REFUSE malformed request. "* ]] && (( ! ANN_FRESH )); then   # rolled back under a kept announcement
      ann_forget; ann_ask || true; proto_gate follow "${words[@]}" || return $?
    fi
    echo "$res"; return 2
  fi
  (( rc == 0 )) || return "$rc"
  if [[ "${words[0]}" == owner=* ]]; then   # 0 when each job it told the end of passed
    res="$(follow_get "$st" done)"; rm -f "$st"
    awk -v re="$RESULT_RE" 'NF && !($0 ~ re && $3 == "pass") { bad = 1 } END { exit bad }' <<<"$res" || return 1
    return 0
  fi
  res="$(follow_get "$st" done "$what")"; rm -f "$st"
  [[ "$res" =~ $RESULT_RE ]] || return 1
  return "$(verdict_of "$res")"
}
follow_wait() {  # <job-id> <max seconds>: as wait_end, on follow (the SERVER says each change; nothing is polled). Sets
                 # WAIT_RESULT; returns 0 ended, 1 died, 2 refused (printed), $STILL_RUNNING at max, $QUIET at a stall
                 # (its line in WAIT_RESULT; the next wait goes on after it), 3 or 255 no answer; FOLLOW_TAKEN=1 when
                 # this CLIENT's followers are all taken: wait then asks as before
  local id="$1" max="$2" st="$WAIT_CUR/$1.follow" rc said
  mkdir -p "$WAIT_CUR"
  follow_run wait "$st" "$max" "$id" && rc=0 || rc=$?
  WAIT_RESULT="" WAIT_CURSOR=""
  case "$rc" in
    0)  WAIT_RESULT="$(follow_get "$st" done "$id")"; rm -f "$st"
        if [[ "$WAIT_RESULT" == "job $id died: "* ]]; then
          WAIT_RESULT="died: $id ended on $ALIAS without a verdict (its lsk-job was stopped); lsk-client.sh log $id"; return 1
        fi
        return 0;;
    10) return "$STILL_RUNNING";;
    11) WAIT_RESULT="$(follow_get "$st" stall)"; return "$QUIET";;
    2)  said="$(follow_get "$st" said)"
        # this CLIENT's followers all taken; or a SERVER rolled back under a kept announcement, which knows no follow
        # (or no v=<n>): nothing ran, and wait asks as before (a resend without v=<n> is that path's)
        if [[ "$said" == "REFUSE follow: this CLIENT has "* ]]; then FOLLOW_TAKEN=1; rm -f "$st"; return 255; fi
        if [[ "$said" == "REFUSE malformed request. "* ]]; then ann_forget; FOLLOW_TAKEN=1; rm -f "$st"; return 255; fi
        echo "$said"; return 2;;
    *)  return "$rc";;
  esac
}

# a one-step command whose answer broke off for good waits this long for the job's end (LSK_RUN_WAIT_MIN, 120)
RUN_WAIT_MAX=$(( 10#${LSK_RUN_WAIT_MIN:-120} * 60 ))
RUN_ID_FILE=""   # release: run_and_pull writes there the job id it checked and pulled, and the project, for release_cmd
run_and_pull() {   # run a job, stream it, then pull its _out/<id> into local_out <dir> <id>
  local dir="$1"; shift
  local tmp; tmp="$(mktemp)"
  set +e; job "$@" | tee_out "$tmp"; local ps=("${PIPESTATUS[@]}"); set -e
  local rc=${ps[0]}
  # this command's output closed (L-30): no wait for the job, no pull
  if (( rc == GONE || ps[1] != 0 )); then rm -f "$tmp"; return $GONE; fi
  # grep finds nothing for a job refused before it got an id, and a screenshot prints no ACK:
  # "|| true", or pipefail and set -e would end the script here, silently, with exit 1.
  local id; id="$( { grep -oE '^RESULT [0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+' "$tmp" || true; } | tail -1 | cut -d' ' -f2)"
  local ack; ack="$( { grep -oE '^ACK [0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+' "$tmp" || true; } | tail -1 | cut -d' ' -f2)"
  local res; res="$( { grep -E '^RESULT [0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+ ' "$tmp" || true; } | tail -1)"
  rm -f "$tmp"
  if [[ -z "$id" && -n "$ack" ]]; then   # the stream dropped, the job runs on: wait for it on the server
    log "stream ended before RESULT; waiting for $ack on the server (up to $(( RUN_WAIT_MAX / 60 )) min)"
    wait_end "$ack" "$RUN_WAIT_MAX" && rc=0 || rc=$?
    case "$rc" in
      0) echo "$WAIT_RESULT"; rc="$(verdict_of "$WAIT_RESULT")"; res="$WAIT_RESULT";;
      1) echo "$WAIT_RESULT"; res="$WAIT_RESULT";;   # died, or no RESULT line: its results so far are pulled
      "$STILL_RUNNING")                  # wait pulls them where this command would have
         mkdir -p "$DETACHED" && local_out "$(cd "$dir" && pwd)" "$ack" > "$DETACHED/$ack"
         echo "still running: $ack on $ALIAS after $(( RUN_WAIT_MAX / 60 )) min (lsk-client.sh wait $ack waits on, and pulls)"
         return "$rc";;
      *) return "$rc";;
    esac
    id="$ack"
  fi
  if [[ -n "$id" ]]; then
    local to; to="$(local_out "$dir" "$id")"
    pull "_out/$id" "$to"
    echo "LOCAL results: $to/"
    index_add "$id" "$to" "${PUSHED:--}" now "$res" "$@"     # M-13
    [[ -z "$RUN_ID_FILE" ]] || printf '%s\n%s\n' "$id" "${PUSHED:-}" > "$RUN_ID_FILE"   # release: the id it pulled
  fi
  return "$rc"
}

# ---- release: built on the SERVER without the key, signed here (Step 1.8) ---------------------------------------
# release <local-dir> [project] [gradle words...] [ks=..] [alias=..] [props=..]: build (push, the build on the SERVER,
# pull; bundleRelease unless a task is named), then lsk-sign.py signs each unsigned .aab/.apk of a release variant the
# job brought back into <its results>/signed/, verifies it, and names the pulled mapping.txt and native debug symbols.
# The key, its properties file and the passwords never leave this CLIENT (push holds them back, L-23), and bash never
# holds a password: lsk-sign.py reads them. A word right after <local-dir> with no ':' or '=' and no leading '-' is the
# project (else LSK_PROJECT, else the folder's name); a task there takes its ':' form. Exit: the build's code when it
# fails (with a hint when it failed for want of the signing file), 1 when signing fails or nothing came back, 0 signed.
# How a release build says it wanted the key or its properties file: AGP's words (ValidateSigningTask,
# IncrementalPackagerBuilder), and the JVM's for a build script that reads the file without checking it is there
SIGNING_FAIL_RE="Keystore file '[^']*' not found for signing config|Keystore file not set for signing config|SigningConfig \"[^\"]*\" is missing required property|(signing|keystore)\\.properties \\(No such file or directory\\)|\\.(jks|keystore|p12|pfx) \\(No such file or directory\\)"
signing_word() {   # <word>: 0 when release may send it; else one line why (never its value) and 1. Every word of a
  # job goes to the SERVER, which logs it: AGP's injected signing properties, a key that names a password, a keystore
  # or a key alias (-P, -D, --project-prop=, --system-prop=, env= or a bare one, in any case), and the key's own words
  # in another case stay here.
  local lw key shown="$1" k="$1" parts=() p secret=0
  lw="$(lower "$1")"; case "$lw" in env=*|--project-prop=*|--system-prop=*) k="${k#*=}";; esac
  k="${k%%=*}"; k="${k#-[PpDd]}"; key="$(lower "$k")"
  [[ "$1" != *=* ]] || shown="${1%"${1#*=}"}…"; [[ "$lw" != env=*=* ]] || { shown="${1#*=}"; shown="env=${shown%%=*}=…"; }
  # a secret: a part of the key (split at . _ - and other signs, and between camelCase words) that ends in password,
  # passwd, passphrase, secret or credential(s), or is pass, pwd or pw, alone or after store, key, keystore, signing,
  # upload, release or secret (storePassword, MYAPP_STORE_PWD, signing.pw, upload_secret, keypass, SECRETPASSWORD);
  # not a word that only holds one (compassVersion, bypass). A safety net only: a secret never belongs in release's words
  k="$(sed -E 's/([a-z0-9])([A-Z])/\1 \2/g; s/([A-Z])([A-Z][a-z])/\1 \2/g' <<< "$k")"
  read -ra parts <<< "$(lower "${k//[^A-Za-z0-9]/ }")"
  for p in ${parts[@]+"${parts[@]}"}; do
    [[ ! "$p" =~ (password|passwd|passphrase|secret|credentials?)$|^(store|key|keystore|signing|upload|release|secret)?(pass|pwd|pw)$ ]] \
      || secret=1
  done
  if [[ "$key" == android.injected.signing* || ( "$1" == *=* && ( $secret == 1 || "$key" =~ storefile|keystore|keyalias|^(ks|alias|props)$ ) ) ]]; then
    echo "release: $shown is refused: it would take signing material to the SERVER, which logs every word. The key's" \
         "words are ks=, alias= and props= (lowercase; they stay here); its passwords go in signing.properties," \
         "LSK_STORE_PASS and LSK_KEY_PASS, or at the terminal"
    return 1
  fi
}
release_cmd() {
  local d="${1:-}" proj="${LSK_PROJECT:-}" w gw=() kw=() task=0 skip=0 tmp idf id="" to="" rc ps
  [[ -n "$d" ]] || { echo "usage: release <local-dir> [project] [gradle words...] [ks=<keystore>] [alias=<alias>] [props=<file>] [again]"; exit 2; }
  shift
  if [[ -n "${1:-}" && "$1" != -* && "$1" != *[:=]* && "$(lower "$1")" != again ]]; then
    if [[ "$1" =~ ^(bundle|assemble)[A-Z] ]]; then
      echo "release: $1 is a Gradle task, not a project: :app:$1, or the project first (release <dir> <project> $1)"; exit 2
    fi
    proj="$1"; shift
  fi
  for w in "$@"; do
    case "$w" in
      ks=*|alias=*|props=*) kw+=("$w"); continue;;   # for lsk-sign.py, never sent
      out=*|project=*) echo "release: ${w%%=*}= is sign's word: release signs into its results' signed/ folder, with the" \
                             "project's key (the project is the word after <local-dir>); lsk-client.sh sign <the .aab> out=<dir>"
                       exit 2;;
    esac
    [[ "$(lower "$w")" != again ]] || { kw+=(again); continue; }   # lsk-sign.py's too: no task for Gradle
    signing_word "$w" || exit 2
    gw+=("$w")
    if (( skip )); then skip=0
    elif [[ "$w" =~ ^(-x|--exclude-task|--tests)$ ]]; then skip=1
    elif [[ "$w" != -* && "$w" != *=* ]]; then task=1; fi
  done
  (( task )) || gw=(bundleRelease ${gw[@]+"${gw[@]}"})
  tmp="$(mktemp)"; idf="$(mktemp)"; RUN_ID_FILE="$idf"
  # push and the build (LSK_STORE_PASS and LSK_KEY_PASS were unexported before the SERVER was looked for)
  set +e
  ( set -e; push "$d" "$proj"; run_and_pull "$d" gradle "$PUSHED" "${gw[@]}" ) |
    tee_out "$tmp"
  ps=("${PIPESTATUS[@]}"); set -e
  RUN_ID_FILE=""; rc=${ps[0]}
  # The results are where run_and_pull pulled them: local_out of the job id it checked, never a line of the answer
  # (the SERVER's own words: a "LOCAL results:" line there would name any folder of this CLIENT)
  { IFS= read -r id && IFS= read -r PUSHED; } < "$idf" || true
  rm -f "$idf"
  [[ "$id" =~ $JOB_ID_RE ]] && to="$(local_out "$d" "$id")" || to=""
  if (( rc == GONE || ps[1] != 0 )); then rm -f "$tmp"; return $GONE; fi
  if (( rc != 0 )); then
    # the brief answer shows 10 error lines: the pulled errors.txt and job.log have all of them
    if grep -sqE "$SIGNING_FAIL_RE" "$tmp" ${to:+"$to/errors.txt" "$to/job.log"}; then
      echo "hint: the release build on $ALIAS wanted the upload key or its properties file, which never leave this CLIENT:" \
           "set the release signingConfig only when signing.properties exists (client/CLIENT-SETUP.md, Release builds);" \
           "the SERVER then builds it unsigned and release signs it here"
    fi
    (( rc != STILL_RUNNING )) || echo "release: nothing signed yet; once wait has pulled the results: lsk-client.sh sign <the .aab>"
    rm -f "$tmp"; return "$rc"
  fi
  rm -f "$tmp"
  [[ -n "$to" && -d "$to" ]] \
    || { echo "release: no results came back from $ALIAS (no job id this CLIENT could check and pull): nothing to sign"; return 1; }
  ( export LSK_STORE_PASS LSK_KEY_PASS; exec python3 -I "$SIGN_PY" release "$to" "$d" ${kw[@]+"${kw[@]}"} )   # by name
}

# update [--hook]: this CLIENT's clone, then the SERVER (its request update), each to what is pushed.
# The clone moves only by a fast-forward of the branch it tracks, never over local changes or commits of its
# own; client/install.sh never runs from here (a change to it is named). --hook (the skill's hook, once a
# session): a JSON note for Claude when something changed or the two differ; never fails, never blocks.
CLONE="$(dirname "$(dirname "$SELF")")"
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
state_fetch() {   # [seconds, 5]: state's answer, on the shared connection, for at most that long in all (a hung
                  # SERVER gives nothing): its announcement (kept, else a ping), then state, only from a SERVER that
                  # announces it (a released one would refuse it and log a DENY each time). No v=<n> (never refused)
  local t0=$SECONDS out left
  if ! ann_cached; then
    out="$( { bounded 3 ssh "${SSH_OPTS[@]}" ${MUX_OPTS[@]+"${MUX_OPTS[@]}"} -T "$REMOTE" ping 2>/dev/null || true; } | head -1)"
    [[ "$out" == "PONG "* ]] || return 1
    ann_from "$out"; ANN_FRESH=1; ann_keep
  fi
  ann_has state || return 1
  left=$(( ${1:-5} - (SECONDS - t0) )); (( left >= 1 )) || return 1
  bounded "$left" ssh "${SSH_OPTS[@]}" ${MUX_OPTS[@]+"${MUX_OPTS[@]}"} -T "$REMOTE" state 2>/dev/null
}
keep_answer() {   # <state|queue> <file>: a whole answer (state's ends with its cursor line, queue's has both its lines)
                  # into ~/.cache/lsk/<alias>.<state|queue>, after a line "lsk-cache <kind> <epoch>": what statusline
                  # reads. Not with LSK_NO_CACHE. KEPT=1 once it is kept; state's also ends the failed try statusline
                  # --refresh recorded (<alias>.fail: the SERVER answered since)
  local k="$1" f="$2" to="$HOME/.cache/lsk/$ALIAS.$1"
  KEPT=0
  [[ -z "${LSK_NO_CACHE:-}" && -s "$f" ]] || return 0
  if [[ "$k" == state ]]; then grep -q '^cursor: ' "$f" || return 0
  else grep -q '^queue gradle ' "$f" && grep -q '^queue emus ' "$f" || return 0; fi
  if { mkdir -p "${to%/*}" && { echo "lsk-cache $k $(date +%s)"; cat "$f"; } > "$to.$$" && mv -f "$to.$$" "$to"; } 2>/dev/null; then
    KEPT=1; [[ "$k" != state ]] || rm -f "${to%.*}.fail" 2>/dev/null || true
  else rm -f "$to.$$" 2>/dev/null || true; fi
}
hook_state() {   # M-14 (a): one line for the session's hook when something of this CLIENT runs, waits or is reserved on
                 # the SERVER (state: its jobs, its AVDs, booting ones too), else nothing; at most 200 characters, read
                 # by lsk-state.awk; for at most 5 s (state_fetch)
  local f
  f="$(mktemp)" || return 0
  state_fetch 5 > "$f" || true
  keep_answer state "$f"
  awk -v mode=brief -v owner="$OWNER" -f "$STATE_AWK" "$f" 2>/dev/null || true
  rm -f "$f"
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
  else set +e; job update > "$srv" 2>&1; rc=$?; set -e; ann_forget; fi    # its protocol may have changed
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
      { grep -E '^(updated|REFUSE|DOWN|HUNG|ERROR|lsk-server restarts|the installer|running boxes)' "$srv" || true; } | sed 's/^/SERVER: /'
    fi
    if [[ -z "$at" ]]; then echo "SERVER: no answer about its commit$( (( rc < 3 )) || echo " (not reached: exit $rc)")"
    elif [[ "$at" == "$CLIENT_AT" ]]; then echo "CLIENT and SERVER both run $at"
    else echo "SERVER runs $at, this CLIENT $CLIENT_AT$( (( CLIENT_AHEAD == 0 )) || echo ": this CLIENT has commits not pushed yet (pushing is the user's; then lsk-client.sh update)")"
    fi
  } > "$note.sum"
  if (( hook )); then
    : > "$note.state"
    if [[ -n "$ADDR" ]] && (( rc < 3 )); then hook_state > "$note.state" || true; fi
    if (( CLIENT_MOVED || moved )) || ! grep -q '^CLIENT and SERVER both run' "$note.sum"; then
      python3 -I -c 'import json, sys
print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext":
    "Lanstoke update (the lsk-android-remote skill, once a session: this CLIENT and its SERVER, to what is pushed):\n"
    + sys.stdin.read() + open(sys.argv[1]).read()}}))' "$note.state" < "$note.sum"
    elif [[ -s "$note.state" ]]; then      # nothing moved: the line alone
      python3 -I -c 'import json, sys
print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": sys.stdin.read()}}))' < "$note.state"
    fi
    rm -f "$note.state"
    rc=0
  else
    cat "$note.sum"
  fi
  rm -f "$note" "$note.sum" "$srv"
  return "$rc"
}

version_cmd() {   # version: both sides' protocol numbers, the range each serves, their commits and whether they fit, as the
                  # SERVER says it now (help's last line). Exit 0 they fit, 2 they do not, else the request's own code
  local out last at cl rc why miss="" f
  [[ $# == 0 ]] || { echo "usage: version"; return 2; }
  cl="$(git -C "$CLONE" rev-parse --short=7 HEAD 2>/dev/null)" || cl=""
  echo "CLIENT: protocol ${CLIENT_PROTOCOL:-1 (no number: $PROTO_FILE cannot be read)}, works with SERVERs of protocol" \
       "${CLIENT_ACCEPTS_MIN:-1} and later; commit ${cl:-unknown (not a git clone)}"
  if [[ -z "$ADDR" ]]; then echo "SERVER: no answer about its protocol (exit 3): $NOT_FOUND"; return 3; fi
  out="$(job help 2>/dev/null)" && rc=0 || rc=$?
  last="$(tail -1 <<<"$out")"
  if [[ "$last" != "lsk-server commit "* ]]; then
    echo "SERVER: no answer about its protocol (exit $rc)${out:+: $(grep -m1 -E '^(DOWN|HUNG|REFUSE|ERROR) ' <<<"$out" || head -1 <<<"$out")}"
    return $(( rc ? rc : 1 ))
  fi
  ann_from "$last"; ANN_FRESH=1; ann_keep
  at="${last#lsk-server commit }"; at="${at% protocol=*}"
  if [[ "$ANN" == protocol=* ]]; then
    echo "SERVER: protocol $(ann_field protocol), serves CLIENTs of protocol $(ann_field accepts) and later; commit $at;" \
         "features: $(ann_field features | tr ',' ' ')"
  else
    echo "SERVER: protocol 1 (it announces none: Lanstoke from before the handshake), serves every CLIENT; commit $at"
  fi
  why="$(proto_misfit)"
  if [[ -n "$why" ]]; then echo "fit: no: $why"; return 2; fi
  for f in ${KNOWN_FEATURES//,/ }; do [[ "$f" == v ]] || ann_has "$f" || miss+=" $f"; done
  if [[ -n "$CLIENT_PROTOCOL" ]] && ann_has v; then why="this CLIENT tells it its number (v=$CLIENT_PROTOCOL)"
  else why="this CLIENT sends it no protocol word"; fi
  echo "fit: yes; $why${miss:+; refused here before sending, as the SERVER lacks them:$miss}"
}

[[ "${1:-}" =~ ^(build|itest|run|shot|release)$ ]] && BRIEF_COPY=$BRIEF   # a one-step command's brief answer: no counts
if (( DETACH )); then   # --detach: a build's or a test's command only
  ok=0; w=("$@"); [[ "${1:-}" == run ]] && w=("${@:3}")
  [[ "${w[0]:-}" =~ ^(build|itest|gradle|test)$ ]] && ok=1
  [[ "${w[0]:-}" == device && "${w[2]:-}" =~ ^(instrument|orchestrate)$ ]] && ok=1
  [[ "${w[0]:-}" == avd && "${w[1]:-}" == start ]] && ok=1        # a boot is a job with an ACK too (M-6)
  (( ok )) || { echo "--detach: only for build, itest, gradle, test, device <avd> instrument|orchestrate, avd start, and run with those"; exit 2; }
  case "$1" in
    build) d="${2:?usage: --detach build <local-dir> <gradle tasks/flags...>}"; shift 2
           proto_gate gradle - "$@" || exit $?      # before the push: a word the SERVER does not know sends nothing
           push "$d" "${LSK_PROJECT:-}"; detach_job "$d" gradle "$PUSHED" "$@";;
    itest) d="${2:?usage: --detach itest <local-dir> <avd>}"; avd="${3:?usage: --detach itest <local-dir> <avd>}"; shift 3
           proto_gate test - "$avd" "$@" || exit $?
           push "$d" "${LSK_PROJECT:-}"; detach_job "$d" test "$PUSHED" "$avd" "$@";;
    run)   d="${2:?usage: --detach run <local-dir> <job words...>}"; shift 2; detach_job "$d" "$@";;
    *)     detach_job "" "$@";;
  esac
  exit
fi
case "${1:-} ${2:-}" in
  "brief --fetch")   # for brief (its parent, in the words above, prints): state's answer, kept for statusline too
    f="$(mktemp)" || exit 1; state_fetch 4 > "$f" || true; keep_answer state "$f"; cat "$f"; rm -f "$f"; exit 0;;
  "statusline --refresh")   # started by statusline when what it reads is due: state's answer and queue's, kept; state's
                            # not kept is a failed try (the EXIT trap above stamps it): statusline says lsk ? then
    f="$(mktemp)" || exit 1; state_fetch 10 > "$f" || true; keep_answer state "$f"; SL_OK=$KEPT
    if ann_has queue; then
      bounded 10 ssh "${SSH_OPTS[@]}" ${MUX_OPTS[@]+"${MUX_OPTS[@]}"} -T "$REMOTE" queue > "$f" 2>/dev/null || true
      keep_answer queue "$f"
    fi
    rm -f "$f"; exit 0;;
esac
case "${1:-}" in
  --where) echo "$ALIAS is at $ADDR (host key verified)";;
  push)  shift; push "$@";;
  pull)  shift; pull "$@";;
  build) # build <local-dir> <gradle tasks/flags...>   = push + gradle + pull results
         shift; d="${1:?usage: build <local-dir> <gradle tasks/flags...>}"; shift
         proto_gate gradle - "$@" || exit $?        # before the push: a word the SERVER does not know sends nothing
         push "$d" "${LSK_PROJECT:-}"; run_and_pull "$d" gradle "$PUSHED" "$@";;
  itest) # itest <local-dir> <avd> [gradle tasks/flags...]  = push + test on avd + pull results
         shift; d="${1:?usage: itest <local-dir> <avd> [tasks/flags...]}"; avd="${2:?usage: itest <local-dir> <avd>}"; shift 2
         proto_gate test - "$avd" "$@" || exit $?
         push "$d" "${LSK_PROJECT:-}"; run_and_pull "$d" test "$PUSHED" "$avd" "$@";;
  release) # release <local-dir> [project] [gradle words...] = build without the key on the SERVER + sign here
         shift; release_cmd "$@";;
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
         proto_gate push || exit $?                 # an upload: rsync passes no gate
         rsync -az -e "$SSH_CMD" "$@" "$REMOTE:_in/"
         for f in "$@"; do job device "$avd" install "_in/$(basename "$f")" ${q[@]+"${q[@]}"}; done;;
  update) shift; update_all "$@";;
  version) shift; version_cmd "$@";;
  wait)  shift; wait_cmd "$@";;
  watch) shift; watch_cmd "$@";;
  results) shift 2; results_sync "$@";;    # results sync (M-13); results alone is answered above, with no SSH
  shot)  # shot <avd> <local-dir>   = screenshot + pull
         shift; avd="${1:?usage: shot <avd> <local-dir>}"; d="${2:?usage: shot <avd> <local-dir>}"
         run_and_pull "$d" device "$avd" screenshot;;
  *)     job "$@";;
esac
exit
}
