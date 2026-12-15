# Backlog: problems and missing capabilities found in use

Items L-*: found by a CLIENT's Claude session working on an app project using the
SERVER from 2026-12-11 (`lna-job` md5 c2f9106cc1a9eec5dcacbcf944fb15e4, server commit 93c4d90). Each
item: what was observed, with evidence, what it blocks, and a proposed fix. "To confirm" marks what is
read from the docs and not yet exercised.

Items G-*: decided by the user on 2026-12-10, to build after the real capability run (done): the SERVER
is for general use and sizes and shares its resources from what it measures, while its owner's own use
still comes first (`hold who`).

| # | Kind | Title | Status |
|---|---|---|---|
| L-1 | missing capability | No JDK 17 on the SERVER; a project whose Gradle daemon requires 17 cannot build | implemented 577221d; ran for real 2026-12-11 (JDK 17 installed, a build passed; see the end of this file) |
| L-2 | feature | One-step commands pull results into the project tree (`<dir>/.lna/out/`) with no way to choose another place | implemented b878011 (`LNA_OUT`), tested with the CLIENT test's stubs only |
| L-3 | missing capability | `device … instrument` cannot run tests through the AndroidX Test Orchestrator | implemented e121d5a; ran for real on a CLIENT 2026-12-11 (local lna-job, real SDK/AVD/box/Gradle, no SSH; `server/tests/real-sdk.sh`): install queryable, orchestrate all / class= / a missing class fails; not yet on the SERVER |
| L-4 | bug | `avd start` refuses an AVD that booted: the SERVER's adb gets "device unauthorized" | cause established on a CLIENT 2026-12-11: a Google Play image whose data was booted on another machine trusts only that machine's adb key (the one google_apis image tried, API 34, accepted any key); lna can't fix it without changing the AVD's data. The refusal names `avd wipe <avd>` where the SERVER's user allows it. A second boot with `-skip-adb-auth` (c7bda4f) was run for real on a CLIENT 2026-12-12 (emulator 37.1.11, a throwaway Google Play API 36 AVD first booted with another key): the flag is taken, the guest stays `unauthorized`; it only delayed the refusal (286 s instead of about 150), so it was taken out again. Still open: what works is `avd wipe` for an AVD the SERVER's user lists, or AVDs made on the SERVER. The SERVER's user makes AVDs on the SERVER (README, "The SERVER's OS reinstalled"); `-wipe-data` really wipes even with `-read-only`: only `avd wipe` (G-5) passes it, for an AVD the SERVER's user lists; for real on the CLIENT: a Google Play AVD boots through lna with its own machine's key, and with another key lna refuses at 2 min and stops it |
| L-5 | feature | The emulator's launch options and version are fixed by the SERVER; a CLIENT cannot match the setup its screen baselines were recorded with | implemented de59466; ran for real on a CLIENT 2026-12-11 (local lna-job, real SDK/AVD/box/Gradle, no SSH; `server/tests/real-sdk.sh`): gpu mismatch refused, avd list with image and gpu; not yet on the SERVER |
| L-6 | missing capability | Guest shell lacks file removal and logcat buffer sizing | implemented b1c8171; ran for real on a CLIENT 2026-12-11 (local lna-job, real SDK/AVD/box/Gradle, no SSH; `server/tests/real-sdk.sh`): logcat-size, clear-outputs; not yet on the SERVER |
| L-7 | bug | A bare `-P<name>` (a Gradle switch with no value) is refused | implemented bfef1f8; ran for real on a CLIENT 2026-12-11 (local lna-job, real SDK/AVD/box/Gradle, no SSH; `server/tests/real-sdk.sh`): a bare -P reaches the build present and empty |
| L-8 | missing capability | `--rerun` (re-run only the named task) is not an allowed flag | implemented bfef1f8; ran for real on a CLIENT 2026-12-11 (local lna-job, real SDK/AVD/box/Gradle, no SSH; `server/tests/real-sdk.sh`): without it the test task was UP-TO-DATE, with it the test ran |
| L-9 | feature | One-step commands name the SERVER project after the local folder; two checkouts with the same folder name share one project | implemented 50db879 (`LNA_PROJECT=<name>` for `build`/`itest`), CLIENT test stubs only |
| L-10 | missing capability | No way to pass environment variables or JVM system properties to a build or its tests | implemented 092e38b; ran for real on a CLIENT 2026-12-11 (local lna-job, real SDK/AVD/box/Gradle, no SSH; `server/tests/real-sdk.sh`): env= reaches the test JVM, changes on a warm daemon, and does not stay in it |
| L-11 | docs | The skill does not say which build folders come back in `_out/<id>/` | done f23a0be (also: `status` lists the NDK and CMake) |
| L-12 | observation | The SERVER process stopped mid-session; its refusal reads as final while its exit code says "no connection" | message done 5e2b4f2 (`DOWN`, how it ended, the stop reason logged); the cause is still open |
| L-13 | observation | An AVD whose `config.ini` names a skin that is gone (`skin.path` into an Android Studio install that moved) does not start: the emulator exits 1 with `unknown skin name '<name>'`, and `avd start` answers only "emulator exited (code 1); see …/emu-<avd>.log" | seen on the SERVER 2026-12-12 with an AVD made in Android Studio; a hand-made AVD with a missing skin path did the same on a CLIENT outside any namespace (not S-1/S-3). Proposed: name the cause in the refusal, or start such an AVD with `-skin <W>x<H>` from its `hw.lcd` size; the user chose the first (2026-12-12): done. An `avd start` whose emulator exits answers `avd <avd> did not start: the emulator exited (code N): <its ERROR and FATAL lines, bwrap's and lna-emud's, from this start only>`; for a missing skin also the path its `config.ini` names, the SDK's own `skins/<name>` when lna's SDK has it, and that only the SERVER's user can fix that AVD (Device Manager, or `skin.path`). Ran for real on a CLIENT (an AVD with a missing skin, both networks) and on the SERVER after `lna-client.sh update` 66dda36..f137667 (no restart): the AVD that had failed was refused naming its skin path in the SDK's `skins/`, which that SDK lacks; smoke 289. A failed start in a network of its own now removes its read-only folder |
| L-14 | missing capability | An AVD whose emulator exits "A snapshot operation for '<avd>' is pending and timeout has expired" cannot start again, and a CLIENT has no command that recovers it | seen for real 2026-12-15; open |
| L-15 | missing capability | A new AVD boots with a System UI "not responding" dialog for `com.google.android.googlesdksetup` over the app under test | seen for real 2026-12-15; open |
| L-16 | bug | `RESULT … tests=` counts only the test tasks that ran in this job: an up-to-date task adds nothing, and a job whose test tasks were all up to date prints no count | seen for real 2026-12-14; open |
| L-17 | docs | The skill does not say that a job's own APK installs straight from `_out/<job-id>/`; pulling it and uploading it again costs a round trip | found by reading 2026-12-15; open |
| L-18 | feature | No install that replaces an app signed with another key; uninstalling a package that is not there is a failure | seen for real 2026-12-14 and 2026-12-15; open |
| L-19 | observation | An instrumented run whose AVD stopped under it is told "it stopped", not why | seen once for real 2026-12-14; cause not established |
| L-20 | docs | An instrumented RESULT reads `fail exit=0`: the exit code is adb's, not the tests' | seen for real 2026-12-15; open |
| S-1 | observation | A build's own code can reach every device the SERVER's adb server sees, not only its AVD | confirmed for real on a CLIENT 2026-12-11: `adb devices` run by a project's gradlew inside the box listed the running AVD; the user chose 2026-12-12: isolate the box's network (below); built 2026-12-12 with S-3 (`LNA_NETWORK=own`, the default): real on a CLIENT and on the SERVER (66dda36): a build in the box sees no adb server, a test's build its own AVD alone |
| G-1 | feature | Install-time sizing: `server/install.sh` measures CPUs and memory and proposes limits | implemented 537f2bb, 24d9e46, tested by the installer test only |
| G-2 | feature | Per-job sizing from the current load and free memory (workers, Gradle heap) | implemented 607cc4a; ran for real on a CLIENT 2026-12-11 (local lna-job, real SDK/AVD/box/Gradle, no SSH; `server/tests/real-sdk.sh`): the workers line; not yet on the SERVER |
| G-3 | feature | A capacity line in `status`, read by the CLIENT skill | implemented 577d7fa; ran for real on a CLIENT 2026-12-11 (local lna-job, real SDK/AVD/box/Gradle, no SSH; `server/tests/real-sdk.sh`): the capacity line (ext4: the ZFS part untested); not yet on the SERVER; `can start now: gradle <n>, emulators <n>` added at the end of the line and read by the CLIENT skill (asked by the user 2026-12-11), fake SDK and a real `status` on a CLIENT |
| G-5 | feature | A CLIENT wipes an AVD's data (`avd wipe`) or removes an app from it for good (`avd uninstall`), only an AVD the SERVER's user lists | implemented; `avd wipe` ran for real on the SERVER 2026-12-12 (an AVD made by `avd create`); `avd uninstall` ran only its refusal there (an app installed in a `-read-only` session is not in the stored data); a real uninstall needs an app the SERVER's user installed |
| G-6 | feature | A CLIENT session orders a custom AVD on the SERVER (`avd images / create / delete`); reuse first, within disk and memory limits | implemented; `avd create`, start, use and `avd delete` ran for real on the SERVER 2026-12-12 |
| S-2 | security | A CLIENT key named `local` would get the SERVER user's rights in lna-job (stop any AVD) | fixed 2a414ba: the gate and the installers refuse that name |
| S-3 | observation | Code a CLIENT runs on its AVD (a test APK, an app) reaches the SERVER's own loopback at `10.0.2.2`, so the SERVER's adb server and every device it sees; isolating the box (S-1) does not close this | confirmed for real on a CLIENT 2026-12-12 (emulator 37.1.11, API 34 google_apis, booted as lna-job boots it): from the guest's shell, `host:version` and `host:devices` to `10.0.2.2:5037` were answered; the user chose 2026-12-12: each AVD in a network of its own, internet only through the filter (below); built 2026-12-12 with S-1: real on a CLIENT and on the SERVER (66dda36: `itest` with AGP through the bridge, install, instrument, finger, shot) |
| S-4 | observation | lna-job writes a job's results under `_out/<id>/` in the CLIENT's workspace, which the box can write too: a build could plant `_out` or a future `_out/<id>` as a link, and the job's files (`job.log`, `errors.txt`, the collected outputs) would land where it points, as the SERVER's user | found by review 2026-12-12, not tried; `collect()` already skips links among the outputs, and the box's own folder is written link-safe (`box_write`) since S-1; open: the same for `_out` (fd-based writes from the workspace's top) |
| G-7 | feature | Every error on the SERVER in one file (`logs/errors.log`: refusals, failures, crashes with tracebacks), installers' runs in `install.log` (asked by the user 2026-12-11) | implemented, tested against the fake SDK and the installer stubs only |
| G-8 | feature | A missing JDK a CLIENT's build asked for is written down (`setup-requests.txt`), `server/install.sh setup` installs it after a `y` | implemented, tested against the fake SDK and the installer stubs only |
| G-4 | feature | More than one Gradle job at a time when resources allow; never two in one project | implemented 24d9e46 (default still one); ran for real on a CLIENT 2026-12-11 (local lna-job, real SDK/AVD/box/Gradle, no SSH; `server/tests/real-sdk.sh`): two builds at once with LNA_MAX_GRADLE=2 and the real holders check, the second during the first, neither taken for local use; not yet on the SERVER |
| P-1 | bug | A job whose CLIENT went away blocks on its own output and keeps its locks | reproduced 2026-12-12 by `server/tests/pipe-test.sh` (real lna-server, fake project); fixed: step 1 (the pipe is closed), steps 2-4 (a command's stdout is its event file; `events <id> from=<byte>`; `lna-client.sh` resumes; keepalive 15 s x 4); after a review the same day: the gate writes at most 4 KB after each `select` (a 64 KB write could still block on a dead link; the new check shows the old gate blocked at 60 s, the new one stops in 2 s), a reader that stops reading without closing is checked for queries and commands, and a link cut inside the END line resumes once; deployed (b35f8ba) and run on the SERVER 2026-12-12: commands went through event files, and `events <id> from=<byte>` replayed one from byte 0 and from mid-line; a dropped link was not seen in that run |
| P-2 | bug | A CLIENT reports "server not found" while the SERVER is up, on a flaky Wi-Fi link | seen for real 2026-12-12; fixed: a known address whose port 22 answers gets a 12 s key check before the scan; tested with stubs only |
| P-3 | missing capability | A project whose `gradle.properties` pins `org.gradle.java.home` to a CLIENT path fails on the SERVER | seen for real 2026-12-12; done 2026-12-12 as option (b), with (a) where the SERVER has no JDK of that version; ran on the SERVER 2026-12-12 (a pin to a CLIENT's JDK 17 path built on the SERVER's JDK 17) |
| A-1 | architecture | The user's proposals: CQRS, more threads, SOLID sub tools, tools on their own ports inside the SERVER | analysed 2026-12-12; steps 1-4 done the same day (P-1, P-2, connection reuse, lna-job in 14 modules); step 5 below; deployed (b35f8ba) and used on the SERVER the same day for every job of a capability test and two app builds |
| P-4 | bug | `sdk list <filter>` cannot tell installed packages from available ones | seen for real 2026-12-12; fixed 2026-12-12 (headings kept, unfinished installs marked); ran on the SERVER 2026-12-12 (`sdk list`, `sdk list ndk`) |
| P-5 | observation | A build that printed nothing for hours at configuration | seen once 2026-12-12; cause not established; below. Fixed on the way: the 45 min cap now also stops a build that prints nothing, and job logs end with their RESULT line |
| R-1 | missing capability | A CLIENT cannot delete its own project, results or uploads on the SERVER (only the SERVER's user could) | asked by the user 2026-12-12; done the same day: `remove <project> \| _out [<job-id>] \| _in` (refused while it builds, never through a symlink); ran on the SERVER 2026-12-12 (a project, a job's results, two refusals) |
| U-1 | missing capability | Updating the SERVER needs its user at a terminal after each push | asked by the user 2026-12-12 ("skill and hook perform client and server update"); done the same day: the job `update` (off unless `LNA_REMOTE_UPDATE=on`; fast-forward only, never the installer; restart and roll back tested by `pipe-test.sh`), `lna-client.sh update`, the CLIENT skill's once-a-session hook; ran on the SERVER 2026-12-12: three updates (one restarted lna-server), a no-op, the refusal while off; settings in any case came from those runs; `UPDATE` lines in `server.log` (ff9e6e8) ran for real with the update to 42dcd19, which restarted lna-server: the SERVER's user's `lna-server.sh logs`, open before it, showed the whole sequence in order (`UPDATE by <client>: ff9e6e8..42dcd19 …; lna-server restarts in 2 s`, the stop, the new lna-server listening, `UPDATE lna-server restarted on 42dcd19 (running pid …)`), and `status` named its new start |
| C-1 | missing capability | A person at a terminal cannot read, check or run what the CLIENT skill and its hook give a Claude session | asked by the user 2026-12-12; done the same day: `lna-client.sh --help`, `skill`, `check` (the skill's hook and whether the SERVER takes `update`, in `client/install.sh check`), `hook` (the skill's hook command run as Claude Code runs it, what it would tell the session), `update --check` (moves nothing); client test, and run against the real SERVER the same day |

## L-1: no JDK 17 on the SERVER

- **Observed (2026-12-11 09:50):** job `20261211-095032-gradle-145452`, `gradle <project>
  :<module>:compileDebugKotlin`, failed in 5 s: "Unable to download toolchain matching the
  requirements ({languageVersion=17, vendor=any vendor, implementation=vendor-specific,
  nativeImageCapable=false}) from 'null', due to: No defined toolchain download url for LINUX on x86_64
  architecture." `status` reports only `java: openjdk version "21.0.13.1"`.
- **Why:** the project pins its Gradle daemon JVM to 17 (`gradle/gradle-daemon-jvm.properties`, Gradle
  9.7.1 daemon JVM criteria) and defines no toolchain download repository. `sdk install` accepts only
  platforms, build-tools, NDK and CMake, so a CLIENT cannot add a JDK.
- **Blocks:** every Gradle job of such a project on the SERVER (it now builds on the CLIENT and uses the
  SERVER for AVDs only).
- **Proposed fix:** (a) `sdk install jdk/<N>` (or a `jdk` job) installing a JDK into a read-only
  location the box can see, found by Gradle's toolchain auto-detection
  (`org.gradle.java.installations.paths` or the standard `/usr/lib/jvm`); or (b) the SERVER's
  installer offers JDK 17 and 21 and the box binds them read-only; and (c) `status` lists every JDK the
  box can see, so a CLIENT can tell before a build fails.

## L-2: results land in the project tree

- **Observed:** `build`, `itest`, `shot <avd> .` and `run` pull into `<local-dir>/.lna/out/<job-id>/`
  (skill `lna-android-remote`, "Mental model"). The CLIENT's projects may forbid logs in the tree (the
  that project owner's rule: evidence goes to an external disk, never the project tree), and an
  untracked `.lna/` makes "uncommitted work" checks fire.
- **Workaround in use:** `push`, then `gradle`/`device …`, then `pull _out/<job-id> <dir elsewhere>`.
- **Proposed fix:** an output-directory setting for the one-step commands (`LNA_OUT=<dir>` or
  `--out <dir>`), with `<dir>/<project>/<job-id>/` as the layout; the skill names it.

## L-3: no Orchestrator for instrumented runs

- **Read from the docs:** `device <avd> instrument <test-pkg>/<runner> [key=value …]` runs
  `am instrument -w -r`. Running a suite through the AndroidX Test Orchestrator needs
  `app_process … androidx.test.services.shellexecutor.ShellMain am instrument … 
  androidx.test.orchestrator/androidx.test.orchestrator.AndroidTestOrchestrator`, which the allowed
  guest shell words (`am cmd dumpsys getprop setprop input locksettings pm settings svc wm …`) do not
  cover. That project's `:app` instrumented suite runs under the Orchestrator (one process per test).
- **Confirmed (2026-12-11):** reading `lna-job`, a guest-shell word with `$(...)` is refused and no orchestrator action exists.
- **Blocks:** Orchestrator-isolated suites; they can only run without isolation on the SERVER.
- **Proposed fix:** an `orchestrate` flag or action for `device … instrument` that installs/uses the
  orchestrator and test-services APKs the CLIENT uploaded and runs the shell-executor command itself.

## L-4: `avd start` refuses an AVD that booted ("device unauthorized")

- **Observed (2026-12-11):** `lna-client.sh avd start <avd>` answered `REFUSE emulator
  <avd> did not boot in 10 min`. The emulator's own log (`avd log`) shows `Boot completed in
  84095 ms` (line 169), then 70 warnings `adb ... failed: 'adb: device unauthorized.'` (lines 171-447):
  the SERVER's adb was never authorised by the guest, so lna's boot wait never saw it. The AVD was
  started `-read-only`; its `default_boot` snapshot was "incompatible version", so it cold-booted.
  Afterwards `status` showed no emulator left.
- **Likely area (not established):** the guest's `adb_keys` vs the SERVER user's `~/.android/adbkey`
  for AVDs copied in from another machine, combined with `-read-only` (keys written on first auth are
  not kept).
- **Blocks:** every device job on that AVD (and probably every AVD copied from a CLIENT).
- **Cause (established 2026-12-11 on a CLIENT, emulator 37.1.11):** a Google Play system image whose data
  was first booted with one adb key trusts only that key. A later cold boot with another host's key stays
  `unauthorized`, although the emulator hands the guest the new key (`androidboot.qemu.adb.pubkey`).
  The one google_apis image tried (API 34) accepted any key, even none. Snapshots play no part (the SERVER's AVD cold-booted). Starting adb
  before the AVD (40c7f40) is right but not the fix. lna cannot fix it without changing the AVD's data, and
  `-wipe-data` really wipes even with `-read-only`: make AVDs on the SERVER, or wipe a copied one's data once
  there (Device Manager, or `avd wipe` from a CLIENT for an AVD the SERVER's user lists, G-5).
- **`-skip-adb-auth`, run for real 2026-12-12 on a CLIENT:** `lna-job avd start` with another key than the
  one a throwaway Google Play API 36 AVD was first booted with: `unauthorized` for 2 min, then the second
  boot with `-skip-adb-auth` (listed by `emulator -help` as "Skip adb authentication dialogue", taken
  without a warning; the guest got the new key as `androidboot.qemu.adb.pubkey` both times) stayed
  `unauthorized` too; refused after 286 s, the AVD stopped. The flag does not reach a Play image's adbd.
  Taken out again the same day: the refusal comes after one boot (2 min), naming `avd wipe <avd>` where allowed.
- **Proposed fix:** at `avd start`, detect "unauthorized" in the emulator log and say so in the REFUSE
  text; document (or let `server/install.sh` do) giving copied AVDs the SERVER's adb public key, e.g.
  by starting them with the SERVER's key provisioned (`-skip-adb-auth` where the emulator supports it,
  or `ADB_VENDOR_KEYS`), and add a boot check that tests `adb shell true`, not only `sys.boot_completed`.

## L-5: emulator setup fixed by the SERVER

- **Observed:** lna starts AVDs with `-gpu swiftshader_indirect -read-only` on emulator 37.3.10.0; the
  CLIENT's screen baselines (the project's storyboards) were recorded on emulator 37.1.11 with
  `-gpu swiftshader`. Rendering-sensitive comparisons (view hierarchies with bounds, screenshots) may
  then differ for reasons outside the app.
- **Proposed fix:** let a CLIENT ask for a GPU mode from an allowlist (`avd start <avd> gpu=swiftshader`),
  and report the emulator version, GPU mode and system-image revision in `avd list`/`status`, so a
  CLIENT can pin or compare them.

## L-6: guest shell lacks file removal and logcat sizing

- **Observed (reading `lna-job`):** `device … shell` allows `am cmd dumpsys getprop setprop input
  locksettings pm settings svc wm …` but no `rm` and no `logcat -G`. A test campaign then cannot clear
  stale TestStorage outputs (`/sdcard/googletest/test_outputfiles`) between runs or enlarge the logcat
  buffer before a long run.
- **Proposed fix:** `device <avd> clear-outputs` (removes the TestStorage output tree only) and
  `device <avd> logcat-size <N>` (`logcat -G`), both fixed actions.

## L-7 to L-11: found by a second app project's session, 2026-12-11

Same CLIENT, another project (a desktop JVM test module that renders images), against `lna-job` md5
82d16db5f6a3cb71d30564c67891412b, server commit 75aaa57.

## L-7: a bare `-P<name>` is refused

- **Observed (2026-12-11 11:42):** `gradle <project> -P<name> :<module>:test --tests <Class>.<method>` answered
  `REFUSE gradle argument not allowed: -P<name>`. `PROP` in `lna-job` requires `=`
  (`^-P[A-Za-z0-9._-]{1,100}=...$`). Gradle accepts a bare `-P<name>` (the value is the empty string), and
  builds use it as a switch: the project's `settings.gradle.kts` includes its desktop modules only when
  `providers.gradleProperty("<name>").isPresent`.
- **Workaround that worked:** `-P<name>=true` (job `20261211-114330-gradle-202850`, pass). `-P<name>=` also
  matches `PROP` and is closest to the bare form.
- **Blocks:** nothing once known, but the refusal does not say what would be accepted, and the CLIENT skill
  says to treat a `REFUSE` as final, so a CLIENT may stop there.
- **Proposed fix:** accept `-P<name>` with no `=` (same name charset), or end the refusal with the accepted
  form ("write -P<name>= or -P<name>=true"); mention the `=` rule in the skill.

## L-8: `--rerun` is not allowed

- **Observed (reading `lna-job`, `FLAGS`):** `--rerun-tasks` is allowed, `--rerun` is not. Not sent: the
  CLIENT read the list first and left the flag out.
- **Why it matters:** `--rerun` (Gradle 7.6+) re-runs only the task it follows, for example a test task whose
  inputs did not change, when the test writes files as its result. `--rerun-tasks` re-runs every task,
  compilation included, which on a large project costs minutes.
- **Proposed fix:** add `--rerun` to `FLAGS` (it takes no value).

## L-9: one-step commands name the project after the folder

- **Observed (reading `client/lna-client.sh`, `push`):** with no name, the project is
  `basename <local-dir>`, and `build`, `itest` and `run` pass no name. The CLIENT had two git worktrees of one
  repository at different commits, both in folders called `wt`. With the one-step `build` both would map to
  one SERVER project, and each push (`rsync --delete`) would replace the other's tree, so a build could run on
  the wrong commit without any error.
- **Workaround in use:** `push <dir> <name>`, then `gradle <name> …`, then `pull _out/<id> <dir>`.
- **Proposed fix:** an optional project name for the one-step commands (for example `LNA_PROJECT=<name>` in
  the environment), and a note in the skill that the folder name is the project name.

## L-10: no environment variables or system properties for a build

- **Observed:** job arguments are plain words and `-D` is refused, and there is no other way to set an
  environment variable for the Gradle process. The project's test harness read its input and output paths
  from environment variables, so it had to be edited to fall back to files in the project tree
  (`<module>/<dir>/payload…`) and to write its results under `build/reports/`.
- **Blocks:** any test or build step configured by environment variables, unless its code is changed.
- **Proposed fix:** `env=<NAME>=<value>` words for the Gradle process in the box, with `NAME` matching
  `[A-Z][A-Z0-9_]{0,63}`, the `PROP` value charset, and a denylist (`JAVA_TOOL_OPTIONS`, `JDK_JAVA_OPTIONS`,
  `_JAVA_OPTIONS`, `JAVA_OPTS`, `GRADLE_OPTS`, `LD_*`, `PATH`, `HOME`, `ANDROID_*`, `GRADLE_USER_HOME`). If
  that is too open, document the alternative: forward `-P` properties to the test JVM with `systemProperty(...)`
  in the project's build script.

## L-11: which build outputs come back is not documented

- **Observed (reading `lna-job`, `collect`):** a job copies only files newer than its start under
  `build/outputs/{apk,bundle,aar,androidTest-results,connected_android_test_additional_output}`,
  `build/reports/` and `build/test-results/`. The skill says "APKs, test reports, test-results XML,
  screenshots, logcat, UI dumps, job log". Files a test writes elsewhere (here, rendered images) do not come
  back. Writing them under `build/reports/<dir>/` worked: they arrived in
  `_out/<id>/<project>/<module>/build/reports/<dir>/`.
- **Proposed fix:** list the collected folders in the skill ("Mental model" or "Reading results"), with the
  tip to write extra test output under `build/reports/`.

## L-12: the SERVER process stopped mid-session

- **Observed:** the CLIENT's last job finished at 12:00:53 (output file time); right after it the CLIENT ran
  `box stop` ("box stopped (Gradle daemons ended)"). At 12:24:01 (output file time) every job answered
  `REFUSE lna-server is not running on this host` with exit code 3: `push` (rsync), `ping`, `status`; a `ping`
  about 20 minutes later still answered the same. SSH and the gate worked: the gate could not reach the local server
  (`lna-ssh-gate`, `server_up()` / the connection to 127.0.0.1). The cause is NOT known: nothing on the CLIENT
  side shows whether `box stop`, the SERVER's user or a crash stopped it. To check on the SERVER: the server's
  log and service state around 12:00-12:15.
- **Second problem, the message:** the skill says a `REFUSE` is final ("don't retry with other words"), but exit
  code 3 means "no connection", and a stopped server is neither a rule nor final. A CLIENT that follows the skill
  gives up instead of telling the user to start the server.
- **Proposed fix:** a distinct prefix for this case (for example `DOWN lna-server is not running on this host:
  ask the SERVER's user to start it`), the skill's exit-code table naming it, and, once the cause is known, a fix
  if `box stop` can take the server down.
- **Done (2026-12-11, fake SDK and stubs only):** the gate answers `DOWN lna-server is not running on this host:
  <how it ended>` (exit 3 kept); how it ended comes from `~/lna/server.pid` (`lna-server.sh stop` removes it, a
  kill or crash leaves it). The skill, CLIENT-SETUP and the installer read `DOWN`. The server now logs why it
  stops (`stop requested by lna-server.sh stop (parent: …, tty: …)`, `stopping on SIGTERM`, SIGHUP logged and
  ignored), and `lna-server.sh start` runs it in its own session (`setsid`), so a closed terminal or the end of
  the command that started it cannot reach it through its process group. That is hardening against one
  possible cause, not a known fix. Read from the code: `box stop` cannot reach the server (`lna-boxd` signals
  `kill(-1)` only inside the box's own PID namespace).
- **Still open, the cause.** On the SERVER, before `server/install.sh update` starts it again:
  `ls -l ~/lna/server.pid` (still there: it ended without `stop`), `tail -n 20 ~/lna/logs/server.out`
  (a traceback: a crash), `journalctl --since "12:00" --until "12:30" | grep -iE 'oom|killed process'` (an
  out-of-memory kill; if so, G-3's looser memory guard for AVDs is a suspect), `pgrep -af 'qemu-system|lna-boxd'`
  (did the AVDs and boxes end too?). Later, from a CLIENT: `box stop` with a box running, then `ping`.

## S-1: a build can reach every device on the SERVER's adb

- **Confirmed on a CLIENT (2026-12-11):** a project's gradlew that ran `adb devices` inside the box listed the
  running AVD. From the code: the box shares the SERVER's network (Gradle needs it for
  dependencies), and `test` relies on that: Gradle in the box drives the AVD through the SERVER's adb server
  on 127.0.0.1:5037, picked by `ANDROID_SERIAL`. That variable only picks a device. A build script, or
  `gradle <project> :app:connectedDebugAndroidTest` without `test`, can talk to every device that adb server
  sees: other CLIENTs' AVDs and the SERVER user's own emulators or USB phone, past `hold who` and AVD
  ownership. `env=` refuses `ANDROID_*` and `ADB_*`, but that does not close it.
- **Options:** one adb server per peer on its own port with only that peer's AVDs, or an
  `--unshare-net` box whose network goes through a proxy for dependencies. Both are larger changes.
- **Decided by the user (2026-12-12):** isolate the box's network: `--unshare-net`, dependencies through
  a proxy outside the box, and for `test` only that peer's AVD. Not done yet.
- **Step 0 (2026-12-12):** `status` says whether a box could have a network of its own on this host (a
  throwaway `bwrap --unshare-net` whose loopback must come up), and whether `slirp4netns` or `pasta` are
  there (S-3). It works on a CLIENT (bubblewrap 0.9.0: loopback up, the host's adb refused, no DNS); the
  SERVER's answer decides whether the rest can be built as planned.
- **Plan:** a proxy outside the box, on a UNIX socket in the box dir only (never TCP), that resolves names
  itself and refuses every address that is not global (`127.0.0.1`, the LAN), with its targets logged;
  `lna-boxd` relays an in-box `127.0.0.1` port to it. For `test`, an adb filter that answers only for that
  job's serial, default deny. No fallback to the shared network when isolation fails. A box started
  before the change keeps the shared network until it stops.
- **Built (2026-12-12), with S-3:** `LNA_NETWORK` (`own` by default, `shared` only when written so; `own`
  needs the sandbox). `lna-netd` wraps `bwrap --unshare-net --die-with-parent`: an HTTP proxy (CONNECT and
  absolute-URI requests) on `<box>/net.sock`, IPv4 resolution only, `is_global` required (IPv4-mapped
  addresses checked as IPv4), the connection made to the address it checked, half-close passed on, one log
  line per target and verdict every 10 minutes (`logs/net-box-<client>.log`). `lna-boxd --relay=PORT=PATH`
  relays the box's `127.0.0.1:3128` to it and `127.0.0.1:5037` to `<box>/adb.sock`. Gradle, the wrapper and
  test JVMs get the proxy from the box's `gradle.properties` (`systemProp.http(s).proxyHost/Port`,
  `nonProxyHosts` localhost) and the environment. The adb filter became unneeded: each AVD has an adb server
  of its own that knows that AVD alone (S-3), and a `test` job bridges `<box>/adb.sock` to it for its
  length (lock `adb@<client>`); a `gradle` job's box finds no adb server. A box whose network differs from
  the setting restarts at the next job when no other build of that CLIENT runs, else at its next start.
  lna's notes on a box's network (`mode`, `hosts`) live in `~/lna/boxnet/`, out of the box's reach, and lna-job
  writes into a box's folder without following links (`box_write`; it was `write_text` for `gradle.properties`).
  Smoke 288, pipe 38, install 181 (fake SDK; the own-network section with the real bwrap, lna-netd and lna-emud);
  real-sdk.sh on a CLIENT 36 of 36 (.claude/knowledge.md).


## S-3: an AVD's own code reaches the SERVER's loopback

- **Confirmed on a CLIENT (2026-12-12):** an AVD booted as lna-job boots it (`-read-only`, cold, no network
  flags; emulator 37.1.11, API 34 google_apis), as the guest's shell user (the network rights of any app with
  INTERNET): `printf 000chost:version | toybox nc 10.0.2.2 5037` answered `OKAY00040029`, and `host:devices`
  listed the devices. The emulator's user-mode network maps `10.0.2.2` to the host's `127.0.0.1`, where the
  SERVER's adb server (and the SERVER user's own, if they run one) listens.
- **So:** a test APK or app a CLIENT installs can drive every device on the SERVER, as S-1 describes for the
  box, past `test`, holds and AVD ownership. Isolating the box closes the box's path only. The guest also
  reaches the SERVER's LAN.
- **What the emulator offers:** `-network-user-mode-options` / `-wifi-user-mode-options` pass QEMU user-mode
  settings (`host=`, `ipv6=`, …); none blocks only the host's loopback (`restrict=on` also cuts the guest's
  internet; not tried). Closing it means running the emulator in a network namespace of its own with an adb
  server of its own, or a guest without network.
- **Decided by the user (2026-12-12):** each AVD runs in a network namespace of its own with an adb server of
  its own on a UNIX socket, so `10.0.2.2` reaches nothing of the SERVER; the guest's internet goes only
  through the same filter as the box (public addresses only), if the emulator's `-http-proxy` carries it,
  otherwise no internet. The SERVER has neither slirp4netns nor pasta (its `status`, 2026-12-12).
- **Tried on a CLIENT (2026-12-12):** adb 37.0.1 serves on `-L localfilesystem:<path>` inside `bwrap
  --unshare-net` with a minimal `/dev` (no USB), answers clients outside through `ADB_SERVER_SOCKET`, and
  with `ADB_REJECT_KILL_SERVER=1` refuses `kill-server`. With that server gone and its folder read-only, a
  client's attempt to start one outside the namespace on the same path fails ("Address already in use").
  An adb client called before that server is up starts one outside the namespace on that path (it happened
  twice in the experiments): lna-job must call adb on an AVD's socket only after lna-emud says it is ready.
- **An AVD in a namespace of its own, tried on a CLIENT (2026-12-12, API 34 google_apis, `-read-only`):** with
  `bwrap --bind / / --dev-bind /dev /dev --tmpfs /dev/bus --proc /proc --unshare-user --unshare-pid
  --unshare-net --cap-add CAP_NET_BIND_SERVICE`, `-http-proxy` to the filter and `-dns-server 127.0.0.53`: it
  booted in 64 s; its own adb server listed it, the host's did not; screencap through its socket worked; the
  guest's `10.0.2.2:5037` arrived at the filter as `CONNECT 127.0.0.1:5037` and was refused; DNS and HTTPS
  (Android's own checks) went out. Found on the way: bwrap's `--dev /dev` makes the port-53 bind fail even with
  the capability (`--dev-bind /dev /dev` plus an empty `/dev/bus` works); without `--unshare-pid` processes
  outlive the namespace; `adb emu` (stop, `finger`) talks to the console from the client's side and cannot
  reach it, so the console has to be driven from inside. `status` probes this recipe on each host (box and
  AVD); the SERVER answered "box yes, AVD yes" (2026-12-12, 7ec77aa).
- **Third run on a CLIENT (2026-12-12), the real lna-netd and lna-emud:** a plain-HTTP reply reaches a
  client that half-closes (the relays now pass a half-close on); the LAN is refused with a `Host:` header
  (403) and on port 8443; `10.0.2.2:5037` refused; IPv6 targets refused (IPv4 only: on IPv6 `is_global` does
  not mean off the LAN); the console words `finger touch 1`, `finger remove` and `kill` through lna-emud's
  control socket (`kill` stopped it in 3 s; other words refused). Booted without `-http-proxy`, the guest's
  `10.0.2.2:5037` reached only that AVD's own adb server (it listed that AVD alone) and nothing else went
  out. After each stop no adb client could start a server outside on the socket's path, and nothing was
  left running.
- **Built (2026-12-12), with S-1:** with `LNA_NETWORK=own`, `avd start` runs `lna-netd … --dns <dir>/dns.sock
  -- bwrap <the recipe above> lna-emud <dir> <adb> -- <emulator> … -http-proxy http://127.0.0.1:3128
  -dns-server 127.0.0.53`, `<dir>` = `~/lna/emus/<avd>.d`. `lna-emud` starts the AVD's adb server
  (`-L localfilesystem:<dir>/adb.sock server nodaemon`, `ADB_MDNS=0`, `ADB_REJECT_KILL_SERVER=1`), waits for
  its `host:version`, relays `127.0.0.1:5037` (where the emulator announces itself), `:3128` and UDP
  `127.0.0.53:53` to the sockets, takes the console words `kill`, `finger touch 1-10` and `finger remove` on
  `<dir>/ctl.sock`, writes `ready`, makes `<dir>` read-only (0500), then runs the emulator. Every adb call of
  lna-job goes through one helper (`emu.adb_argv`) that uses the AVD's socket only when `ready` is there and
  the folder is 0500, and refuses otherwise. `avd stop` sends `kill` on `ctl.sock`, then the process group
  as before, then removes `<dir>`. An AVD started before the change stays on this host's network until it
  stops (`status`: `network=this-host (started before …)`); a `test` on it is refused while the box has
  its own network, and the other way round.

## G-1: install-time sizing

- **Today:** worker count, Gradle heap and the emulator limit are fixed defaults or hand-set settings.
- **Proposed:** `server/install.sh` measures CPUs and memory, proposes workers, Gradle heap and how many
  AVDs may run, and saves them to `lna.local.conf` after a `y`.

## G-2: per-job sizing

- **Today:** the box's `gradle.properties` is written once, when the box is first made.
- **Proposed:** `lna-job` sizes each Gradle job (workers, heap) from the current load and available
  memory, and rewrites the box's `gradle.properties` at each box start. On a ZFS SERVER the ARC counts
  as used memory and is missing from `MemAvailable` (seen 2026-12-10: 8.9 GB "used" with nothing
  running), so the measure must add what `/proc/spl/kstat/zfs/arcstats` says can be freed.

## G-3: capacity in `status`

- **Proposed:** `status` prints one capacity line (CPUs, load, available memory, Gradle jobs running and
  allowed, AVDs running and allowed); the CLIENT skill reads it before choosing what to send.

## G-4: concurrent Gradle jobs

- **Today:** one global `gradle` lock: one build at a time on the SERVER, whatever its size.
- **Proposed:** more than one Gradle job at a time when G-2's measure allows, e.g. a build beside an
  AVD test; never two jobs in one project directory.

## G-5: `avd wipe` (decided by the user, 2026-12-11)

- **Asked:** can the SERVER clear the data of an AVD a CLIENT picks, "wipe all data from image". Before,
  only the SERVER's user could (Device Manager's Wipe Data); lna boots every AVD `-read-only`.
- **Chosen by the user** (of: a SERVER-only command, a limited CLIENT job, any AVD, nothing): a CLIENT job
  limited to the AVDs the SERVER's user lists in `LNA_WIPE_AVDS` (none by default).
- **Built:** `avd wipe <avd>` removes the AVD's `snapshots/`, boots it once `-read-only -wipe-data`, cold
  (the emulator resets the data, cache and encryption key images at launch), checks that it boots and
  accepts the SERVER's adb key, and stops it, whatever ends the boot. Refused for an AVD not listed, one
  any emulator runs (lna's state, the holders tool, and `/proc` even with `LNA_HOLD=off`), or one in local
  use. While it boots it is marked `wiping`: no device job, `avd start` or `test` uses it. Each wipe is
  logged in `logs/avd-changes.log` before the launch. `avd list` marks `wipe allowed`; `status` lists them.
- **Added (asked by the user the same day, "using Android Studio tools"):** `avd uninstall <avd> <pkg>`,
  for good, with the emulator and adb: a writable cold boot, `adb uninstall`, a guest `sync`, stop, then
  the AVD's snapshots removed (a quickboot snapshot holds the disk state and would bring the app back).
  Its own list, `LNA_UNINSTALL_AVDS`. `device <avd> uninstall` stays the one for a session; the CLIENT
  skill says when each fits.
  After a wipe the data stays empty: every lna boot of that AVD is a first boot.

## G-6: custom AVDs ordered by a CLIENT (asked by the user, 2026-12-11)

- **Why:** a Claude session sometimes needs its own AVD for a test (an API level, Play Store or not, a
  device profile, more RAM or data, a keyboard), the way sessions make them with `avdmanager` on a
  workstation. The user: the CLIENT must reuse an existing AVD, and the SERVER must say its memory and
  disk up front so nothing runs out later.
- **Built:** `avd list` shows each AVD's image, `device=`, `ram=`, `data=`, `cores=`, `keyboard=`, disk use
  and `needs N MB to run`; `avd start` waits for that much (its RAM + 1 GB, at least `LNA_EMU_MIN_MB`).
  `avd images` lists installed images, downloadable ones for the host's CPU and device profiles.
  `avd create <name> <image> [device=] [ram=] [heap=] [data=] [cores=] [sdcard=] [keyboard=]`: the SDK's
  `android sdk install` for a missing image, `avdmanager` into the AVD folder, the settings in
  `config.ini`. Refused: the same image + device + settings as an existing AVD (reuse it), another CPU's
  image, more than `LNA_AVD_CREATE_MAX` made by CLIENTs, less than `LNA_AVD_MIN_FREE_GB` left. On by
  default (`LNA_AVD_CREATE=on`, the user, 2026-12-11); with `off` the order goes to `~/lna/setup-requests.txt`, which
  `server/install.sh check` lists and `server/install.sh setup` makes after a `y` each (as the
  SERVER's user, recorded for the CLIENT that asked). `avd delete` removes only an AVD made this way,
  by the CLIENT it was made for. Such AVDs may be wiped and changed (`avd wipe`, `avd uninstall`).
- **Not done:** a real run with the SDK's tools (`real-sdk.sh`, `LNA_REAL_CREATE_IMAGE`). Not checked: how
  `android sdk install` treats a system image's license; lna passes no accept flag and answers no prompt
  (stdin is closed), so a license not accepted on the SERVER should make it fail with the tool's words.

## Plan (2026-12-11)

One commit per item, in this order. Every item is tested against the fake SDK only until a CLIENT runs it
on the SERVER; its status then reads "implemented <commit>, not run on the SERVER".

- **L-4:** start adb before the AVD; the boot wait reads the device's adb state, and a device that stays
  `unauthorized` for 2 min ends the start with a REFUSE naming the cause (the guest does not accept the
  SERVER's adb key) and the owner's remedy, instead of 10 silent minutes. Booted means `sys.boot_completed`
  read through an authorised adb. The cause stays unestablished, so L-4 stays open: copied AVDs are
  still blocked until the SERVER's user fixes the AVD (a data wipe changes its files, so lna never does it).
- **L-1:** the box's `gradle.properties` is rewritten at every box start (not only when missing) and names
  every JDK the box can see (`org.gradle.java.installations.paths`; `/usr/lib/jvm` and `/opt` are already
  mounted read-only in the box). `status` lists them with their versions. A toolchain failure prints which
  JDKs the box has. `server/install.sh` offers JDK 17 and 21 from the package manager. No download of a
  JDK by a CLIENT job.
- **L-2:** `LNA_OUT=<dir>` (environment or the CLIENT's `lna.local.conf`): the one-step commands pull into
  `<dir>/<project>/<job-id>/` instead of `<local-dir>/.lna/out/<job-id>/`.
- **L-6:** two fixed actions: `device <avd> clear-outputs` (removes `/sdcard/googletest/test_outputfiles`
  only) and `device <avd> logcat-size <N>[K|M]` (`logcat -G`, 64K..256M).
- **L-5:** `avd start <avd> [gpu=swiftshader_indirect|swiftshader]`; a running AVD asked for another mode is
  refused. `avd list` and `status` show the emulator version (its `source.properties`), each AVD's system
  image and revision, and the GPU mode a running AVD was started with; all read from files.
- **L-3:** `device <avd> install <apk> queryable` (`--force-queryable`, API 30 and newer) for the two
  Orchestrator APKs, and `device <avd> orchestrate <test-pkg>/<runner> [key=value ...]`: lna-job reads
  `pm path androidx.test.services` itself, checks it against a path pattern, and runs
  `CLASSPATH=<path> app_process / androidx.test.services.shellexecutor.ShellMain am instrument -r -w
  -e targetInstrumentation <test-pkg>/<runner> [-e key value ...]
  androidx.test.orchestrator/.AndroidTestOrchestrator`; refused when either package is missing.
- **G-3:** a `capacity:` line in `status` (CPUs, load, available memory counting the freeable ZFS cache,
  Gradle jobs and AVDs running and allowed); the CLIENT skill reads it.
- **G-2:** a Gradle job without `--max-workers` gets one sized from the free CPUs (CPUs minus the load,
  1..`LNA_GRADLE_WORKERS`). The heap is NOT set by lna: a `org.gradle.jvmargs` in the box's user-home
  `gradle.properties` would replace the project's own (Gradle lets the user home win), so memory is
  guarded before a job starts instead (G-4). Available memory adds the ZFS ARC above its minimum.
- **G-1:** `server/install.sh` measures CPUs and memory and, when the settings are not set yet, proposes
  `LNA_GRADLE_WORKERS`, `LNA_MAX_GRADLE`, `LNA_MAX_EMUS`; saved after a `y`.
- **G-4:** `LNA_MAX_GRADLE` (default 1, today's behaviour) Gradle slots instead of the one `gradle` lock,
  plus a per-project lock (never two jobs in one project). A second slot is taken only with
  `LNA_GRADLE_MIN_MB` available. Owner first stays: `hold who gradle` reports only its first match, and
  with two lna builds running that match can be lna's own chain (its "gradle chain pid N in <dir>" names a
  dir under `~/lna/ws/`). lna-job then looks behind it itself: every running Gradle wrapper whose working
  dir is outside `~/lna/ws/` is local use. Everything that read `gradle.owner` (the memory guard, the
  reaper) reads every slot's owner instead. If the box hides the working dir from that check, G-4 is not
  shipped.

### Ran for real from a CLIENT (reported by the first app project's session, 2026-12-11, after the SERVER update; lna-job md5 82d16db5…)

- L-1: `status` lists "jdks the box sees: 17 /usr/lib/jvm/java-17-openjdk-amd64, 21 …". A first build then got past the
  daemon JVM criteria and stopped at configuring a module that needs NDK 28.2.13676358 ("The SDK directory is not
  writable"); `sdk install ndk/28.2.13676358` passed (job beyzfp7if on the CLIENT side), and the same build
  (`:<module>:compileDebugKotlin`) then passed: job 20261211-112245-gradle-193117, 2 m 11 s. Note: `status`'s
  `sdk:` line lists platforms and build-tools only, not the installed NDK.

## P-1: a job whose CLIENT went away blocks on its own output (found 2026-12-12)

The path: `lna-job`'s stdout is a pipe read by `lna-server.py` (`Handler._run`), which writes each line
to the gate's HTTP socket; the gate writes it to `sshd`, which sends it to the CLIENT.

- When the CLIENT disconnects, `_run` catches `BrokenPipeError`, stops reading `proc.stdout` and waits
  in `proc.wait()`, but it never closes that pipe. `lna-job` gets no EPIPE (the read end is still
  open), so once about 64 KB is buffered its next write blocks. Gradle then blocks behind it, and the
  job keeps the Gradle slot, its project lock and any AVD until someone cancels it. `lna-job`'s own
  `out()` switches to /dev/null only on EPIPE, which never comes.
- A link that dies silently (Wi-Fi) is worse: no error for about 15 minutes (TCP retransmission), or
  never while the job is quiet. The CLIENT gives up after about 90 s (`ServerAliveInterval=30`, 3
  misses). The SERVER sets no `ClientAliveInterval`.
- The plain `job` path of `lna-client.sh` does not reattach after a drop. Only `run_and_pull`
  (build, itest, run, shot) polls `jobs` every 20 s by the ACK id.

Not reproduced yet. To reproduce: a chatty build, kill the CLIENT's ssh, then watch `jobs` and the
SERVER's `ps` for a job that stops moving.

Fix, in steps, each tested against the fake SDK first:

1. Smallest: in `_run`, close `proc.stdout` on a client error, or keep draining it, so the job always
   gets EPIPE or room to write.
2. Decouple the job from the connection. `lna-server.py` sends the job's stdout to an append-only file
   per request (an event log, e.g. `~/lna/events/<id>.log`). A drain thread per job means the job
   never writes to a socket. The HTTP handler only follows that file, with a socket write timeout. A
   stalled CLIENT then costs a thread, never a blocked job.
3. Resume: the first line of a stream names its id. A read-only query `events <id> [from=<byte>]`
   (the peer's own ids only) follows the file from an offset until the job's end line. After a drop,
   `lna-client.sh` rediscovers the SERVER and continues from the bytes it already has, so the RESULT
   line and the exit code still arrive. This is a new word that a CLIENT can send: the user decides it.
4. Keepalive: `ServerAliveInterval=15` with `ServerAliveCountMax=4` on the CLIENT. The SERVER needs no
   setting once step 2 is in.

## P-2: "server not found" while the SERVER is up (seen 2026-12-12)

Each call checks the cached address with `ssh-keyscan -4 -T 3`. That timed out several times in a row
on a link that dropped ICMP for a while, although port 22 answered and the same keyscan with `-T 15`
got the pinned key in 2 s. The call then scans the /24 (a few seconds) and ends with exit 3, so every
job step of that minute failed. A minute later the same call worked; a `ping` loop got PONG on the
second try.

Fix options:

- Try the cached address again with a longer `-T` before scanning.
- Or skip the pre-check: `ssh` already verifies the pinned key (`HostKeyAlias`,
  `StrictHostKeyChecking=yes`), so connect straight to the cached address and rediscover only on exit
  255. That saves one TCP connection per call (about 160 ms).
- Measured per call (`ping`): about 870 ms in total, of which the keyscan is about 160 ms; the rest is
  the ssh handshake, the gate's and `lna-job`'s Python start-up and the HTTP hop. Reusing the
  connection (`ControlMaster=auto`, `ControlPersist=60`, socket in `~/.cache/lna/`, 0700) would make
  quick calls about 0.1 s. A dead master must not hang new calls: `ssh -O check` first, a short
  `ServerAliveInterval`.
- Done 2026-12-12 (plan step 3): queries and quick device actions share one connection
  (`ControlMaster=auto`, `ControlPersist=60`, `~/.cache/lna/cm/`, 0700; `LNA_SSH_REUSE=0` turns it off).
  Long requests get their own connection, because sshd's `MaxSessions` (10 by default) caps the
  sessions on one. A session the shared connection refuses never reached the SERVER, so it is sent
  once more on its own connection. A live shared connection skips the key check, since its key was
  checked when it opened. Measured for real, CLIENT to the SERVER (the gate answering DOWN, so the
  time is the transport alone): about 700 ms a call without sharing, 220-280 ms with it.

## P-3: `org.gradle.java.home` pinned to a CLIENT path (seen 2026-12-12)

An app project's `gradle.properties` sets `org.gradle.java.home=/usr/lib/jvm/<a JDK folder>`, a folder
the SERVER does not have (its JDK 17 is elsewhere). The build stops at once: "Value '…' given for
org.gradle.java.home Gradle property is invalid". With that line commented out in a copy, the same
project got to configuration and then needed an NDK the SERVER lacks; a build names that NDK and never
installs it (decision 8). Options for the user:

- (a) Refuse with a clear line that names the pinned path and the SERVER's JDKs (`status`), so the
  CLIENT session drops the line or passes a property.
- (b) Pass `-Dorg.gradle.java.home=<the SERVER's JDK of the same major version>`. A `-D` on the
  command line wins over the project file. This changes what the project asked for, so it would be
  said in the job's output.
- **Done (2026-12-12):** (b), said in a `java home:` line, the project's files unchanged; the version comes
  from the path (`java-17-openjdk-amd64`, `jdk-21.0.2`, `jdk1.8.0_301`, `temurin-17.jdk/Contents/Home`).
  Where the SERVER has no JDK of that version, or the path names none: (a), and a missing version is
  written down for the SERVER's user (`server/install.sh setup`). Tested against a fake SDK only: one real
  Gradle run with a restored pin is still to do.

## P-4: `sdk list <filter>` hides what is installed (seen 2026-12-12)

`sdk list ndk` kept only the lines that hold the filter, so the SDK tool's section headers (installed,
available) were gone, and a package that was only available looked the same as an installed one. A
CLIENT session took an NDK for installed that was not; `status` was right (it lists complete packages
only). Proposed: keep the section headers in a filtered list, or mark each line installed or
available.
- **Fixed (2026-12-12):** `sdk list [filter]` keeps the tool's headings ("Installed packages:", "Available
  packages:"; "none matching" when a heading has no line), marks an installed package that is not
  complete in the SDK, and cuts a long answer at whole lines with a note (installed first, the newest
  available kept). Fake SDK only.

## P-5: a build silent for hours at configuration (seen once, 2026-12-12)

An app project's first build on the SERVER printed "Calculating task graph" and then nothing, for
about 7 hours, until its record was closed as aborted (exit 130). It started during the night's network
trouble (P-2), while its CLIENT had lost the SERVER. Whether the CLIENT's `cancel` reached the SERVER is
not known. (Its log had no RESULT line, but no job log had one then: `job_end` closed the log before it
wrote that line; fixed 2026-12-12.) The next build of the same project, the same morning, went
through configuration in minutes (a first run, downloading for minutes; free disk dropped about 1 GB a
minute) and passed. Not established: a download hanging on a dead connection, or something else. If it
comes back: what the box's Gradle does then (thread dump, open connections), before cancelling.

The 45 min cap (`LNA_GRADLE_MAX_MIN`) did not stop it. A likely reason, not proven: that build ran on
code from before the event files (A-1 step 2), where `lna-job` wrote its output to a pipe nobody read
once the CLIENT was gone (P-1). A write that blocks there is not covered by the cap, which was kept by
the socket's receive timeout. Since 2026-12-12 a backstop alarm (the cap plus 60 s) stops the build
wherever `lna-job` waits, and without the sandbox the cap stops a command that prints nothing (it was
checked only when a line arrived). Fake SDK only.

## A-1: the user's architecture proposals, analysed (2026-12-12)

The user proposed: optimize the SERVER architecture so the request pipe does not hang; CQRS on the
SERVER; more multithreading; more SOLID sub tools; more tools on their own ports that talk only inside
the SERVER. Findings, from the code as it is:

- **The hang is P-1 and P-2, not a lack of threads or services.** `lna-server.py` is already a
  `ThreadingHTTPServer` (one thread per request). Every job is its own `lna-job` process, started in
  its own session. No query waits behind a command in the server: only `lna-job`'s own locks (Gradle
  slots, AVDs, SDK) make commands wait, and they should. The failures seen were the network check
  (P-2) and, by reading, a pipe nobody drains (P-1).
- **CQRS: take its core, not its machinery.** The core: a command (gradle, test, avd start, device
  action) gets an id at once and runs detached from the connection, writing events to its own log. A
  query (status, jobs, log, events) only reads. That is P-1's fix, steps 2 and 3. A separate write
  and read model with projections and buses would add code with nothing to project: the read model
  already exists as files (`jobs/*.json`, `logs/`, `emus/`).
- **Multithreading: where it helps, and where it does not.** It helps in one place: a drain thread
  per job (`stream_job` already does this for the AVD's own output). It does not help to run jobs as
  threads in one process. Jobs stay processes, because a process can be killed as a group, is capped
  by its own limits and crashes alone; a thread has none of that (and the GIL serializes Python
  threads).
- **SOLID sub tools: worth doing in steps, as modules behind one dispatcher.** `lna-job` is one file
  of about 2,460 lines: settings, JDKs, SDK, box, Gradle, AVD life cycle, device actions, status and
  job records. One syntax error stops every job, and a review has to read the whole file. Split it into
  a package (e.g. `server/lna/`: conf, joblog/events, locks, jdk, sdk, box, gradle, avd, device,
  status), one module per step, behaviour unchanged, the smoke test green after each step, then one
  real run on the SERVER. Keep one entry point and one allowlist: no sub tool may be reachable on its
  own. That is the security model ("only the jobs lna-job knows run"). `help` would report the commit
  instead of one file's md5. Plain modules and functions, stdlib only; no interfaces or injection
  frameworks.
- **Tools on their own ports inside the SERVER: not recommended as TCP ports.**
  - Every 127.0.0.1 port can be reached by every account and process on the SERVER, including a
    CLIENT's Gradle build in its box: the box shares the network, see S-1, where a build reached the
    SERVER's adb on 127.0.0.1:5037. Each port would be one more surface open to code a CLIENT sends,
    and each would need its own token and checks.
  - Where a separate local service is really wanted, use a Unix socket in a 0700 folder: file
    permissions, the caller's uid from the kernel, and invisible to a box that does not mount it.
    `lna-boxd` already works this way.
  - More services also mean more processes to start, stop, watch and update together, and more ways
    to fail half-way, on one machine whose limits are its RAM and CPUs. More internal hops would also
    need P-1's decoupling at every hop.
  - Separate processes that are already justified, each with a life longer than a request: `lna-boxd`
    (one per CLIENT), the AVDs, the reaper. A possible next one is a device supervisor that owns adb
    (it would also narrow S-1); the lock files do that job today.

Plan, in order; each step is the user's to approve, then tested against the fake SDK; deploying stays
the user's:

1. P-1 step 1 (close or drain the pipe) and P-2 (retry the cached address; optionally no keyscan
   pre-check). Small; the hang and the false "not found" go away.
2. P-1 steps 2 to 4: an event log per job, the `events <id> [from=]` query, resume in
   `lna-client.sh`, keepalive. Smoke tests: drop the stream mid-job, resume, the same RESULT and exit
   code.
3. Optional: connection reuse (ControlMaster), measured before and after.
4. Split `lna-job` into modules, one per step, with the dispatcher and allowlist unchanged.
   Done 2026-12-12 as one generated move: the package `server/lna_job/` (14 modules); every reference
   to another module's name is written `<module>.<name>`. Checked: the smoke test (238 checks, the
   same list), the outputs of 16 requests in a fixed fake setup (byte for byte the same, except the
   md5, which now covers every module), and the pipe, client and install tests.
5. Only if a need shows up: a local service on a Unix socket (not a TCP port), e.g. a device
   supervisor.
   Checked 2026-12-12, after steps 1-4: no need showed up.
   - The hang needed a file per command, not a service; commands now outlive a restart of
     lna-server without one.
   - The one candidate left is a device supervisor, the only process that talks to adb, on a Unix
     socket. It would narrow S-1 only if lna's adb server left 127.0.0.1:5037. The SERVER's owner's own
     tools share that adb server, so this waits for the user's decision on S-1.

## L-14 to L-20: found by an app project's session, 2026-12-14 and 2026-12-15

The SERVER ran commit 9698697 (`lna-job` md5 3d9f99c3c6af30e649ea24915ad5cdea). The quotes are from the
session's own runs, with its AVD, project, package and job names replaced by `<avd>`, `<project>`,
`<package>` and `<job-id>`.

## L-14: an AVD stuck on "a snapshot operation is pending"

`avd start <avd>`, twice, on an AVD that had run jobs the day before:

```
REFUSE avd <avd> did not start: the emulator exited (code 1): A snapshot operation for '<avd>' is
pending and timeout has expired. Exiting...; log: …/logs/emu-<avd>.log
```

The emulator's log has `WARNING | Downloaded protobuf file is corrupt.` before that `FATAL` line.
`avd start` already boots cold (`-no-snapshot-save -no-snapshot-load`, `server/lna_job/emu.py:338-340`)
and the emulator still exits, so what is left is not a snapshot lna would load but an operation the
emulator recorded as pending in the AVD's folder. `avd list` did not mark the AVD `wipe allowed`, so
`avd wipe` was not open to the CLIENT, and no other command a CLIENT runs touches the AVD's folder.

Blocks every job on that AVD. Workaround used: `avd create` of a second AVD of the same image and
device, and a first boot of it; the broken AVD was left to the SERVER's user.

Proposed:
- (a) `avd start` recognises this exit and refuses with the next step by name, not only the
  emulator's line.
- (b) When no emulator runs that AVD (the holders check knows), `avd start` clears the stale
  pending-operation state and retries once, writing it in `logs/avd-changes.log`.

To confirm: which file holds the pending operation, and what left it (an emulator stopped in the
middle of a snapshot operation is likely; the stop itself was not seen). Whether `avd wipe`, which
removes `snapshots/` (`server/lna_job/avds.py:40-45`), would have cleared it: the pending state may
not live there.

## L-15: a new AVD's first boot shows a "not responding" dialog

After `avd create <avd> system-images/android-35/google_apis/x86_64 device=pixel_4 ram=3072` and
`avd start <avd>`, the focused window was:

```
mCurrentFocus=Window{… u0 Application Not Responding: com.google.android.googlesdksetup}
```

The dialog sits over the app under test, so a test that needs the screen fails or waits. The session
cleared it with three device commands:

```
lna-client.sh device <avd> shell am force-stop com.google.android.googlesdksetup
lna-client.sh device <avd> shell pm disable-user com.google.android.googlesdksetup
lna-client.sh device <avd> key KEYCODE_BACK
```

The answer was `Package com.google.android.googlesdksetup new state: disabled-user`, and then the
launcher had focus. The AVD boots `-read-only`, so this lasts one session and is needed again at every
start. Nothing in lna handles it.

Proposed:
- (a) In a boot that writes the AVD's data (as `avd uninstall` does), disable the package for good,
  and say so in the report and in `logs/avd-changes.log`. Do it when `avd create` makes the AVD, or as
  a job of its own.
- (b) `avd start` checks the focused window once the boot settles, and names an "Application Not
  Responding" window in its answer, so a CLIENT does not get a screen with a dialog on it unwarned.

To confirm: whether other `google_apis` images ship the same package.

## L-16: `tests=` counts only the test tasks that ran

`test_summary` adds up the `TEST-*.xml` files written since the job started
(`server/lna_job/gradle.py:134-150`). A test task that Gradle finds up to date writes no new file, so
its tests are not counted. Three gate runs of one project in one evening, in this order:

```
RESULT 20261214-205453-gradle-1871564 pass exit=0 2077s tests=6707 failed=0
RESULT 20261214-213611-gradle-356593 pass exit=0 1659s tests=5555 failed=0
RESULT 20261214-221252-gradle-3129699 pass exit=0 2202s tests=6772 failed=0
```

The middle one looked like 1,200 tests lost. In fact the test tasks of modules that had not changed
were up to date. The only way to get the whole count was `--rerun-tasks`, a full run of 32 min:
`RESULT 20261215-030719-gradle-1142724 pass exit=0 1943s tests=6775 failed=0`. `tests=` is printed only when it is not
zero (`gradle.py:354`), so a job whose test tasks were all up to date has no count at all, the same as
a job with no tests.

Proposed: report the up-to-date test tasks as a number of their own, e.g.
`tests=5555 (+1220 in up-to-date tasks, not run)`, or at least `tests=0 (all up to date)`. Those tasks'
XML files are still in their build folders, but a folder can also hold files of tests since removed,
so counting them needs the task list of this job (a `--console=plain` task line per task, or an init
script that records the test tasks).

To confirm: how the job learns its test tasks without a second Gradle call.

## L-17: a job's own APK installs from `_out/` without a round trip

A docs gap, found by reading. `device <avd> install` takes any workspace path, `_out/<job-id>/…`
included (`server/lna_job/devices.py:162-168`, `jobio.ws_file`), but the skill's example names only a
project build folder (`client/skills/lna-android-remote/SKILL.md:147`). Its cost showed in one
session: the direct form was refused by a check of the CLIENT project's own (not lna's), and the
session pulled `_out/<job-id>` to the CLIENT and ran the one-step `install <avd> <app>.apk <test>.apk`,
which uploads them to `_in/` again. That is about 15 MB down and up for files already on the SERVER.

Proposed: an example line in the skill, e.g.
`lna-client.sh device <avd> install _out/<job-id>/<project>/<module>/build/outputs/apk/<variant>/<name>.apk`,
and the words "a job's outputs install from here: no pull needed".

## L-18: reinstalling over another key's app, and uninstalling what is not there

`install <avd> <app>.apk <test>.apk` on an AVD that held the app from a build signed with another key:

```
Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: Existing package <package> signatures do not match newer version; ignoring!]
RESULT device install fail exit=1
```

Seen four times in two days. One of them was at the end of an `itest`, after its full build, which then
had to run again. The fix each time was `device <avd> uninstall <package>` for both packages, then the
install again. And `device … uninstall` of a package that is not installed is itself a failure:

```
Failure [DELETE_FAILED_INTERNAL_ERROR]
RESULT device uninstall fail exit=1
```

So a script that uninstalls first, to be safe, fails when there was nothing to remove. The skill
already gives `device <avd> uninstall` as the usual session uninstall, and `avd uninstall` only for an
app stored in the AVD (`client/skills/lna-android-remote/SKILL.md:200-207`). What is missing is a
one-step replace, inside `itest` too, and an uninstall that does not fail when there is nothing to
remove.

Proposed:
- (a) A word `replace` for `device <avd> install`, `install` and `itest`: on
  `INSTALL_FAILED_UPDATE_INCOMPATIBLE`, uninstall that package for this session (the AVD boots
  `-read-only`, so the stored app is back after `avd stop`), install once more, and say so.
- (b) `device … uninstall` of a package that `pm list packages` does not list answers `pass`, with
  "not installed".

## L-19: an AVD that stopped under a running job does not say why

An instrumented run of about 3 min ended:

```
device logs: none (no AVD of lna runs as emulator-5554 (any more): it stopped; avd start it again)
RESULT <job-id> fail exit=255 tests=0 failed=0 skipped=0
```

The emulator's log ended with `Failed to bind to texture: invalid color buffer` lines and then
`lna-emud: the emulator exited 0`. It was not the idle stop, with the default `LNA_EMU_IDLE_MIN` of 60 min:
the run's `device` call touched the AVD when it started (`server/lna_job/emu.py:468`). Nor another
CLIENT's `avd stop`, which is refused for an AVD of another CLIENT (`server/lna_job/emu.py:436-437`).
Open: another session of the same CLIENT, the SERVER's user, or the emulator ending by itself. The refusal (`server/lna_job/emu.py:221`) names no cause, and the reaper writes
"reaped idle emulator" only to lna-server's own output (`server/lna_job/jobs.py:61`). The run was lost
and its cause not found.

Proposed: whatever stops an AVD writes the reason into its state before it goes: idle at a given
time, `avd stop` by a given CLIENT, the SERVER's user, or the emulator's own exit code. A refusal for
a stopped AVD then quotes that reason.

## L-20: `fail exit=0` on an instrumented RESULT

```
RESULT <job-id> fail exit=0 tests=2 failed=1
```

The verdict is right. But `exit=` is the exit code of `adb shell am instrument`
(`server/lna_job/devices.py:239`), which is 0 whether the tests fail or not. A reader, or a filter that
looks for `exit=0`, takes it for a pass.

Proposed: call it `adb_exit=` on instrumented results, or leave it out where the verdict comes from
the test results.
