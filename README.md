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
   `avdmanager`; it prints how to add them), sets up sshd, starts the Lanstoke server, and writes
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
CLIENTs asked for (AVDs, JDKs), `server/lsk-server.sh errors` for what went wrong.

### CLIENT (each machine that sends work)

1. **CLIENT:** clone this repository.
2. **Copy** the SERVER's `keys/servers/<server>.pub` into this clone, folder `keys/servers/`.
3. **CLIENT:** in the clone run `client/install.sh`. It asks this CLIENT's name and where the Claude
   skill goes, makes the SSH key, pins the SERVER's host key and names the file to copy.
4. **Copy** `keys/peers/<client>.pub` into the SERVER's clone (`keys/peers/`); the SERVER's user runs
   `server/install.sh` there and types `y` (SERVER step 4).
5. **CLIENT:** `client/install.sh check` ends with `SERVER <name> answers: PONG …`.
6. **CLIENT:** in a Claude Code session, ask for a build or a test "on the Lanstoke server": the
   `lsk-android-remote` skill does the rest. By hand: `lsk-client.sh status`, then
   `lsk-client.sh build <project-dir> assembleDebug`.

Later on the CLIENT: `client/install.sh update`; `lsk-client.sh help | tail -1` names the commit the
SERVER runs.

## Capabilities

What a CLIENT's Claude session can do on the SERVER, through `lsk-client.sh`:

| area | what | how |
|---|---|---|
| code | send a project; only changes travel (rsync), the SERVER keeps its build dirs | `push <dir> [name]` |
| Gradle | any task, with the flags the SERVER allows; a warm daemon per CLIENT; errors summarised | `build <dir> <tasks>` (push + build + pull) |
| unit tests, lint | `testDebugUnitTest --tests …`, `lintDebug` … ; reports come back | `build <dir> <tasks>` |
| instrumented tests | starts or reuses an AVD, runs `connectedDebugAndroidTest`, pulls reports, logcat and crashes | `itest <dir> <avd> [install=replace] [tasks]` |
| build here, test there | upload APKs built on the CLIENT, install them, `am instrument` with arguments, or through the AndroidX Test Orchestrator | `install <avd> [queryable] [replace] <apk>…`, `device <avd> instrument / orchestrate …` |
| emulators | list (emulator version, each AVD's system image), boot headless, cold and `-read-only` (the AVD's disk images and snapshots stay unchanged; the emulator still rewrites its launch files there, as every boot does) with a software GPU mode, stop; at most `LSK_MAX_EMUS` at once; wipe the data of an AVD, or remove an app from it for good, where the SERVER's user allows it | `avd list / start [gpu=…] / stop / log / wipe / uninstall` |
| custom AVDs | each AVD's image, device, RAM, data size, disk use and the memory it needs to run, so a session reuses one that fits; when none does, a new AVD from an image and device profile with its own RAM, data size, cores, keyboard (the image downloaded if missing), within the SERVER's disk limits, where its user allows it (else the order waits for them); delete one you made | `avd list / images / create / delete` |
| driving the app | install, launch, clear, stop; tap, swipe, text, key; fingerprint touch; reboot | `device <avd> …` |
| looking at the app | screenshot, UI hierarchy dump, logcat (filtered, buffer size), files from `/sdcard`; clear TestStorage outputs | `shot`, `device <avd> ui-dump / logcat / logcat-size / pull / clear-outputs` |
| guest shell | a fixed list of commands (am, cmd, dumpsys, settings, locksettings …), plain words | `device <avd> shell …` |
| SDK | list packages; install platforms, build-tools, NDK, CMake (system images only through `avd create`); a build that lacks a platform or build-tools package gets it installed and runs once more (`LSK_SDK_AUTO_INSTALL`) | `sdk list / install` |
| which build | every APK a build sends back, every APK a test ran (read from the AVD before `instrument` runs, or the APKs a test job did not rebuild) and every file `install` put on the AVD is named with its SHA-256 in the answer; `_out/<id>/SHA256SUMS` lists a job's packages | `sha256=` in `artifact:` lines and `RESULT` |
| bookkeeping | capacity (load, memory, builds and AVDs running and allowed, how many of each can start now), disk free for the SDK and AVDs, JDKs, AVDs, locks; past jobs, their logs; cancel one | `status`, `jobs`, `log`, `cancel` |
| cleaning up | a CLIENT deletes its own pushed project (with its build dirs; refused while it builds), the results of its finished jobs, its uploads | `remove <project> / _out [<id>] / _in` |
| updates | the CLIENT's clone, then the SERVER, fast-forward to what is pushed; the SERVER only where its user turned that on (`LSK_REMOTE_UPDATE=on`); the CLIENT skill does it once a session | `update` |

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
- **The SERVER's own use comes first.** With the holders tool installed (`server/install.sh` offers
  it), an AVD or a build that the SERVER's user or a Claude session there is using makes Lanstoke wait or
  refuse.
- **Builds share the SERVER by measure**: `LSK_MAX_GRADLE` at once (one unless its user allows more),
  never two in one project, a second only with enough free memory, each sized from the load; queued;
  time caps on every job; idle emulators and sandboxes stop by themselves.
- **AVDs stay as they are.** Lanstoke boots them `-read-only`; only `avd wipe` and `avd uninstall` change
  one, and only an AVD the SERVER's user listed for that job (`LSK_WIPE_AVDS`, `LSK_UNINSTALL_AVDS`)
  or one a CLIENT made, while no emulator runs it. `avd create` only adds AVDs, up to a count and
  never below a free-disk limit; with `LSK_AVD_CREATE=off` the order waits for `server/install.sh setup`.
- **Nothing listens on the LAN besides sshd.** The job server itself listens on 127.0.0.1.
- **Every error is logged on the SERVER.** Each refusal, failed job and crash (with its traceback)
  goes to `~/lsk/logs/errors.log` there, with the CLIENT and the job's words; `server/lsk-server.sh
  errors` shows the latest ([server/README.md](server/README.md), Logs).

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
| AVDs | headless, cold, `-read-only` |
| holders tool | `hold who`, where installed: the SERVER's own use comes first |

The CLIENT finds the SERVER by its SSH **host key**, not its IP address: by the last address that
worked, by its mDNS name `<server>.local`, or by a scan of the LAN. DHCP address changes don't
matter.

One `lsk-client.sh build`: push, run, pull. A dropped connection picks the answer up where it broke.

```mermaid
sequenceDiagram
  participant C as lsk-client.sh on the CLIENT
  participant G as sshd and lsk-ssh-gate
  participant J as lsk-server.py and lsk-job
  participant B as the CLIENT's box
  C->>G: push: rsync, only the changed files
  C->>G: stream gradle project tasks
  G->>J: the job words, to 127.0.0.1
  Note over J: check each word,<br/>a free slot, hold who
  J->>B: run Gradle
  B-->>J: output and exit code
  J-->>G: the output as it comes
  G-->>C: passed on, the exit code last
  C->>G: pull: rsync of the job's _out folder
```

With `LSK_NETWORK=own` (the default), each box and each AVD has a network of its own. A build or an
app under test reaches public addresses only, never the SERVER or its LAN.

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
an adb server: its own AVD's.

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
6. **CLIENT:** `client/install.sh check` ends with `SERVER <server> answers: PONG …`.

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
`rsync`, `nc` and `git` (Linux or macOS; on Windows, WSL).

## Keep it up to date

| where | command | what it does |
|---|---|---|
| SERVER | `server/install.sh update` | `git pull --ff-only`, then install again; restarts the server if the code changed |
| CLIENT | `client/install.sh update` | `git pull --ff-only`, then install again (the links follow the clone) |
| either | `<side>/install.sh check` | reports every step, changes nothing |
| CLIENT | `lsk-client.sh help \| tail -1` | the commit the SERVER runs, to compare with `git log -1` |
| CLIENT | `lsk-client.sh update --check` | where this clone and the SERVER stand against what is pushed, and whether the SERVER takes `update`; moves nothing |
| CLIENT | `lsk-client.sh --help`, `skill`, `check`, `hook` | for a person: every command; the skill's instructions; the setup check (the skill's hook included); the hook run as Claude Code runs it, with what it would tell a session (like `update`, it may move this clone and the SERVER) |
| CLIENT | `lsk-client.sh update` | this clone, then the SERVER, fast-forward to what is pushed, without the installer: a clone with local changes or unpushed commits is left as it is; the SERVER only with `LSK_REMOTE_UPDATE=on` in its `lsk.local.conf`, never while a job runs, and its lsk-server restarts when its own code changed (back to the commit before if the new one does not start). Installer changes still need `install.sh update` at that machine. The CLIENT skill runs it once a session, before its first command |
| SERVER | `server/install.sh setup` | make the AVDs CLIENTs ordered while `avd create` is off, a `y` for each (`check` lists them) |

`check` on a CLIENT also says when the SERVER runs another commit than the clone.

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
6. **CLIENT:** `client/install.sh check` ends with `SERVER <name> answers: PONG …`, and
   `lsk-client.sh help | tail -1` names the commit you pushed.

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
| CLIENT | `client/install.sh clean --apply` | the links to `lsk-client.sh` and the skill, the pinned host key, the address cache, `lsk.local.conf` |
| | `… --remove-key` | also the key pair |

Installed packages and the clone stay. To start over on the SERVER: `server/install.sh clean --apply`,
then `server/install.sh`. Settings live only in `lsk.local.conf`; files of setups made before the
installers (`~/lsk/lsk.conf`) are not read.

## Repository layout

```
server/                       runs on the SERVER
  install.sh                  set up, update, check, clean; add-peer, remove-peer
  lsk-server.sh               start, stop, restart, status, logs (install.sh calls it)
  lsk-server.py               the request server (127.0.0.1)
  lsk-ssh-gate                forced command for CLIENT keys
  lsk-job                     the only thing that does work: jobs, locks, results
  lsk-boxd                    the per-CLIENT Gradle sandbox
  lsk-netd, lsk-emud          a box's or AVD's network of its own: the filter, the AVD's namespace
  tools/hold                  the holders tool (local-use check), installed by install.sh
  README.md                   jobs, settings, limits
  tests/smoke-fake-sdk.sh     lsk-job against a fake adb and emulator
client/                       runs on each CLIENT
  install.sh                  set up, update, check, clean; rotate-key
  lsk-client.sh               finds the SERVER, pushes code, runs jobs, pulls results
  CLIENT-SETUP.md             setup, written for the CLIENT's Claude Code session
  skills/lsk-android-remote/  the Claude Code skill CLIENTs use
  tests/client-test.sh        lsk-client.sh against a fake ssh
lib/lsk_setup.py              both installers
lib/tests/install-test.sh     the installers in a fake home
benchmarks/                   measured effects of a change (what a CLIENT's Claude session spends)
keys/README.md                why keys/ stays on each machine (git ignores the rest of keys/)
keys/peers/<name>.pub         CLIENT public keys (accepted only by a y on the SERVER), local
keys/servers/<name>.pub       SERVER host keys, so a CLIENT can check what it connects to, local
lsk.local.conf                this machine's settings (written by the installer, not committed)
SETTINGS.md                   every key of lsk.local.conf: default, what it does, when it takes effect
.claude/                      instructions and notes for Claude Code working on this repo
```

## Tests

```
bash server/tests/smoke-fake-sdk.sh    # lsk-job: arguments, refusals, bookkeeping, local-use check;
                                       # cancel and box stop in a real bubblewrap box, push dates via
                                       # real rsync + rrsync (each skipped, and said so, where missing)
bash client/tests/client-test.sh       # lsk-client.sh: exit codes, pull, shot, settings, edits mid-job
bash lib/tests/install-test.sh         # both installers, with stub sudo/systemctl/ssh in a fake home
```

None of them needs a network, a real SDK or root. They don't prove real adb or emulator
behaviour: a pull request says what has run for real between two machines and what only against the fake
SDK.

On the SERVER, after `server/install.sh` and with no CLIENT using it, one more test drives `lsk-job` against
the real SDK, an AVD, the box and Gradle (a temp home, no SSH; it needs a network for Gradle):

```
LSK_REAL_AVD=<avd> LSK_REAL_WRAPPER=<a project with a Gradle 8.8+ wrapper> server/tests/real-sdk.sh
```

Add `LSK_REAL_APP_APK`, `LSK_REAL_TEST_APK`, `LSK_REAL_RUNNER=<test-pkg>/<runner>`, `LSK_REAL_CLASS` and the
two Orchestrator APKs (`LSK_REAL_ORCH_APK`, `LSK_REAL_SERVICES_APK`, from the Gradle cache:
`androidx.test/orchestrator`, `androidx.test.services/test-services`) to run `instrument` and
`orchestrate` too. The script's header lists every setting.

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
