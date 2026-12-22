# The reference app

A small, neutral Android app (`org.example.lskref`, one activity, one line of text) whose tests check the AVD and
the machine they run on, not the app. It is the reference suite of ROADMAP Step 0.2: run from a CLIENT against the
SERVER, in three cases, and once on a CLIENT's own AVD. A SERVER whose results a CLIENT can trust gives the same
verdicts as the CLIENT's own AVD, three runs out of three.

## What each test checks, and why

Each instrumented test is a class of its own, so a failure names its cause. Each one checks something that made
instrumented tests fail on a SERVER in real use, for reasons that were not the app's.

| Test | Checks | Why |
|---|---|---|
| `NetworkTest` | The guest's default network is VALIDATED (within 30 s), `connectivitycheck.gstatic.com` resolves (10 s), and an HTTPS GET of its `/generate_204` answers 204 (15 s, with Java's default proxy selector, as an app's request). All three run; the failure names each one that failed. | An AVD had no default network ("Active default network: none"), so every test that waits for an app that needs the network timed out. |
| `ScreenshotTest` | 50 `UiAutomation.takeScreenshot()` calls in a row over the app, none null. The failure gives the count of nulls and the first index. It retries nothing: it measures the nulls. | `takeScreenshot()` returned null, and every test that captures the screen failed. The platform waits 1 s for a capture (in `am instrument`'s shell process); in a guest under CPU pressure that wait ran out, most often at a run's first, cold capture. Not a GPU mode. |
| `StartTimeTest` | `ActivityScenario.launch` reaches RESUMED within 10 s. The test runs in the app's process, so this is an activity start, not a cold process start. | On a loaded host, apps started too slowly for the tests' start-up waits. |
| `NoDialogTest` | Within 5 s of the launch, the window with the focus is the app's. The failure names the window that has it (title, package, type) and lists the others. | Under load, "not responding" dialogs of System UI and the launcher covered the app and took the taps the tests sent. |
| `RobolectricTest` (unit test, `testDebugUnitTest`) | A Robolectric test on SDK 34. Robolectric fetches the android-all jar for SDK 34 from Maven Central into `~/.m2` the first time. | A test JVM that Gradle forks in a SERVER box did not have the box's proxy, so every Robolectric test failed (ROADMAP Step 2.6). |

Each instrumented test reports what it measured before it asserts anything, so a failed run still has its figures:
`validated_ms`, `dns_ms`, `https_ms` (-1 for a step that failed), `null_shots`, `shots_ms`, `resumed_ms` and
`focus_ms`. Each one is written twice: as an instrumentation status line (`INSTRUMENTATION_STATUS:
lskref.<Class>.<key>=<value>`) and as a logcat line with the tag `LskRef`.

The Robolectric test proves the fetch only while that `~/.m2` lacks the jar. After its first pass, it reads the jar
from there and needs no network. On the SERVER, a CLIENT's box keeps the jar in
`~/lsk/box/<client>/home/.m2/repository/org/robolectric/android-all-instrumented/`. To check the fetch again, the
SERVER's user removes the SDK 34 folder there. SDK 34 runs on JDK 17, the oldest JDK a box may have.

Debug builds also have `BlockActivity` (`app/src/debug/`), which no test starts: a screen whose main thread stops
answering for 120 s (its extra `block_s`) from one second after it shows, so that a key sent to it raises the system's "isn't responding"
dialog. Only the local stack's real check (`server/tests/local-stack.sh real-check itest`) starts it, to test
`device <avd> dismiss-dialogs`; `device <avd> stop-app org.example.lskref` ends the block.

## Running the suite

On a CLIENT (`--help` says everything):

```
server/tests/reference-suite.sh server --avd <avd> --avd2 <another avd>             # the three cases, once each
server/tests/reference-suite.sh server --avd <avd> --avd2 <another avd> --runs 3    # three runs of each
server/tests/reference-suite.sh local                                               # this CLIENT's own running AVD
server/tests/reference-suite.sh server --avd <avd> --avd2 <another avd> --dry-run   # what it would send
```

- **server** first keeps the SERVER's commit (`help | tail -1`) and `status` with the results, builds both APKs and
  runs the unit test on the SERVER. Then it runs the cases (`--cases` picks some), each installing both APKs with
  `replace` first:
  - **idle:** one AVD.
  - **build:** the same AVD while a build of this app runs beside it, with `--rerun-tasks`, until the last class
    ends.
  - **two:** both AVDs at once.

  Each test class is one `device <avd> instrument … class=<class>` job, not an `itest`. An `itest` holds a Gradle
  slot, and a SERVER often has one: a build could not run beside it, and two `itest`s would run one after the other.
  Pick the AVDs from `lsk-client.sh avd list` (CLIENT); `--avd2` is needed only for **two**. The suite boots them
  read-only and stops at the end the ones it booted (`--keep-avds` leaves them running). `LSK_CLIENT` names the
  `lsk-client.sh` it runs, if not the one on `PATH`.
- **local** runs Gradle's `testDebugUnitTest` and `connectedDebugAndroidTest` on this CLIENT, on the one device adb
  lists (or `--serial`). It refuses while the holders tool, where it is installed, shows that AVD held or used by
  another session. `LSK_REF_GRADLE` names the command that runs Gradle, if this machine wraps builds.
- Each case and test class prints one `VERDICT` line, with its figures and the first line of a failure. The lines are
  also kept in `<out>/verdicts.tsv`, beside every job's pulled results. The run ends with one line per class over all
  cases.
- It reaches the real SERVER and drives AVDs, so no test suite runs it: a person (or their session) starts it.

## Building it by hand

CLIENT, in this folder, with JDK 17 or newer and the SDK in `ANDROID_HOME` or `local.properties` (git ignores it):

```
./gradlew --console=plain assembleDebug assembleDebugAndroidTest testDebugUnitTest
```

Versions: Gradle 9.7.1 (the wrapper checks its checksum), AGP 9.3.3 with its built-in Kotlin at 2.4.20,
`compileSdk` and `targetSdk` 36, `minSdk` 26. Tests use only AndroidX Test (runner and core 1.7.0, ext.junit
1.3.0), JUnit 4.13.2 and Robolectric 4.17. The app itself has no dependencies.
