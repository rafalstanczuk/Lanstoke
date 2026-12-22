---
name: lsk-server
description: Use before changing, reviewing, testing or deploying the Lanstoke job server in server/ (lsk-job, lsk-boxd, lsk-server.py, lsk-ssh-gate, lsk-server.sh, install.sh) or the installers in lib/lsk_setup.py — "add a device action", "the server refused my argument", "collect more outputs", "why did nothing come back", "deploy the server". Server side; the client side is client/ (lsk-client.sh, skills/lsk-android-remote).
---

# The Lanstoke job server (server/) and its installers

Lanstoke was called lna. Only the installers' `migrate_*` steps know the old names (they move a machine once,
and a step that cannot finish ends the run); nothing else reads one, and nothing may fall back to one. The
update job refuses a commit that removes a gate `authorized_keys` runs (`gates_removed`).

A peer's request travels: `lsk-client.sh` → SSH forced command `lsk-ssh-gate` → `lsk-server.py`
(127.0.0.1:8765, token, logs) → `lsk-job` (argv only, never a shell). Gradle runs inside the
peer's bubblewrap box (`lsk-boxd`); emulators and adb run outside it, driven only by `lsk-job`'s
fixed actions. With `LSK_NETWORK=own` (the default) each box and each AVD has a network namespace of
its own: `lsk-netd` (outside) is its only way out, to public IPv4 addresses; an AVD runs `lsk-emud` in
its namespace with an adb server of its own, and every adb call goes through `emu.adb_argv`, never
`settings.ADB` with `-s` alone. The AVD's run folder is lsk-netd's (`--listen`, `--seal`), read-only in its view:
connect to its sockets only through `emu.own_connect(d, key)` (the recorded device and inode, no link), never a path;
an adb client of lsk-job on them only through `emu.adb_argv` (`-L localfilesystem:/proc/self/fd/N`, the checked
descriptor, passed by `jobio.run`/`jobio.fds_named`, which takes it from argv[1:3] alone, `-L` and its spec: never
from a CLIENT's word); a run folder only through `emu.new_run_dir` (a new name per
start). Nothing in an AVD's view holds a capability: what its namespace needs (an address, a sysctl) is done from
outside by `lsk-netd --setup-ns`/`--ns-setup-in` (a stop or exception during it ends the blocked sandbox;
`lsk-emud` takes port 53 before anything else and starts nothing in a namespace not set up), and a probe in that view runs through `reach.view_run` so it sees
the same; never `--cap-add` in `reach.avd_view`. lsk-job writes into a box's folder only with `box.box_write` (the box
can plant links there). `server/README.md` has the setup and the job table.

## Where a new capability goes

- **Where lsk-job's code is.** `server/lsk-job` only loads the package `server/lsk_job/` and calls
  `dispatch.run()`. One module per part: `settings` (lsk.local.conf, paths, `elog`, `env_base`, `announcement()`),
  `jobio` (`Refuse`, `say`, `job_start`/`job_end`, records, stamps and signals, reading a workspace following no link),
  `watch` (the progress measures and a job's watcher), `changes` (a job's change lines for `follow`, from its
  watcher's snapshots), `store` (the index of job records), `locks`, `jdk`, `box`
  (the box, its view, `AdbBridge`), `reach` (the views of an AVD's chain, `audit`, `secret_in`), `gradle`, `sdk`,
  `host` (memory), `emu` (AVD start and stop, its run folder and own adb server), `avds` (avd create, wipe,
  uninstall), `devices` (device actions, `DEVICE_HELP`, `check_action`: every action's words), `setups` (a CLIENT's
  saved AVD setups: each line checked by `check_action`, run through `quick_action`), `overview` (status), `jobs`
  (job records, `state`, the reaper), `tickets` (the line, `queue`), `reserve` (AVD windows), `update` (the job
  `update`) and `dispatch` (`HELP`, `main()`: the one
  allowlist). A module calls another as `<module>.<name>` and never with `from x import name`, so a
  test's patch reaches every caller. A module's name is never used as a variable (a parameter `avd`
  would hide a module `avd`, which is why it is `avds`). Each module imports `settings` first.
- **Top-level verbs** are an allowlist in two places: `lsk-server.py` (`JOBS`) and `main()` in
  `lsk_job/dispatch.py`. A new top-level verb needs both; a new action under `device`, `avd`, `gradle`
  or `box` needs only its module.
- **Every word** passes `WORD` in `lsk-ssh-gate` and `lsk-server.py` (`[A-Za-z0-9._:=,/@+*#$%-]`).
  `lsk-job` then narrows each action's words with its own regex. `device … shell` and `instrument`
  words reach the guest's `sh` joined by spaces, so `SHELL_WORD` refuses `$ * ? ;` quotes, blanks,
  a leading `#`, and `localfilesystem:` or `/proc/self/fd` anywhere (lsk-job's own adb `-L`). Keep that, whatever a caller asks. The gate's `WORD` lets `/` and `..` through, so a
  name a path is built from is checked where the path is built: an AVD's (`jobio.avd_word`: `settings.WORD`, in
  `state_file`, `note_stop`, `root_mark`, `new_run_dir`, `run_dirs`, `ram_record`, `record_pidns`, the emulator's log) and a
  lock's (`locks.LOCK_NAME`), whoever calls; `emu.avd_dir` refuses a `/` only (every AVD the emulator lists is a
  file name, and its loops must take any of them); a reader (`measured_ram`, `last_stop`, `created_by`) finds nothing
  for one, and loops over `emus/` take `emu.lsk_avd_names()`. A job checks its AVD (`check_avd`) before anything
  else reads it.
- **Guest-only.** `device` actions run inside the emulator, which starts `-read-only` and cold
  (`-no-snapshot-load`), so the AVD's disk images and snapshots never change but by `avd wipe` and `avd uninstall` (its launch files in the
  AVD folder are rewritten by the emulator at every boot, Lanstoke's or not). `-wipe-data` really wipes the
  AVD's data even together with `-read-only` (seen 2026-12-11 on a CLIENT): only `avd wipe` passes it.
  The changes for good (`emu_start(change=...)`, `CHANGES`): `avd wipe` and `avd uninstall` (the only
  boot without `-read-only`), each only for an AVD its own setting lists, never under a running
  emulator (`avd_emulator_pid`); the boot is marked `change` so no device job or `test` reuses it, and
  `stop_changed` stops it whatever ends the job.
- **New AVDs** come only from `avd create` (G-6): the SDK's own `android sdk install` and `avdmanager`,
  into the AVD folder, never over an existing name or an AVD with the same image, device and settings
  (reuse); on unless `LSK_AVD_CREATE=off`, within `LSK_AVD_CREATE_MAX` and `LSK_AVD_MIN_FREE_GB`; never
  pass a license-accepting flag or answer (how the SDK tool treats a system image's license: not checked). `PEER == "local"` is the SERVER's own user (install.sh setup
  makes written-down orders that way); no CLIENT may be named `local` (the gate and installers refuse it). Nothing a peer sends may run on the host: no host paths from a peer (only
  `jobio.ws_rel()` inside the peer's workspace, read with `jobio.read_under`/`copy_under` following no link, `DEV_PATH`
  on the device), never `shell=True`.
- **A job that produces output** calls `job_start()`, writes with `jobio.out_write(rel, data)` or
  `jobio.out_copy(src, rel)` (never a path under `OUT`: the box can plant links in `_out`, S-4), and ends with
  `job_end(verdict, summary)`. That gives the `RESULT <id> pass|fail|aborted …` line the client
  parses, plus `job.log`. Return non-zero on a failure (`main` returns `device()`'s value).
- **Query or command.** A request that only reads is a query: list it in `is_query` in both
  `lsk-server.py` and `lsk-client.sh`, the same way. Queries stream from `lsk-job`'s pipe; a CLIENT
  may send one again. Every other request is a command: its stdout is its own event file
  (`~/lsk/events/<stream-id>.log`), never a pipe or a socket, so nothing a CLIENT does can block it.
  Its answer is resumable (`events <id> from=<byte>`), and a CLIENT never sends it twice
  (`server/tests/pipe-test.sh`, `client/tests/client-test.sh`). No write may block for good: the
  server's socket has `LSK_WRITE_TIMEOUT`, and the gate writes at most 4 KB after each `select`
  (`LSK_GATE_STALL_S`), since a writable pipe or socket can still block on a larger write. The gate's ping
  (`server_down`) reads the whole answer before it closes, at most `PING_BYTES` within `PING_S` in all. A CLIENT
  gone before its answer (a broken pipe, a reset) is one WARN line in server.log, never a crash (`_reply`, `handle_error`). `_reply` sends a whole answer in one write.
  A resumable answer's stdout carries the event file's bytes only (the CLIENT counts them for `from=`): the
  gate's DOWN and HUNG lines for `events` and a begun framed answer go to stderr, under the one lock every stdout
  write takes, and `lsk-client.sh` drops such lines from its count (`gate_lines_out`; older gates wrote DOWN there).
- **Update together:** `HELP`, `DEVICE_HELP`, the README job table and the CLIENT skill,
  `client/skills/lsk-android-remote/`: `SKILL.md` (loaded each session) and, for what a session needs only in a given
  case, `reference.md` (build here and test there, release) and `results.md` (the result lines of a given case),
  which `SKILL.md` names by file and section. CLIENTs learn the server from that skill. The smoke test
  fails while the skill lacks a job, job word, device action, shell command, logcat buffer, Gradle word,
  avd create setting, GPU mode, sdk install package or lsk-client.sh command the code takes, or `SKILL.md` does not
  name a file or section beside it (`server/tests/skill-coverage.py` reads them from the code). A new line lsk-job,
  lsk-server or the gate can say gets
  its row in `client/answer-lines.tsv` (keep or drop in a brief answer; `client/tests/answer-lines.py` fails on a line
  it does not decide), within `client/tests/answer-caps.tsv`'s caps (each file of the skill among them: `SKILL.md`
  does not grow); a new key of `lsk.local.conf` its row in `SETTINGS.md` (the smoke test greps every key the code reads).
- **The protocol number (Step 2d):** a job, word, action, line a CLIENT reads or exit code that changes moves
  `PROTOCOL`'s number (CONTRIBUTING.md, "The protocol number"); the smoke test fails while it does not
  (`server/tests/protocol-surface.py`). Once the number went up, `python3 -I server/tests/protocol-surface.py .
  --write` records the new surface and its hash. Under a number not yet on main, and for a change only to how the
  test reads the code, the number stays: put the hash the failure names into `PROTOCOL` by hand, then `--write`, and
  say why in the commit message. A new SERVER feature gets a name in `SERVER_FEATURES` and in
  lsk-client.sh's `needed()`. `ping`'s answer and `help`'s last line end with `settings.announcement()`: append
  only, a released CLIENT reads their start. The gate takes a leading `v=<n>` off; lsk-job never sees it.

## Processes, records, what a peer sees (Step 2b)

- **Stop only what Lanstoke started (S-5).** A record that names a process keeps `jobio.proc_stamp(pid)` (pid, boot
  id, start ticks); a child lsk-job starts gets one right after `Popen`. Every signal goes through
  `jobio.signal_recorded(rec, sig, group=...)` (a pidfd, the ticks read again); liveness is `jobio.rec_alive(rec)`.
  Never `os.kill`/`os.killpg` by a bare pid, a name, a command line or a pattern. A record without ticks (older) or
  from another boot is never signalled.
- **Records are written whole (S-9):** `jobio.write_record` (tmp + rename), read with `jobio.read_record` (a broken
  one is moved to `<name>.broken` and logged once as `RECORD`).
- **Local use (S-6):** a process is Lanstoke's (never local use, never an emulator outside Lanstoke, whatever its
  name) only in a PID namespace Lanstoke recorded, or one made inside it (`jobio.lanstoke_pidns`: the namespaces
  themselves, by device and inode, walked with `NS_GET_PARENT`, never the parent processes). `box_launch` and an AVD
  of its own network call `jobio.record_pidns` (`~/lsk/pidns/`); any other namespace (Flatpak) is local use. A box
  never runs unrecorded or beside an earlier one that stopped answering (`box.end_unanswering_box`); where bwrap has
  `--disable-userns` the box gets it (`box.userns_off`).
- **Another CLIENT's work (S-8)** is shown only through `jobio.shown_peer` / `jobio.sees` (counts, `another CLIENT`);
  `local` and `_system` see all. `queue` (M-9, `tickets.who`) shows another CLIENT's jobs as `another CLIENT` with
  their times; its name only with `LSK_QUEUE_NAMES=on` (the SERVER user's choice, default off), never its project,
  words, job id or label.
- **The line (M-9, `tickets.py`):** a waiting Gradle job (`locks.GradleSlot`) or `avd start … queue=<min>`
  (`emu.emu_start`) writes `~/lsk/queue/<kind>/<monotonic ns>-<job-id>.json` under the flock `line-<kind>`; only the
  oldest live ticket takes a free slot. Tickets are read with no link followed and dropped when their process is gone
  (S-5 stamp); one no look can read stays live only while the error passes (`tickets.TRANSIENT`) or under its grace,
  then goes to `<name>.broken`, logged once: never a ticket that holds the line for good. `queue=no` and a reserved
  test build stand in no line. `tickets.POLL_S` is a test wrapper's to shorten,
  never a setting.
- **AVD windows (M-10, `reserve.py`):** `~/lsk/queue/reservations/r<n>.json`, written whole under the flock
  `line-reserve` (taken inside `emus`, never the other way). Whether a window lives is worked out by each reader from
  the clock and the AVDs that run (`reserve.live(now, up)`, `reserve.up_now`, `reserve.clock` a test's to move), never
  by the reaper, which only removes ended files (one that ended unused after `reserve.COOL_S`, while its label waits).
  `reserve.PER_CLIENT` windows a CLIENT. Another CLIENT's window is `reserved HH:MM-HH:MM` (and `emus=<n>`) alone
  (`reserve.forms`, `jobio.sees`); each answer fits its bytes by construction (`fit_forms`, `FIELD_MAX`, `STATE_MAX`,
  `LIST_BYTES`). What it binds is
  `LSK_RESERVE`; in `slot` mode `emu.start_once` counts `reserve.kept` beside running and held slots (a window keeps
  nothing from a start that stood in line before it opened), and the owner's start inside it waits only behind those
  (`reserve.ahead`, `reserve.place`). Job records keep `env=<NAME>=…` (`jobio.record_words`).
- **Outputs have a size (S-7):** `say`/`tee`/`out` go through `jobio.Capped` (`LSK_LOG_MAX_MB`); a position in the job
  log is `jobio.log_pos()`, read back with `jobio.job_log(pos)`, never a file size. The box's output, and an AVD's chain's in a
  network of its own, go through `server/lsk-logcap` (a pipe read outside the box or view), lsk-netd caps its own log (`--log-max`).
- **adb from a box (S-10):** `box.AdbBridge` reads each adb request and passes only `box.adb_verdict`'s list (no
  forward, no reverse, no server command); widening it is the user's decision, like a job word. lsk-emud's
  `127.0.0.1:5037` relay passes only the emulator's `host:version` and `host:emulator:<port+1>`.
- **Reach barrier (S-10, `lsk_job/reach.py`):** an AVD of its own network runs in `reach.avd_view(...)` (empty root,
  read-only but its own folders, `--clearenv`), a box in `box.box_view(...)`; both go through `reach.audit(view, what)`
  in the exact argv they then run (sockets, writable host mounts, host files by device and inode, the named secrets
  wherever they lie, netns, environment): any finding refuses the start. A path a setting or a file names goes into
  the view's `sources` (`reach.secret_in` refuses, by device and inode, one that is or holds the home folder or
  `~/.android`, or is, lies in or holds `~/.config`, `~/.ssh`, `~/.gnupg`, Lanstoke's home, the last four by mount too:
  mountinfo's device and root, for a mount of a folder or file inside one; `jdk.mount_refusal` is the same rule). A path the chain needs is added to the view as an op, read-only
  unless it must be written; never widen the view to get a start through an audit refusal: that is the user's
  decision. A new process Lanstoke starts outside a box gets an explicit environment (`settings.env_base` or a
  view's), never `os.environ`; only `update`'s ping of the new lsk-job and its restart keep lsk-server's own
  (the restarted server needs its `LSK_HOME`, `LSK_CONF`, `ANDROID_HOME`); both run Lanstoke's scripts only.
- **A job's watcher (W-1)** starts in `job_start` and ends in `job_end` (its phases go into the record). What a job
  runs is a phase: `with watch.phase(name, procs=..., folders=...)` or `watch.set_phase(...)` (`queue`, `report`:
  never quiet); `sdk_tool(..., phase=)` and `stream_job(..., phase=)` do it for their child. Its lines are said
  from its own thread, so `say` and `tee` hold `jobio.SAY_LOCK`; a new line said from a thread goes through
  `jobio.say`, never `out`. Progress is never rchar/wchar; what cannot be read is unknown, never quiet. It warns,
  it never stops: a stop stays inside the call that owns the child (`sdk_tool`, a timeout), `aborted stalled:`.
  Its error never changes a verdict (`safe_sample`, `begin`, `finish` log it). Each counter is keyed by (pid, start
  ticks) and counted once: CPU without `cutime`/`cstime`, a reaped child's writes off its parent's growth.
- **`follow` (M-3 step 2)** is served by `lsk-server.py` (`_follow_jobs`), never by lsk-job: `FOLLOWING <what>`
  first, then `jobs/<id>.changes` (whole lines, from a byte) to the job's own RESULT line, the last it writes there
  (`changes.on_end`, in `jobio.job_end` after `job.log` is copied to `_out`); a RESULT from the record only when the
  job wrote none and its lsk-job is gone (or `FOLLOW_END_GRACE_S` after its end); an empty line each
  `FOLLOW_KEEPALIVE_S` of quiet. Each pass reads the record before the lines, and nothing of a job whose record went
  or is another peer's. A follow's last word `fid=<id>` (the CLIENT's reader makes it, the same in each resume): one
  with the `fid=` of a follower of the same takes its place, and only such one; else past `FOLLOW_MAX`, a refusal. The
  job alone writes the change lines: `changes.on_progress` from each `Watch.write` snapshot, one O_APPEND write a
  line, at most `changes.LINES_MAX` (18) a job, each kind within `changes.BUDGET` while room is left (the first 3
  failed tests, the first stall, late and the first `phase=test` always, their room kept from the job's start); `jobio.job_end` ends a
  job once (its first verdict stands: a cancel during it waits, one after it exits with its verdict);
  `changes.on_output` counts Gradle's `> Task :` lines (the record's `tasks`, the next run's tenths). A new kind of change line: a field
  of the progress snapshot (M-5's `tests`, M-6's AVD `stage`, M-9's `queue`: `pos=`) read in `changes.news`, its line starting `job <id>
  <word>=` (`client/answer-lines.tsv` keeps them by that prefix) and a budget of its own. `lsk-client.sh watch` and
  `wait` print the lines as they are; they read past FOLLOWING and empty lines; `wait` stops at ` stalled quiet=`.
- **`state` (M-4, `jobs.state_view`)** reads the job records, the progress files (running jobs, read now), `emus/`,
  the box's record and the index (ETAs); never writes. Its lines start with fixed text (`job `, `avd `, `box: `,
  `cursor: `); `lsk-client.sh wait` parses `job <id> running, quiet, ` and the cursor: change them in both places.
  `lsk-server.sh state`/`top` and lsk-server's stop (M-16, `jobs.server_view`: every CLIENT's, within 40 lines and 5,000
  bytes) run it as `local` with `LSK_SERVER_VIEW=1` (`settings.SERVER_VIEW`): lsk-server.py and the gate pop that
  variable, lsk-job refuses it for any other peer. Never a word or header that reaches it from a CLIENT.
- **The live status pages (M-18, M-19, `lib/lsk-view.py` and `lib/lsk-view.html`)** are a process of their own,
  never lsk-server: `server/lsk-server.sh view` starts the SERVER's (nice 19, the idle I/O class; what runs from
  `lsk-job state` as `local` with `LSK_SERVER_VIEW=1`, the load and memory from `/proc`, errors.log, the job
  records, read only), `lsk-client.sh view` the CLIENT's (its own work, from the status line's cache). Each listens
  on 127.0.0.1 only, behind a random token and a Host check (403), with a CSP of the page's own hashes and no
  network load; it reads only (no job, AVD or adb call), writes only its 0600 state file, asks nothing while no page
  is connected, and ends `LSK_VIEW_IDLE_MIN` after the last page went. An installer never starts one. A layout
  change: `lib/tests/view-qa.mjs` (CONTRIBUTING.md).
- **The index (`store`) is a read model**, never the truth: only the reaper's pass writes it (`store.sync`, flock
  `index`); a query reads it with `store.open_ro`; a job never opens it. Any doubt about it (damage, another
  version, another `store.py`) means building it again from `jobs/*.json`; a lock or an unwritable file
  (`OperationalError`) is no damage: that pass is skipped. SQL text fixed, values as `?`, every per-CLIENT query by
  the caller's peer (`settings.PEER`; for this host's user, the job's owner). A new column or table: change `SCHEMA` (the md5 of `store.py` rebuilds it).

## Java in the box

- `java_home()` is the only Java lsk-job runs: `LSK_JAVA_HOME` from `lsk.local.conf` (the installer
  saves it from the saved value, `JAVA_HOME`, `/usr/bin/java` or the oldest 17+ under `/usr/lib/jvm`),
  else `/usr/bin/java`'s. Never a bare `java`, never the server's environment.
- A JDK outside `/usr` and `/opt` is `--ro-bind`ed AFTER `--tmpfs /home` (else hidden), and only if
  `mount_refusal()` passes: never the home folder, what holds it, `~/.ssh`, `~/.gnupg` or the Lanstoke home.
  `jdks()` lists it, so it reaches `installations.paths` and counts as present.

## SDK packages

- **Installed means complete:** `sdk_pkg_state()` counts a package only with its `package.xml` (or
  `source.properties` in older ones). A folder holding only `.installer` is an install that broke off
  (seen on a real SERVER, where `status` once listed such folders as installed and builds failed).
  Never test a package by its folder alone.
- **The box's SDK is read-only;** a build that lacks a platform or build-tools package fails with
  Gradle's "Failed to install the following SDK components". `do_gradle` then installs it with
  `sdk_install()` (outside the box, under the `sdk` lock) and builds once more, when
  `LSK_SDK_AUTO_INSTALL=on` (default). An NDK or CMake is only named. Nothing a CLIENT sends gets sudo.

## What comes back, and the trap behind it

- `collect()` copies fresh files (mtime ≥ job start) from `outputs/apk|bundle|aar|
  androidTest-results|connected_android_test_additional_output|mapping|native-debug-symbols`, `reports` and
  `test-results` (only the packages get an `artifact:` line). A release is built without its key: the CLIENT signs it.
  It looks in every `**/build` of the project AND in the box's `/tmp` (`build_dirs()`).
- **The trap:** a project on an encrypted home (eCryptfs, a common Ubuntu setup)
  may move its build dir into `java.io.tmpdir`, because eCryptfs caps file names at ~143 bytes.
  The box's `/tmp` is therefore a host dir, `/tmp/lsk-box-<peer>` (0700, checked not to be a
  symlink, `LSK_BOX_TMP_ROOT` moves it). Under bwrap's own `--tmpfs /tmp` that output was invisible
  to `collect()` and used RAM. It comes back as `_out/<id>/_tmp/…`. `clean <project>` clears it
  only while the box is stopped.
- A failed Gradle job prints `build_errors()` and saves `errors.txt`. `test` and `instrument`
  clear logcat first and save `logcat.txt` and `crash.txt` (`device_logs_start/save`).
- `avd start` runs `ensure_emu_memory()`: below the AVD's `avds.avd_run_mb()` it stops the peer's idle box,
  never one that is building (`building_peers()`). That figure (L-33) is `avds.avd_ram()` + `LSK_EMU_OVERHEAD_MB`, at
  least `LSK_EMU_MIN_MB`: the largest of `hw.ramSize`, the emulator's least for the screen (`RAISE_MB`, from the
  `hw.lcd.*` keys) and the RAM its log named at the last boot (`keep_measured_ram`, `emus/ram/<avd>.json`, valid while
  `RAM_KEYS` in `config.ini` are unchanged; removed by a boot whose log names no raise, `avd create`, `avd delete`). `avd list`, refusals and `can start now` (`overview.emu_need_mb`: the
  cheapest stopped AVD) all read it; never count an AVD's memory another way.
- After a boot (never a change boot) `emu.settle()` waits up to `LSK_EMU_SETTLE_S` for `unsettled()` to say nothing
  (1-min load below the CPUs + `SETTLE_LOAD_SLACK`, as it trails the boot; `dumpsys window`'s focus is what `cmd package resolve-activity` names for HOME, any
  focus when none is named; an ANR focus goes through `close_anr`, the lock screen's (`KEYGUARD_FOCUS`, no `/` in
  it: `NotificationShade`, `StatusBar`) through `wm dismiss-keyguard`), polling every `SETTLE_EVERY_S`; its clause ends
  the booted line (no new answer line). The fake adb's launcher focus, `adb.nolauncher`, `adb.nohome` and `adb.keyguard` test it.

## Gradle slots, local use and memory

- A Gradle job takes `proj@<peer>@<project>` (never two jobs in one project), then one of
  `LSK_MAX_GRADLE` slots (`GradleSlot`: lock files `gradle`, `gradle-2`, …; `_take`: taking is the check, each slot's
  own flock with no look first, `why_not()` before each round and again with the slot taken (`mine=`: a build that
  started meanwhile counts), rounds for about `TAKE_S` with short jittered pauses: never refused while one is free); a slot beside a running
  build needs `LSK_GRADLE_MIN_MB` available, and one beside a running AVD (not `own_avd`, a test's own) CPU room:
  `overview.cpu_room()` (L-29: each running AVD and build takes `LSK_CPUS_PER_AVD`; a build more, or an AVD more and a
  build beside it, must fit in the CPUs and under the 1-min load, so AVDs never take the CPUs every build needs; a
  first AVD is never held back; `avd start` refuses at once on it, a build queues). `start_once` checks it under the
  `emus` lock with the start's `kind` (`emu_start(kind="test")`: "an AVD and its build"), and a test's start then
  reserves its build (`locks.reserve_build`, a record per job's pid in `locks/reserved/`, counted by
  `overview.builds_counted()` for every other job) until its `GradleSlot` is held, or the job ends
  (`locks.unreserve`); its own build is not checked for CPUs again (`has_reservation`: the load its boot raised would
  hold it back). `can_start_now` simulates the same rule (`cpu_fit`) and says `cpus`. `queue=no` (L-22; `dispatch.GRADLE_WORDS`/`TEST_WORDS`, stripped before
  `gradle_args`) passes `no_queue` to the project, `adb@`, `emus` and `box@` locks, `GradleSlot` and `wait_local` (not
  to the `sdk` lock of an install in the middle of a job), which then refuse
  `busy (queue=no): …` where they would print QUEUED (after `NO_QUEUE_TRIES` looks over about a second, `locks.recheck`:
  a `lock_held` look holds a free lock for a moment against a take; it is shared, `LOCK_SH`, so looks never see each
  other as a holder; every `Lock` is taken by `locks.take()`, which tries a lock found taken again for about `TAKE_S`
  before it waits or refuses); `gradle.queue_check()` refuses the same before the ACK and
  before a test's AVD boots. A queue=no test then holds `proj@` from before `emu_start` (`do_gradle(proj_lock=)`,
  `queue_check(own_proj=)`), its boot reserves its slot (`reserve_build(slot=True)`, `booked_slots()`: held for every
  other `GradleSlot` and `can_start_now`), and a refusal after a boot it made (`emu.BOOTED_HERE`, set once the boot completed) stops that AVD
  (`dispatch.stop_booted`: a job record first if none, the stop's why names the job). Whether a peer is building is `building_peers()` (held
  slot locks, never a bare `.owner` file); the memory guard and the reaper read it. `box@<peer>`
  serialises box starts. `status` shows host-wide locks and only the caller's own `proj@`/`box@`.
- Local use: `hold who gradle` names only its first match and sees Lanstoke's own wrappers too. When that
  match is `gradle chain pid N in <dir under ~/lsk/ws>`, `local_gradle_chain()` runs `pgrep` itself;
  a wrapper elsewhere, or one whose cwd cannot be read, is local use. Keep that: it is what keeps the
  owner first with more than one slot.
- Available memory (`mem_avail_mb`) is `MemAvailable` plus the ZFS ARC above `c_min`. A build without
  `--max-workers` gets `job_workers()`: CPUs minus the 1-min load, 1..`LSK_GRADLE_WORKERS`.

## Errors are logged

- Every refusal, failed job and crash lands in `~/lsk/logs/errors.log` (`elog()` in lsk-job,
  lsk-server.py and lsk-ssh-gate; lsk-job's `sys.excepthook` catches a crash even while it starts, and
  `__main__` logs any non-zero exit with the job's last 40 lines). A new refusal path in the gate goes
  through `refuse()`; a new top-level failure in lsk-job raises `Refuse` or returns non-zero, never
  prints and exits on its own. `server/lsk-server.sh errors` reads it; installers keep `install.log`.

## Test, then deploy

- `bash server/tests/smoke-fake-sdk.sh` drives `lsk-job` against a fake adb and emulator in a
  temp `LSK_HOME`. It needs no server, SSH or emulator, and prints PASS/FAIL per check. Add a check
  for every new action, including its refusal. Where the machine wraps heavy jobs (a resource limit), run it
  through that wrapper. Its seams: flag files next to
  the fake adb (`adb.fail`, `adb.state`, `adb.nopkg`, `adb.badpath`) and the fake emulator
  (`emulator.stay`); a fake `pgrep` in the fake SDK reads `pgrep.pids` (lsk-job's PATH starts there);
  the in-process part sets `JDK_ROOTS`/`BOX_RO`, `ARCSTATS`, `AUTH_WAIT_S` and `CONF`. A check of the CPU rules
  runs through `JH` (`RUNNER=JH check …`): the smoke's own wrapper around `lsk-job` fakes the CPUs, the load and the
  available memory (`CPUS`, `LOAD`, `MEM`), so it never depends on the machine it runs on; nothing `lsk-job` reads
  can fake them. One run keeps `LSK_CPUS_PER_AVD`, `LSK_EMU_OVERHEAD_MB` and `LSK_EMU_SETTLE_S` at their defaults.
- `server/tests/local-stack.sh up` runs the whole stack on this machine: the real client, gate, lsk-server (on a
  UNIX socket, `LSK_SOCKET`, no TCP port) and lsk-job, with an `ssh` stand-in for sshd; `@a|@b <client words>` runs
  as CLIENT a or b; `--ref <commit>` for a before and after; `selftest` checks it. It reads nothing outside its folder
  and refuses `update`, a local path outside the CLIENT's folder, and any build but its fixtures (unboxed, uncapped
  there). Say "tested in the local stack": it proves neither sshd nor the box. `compat-check` (stub stack) runs an
  upgrade and a rollback over the other code's records and CLIENTs and SERVER on different code (`--from`, `--to`
  any ref, a step branch's tip too). `real-check` is the real mode: the real box and lsk-netd, this machine's SDK
  read-only, throwaway AVDs in the env's own AVD folder, the reference app; only inside a capped scope (kind emu for
  the AVD groups), never while another session holds an AVD, a device or a build: `real-check --dry-run` first.
  Say "tested in the local stack's real mode" for what passes there; sshd, the SERVER's hardware and installer, its
  home's filesystem and local use first are still the SERVER's to show.
- The smoke test proves argument handling and bookkeeping, not real adb. Say "tested against a
  fake SDK" until a CLIENT has run the action against a real AVD on the SERVER (this clone's
  gitignored `BACKLOG.md` and `.claude/knowledge.md`, if it has them, say which have).
- Pushing is the user's. Deploying: **SERVER:** `server/install.sh update` (pull, set up, restart when
  the code changed), or, where the SERVER's user set `LSK_REMOTE_UPDATE=on`, **CLIENT:**
  `lsk-client.sh update` (the job `update`: fetch + `merge --ff-only` of what is pushed, the pushed code
  parsed first, lsk-server restarted only when its own files changed, back to the commit before if the new
  one does not start; never the installer). `pipe-test.sh` section 10 tests it on a throwaway clone with a
  local origin: never run `update` against this repository. A running box keeps its old mounts and its old `lsk-boxd` until
  it restarts (`lsk-client.sh box stop`); `update` does not stop boxes. `lsk-client.sh help` ends with `lsk-server commit <hash>`, the commit
  the SERVER runs (`-dirty` = files changed there).
- The installers (`lib/lsk_setup.py`, behind `server/install.sh` and `client/install.sh`) are
  tested by `bash lib/tests/install-test.sh` (fake HOME, stub sudo, systemctl and ssh; answers are
  typed into a pseudo-terminal by `lib/tests/ptyrun.py`, the way a person answers, never read from
  stdin or the environment). Claude runs only their `check` mode for real; `install`, `update` and `clean` change
  `~/.ssh`, sshd and packages, so the user runs those at a terminal. Every line they print starts
  with SERVER or CLIENT; a CLIENT key is accepted only by a typed `y` at the SERVER, never by a flag.
- Python runs with `-I`, which leaves the script's folder off `sys.path`: lsk-job loads `lsk_job/` by its
  path, and sets `sys.dont_write_bytecode`. Never leave `__pycache__` in `server/` or `client/` (a `py_compile`
  check writes one): a test runs every Python it starts on Lanstoke's files with `-I -B` (client-test's child that
  loads lsk-sign.py too), and a script that loads another as a module (protocol-surface.py loads skill-coverage.py)
  sets `sys.dont_write_bytecode` first. Check the syntax with
  `python3 -I -c "import ast, glob; [ast.parse(open(f).read()) for f in ['server/lsk-job', *glob.glob('server/lsk_job/*.py')]]"`.
  The smoke test patches names through `m`, which routes each one to the module that defines it.
