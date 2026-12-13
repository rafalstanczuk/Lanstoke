# Knowledge note: Android jobs from CLIENT machines to one SERVER over the LAN

Researched 2026-11-26/27. "Read" = a page was read in full; "searched" = only a
search snippet; "unverified" = from memory or a third party. Machines are named by
role: the SERVER (runs server/), the first CLIENT (the machine this repo was written
on), later CLIENTs.

## Decision

LAN-only SSH jobs, not Claude's cross-session messaging. Claude Code's docs say
cross-machine messages need Remote Control and travel "through Anthropic's
servers"; only same-machine messages use a local socket. The user wants the
link on the local network, so messaging is not used for this. (Read:
https://code.claude.com/docs/en/cross-session-messaging.md)

## lan/ (removed 2026-12-10)

A first, generic design: any machine could offer jobs its owner wrote down
(`~/.lanjobs/jobs/<name>.conf`) through a forced-command gate (`lan-job-gate`),
with declared parameters, `flock` locks, a `hold who` busy check, a kill switch
and an audit log. Tested on the first CLIENT only (43 checks); it never ran between
two machines and was never installed on the SERVER. Removed once server/ covered its
use (builds, AVDs, tests, results pulled back); its `hold who` check moved into
lna-job. The last commit that has it is 3284117. Keep it in mind only if a second
machine should ever offer jobs.

## Read, single third-party blog

- OpenSSH `authorized_keys` forced command with `from=`, `no-pty`,
  `no-port-forwarding`; request in `$SSH_ORIGINAL_COMMAND`; the post says nothing
  about injection, timeouts or sandboxing.
  https://oneuptime.com/blog/post/2026-03-02-how-to-restrict-user-ssh-access-to-specific-commands-on-ubuntu/markdown

## Read, Claude Code docs

- A personal skill folder may be a symlink: under "Choose where skills load", "a
  `<skill-name>` entry in the enterprise, personal, or project location can be a symlink
  to a directory elsewhere on disk. Claude Code reads `SKILL.md` from the target".
  https://code.claude.com/docs/en/skills.md (read 2026-12-10; client/install.sh links the
  skill into the clone because of it)

## Unverified, check on the machines

- `restrict` and `from="<CIDR>"` option behaviour in `authorized_keys`: from
  memory of the OpenSSH manual (`man 8 sshd` confirms). The installer and
  `lna-server.sh add-key` write both; the first CLIENT's key has worked from the
  SERVER's /24 since 2026-12-08.

## Searched only, not used

- Community Claude cross-machine relays (Claude Bridge, Claude Relay and
  similar): third-party code, some bind to all interfaces.
- MCP security best practices (read: spec 2025-11-25 security page): relevant
  only if an MCP server were added; it says local servers should use stdio,
  IPC or an auth token. Not used.
- Tailscale ACLs, A2A protocol: not needed on a trusted LAN with SSH keys.

## Open decisions for the user

1. A firewall rule on the SERVER: not decided. (`server/install.sh` reports ufw's state;
   password login is off since 2026-12-10, below.)
2. Built 2026-12-12, asked for by the user (BACKLOG U-1): a CLIENT may bring the SERVER's lna code up
   to what is pushed (the job `update`: fetch + `merge --ff-only`, never the installer), only where the
   SERVER's user set `LNA_REMOTE_UPDATE=on`; the CLIENT skill does it once a session through its hook.
   Whether to turn it on: the user's. Not built, only offered: starting the server at boot.
3. `sdk install`: the SERVER's `android` tool reinstalled the emulator package during an install
   (once seen, 2026-12-10, below). Whether to refuse `sdk install` while an emulator runs there
   (lna's or the owner's): not decided.
4. AVDs copied from a CLIENT that stay "device unauthorized" (BACKLOG.md L-4; the cause is known since
   2026-12-11, below): with the SERVER's OS reinstalled (2026-12-11) the README says: make them there.
   Decided 2026-12-11 by the user: a CLIENT may wipe an AVD's data with `avd wipe`, or remove an app
   from it for good with `avd uninstall`, only an AVD the SERVER's user lists for that job
   (`LNA_WIPE_AVDS`, `LNA_UNINSTALL_AVDS`; BACKLOG.md G-5). The Claude session picks the session
   uninstall or the permanent one from the task. lna changes an AVD's data in no other way.
5. `LNA_MAX_GRADLE` above 1 on the SERVER (G-4): the code allows it; `server/install.sh` proposes 2 only
   from 8 CPUs and 24 GB. Whether to turn it on: the user's.
6. Decided 2026-12-11 by the user: the installers make the keys and do the SSH setup (`~/.ssh`, sshd,
   host keys); the user copies the public key files between the clones by hand (`keys/servers/<server>.pub`
   SERVER -> CLIENT, `keys/peers/<client>.pub` CLIENT -> SERVER). `add-peer` with a pasted line stays as
   the other way.
7. Decided 2026-12-11 by the user: a CLIENT session may order a custom AVD (`avd create`, BACKLOG.md G-6),
   reusing an existing one first; the SERVER reports memory and disk. The user, the same day: on by
   default (CLIENTs create themselves); `LNA_AVD_CREATE=off` on the SERVER makes orders wait for
   `server/install.sh setup`.
8. Decided 2026-12-12 by the user: a build that fails because the SERVER's SDK lacks a platform or
   build-tools package gets it installed there (the SDK's `android` tool, outside the box, under the SDK
   lock) and runs once more; on by default, `LNA_SDK_AUTO_INSTALL=off` turns it off. An NDK or CMake is
   only named. Nothing a CLIENT sends gets sudo: system packages (JDKs) stay with `server/install.sh`
   after a typed `y`.

## What has run for real (dated)
- 2026-12-12, CLIENT to the real SERVER over SSH, a neutral test project (built outside the repository):
  the first builds failed with "Failed to install the following SDK components: platforms;android-36"
  (then -35) and "The SDK directory is not writable". Cause, read from inside the box by a Gradle task
  of that project: the SERVER's `platforms/android-35` and `-36` held only `.installer` (installs that
  broke off before lna ran), while `status` listed them as installed (it listed every folder) and
  `sdk install` would have passed on such a folder too. Only `platforms/android-37.0` was complete;
  against it both APKs (plugin 9.3.3, Gradle 9.7.1, each downloaded by the box) were built and came
  back as artifacts. Plugin 8.10.1 also warned that the SDK's newest `package.xml` uses SDK XML version
  4 (it reads up to 3). Since then `status` and `sdk install` count a package only with its
  `package.xml` (or `source.properties`), and builds install a missing platform or build-tools package
  (decision 8): tested against the fake SDK first, then ran on the SERVER (next entry). Unfiltered
  `sdk list` prints only its last 6000 characters, cut mid-line.
- 2026-12-12, CLIENT to the real SERVER over SSH, after deploying 70506ee (the same neutral test project,
  plugin 9.3.3, Gradle 9.7.1, compileSdk 36):
  - The first build failed on the half-installed `platforms/android-36`. lna moved that folder aside to
    `~/lna/sdk-half/`, downloaded and installed the platform, built again, and both APKs passed in 48 s.
    `platforms/android-35` and `build-tools/38.0.0-rc1` are still unfinished on the SERVER (`status`
    names them).
  - Unit tests with `env=NAME=value`: 3 run, 0 failed; the value reached the test (in the pulled
    XML). `jobs`, `log`, `pull` worked; `cancel` aborted a build after 5 s (exit 130).
  - `avd create` (google_apis x86_64 API 35, from an installed image) took 7 s; `avd start` booted it
    cold and headless in 143 s.
  - `device` passed: install, launch, screenshot, ui-dump, tap (the UI dump showed the label change),
    swipe, text, key, shell getprop (35), logcat, logcat-clear, logcat-size, stop-app, clear.
  - `test <project> <avd>`: 2 instrumented tests, 0 failed, 110 s.
  - Not run yet: device instrument, uninstall and reboot; avd log, wipe and delete. The CLIENT lost the
    SERVER for a few minutes then (BACKLOG P-2).
  - Two app projects, pushed as clean copies from git:
    - The first stopped at once on its `gradle.properties` `org.gradle.java.home`, a CLIENT path
      (BACKLOG P-3). With that line off, it needed an NDK the SERVER lacks; the build named it, as
      designed.
    - The second build was cancelled when the work paused.
- 2026-12-12, CLIENT to the real SERVER over SSH, after deploying b35f8ba (`lna-job` in modules, commands
  through event files):
  - The capability test's rest, on the AVD made by `avd create`: `device install` (app and test APK
    from the workspace), `instrument` (2 run, 0 failed), `uninstall`, `reboot` (82 s; a session's app
    was still there after it: `-read-only` keeps changes until the AVD stops), `avd log`, `avd stop`,
    `avd uninstall` (refused: the app was installed only in a `-read-only` session, so the stored data
    never had it), `avd wipe` (105 s: data reset, snapshots removed, one boot, stopped), `avd delete`,
    `clean`. `status` showed the SERVER's AVDs as before and "made by CLIENTs 0/4".
  - `events <id> from=0` and `from=7` replayed a command's answer from its event file.
  - `sdk install` of an NDK (633 MB download, 330 s) and of a CMake (15 s) passed. A build that lacked
    a build-tools package got it installed and ran again (decision 8).
  - Two app projects built and unit-tested: one multi-module Kotlin project (first build 22 min;
    23 + 809 unit tests, 0 failed), one with native code (1471 unit tests, 0 failed, 21 skipped; it
    first named the CMake it lacked, then built in 46 s once that was installed). In both, a bare
    `testDebugUnitTest` skipped the app module, which has flavors: its task is `test<Flavor>DebugUnitTest`.
- 2026-12-12, after 8202a52, tested here only (fake SDK, stubs, `pipe-test.sh`), not yet on the SERVER:
  `remove` (BACKLOG R-1), `update` and `lna-client.sh update` with the skill's hook (U-1; the restart and
  the roll back of a new lna-server that does not start ran against a throwaway clone with a local
  origin), `sdk list` headings (P-4), the JDK pin (P-3), the second boot with `-skip-adb-auth` (L-4),
  the build cap for a silent build and job logs that end with their RESULT line (P-5).
- 2026-12-12, CLIENT to the real SERVER, after its user ran `server/install.sh update` once (40c9180):
  `lna-client.sh update` three times (40c9180..12199ac and 13f1005..ff9e6e8 without a restart, 12199ac..13f1005
  with one, since `lna-server.sh` changed: the next request answered, and `status` later named lna-server's
  start at that moment), a no-op update, the refusal while `LNA_REMOTE_UPDATE` was off (not written to
  errors.log). `LNA_REMOTE_UPDATE=ON` was first read as off: settings are now read in any case. The SERVER's
  user watched `lna-server.sh logs` and saw nothing about the update: updates now write `UPDATE` lines into
  server.log (ff9e6e8). They ran for real with the update ff9e6e8..42dcd19, which restarted lna-server
  (`lna-server.sh` changed): the SERVER's user's viewer, open before it, showed in order `UPDATE by <client>:
  ff9e6e8..42dcd19 …; lna-server restarts in 2 s`, the stop, the new lna-server listening, `UPDATE lna-server
  restarted on 42dcd19 (running pid …)`; `status` moved to `lna-server: running since 14:45:23`. A hook run with
  nothing to take wrote no UPDATE line, as meant.
  The CLIENT commands of C-1 (`--help`, `skill`, `check`, `hook`, `update --check`) ran against the real SERVER. Also for real: `remove` of a project (32 MB) and of a job's results, its refusals; `sdk list`
  and `sdk list ndk` (headings, unfinished installs marked, the cut note); a project pinning
  `org.gradle.java.home` to a CLIENT path built on the SERVER's JDK of that version (P-3).
- 2026-12-12, on a CLIENT in a Claude Code session, the real SERVER still at b35f8ba: the CLIENT skill's
  frontmatter hook (PreToolUse, matcher Bash, `once: true`) ran before the first Bash command after the
  skill was loaded: the clone's `.git/FETCH_HEAD` moved, and its note came back to the session as
  `additionalContext` (the clone ahead of origin, so not moved; that SERVER refused `update` as unknown).
- 2026-12-12, CLIENT to the real SERVER over SSH, while the SERVER's lna-server was stopped (the gate
  answered DOWN, so this measures the transport only): about 700 ms a call without a shared
  connection, 220-280 ms with one (step 3 of BACKLOG A-1). The background master did not hold the
  answer's pipe open. Everything else of BACKLOG P-1, P-2 and A-1 steps 1-4 was tested only against
  the test server on 127.0.0.1, the fake SDK and stubs; not yet on the SERVER.

- 2026-12-12, on a CLIENT (not the SERVER), real bubblewrap box from lna-job, a stand-in gradlew:
  `LNA_JAVA_HOME` at a real JDK in the home folder (JBR 17.0.8.1 under `~/.jdks`). In the box,
  `JAVA_HOME` and `java` were that JDK, `/home` showed only it and the repo, a write into it failed, and
  `status` said "mounted read-only". That CLIENT's `/usr/bin/java` is a Java 8 JRE while `JAVA_HOME`
  was 17: the old installer asked for OpenJDK 17 there, and the box ran Gradle's launcher on Java 8.

- 2026-12-12, on a CLIENT (not the SERVER), S-1 and S-3 (`LNA_NETWORK=own`): `server/tests/real-sdk.sh` with
  the real SDK (emulator 37.1.11, an API 34 google_apis AVD), bubblewrap, `lna-netd`, `lna-emud` and a real
  Gradle 8.11.1 project, 36 checks, all passed. The AVD booted in its own namespace (69-73 s), screenshot,
  logcat-size and clear-outputs went through its own adb server, this host's adb server did not list it,
  `avd stop` (the console's `kill` from inside) left no process and no folder, its images unchanged. In the
  box, a cold Gradle home downloaded Gradle and JUnit through the filter (`OK CONNECT services.gradle.org:443`
  in its log); `adb devices` run by Gradle listed no device in a `gradle` job and exactly the test's AVD in
  a `test` job (the bridge). Before that, three one-off runs of the AVD recipe and of `lna-netd`/`lna-emud`
  alone (BACKLOG S-3). These runs used `LNA_HOLD=off` (the AVD held by this session).
- 2026-12-12, CLIENT to the real SERVER over SSH, after `lna-client.sh update` 7ec77aa..66dda36 (no restart;
  emulator 37.3.10, the holders check on, `status`: "network: own …, possible here: box yes, AVD yes"), the
  neutral capability test project: `itest` on an API 35 google_apis AVD booted in its own namespace (77 s), the
  box in its own network, AGP 9.3.3 `connectedDebugAndroidTest` through the bridge: 2 tests, 0 failed. On the
  same running AVD: `device shell getprop`, `finger 1` (`OK`, through lna-emud's control socket), `logcat`,
  `shot`, `install` of the app and test APKs, `instrument` (2 tests, 0 failed); `status` showed
  `network=own` for the AVD and "a network of its own" for the box. A Gradle task in the box ran
  `adb devices`: in a `gradle` job no adb server answered; in a `test` job it listed exactly that AVD. From
  the box, the SERVER's own `127.0.0.1:8765` (lna-server) was refused and `10.0.2.2` unreachable. `avd stop`,
  `box stop`: nothing left. Later the same day (f137667), on the same AVD: `install … queryable` of the
  Orchestrator 1.6.1 and test services 1.6.0, `orchestrate` (2 tests, 0 failed), `reboot` (booted again, then
  `getprop sys.boot_completed` 1 through its own adb server, still `network=own`), `avd stop`. Not run for real
  in a network of its own: `avd wipe`, `avd uninstall` (the SERVER lists no AVD for them).
- 2026-12-12 (f137667), SERVER, own network: after its user copied the missing skins into its SDK, every AVD
  L-13 had refused got past the skin. Two booted and passed `shell`, `finger`, `shot`, `install`, `instrument`
  (2 tests) and `logcat`: an API 34 google_apis one and an API 36 Google Play one never booted before. Three
  Google Play AVDs whose data had been booted before stayed `device unauthorized` (L-4), like two more there;
  every google_apis AVD and every never-booted Play AVD started (the SERVER's adb key is new since its reinstall).
- The same run: another AVD (made in Android Studio) did not start: the emulator exited with `unknown skin
  name 'pixel_2_xl'` (its skin folder is gone). A hand-made AVD with a missing skin path did the same on a
  CLIENT outside any namespace: the AVD's own setting, not its network (BACKLOG L-13). After the update to
  f137667 (no restart) its `avd start` was refused with the cause: `unknown skin name`, the skin path its
  config.ini names (the SDK's `skins/<name>`, missing there), and that only the SERVER's user can fix it.
- The same day: `lib/tests/install-test.sh` deleted this machine's real `/tmp/lna-box-*` folders (its last
  `clean --apply` ran after the test's config was gone, so `LNA_BOX_TMP_ROOT` fell back to `/tmp`). A box
  running then lost its workspace: removing a folder that is a mount point in another mount namespace
  detaches that mount there. Fixed in the test, which now checks it never names `/tmp/lna-box-`.

- 2026-12-11, on a CLIENT, real lna-job `gradle` jobs in the box with a fresh box home, no SSH: can the
  box get a JDK it lacks? A project toolchain (JDK 23) with the Foojay resolver plugin: downloaded
  (Adoptium, 42 s) into that box's `.gradle/jdks`. Without a resolver: fails ("toolchain download
  repositories have not been configured"). A daemon JVM criterion (22) with `toolchainUrl.*` lines in
  `gradle-daemon-jvm.properties` (written by `updateDaemonJvm`, Gradle 8.14.3): downloaded (35 s);
  without them: "No defined toolchain download url". Foojay answered "error code: 1010" while the box's
  Gradle ran on JDK 8 (that CLIENT's /usr/bin/java) and worked when the daemon ran on JDK 17; curl from
  the host got 200 either way (cause not established). Each CLIENT's box keeps its own copy (~200 MB
  per JDK). Not run on the SERVER.

2026-12-08: first CLIENT -> SERVER PONG over SSH (lna-server).
`--where` and `status` also answered. `avd start` on a real AVD booted headless in 67 s, then
`device` tap/key/ui-dump and `shot` worked; the first screenshot showed a "System UI isn't
responding" dialog, gone after Wait; the SERVER's load was 7.0 on 4 CPUs with 2.4 GB memory free
while it ran. `lna-client.sh avds` from the setup guide got `REFUSE malformed request`: the job is
`avd`.

2026-12-08 evening: a real build: first CLIENT -> SERVER `build . :<core module>:test` on a real app
project passed (13m34s cold, Java 21 installed on the SERVER by the user), but only job.log came
back. The SERVER's home is eCryptfs, so the project's build moved its output into the box's /tmp,
a bwrap tmpfs that collect() never saw. Added then: the box's /tmp as host dir
/tmp/lna-box-<client>, collected as _out/<id>/_tmp/; build errors (errors.txt); logcat + crash
buffer around test/instrument; logcat filters, logcat-clear and `avd log`; `device … instrument |
shell <listed cmd> | finger | reboot | pull`; `--console=plain` ignored and `--max-workers=N`
accepted; a memory guard that stops the CLIENT's idle box before an emulator starts; client
`install` and `run`. Tested against a fake SDK first; some have run for real since (below).

2026-12-08/09: `device … instrument` on a real AVD: 323 runs, results pulled back (271 OK, 51 with
failing tests, 1 unclear). Not yet: the `test` job (Gradle's `connectedDebugAndroidTest` on the
SERVER).

2026-12-10: the folder is a private git repository; the SERVER's copy is a clone the user
updates. From the first CLIENT, `lna-client.sh help | tail -1` printed the commit the SERVER runs
and `ping` answered PONG. The SERVER still offered password SSH login, `(publickey,password)`;
later that day the user turned it off with a drop-in in /etc/ssh/sshd_config.d/ (`sshd -T` says no,
a probe from the CLIENT gets `Permission denied (publickey)`) and the lna key still got PONG.
The first CLIENT runs lna-client.sh and the lna-android-remote skill as symlinks into its clone.

2026-12-10, local-use check: added to lna-job (`hold who` before a new AVD and inside the gradle
lock). Tested against a fake holders tool (each call site checked by removing it) and against the
real `hold` on the first CLIENT (a holder taken by a Claude session was reported, with the session
variables stripped). There, Gradle 9.7.1's idle daemon has no `org.gradle.appname`, and
`hold who gradle` stayed empty while it ran. The holders tool was then installed on the SERVER
(sent through the CLIENT's workspace `_in/`; jq, procps and psmisc were already there), and
`status` says local use is `checked with` it. First real refusal: with a stand-in process
`qemu-system-x86_64 -avd <name>` on the SERVER, the CLIENT's `avd start <name>` got
`REFUSE busy: <server>/avd:<name> in local use: emulator qemu pid … (no Claude session,
project ?)` and the AVD stayed stopped. Not yet seen for real: the Gradle wait.
Found then: lna-client.sh exited 0 on that REFUSE. lna-server.py streams with HTTP 200 before the
job ends and lna-ssh-gate returns 0 on 200, so lna-job's exit code never reaches the CLIENT.
Fixed on the CLIENT side (83b5582): its exit code now follows the RESULT and REFUSE lines;
tested against a fake ssh only.

2026-12-10, installers (7fa5593): `server/install.sh` and `client/install.sh`, tested in a fake home
with stub sudo, systemctl and ssh (lib/tests/install-test.sh). Run for real: only
`client/install.sh check` on the first CLIENT (every step ok, the SERVER answered PONG, nothing
written). Not yet run on the SERVER in any mode.
Found before any real interactive run: the first version opened /dev/tty with "r+", which a
terminal refuses (not seekable), so every question would have been skipped as "no terminal". Its
tests had answered through an environment variable and never touched a terminal. Now the
questions open /dev/tty twice (write, read), and the tests type their answers into a
pseudo-terminal (lib/tests/ptyrun.py); one check runs with no terminal and a y on stdin, which
must not count. Old settings files (~/lna/lna.conf) are no longer read or migrated: the user
chose a clean, fresh install on the SERVER instead.

2026-12-10, fresh install on the SERVER, commit 2798172 (run by the user at the SERVER's terminal;
reported by the SERVER's Claude session). `server/install.sh clean --apply` (typed yes) stopped the
server and the sandboxes, removed the only authorized_keys line (the first CLIENT's gate line;
the file was left empty, a backup with that 1 line was written) and deleted ~/lna (2.5 GB). The
hand-installed holders tool was removed by hand (clean keeps it: no lna marker). After that no lna
process, ~/lna, /tmp/lna-box-*, lna.local.conf or holders tool was left; the sshd drop-in stayed.
`server/install.sh` then found the SDK and AVD folders (13 AVDs), installed the holders tool and
started the server; the first CLIENT was answered N by mistake in run 1, accepted with y in run 2
(fingerprint as expected, from the LAN /24 only). `server/install.sh check`: nothing failed.
lna.local.conf holds ANDROID_HOME and ANDROID_AVD_HOME only. Then from the first CLIENT (its setup
from before the installers, not reinstalled): `lna-client.sh help | tail -1` printed
`lna-server commit 2798172`; `status` answered (Java 21, 13 AVDs, local use checked with the
holders tool). Found in that run and fixed afterwards: `lna-server.sh status` recreated ~/lna/logs
on a cleaned host; `clean --apply` printed nothing during the minutes-long delete of ~/lna; the
authorized_keys backup kept the original's old date (shutil.copy2), so it looked missing in ls; after
an N the warning said "no CLIENT is onboarded yet: run client/install.sh …" instead of "not
accepted; run server/install.sh again". Not yet: the CLIENT's own fresh install, and a job beyond
help and status against the fresh SERVER.

2026-12-10, fresh install on the first CLIENT, against the SERVER at 7e35f23 (deployed with
`server/install.sh update`; `help | tail -1` named it). Run by the user at the CLIENT's terminal:
`client/install.sh clean` listed 5 steps (the two links, the pinned host key, ~/.cache/lna,
lna.local.conf; the key pair kept), `clean --apply` with yes did them. `client/install.sh` then
asked only the CLIENT's name and the skill folder (Enter for both). It took the SERVER's name and
account from keys/servers/<server>.pub, found the key pair already in keys/peers (no commit),
pinned the host key after the network showed the same one, relinked lna-client.sh and the skill,
and ended with PONG, "same commit (7e35f23)" and local use checked. `client/install.sh check` by
Claude afterwards: nothing failed, nothing written; `avd list` answered. Still not run against the
fresh SERVER: a push and a build, an emulator.

2026-12-10, first full capability run from the first CLIENT against the fresh SERVER (7e35f23), on a
real multi-module Android app (Gradle 9.7.1, AGP 9.1, compileSdk 37; its .lnaignore kept signing
files out: 1682 files, 3.9 MB pushed). All for real, exit codes read directly (never after a pipe):
- `build`, two app and androidTest assemble tasks: cold 19m51s (Gradle download, fresh sandbox), both
  APKs collected from the box's /tmp (eCryptfs home) and pulled. Warm rerun: 17 s, exit 0, and no
  APK came back (nothing rebuilt; only files written by the job are collected).
- One unit-test class (`--tests`): 19 tests, exit 0, JUnit XML pulled. A missing task: exit 1, the
  Gradle error shown and saved as errors.txt. `cancel` of a running test job: `aborted exit=130`,
  CLIENT exit 1, lock released, but only ~90 s after the cancel (see below).
- No lock needed: `jobs`, `projects`, `log <id> [n]`, `status` (shows the lock holder), `sdk list`.
- `avd start` booted in 82 s, after stopping the warm box (available memory was under 3000 MB).
  `device` install/uninstall/launch/key/tap/swipe/text/logcat/stop-app/ui-dump/screenshot: exit 0.
  Installing over the app already in the copied AVD failed (another machine's debug key): uninstall
  first (the emulator is read-only, so the AVD itself is unchanged). `pull` of a folder and of single
  files: exit 0; the screenshot is a real 1080x2280 PNG.
- `device instrument` with `class=` (runner taken from `pm list instrumentation`): 1 test, exit 0, 13 s,
  logcat.txt and crash.txt saved; a missing class: exit 1. `itest` (connected...AndroidTest with a
  class argument; Gradle inside the box drives the emulator): 1 test, exit 0, 2m41s: the `test` job's
  first real run. `avd stop`, `box stop`: exit 0.
- Refused with exit 2: unknown job, shell text, `--init-script`, no such AVD, unknown job id (log,
  cancel), a system image for `sdk install`, `device shell rm`, `$` in a guest-shell word, an
  install path outside the workspace or absolute, `..` in a pull path.
Found, to fix: (1) a failed simple device action or `sdk install` exits 0 on the CLIENT: their
`RESULT device <action> fail` / `RESULT sdk install <pkg> fail` lines carry no job id, so the
client's RESULT_RE never matches; (2) `shot` exits 1 silently and pulls nothing: a screenshot job
prints no ACK line, and `ack="$(grep … | …)"` fails under pipefail + set -e in run_and_pull;
(3) `cancel` acts only when Gradle next writes output: lna-boxd notices the gone caller only on a
write; (4) bash reads lna-client.sh while it runs, so changing the file (a git pull) during a job
breaks that job's end (a syntax error, exit 2); (5) `projects` shows the folder's mtime from the
CLIENT (rsync -a keeps it), not the push time; (6) `box stop` answers before the box has exited
(`status` right after still says running). For the resource work: with no emulator and no box,
"used" stayed at 8.9 GB (3.5 GB before the builds); the SERVER's box /tmp is on ZFS, whose cache
counts as used and not in MemAvailable. Not run: `sdk install` of a real package, the wait for the
SERVER's own Gradle or emulator use, the HTTP transport, two CLIENTs at once.

2026-12-10, the six findings above fixed on the first CLIENT. Tested only against the fake SDK and
stubs, not yet on the SERVER: each new check was also run against the old code and failed there.
(1) The client's exit code also follows the id-less `RESULT device <action> pass|fail` and
`RESULT sdk install <pkg> pass|fail` lines (old SERVERs print them too), and lna-job exits 1 on
those failures and on failed screenshot/ui-dump/logcat/pull. (2) run_and_pull's greps no longer end
the script: `shot` exits 0 and pulls; a job refused before it has an id gives 2 through
`build`/`itest`/`run`. (3) lna-boxd watches the caller's socket while the command is quiet; on its
EOF it TERMs the process group, waits up to 10 s, KILLs, then sends the exit frame. lna-job's
box_run half-closes on a cancel or timeout and waits for that frame (up to 20 s), so the gradle
lock is never free while the command runs. Tested: lna-boxd driven directly, and a real bubblewrap
box on the first CLIENT with a fake gradlew that sleeps silently (cancel to RESULT in ~1 s, the
command gone before the lock). Not provable there: whether the Gradle daemon (its own process
outside the group) drops the build when its client dies; check on the SERVER. Not explained: the
same box test against the OLD code also freed the lock and printed RESULT 1 s after the cancel
(only the command outlived the lock), so the ~90 s the real run saw came from something else, and
these changes may not remove it. To measure on the next real cancel: in the SERVER's
~/lna/logs/server.log, the gap between `JOB start … cancel` and `JOB end … gradle` is how long
lna-job took after the signal; a build started on the CLIENT right after it that reports a busy
daemon means the daemon kept building. The time cap (LNA_GRADLE_MAX_MIN) takes the same stop path:
tested in the box with the cap at 0 (`aborted exit=124`, the command gone). (4) lna-client.sh
is one `{ … exit; }` block; tested by rewriting a copy in place during a slow fake job.
(5) lna-ssh-gate runs rrsync as a child for a project upload and, on exit 0, writes
~/lna/pushed/<peer>/<project>; `projects` shows that time, or "push time unknown" for projects
pushed before. Tested with real rsync and rrsync through the gate (a stub ssh, a stub /ping).
remove-peer keeps the stamps (it keeps the workspace too); `clean --keep-workspaces` drops them.
(6) box_stop waits for EOF on the exit connection (lna-boxd keeps it open until it exits, old
ones too), up to 25 s; lna-boxd's shutdown waits for the box's processes instead of fixed sleeps
and only kill(-1)s inside a box (pid 1 is bwrap). A running box keeps its old lna-boxd until it
stops: after the update, `box stop` once. Known and left: a job that reaches a box while it is
shutting down runs in the dying box and fails.

2026-12-10, the six fixes for real: the SERVER at 1eaaa15 (`help | tail -1`, the lna-job md5
matched the first CLIENT's clone), first CLIENT -> SERVER on the same real app project. Exit codes
read directly.
(5) `projects` before a push: "push time unknown"; after a push that sent no files: the push time.
(4) `lna-client.sh` rewritten in place 5 s into a build (a 300-byte line put on top): the build ended
normally, exit 0, results pulled; the file was restored afterwards.
(3) `cancel` of a `--rerun-tasks` build: RESULT `aborted exit=130` 2.1 s and 2.5 s after the cancel
(the earlier run: ~90 s, cause never found), lock free, CLIENT exit 1. A build started at once got
"1 busy Daemon could not be reused" and a second daemon: the Gradle daemon finishes the task it is
in (here :build-logic:compilePluginsBlocks) before it drops the build. A build started 30 s after a
cancel reused the warm daemon (no "Starting a Gradle Daemon", 25 s): the daemon does drop it.
(6) `box stop` answered in 1.3 s; `status` right after: stopped.
(1) On the AVD: `key` exit 0; `uninstall` of a missing package exit 1
(DELETE_FAILED_INTERNAL_ERROR); installing the SERVER-built app over the copy signed with another
machine's key exit 1 (INSTALL_FAILED_UPDATE_INCOMPATIBLE), the original finding.
(2) `shot`: exit 0, a 1080x2280 PNG pulled. The AVD booted in 68 s; `avd stop` exit 0.
`sdk install platforms/android-9999` (the first real `sdk install`): the `android` tool printed
"Package platforms/android-9999 not found." and exited 0, so lna-job said pass. It also downloaded
the emulator package (emulator-linux_x64-16970787.zip, 334 MB) and unzipped it (852 MB) into the
SERVER's SDK: the same build 37.3.10.0 (16970787) that an earlier boot's log names, so no version
change, and an AVD booted fine afterwards. No emulator ran at that moment. Whether the tool does this
on every install is unknown; no further real install was tried. Fixed then (tested against the fake
SDK only): `sdk install` passes only when the package's folder exists afterwards. The tool's names
for installed packages match the folders (`platforms/android-37.0`, `build-tools/36.1.0`; read with
`sdk list`); ndk/ and cmake/ not checked.

2026-12-11, NOT run for real: BACKLOG.md L-1..L-6 and G-1..G-4, commits 40c7f40..24d9e46 on the first
CLIENT's clone, not deployed. Tested against the fake SDK (`server/tests/smoke-fake-sdk.sh`), the
installer test and the CLIENT test only: `avd start`'s unauthorized check, `orchestrate`, `install …
queryable`, `clear-outputs`, `logcat-size`, `gpu=`, the JDK list, the capacity line, per-job workers and
the Gradle slots have never met a real adb, AVD or Gradle. Real on the first CLIENT only: a bubblewrap
box's process shows its workspace path as its working dir from outside the box (what tells lna's own
builds from local ones), and two fake builds of one CLIENT at once in a real box share one box and both
pass. The Orchestrator command follows developer.android.com/training/testing/junit-runner ("Enable from
command line", read 2026-12-11) with `-r` added: the page shows `-w` only. lna's verdict needs `-r`'s
status lines and `INSTRUMENTATION_CODE: -1`; if the Orchestrator prints otherwise, every `orchestrate` run
reads as fail. Whether `-e class` passes through it is not on that page either. Check both on the first
real run. Also untested for real: on ZFS the ARC now counts as available memory (the AVD memory guard is
looser), and per-job workers give a build right after `avd start` (load ~7 on 4 CPUs, 2026-12-08) 1
worker where it had 3.

2026-12-11, ran for real (reported by the first CLIENT's app session after `server/install.sh update`):
L-1. `status` lists the box's JDKs (17 and 21); a build whose daemon wants 17 got past the JVM criteria,
then needed NDK 28.2.13676358 (`sdk install ndk/…` passed), then passed. Nothing else from L-2..L-6 or
G-1..G-4 has run for real yet.

2026-12-11, NOT run for real: BACKLOG.md L-7..L-12 (bare `-P<name>`, `--rerun`, `LNA_PROJECT`, `env=`
words, the collected folders in the skill, `DOWN` and the server's stop log), tested against the fake SDK,
the installer test and the CLIENT test only. Untested for real: an `env=` value reaching a JVM test
worker through the warm Gradle daemon (the daemon is said to take the client's environment for each
build, and a Test task to inherit it; not checked here). Ran for real on the first CLIENT only (temp
LNA_HOME): `lna-server.sh start` (setsid: the server's session id is its pid), `restart` (binds again),
`stop` (waits for the exit; the log names who asked and `stopping on SIGTERM`); not yet on the SERVER. The
SERVER's lna-server stopped between 12:00:53 and 12:24:01 that day, cause not known (BACKLOG L-12 lists
what to look at on the SERVER).

2026-12-11, ran for real on the first CLIENT (local `lna-job` with a temp LNA_HOME, the real SDK, AVDs,
bubblewrap box and Gradle; no SSH, no SERVER; `server/tests/real-sdk.sh` and two one-off scripts; the AVD
runs used `LNA_HOLD=off` because this session held those AVDs itself, the Gradle runs the real check):
- `status`, `avd list`: JDK list (11, 17, 21), NDK and CMake, emulator 37.1.11, each AVD's image.
- Owner-first: a `gradle` job while another Claude session's real Gradle chain ran answered at once
  `REFUSE busy … in local use: gradle chain pid N in <dir> (Claude session …)`.
- An API 34 google_apis AVD: `avd start` (cold, 49-60 s), the gpu refusal, `logcat-size`, `clear-outputs`,
  `screenshot`, `install` and `install … queryable`, `instrument`, `orchestrate` (all tests, `class=`, a
  missing class fails), `avd stop`. The Orchestrator line with `-r` gives lna's usual verdicts.
- `-read-only` keeps the disk images, but the emulator rewrites `initrd`, its `.ini` and launch files, the
  modem simulator's state and `pstore` in the AVD folder at every boot. Without `-no-snapshot-load`, a
  read-only AVD tried its `default_boot` snapshot, failed ("Device 'cache' does not have the requested
  snapshot"; the SERVER's said "incompatible version"), cold-booted anyway and wrote the failure into the
  snapshot's `snapshot.pb`. Since then lna boots cold, and a run showed the images and snapshots unchanged.
- L-4's cause, on a temporary API 36 Google Play AVD with temp adb keys on their own adb ports: booted
  writable with key 1, then `-read-only` with key 2: `unauthorized` although the emulator sent key 2
  (`androidboot.qemu.adb.pubkey`). google_apis API 34 accepted any key, even none. `-read-only -wipe-data`
  WIPED the AVD's real data (userdata qcow2 1 GB -> 196 KB): only `avd wipe` (G-5) passes `-wipe-data`.
- Gradle in the box (Gradle 8.11.1 launched on JDK 8): the daemon on JDK 17 by daemon JVM criteria from
  the box's `gradle.properties`, a bare `-P` (present, empty), `env=` reaching the test JVM (alpha, then
  beta on the warm daemon; without `env=` and with `--rerun` the value was gone: the test failed as it
  must), the workers line, the test XML collected.
- S-1: `adb devices` run by a project's gradlew inside the box listed the running AVD.
- An API 36 Google Play AVD through lna with this machine's own key: `avd start` (cold, 61 s) and the
  real-sdk.sh AVD checks pass. The same AVD with a temp key (own HOME and adb port): `REFUSE … stayed
  'device unauthorized' for 2 min` at 162 s, the emulator stopped, no state left.
- G-4: two builds of two projects at once with `LNA_MAX_GRADLE=2` and the real holders tool: the second
  ran during the first, both passed, neither was taken for local use.
- `--rerun`: without it the test task was UP-TO-DATE (an env change is no input), with it the test ran.
- `status`'s `can start now:` (added later the same day): with the real holders tool and no local Gradle,
  18.4 GB available, LNA_MAX_GRADLE=2, LNA_MAX_EMUS=4: `gradle 2, emulators 4`. Both are counted from the
  same memory (2 builds x 4000 MB + 4 AVDs x 3000 MB would not fit): the CLIENT skill says to run `status`
  again after starting jobs of one kind.
- `lna-server.sh start` (setsid), `restart`, `stop` (waits; logs who asked and `stopping on SIGTERM`).
- `server/install.sh check`: the JDK and sizing lines (12 CPUs, 31 GB: workers 11, AVDs 4, Gradle jobs 2).
Not tested here: the SSH path, the gate and `lna-client.sh` against a real server (no sshd on the CLIENT),
ZFS, two real Gradle jobs at once (G-4), the `test` job (Gradle and an AVD at once is refused here by the
CLIENT's own resource rules).
