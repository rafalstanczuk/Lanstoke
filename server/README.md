# The Lanstoke SERVER

A background server that runs **named Android jobs** (Gradle builds, AVD e2e tests, device
actions) for CLIENT machines on the LAN. CLIENTs connect over SSH; everything in this folder runs on
the SERVER.

What runs here, with the defaults (sandbox on, `LSK_NETWORK=own`). Each arrow below `lsk-job` starts
the next process:

```mermaid
flowchart TB
  cl["CLIENT"] -->|"SSH, pinned host key"| sshd["sshd :22"]
  sshd -->|"forced command"| gate["lsk-ssh-gate"]
  gate -->|"127.0.0.1:8765, token"| srv["lsk-server.py"]
  srv -->|"argv, no shell"| job["lsk-job"]
  subgraph BOX["the CLIENT's box"]
    direction TB
    bn["lsk-netd"] --> bb["bwrap"] --> boxd["lsk-boxd"] --> gr["Gradle daemon"]
  end
  subgraph EMU["each AVD"]
    direction TB
    an["lsk-netd"] --> ab["bwrap"] --> emud["lsk-emud"] --> av["the AVD"]
  end
  job --> BOX
  job --> EMU
```

| file | role |
|---|---|
| `install.sh` | set up, `update`, `check`, `clean`, `add-peer`, `remove-peer`, `setup` (see the top README) |
| `lsk-server.sh` | control: `start` `stop` `restart` `status` `where` `logs` `fg` `token` `keys` `peers` `add-key` `del-key` |
| `lsk-server.py` | the server. Listens on 127.0.0.1:8765 by default. Logs every request |
| `lsk-ssh-gate` | forced command for CLIENT keys; forwards to the server, refuses if it is stopped |
| `lsk-job` | the only thing that runs jobs. Fixed allowlist, `flock` locks, `timeout` caps |
| `lsk-boxd` | each CLIENT's bubblewrap sandbox ("box"), where Gradle runs |
| `lsk-netd` | the filter of a box's or AVD's network of its own (`LSK_NETWORK=own`): an HTTP proxy and a DNS relay on UNIX sockets, to public IPv4 addresses only |
| `lsk-emud` | runs in an AVD's network namespace: its own adb server, the relays to `lsk-netd`, the console words Lanstoke sends (`kill`, `finger`) |
| `tools/hold` | the holders tool for the local-use check; `install.sh` installs it if none is there |

## Fast setup (SERVER)

1. **SERVER:** the Android SDK with Platform-Tools, the Emulator and the Command-line Tools (latest)
   (Android Studio's SDK Manager, or the command-line tools); AVDs made here, or ordered by CLIENTs.
2. **SERVER:** in the clone, `server/install.sh`; answer its questions. It adds this account to the
   `kvm` group when it is not in it (`sudo usermod -aG kvm $USER`, after a `y`): log in again after
   that, then `server/lsk-server.sh restart`. It also checks the Command-line Tools (`android`,
   `avdmanager`): without them CLIENTs cannot use `sdk install`, `avd images` or `avd create`, and it
   prints how to install or update them.
3. **Copy** `keys/servers/<server>.pub` to each CLIENT's clone (`keys/servers/`).
4. **Copy** each CLIENT's `keys/peers/<client>.pub` here (`keys/peers/`), then **SERVER:**
   `server/install.sh` and type `y` for it.
5. **SERVER:** `server/install.sh check`: every step, nothing changed.

The CLIENT side: [../client/CLIENT-SETUP.md](../client/CLIENT-SETUP.md). Both sides in one page:
the top [README.md](../README.md), Fast setup.

## Set up, update, remove

All on the SERVER, in the clone:

```
server/install.sh                 # set up or repair; asks before every change
server/install.sh update          # git pull --ff-only, then set up again; restarts the server if the code changed
                                  # (with LSK_REMOTE_UPDATE=on a CLIENT may also ask for the pull: the job update)
server/install.sh check           # report only
server/install.sh clean           # list what Lanstoke set up here; clean --apply removes it
server/install.sh setup           # make the AVDs CLIENTs ordered while avd create is off; a y for each
```

The installer checks `python3`, `git`, `ssh`, `sshd`, `rsync` with `/usr/bin/rrsync`, `bwrap`, `jq`,
`pgrep` and `ip`, and offers to install what is missing. It picks the JDK (17 or newer) Gradle runs on
in the box and saves it as `LSK_JAVA_HOME`: the one already saved, else `JAVA_HOME`'s, else
`/usr/bin/java`'s, else the oldest 17+ under `/usr/lib/jvm` or `/opt` (Gradle before 8.5 does not start
on Java 21); with none, it offers `openjdk-17-jdk-headless`. A JDK outside `/usr` and `/opt` (one in
your home folder) is used only after your `y`: the box then mounts that one folder read-only, never the
home folder itself, `~/.ssh` or `~/lsk`. It also offers JDK 17 and 21 when no JDK the box sees has them:
a CLIENT project that pins its Gradle daemon or toolchain to a JDK builds only if the box sees that JDK. It asks for the Android SDK folder (with `platform-tools/adb`
and `emulator/emulator`) and the AVD folder (with `<name>.ini` files). Once, while `lsk.local.conf`
has no sizing yet, it measures the CPUs and memory and proposes `LSK_GRADLE_WORKERS` (all CPUs but one) and
`LSK_MAX_EMUS` (about 4 GB per AVD after 6 GB for your own use) and `LSK_MAX_GRADLE` (2 from 8 CPUs and
24 GB, else 1), saved after a `y`; a setting already in the file is never proposed again. It starts the server and
prints what a CLIENT needs: the SERVER's name, address, account and host-key fingerprint.

The server does not start at boot: after a reboot run `server/install.sh` (or
`server/lsk-server.sh start`). `lsk-server.sh logs` follows `~/lsk/logs/server.log`, an update included:
a viewer already open shows `UPDATE` lines (who, from which commit to which, the restart or the way back),
the stop and the new lsk-server, and keeps following. `logs/updates.log` keeps the updates alone.

From a CLIENT, `lsk-client.sh help | tail -1` prints `lsk-server commit <hash>`: the commit the
SERVER runs (`-dirty` = files changed there). A running box keeps its old mounts and its old
`lsk-boxd` until it stops (`lsk-client.sh box stop`, or 30 min idle).

## Logs: where every error ends up

All on the SERVER, under `~/lsk/logs/` (`LSK_HOME/logs`):

| file | what is in it |
|---|---|
| `errors.log` | **every refusal, failure and crash**, one entry each: time, who wrote it (`lsk-job`, `lsk-server`, `lsk-ssh-gate`), the kind (`REFUSE`, `FAIL`, `ERROR`, `CANCEL`, `DENY`, `DOWN`, `JOB`, `SYNC`, `AVD`: an emulator Lanstoke started that ended with no stop from Lanstoke, with its exit code and last errors), the CLIENT, the job's words, the message; under it, indented, a failed job's last 40 lines or a crash's full traceback. Past 5 MB it moves to `errors.log.1` |
| `server.log` | every request: who, which job, its exit code and last line; why the server stopped |
| `server.out` | the server process's own output (a crash at start) |
| `../events/<stream-id>.log` | a command's whole answer as it went out (`lsk-server.py` makes the file its stdout; `.json` beside it: who, the words, pid, exit code); kept 3 days |
| `<job-id>.log` | a Gradle, test or device job's whole output (also `_out/<id>/job.log` in the CLIENT's workspace, and `errors.txt` with the build errors) |
| `emu-<avd>.log` | an emulator's own log: why an AVD would not boot |
| `net-box-<client>.log`, `net-avd-<avd>.log` | a box's or AVD's network of its own: when it came up and went down, each address it reached (`OK`) or was refused (`REFUSED`: this host, the LAN, IPv6), one line per address and verdict every 10 minutes |
| `avd-changes.log` | each `avd wipe`, `avd uninstall`, `avd create`, `avd delete`, before it is done |
| `install.log` | each `server/install.sh` run but `check`: its commit, every line it printed, each question and the answer typed |

`server/lsk-server.sh errors [n]` prints the last entries of `errors.log`; `status` (also from a
CLIENT) counts the last day's by kind, and `server/install.sh check` the last week's, warning when a
crash is among them. `~/lsk/setup-requests.txt` holds what CLIENTs asked for that only the SERVER's
user sets up (`server/install.sh setup`). On a CLIENT, `client/install.sh` keeps its own runs in
`~/.cache/lsk/install.log`; an `ERROR lsk-job …` line there means the SERVER crashed on that job
(`lsk-client.sh` exits 1) and logged the traceback.

## CLIENT keys

A CLIENT key reaches this machine only as a line in `~/.ssh/authorized_keys` like:

```
command="<clone>/server/lsk-ssh-gate <client>",restrict,from="<lan>/24" ssh-ed25519 AAAA… lsk:<client>
```

`restrict` forbids a shell, port forwarding and agent forwarding; the forced command runs Lanstoke jobs
only; `from=` admits the SERVER's current LAN only (VM and container bridges are left out).
`server/install.sh` adds such a line only after you type `y` at this machine: for each
`keys/peers/<client>.pub` in this clone (git ignores `keys/`, so such a file is one you copied in from
a CLIENT), or for a key line pasted to `server/install.sh add-peer <client>`. It also writes this
SERVER's public host key to `keys/servers/<server>.pub`, the file each CLIENT's clone needs a copy of. A changed key shows the old and the new fingerprint. It also offers to update the lines
when the clone moved or the LAN changed. `server/install.sh remove-peer <client>` revokes one.

All three limits were tested: a CLIENT key asking for `ping; id`, an interactive shell or a `-L`
port forward is refused.

**Changing IPs (DHCP):** CLIENTs find the SERVER by its host key, through the last address that
worked, `<server>.local` (mDNS), `--addr <ip>`, or a LAN scan. A CLIENT's own IP can change freely
inside the SERVER's /24. If the network itself changes (another router), run `server/install.sh`.

## Jobs

Queries (`ping`, `help`, `status`, `projects`, `jobs`, `log`, `events`, `avd list|images|log`,
`sdk list`) only read; their answer comes straight from `lsk-job`. Every other request is a command:
`lsk-server.py` gives it its own event file in `~/lsk/events/` as stdout and sends that file as it
grows. A CLIENT that goes away, a dead link or a restart of `lsk-server` (an update) never blocks a
command or loses its output. `lsk-client.sh` asks for the rest (`events`) once the SERVER answers again.
A reader that stops taking the answer is let go: by `lsk-server.py` after `LSK_WRITE_TIMEOUT` seconds
(120, its environment), by `lsk-ssh-gate` after `LSK_GATE_STALL_S` (300, `lsk.local.conf`).

```mermaid
sequenceDiagram
  participant C as CLIENT
  participant G as lsk-ssh-gate
  participant S as lsk-server.py
  participant J as lsk-job
  C->>G: stream gradle myapp assembleDebug
  G->>S: the words
  S->>J: run, its output into an event file
  S-->>G: STREAM id, the file as it grows
  G-->>C: passed on
  Note over C,J: the link drops, the job runs on
  C->>G: events id from=bytes
  G->>S: events
  S-->>G: the rest, then END id exit=n
  G-->>C: passed on
```

| request | does | lock |
|---|---|---|
| `ping` | `PONG <server> <time> peer=<you>` | none |
| `help` | the job list, the md5 of `lsk-job` and its modules in `lsk_job/`, and `lsk-server commit <hash>` | none |
| `status` | a `capacity:` line (CPUs, load, available memory, Gradle jobs and emulators running and allowed, and `can start now: gradle <n>, emulators <n>`: how many of each would start without waiting, from the free slots, the memory each needs, both counted from the same memory, and this host's own Gradle use, with the reason that limits each), load, memory, SDK (platforms, build-tools, NDK, CMake, and whether the Command-line Tools `android` and `avdmanager` are there), the `java:` line (the JDK Gradle runs on, and whether the box mounts it), the JDKs the box sees, AVDs, the `avd create:` line (on or off, AVDs made by CLIENTs, disk free for the SDK and the AVD folder), running emulators, your box, locks, whether local use is checked | none |
| `events <stream-id> [from=<byte>]` | the rest of a command's answer, from a byte on, until the command ends; then `END <stream-id> exit=<n>`. Served by `lsk-server.py` itself, from `~/lsk/events/`, for the asking CLIENT's own streams; `lsk-client.sh` sends it after a dropped connection | none |
| `projects` / `jobs` / `log <job-id> [n]` / `cancel <job-id>` | your pushed projects and when each push ended (`lsk-ssh-gate` dates it in `~/lsk/pushed/<client>/`) / recent jobs / a job's log / stop a job of yours: its Gradle command is stopped at once, even a quiet one, before its Gradle slot is free | none |
| `gradle <project> <tasks/flags...>` | Gradle in your box, on the copy you pushed; only listed flags; `LSK_GRADLE_MAX_MIN` (45) min cap. Without `--max-workers`, the job gets the CPUs the load leaves free when it starts (1..`LSK_GRADLE_WORKERS`). `env=<NAME>=<value>` (up to 16) sets an environment variable for the build and its JVM tests; never a name the box sets (`HOME`, `PATH`, `TMPDIR`, `LANG`, …) or one starting `LD_`, `GRADLE_`, `ANDROID_`, `ADB_`, `JAVA_`, `JDK_`, `LSK_`, nor the JVM option variables | the project + a Gradle slot |
| `test <project> <avd> [install=replace] [tasks/flags...]` | starts or reuses the AVD, then Gradle (default `connectedDebugAndroidTest`); `install=replace`: an app on the AVD signed with another key is uninstalled for the session and the test run once more (at most twice) | the project + a Gradle slot + the AVD |
| `avd list` / `avd start <avd> [gpu=swiftshader_indirect\|swiftshader]` / `avd stop <avd>` | the emulator's version and each AVD's system image and revision, its `device=`, `ram=`, `data=`, `cores=`, `keyboard=`, its disk use and the memory it needs to run (its RAM + 1 GB, at least `LSK_EMU_MIN_MB`; `avd start` waits for that much) / boot headless and cold with `-read-only -no-snapshot-load -no-snapshot-save` (the AVD's disk images and snapshots stay unchanged; the emulator still rewrites `initrd`, its `.ini` and launch files, the modem simulator's state and `pstore` in the AVD folder, as every boot does), software GPU `swiftshader_indirect` unless asked (a running AVD asked for another mode is refused) / stop | the AVD |
| `avd wipe <avd>` | resets a stopped AVD's data for good, like Device Manager's Wipe Data: removes its `snapshots/` and boots it once with `-read-only -wipe-data -no-snapshot-load -no-snapshot-save` (the emulator resets the data, cache and encryption key images), checks that it boots and accepts this SERVER's adb key, stops it. Only an AVD listed in `LSK_WIPE_AVDS` (none by default); refused while any emulator runs it (Lanstoke's, Android Studio's or a terminal's, found in `/proc` even with `LSK_HOLD=off`) or it is in local use. Logged in `logs/avd-changes.log` | the AVD |
| `avd uninstall <avd> <package>` | removes an app from a stopped AVD's stored data for good: boots it once writable and cold (no `-read-only`, `-no-snapshot-load -no-snapshot-save`), checks the package is installed, `adb uninstall`, a guest `sync`, stops it, then removes its `snapshots/` (a quickboot snapshot would bring the app back). Only an AVD listed in `LSK_UNINSTALL_AVDS` (none by default), with the same refusals as `avd wipe`; while it boots no other job drives it. Logged in `logs/avd-changes.log`. (`device <avd> uninstall <pkg>` is the one for the running session: the app is back after `avd stop`.) | the AVD |
| `avd images [filter]` | the system images installed here (no download), the ones `avd create` would download for this CPU (from `android sdk list`), the device profiles (`avdmanager list device`), and the `avd create:` line: on or off, AVDs made by CLIENTs `n/max`, disk free for the SDK and the AVD folder | none |
| `avd create <name> <system-image> [device=<profile>] [ram=MB] [heap=MB] [data=MB] [cores=N] [sdcard=MB] [keyboard=yes\|no]` | a new AVD for a CLIENT's tests, made with the SDK's own tools: `android sdk install <image>` when the image has no `system.img` yet (1-2 GB), then `avdmanager create avd -p <AVD folder>/<name>.avd`, then the settings in its `config.ini` (`hw.ramSize`, `vm.heapSize`, `disk.dataPartition.size`, `hw.cpu.ncore`, `sdcard.size`, `hw.keyboard`). Refused: a name that exists; an image for another CPU; **an AVD with the same image, device and settings as one this host has (reuse it)**; more than `LSK_AVD_CREATE_MAX` AVDs made by CLIENTs; a disk that would keep less than `LSK_AVD_MIN_FREE_GB` free (the AVD may take its data size + 2 GB, a missing image 8 GB more). On by default; with `LSK_AVD_CREATE=off` the order is written to `~/lsk/setup-requests.txt` instead, `install.sh check` lists it and `install.sh setup` makes it after a `y`. A CLIENT's AVD may be wiped and changed (`avd wipe`, `avd uninstall`). Logged in `logs/avd-changes.log` | the SDK lock |
| `avd delete <name>` | deletes an AVD made by `avd create`, only by the CLIENT it was made for, stopped and run by no one; never another AVD | the AVD |
| `device <avd> install <ws.apk> [queryable]` / `uninstall` `clear` `stop-app` `launch <pkg>` / `screenshot` `ui-dump` `tap` `swipe` `text` `key` | install from your workspace, manage and drive the app | none |
| `device <avd> instrument <pkg>/<runner> [k=v ...]` | `am instrument -w -r` with `-e k v`, counts tests, `RESULT … fail` on a failure (`adb_exit=` is adb's exit code: 0 also when tests fail) | none |
| `device <avd> orchestrate <pkg>/<runner> [k=v ...]` | the same through the AndroidX Test Orchestrator (each test in its own process): lsk-job reads `pm path androidx.test.services` itself and runs test-services' shell executor with `-e targetInstrumentation <pkg>/<runner>`; refused unless both Orchestrator APKs are installed (`install <ws.apk> queryable` adds `--force-queryable` on API 30+) | none |
| `device <avd> shell <cmd> [words]` | guest shell, `cmd` from a fixed list (am, cmd, dumpsys, locksettings, settings, ...), plain words | none |
| `device <avd> logcat [n] [main\|system\|crash\|events\|all] [Tag:P ...]` / `logcat-clear` / `logcat-size <N>K\|<N>M` | device log, filtered, saved to `_out/<id>/logcat.txt` / cleared / its buffer size (`logcat -G`, 64K..256M) | none |
| `device <avd> clear-outputs` | removes AndroidX TestStorage's output tree (`/sdcard/googletest/test_outputfiles`), nothing else | none |
| `avd log <avd> [n]` | the emulator's own log on this host (boot failures) | none |
| `clean <project>` / `box stop` | delete the project's build dirs / stop your box and its warm Gradle daemon; answers once the box has exited | none |
| `remove <project>` / `remove _out [<job-id>]` / `remove _in` | delete one of your pushed projects with its build dirs and push stamp (refused while one of your jobs builds in it) / the result folders of your finished jobs (a running job's stay) / your uploads; never through a symlink | project lock |
| `sdk list [filter]` / `sdk install <platforms/… \| build-tools/… \| ndk/… \| cmake/…>` | SDK packages under the tool's own headings, installed first (an installed one that is not complete here is marked; whole lines, a long answer cut with a note) / install one (no system images) | `sdk` |
| `update` | this clone takes what is pushed to the branch it tracks: `git fetch`, then `git merge --ff-only`; refused unless `LSK_REMOTE_UPDATE=on`, while any job runs, over local changes or commits of its own, or when the pushed code does not parse. lsk-server restarts by itself when `lsk-server.py` or `lsk-server.sh` changed, and goes back to the commit before if the new one does not start (`~/lsk/logs/updates.log`). The installer never runs: a change to it is named | `update` |
| `device <avd> finger <1-10>` / `reboot` / `pull <path>` | emulator fingerprint touch and lift / guest reboot and wait / copy from `/sdcard` or `/data/local/tmp` into `_out/<id>/pulled/` | none |

Output lines: `ACK` / `QUEUED` / `REFUSE` / `RESULT` (the top of `lsk-job`). Job logs are in
`~/lsk/logs/<job-id>.log`. The exit code does not travel back over SSH; `lsk-client.sh` reads the
`RESULT` and `REFUSE` lines instead (0 pass, 1 fail or aborted, 2 refused, 3+ no connection).
`DOWN lsk-server is not running on this host: <how it ended>` comes from `lsk-ssh-gate` (exit 3) when the
server does not answer. How it ended is read from `~/lsk/server.pid`: `lsk-server.sh stop` removes it, a
kill or a crash leaves it. The server logs why it stops (`stop requested by lsk-server.sh stop (parent: …)`,
`stopping on SIGTERM`); a log that just ends means SIGKILL or an out-of-memory kill (look in the journal).
`lsk-server.sh start` runs it in its own session, so a closed terminal does not stop it.
Quick `device` actions and `sdk install` keep no job record: their `RESULT device <action> pass|fail`
and `RESULT sdk install <package> pass|fail` lines count the same way. Which build (I-1): `artifact:`
lines carry each package's SHA-256 (also in `_out/<id>/SHA256SUMS`); a `test` job names the APKs under
`outputs/apk` it did not rebuild; `instrument`/`orchestrate` hash the target app's and the test package's
installed `base.apk` in the guest (`sha256sum`, else read with `exec-out cat` and hashed on the SERVER)
before the run; `device install` puts the installed file's SHA-256 in its `RESULT`. Job RESULTs carry
`sha256=` with 12-hex prefixes (at most 4, then `+N`); `hashes: …` says what hashing cost. A Gradle job's `tests=N failed=M`
counts the `TEST-*.xml` it wrote; `uptodate=K` the tests of the test tasks its log names `UP-TO-DATE` or `FROM-CACHE`
(their `test-results/<task>/` folder, matched to a build folder by the task's project path, never made into a path).
Run here, `lsk-job` exits 1 on a failure.
`sdk install` passes only when the package is complete in the SDK afterwards (its `package.xml`, or
`source.properties` in older packages): the `android` tool exits 0 for a package it cannot find, and an
install that broke off leaves a folder holding only `.installer`. `status` names such unfinished
folders apart, never as installed. `sdk install` moves one aside into `~/lsk/sdk-half/` and installs
the package again, but not while it may still be written (changed in the last 30 minutes: an install
running in Android Studio). It may also reinstall the emulator package while it runs (seen once).

The sandbox's `/tmp` is `/tmp/lsk-box-<client>` on this host (mode 0700; `LSK_BOX_TMP_ROOT` moves
it), so a build that relocates its output into `/tmp` (an encrypted home does) is collected from
there into `_out/<id>/_tmp/`. `clean <project>` clears it while the box is stopped.

**Network** (`LSK_NETWORK`, `own` by default; needs the sandbox). Each box and each AVD Lanstoke starts has a
network namespace of its own: its own loopback, no interface to this host's network. What goes out goes
through `lsk-netd`, outside, and reaches public IPv4 addresses only (`REFUSED` in its log: this host, its
LAN, link-local, carrier-grade NAT, IPv6). In a box, Gradle, the wrapper and the test JVMs get it as an
HTTP proxy (`systemProp.http(s).proxyHost` in the box's `gradle.properties`, `http(s)_proxy` in the
environment) on `127.0.0.1:3128`, which `lsk-boxd` relays to `lsk-netd`; the box's `/etc/hosts` names
`localhost` only (Lanstoke keeps it, and which network a box has, in `~/lsk/boxnet/`). An AVD runs `lsk-emud` in its namespace (`bwrap --unshare-net --unshare-user
--unshare-pid`, `/dev/kvm` passed, no USB devices) with the emulator's `-http-proxy` and `-dns-server`
pointing at relays to `lsk-netd`, and its own adb server on `~/lsk/emus/<avd>.d/adb.sock`: this host's adb
server neither lists that AVD nor can be reached from its guest (`10.0.2.2:5037` is refused). Lanstoke's own
adb calls use that socket only once `lsk-emud` has made the folder read-only, so an adb client never
starts a server of its own there, outside. `avd stop` sends `kill` on the console from inside. A `test`
job's box reaches its AVD alone: for the job's length lsk-job bridges the box's `127.0.0.1:5037` to that
AVD's adb server; a `gradle` job's box finds no adb server (a warm Gradle daemon's device-tracking request is
held, unanswered, until the next `test` job, so it does not reconnect in a loop and fill the build's output). Boxes and AVDs started before a change of
`LSK_NETWORK` keep their network until they stop: `status` shows each one's, and a `test` that would need
both sides on one network is refused, naming `avd stop`. `LSK_NETWORK=shared` gives the old way (a build or
an app reaches this host's adb server, every device on it, and its LAN). `status` probes whether this host
can do it (`a network of their own possible here: box yes, AVD yes …`).

```mermaid
flowchart TB
  subgraph BOX["the CLIENT's box"]
    g["Gradle, test JVMs"] --> p1["127.0.0.1:3128"]
    g -.-> p2["127.0.0.1:5037"]
  end
  subgraph EMU["an AVD"]
    av["the AVD"] --> emud["lsk-emud"]
  end
  p1 -->|"lsk-boxd"| n1["the box's lsk-netd<br/>public IPv4 only"]
  p2 -.->|"test job only"| sock[("adb.sock")]
  emud -->|"its adb server"| sock
  emud -->|"proxy, DNS"| n2["the AVD's lsk-netd<br/>public IPv4 only"]
```
A Gradle job collects the files written during it under each module's `build/outputs/{apk,bundle,aar,
androidTest-results,connected_android_test_additional_output}/`, `build/reports/` and `build/test-results/`.
A failed Gradle job prints its errors (Kotlin `e:` lines, failed tasks and tests, Gradle's
"What went wrong" block) before `RESULT` and saves them to `_out/<id>/errors.txt`. A build that asks for a
JDK the box lacks also gets a hint naming the JDKs it has. The box sees the JDKs under `/usr` and `/opt`
and the one in `LSK_JAVA_HOME` (all read-only); its `gradle.properties`, rewritten at every box start,
lists them in `org.gradle.java.installations.paths`. A running box keeps its mounts: after a change of
`LSK_JAVA_HOME`, `lsk-client.sh box stop` (or wait for it to idle out). `test` and
`device … instrument` clear the device log first and save `logcat.txt` and `crash.txt` (crashes
printed) into `_out/<id>/` at the end.
`avd start` stops the CLIENT's idle box when less than `LSK_EMU_MIN_MB` (3000) MB is available. Available
memory is the kernel's `MemAvailable` plus, on ZFS, the ARC above its minimum: Linux counts the ARC as used
though it shrinks when programs need the room.

A Gradle job first takes its project (never two jobs in one project: lock `proj@<client>@<project>`; `status` shows a CLIENT only its own), then one
of `LSK_MAX_GRADLE` (1) Gradle slots (`gradle`, `gradle-2`, …). A slot beside a running build is taken only
while `LSK_GRADLE_MIN_MB` (4000) MB is available. It waits up to `LSK_QUEUE_MIN` (20) minutes for both, printing
`QUEUED … (held by <caller>)` once, then answers `REFUSE busy`. Two builds of one CLIENT share its box (a
second Gradle daemon starts in it) and its `/tmp`: a project that moves its build dir into `/tmp` may then
find the other build's fresh files among its `_tmp/` results, and the job says so. An AVD another CLIENT uses, or one emulator more than
`LSK_MAX_EMUS` (2), is refused at once.

```mermaid
flowchart TB
  t["test job"] --> a["its AVD: started or reused"]
  g["gradle job"] --> p
  a --> p["1. the project lock"]
  p --> s["2. a Gradle slot"]
  s --> h["3. hold who gradle"]
  h --> run["4. Gradle in the box"]
  run --> res["5. _out/id, RESULT"]
  p -.->|"QUEUED"| busy(["REFUSE busy"])
  s -.->|"QUEUED"| busy
  h -.->|"QUEUED"| busy
```

Each `QUEUED` waits up to `LSK_QUEUE_MIN`; the project lock and the slot share one wait, `hold who`
has its own.

**Local use comes first.** What this host's own user and Claude sessions run outside Lanstoke is checked
with the holders tool (`LSK_HOLD`, default `~/.claude/tools/holders/hold`, installed by
`install.sh` from `tools/hold`): `hold who avd:<name>` before starting an AVD Lanstoke does not already
run (a local holder or emulator: `REFUSE busy … in local use` at once), and `hold who gradle` before
each build, once it holds its Gradle slot (a local holder or running `gradlew`: `QUEUED`, up to
`LSK_QUEUE_MIN`, then `REFUSE`; this wait comes after the slot's own, so a build can wait up to twice
`LSK_QUEUE_MIN` in all). `hold who` names only its first match, and it sees Lanstoke's own builds too: when
that match is a Gradle wrapper running in `~/lsk/ws/` (another Lanstoke build), lsk-job looks behind it with
`pgrep` itself, and any wrapper whose working dir is elsewhere (or cannot be read) is local use. An idle Gradle daemon does not count as use. Without the tool, or with
`LSK_HOLD=off`, local use is not checked, and `status` says so. If the tool fails or `jq`/`pgrep`
is missing, the job is refused. The check runs without Claude's session variables, so a server
started from a Claude session still sees that session's own use. A new emulator also skips console
ports that a local emulator already uses.

**Projects:** each CLIENT has its own workspace `~/lsk/ws/<client>/`; a project is a folder there
with `./gradlew`, sent with `lsk-client.sh push`. Only debug builds are expected: signing files stay
on the CLIENT (its `.lskignore`). Gradle itself, the Android Gradle plugin and the libraries come with
the project: its wrapper downloads its Gradle into the CLIENT's box, Maven the rest. The SDK packages
come from here, read-only in the box. A build that fails because this SDK lacks a platform or
build-tools package (Gradle's "Failed to install the following SDK components") gets it installed
here with the SDK's `android` tool, under the SDK lock and outside the box, and runs once more
(`LSK_SDK_AUTO_INSTALL=on`, the default). With `off`, or for an NDK or CMake, the job only names the
package: `lsk-client.sh sdk install <package>`, or Android Studio's SDK Manager here.

**AVDs:** an AVD needs its `<name>.ini` plus its `<name>.avd/` folder in the AVD folder, and the
matching `system-images/android-XX/<tag>/<abi>` folder in the SDK. When AVDs are copied in from
elsewhere, fix the `path=` line in each `.ini`, then check with `lsk-client.sh avd list` (or, here,
`server/lsk-job avd list`). If they live in another folder, `server/install.sh --reconfigure` asks
again.

`avd start` counts an AVD as booted once adb is authorised on it and `sys.boot_completed` is 1. An AVD
whose guest stays `unauthorized` for 2 minutes (it does not accept this SERVER's adb key) is stopped and
refused, naming that. The cause, reproduced on a CLIENT (emulator 37.1.11): a Google Play system image
whose data was first booted on another machine trusts only that machine's adb key. The emulator hands the
guest this host's key at every cold boot (`androidboot.qemu.adb.pubkey`), and such a guest ignores it.
The one `google_apis` image tried (API 34) accepted any key, even none. So make AVDs here, from the same system images, rather than copying
them in; or wipe a copied AVD's data once (Device Manager's Wipe Data, or `avd wipe <avd>` from a CLIENT
for an AVD you list in `LSK_WIPE_AVDS`), which deletes what the other machine left in it. After an
`avd wipe` the data stays empty: every Lanstoke boot of that AVD is a first boot (about 80 s on a CLIENT) and
accepts this host's key. `-wipe-data` wipes even together with `-read-only` (seen on the same CLIENT):
`avd wipe` is the only job that passes it.

## Settings: `lsk.local.conf` at the root of the clone

`install.sh` writes it; you may add lines. Every key, its default and when a change takes effect (most at
the next request; `LSK_HOME`, `LSK_BIND`, `LSK_PORT`, `LSK_ALLOW` and `ANDROID_HOME` after
`server/lsk-server.sh restart`): [`SETTINGS.md`](../SETTINGS.md).

## Tests

`bash server/tests/smoke-fake-sdk.sh` drives `lsk-job` against a fake adb and emulator in a
temporary home; `bash server/tests/pipe-test.sh` starts the real `lsk-server.py` on a free port and
checks the request path (a CLIENT that goes away or stops reading, a resumed answer, a restart of the
server mid-job, the gate on a dead link); `bash lib/tests/install-test.sh` tests `install.sh`. Neither proves real adb or
emulator behaviour: a pull request says what has run for real between two machines.
