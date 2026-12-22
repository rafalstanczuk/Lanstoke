# Lanstoke

Lanstoke for Android: an Android build and test server for Claude Code sessions on other computers, over the **local
network only**. One Linux machine with the Android SDK and emulators, the **SERVER**, runs Gradle
builds, AVD emulators, instrumented tests and device actions. Claude Code sessions on other
machines, the **CLIENTs**, send it jobs and pull the results back. Lanstoke runs no LLM and no Claude
session on the SERVER: only plain, deterministic code with a fixed list of jobs. No cloud relay, no
MCP server, no Claude message passing and no Anthropic API key: plain SSH between machines on the
same LAN.

Every command below says where it runs: **SERVER** or **CLIENT**.

## Fast setup

Each machine gets a clone of this repository and runs its own installer, which asks before every
change and can be run again at any time. Only two small public key files are copied by hand (USB
stick, `scp`, anything: they are public). Which installer makes which key file, and when you copy it
where: [Keys](#keys-what-each-installer-makes-and-what-you-copy); all steps in [Set up](#set-up).

### SERVER (once)

The Linux machine with the Android SDK that runs the builds and AVDs.

1. **SERVER:** have the Android SDK: Android Studio (its setup wizard downloads the SDK and accepts
   the licences), or the command-line tools alone. In Studio's SDK Manager, SDK Tools, tick Android
   SDK Platform-Tools, Android Emulator and **Android SDK Command-line Tools (latest)** (Lanstoke's
   `sdk install` and `avd create` use them). AVDs: make some here (Device Manager), or let CLIENTs
   order their own (on by default, step 6). No environment variables are needed.
2. **SERVER:** clone this repository, then in the clone run `server/install.sh`. Answer its
   questions; Enter takes what it found. It installs what is missing (bubblewrap, rsync, …), uses your
   JDK 17+ for Gradle (`JAVA_HOME`'s or one in `/usr/lib/jvm`; one in your home folder only after a
   `y`, mounted read-only; with none it offers OpenJDK 17), asks for the SDK and AVD folders, puts this account in the `kvm` group when it is not
   (emulators need `/dev/kvm`; then log in again), checks the SDK's Command-line Tools (`android`,
   `avdmanager`; it prints how to add them), proposes limits from this machine's CPUs and memory (builds
   and AVDs at once, the CPUs each AVD takes), sets up sshd, starts the Lanstoke server, and writes
   `keys/servers/<server>.pub`.
3. **Copy** `keys/servers/<server>.pub` into each CLIENT's clone, folder `keys/servers/`.
4. After a CLIENT has run its installer: **copy** its `keys/peers/<client>.pub` into this clone,
   folder `keys/peers/`, then **SERVER:** `server/install.sh` again and type `y` to accept that CLIENT.
5. **SERVER:** `server/install.sh check` reports every step without changing anything.
6. Optional, in `lsk.local.conf` at the root of the clone: CLIENTs make their own AVDs here by
   default, within the disk limits (`LSK_AVD_CREATE_MAX`, `LSK_AVD_MIN_FREE_GB`); `LSK_AVD_CREATE=off`
   makes their orders wait for **SERVER:** `server/install.sh setup`. `LSK_WIPE_AVDS=` and
   `LSK_UNINSTALL_AVDS=` list your own AVDs a CLIENT may change for good.

Later on the SERVER: `server/install.sh update` after each push, `server/install.sh setup` for what
CLIENTs asked for (AVDs, JDKs), `server/lsk-server.sh errors` for what went wrong, `server/lsk-server.sh state`
(or `top`, redrawn every 2 s) for what runs now for every CLIENT, `server/lsk-server.sh view` for the same as a live
page on this host's 127.0.0.1 (server/README.md, "A live status page"; off until you run it).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/view-server-dark.png">
  <img src="docs/img/view-server-light.png" width="800" alt="The SERVER page: CPU and memory with their last 30 minutes, every CLIENT's builds, tests and AVDs, errors, and each CLIENT's jobs per hour over 24 hours (made-up data)">
</picture>

*The SERVER page, shown with made-up data. The CLIENT page: [below](#claude-code-hooks-and-the-status-line).*

### CLIENT (each machine that sends work)

1. **CLIENT:** clone this repository.
2. **Copy** the SERVER's `keys/servers/<server>.pub` into this clone, folder `keys/servers/`.
3. **CLIENT:** in the clone run `client/install.sh`. It asks this CLIENT's name and where the Claude
   skill goes, makes the SSH key, pins the SERVER's host key and names the file to copy. It also offers two
   hooks for Claude Code's settings, each only after a typed `y` (see "Claude Code: hooks and the status line").
4. **Copy** `keys/peers/<client>.pub` into the SERVER's clone (`keys/peers/`); the SERVER's user runs
   `server/install.sh` there and types `y` (SERVER step 4).
5. **CLIENT:** `client/install.sh check` says `SERVER <name> answers: PONG …` and `protocols fit: yes; …`.
6. **CLIENT:** in a Claude Code session, ask for a build or a test "on the Lanstoke server": the
   `lsk-android-remote` skill does the rest. By hand: `lsk-client.sh status`, then
   `lsk-client.sh build <project-dir> assembleDebug`.

Later on the CLIENT: `client/install.sh update`; `lsk-client.sh version` names the commit the SERVER
runs, both sides' protocol numbers and whether they fit.

## Capabilities

What a CLIENT's Claude session can do on the SERVER, through `lsk-client.sh`:

| area | what | how |
|---|---|---|
| code | send a project; only changes travel (rsync), the SERVER keeps its build dirs; release signing material and secrets (keystores but `debug.keystore`, keys, `keystore.properties`, `signing.properties`, `secrets.properties`, `.env`) stay on the CLIENT unless asked (`LSK_PUSH_SIGNING=1`); so does what git ignores (`.lskinclude` names what a build needs; `LSK_PUSH_IGNORED=1` sends all), and `push` names what it held back; a git worktree uses its main tree's `.lskignore` and `.lskinclude` | `push <dir> [name]` |
| Gradle | any task, with the flags the SERVER allows; a warm daemon per CLIENT; errors summarised; a session gets a brief answer (the verdict, artifacts, tests, the first error lines, where the rest is), a terminal every line; the answer says the host's load over the job and the most AVDs and builds that ran at once (`load:`); `queue=no` starts now or is refused at once (`REFUSE busy (queue=no): …`), never `QUEUED`; send a build or a test and come back for its verdict | `build <dir> [queue=no] <tasks>` (push + build + pull); `--brief`, `--full`; `--detach`, `wait <job-id or stream-id>` |
| unit tests, lint | `testDebugUnitTest --tests …`, `lintDebug` … ; reports come back; a test JVM that Gradle forks gets the box's proxy, so Robolectric fetches its jars | `build <dir> <tasks>` |
| release builds | a release bundle or APK built on the SERVER without the key, then signed and verified on the CLIENT with the upload key (`jarsigner`, or `zipalign` and `apksigner`), whose passwords reach only those tools, in their environment; R8's `mapping.txt` and the native debug symbols come back for the Play upload; the results come without links, and `release` takes the key and its properties from the CLIENT's project only, never from what the SERVER sent ([SECURITY.md](SECURITY.md)); the project sets its release signing only when `signing.properties` is there ([client/CLIENT-SETUP.md](client/CLIENT-SETUP.md)) | `release <dir> [project] [task]`, `sign <file.aab or .apk>` |
| instrumented tests | starts or reuses an AVD, runs `connectedDebugAndroidTest`, pulls reports, logcat and crashes; the answer names the AVD's boot and network (below), the host's load over the run, and the screenshots the platform gave up on in a busy guest (`screenshots: N null (busy)`) | `itest <dir> <avd> [install=replace] [queue=no] [tasks]` |
| build here, test there | upload APKs built on the CLIENT, install them, `am instrument` with arguments, or through the AndroidX Test Orchestrator, for one run as root if asked (not on a Play Store image); the answer names the AVD's WebView and Play services (`webview=`, `gms=`), the tested builds and the tests' shell (`shell uid=2000`, or `uid=0 root`) | `install <avd> [queryable] [replace] <apk>…`, `device <avd> instrument / orchestrate … [root]` |
| emulators | list (emulator version, each AVD's system image; for yours, the WebView and Play services), boot headless, cold and `-read-only` (the AVD's disk images and snapshots stay unchanged; the emulator still rewrites its launch files there, as every boot does) with a software GPU mode, stop; a start only while the AVD's measured memory and the CPUs it takes fit, at most `LSK_MAX_EMUS` at once; `booted` once the host's load and the launcher settled, with `network=ok` or what the guest lacks (`modem=none`: no mobile data); wipe the data of an AVD, or remove an app from it for good, where the SERVER's user allows it; an unused AVD stops by itself (`LSK_EMU_IDLE_MIN`): `stops-in=<n>m` says when, `avd keep` counts as a use, `for=<min>` holds it longer (`LSK_EMU_KEEP_MAX_MIN`) | `avd list / start [gpu=…] [setup=<name>] [queue=<min>] / stop / log / wipe / uninstall / keep [for=<min>]` |
| AVD setups | the steps an AVD needs after each start (installs with `queryable` and `replace`, `appops`, `settings`, `pm grant`, `clear`: each a line as after `device <avd>`), saved once on the SERVER and run in one job after a start; an APK installed already is skipped | `avd setup save <name> <workspace-file>`, `avd start <avd> setup=<name>` |
| custom AVDs | each AVD's image, device, RAM, data size, disk use and the memory it needs to run, so a session reuses one that fits; when none does, a new AVD from an image and device profile with its own RAM, data size, cores, keyboard (the image downloaded if missing), within the SERVER's disk limits, where its user allows it (else the order waits for them); delete one you made | `avd list / images / create / delete` |
| driving the app | install, launch, clear, stop; tap, swipe, text, key; fingerprint touch; reboot; close a system "isn't responding" dialog over the app, and name it | `device <avd> …`, `device <avd> dismiss-dialogs` |
| looking at the app | screenshot (only a PNG is saved: a capture that is none is taken once more, then the job fails), UI hierarchy dump, logcat (filtered, buffer size), files from `/sdcard`; clear TestStorage outputs | `shot`, `device <avd> screenshot / ui-dump / logcat / logcat-size / pull / clear-outputs` |
| guest shell | a fixed list of commands (am, cmd, dumpsys, settings, locksettings …), plain words | `device <avd> shell …` |
| SDK | list packages; install platforms, build-tools, NDK, CMake (system images only through `avd create`); a build that lacks a platform or build-tools package gets it installed and runs once more (`LSK_SDK_AUTO_INSTALL`); an SDK request that stops moving is stopped and says what it left (`LSK_SDK_STALL_MIN`); never under a running AVD: the AVD tool (`emulator`) or a running AVD's system image is not installed while it runs, and `avd create` downloads no image while an AVD runs (`avd stop` first) | `sdk list / install` |
| which build | every APK a build sends back, every APK a test ran (read from the AVD before `instrument` runs, or the APKs a test job did not rebuild) and every file `install` put on the AVD is named with its SHA-256 in the answer; `_out/<id>/SHA256SUMS` lists a job's packages | `sha256=` in `artifact:` lines and `RESULT` |
| bookkeeping | capacity (CPUs and those each AVD takes, load, memory, builds and AVDs running and allowed, how many of each can start now), disk free for the SDK and AVDs, JDKs, AVDs, locks; past jobs, their logs; cancel one; another CLIENT's work only as counts | `status`, `projects`, `jobs [kind=<kind>,...]`, `log`, `cancel` |
| your errors | your refusals, failures and crashes as the SERVER logged them, newest first, one line each, never another CLIENT's, a traceback or a path on the SERVER; `status` counts yours and all CLIENTs' of the last day | `errors mine / client [n] [since=<hours>]` |
| past results | an index on the CLIENT of every job whose results it pulled (`$LSK_OUT/index.tsv`, else the project's `.lsk/out/index.tsv`, found upward from a subfolder, this user's own only), read with no SSH, each folder relative to it; the ended builds and tests it missed pulled once (those removed on the SERVER indexed as such); `LATEST` names a project's newest | `results [n] [mine] [fail] [project=<name>]`, `results sync` |
| sessions of one CLIENT | each command carries its session's label (`LSK_OWNER`, by default a Claude Code session id's first 8 characters), kept with its jobs, AVDs, locks and box use and shown to that CLIENT only; `jobs mine` lists this session's; `avd stop`, `box stop` and `cancel` of what another session started or runs are refused, naming its label, unless `any-owner` (then its job says who). The label is what the CLIENT says it is: it keeps honest sessions apart, it is no permission | `jobs mine / running / owner=<label>`, `any-owner` |
| watching | your jobs now: each running one moving, quiet (nothing of it moved for a while) or starved, its phase, quiet time and an ETA from your past runs (a read store on the SERVER, rebuilt from the job records); your AVDs and box; another CLIENT's work only counted; only what changed since a cursor. A job's own answer says `quiet:` when it stops moving, and `wait` returns there (exit 10). `watch` follows a job, or every running job of this session, on one quiet connection: the SERVER writes a line only when something changes (its phase, each tenth of its tasks or tests, a failed test, a stall, late, its AVD's stage; at most 18 lines a job), then its `RESULT`, once the job's results are in place; a session's open `watch` says once, 10 minutes before, that an AVD it started idles out (`avd <avd> idle=50m stops-in=10m (avd keep <avd>)`), and at its end, in one line, how long those still up run (`avd <avd> runs, stops-in=<n>m, +1 more (…)`); `wait` waits the same way where the SERVER has it, for one job or several (at most 4 at once a CLIENT). The session's hook says, once a session, what of this CLIENT's runs there; offered hooks of Claude Code say it as a session starts, and what a session leaves running as it stops; a status line segment shows the slots, this session's job and AVDs | `state [<job-id>] [after=<cursor>]`, `watch [<job-id>\|mine]`, `brief [--stop]`, `statusline` |
| waiting in line | a build that finds no Gradle slot, and an AVD start that asks to wait (`queue=<min>`), stand in line and start in the order they came; the job says its place, when it may start and what runs and waits before it, again only when its place moves; the line itself: what runs in each slot, what waits, when each may start; another CLIENT's only as `another CLIENT` with its times (its name only where the SERVER's user turns that on) | `QUEUED <job-id> pos=<n>/<of> …`, `queue` |
| AVD windows | a session announces when it will use AVD slots, in place of a message between sessions: a window of up to 30 min, from now or within 2 hours, one open window a session and 2 a CLIENT (a session whose window ended unused reserves again 30 min after); `queue` shows it, to its own CLIENT with its label and note, to another as `reserved 14:30-14:50` alone (`emus=<n>` past one slot), and `state` this CLIENT's own, short; it ends at its end, when released, 5 min after its start if no AVD of its session started in it, and when the AVDs started in it run no more. Where the SERVER's user set `LSK_RESERVE=slot` it keeps its slots while open (another session's `avd start` refused, naming when the slot goes, or waiting in line); by default it is an announcement (`note: reserved …` on another session's start) | `reserve emus <n> for=<min> [in=<min>] [note=<word>]`, `reserve list`, `reserve release r<n>` |
| live page | for a person, not a session: a page of this CLIENT's own work on the SERVER, served on 127.0.0.1 only behind a token, opened in a browser only after a yes (below) | `view [--open [--yes]] / url / status / stop` |
| cleaning up | a CLIENT deletes its own pushed project (with its build dirs; refused while it builds), only its build dirs, the results of its finished jobs, its uploads | `remove <project> / _out [<id>] / _in`, `clean <project>` |
| updates | the CLIENT's clone, then the SERVER, fast-forward to what is pushed; the SERVER only where its user turned that on (`LSK_REMOTE_UPDATE=on`); the CLIENT skill does it once a session; both sides' protocol numbers, and whether they fit | `update`, `version` |

What the SERVER guarantees:

- **Only onboarded keys get in.** A CLIENT key works only after someone at the SERVER accepted it
  (`server/install.sh` asks), and only from the SERVER's LAN. It runs Lanstoke jobs and nothing else: no
  shell, no port forwarding, no other command.
- **Jobs are words, never shell text.** Each word is checked against a fixed character set, then
  against the job's own rules.
- **Builds are sandboxed.** Gradle runs in a per-CLIENT bubblewrap box that sees only that CLIENT's
  workspace, its own Gradle home and the read-only SDK.
- **Boxes and AVDs have a network of their own** (`LSK_NETWORK=own`, the default): public IPv4
  addresses only, through Lanstoke's filter. A build or an app under test reaches neither the SERVER (its
  adb server and the devices on it) nor its LAN; a test's build reaches its own AVD alone.
- **What runs for a CLIENT sees only what it needs** (the reach barrier, with `LSK_NETWORK=own`): an AVD's
  emulator and its own adb server run in a view of the SERVER where only the AVD's own folders are writable,
  with no capabilities and an environment of their own, and every box and AVD start is first audited in its
  very view: a socket, a key folder or another of the SERVER user's files in reach refuses it
  ([SECURITY.md](SECURITY.md)).
- **The SERVER's own use comes first.** With the holders tool installed (`server/install.sh` offers
  it), an AVD or a build that the SERVER's user or a Claude session there is using makes Lanstoke wait or
  refuse.
- **Work shares the SERVER by measure**: `LSK_MAX_GRADLE` builds at once (one unless its user allows
  more), never two in one project, a second only with enough free memory, each sized from the load; an AVD
  only while its measured memory and its CPUs (`LSK_CPUS_PER_AVD`) fit beside what runs; queued, or with
  `queue=no` refused at once; time caps on every job; idle emulators and sandboxes stop by themselves.
- **Every wait says why.** `QUEUED` names what a job waits for; a job that stops moving says `quiet:`; an
  SDK request that stops moving is stopped; a SERVER whose Lanstoke is stopped reads `DOWN`, one whose
  Lanstoke hangs `HUNG` (exit 3).
- **A CLIENT sees only counts of another's work** in `status`, `jobs` and `state`, never its sessions' labels, and
  Lanstoke signals only processes it started (each record keeps the process's boot and start time, checked before
  every signal).
- **AVDs stay as they are.** Lanstoke boots them `-read-only`; only `avd wipe` and `avd uninstall` change
  one, and only an AVD the SERVER's user listed for that job (`LSK_WIPE_AVDS`, `LSK_UNINSTALL_AVDS`)
  or one a CLIENT made, while no emulator runs it. `avd create` only adds AVDs, up to a count and
  never below a free-disk limit; with `LSK_AVD_CREATE=off` the order waits for `server/install.sh setup`.
- **Nothing listens on the LAN besides sshd.** The job server itself listens on 127.0.0.1.
- **Every error is logged on the SERVER.** Each refusal, failed job and crash (with its traceback)
  goes to `~/lsk/logs/errors.log` there, with the CLIENT and the job's words; `server/lsk-server.sh
  errors` shows the latest ([server/README.md](server/README.md), Logs). A CLIENT reads its own entries
  (`errors mine|client`), cut short of any traceback or path on the SERVER, never another CLIENT's.

## How it works

Two kinds of request come in through SSH. rsync (code up, results down) goes straight to the
CLIENT's own workspace; job words go through `lsk-server` to `lsk-job`, the only thing that does work.

```mermaid
flowchart TB
  subgraph CL["CLIENT"]
    cc["Claude Code session"] --> lc["lsk-client.sh"]
  end
  subgraph SV["SERVER"]
    sshd["sshd :22"] --> gate["lsk-ssh-gate"]
    gate -->|"rsync"| rr["rrsync"]
    gate -->|"job words"| srv["lsk-server.py"]
    srv --> job["lsk-job"]
    job --> box["the CLIENT's box<br/>Gradle"]
    job --> avd["AVDs"]
    job -.->|"hold who"| hold["holders tool"]
    rr --> ws[("the CLIENT's<br/>workspace")]
    box --> ws
  end
  lc -->|"SSH over the LAN"| sshd
```

| part | what it is |
|---|---|
| `lsk-ssh-gate` | the forced command of every accepted CLIENT key: Lanstoke requests only, from the LAN only |
| `rrsync` | code up, results down, jailed to that CLIENT's workspace |
| `lsk-server.py` | listens on 127.0.0.1 only, logs every request |
| `lsk-job` | the only thing that does work: allowlisted jobs, plain words, locks, time caps |
| the CLIENT's box | `lsk-boxd`: a bubblewrap sandbox per CLIENT, with a warm Gradle daemon |
| AVDs | headless, cold, `-read-only`; each with an adb server of its own, in a view of its own (below) |
| `lsk-netd`, `lsk-emud` | a box's or an AVD's only way out (public addresses, through a filter); inside an AVD's network, its DNS and its adb server |
| `lsk-logcap` | a box's or an AVD's log, read through a pipe outside it, with a size |
| holders tool | `hold who`, where installed: the SERVER's own use comes first |

The CLIENT finds the SERVER by its SSH **host key**, not its IP address: by the last address that
worked, by its mDNS name `<server>.local`, or by a scan of the LAN. DHCP address changes don't
matter.

One `lsk-client.sh build`: push, run, pull. A dropped connection picks the answer up where it broke.
Each side has a protocol number (`PROTOCOL`); the SERVER announces its own, the CLIENT leads with `v=<n>` to a
SERVER that takes it. A pair that does not fit is refused before anything runs, naming the side to update;
`lsk-client.sh version` shows both sides.

```mermaid
sequenceDiagram
  participant C as lsk-client.sh on the CLIENT
  participant G as sshd and lsk-ssh-gate
  participant J as lsk-server.py and lsk-job
  participant B as the CLIENT's box
  C->>G: push: rsync, only the changed files
  C->>G: v=n stream gradle project tasks
  G->>J: the job words (v=n taken off), to 127.0.0.1
  Note over J: check each word,<br/>a free slot, hold who
  J->>B: run Gradle
  B-->>J: output and exit code
  J-->>G: the output as it comes
  G-->>C: passed on, the exit code last
  C->>G: pull: rsync of the job's _out folder
```

With `LSK_NETWORK=own` (the default), each box and each AVD has a network of its own. A build or an
app under test reaches public addresses only, never the SERVER or its LAN. And nothing Lanstoke runs for a
CLIENT reaches the SERVER user's session or files beyond what it needs (the reach barrier): an AVD's
emulator, its own adb server and `lsk-emud` run in a view of the SERVER built from an empty root, where only
the AVD's own folders are writable and nothing holds a capability; its network is set up from outside, by
`lsk-netd`; lsk-job's adb reaches that adb server only through a descriptor it checked, never a path; a
test's box reaches it through a bridge that passes the adb requests tests need and refuses every `forward`
and `reverse`; and every box and AVD start is first audited in its very view ([SECURITY.md](SECURITY.md),
[server/README.md](server/README.md)). `LSK_NETWORK=shared` gives that up: a box reaches this host's own
services, its adb server among them, and through that server's `forward` and `reverse` the SERVER user's
session, so CLIENT code can run outside the box; AVDs run outside any view (`status` says `reach barrier:
PARTLY`; `SETTINGS.md`).

```mermaid
flowchart TB
  subgraph nsb["box network"]
    gr["Gradle, test JVMs"]
  end
  subgraph nsa["AVD network"]
    av["the AVD"]
  end
  gr -.->|"test job only"| nsa
  gr --> netd["lsk-netd"]
  av --> netd
  netd --> pub(["public IPv4"])
  netd -.-x deny(["the SERVER, its LAN"])
```

`lsk-netd` (one per box and per AVD) is an HTTP proxy and a DNS relay. It refuses the SERVER, its adb
server, its LAN, link-local and carrier-grade NAT addresses, and IPv6. Only a `test` job's box reaches
an adb server: its own AVD's. `avd start` checks what an app under test will get: a default network in the
guest and a public name resolved through it. Its `booted` line says `network=ok`, or what is missing.

## Set up

Clone this repository on the SERVER and on every CLIENT. Each side has one installer. It checks the
tools it needs and offers to install missing ones with the package manager, asks before every change,
and can be run again at any time. It keeps that machine's answers in `lsk.local.conf` at the root of
the clone (every key: [SETTINGS.md](SETTINGS.md)), and the public keys it uses in `keys/`. Git ignores both: they name your machines, so they
never leave a machine through the repository ([keys/README.md](keys/README.md)).

The installers do the SSH setup themselves, each after asking: keys, `~/.ssh`, sshd. You copy two
public key files between the clones by hand.

### Keys: what each installer makes, and what you copy

| file | made by | on | copy it to | what then |
|---|---|---|---|---|
| `keys/servers/<server>.pub`: the SERVER's SSH host key, public half | `server/install.sh`, when the file is missing or holds another key (from sshd's `/etc/ssh/ssh_host_ed25519_key.pub`) | SERVER, in its clone | each CLIENT's clone, folder `keys/servers/` | **CLIENT:** `client/install.sh` pins it, so the CLIENT talks only to that SERVER |
| `~/.ssh/lsk_<server>`: the CLIENT's private key | `client/install.sh`, first run (and `rotate-key`) | CLIENT, in `~/.ssh` | **nowhere**: it never leaves the CLIENT | |
| `~/.ssh/lsk_<server>.pub` and `keys/peers/<client>.pub`: the CLIENT's public key (the same key twice) | `client/install.sh`, first run (and `rotate-key`) | CLIENT, `~/.ssh` and its clone | the SERVER's clone, folder `keys/peers/` | **SERVER:** `server/install.sh` shows it and adds it only after you type `y` |

The installers also write two lines you never copy: on the CLIENT the pin in `~/.ssh/known_hosts`
(alias `<server>-lsk`), on the SERVER the accepted key in `~/.ssh/authorized_keys` (ending in
`lsk:<client>`, limited to the LAN and to `lsk-ssh-gate`).

- Only `.pub` files are copied. They are public: USB stick, `scp`, a chat message, anything. A file
  without `.pub` is a private key: never copy it, never put it in `keys/`.
- Git ignores `keys/` (all but its README): the files name your machines, so they never reach the
  public repository.
- Check a copied file on both sides with `ssh-keygen -lf <file>`: it prints the fingerprint, which
  must be the one the other side's installer printed.

### Step by step, the first time

1. **SERVER:** in the clone, `server/install.sh`. At its end it prints this SERVER's name, address,
   account and host-key fingerprint, and the line `keys/servers/<server>.pub written`. Check:
   `ls keys/servers/` shows `<server>.pub`. (No CLIENT is accepted yet; it says so.)
2. **Copy** `keys/servers/<server>.pub` from the SERVER's clone into the CLIENT's clone, folder
   `keys/servers/` (make the folder if it is missing). Skipping this works too: step 3 then asks you
   to confirm the fingerprint from step 1 and writes the file itself.
3. **CLIENT:** in the clone, `client/install.sh`. It takes the SERVER's name and account from the
   file of step 2 (without it, it asks), then asks this CLIENT's name (Enter takes its host name) and
   where the Claude skill goes. It makes the key pair `~/.ssh/lsk_<server>` (+ `.pub`), writes
   `keys/peers/<client>.pub`, pins the SERVER's host key, links `lsk-client.sh` and the skill, and
   ends with the file to copy and the line to paste.
   Check: `ls keys/peers/` shows `<client>.pub`.
4. **Copy** `keys/peers/<client>.pub` from the CLIENT's clone into the SERVER's clone, folder
   `keys/peers/`.
5. **SERVER:** `server/install.sh` again. It shows `accept CLIENT <client> with key <fingerprint>`:
   compare the fingerprint with step 3's, type `y`. (Instead of steps 4 and 5: **SERVER:**
   `server/install.sh add-peer <client>` and paste the line step 3 printed.)
6. **CLIENT:** `client/install.sh check` says `SERVER <server> answers: PONG …` and `protocols fit: yes; …`.

Another CLIENT later: steps 2 to 6 on that CLIENT; the SERVER needs nothing new but the `y`.

### When something changes

| what changed | what to do |
|---|---|
| a new CLIENT key (a lost laptop; **CLIENT:** `client/install.sh rotate-key`) | copy the new `keys/peers/<client>.pub` into the SERVER's `keys/peers/` (over the old one); **SERVER:** `server/install.sh` shows the old and the new fingerprint, `y` |
| the SERVER's OS reinstalled (new host key) | [The SERVER's OS reinstalled](#the-servers-os-reinstalled): the new `keys/servers/<server>.pub` to every CLIENT, every CLIENT's `keys/peers/<client>.pub` back to the SERVER |
| the SERVER got another host name (or Lanstoke runs under another account there) | **SERVER:** `server/install.sh` writes `keys/servers/<new name>.pub`. Copy it into each CLIENT's `keys/servers/`; delete the old `<old name>.pub` there and on the SERVER. **CLIENT:** `LSK_SERVER_NAME=<new name> client/install.sh` (add `LSK_USER=<account>` when the account changed): `lsk.local.conf` still names the old SERVER, and these replace it there. It makes a new key pair `~/.ssh/lsk_<new name>` and asks before replacing `keys/peers/<client>.pub` with it, `y`. Then copy that file to the SERVER and accept it there (steps 4 to 6) |
| a CLIENT must go | **SERVER:** `server/install.sh remove-peer <client>`, and delete `keys/peers/<client>.pub` there |

A private fork whose `.gitignore` admits `keys/**/*.pub` can carry the keys by git instead: the CLIENT
installer then commits its key, you push, and `server/install.sh update` on the SERVER pulls it and
asks.

Requirements: the SERVER runs Linux with systemd, sshd and the Android SDK; the installer adds
`bubblewrap`, `rsync`, a JDK 17+, `jq` and the rest. A CLIENT needs `bash`, `python3`, `ssh`,
`rsync`, `nc` and `git` (Linux or macOS; on Windows, WSL); to sign a release there, a JDK (`keytool`,
`jarsigner`: `JAVA_HOME`, `PATH` or Android Studio's) and, for an APK, the SDK's build-tools (`zipalign`,
`apksigner`: `ANDROID_HOME`, else the usual SDK folder).

## Keep it up to date

| where | command | what it does |
|---|---|---|
| SERVER | `server/install.sh update` | `git pull --ff-only`, then install again; restarts the server if the code changed |
| CLIENT | `client/install.sh update` | `git pull --ff-only`, then install again (the links follow the clone) |
| either | `<side>/install.sh check` | reports every step, changes nothing |
| CLIENT | `lsk-client.sh help \| tail -1` | the commit the SERVER runs, to compare with `git log -1`, and its protocol announcement |
| CLIENT | `lsk-client.sh version` | both sides' protocol numbers, the lowest of the other side's each serves, their commits and whether they fit (exit 2 when they do not, naming the side to update): `PROTOCOL`, CONTRIBUTING.md |
| CLIENT | `lsk-client.sh update --check` | where this clone and the SERVER stand against what is pushed, and whether the SERVER takes `update`; moves nothing |
| CLIENT | `lsk-client.sh --help`, `skill [<name>]`, `check`, `hook` | for a person: every command; the skill's instructions (`SKILL.md`, or a file beside it by name: `reference`, `results`); the setup check (the skill's hook included); the hook run as Claude Code runs it, with what it would tell a session (like `update`, it may move this clone and the SERVER) |
| CLIENT | `lsk-client.sh brief`, `brief --stop`, `statusline` | for Claude Code's settings: a SessionStart hook, a Stop hook, a status line segment (see below) |
| CLIENT | `lsk-client.sh update` | this clone, then the SERVER, fast-forward to what is pushed, without the installer: a clone with local changes or unpushed commits is left as it is; the SERVER only with `LSK_REMOTE_UPDATE=on` in its `lsk.local.conf`, never while a job runs, and its lsk-server restarts when its own code changed (back to the commit before if the new one does not start). Installer changes still need `install.sh update` at that machine. The CLIENT skill runs it once a session, before its first command |
| SERVER | `server/install.sh setup` | make the AVDs and JDKs CLIENTs asked for while `avd create` is off, a `y` for each (`check` lists them) |

`check` on a CLIENT also says when the SERVER runs another commit than the clone.

### Claude Code: hooks and the status line

Three commands on the CLIENT are made for Claude Code's own settings (`~/.claude/settings.json`, or
`$CLAUDE_CONFIG_DIR/settings.json`). They only read `state` (and `queue`) and never move anything.

- **`lsk-client.sh brief`**, a `SessionStart` hook. As a session starts, it tells it one line (at most 200
  characters) when something of this CLIENT runs, waits or is reserved on the SERVER:
  `Lanstoke: on the SERVER for this CLIENT: 1 job running (eta~4m0s), 2 AVDs up (1 not this session's, idle 22m0s); lsk-client.sh state`.
  It prints nothing when nothing runs, when no SERVER is set up, and when the SERVER does not answer within
  5 s; it tries only the address this CLIENT knows, never a scan.
- **`lsk-client.sh brief --stop`**, a `Stop` hook. When a session stops and its label (`LSK_OWNER`, else its
  session id) still has an AVD up or a job running there, you see one line, and the session stops all the same:
  `Lanstoke: this session leaves 1 AVD up (Pixel_8, stops by itself in 48m) and 1 job running (<job-id>): wait, avd stop, or leave them`.
  It says each state once a session, and asks the SERVER only for a session that sent a command from this CLIENT.
- **`lsk-client.sh statusline`**, a segment of at most 60 characters for your status line command:
  `lsk g1/1 e2/2 | job 7m~4m | avd 2 (stops 48m)` (the Gradle and AVD slots taken, this session's job with its
  time and time left, its AVDs and when the first stops by itself, `+N others` for the rest), `lsk free`,
  `lsk ?` (the SERVER did not answer the last try), or nothing with no SERVER set up. It never opens a
  connection: it prints what `~/.cache/lsk/` keeps (`lsk-client.sh state` and `queue` keep their answers there
  too), and when that is 30 s old it asks `state` and `queue` in the background, one at a time.

`client/install.sh` offers each hook on its own and adds it only after a typed `y`; an `n` is kept
(`LSK_BRIEF_HOOK`, `LSK_STOP_HOOK` in `lsk.local.conf`, SETTINGS.md) until `client/install.sh --reconfigure`.
It extends the settings file and leaves the rest of it as it was; a file that is not valid JSON is left
alone, with a warning. `client/install.sh check` and `lsk-client.sh hook` say whether each hook is there, and
`hook` shows what each would say now. The status line is yours to set: Claude Code runs one command for it,
so add the segment to your own script (**CLIENT**, in `~/.claude/statusline.sh`, which gets the session's JSON
on stdin):

```
input="$(cat)"
lsk="$(printf '%s' "$input" | lsk-client.sh statusline 2>/dev/null)"
echo "your line${lsk:+ | $lsk}"
```

with `"statusLine": {"type": "command", "command": "~/.claude/statusline.sh"}` in the settings. Passing the
JSON on gives `statusline` the session's id, so the job and AVD parts are that session's own.

**CLIENT:** `lsk-client.sh view` is the same for a person: a live page of this CLIENT's work on the SERVER (its
jobs with their progress, its AVDs, the SERVER's memory, this CLIENT's recent errors and the results pulled here),
on this machine's 127.0.0.1 behind a token in its URL. It prints the address and opens nothing; `view --open` asks
first (Enter: not now; `N`: never again, `LSK_VIEW_OPEN=never`), and with no terminal it needs `--yes`. While a page
is open it refreshes what the status line keeps, one `state` per 10 s at most however many tabs; with none it asks
nothing and ends 30 min (`LSK_VIEW_IDLE_MIN`) after the last one closed, or at `view stop` (closing the terminal does
not end it); while the SERVER does not answer it asks only what the status line asks, at the address it knows, never a
scan. `view url`, `view status`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/view-client-dark.png">
  <img src="docs/img/view-client-light.png" width="800" alt="The CLIENT page: the SERVER's memory and slots, this CLIENT's jobs with their progress, its AVD, its recent errors and the results pulled here (made-up data)">
</picture>

*The CLIENT page, shown with made-up data.*

### A CLIENT and a SERVER on different versions

The CLIENTs and the SERVER are updated apart, so each side has a protocol number (`PROTOCOL` at the root of the
clone) and the lowest number of the other side's it works with. The SERVER announces its own at the end of
`ping`'s answer and of `help`'s last line (`protocol=<n> accepts=<n> features=<list>`); a CLIENT tells its own
with a leading `v=<n>`, only to a SERVER that lists `v`, and the gate takes it off. A side with no number is
Lanstoke from before the handshake, protocol 1, and every version serves it. What one side does not know of
the other is refused before anything runs, in one `REFUSE` line (exit 2) that names the side to update:

- A word only a newer SERVER knows (`queue=no`, `state`, `setup=`, `avd setup`, `root`, `dismiss-dialogs`,
  `any-owner`, `jobs running`, `jobs mine`, `errors`, `jobs kind=`, `queue`, `queue=<min>`, `reserve`, `watch`, `avd keep`), for an older SERVER, is refused on the CLIENT and never sent: `REFUSE not sent: the SERVER does not know
  "queue=no" (it speaks Lanstoke protocol 1, from before that word). Update the SERVER: SERVER:
  server/install.sh update, or CLIENT: lsk-client.sh update where its user set LSK_REMOTE_UPDATE=on; or send
  the request without it`. Everything else goes on working. That is all a CLIENT with the handshake meets on
  a SERVER from before it.
- A declared number below the other side's lowest: `REFUSE not sent: …` from the CLIENT, which reads the
  SERVER's announcement first, or `REFUSE protocol: this CLIENT speaks Lanstoke protocol <n>; …` from the
  gate; each names the side to update and how. No two versions so far are that far apart (both lowest
  numbers in `PROTOCOL` are 1).
- `ping`, `help` and `update` are never refused for a number, so a pair that does not fit can always be
  repaired.
- A SERVER moved back under a CLIENT that still remembers what the newer one announced: the older SERVER
  refuses the `v=<n>` word before anything runs; the CLIENT forgets the announcement, asks again, and sends
  the request once more without it.

**CLIENT:** `lsk-client.sh version` shows both sides: each one's number and lowest, its commit, the SERVER's
features, then `fit: yes` (and which words it would refuse here before sending), or `fit: no: <why>` (exit 2).
How a number goes up: [CONTRIBUTING.md](CONTRIBUTING.md), "The protocol number".

### Trying a branch before it is merged

A pushed branch can be tried on the SERVER and the CLIENTs before it goes into main, and left again. The
SERVER goes first, at a time no CLIENT's job runs there; the handshake makes either order safe all the same
(a word the other side does not know is refused before anything runs, naming the side to update).

```
git -C <clone> fetch                  # SERVER
git -C <clone> switch <branch>        # SERVER
<clone>/server/install.sh update      # SERVER: takes what is pushed to <branch>, installs again, restarts lsk-server when its code changed
git -C <clone> fetch                  # CLIENT, each, after the SERVER
git -C <clone> switch <branch>        # CLIENT
lsk-client.sh version                 # CLIENT: the SERVER's commit is the branch's, and fit: yes
```

Back to main is the same, with `main` for `<branch>`, the SERVER first again. Before either move, each CLIENT
stops its AVDs and its box (**CLIENT:** `lsk-client.sh avd stop <avd>`, `lsk-client.sh box stop`): a box keeps
the code it started with until it stops, and an AVD the other version started may have its jobs refused until
`avd stop`, then `avd start`. While a clone is on the branch, `update` (the installer's, the job, the CLIENT
skill's once a session) moves it along that branch, never back to main. A branch that changes the installers
(`lib/`) needs **CLIENT:** `client/install.sh update` on each CLIENT as well. The SERVER's records (`~/lsk`) stay through both
moves; `server/tests/local-stack.sh compat-check` checks that each version goes on from what the other wrote,
from main to the branch and back.

### Upgrading from lna

Lanstoke was called lna. Nothing in it reads an old name any more; each installer moves its machine once,
asking before each step, and `install.sh check` lists what still has an old name. Do it in this order:

1. **SERVER**, before the new code is pushed: `LNA_REMOTE_UPDATE` off (or absent) in `lna.local.conf`, so
   no CLIENT's `update` brings it there by itself; no job running.
2. **SERVER:** `git pull --ff-only`, then `server/install.sh install` (not `update`: the installer from
   before starts a file the new code no longer has). It moves the settings file to `lsk.local.conf` with
   its keys renamed, offers to stop the boxes and AVDs still running in `~/lna`, moves `~/lna` to
   `~/lsk` and points the CLIENT key lines at `lsk-ssh-gate` (the same keys: no CLIENT needs a new `y`).
   CLIENTs cannot reach the SERVER from the pull until this ends; a step that cannot finish stops it
   and says what to do.
3. **CLIENT** (each): `git pull --ff-only`, then `client/install.sh install`. It moves the settings file,
   keeps the key pair made before (saved as `LSK_SSH_KEY`: no new key, no new `y`), pins the SERVER's
   host key under `<server>-lsk`, moves `~/.cache/lna`, links `lsk-client.sh` and the skill and removes
   the old links. Until then this CLIENT has no command and no skill.
4. Each app project: `mv .lnaignore .lskignore; mv .lna .lsk`, and `.lsk/` in its `.gitignore` where `.lna/`
   was (`lsk-client.sh` sends nothing from a project that still has either). Scripts and notes that call
   `lna-client.sh` or set `LNA_` variables use `lsk-client.sh` and `LSK_` ones.

### The SERVER's OS reinstalled

A new OS brings a new SSH host key and an empty `~/.ssh/authorized_keys`, so every CLIENT stops at
`not found on this network with its known host key`. Before the wipe, keep the SERVER's
`lsk.local.conf` (git ignores it) and, if you want them, `~/lsk/logs/` and `~/lsk/ws/`. Then:

1. **SERVER:** clone the repository, put `lsk.local.conf` back, run `server/install.sh`. Answer `y` to
   the JDK the CLIENTs' projects pin (17 for most Android projects) and to the sizing it proposes. It
   writes the new `keys/servers/<server>.pub` and prints its fingerprint.
2. **SERVER:** create the AVDs here (Android Studio's Device Manager or `avdmanager`), from the system
   images the CLIENTs' baselines need. Don't copy AVD folders from another machine: a Google Play image
   whose data was booted elsewhere was seen to trust only that machine's adb key and stay
   `device unauthorized` here ([server/README.md](server/README.md), Jobs).
3. **Copy** the new `keys/servers/<server>.pub` into each CLIENT's clone (`keys/servers/`, over the old
   one), and each CLIENT's `keys/peers/<client>.pub` into the SERVER's clone (`keys/peers/`).
4. **CLIENT:** `client/install.sh`. It checks that the SERVER shows the key in the copied file, names
   the old and the new fingerprint, and replaces its pin only if you type `y`. It keeps this CLIENT's
   key pair.
5. **SERVER:** `server/install.sh` again: it asks to accept each CLIENT whose file you copied, `y`.
6. **CLIENT:** `client/install.sh check` says `SERVER <name> answers: PONG …`, and
   `lsk-client.sh version` names the commit you pushed, and says `fit: yes`.

## Who can reach the SERVER

Exactly the CLIENT keys accepted on the SERVER: lines in its `~/.ssh/authorized_keys` that end in
`lsk:<name>` and run `lsk-ssh-gate`, each limited to the SERVER's LAN (`from="<lan>/24"`). A key
gets there only when you type `y` at the SERVER, whether it was found in the SERVER's
`keys/peers/<name>.pub` (a file you copied there) or pasted to `add-peer`. `server/install.sh check` lists them.

- New CLIENT key (a lost laptop, a key rotated with **CLIENT:** `client/install.sh rotate-key`):
  copy the new `keys/peers/<name>.pub` into the SERVER's `keys/peers/`; **SERVER:** `server/install.sh`
  (or `add-peer <name>` with the new line) shows the old and the new fingerprint and asks.
- Revoke a CLIENT: **SERVER:** `server/install.sh remove-peer <name>`, and delete
  `keys/peers/<name>.pub` there if you copied it in.
- The installer touches only lines that run Lanstoke's gate. It backs up `authorized_keys` before every
  change and replaces it in one step.

## Remove it

`clean` first lists what Lanstoke set up on that machine and changes nothing. `--apply` does it after you
type `yes`.

| where | command | removes |
|---|---|---|
| SERVER | `server/install.sh clean --apply` | stops the server, Lanstoke's emulators and sandboxes; removes the CLIENT key lines (other lines stay), `~/lsk` (workspaces, results, logs, token), the sandboxes' `/tmp` folders and `lsk.local.conf` |
| | `… --keep-workspaces` | the same, but keeps `~/lsk/ws` |
| | `… --remove-hold` | also the holders tool, if Lanstoke installed it |
| | `… --remove-ssh-hardening` | also Lanstoke's sshd drop-in: password login comes back |
| CLIENT | `client/install.sh clean --apply` | the links to `lsk-client.sh` and the skill, the pinned host key, the hooks `lsk-client.sh brief` and `brief --stop` from Claude Code's settings (the rest of that file stays), `~/.cache/lsk` (the SERVER's address and protocol announcement, the answers `statusline` reads), `lsk.local.conf` |
| | `… --remove-key` | also the key pair |

Installed packages and the clone stay, and so do the AVDs CLIENTs made (`avd create`) and the SDK packages
they had installed on the SERVER. To start over on the SERVER: `server/install.sh clean --apply`,
then `server/install.sh`. Settings live only in `lsk.local.conf`; files of setups made before the
installers (`~/lsk/lsk.conf`) are not read.

## Repository layout

```
server/                       runs on the SERVER
  install.sh                  set up, update, check, clean, setup; add-peer, remove-peer
  lsk-server.sh               start, stop, restart, status, state, top, view, logs, errors and more (install.sh calls it)
  lsk-server.py               the request server (127.0.0.1)
  lsk-ssh-gate                forced command for CLIENT keys
  lsk-job, lsk_job/           the only thing that does work: jobs, locks, results (lsk_job/: one module per part)
  lsk-boxd                    the per-CLIENT Gradle sandbox
  lsk-netd, lsk-emud          a box's or AVD's network of its own: the filter, the AVD's namespace and adb server
  lsk-logcap                  a box's or AVD's log with a size, read through a pipe outside it
  tools/hold                  the holders tool (local-use check), installed by install.sh
  README.md                   jobs, settings, limits
  tests/smoke-fake-sdk.sh     lsk-job against a fake adb and emulator
  tests/pipe-test.sh          the real lsk-server: dropped and resumed answers, update, the released SERVER beside it
  tests/real-sdk.sh           lsk-job against the real SDK, an AVD and Gradle, on the SERVER
  tests/local-stack.sh        the whole stack on one machine (a UNIX socket, an ssh stand-in), to develop Lanstoke;
                              its checks in tests/local-stack-checks.sh
  tests/reference-suite.sh    the reference suite, from a CLIENT: tests/reference-app/'s AVD tests on the SERVER or its own AVD
  tests/protocol-surface.py   each side's protocol read from the code, held against PROTOCOL (the reading: .txt beside it)
  tests/skill-coverage.py     the CLIENT skill names every job, word and command the code takes
  tests/bench-client-tokens.sh, tests/bench_tokens.py   the harness of benchmarks/
client/                       runs on each CLIENT
  install.sh                  set up, update, check, clean; rotate-key
  lsk-client.sh               finds the SERVER, pushes code, runs jobs, pulls results
  lsk-sign.py                 signs a release bundle or APK on the CLIENT (sign, release); the key stays there
  lsk-results.py              the results index on the CLIENT (results, results sync, each pull's line)
  lsk-state.awk               reads state's answer in short: the skill's hook, brief, brief --stop, statusline
  answer-lines.tsv            the lines a brief answer keeps, and those it leaves out
  CLIENT-SETUP.md             setup, written for the CLIENT's Claude Code session
  skills/lsk-android-remote/  the Claude Code skill CLIENTs use: SKILL.md, loaded each session; reference.md and
                              results.md, read when SKILL.md sends a session there
  tests/client-test.sh        lsk-client.sh against a fake ssh; tests/answer-caps.tsv: each answer's cap
  tests/answer-lines.py       every line the SERVER can send is kept or left out by answer-lines.tsv
lib/lsk_setup.py              both installers
lib/lsk-view.py, lsk-view.html  the live status page (lsk-server.sh view, lsk-client.sh view), on 127.0.0.1 only
lib/tests/install-test.sh     the installers in a fake home (answers typed by lib/tests/ptyrun.py)
lib/tests/public-guard-test.sh  the public guard (.claude/hooks/public_guard.py)
lib/tests/view-qa.mjs         layout QA of a running live status page in headless Chromium (a dev check, not a suite)
PROTOCOL                      both sides' protocol numbers (the handshake; CONTRIBUTING.md)
benchmarks/                   measured effects of a change (what a CLIENT's Claude session spends)
docs/img/                     the live status pages' previews (made-up data, light and dark)
keys/README.md                why keys/ stays on each machine (git ignores the rest of keys/)
keys/peers/<name>.pub         CLIENT public keys (accepted only by a y on the SERVER), local
keys/servers/<name>.pub       SERVER host keys, so a CLIENT can check what it connects to, local
lsk.local.conf                this machine's settings (written by the installer, not committed)
SETTINGS.md                   every key of lsk.local.conf: default, what it does, when it takes effect
SECURITY.md, CONTRIBUTING.md  what counts as a vulnerability; how to contribute, the tests, the protocol number
ROADMAP.md                    the plan for this version, and where each step stands
.claude/                      instructions and notes for Claude Code working on this repo
```

## Tests

```
bash server/tests/smoke-fake-sdk.sh    # lsk-job: arguments, refusals, bookkeeping, local-use check;
                                       # cancel and box stop in a real bubblewrap box, push dates via
                                       # real rsync + rrsync (each skipped, and said so, where missing);
                                       # then skill-coverage.py, protocol-surface.py (and its --selftest)
                                       # and client/tests/answer-lines.py
bash server/tests/pipe-test.sh         # the real lsk-server: dropped and resumed answers, restarts, update,
                                       # on a UNIX socket (LSK_SOCKET), the handshake with the released SERVER
bash client/tests/client-test.sh       # lsk-client.sh: exit codes, pull, shot, settings, edits mid-job, brief
                                       # answers, the handshake, sign and release, and every answer a session
                                       # reads within its cap (client/tests/answer-caps.tsv);
                                       # client/tests/answer-lines.py: every line the SERVER can send is kept
                                       # or left out by name
bash lib/tests/install-test.sh         # both installers, with stub sudo/systemctl/ssh in a fake home
bash lib/tests/public-guard-test.sh    # the public guard
node --experimental-websocket lib/tests/view-qa.mjs <page-url> 60 <out-dir> <name>   # a live page: no key twice, nothing outside its panel, 1280x800, light and dark
bash server/tests/local-stack.sh selftest   # the local stack below: CLIENT to lsk-job and back
```

None of them needs a network, a real SDK or root (`view-qa.mjs`, a dev check, needs Node 20+, Chromium and a page
started by `view`): a check that needs a tool this machine lacks (a JDK's
`jarsigner`, the SDK's `apksigner`) is skipped, and says so. [CONTRIBUTING.md](CONTRIBUTING.md) says when to
run which.

To develop Lanstoke itself, `server/tests/local-stack.sh up` starts the whole stack on one machine: the real
`lsk-client.sh` of two simulated CLIENTs, the real gate, `lsk-server.py` (on a UNIX socket, no TCP port) and
`lsk-job`; only sshd is replaced, by an `ssh` stand-in. `local-stack.sh @a build tiny assembleDebug` runs a
command as CLIENT a, on fixture projects whose `gradlew` is a script; `--ref <commit>` runs an older commit's
code, for a before and after. It uses nothing outside its own folder (no `~/.ssh`, no SERVER). As started by
`up`, on stub SDK tools, it tests neither sshd nor the box nor a real AVD; its header says what else it leaves
out. `local-stack.sh compat-check` runs a SERVER upgraded and rolled back over its records, and a CLIENT and a
SERVER on different code. `local-stack.sh real-check` is its real mode: the real box on a network of its own,
this machine's SDK read-only, throwaway AVDs made in its own folder, the reference app (below); only inside a
capped scope, and never while another session holds an AVD, a device or a build (`--dry-run` first). Neither
proves sshd's forced command, the SERVER's own hardware and load, its installer or its own use coming first: a
pull request says what has run for real between two machines, what in the local stack's real mode, and what
only against the fake SDK.

On the SERVER, after `server/install.sh` and with no CLIENT using it, one more test drives `lsk-job` against
the real SDK, an AVD, the box and Gradle (a temp home, no SSH; it needs a network for Gradle):

```
LSK_REAL_AVD=<avd> LSK_REAL_WRAPPER=<a project with a Gradle 8.8+ wrapper> server/tests/real-sdk.sh
```

Add `LSK_REAL_APP_APK`, `LSK_REAL_TEST_APK`, `LSK_REAL_RUNNER=<test-pkg>/<runner>`, `LSK_REAL_CLASS` and the
two Orchestrator APKs (`LSK_REAL_ORCH_APK`, `LSK_REAL_SERVICES_APK`, from the Gradle cache:
`androidx.test/orchestrator`, `androidx.test.services/test-services`) to run `instrument` and
`orchestrate` too. The script's header lists every setting.

From a CLIENT, the reference suite checks what the SERVER's AVDs give a test: a validated network, screenshots that
are not null, an activity that starts in time, no system dialog over the app (and Robolectric's download in the box).
It runs the instrumented tests of a small app in this repository on the SERVER, in three cases (one AVD idle, one
beside a build, two AVDs at once), or once on the CLIENT's own AVD, to compare. It reaches the real SERVER, so only a
person starts it; `--dry-run` shows what it would send ([server/tests/reference-app/README.md](server/tests/reference-app/README.md)):

```
server/tests/reference-suite.sh server --avd <avd> --avd2 <another avd> [--runs 3]   # CLIENT, against the SERVER
server/tests/reference-suite.sh local                                                 # CLIENT, its own AVD
```

`benchmarks/` holds measurements of a change, e.g. what the APK hashes in every answer saved a CLIENT's
Claude session ([apk-hashes-client-tokens.md](benchmarks/apk-hashes-client-tokens.md)); the harness is
`server/tests/bench-client-tokens.sh`.

## Secrets

None are in this repository. Private keys stay in each machine's `~/.ssh`; the server's token stays
in `~/lsk` on the SERVER. Git ignores `keys/` (all but its README), and `.gitignore` keeps key,
token and per-machine settings files out.

## License

Apache License 2.0: see [LICENSE](LICENSE). Copyright 2026 Rafał Stańczuk and the
Lanstoke contributors ([NOTICE](NOTICE), [AUTHORS](AUTHORS)). A contribution is
accepted under the same license (section 5 of the license); add your name to AUTHORS with your first
one. Each source file carries an `SPDX-License-Identifier: Apache-2.0` line; `server/tools/hold` is
covered by LICENSE as well.

Android is a trademark of Google LLC.

## Contact

Rafał Stańczuk: <https://stanczuk.it>. Report a security issue privately through GitHub instead
([SECURITY.md](SECURITY.md)).
