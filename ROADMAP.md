# Roadmap: the next version

Status: built on this branch but Step 4.4, and so is every item under "After the release check"; Step 5, the
release check, has begun (each step: "Where each step stands", below). The maintainer approved the steps, the job
words of D-2, D-3, D-7 and D-13's `root`, and D-10 (the reference project lives in this repository), and decided
D-1, D-11, D-12, D-15 and `LSK_RESERVE`'s default (the list at the end). Any other new job word, or a word a job
takes that it refused before, is still the maintainer's decision. The IDs in parentheses (L-28, M-2, ...) are the
maintainer's backlog items, as commit messages cite them.

## Where each step stands

Every step but 4.4 and 5, and every item under "After the release check", is built and merged on this branch, and
reviewed. All of it is tested against the fake SDK, stubs and the local stack (T-1, T-2:
`server/tests/local-stack.sh`, its stub and real modes, `selftest`, `real-check`, `compat-check`, `lint`); the live
status pages' layout also by `lib/tests/view-qa.mjs`.

What ran on a real SERVER: Step 0.3, and two smoke tests from a CLIENT, which passed. The second covered a build
with `watch`, the queue with an `avd start` waiting in it, `avd keep`, `reserve`, `watch mine` and `sdk list`.

What still needs a real SERVER: the rest of Step 5's runs; what the SERVER's page (M-19) costs while builds run, as
measured on the SERVER; the stall stop of an SDK install, which only the fake SDK tool has hit so far; and the
first real look at both live status pages (M-18, M-19).

| Step | Where it stands |
|---|---|
| 0.1, 0.2 | built: `client/tests/answer-caps.tsv`; `server/tests/reference-suite.sh` and `server/tests/reference-app/` |
| 0.3 | ran on a SERVER: the causes of L-28 and L-32 are written down (4.1, 4.3); L-27's was not reproduced later (4.4) |
| 1.1 to 1.8 | built (brief answers by default when stdout is not a terminal, D-8; exit 10 for still running, D-9) |
| 2.1 to 2.6 | built |
| 2b | built; as built, `LSK_NETWORK=shared` audits a box's files only and runs AVDs outside any view (`status`: `reach barrier: PARTLY`), not in the same view; an overlay for a `-read-only` AVD's folder and an adb key of Lanstoke's own are not built (SECURITY.md) |
| 2c | built; the watchers only report (`LSK_WATCH=warn`): no stop for quiet time yet |
| 2d | built; a mismatch refuses |
| 3.1 to 3.4 | built; D-5's default built (`LSK_CPUS_PER_AVD`, proposed by the installer), its word that keeps an AVD alone not; D-6 not built |
| 4.1 | built; D-4 as built: warn and go on (one errors.log line); in a network of its own the guest's mobile data off after each boot, Wi-Fi turned off and on once when it is not then the default network (`LSK_AVD_MOBILE_DATA`), the namespace's `fd00::1` on `lo` (the modem's) only with `LSK_AVD_MOBILE_DATA=on`: built; ran on a SERVER: five fresh boots on three images (API 30, 34, 37) each `network=ok` with the reference app's network test passing (the address had left an older image's proxy carrying only port 80) |
| 4.2 | `dismiss-dialogs` built, and a "not responding" dialog is closed after a boot and before each test; `avd start` applies no setting for it |
| 4.3, 4.5 | built |
| 4.4 | not reproduced: on a SERVER the SDK tool answered when run by hand and through `sdk list`; no cause left to fix, and 2.4's stall rule stays the guard |
| 5 | begun: three smoke tests passed on a real SERVER; the reference suite and the rest of its runs to come |
| After the release check | built: M-3 (its second step), M-5, M-6, M-8 to M-16, M-18, M-19 |

Still open for the maintainer: D-5's word, D-6.

## What matters most in a tool like this

Lanstoke lets Claude Code sessions on CLIENTs run Gradle builds and AVD tests on one SERVER. What makes such a tool
worth using, in this order:

1. **A result from the SERVER means what a local one means.** A pass is a pass, and a failure is the app's, not the
   SERVER's. Where the SERVER differs from a CLIENT (load, versions, network, GPU), the answer says so.
2. **Nothing private goes up, and no CLIENT reaches another's work.** The SERVER runs code that CLIENTs send.
3. **Capacity that does not lie.** The SERVER admits only what it can run without making tests time out, and a
   CLIENT that could build on its own machine gets "start now or refuse", not a 20-minute wait.
4. **Every wait ends, and says why.** No half hour of silence, no loop, no hang.
5. **Cheap for the session.** Every answer costs tokens: the verdict in one line, the rest on request.

Work that serves 1 and 2 comes before work that serves 5, however many tokens the latter would save.

## What real use showed

CLIENT sessions used the SERVER for two app projects. By role (the evidence stays in the maintainer's notes):

- **Instrumented suites on the SERVER's AVDs** (a SERVER with 4 CPUs) were run again on the CLIENT, class after
  class, for reasons that were none of them the app's:
  - the AVD had no network ("Active default network: none", L-28), so every test that waits 30 s for the app to
    start with a network timed out;
  - `UiAutomation.takeScreenshot()` returned null (L-32), so every class that captures the screen failed: the
    platform's 1 s wait for the capture ran out in a guest under CPU pressure (Step 0.3; not a GPU mode);
  - two AVDs and a build put the load at 18 to 23, and "not responding" dialogs covered the app under test (L-29,
    L-31, L-35). The admission check let that happen: it counts an AVD at its configured RAM, while the emulator
    raised a tablet's RAM at boot (L-33), and it does not count CPUs.

  Timing figures recorded there could not be compared with a CLIENT's (L-36), and the versions inside the AVD
  (emulator, WebView) differed from the CLIENT's (L-37); no answer said either, so every record made there had to
  be made again on the CLIENT. Every AVD start also needed the same dozen setup commands again, and a step forgotten
  after a reboot failed the next run late (L-34).
- **Builds from parallel agents**, each in its own git worktree, go to the SERVER when `status` says one can start
  there, else stay on the CLIENT. The project's own script works around two gaps: two agents read "can start now"
  in the same minute and the second waits in `QUEUED` (L-22); a worktree has no `.lskignore`, so the project's
  signing files would go up with a push (L-23).
- **Both:** an SDK install and an SDK list ran to their time cap without a line (L-27); `lsk-client.sh ... | head
  -1` resumed again and again after `head` closed the pipe (L-30); a build's whole output reaches the session (M-2),
  and a session that waits for a long job either blocks a tool call or polls (M-3).
- **Unit tests:** every class that runs on Robolectric failed on the SERVER, with the box's own network: a test JVM
  that Gradle forks gets none of the box's proxy settings, so Robolectric could not fetch its Android jars (L-38).

## What goes into this version

An open item goes in when the answer to "without it, is a result from the SERVER wrong, unusable or unsafe?" is
yes, or when it is small, on the CLIENT only, and saves every session tokens; Steps 0 to 5 hold those. The rest is
named under "After the release check" and follows Step 5.

## Done means

- A reference suite (Step 0) gives the same verdicts on the SERVER as on a CLIENT's own emulator, three runs out of
  three, with one AVD running and with as many as the SERVER admits beside a build.
- A push from a project, or from one of its worktrees, sends no signing material unless asked to.
- No request waits in silence: an AVD start, an SDK install and a job that waits for a slot each say what they wait
  for, and end with a reason.
- Every answer a session reads stays within its cap (M-1), measured before and after.
- Every job word this version adds or changes, and every one proven so far only against the fake SDK, has run
  against the real SERVER at least once; the pull request says, by role, what ran for real and what only against the
  fake SDK.

## Steps, in order

Each step names where its code runs, what proves it and the docs it touches. The fake-SDK smoke test proves words,
refusals and bookkeeping; only a run against the real SERVER proves AVD behaviour. Tests on the real SERVER wait for
a time when no CLIENT's jobs run there, and the SERVER's own use comes first (`hold who`).

### Step 0: measure and reproduce (nothing changes)

- **0.1 The "before" of every answer (M-1).** CLIENT: `client/tests/answer-caps.tsv`, one line per answer a session
  reads (most lines, most bytes), one check in `client-test.sh` per line, and the sizes not measured yet: a large
  build, about 200 instrumented tests, `status`, `jobs`, a failed build. It comes first, because Step 1 changes
  those answers.
- **0.2 A reference suite.** A small neutral Android project whose instrumented tests check what failed in real
  use: the guest has a validated network (DNS and HTTPS through the SERVER's filter); 50 screenshots in a row, none
  null; an activity that starts within a timed limit; no system dialog over it. It runs from a CLIENT against the
  SERVER as it is now, in three cases (one AVD idle, one AVD beside a build, two AVDs), and once on a CLIENT's own
  emulator.
- **0.3 The causes not known yet.** On the SERVER, from a CLIENT where the jobs allow it, else by the SERVER's user:
  - L-28: the guest's `dumpsys connectivity`, the emulator's log, IPv6 loopback in the AVD's network namespace;
    then, by the SERVER's user alone and with no CLIENT's jobs running, the same AVD with `LSK_NETWORK=shared`,
    which turns the AVD's network isolation off for that run;
  - L-32: screenshots idle and under load, with each GPU mode;
  - L-27: the SDK tool run by hand by the SERVER's user (`sdk list`), and whether the SERVER reaches the SDK
    repository.

  Each ends with the cause written down, or "not established" and what was tried. No fix is guessed.

### Step 1: the CLIENT only (any SERVER, no deploy)

- **1.1 Signing material stays on the CLIENT (L-23).** `push` leaves out, in any case, `*.jks`, `*.keystore` (not
  `debug.keystore`), `*.p12`, `*.pfx`, `*.bks`, `*.pem`, `*.key`, `keystore.properties`, `signing.properties`,
  `secrets.properties`, `.env` and `.env.*`, and says `not sent (signing material; LSK_PUSH_SIGNING=1 sends it): <paths>`;
  `LSK_PUSH_SIGNING=1` sends them. A lone `!` line in `.lskignore` is dropped and named. A worktree with no `.lskignore` uses its main working tree's, and the push line
  names the file it used.
- **1.7 Git-ignored files stay on the CLIENT too (L-23, found by a CLIENT's dry run).** In a git work tree push holds
  back every file git ignores (and removes a copy an earlier push left on the SERVER); `.lskinclude` names those a
  build needs (never signing material); `LSK_PUSH_IGNORED=1` sends them all; push names what it held back.
- **1.8 A release built on the SERVER, signed on the CLIENT (approved).** The SERVER brings back `outputs/mapping`
  and `outputs/native-debug-symbols` too; `lsk-client.sh sign <aab|apk>` signs and verifies on the CLIENT with
  `jarsigner` or `apksigner`, passwords only through the environment; `lsk-client.sh release <dir>` builds
  `bundleRelease` there and signs here. The upload key never leaves the CLIENT; the project sets its release
  signing config only when its signing file exists.
- **1.2 A closed output ends the client (L-30).** EPIPE or SIGPIPE on its own stdout: it stops at once, never
  resumes, and cancels nothing on the SERVER.
- **1.3 Brief answers (M-2).** `lsk-client.sh` prints the lines a session acts on (`ACK`, `QUEUED`, `REFUSE`,
  `DOWN`, `ERROR`, `RESULT`, `artifact:`, `tests:`, the first error lines and a pointer to the rest); the whole
  output stays in `_out/<job-id>/job.log`. `--full` and `--brief`, or `LSK_ANSWER`. Each later step adds the lines
  it makes to that list (the load line, the versions, the `tested builds` line, the `booted` line with its network
  and settle time), so a brief answer never hides what the run had; a check reads every line lsk-job says and fails
  on one the list neither keeps nor drops by name.
- **1.4 Send now, read the verdict later (M-3, its first step).** `--detach` returns after the `ACK` line;
  `wait <job-id>` prints one `RESULT` line at the job's end and pulls its results. It reads `log <job-id> 2` over
  the shared connection, so it works with the SERVER as it is.
- **1.5 Refusals that name their rule (L-24, L-25).** A word refused for its length names its length and the
  limit; the skill shows `device <avd> install <apk> replace` whole.
- **1.6 The skill (M-17).** One "waiting" section of at most 12 lines replaces the two rules it covers, and the
  skill as a whole does not grow (26,193 bytes today).
- Proof: `client-test.sh` and the caps of 0.1. Real: a CLIENT against the SERVER as it is. Docs: the skill,
  `SETTINGS.md` (`LSK_PUSH_SIGNING`, `LSK_ANSWER`), the README.

### Step 2: SERVER, the answer says what the run had

- **2.1 The host's load over the job (L-36).** Before `RESULT`, one line: the load's average and peak during the
  job, the CPUs, the most AVDs and builds that ran at once. The skill says that the SERVER gives functional
  verdicts, not timing figures.
- **2.2 The versions inside the AVD (L-37).** `webview=` and `gms=`, read once per boot, in `avd list` and in the
  first line of `instrument` and `orchestrate`.
- **2.3 Which shell the tests had (L-26, its second half).** The `tested builds` line ends with `shell uid=2000`
  or `root`, so a pass whose root-only checks were skipped reads differently.
- **2.4 An SDK request ends (L-27, M-7's stall rule).** The SDK tool's output is read as it comes. No new output
  and no new bytes for `LSK_SDK_STALL_MIN` ends it with a `fail` line, the tool's last lines and what it left
  behind, never a traceback; a download that keeps moving is never cut. `sdk list` ends the same way. Whether an
  install waits while an AVD runs is decision D-12.
- **2.5 One way to read the workspace (S-4).** Every file lsk-job reads from a CLIENT's workspace, test reports
  included, goes through the walk `collect()` uses.
- **2.6 Test JVMs reach the network the box has (L-38).** A test JVM that Gradle forks gets the box's proxy as
  system properties, set by Lanstoke (a CLIENT's own `JAVA_TOOL_OPTIONS` stays refused), so Robolectric fetches its
  Android jars through the filter.
- Proof: the smoke test (a fake load, a fake `dumpsys`, a fake SDK tool that writes slowly and one that sleeps).
  Real: a CLIENT on the SERVER. Docs: `server/README.md`, the skill, `SETTINGS.md` (`LSK_SDK_STALL_MIN`).

### Step 2b: SERVER, hardening before anything stops a job by itself

- **Stop only what Lanstoke started (S-5).** Job and AVD records gain the boot id and the process's start time;
  `cancel`, `emu_stop` and the reaper signal through a pidfd after checking both, never by a bare pid, and a record
  from an earlier boot is dead.
- **A box cannot pose as local use (S-6).** A process in a PID namespace Lanstoke recorded for a box or an AVD, or
  below one, is Lanstoke's; any other namespace (a Flatpak, a container) stays the SERVER user's own use.
- **Logs have a size (S-7).** Job, event and box logs keep their start and end and say how many bytes were dropped.
- **One CLIENT sees only counts of another's work (S-8),** in `status` too; job records keep `env=` names, not values.
- **Records are written whole (S-9):** temporary file and rename; a broken record never breaks `jobs`.
- **The reach barrier (S-10).** Nothing Lanstoke runs outside the box for a CLIENT (the emulator, the AVD's own adb
  server) reaches the SERVER user's session or files beyond what it needs: an allow-list view instead of the host's
  whole filesystem, an environment built from a list (no agent, bus or display variables), the box's adb bridge
  passing only the adb requests tests need (no `reverse` or `forward` to a host socket), and a reach audit inside the
  same sandbox at each AVD start and box launch that refuses the start when a host socket or a folder outside the
  allowed ones is in reach. `LSK_NETWORK=shared` gets the same view, and `status` says what that mode leaves open.
  First check of a SERVER window: a real AVD boots and passes a test under the new view.
- Proof: the smoke test (a record pointing at a process the test owns with a wrong start time or boot id; a fake
  process named like Gradle in another PID namespace; a log flood; sockets planted where a
  SERVER user keeps them, out of the AVD's and the box's reach) and pipe-test (two CLIENTs' views).

### Step 2c: SERVER, watchers and a store for queries (W-1, W-2, M-4, M-6)

- **Watchers.** A thread in each job and the reaper's pass outside it; no new process. Each job writes a progress
  file (phase, last output, progress counters); `avd start` and `sdk install` get job records too. Progress is a new
  output line, CPU, bytes written, network bytes or bytes under a target folder, never bytes through a pipe. A quiet
  job says so once, and once more when it moves again. By default the watchers only report (`LSK_WATCH=warn`) and
  record the longest quiet gap of each phase; a stop for quiet time, per kind of job, waits for limits measured on
  the reference suite and on real runs. Stops stay where progress is measurable (the SDK tool, adb calls) and go
  through the path that owns the process and its lock: `RESULT <id> aborted stalled: ...`. The caps stay.
- **lsk-server's heartbeat:** a SERVER process that hangs reads `HUNG`, not `DOWN`.
- **A store for queries.** SQLite in the Lanstoke home, rebuilt from the files, which stay the source of truth: the
  query side of the job server (commands already run detached and write their own event files). Jobs never open it;
  a schema it does not know, damage or a rollback by `update` rebuilds it. Locks, logs and resumable streams stay
  files.
- **`state` (M-4):** one line per job, AVD and box of the caller, with phase, quiet time and an ETA from past runs;
  other CLIENTs as counts. `wait` uses it to return at a stall with its reason.
- Proof: the smoke test (fake tools that redraw one line, poll, write, burn CPU; a fake AVD held offline; an index
  deleted, damaged or of another version), the local stack (a fixture build that hangs at configuration, one that
  computes silently), pipe-test (a job killed with -9 reads `died`; lsk-server restarted during a hang).

### Step 2d: both sides, a version handshake

- **One protocol number,** not a commit (a hash cannot be ordered): each side has its own number and the lowest
  number it accepts from the other, in one file of the repository that both sides read. A test fails when the job
  words, the verdict lines or the exit codes change and the number does not.
- **The SERVER announces** its number and range at the end of `ping`'s answer and of `help`'s last line, where the
  released CLIENT ignores extra text, and the features this version added (`queue=no`, `state`, setups, `root` and the
  like) in a short list.
- **The CLIENT tells its number** with a leading word that the gate strips and passes on, sent only to a SERVER whose
  announcement says it takes that word: the released gate refuses an unknown leading word before anything runs.
- **Absence is the baseline both ways:** a CLIENT that sends no number and a SERVER that announces none are the
  released version, and keep working. Only a declared number outside the other side's range is refused:
  `REFUSE …` (exit 2), which every version reads, naming which side to update and how, each labelled CLIENT or SERVER.
  `ping`, `help` and `update` are never refused, so a mismatched pair can always be repaired.
- **The CLIENT checks before it pushes** (rsync does not pass lsk-server) and refuses locally a word the SERVER
  does not know, without sending it. It keeps what the SERVER announced for a short time; a rollback of the SERVER
  must never leave it refusing: on the released SERVER's refusal of the leading word (which proves nothing ran) it
  forgets the announcement, asks again, and sends the request once more without the word.
- `lsk-client.sh version`: both sides' numbers, ranges, commits and whether they fit.
- Proof: client-test and pipe-test for each pairing; the local stack's switch group runs all four pairings (released and
  new CLIENT, released and new SERVER) and a SERVER rolled back under a CLIENT that remembered the new one.
- Built after Steps 2b and 2c merge (it touches the gate, lsk-server and the client they change). For the maintainer:
  whether a mismatch refuses (as built) or only warns.

### Step 3: SERVER, admission that matches what runs

- **3.1 An AVD's real memory (L-33).** Count the largest of `hw.ramSize`, a `-memory` argument and the emulator's
  own raise for the screen size, plus its measured overhead; `avd list` and `can start now` show that figure.
- **3.2 CPUs count too (L-29).** A second AVD, or a build beside an AVD, starts only while the load and the CPUs
  leave room (a setting, CPUs per AVD, proposed by `server/install.sh` from what it measures); `can start now` names
  the reason.
- **3.3 Booted means settled (L-31).** `avd start` answers `booted` once the host's load is below its CPUs and the
  launcher is idle, within a bound, and says how long it waited.
- **3.4 Start now or refuse (L-22).** `queue=no` for `build`, `gradle`, `itest` and `test`: where the job would
  print `QUEUED`, it answers `REFUSE busy (queue=no): <why>` at once (decision D-2).
- Proof: the smoke test (a fake load, fake AVD configs of a phone and a tablet). Real: the three cases of 0.2; the
  two-AVD case is now refused, or admitted and passes. Docs: `SETTINGS.md`, `server/README.md`, the skill's
  capacity lines, the installer's sizing.

### Step 4: SERVER, the fixes Step 0 points to, and the AVD's setup in one job

- **4.1 The AVD's network (L-28).** The fix its cause calls for, and a check at `avd start`: the guest has a
  default network and a name resolves through the filter; the `booted` line says `network=ok`, or what is missing
  (refuse or warn: decision D-4).
- **4.2 Dialogs over the app (L-35).** Once a setting is shown to keep other apps' "not responding" dialogs from
  opening during a session, `avd start` applies it for the session; `device <avd> dismiss-dialogs` closes one and
  names it (decision D-7).
- **4.3 Null screenshots (L-32).** Decided: the answer flags it, the skill advises the test, no change to the AVD.
  What 0.3 found: `UiAutomation.takeScreenshot()` returns null when UiAutomationConnection's wait for the capture
  (`SCREENSHOT_WAIT_TIME_S`, 1 s, in `am instrument`'s shell process) runs out, which CPU pressure in the guest makes
  happen; most nulls were a run's first, cold capture, one met the window manager's own snapshot at a taskbar change.
  Not the GPU mode, and not a rotation: nothing turned. Retrying once in the test would have cleared each. So after
  `instrument`, `orchestrate`, `test` and `itest` the answer counts the platform's line for it in the run's logcat
  (`E UiAutomation: mUiAutomationConnection.takeScreenshot() returned null for display <n>`) and says
  `screenshots: N null (busy)`, nothing when there is none; the skill tells a test that captures to take a throwaway
  shot first and retry a null once itself; `device <avd> screenshot` saves only a PNG (a capture that is none is
  taken once more, and said; none twice fails). Lanstoke retries no test, class or shot of a test, and changes no
  rotation, GPU mode or animation scale.
- **4.4 The SDK tool's hang (L-27).** The fix for its cause, where it is Lanstoke's to fix; otherwise the
  installer's check names it.
- **4.5 One job sets an AVD up (L-34).** A setup the CLIENT saves on the SERVER (installs with `queryable` and
  `replace`, `appops`, `settings`, `pm grant`, `clear`: the words `device` already takes) runs in one job after
  every start, skips an APK whose hash is installed already, and answers in one line (decision D-3).
- Proof: the reference suite, three cases, three runs each; the smoke test for 4.5's steps and refusals.

### Step 5: the release check

- Every test: `smoke-fake-sdk.sh`, `pipe-test.sh`, `client-test.sh`, `install-test.sh`, `public-guard-test.sh`,
  and `python3 -I .claude/hooks/public_guard.py check`.
- M-1's report, before and after, for every answer that changed.
- First on a CLIENT with the Android SDK, through the local stack's real mode (T-2: `local-stack.sh real-check`,
  the whole path over a UNIX socket with the real box, SDK, Gradle and throwaway AVDs): every job word this version
  adds or changes, the reach barrier, and the reference app. What only the SERVER can show waits for it: sshd's
  forced command, the SERVER's own hardware and load, its installer and its home's filesystem.
- From a CLIENT on the real SERVER: the reference suite (three cases, three runs), and once each, every job word
  this version adds or changes and every one proven so far only against the fake SDK. Those that change the SERVER
  for good (`avd wipe`, `avd uninstall`, `sdk install`, `update`) run only by or with the SERVER's user, on what that
  user lists.
- Every Markdown file of the repository in step with the code, read through at the end (`git ls-files '*.md'`):
  README (capabilities, layout, upgrading), `server/README.md` (jobs, limits), `SETTINGS.md` (every new key),
  `SECURITY.md` (the box, the reach barrier, what a CLIENT can and cannot reach), `CONTRIBUTING.md` (the tests,
  the local stack, the reference suite), `client/CLIENT-SETUP.md`, the CLIENT skill (`skill-coverage.py`, its cap),
  the lsk-server skill, `.claude/CLAUDE.md` (the code and test lists), `keys/README.md`, and this file's status.
- The pushed branch is the test version before the merge: the SERVER and the CLIENTs switch their clones to it,
  and back to main if it fails. Before that, the local stack checks main → this branch → main on one Lanstoke home
  (records, locks, streams and settings written by each version read by the other) and the minutes of a switch
  (a CLIENT of one version, the SERVER of the other). README's upgrading text says how to switch and back.
- One commit for the push and one pull request. Deploying is the SERVER user's, at a time when no CLIENT's jobs
  run there.

## Decisions for the maintainer

| # | Question | Step |
|---|---|---|
| D-1 | Number the versions? The repository has no tag, version string or changelog yet. Decided by the maintainer: no version numbers for now. | 5 |
| D-2 | A new job word, `queue=no` (L-22). Approved. | 3.4 |
| D-3 | A new job: a saved AVD setup, applied in one job (L-34). Approved. | 4.5 |
| D-4 | An AVD with no network: refuse the start, or warn and go on (L-28). | 4.1 |
| D-5 | CPUs per AVD by default; a word that keeps an AVD alone for timing-bound tests (L-29). | 3.2 |
| D-6 | A memory cap for each running emulator, in a systemd scope (L-33). | 3.1 |
| D-7 | A device action, `dismiss-dialogs`, and a guest setting changed for the session (L-35). Approved. | 4.2 |
| D-8 | Brief or full answers by default (M-2); proposed: brief when the output is not a terminal. | 1.3 |
| D-9 | Exit code 10 for "still running" (M-3). | 1.4 |
| D-10 | Where the reference suite's project lives: in this repository, or outside it. In this repository. | 0.2 |
| D-11 | Whether this file stays in the public repository after the merge. Decided by the maintainer: it stays. | 5 |
| D-12 | `sdk install` waits while an AVD runs, or not: the SDK tool once reinstalled the emulator package during an install. Decided by the maintainer: it installs at once, with a guard: `sdk install` and `avd create`'s image download never change the AVD tool or a running AVD's image under it. | 2.4 |
| D-13 | A `root` word for `instrument` and `orchestrate` (L-26): approved, with Step 2.3. Later: `expect=` version pins (L-37), `gpu=host` where the SERVER has a usable GPU (L-36), `queryable` and `replace` on either side of the APK (L-25), longer `-P` words or a class list from a file (L-24). | - |
| D-14 | A rotation lock at `avd start` (L-32): weighed and not built; it would have prevented none of the four null screenshots. A CLIENT can lock rotation itself: `device <avd> shell settings put system accelerometer_rotation 0`, or a saved setup. | 4.3 |
| D-15 | The `kind=` word of `jobs` (M-13: `results sync` asks for builds and tests by it). Decided by the maintainer: kept. | - |
| - | What an AVD window binds by default, `LSK_RESERVE` (M-10). Decided by the maintainer: `note` (an announcement only) stays the default; `slot` only by the SERVER user's own setting. | - |

## After the release check (the same version)

Built ahead of Step 5, and checked by it like the steps above.

- **Owner labels (M-8: built):** each session and agent of one CLIENT has a label (`owner=<label>`, `LSK_OWNER`);
  `jobs mine` lists its own, and a stop of another label's AVD, box or job is refused unless `any-owner`.
- **Monitoring beyond `wait` and `state` (Step 2c), built:** boot stages for `avd start` (the rest of M-6), `follow`
  and `watch` (M-3, its second step: `wait` on up to 4 jobs over one connection), test progress (M-5), `errors
  mine|client` (M-12), a results index on the CLIENT (M-13: `results`, `results sync`, `jobs kind=`).
- **Scheduling:** a real queue (M-9: built, a line of tickets for the Gradle and AVD slots, `QUEUED <job-id> pos=`,
  `queue`, `avd start <avd> queue=<min>`), reservations (M-10: built, `reserve emus <n> for=<min>`, AVD windows
  shown in `queue` and `state`, 2 a CLIENT, binding a slot only where `LSK_RESERVE=slot`), the idle stop announced
  (`stops-in=`) and `avd keep <avd> [for=<min>]` (M-11: built).
- **Views and hooks:** a once-a-session brief and a Stop reminder (M-14: built, the skill's hook says it, and
  `lsk-client.sh brief` and `brief --stop` for hooks `client/install.sh` offers), a status-line segment (M-15: built,
  `lsk-client.sh statusline`), the SERVER user's live view (M-16: built, `server/lsk-server.sh state` and `top`), the live pages on a CLIENT and on the SERVER
  (M-18, M-19: built, `lsk-client.sh view` and `server/lsk-server.sh view`, on 127.0.0.1 only behind a token, never
  started by an installer; what the SERVER's page costs while builds run is still to be measured on the SERVER).
- **Carried, still open:** an AVD made from a Google Play image and first booted on another machine trusts only
  that machine's adb key; only AVDs made on the SERVER, or `avd wipe` of one the SERVER's user lists, work (L-4).
  Why the SERVER process once stopped mid-session (L-12) and why a build once sat silent
  at configuration for hours (P-5): watched for, not built for; how the SDK tool treats a system image's license
  during `avd create` (G-6); after a clone's folder is renamed, the installer neither removes nor reports the links
  into the old folder.
