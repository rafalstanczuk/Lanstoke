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
`settings.ADB` with `-s` alone. lsk-job writes into a box's folder only with `box.box_write` (the box
can plant links there). `server/README.md` has the setup and the job table.

## Where a new capability goes

- **Where lsk-job's code is.** `server/lsk-job` only loads the package `server/lsk_job/` and calls
  `dispatch.run()`. One module per part: `settings` (lsk.local.conf, paths, `elog`), `jobio` (`Refuse`,
  `say`, `job_start`/`job_end`), `locks`, `jdk`, `box`, `gradle`, `sdk`, `host` (memory), `emu` (AVD
  start and stop), `avds` (avd create, wipe, uninstall), `devices` (device actions, `DEVICE_HELP`),
  `overview` (status), `jobs` (job records, the reaper) and `dispatch` (`HELP`, `main()`: the one
  allowlist). A module calls another as `<module>.<name>` and never with `from x import name`, so a
  test's patch reaches every caller. A module's name is never used as a variable (a parameter `avd`
  would hide a module `avd`, which is why it is `avds`). Each module imports `settings` first.
- **Top-level verbs** are an allowlist in two places: `lsk-server.py` (`JOBS`) and `main()` in
  `lsk_job/dispatch.py`. A new top-level verb needs both; a new action under `device`, `avd`, `gradle`
  or `box` needs only its module.
- **Every word** passes `WORD` in `lsk-ssh-gate` and `lsk-server.py` (`[A-Za-z0-9._:=,/@+*#$%-]`).
  `lsk-job` then narrows each action's words with its own regex. `device … shell` and `instrument`
  words reach the guest's `sh` joined by spaces, so `SHELL_WORD` refuses `$ * ? ;` quotes, blanks and
  a leading `#`. Keep that, whatever a caller asks.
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
  `ws_file()` inside the peer's workspace, `DEV_PATH` on the device), never `shell=True`.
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
  (`LSK_GATE_STALL_S`), since a writable pipe or socket can still block on a larger write.
- **Update together:** `HELP`, `DEVICE_HELP`, the README job table and
  `client/skills/lsk-android-remote/SKILL.md`. CLIENTs learn the server from that skill. The smoke test
  fails while the skill lacks a job, job word, device action, shell command, logcat buffer, Gradle word,
  avd create setting, GPU mode, sdk install package or lsk-client.sh command the code takes
  (`server/tests/skill-coverage.py` reads them from the code).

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
  androidTest-results|connected_android_test_additional_output`, `reports` and `test-results`.
  It looks in every `**/build` of the project AND in the box's `/tmp` (`build_dirs()`).
- **The trap:** a project on an encrypted home (eCryptfs, a common Ubuntu setup)
  may move its build dir into `java.io.tmpdir`, because eCryptfs caps file names at ~143 bytes.
  The box's `/tmp` is therefore a host dir, `/tmp/lsk-box-<peer>` (0700, checked not to be a
  symlink, `LSK_BOX_TMP_ROOT` moves it). Under bwrap's own `--tmpfs /tmp` that output was invisible
  to `collect()` and used RAM. It comes back as `_out/<id>/_tmp/…`. `clean <project>` clears it
  only while the box is stopped.
- A failed Gradle job prints `build_errors()` and saves `errors.txt`. `test` and `instrument`
  clear logcat first and save `logcat.txt` and `crash.txt` (`device_logs_start/save`).
- `avd start` runs `ensure_emu_memory()`: below `LSK_EMU_MIN_MB` it stops the peer's idle box,
  never one that is building (`building_peers()`).

## Gradle slots, local use and memory

- A Gradle job takes `proj@<peer>@<project>` (never two jobs in one project), then one of
  `LSK_MAX_GRADLE` slots (`GradleSlot`: lock files `gradle`, `gradle-2`, …); a slot beside a running
  build needs `LSK_GRADLE_MIN_MB` available. Whether a peer is building is `building_peers()` (held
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
  the in-process part sets `JDK_ROOTS`/`BOX_RO`, `ARCSTATS`, `AUTH_WAIT_S` and `CONF`.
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
  path, and sets `sys.dont_write_bytecode`. Never leave `__pycache__` in `server/` (a `py_compile`
  check writes one). Check the syntax with
  `python3 -I -c "import ast, glob; [ast.parse(open(f).read()) for f in ['server/lsk-job', *glob.glob('server/lsk_job/*.py')]]"`.
  The smoke test patches names through `m`, which routes each one to the module that defines it.
