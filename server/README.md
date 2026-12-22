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
| `lsk-server.sh` | control: `start` `stop` `restart` `status` `state` `top` `view` `where` `logs` `errors [n]` `fg` `token` `keys` `peers` `add-key` `del-key` |
| `lsk-server.py` | the server. Listens on 127.0.0.1:8765 by default. Logs every request |
| `lsk-ssh-gate` | forced command for CLIENT keys; forwards to the server, refuses if it is stopped |
| `lsk-job` | the only thing that runs jobs. Fixed allowlist, `flock` locks, `timeout` caps |
| `lsk-boxd` | each CLIENT's bubblewrap sandbox ("box"), where Gradle runs |
| `lsk-netd` | the filter of a box's or AVD's network of its own (`LSK_NETWORK=own`): an HTTP proxy and a DNS relay on UNIX sockets, to public IPv4 addresses only; for an AVD it also binds the run folder's sockets, seals the folder and sets the namespace up from outside (`--setup-ns`) |
| `lsk-emud` | runs in an AVD's network namespace: its own adb server (on the socket `lsk-netd` passes in), the relays to `lsk-netd`, the console words Lanstoke sends (`kill`, `finger`) |
| `lsk-logcap` | reads a box's output, or an AVD chain's in a network of its own, from a pipe outside the box or view and writes it into its log, within `LSK_LOG_MAX_MB` |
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
`LSK_MAX_EMUS` (about 4 GB per AVD after 6 GB for your own use, and no more AVDs than the CPU rule admits),
`LSK_MAX_GRADLE` (2 from 8 CPUs and 24 GB, else 1) and `LSK_CPUS_PER_AVD` (1 below 4 CPUs, else a quarter of the
CPUs, 2 to 4), saved after a `y`; a setting already in the file is never proposed again. It starts the server and
prints what a CLIENT needs: the SERVER's name, address, account and host-key fingerprint.

The server does not start at boot: after a reboot run `server/install.sh` (or
`server/lsk-server.sh start`). `lsk-server.sh logs` follows `~/lsk/logs/server.log`, an update included:
a viewer already open shows `UPDATE` lines (who, from which commit to which, the restart or the way back),
the stop and the new lsk-server, and keeps following. `logs/updates.log` keeps the updates alone.

From a CLIENT, `lsk-client.sh help | tail -1` prints `lsk-server commit <hash>`: the commit the
SERVER runs (`-dirty` = files changed there), then its protocol announcement, as `ping`'s answer ends:
`protocol=<n> accepts=<n> features=<list>` from `PROTOCOL` (its number, the lowest CLIENT number it
serves, what it took on after protocol 1). A CLIENT tells its own number with a leading word `v=<n>`,
which `lsk-ssh-gate` takes off (lsk-job never sees it; `server.log` names it, `JOB start ... protocol=<n>`);
a number below `SERVER_ACCEPTS_MIN` gets `REFUSE protocol: ...` (exit 2) before anything runs, but never
for `ping`, `help`, `update` or `events`. No number is protocol 1, served. `lsk-client.sh version` shows
both sides. The rules for a number: CONTRIBUTING.md, "The protocol number". A running box keeps its old mounts and its old
`lsk-boxd` until it stops (`lsk-client.sh box stop`, or 30 min idle).

## Logs: where every error ends up

All on the SERVER, under `~/lsk/logs/` (`LSK_HOME/logs`):

| file | what is in it |
|---|---|
| `errors.log` | **every refusal, failure and crash**, one entry each: time, who wrote it (`lsk-job`, `lsk-server`, `lsk-ssh-gate`), `id=<job-id>` once the request has a job record, the kind (`REFUSE`, `FAIL`, `ERROR`, `CANCEL`, `DENY`, `DOWN`, `HUNG`, `JOB`, `SYNC`, `AVD`: an emulator Lanstoke started that ended with no stop from Lanstoke, with its exit code and last errors; `RECORD`: a job's or an AVD's record that could not be read, moved aside to `<name>.broken` and skipped from then on; `REACH`: a start the reach barrier refused, with each path; `ADB`: what a box's adb asked for that its bridge refused; `BOX`: a box that could not be recorded or stopped answering; `QUEUE`: a ticket of the line that could not be read, moved aside to `<name>.broken`; `RESERVE`: an AVD window that could not be marked as used, or a sweep of the windows that failed), the CLIENT, the job's words, the message; under it, indented, a failed job's last 40 lines or a crash's full traceback. Past 5 MB it moves to `errors.log.1` |
| `server.log` | every request: who, which job, its exit code and last line; a CLIENT that went away before its answer (a WARN line, not a crash); why the server stopped |
| `server.out` | the server process's own output (a crash at start) |
| `view.out` | the live status page's own output (`lsk-server.sh view`; a failed start names it) |
| `../events/<stream-id>.log` | a command's whole answer as it went out (`lsk-server.py` makes the file its stdout; `.json` beside it: who, the words with each `env=` value left out, pid, exit code); kept 3 days |
| `<job-id>.log` | a Gradle, test or device job's whole output (also `_out/<id>/job.log` in the CLIENT's workspace, and `errors.txt` with the build errors) |
| `box-<client>.log` | a CLIENT's box: when it came up, stopped or idled out, and bwrap's errors when it did not start. The box writes it only through a pipe that `lsk-logcap` reads outside the box (a file given to the box as its output, the box could reopen through `/proc` and fill the disk with); what earlier runs left counts against `LSK_LOG_MAX_MB`, and before it would be passed the file moves to `box-<client>.log.1` |
| `emu-<avd>.log` | an emulator's own log: why an AVD would not boot. An AVD in a network of its own writes it only through a pipe that `lsk-logcap` reads outside its view (given the file, a process in the view could reopen it through `/proc`, read an earlier run's lines, another CLIENT's, cut it or fill the disk); it holds at most `LSK_LOG_MAX_MB`, and past its first part the rest shows only once the AVD has stopped (`avd log` meanwhile shows the first part) |
| `net-box-<client>.log`, `net-avd-<avd>.log` | a box's or AVD's network of its own: when it came up and went down, each address it reached (`OK`) or was refused (`REFUSED`: this host, the LAN, IPv6, a malformed request), one line per address (or kind of malformed request) and verdict every 10 minutes; what earlier runs left counts against `LSK_LOG_MAX_MB`, and before it would be passed the file moves to `.1` |
| `avd-changes.log` | each `avd wipe`, `avd uninstall`, `avd create`, `avd delete`, before it is done |
| `updates.log` | each `update`: who asked, from which commit to which, the restart, or the way back to the commit before |
| `install.log` | each `server/install.sh` run but `check`: its commit, every line it printed, each question and the answer typed |

A job's answer, a job's log, a box's log, an AVD's log (a network of its own) and a network log each hold at most `LSK_LOG_MAX_MB` (64) MB: what a build
prints, or what a box asks for, can be endless. Past that only its first part and its last part (a quarter, at most 4
MB) are kept, with a line between them: `dropped: <n> bytes of this output here (it passed LSK_LOG_MAX_MB=<m>): its first
<a> and its last <b> bytes are kept`. A job's own error lines and its `RESULT` come after the cut, so they always show.

`server/lsk-server.sh errors [n]` prints the last entries of `errors.log`; `status` (also from a
CLIENT) counts the last day's refusals, failures and crashes by kind (`errors 24h: yours …; all CLIENTs …`), a CLIENT
reads its own with `errors mine|client`, and `server/install.sh check` the last week's, warning when a
crash is among them. `~/lsk/setup-requests.txt` holds what CLIENTs asked for that only the SERVER's
user sets up (`server/install.sh setup`). On a CLIENT, `client/install.sh` keeps its own runs in
`~/.cache/lsk/install.log`; an `ERROR lsk-job …` line there means the SERVER crashed on that job
(`lsk-client.sh` exits 1) and logged the traceback.

Everything else Lanstoke keeps on the SERVER is under `~/lsk/` too (`LSK_HOME`):

| file or folder | what is in it |
|---|---|
| `server.pid`, `server.beat`, `server.token` | lsk-server's pid (removed by `lsk-server.sh stop`), its heartbeat (written every 10 s, 0600) and the token the gate sends it |
| `ws/<client>/` | a CLIENT's workspace: its pushed projects, `_out/<job-id>/` (each job's results), `_in/` (its uploads) |
| `pushed/<client>/<project>` | when that project's last push ended (`lsk-ssh-gate` writes it; `projects` reads it) |
| `box/<client>/` | a CLIENT's box: its home (`home/`: the Gradle home with its caches, `~/.m2`) and its sockets (`box.sock`, `net.sock`, `adb.sock`) |
| `boxnet/<client>.mode`, `.hosts`, `.idle`, `.used` | which network a box started on, its `/etc/hosts` and the idle limit it started with, out of the box's reach; its last use (M-8: the job and its label; M-11: when its last command ended, for its `stops-in=`) |
| `jobs/<id>.json`, `jobs/<id>.progress`, `jobs/<id>.stopped_by`, `jobs/<id>.changes` | each job's record (who, words, pid with its boot and start time, status, phases, a build's count of Gradle tasks), a running job's progress, written by its watcher, who ended it with `any-owner` (M-8), and its change lines for `follow` (M-3, below; appended by the job), removed with its record |
| `db/index.db` | the read model: an SQLite index of the job records (W-2, below); safe to remove |
| `events/` | each command's answer and its record (above), kept 3 days |
| `emus/<avd>.json`, `emus/<avd>.root` | a running AVD's state (who, serial, pid with its boot and start time, GPU mode, the versions read at boot, its last use and how long `avd keep for=` held it), and the mark of a run with root on it |
| `emus/<avd>@<random>.d`, `.d.tmp` | an AVD's run folder in a network of its own (its sockets, sealed 0500) and, beside it, its adb server's log and the view's `/tmp`; a new name at each start, removed at its stop |
| `emus/ram/<avd>.json`, `emus/stopped/<avd>.json` | the RAM the emulator's log named at an AVD's last boot (L-33), and why and by whom the AVD last stopped |
| `emus/warned/<avd>.json`, `emus/warned/_limits` | (M-11) the reaper's note on each running AVD, rewritten when it changes: when it stops it as idle for the idle period it saw (its start, last use, keep), whether a build of its CLIENT holds it (`held`) and the one lead an idle period gets after the first such build (`grace`), and the idle limit and lead it ran with (`_limits`: those alone, for an AVD it has no note on yet); `follow owner=<label> idle` reads them; removed once the AVD stopped or started again |
| `pidns/` | the PID namespaces of running boxes and AVDs of their own network (S-6) |
| `locks/<name>.lock`, `.owner`, `locks/reserved/` | the flock files, who holds each, and the builds a test reserved while its AVD boots |
| `queue/gradle/`, `queue/emus/`, `queue/reservations/` | the tickets of the jobs in line (M-9), and the AVD windows (M-10: `r<n>.json`, and `last`, the last number given) |
| `setups/<client>/<name>.json` | a CLIENT's saved AVD setups (L-34) |
| `created/<avd>.json` | each AVD a CLIENT made with `avd create`, and for whom |
| `setup-requests.txt` | what CLIENTs asked for that only this host's user sets up (`server/install.sh setup`) |
| `view.json` | the running live status page's port, token and pid (0600; `view url`, `view status` and `view stop` read it) |
| `reach.json` | the last reach audit's verdict, for `status` |
| `sdk-half/` | the folders of unfinished SDK installs, moved aside |
| `tmp/` | a job's own copies while it runs: an APK it installs, a pull, a setup's file; removed at its end |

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

Queries (`ping`, `help`, `status`, `projects`, `jobs`, `log`, `state`, `errors`, `queue`, `events`, `follow`,
`avd list|images|log`, `sdk list`, `reserve list`) only read; their answer comes straight from `lsk-job` (`events` and `follow` from
`lsk-server.py`). Every other request is a command:
`lsk-server.py` gives it its own event file in `~/lsk/events/` as stdout and sends that file as it
grows. A CLIENT that goes away, a dead link or a restart of `lsk-server` (an update) never blocks a
command or loses its output. `lsk-client.sh` asks for the rest (`events`) once the SERVER answers again.
A reader that stops taking the answer is let go: by `lsk-server.py` after `LSK_WRITE_TIMEOUT` seconds
(120, its environment), by `lsk-ssh-gate` after `LSK_GATE_STALL_S` (300, `lsk.local.conf`).

Sessions of one CLIENT (M-8): a command's second word may be `owner=<label>` (1 to 32 of `A-Z a-z 0-9 . _ -`),
which `lsk-client.sh` adds for a SERVER that announces `owner`. `lsk-job` takes it out before the job reads its
words and keeps it in the job's record, the AVD's state, the owner file of each lock it takes and the box's last use
(`~/lsk/boxnet/<client>.used`). That CLIENT sees it (`jobs`, `state`, `avd list`, `status`'s locks, a stop's record);
another CLIENT never does. `avd stop`, `box stop` and `cancel` of what another label of the same CLIENT started, and
`avd stop` of an AVD a job of another label runs on, are refused in one line (at most 240 bytes) that names the label
and `any-owner`, which stops it anyway. Each job of another label that ends so (a cancel once its signal is
delivered; a `box stop` the builds that hold a Gradle slot and run in the box, never one that waits for a slot or for
local use; an `avd stop` the jobs on that AVD, once it stopped) gets `<cancel|box stop|avd stop> by owner=<label>
(any-owner)` beside its record (`jobs/<id>.stopped_by`, written whole; never in the record, which only its own job
writes), shown before its summary in `jobs` and `state` and kept in the index. A request with no label, or an item with none, goes as before, and the reaper and this host's own user are
never refused for a label. The label is what the CLIENT says it is: it keeps honest sessions apart, it is no
permission.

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
| `ping` | `PONG <server> <time> peer=<you>`, then this SERVER's announcement ` protocol=<n> accepts=<n> features=<list>` (none when `PROTOCOL` cannot be read) | none |
| `help` | the job list, the md5 of `lsk-job` and its modules in `lsk_job/`, and `lsk-server commit <hash>` with the announcement `ping` ends with | none |
| `status` | a `capacity:` line (CPUs, load, available memory, Gradle jobs and emulators running and allowed, and `can start now: gradle <n>, emulators <n>`: how many of each would start without waiting, from the free slots, the memory each needs, both counted from the same memory, the CPUs (`LSK_CPUS_PER_AVD`), and this host's own Gradle use, with the reason that limits each: `slots full`, `memory`, `cpus`, `local use`), load, memory, disk free, the box's `/tmp`, `lsk-job`'s md5, the `java:` line (the JDK Gradle runs on, and whether the box mounts it), the JDKs the box sees, SDK (platforms, build-tools, NDK, CMake; unfinished installs apart), `sdk auto install:`, whether the Command-line Tools `android` and `avdmanager` are there, since when lsk-server runs, `update from CLIENTs:`, the `sandbox:` line with your box, the `network:` line, the `reach barrier:` line, AVDs (and which a CLIENT may wipe or uninstall from), the `avd create:` line (on or off, AVDs made by CLIENTs, disk free for the SDK and the AVD folder), `errors 24h: yours ERROR <n> FAIL <n> REFUSE <n>; all CLIENTs ERROR <n> FAIL <n> REFUSE <n> (errors mine\|client)` (the last day's crashes, failures and refusals in `errors.log`: the asking CLIENT's, and every CLIENT's, never this host's own user's or the reaper's), the emulator's version, whether local use is checked, your running emulators, locks; another CLIENT's emulators and locks only counted (`other CLIENTs: <n> AVDs running, <m> locks held`); your projects | none |
| `events <stream-id> [from=<byte>]` | the rest of a command's answer, from a byte on, until the command ends; then `END <stream-id> exit=<n>`. Served by `lsk-server.py` itself, from `~/lsk/events/`, for the asking CLIENT's own streams; `lsk-client.sh` sends it after a dropped connection | none |
| `projects` / `jobs [running] [owner=<label>] [kind=<kind>[,<kind>...]]` / `log <job-id> [n]` / `cancel <job-id> [any-owner]` | your pushed projects and when each push ended (`lsk-ssh-gate` dates it in `~/lsk/pushed/<client>/`) / recent jobs, each with its session's label (`running`: only those that run; `owner=<label>`: only that label's, the newest 10; `kind=`: only jobs of those kinds, chosen before the newest are cut: `gradle`, `test`, `avd-start`, `avd-wipe`, `avd-uninstall`, `avd-create`, `sdk-install`, `instrument`, `orchestrate`, `screenshot`, `ui-dump`, `logcat`, `shell`, `pull`, any other refused; each row then ends in `project=<name>`, the job's project whole where its words may cut it (`-` for none); `lsk-client.sh results sync` asks for the builds and tests and files each by it) / a job's log / stop a job of yours: its Gradle command is stopped at once, even a quiet one, before its Gradle slot is free. A job whose process ended (also by a restart of the SERVER) reads `died` and is not signalled: `REFUSE job <id> was not cancelled: …`. One another session of yours started (another label) is refused, `REFUSE job <id> was started by owner=<label> of this CLIENT (running …); to cancel it anyway: cancel <id> any-owner`, unless `any-owner` | none |
| `follow <job-id> [from=<byte>] [fid=<id>]` / `follow owner=<label> [from=<job-id>:<byte>]... [idle] [fid=<id>]` | (M-3) one connection: its first line `FOLLOWING <job-id>\|owner=<label>` (the SERVER took it), then quiet until something of the job changes (an empty line a minute meanwhile, which a CLIENT reads past: a link that went silently dies of it within TCP's retries, `LSK_FOLLOW_KEEPALIVE_S`), then one line: `job <id> phase=<name> t=<t>[ tasks=<n>/~<N>][ eta~<t>]`, `job <id> tasks=<n>/~<N> t=<t>` (each tenth, against the task count of its last passing run of the same words; in a job with tests each fifth, at most 4), `job <id> tests=<n>/<N> failed=<f> t=<t>` (each fifth of its tests, never a run's end; at most 4) and `job <id> failed=<f> tests=<n>[/<N>] t=<t>` (the job's failed tests so far, its earlier runs' too: its first 3; later ones as the count on its next `tests=` line, and in its RESULT), `job <id> stalled quiet=<t> phase=<name>[ last=<its last output, 80 bytes>]` (quiet past `LSK_WATCH_QUIET_MIN`; at most 3), `job <id> late t=<t> ran=<t> usual~<t>` (once, past 1.5 times its usual time), `job <id> stage=<name> t=<t>` (its AVD's stage, where the AVD's state names one; at most 3), `job <id> pos=<n>/<of> waits=gradle\|emus t=<t>` (its place in a line, M-9: its first, and once it is next; at most 2). At most 18 lines a job, and its RESULT (a follower prints at most 19): its first 3 failed tests (any job's, a Gradle run's unit tests too), its first stall, late and its first `phase=test` are always said, the room for them kept from the job's start; the rest each within its kind's budget (phases 4) while room is left (a build of 2,000 tasks that installs an SDK and fails 3 tests: 4 phases, 9 tenths, the 3 failures, a stall and late, 18; one that fails none: at most 15). Then its `RESULT` line, which the job writes there last, once its outputs and `job.log` are in `_out/<id>/` (one made from its record, its summary's first line, when the job wrote none: one the released code ran, or one killed as it ended), or `job <id> died: …`, and the answer ends. The job writes these lines into `jobs/<id>.changes` as its watcher sees them (nothing is sent that the job did not change); `lsk-server.py` serves them, the asking CLIENT's own jobs only (`REFUSE job <id> is not yours`), at most 4 at once a CLIENT (a fifth: `REFUSE follow: this CLIENT has 4 followers already (watch, wait); one ends when its job ends`). `fid=<id>` (16 hex digits): the follower's own id, which `lsk-client.sh` makes once a `watch` or `wait` and sends in each of its resumes: a follow with the `fid=` of one of this CLIENT's followers, of the same, takes that one's place (a resume after a cut the SERVER may not have seen end), and only such a follow: two live followers of one job never take each other's. `from=<byte>`: the lines from that byte of the file on (a cut connection resumes there; no line twice). `owner=<label>`: each running build, test, AVD start, SDK install, am instrument and orchestrate job of that label of yours, until none runs, then `no job of owner=<label> runs here now`. `idle` (M-11; `lsk-client.sh watch mine` sends it to a SERVER that announces `keep`): of an AVD that label started, once an idle period, `avd <avd> idle=<n>m stops-in=<n>m (avd keep <avd>)` (the minutes as they are when it is said) within 10 min of its idle stop (half `LSK_EMU_IDLE_MIN` when that is less), from the reaper's note in `emus/warned/<avd>.json`: no job's line, so no job's budget; `lsk-server.py` says each once, counted as said only once written to a follower (a use, a keep, a stop or another boot since: none; a build of its CLIENT holding it: none until a lead before its stop after that build), and again only after it restarted; and before the last line, one line of such AVDs still up that it did not warn of, whatever their count: the one that stops first, `avd <avd> runs, stops-in=<n>m[, +<k> more] (avd keep <avd>[; state]; watch mine again before then)` (held by a build before its grace: a lead from now; after it: 0; no limit known yet: `avd <avd> runs[, +<k> more] (avd keep <avd>[; state]; watch mine again before its idle stop)`). A follow without `idle` (an older CLIENT) gets neither; a `from=` of a job whose record is gone or another CLIENT's is left out, and each read checks the record again. A follower whose CLIENT went away ends (the gate ends when its stdout hangs up); never a write that can block for good (`LSK_WRITE_TIMEOUT`). `lsk-client.sh watch` and `wait` use it | none |
| `state [<job-id>] [after=<cursor>]` | (M-4) one line per job, AVD and box of yours: `job <id> running, <moving\|quiet\|starved\|unknown\|waiting>, started <t> ago[, about <t> left (usually <t>: median of <n> runs, same words\|same project)]: <words>; <phase> <t>[, quiet <t>: no new output, CPU, disk writes or network][; last output <t> ago: <line>]`, `job <id> <pass\|fail\|aborted> <t>, ended <t> ago: <words>; <summary>` (the last hour, at most 10), `job <id> died: …`, `avd <avd> running as <serial> for <you>: up <t>, used <t> ago, stops-in=<n>m|after-build[ kept=<t>]` (M-11: its idle stop, `LSK_EMU_IDLE_MIN` after its last use or the hold `avd keep for=` gave, whose time left is `kept=`; `after-build` while a build of yours holds it: the first that runs into the stop's lead, then a lead of 10 min, once an idle period; after that, one running while the stop is due; while it boots: `avd <avd> booting as <serial> for <you>: stage=…`, M-6), `box: running\|stopped …` (running: `, stops-in=<n>m` once its last command ended) (this host's own user: `box: running for <client>`, every box); another CLIENT's only counted (`other CLIENTs: <n> jobs running, <m> AVDs running, <k> boxes running`); last `cursor: <boot>.<ms>`, alone (the whole `state`: then `; ` and this CLIENT's AVD windows, M-10). The running state comes from the job's progress file, read now; the ETA from the index (the median watched time of the job owner's last 5 passing runs of the same words, else of the same project). `after=<cursor>`: only what changed after it (a job's watcher changed its state, a job ended or died, an AVD was started or used, the box started); a job named by its id is listed all the same once it no longer runs; a cursor of another boot counts as none. `lsk-client.sh wait` uses it to return at a quiet job | none |
| `queue` | (M-9) two lines, at most 500 bytes: `queue gradle <running>/<slots>: <job-id> yours owner=<label> t=<min> eta~<min>, … \| waiting <n>: yours owner=<label> start~<min>, another CLIENT start~<min>, …` and `queue emus <running>/<slots>: <avd> yours owner=<label> idle=<min> stops-in=<min>, <n> AVD(s) of another CLIENT \| waiting <n>: … \| <n> free\|free~?`: what holds each Gradle slot and AVD slot, what waits in line for one (oldest first) and when it may start (`start~?` when a time it needs is not known; AVD slots always). `eta~` is a build's usual time left, `start~` adds the usual times of the jobs before it (each job's usual time: the median of its CLIENT's last 5 passing runs of the same words, else of the same project, read from the job records). Your own jobs with their ids and labels; another CLIENT's only as `another CLIENT` with its times (`CLIENT <name>` where this host's user set `LSK_QUEUE_NAMES=on`), never a project, a word, a job id or a label; this host's own user sees every name. What does not fit is counted (`+<n> more`). AVD windows (M-10) add one field to the AVD line: ` \| reserved 14:30-14:50 r<n> yours owner=<label> note=<word>, reserved 14:30-14:50, …` (at most 125 bytes; `emus=<n>` when one keeps more than one slot); in `LSK_RESERVE=slot`, `free` leaves out the slots other owners' open windows keep | none |
| `reserve emus <count> for=<min> [in=<min>] [note=<word>]` / `reserve list` / `reserve release r<n> [any-owner]` | (M-10) an AVD window: `<count>` AVD slots (1 to `LSK_MAX_EMUS`) for `<min>` (1 to 30), from now or in `<min>` (0 to 120), for its owner, this CLIENT and its session's label: `RESERVED r<n> emus=<count> 14:30-14:50 owner=<label> note=<word> (…; it ends at 14:35 unless an AVD of yours starts in it)` (a window of 5 min or less: `it ends at <its end>`), one line; times are this host's clock, `HH:MM`. Refused: a second open window of one owner (`… has r<n> already`), a third of one CLIENT, whatever its labels (`this CLIENT has 2 AVD windows already (…): at most 2 a CLIENT, whatever its labels; one frees at 14:35 …`), a label whose window ended unused less than 30 min ago (`window r<n> (…) of owner=<label> ended unused at 14:35: owner=<label> may reserve again at 15:05 …`), more slots at once than `LSK_MAX_EMUS` with the windows that overlap it, `LSK_RESERVE=off`. `reserve list` (a query): every window not ended, soonest first (at most 10, within 1400 bytes, the rest `reserved: +<n> more`): one of this CLIENT's as `reserved 14:30-14:50 r<n> yours owner=<label> note=<word>: opens in <min>\|open until 14:50[, in it: avd <avd>]`, another CLIENT's as `reserved 14:30-14:50` alone (`emus=<n>` past one slot; `CLIENT <name>` with `LSK_QUEUE_NAMES=on`), then `reserve: LSK_RESERVE=<mode> on <host>: …`. `reserve release r<n>`: `released r<n> …`; another label's window needs `any-owner` (M-8's refusal), another CLIENT's is `no window r<n> of yours`. `state` (whole) ends its last line with this CLIENT's windows, short: `reserved 14:30-14:50 r<n> yours, +<n> more` (60 bytes at most; labels and notes: `reserve list`) | the window's file |
| `errors mine\|client [<n>] [since=<hours>]` | (M-12) your own refusals, failures and crashes in `errors.log`, the newest first (n: 10, at most 30; the last 24 h, at most 720), one line each: `<MM-DD HH:MM> <REFUSE\|FAIL\|ERROR> <the job's words, at most 60 characters> \| <the message's first line, at most 120> job=<job-id>`, at most 200 bytes. `mine`: your session's (the request's `owner=<label>`, which `lsk-client.sh` sends with `errors mine`; with none, refused); `client`: all of yours. An entry is read from its line's start and kept by the peer `lsk-job` wrote, never by the text: never another CLIENT's entry, one without a CLIENT (the reaper's, the gate's, `lsk-server`'s), an indented line (a traceback, a job's last lines), or what a message holds after a line break or a ` \| `; its text is cut where a path under this host's home or Lanstoke's home starts, or a traceback; only the kinds about the request's own end (an `AVD` or `REACH` note can name another CLIENT's AVD or this host's paths). `errors.log.1`, the rotated log, is read too when `errors.log` does not reach back that far (10 MB of the two at most); when what was read does not reach back that far, the answer says how far it does: older entries rotated away, `(errors.log reaches back to <MM-DD HH:MM> only)` or `no errors of ... since <MM-DD HH:MM> (errors.log keeps nothing older)`; the 10 MB read before them, `(errors.log read back to <MM-DD HH:MM> only: older entries not read (10 MB))` or `no errors of ... since <MM-DD HH:MM> (older entries not read (10 MB))` | none |
| `gradle <project> [queue=no] <tasks/flags...>` | Gradle in your box, on the copy you pushed; only listed flags; `LSK_GRADLE_MAX_MIN` (45) min cap. `queue=no` (L-22, Lanstoke's word, never passed to Gradle): where the job would wait (`QUEUED`: its project, a Gradle slot, memory or CPUs, this host's own Gradle use, this CLIENT's adb bridge, another AVD's start, this CLIENT's box being started) it answers `REFUSE busy (queue=no): <why>` at once (a lock or slot found held is looked at again for about a second first: another job's look at a free one holds it for a moment), exit 2, checked before the `ACK` where it can be; an SDK install in the middle of the job (`LSK_SDK_AUTO_INSTALL`) still waits for another one. Without `--max-workers`, the job gets the CPUs the load leaves free when it starts (1..`LSK_GRADLE_WORKERS`). `env=<NAME>=<value>` (up to 16) sets an environment variable for the build and its JVM tests; never a name the box sets (`HOME`, `PATH`, `TMPDIR`, `LANG`, …) or one starting `LD_`, `GRADLE_`, `ANDROID_`, `ADB_`, `JAVA_`, `JDK_`, `LSK_`, nor the JVM option variables | the project + a Gradle slot |
| `test <project> <avd> [install=replace] [queue=no] [tasks/flags...]` | starts or reuses the AVD, then Gradle (default `connectedDebugAndroidTest`); `install=replace`: an app on the AVD signed with another key is uninstalled for the session and the test run once more (at most twice); `queue=no` as for `gradle`, checked before the AVD starts; the job then holds its project from before the boot through its build, and a boot reserves its Gradle slot (every other job counts it as held) until the build takes it. Refused after it booted the AVD all the same (what was free was taken meanwhile), the job stops that AVD again, never one it found running, and says so: `REFUSE busy (queue=no): <why>; avd <avd>, which this test booted, was stopped again (job <id>)`, with a job record | the project + a Gradle slot + the AVD |
| `avd list` / `avd start <avd> [gpu=swiftshader_indirect\|swiftshader] [queue=<min>]` / `avd stop <avd> [any-owner]` | the emulator's version and each AVD's system image and revision, its `device=`, `ram=`, `data=`, `cores=`, `keyboard=`, its disk use and the memory it needs to run (`needs N MB to run (RAM <g>: <why>)`: its RAM as the emulator gives it, plus `LSK_EMU_OVERHEAD_MB`, at least `LSK_EMU_MIN_MB`: An AVD's memory, below; `avd start` refuses without that much); a running AVD's `webview=` and `gms=` (the WebView provider in use, from `dumpsys webviewupdate`: Chrome on older Play images, else the WebView package's versionName; Google Play services' versionName from `dumpsys package`; read once at its boot, a `?` again at the next run) / boot headless and cold with `-read-only -no-snapshot-load -no-snapshot-save` (the AVD's disk images and snapshots stay unchanged; the emulator still rewrites `initrd`, its `.ini` and launch files, the modem simulator's state and `pstore` in the AVD folder, as every boot does), software GPU `swiftshader_indirect` unless asked (a running AVD asked for another mode is refused); a job with a record (W-2), its boot watched; booted means settled: the booted line then says `settled after N s (load L on C cpus, the launcher in front)`, or `not settled after N s: <why>; going on` after `LSK_EMU_SETTLE_S` (180) (L-31: the host's 1-minute load below its CPUs + 1, as it trails the boot by about a minute, and the launcher, what HOME resolves to, in front; a "not responding" dialog met meanwhile is closed and named, the lock screen dismissed with `wm dismiss-keyguard` and named); then the guest's network (L-28): a default network (`dumpsys connectivity`, waited for up to 30 s), then a public name looked up through it (the first line of `ping -n`, whose echo needs no reply; ping's own words and exit code), then Android's own check of it (`VALIDATED` on its line of `dumpsys connectivity`, waited for at most 10 s more, within the 30 s). The booted line goes on `; network=ok` (with no VALIDATED seen by then: `; network=ok (not validated)`; with it, a ping that could not tell still means ok), or `; network=none (no default network\|no saved Wi-Fi network\|name lookup failed\|no route out)`, or `; network=unknown (no ping in the guest\|ping did not end in 20 s\|ping exited N: <its first line>)` when ping could not tell (its reason at most 40 characters); `errors.log` gets all but `ok`, and the AVD runs on (D-4: offline tests still pass). `modem=none` follows when the emulator's log of that start says `Unable to connect character device modem`: the emulator's modem did not connect at start, so the guest has no cellular network (QEMU retries every 10 s but logs no retry that connects); `errors.log` says so. In a network of its own only with `LSK_AVD_MOBILE_DATA=on`: with it off (the default) the namespace gets no address for the modem, which is then not wanted, and nothing is said of it. Its `in N s` is the boot alone / stop; an AVD a job of another session of yours runs on (another label: `REFUSE avd <avd> is in use by owner=<label> of this CLIENT (job <id> running, …)`), or that another session started (`avd list` and `state` show yours as `owner=<label>`: `REFUSE avd <avd> was started by owner=<label> of this CLIENT (idle …, last job <id>); to stop it anyway: avd stop <avd> any-owner`), is refused unless `any-owner`; the stop's record names both labels (`avd <avd> (started by owner=<label>) stopped at …`) | the AVD |
| `avd setup save <name> <workspace-file>` / `avd start <avd> [gpu=…] setup=<name>` | a setup the CLIENT saves on this host (L-34): its file, read from the workspace following no link (16 KB, at most 60 steps, `#` starts a comment line), holds one step a line, the words that would follow `device <avd>`: `install <ws.apk> [queryable] [replace]`, `uninstall`, `clear`, `stop-app`, `launch`, `shell <cmd> …` (`appops`, `settings`, `pm grant`, …), `tap`, `swipe`, `text`, `key`, `finger`, `logcat-clear`, `logcat-size`, `clear-outputs`, `dismiss-dialogs`; never a job of its own (`instrument`, `screenshot`, `pull`, …) or `reboot`. Every word passes the gate's word rule, then the very check `device` makes; one line that does not pass refuses the whole file. Kept in `~/lsk/setups/<client>/<name>.json` (out of the box's reach), seen only by that CLIENT; saving again under a name replaces it, at most 50 / starts or reuses the AVD, then runs the setup's steps in order in this job, each through `device`'s own code (never a shell on this host); an install whose file's sha256 is the `base.apk` of an app installed in the AVD now (`pm list packages -3 -f`, hashed in the guest, read again after an `uninstall` or `shell` step) is skipped, whatever words it was installed with. One line: `RESULT device setup pass exit=0 <name> on <avd>: N steps, D done, S skipped (installed already) sha256=…`, or `… fail exit=<n> …: step i of N (line n: <words>) failed: <its first line>; …, the rest not run`. The setup is checked again, and refused, before the AVD starts. `avd list` ends with `your setups: <name> (<n> steps), …` | the AVD |
| `avd wipe <avd>` | resets a stopped AVD's data for good, like Device Manager's Wipe Data: removes its `snapshots/` and boots it once with `-read-only -wipe-data -no-snapshot-load -no-snapshot-save` (the emulator resets the data, cache and encryption key images), checks that it boots and accepts this SERVER's adb key, stops it. Only an AVD listed in `LSK_WIPE_AVDS` (none by default); refused while any emulator runs it (Lanstoke's, Android Studio's or a terminal's, found in `/proc` even with `LSK_HOLD=off`) or it is in local use. Logged in `logs/avd-changes.log`. A cancel stops it, the stop run to its end (a second cancel waits for it too); a cancel once the snapshots went, or the wiped boot launched, ends `RESULT <id> aborted cancelled (snapshots removed)` or `(wiped at launch)` (M-6) | the AVD |
| `avd uninstall <avd> <package>` | removes an app from a stopped AVD's stored data for good: boots it once writable and cold (no `-read-only`, `-no-snapshot-load -no-snapshot-save`), checks the package is installed, `adb uninstall`, a guest `sync`, stops it, then removes its `snapshots/` (a quickboot snapshot would bring the app back). Only an AVD listed in `LSK_UNINSTALL_AVDS` (none by default), with the same refusals as `avd wipe`; while it boots no other job drives it. Logged in `logs/avd-changes.log`. A cancel (or a second one) once `adb uninstall` said Success waits for the sync, the stop (its 2 min grace) and the snapshots' removal, at most 6 min, then ends `RESULT <id> aborted cancelled (uninstalled; snapshots removed)` (`snapshots kept` when the stop had to kill it); an uninstall boot left running by a job that ended gets the same 2 min from the idle reaper (M-6). (`device <avd> uninstall <pkg>` is the one for the running session: the app is back after `avd stop`.) | the AVD |
| `avd keep <avd> [for=<min>] [any-owner]` | (M-11) a use of your running AVD, the same as a device action's: its idle stop (`LSK_EMU_IDLE_MIN` unused; the first build of your CLIENT within 10 min of it or past it holds it, then 10 min more, once an idle period (after that a build holds it only while it runs): `stops-in=after-build`) comes that long from now: `avd <avd> kept, stops-in=<n>m`. `for=<min>`: its idle time starts that many minutes from now (`stops-in=` the two together; a later `for=` sets it anew, a keep without one leaves it), at most `LSK_EMU_KEEP_MAX_MIN` (120: `REFUSE avd keep for=<n>: at most for=120 on <host> (LSK_EMU_KEEP_MAX_MIN)`; `0`, or no whole number: `for=` refused). An AVD another label of your CLIENT started: `REFUSE avd <avd> was started by owner=<label> of this CLIENT (idle …); to keep it anyway: avd keep <avd> any-owner`; one that is not running says why and when it stopped (L-19); one a job still boots is refused (a boot whose job ended, M-6: kept). The name is checked before any other word. `state`, `avd list`, `status` and `queue` show `stops-in=<n>m` of your AVDs (none while a job boots one) (and `state` and `status` of your box: `LSK_BOX_IDLE_MIN` after its last command, none while a build of yours runs); the reaper's stop of a kept AVD says `idle for <n> min after avd keep for=<n> held it to <time> (…)`, of one a build held `(…; a build of its CLIENT held it to <time>)` | the AVD's state |
| `avd images [filter]` | the system images installed here (no download), the ones `avd create` would download for this CPU (from `android sdk list`), the device profiles (`avdmanager list device`), and the `avd create:` line: on or off, AVDs made by CLIENTs `n/max`, disk free for the SDK and the AVD folder | none |
| `avd create <name> <system-image> [device=<profile>] [ram=MB] [heap=MB] [data=MB] [cores=N] [sdcard=MB] [keyboard=yes\|no]` | a new AVD for a CLIENT's tests, made with the SDK's own tools: `android sdk install <image>` when the image has no `system.img` yet (1-2 GB), then `avdmanager create avd -p <AVD folder>/<name>.avd`, then the settings in its `config.ini` (`hw.ramSize`, `vm.heapSize`, `disk.dataPartition.size`, `hw.cpu.ncore`, `sdcard.size`, `hw.keyboard`). Refused: a name that exists; an image for another CPU; **an AVD with the same image, device and settings as one this host has (reuse it)**; more than `LSK_AVD_CREATE_MAX` AVDs made by CLIENTs; a disk that would keep less than `LSK_AVD_MIN_FREE_GB` free (the AVD may take its data size + 2 GB, a missing image 8 GB more). On by default; with `LSK_AVD_CREATE=off` the order is written to `~/lsk/setup-requests.txt` instead, `install.sh check` lists it and `install.sh setup` makes it after a `y`. A CLIENT's AVD may be wiped and changed (`avd wipe`, `avd uninstall`). Logged in `logs/avd-changes.log`. Ended before its record is written (avdmanager fails, a cancel, an error), it removes the folder and `.ini` it made, and only those (M-6): the name is free again | the SDK lock |
| `avd delete <name>` | deletes an AVD made by `avd create`, only by the CLIENT it was made for, stopped and run by no one; never another AVD | the AVD |
| `device <avd> install <ws.apk> [queryable] [replace]` / `uninstall` `clear` `stop-app` `launch <pkg>` / `screenshot` `ui-dump` `tap` `swipe` `text` `key` | install from your workspace (adb installs a copy lsk-job made of the file, read following no link: the file hashed is the one installed; `RESULT device install pass\|fail exit=<n> sha256=<64 hex>`; `replace`: when adb answers `INSTALL_FAILED_UPDATE_INCOMPATIBLE`, the app signed with another key is uninstalled for this session and the file installed once more, and said; without it a `hint:` names `replace`), manage and drive the app; `screenshot` saves `screen.png` only when it is a PNG (its signature; the pixels are never judged): a capture that is none is taken once more, and said; none twice fails the job | none |
| `device <avd> instrument <pkg>/<runner> [k=v ...]` | `am instrument -w -r` with `-e k v`; its `ACK` line ends with the AVD's `webview=` and `gms=` versions (`none`: not installed); its `tested builds` line ends with the shell's user (`shell uid=2000`, `shell uid=0 root` when adbd runs as root, from `id -u`); counts tests, `RESULT … fail` on a failure (`adb_exit=` is adb's exit code: 0 also when tests fail); while it runs, its progress at each tenth of the tests and each failure at once (M-5: Watching a running job, below) | none |
| `device <avd> orchestrate <pkg>/<runner> [k=v ...]` | the same through the AndroidX Test Orchestrator (each test in its own process): lsk-job reads `pm path androidx.test.services` itself and runs test-services' shell executor with `-e targetInstrumentation <pkg>/<runner>`; refused unless both Orchestrator APKs are installed (`install <ws.apk> queryable` adds `--force-queryable` on API 30+) | none |
| `device <avd> instrument\|orchestrate <pkg>/<runner> [k=v ...] root` | the run with a root shell on the AVD (L-26, D-13): refused for a Google Play image (its system image's tag) before adb root; else `adb root`, and the run goes on only once a shell's `id -u` reads 0 (adb's own answer decides nothing), so the `tested builds` line ends `shell uid=0 root`; else refused, adbd put back. While it runs, the lock `root@<avd>` is held, `~/lsk/emus/<avd>.root` marks it, and every other job on that AVD (`device`, `test`, `avd start`, the next step of a setup) is refused; it is refused itself while another job with a record uses the AVD (a `device` job, a `test`; a quick action or a setup step that is running at that moment is not seen). At its end, whatever ends it (the run, a refusal, `cancel`), `adb unroot` until `id -u` is not 0, said in a `root: adbd on <avd> back to non-root` line before `RESULT`; when that cannot be seen, the AVD is stopped (a boot starts adbd as non-root). A run killed outright leaves its mark: the next job on that AVD puts adbd back first | the AVD (`root@<avd>`) |
| `device <avd> dismiss-dialogs` | closes a system "isn't responding" dialog over the app (L-35, D-7) with its own Wait button: a `uiautomator dump`, the nodes of the system's package `android` only (an app's own text or button never counts), the dialog's `aerr_wait` button (else `aerr_close`) tapped at the middle of its bounds; at most 3 in a row, each named (`dismissed: System UI isn't responding (tapped Wait)`); one that stays fails (`still there: …`). Wait kills nothing; Close app would kill the app it names, which may be the one under test. When the dump fails (a UI that is never idle), the window with the focus (`dumpsys window`) says whether one is up, and such a one gets the `CLOSE_SYSTEM_DIALOGS` broadcast and HOME. The other half of D-7, a guest setting that keeps such dialogs from opening during a session, is not built: it waits until a run shows which setting works | none |
| `device <avd> shell <cmd> [words]` | guest shell, `cmd` from a fixed list (am, cmd, dumpsys, locksettings, settings, ...), plain words | none |
| `device <avd> logcat [n] [main\|system\|crash\|events\|radio\|all] [Tag:P ...]` / `logcat-clear` / `logcat-size <N>K\|<N>M` | device log, its last `n` lines (500), filtered, saved to `_out/<id>/logcat.txt` / every buffer cleared / its buffer size (`logcat -G`, 64K..256M) | none |
| `device <avd> clear-outputs` | removes AndroidX TestStorage's output tree (`/sdcard/googletest/test_outputfiles`), nothing else | none |
| `avd log <avd> [n]` | the emulator's own log on this host (boot failures) | none |
| `clean <project>` / `box stop [any-owner]` | delete the project's build dirs, never through a link / stop your box and its warm Gradle daemon; answers once the box has exited. Refused while a build of another session of yours (another label) runs in it or ended there within 5 min (`REFUSE your box was used by owner=<label> of this CLIENT …`), unless `any-owner` | none |
| `remove <project>` / `remove _out [<job-id>]` / `remove _in` | delete one of your pushed projects with its build dirs and push stamp (refused while one of your jobs builds in it) / the result folders of your finished jobs (a running job's stay) / your uploads; never through a symlink | project lock |
| `sdk list [filter]` / `sdk install <platforms/… \| build-tools/… \| ndk/… \| cmake/…>` | SDK packages under the tool's own headings, installed first (an installed one that is not complete here is marked; whole lines, a long answer cut with a note) / install one (no system images), a job with a record (W-2). The tool is stopped when nothing moved for `LSK_SDK_STALL_MIN` (Projects, below). Its words never name the AVD tool's package or a system image; `avd create` downloads a missing image only while no AVD runs here (Lanstoke's or not; looked at again once the lock is taken), since a download can update the AVD tool under a running one (`avd stop <avd>` first) | `sdk` |
| `update` | this clone takes what is pushed to the branch it tracks: `git fetch`, then `git merge --ff-only`; refused unless `LSK_REMOTE_UPDATE=on`, while any job runs, over local changes or commits of its own, or when the pushed code does not parse. lsk-server restarts by itself when `lsk-server.py` or `lsk-server.sh` changed, and goes back to the commit before if the new one does not start (`~/lsk/logs/updates.log`). The installer never runs: a change to it is named | `update` |
| `device <avd> finger <1-10>` / `reboot` / `pull <path>` | emulator fingerprint touch and lift / guest reboot and wait / copy from `/sdcard`, `/storage/emulated/0` or `/data/local/tmp` into `_out/<id>/pulled/` | none |

Output lines: `ACK` / `QUEUED` / `REFUSE` / `RESULT` (the top of `lsk-job`). Job logs are in
`~/lsk/logs/<job-id>.log`. The exit code does not travel back over SSH; `lsk-client.sh` reads the
`RESULT` and `REFUSE` lines instead (0 pass, 1 fail or aborted, 2 refused, 3+ no connection).
`DOWN lsk-server is not running on this host: <how it ended>` comes from `lsk-ssh-gate` (exit 3) when the
server does not answer. How it ended is read from `~/lsk/server.pid`: `lsk-server.sh stop` removes it, a
kill or a crash leaves it. While its process lives (its heartbeat names it, or `server.pid` an lsk-server process)
the line is `DOWN lsk-server is running but did not answer: <why> (its process <n>) …` instead: connection refused,
its socket missing, its token unreadable, no answer in <n> s, with the errno (logged in `errors.log` as well). `HUNG lsk-server on this host runs (pid <n>) but does not answer; its last heartbeat
was <n>s ago[; its process is stopped (SIGSTOP or a debugger)]. …` (exit 3 too) when its process still runs: lsk-server
writes `~/lsk/server.beat` (its pid, boot and start time, the monotonic clock; 0600) every 10 s from the loop that
accepts connections, and removes it when it stops. The gate says HUNG only when the heartbeat is older than
`LSK_GATE_HUNG_S` (60; at least three heartbeat periods) and that process runs: for a request that finds no answer
(a fresh heartbeat: the usual DOWN), or while it waits for an answer: then on a line of its own, mid-answer; a command goes on, and the CLIENT resumes its answer later.
In a resumable answer stdout carries only the event file's bytes, which the CLIENT counts to resume: an `events`
request's DOWN or HUNG line, and a framed command's once its answer has begun, go to stderr (exit 3 all the same);
the CLIENT also leaves such a line out of its count (a gate from before writes DOWN on stdout).
A CLIENT handles HUNG as DOWN. `lsk-server.sh stop` sends CONT after TERM, so a stopped server stops too. The server logs why it stops (`stop requested by lsk-server.sh stop (parent: …)`,
`stopping on SIGTERM`); a log that just ends means SIGKILL or an out-of-memory kill (look in the journal).
`lsk-server.sh start` runs it in its own session, so a closed terminal does not stop it.

**What runs, for every CLIENT (M-16).** `server/lsk-server.sh state` prints, once and with no header, a line per running
job (`job <id> client=<CLIENT> project=<project> running, …`: its phase, progress, ETA and session label, as a CLIENT's
own `state` says them), per AVD (its CLIENT and label, idle time, `stops-in=`) and per box, the two `queue` lines, the
AVD windows of every CLIENT, the jobs ended in the last hour and the last 5 entries of `errors.log` (`error <CLIENT>
…`): at most 40 lines and 5,000 bytes, the rest one `more:` line. `server/lsk-server.sh top` prints the same every 2 s
until Ctrl-C. It reads the records only and starts nothing. At a stop (`lsk-server.sh stop`, SIGTERM, Ctrl-C in `fg`)
lsk-server writes the same lines into `server.log` once (`at stop, what ran …`, then `STATE <line>`), within 3 s, so the
record says what ran when it stopped. This view is the SERVER user's alone: it is lsk-job's `state` as `local` with
`LSK_SERVER_VIEW=1`, which `lsk-server.sh` sets; lsk-server and the gate drop that variable from their environment, and
lsk-job refuses it for any other peer, so a CLIENT's `state` stays its own lines and counts.
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../docs/img/view-server-dark.png">
  <img src="../docs/img/view-server-light.png" width="800" alt="The SERVER page (made-up data)">
</picture>

*The page with made-up data: two CLIENTs, three builds, two AVDs, one job in line.*

**A live status page (M-19).** **SERVER:** `server/lsk-server.sh view` starts a page for this host's user (or names the
one running) and prints one line, its address: `view http://127.0.0.1:<port>/?t=<token> (not opened)`; `view --open`
also asks before it opens a browser (Enter: not now; `N` writes `LSK_VIEW_OPEN=never`; with no terminal to ask at, it is refused but as `view --open --yes`, once the
person was asked). `view url`, `view status` and
`view stop` do what they say. The installer only names it and never starts it, and nothing starts it at login. It is
`lib/lsk-view.py`, a process of its own, never lsk-server: it listens on 127.0.0.1 only, on a free port, and answers
403 to a request without the token of its URL or for another host name; its one page (`lib/lsk-view.html`, nothing
from the network) comes with a strict Content-Security-Policy, `X-Frame-Options: DENY`, `Referrer-Policy:
no-referrer` and `Cache-Control: no-store`. It runs under `nice 19` with the idle I/O class and only reads: the
all-CLIENTs `state` above (at most every 20 s, sooner after a job, an AVD or the queue changed, never more often than
every 5 s), `/proc` for CPU and memory every 5 s, the disk every 10 min, the last 20 entries of `errors.log`, a job's last 50 log lines (`logs/<id>.log`, following no link)
when the page asks for them, the job records in `jobs/` for
the last 24 hours' bars, and `/proc` again every 30 s for this host's own Gradle and AVDs. It starts no job, AVD or adb
call, so it shows no screenshots. All of that happens only while a page is connected (fewer updates while the load is
above the core count); with none it reads nothing, and LSK_VIEW_IDLE_MIN (30) min after the last page closed (or after it started, when none came) it ends. At most 8 pages connect at once; more
get 503.
It runs in a session of its own, so closing the terminal that started it does not end it: `view stop` or that idle end
does. `--open` hands the browser a file of this user's alone (mode 0600) that leads on to the URL, so the token never
stands in a command line where other accounts could read it.
The 30-minute CPU and memory lines are kept only while a page is open, and the page says so.
Quick `device` actions keep no job record: their `RESULT device <action> pass|fail` lines count the same way.
`avd start`, `avd wipe`, `avd uninstall`, `avd create` and `sdk install` are jobs (W-2, M-6; kinds `avd-start`,
`avd-wipe`, `avd-uninstall`, `avd-create`, `sdk-install`), so `jobs`, `state`, `wait` and the reaper see them: they
end `RESULT <id> pass|fail avd start <avd> as <serial> [setup <name>]`, `RESULT <id> pass avd wipe <avd>`,
`… avd uninstall <avd> <package>`, `… avd create <name> <image>` and `RESULT <id> pass|fail sdk install <package>`
(an older SERVER's `RESULT sdk install <package> pass|fail` counts the same way); a refusal once the words passed
ends the record `aborted refused: …`, while words that do not pass (a bad name, image or package) make none.
`avd start` says `ACK <id> starting avd <avd>` first, so `lsk-client.sh --detach avd start <avd>` returns there
and `wait <id>` reads its RESULT. Which build (I-1): `artifact:`
lines carry each package's SHA-256 (also in `_out/<id>/SHA256SUMS`); a `test` job names the APKs under
`outputs/apk` it did not rebuild; `instrument`/`orchestrate` hash the target app's and the test package's
installed `base.apk` in the guest (`sha256sum`, else read with `exec-out cat` and hashed on the SERVER)
before the run; `device install` puts the installed file's SHA-256 in its `RESULT`. Job RESULTs carry
`sha256=` with 12-hex prefixes (at most 4, then `+N`); `hashes: …` says what hashing cost. A Gradle job's `tests=N failed=M`
counts the `TEST-*.xml` it wrote; `uptodate=K` the tests of the test tasks its log names `UP-TO-DATE` or `FROM-CACHE`
(their `test-results/<task>/` folder, matched to a build folder by the task's project path, never made into a path).
Before `RESULT`, a Gradle job, `test`, `instrument` and `orchestrate` say the host's load over the run (L-36):
`load: avg <a>, max <m> with <n> cpus over <s>s; at most <k> AVDs and <j> builds of Lanstoke at once` (the
1-minute load average sampled every 10 s, at the start and at the end; this host's own use shows in the load).
This host is shared: its answers are functional verdicts, not timing figures.
Run here, `lsk-job` exits 1 on a failure.

**Watching a running job (W-1):** every job with a record runs a watcher thread (`lsk_job/watch.py`). It knows the
job's phase: `queue` (a wait for a lock or a slot, never quiet), `build` (Gradle: what the box runs, or the command's
session without the sandbox; a box's other builds and its warm daemon count too), `test` and `shell` (adb's side
only: the AVD's own CPU runs whether a test moves or not), `boot` (the AVD's processes), `sdk-install` (the SDK
tool's session and its folders), `report`. Every 10 s it reads what moved: a new distinct output segment, CPU (5%
of a core), `write_bytes` (64 KB), the IP bytes of the run's own network namespace (64 KB; only for a box or AVD of
`LSK_NETWORK=own`), bytes under its folders. Never `rchar`/`wchar` (pipes, `/proc` and the tty count there).
Processes are counted by pid and start time (re-read after each count: a pid taken again is another process), each
counter once: CPU is each process's own (never `cutime`/`cstime`), and a reaped child's `write_bytes`, which move to
its parent, are taken off the parent's growth; a process in state D, or waiting for a CPU half the time
(`schedstat`), is starved, not quiet; processes that cannot be found are unknown, never quiet. It writes
`~/lsk/jobs/<id>.progress` whole (tmp + rename) at each measure, with the phase, the last output line, what moved
last and when (`CLOCK_MONOTONIC`, this boot only), and the totals; at the job's end the record gains `phases`
(each phase's seconds and its longest quiet gap: the data quiet limits are calibrated from) and `run_s` (the
seconds of its watched phases); the progress file goes. The reaper removes one whose job ended or is gone; a died
job's (its record running, its process gone) stays a day, with when the reaper first saw the death (`died_mono`),
so that `state after=<cursor>` lists that death once; a died job of this boot with no progress file gets one
holding only that time. Before that pass, `state` dates a death by the record's last write, never by now. A
broken progress file (`.progress.broken`) and the tmp file of a whole write that was cut off (`.<name>.<pid>.tmp`
in `jobs/`, `emus/`, `pidns/`) go once older than an hour.
With `LSK_WATCH=warn` (the default) a run with nothing moving for `LSK_WATCH_QUIET_MIN` (10, at least 1) says once
`quiet: <time> in <phase>: no new output, CPU, disk writes or network; last output <time> ago: <line>`, and once
`moving again: <phase> was quiet for <time>; now <what>` (each under 200 bytes, on a line of its own). At each
measure the job also appends what changed to `jobs/<id>.changes` for `follow` (M-3; the lines are in Jobs, above):
a phase entered, each tenth of the Gradle tasks it counts in its output (against the `tasks` its last passing run
of the same words left in its record; each fifth in a job with tests), a stall (a quiet as above), late (once, past
1.5 times the median of its last 5 passing runs), at most 18 lines a job, each kind within its budget; and, last, its
RESULT line (once a job: a cancel during its end waits for it, and one after it changes nothing). The watcher
never stops a job: the limits that stop one stay where the job's own call owns the child (`LSK_GRADLE_MAX_MIN`,
`LSK_SDK_STALL_MIN`, adb's timeouts).

**Tests while they run (M-5):** `instrument` and `orchestrate` read `am instrument -r`'s status lines as they come.
The job's progress file keeps the tests done, failed and skipped, the total (`numtests` above 1, while the count stays
within it: the Orchestrator runs each test alone with `numtests=1`, so its run has no total), the test that runs now
and since when; `state` adds `tests=<done>[/<total>] failed=<n>[ skipped=<n>] now=<Class>#<method> for=<t>` (now= at
most 120 bytes, the last output line 80, a job's words 80 and its summary 120, printable characters only). The answer
gets `tests=<done>/<total> failed=<n> t=<t>` at each tenth of the tests (at least 10 apart, never at done == total: 11
tests give a line at 10/11; without a total
at 10, 20, 40, 80 … tests; 10 at most), and each failure at once: `FAILED <Class>#<method>: <its stack's first line>`
(printable characters, 160 at most; 5 at most, then `+<n> more failed: _out/<id>/instrument.txt` after the run). A
Gradle job's build reads AGP's own count lines, which Gradle prints while connected tests run (`<device> Tests 26/209
completed. (3 skipped) (0 failed)`), each run apart: by the Gradle task named last (`> Task`) and the device, so a
second module's run on the same device never replaces the first's (a line after another task's name, as `--parallel`
prints them, continues its device's open run with the same total); a device's runs close at `Finished N tests on
<device>` or `Tests on <device> failed`. `state` says the counts of the task whose line came last, its devices' summed:
`tests=26/209 failed=0 skipped=3 for=<t>` (for: since its count last moved), and `failed-all=<n>` when its earlier runs
and the `TEST-*.xml` below failed more, so a failure never drops out. AGP may print such a line at every
test (a real run of 209 tests printed 36), so the answer folds them: a device's first, the first in each further fifth
of its total and its last (held until Gradle's `Finished N tests on <device>` or `Tests on <device> failed`, or the
run's end), 6 lines a device at most; the job's log (`job.log`) keeps every one.
Every 15 s, the `TEST-*.xml` under its build folders' `test-results/` written since the job started (read following no
link, each again only when it changed, its first 256 KB, 8 MB a count in all; the folders found anew every fourth
count; each tag found in one pass, so a file written to be slow to count costs time in proportion to its size; each
file counts as what was read of it, 4 KB at least, so 1000 small files are one count):
before any AGP line, `test-classes=<files> tests=<n> failed=<n>`; after, its failures count in `failed-all`.
A brief answer (`lsk-client.sh`, M-2) leaves the progress lines out (a session reads its answer only at the end) and
shows 3 `FAILED` lines (2 when more failed: the `tests:` line, which names them all, is then kept; else it is left
out), each with its reason while 180 bytes last (each cut to 100), the rest with their names only: so it stays within
its caps; `state after=<cursor>` lists the job at each tenth and at each of the first 5 failures. A count that fails (a
line it cannot read, a folder gone) is no count, never the run's end.

**The read model (W-2):** `~/lsk/db/index.db` (folder 0700, files 0600) is an SQLite index of the job records
(`lsk_job/store.py`, Python's own `sqlite3`): who, kind, project, words, status, times, `run_s`, each phase's longest
quiet gap. The files stay the truth: the reaper's pass (every 60 s) puts what changed in `jobs/*.json` into it in one
transaction, under the flock `index`, and is its only writer; a reader (`state`'s ETA) opens it `mode=ro` with
`query_only`; a job never opens it. One that is missing, damaged (`quick_check`), of another `user_version` or built by
another version of `store.py` (an update, or its undo) is built again from the records (logged in `errors.log`). One
that is busy (a lock held past 5 s) or cannot be opened or written is not damage: that pass is skipped (logged), the
index kept. `journal_mode=WAL`, `DELETE` where the home is on eCryptfs. Never inside a folder a box sees. Logs, answers, locks,
`emus/` and `pushed/` stay files. Removing `~/lsk/db/` loses nothing: the next pass makes it again.
`sdk install` passes only when the package is complete in the SDK afterwards (its `package.xml`, or
`source.properties` in older packages): the `android` tool exits 0 for a package it cannot find, and an
install that broke off leaves a folder holding only `.installer`. `status` names such unfinished
folders apart, never as installed. `sdk install` moves one aside into `~/lsk/sdk-half/` and installs
the package again, but not while it may still be written (changed in the last 30 minutes: an install
running in Android Studio). It may also reinstall the emulator package while it runs (seen once).

The sandbox's `/tmp` is `/tmp/lsk-box-<client>` on this host (mode 0700; `LSK_BOX_TMP_ROOT` moves
it), so a build that relocates its output into `/tmp` (an encrypted home does) is collected from
there into `_out/<id>/_tmp/`. `clean <project>` clears it while the box is stopped. Where bubblewrap has
`--disable-userns` (0.8 and later), code in the box makes no user or PID namespace of its own (`unshare` fails
there; a test that starts a browser needs its `--no-sandbox`); `status` says which (the `sandbox:` line).

**Network** (`LSK_NETWORK`, `own` by default; needs the sandbox). Each box and each AVD Lanstoke starts has a
network namespace of its own: its own loopback, no interface to this host's network. What goes out goes
through `lsk-netd`, outside, and reaches public IPv4 addresses only (`REFUSED` in its log: this host, its
LAN, link-local, carrier-grade NAT, IPv6). In a box, Gradle and the wrapper get it as an HTTP proxy
(`systemProp.http(s).proxyHost` in the box's `gradle.properties`, `http(s)_proxy` in the environment) on
`127.0.0.1:3128`, which `lsk-boxd` relays to `lsk-netd`. A JVM that Gradle forks for a `Test` task reads
neither, so an init script Lanstoke writes in the box's Gradle home (`init.d/lsk-test-proxy.gradle`) gives
each one the proxy as system properties (`http(s).proxyHost`/`Port`, `http.nonProxyHosts` keeping loopback
and the box's own host name `lsk-box-*` direct, Robolectric's `robolectric.dependency.proxy.host`/`port`):
Robolectric fetches its android-all jars through the filter. On Gradle 8.8 and later the script sets them in
`gradle.lifecycle.beforeProject` (Isolated Projects allows it), on older Gradle in `allprojects`. A CLIENT's `JAVA_TOOL_OPTIONS` and the other JVM option variables stay refused in
`env=`. In a box on this host's network that script sets nothing; system properties are a `Test` task's
inputs, so test tasks run again once after a box changes network. The box's `/etc/hosts` names
`localhost` and its own host name only (Lanstoke keeps it, and which network a box has, in `~/lsk/boxnet/`). An AVD runs `lsk-emud` in its namespace (`bwrap --unshare-net --unshare-user
--unshare-pid`, `/dev/kvm` passed, no USB devices) with the emulator's `-http-proxy` and `-dns-server`
pointing at relays to `lsk-netd`. Nothing in that view holds any capability (every set empty, no_new_privs; the
reach audit checks it): `lsk-netd` sets the namespace up from outside before anything runs there, through bwrap's
`--info-fd` and `--block-fd`, making ports from 53 unprivileged there (`lsk-emud`'s DNS on `127.0.0.53:53`). Only with
`LSK_AVD_MOBILE_DATA=on` (`--lo6`) does it also give `lo` the address `fd00::1/128` (glibc's `AI_ADDRCONFIG` then lets
the emulator's modem open `::1`: without it the modem does not connect and the guest has no mobile data); never by
default, because with that address the emulator's proxy carried nothing but port 80 for an older image (seen on an
API 30 one: its HTTPS failed at once and Android validated no network, Wi-Fi too). `net-avd-<avd>.log` says which
(`namespace: ports from 53 unprivileged`, or `namespace: fd00::1/128 on lo, ports from 53 unprivileged`); without IPv6
the address is left out and said there.
A namespace it cannot set up runs nothing: a failed setup, an error or a stop (TERM, INT) of `lsk-netd` meanwhile
ends the waiting sandbox before it can go on (its first process through a pidfd taken when bwrap named it). If
`lsk-netd` is killed outright then (SIGKILL), its bwrap dies with it (`--die-with-parent`) and the sandbox, freed
from its block, either ends with it or goes on, as the scheduler has it; if it goes on, `lsk-emud`, which takes its
DNS port before anything else, finds it still privileged and starts nothing. The AVD has its own adb server on `~/lsk/emus/<avd>@<start>.d/adb.sock`: this host's adb
server neither lists that AVD nor can be reached from its guest (`10.0.2.2:5037` is refused). That run folder
is made outside the AVD's view (S-10): `lsk-netd` binds `adb.sock` and `ctl.sock` there, passes them in as
listening descriptors (the adb server takes its own with adb's `-L acceptfd:<fd>`), seals the folder (0500) and
holds both sockets for as long as the AVD runs; the view gets the folder read-only, so nothing in it can replace a
socket with a link to another of this host's sockets (another CLIENT's AVD, an agent), and no adb client ever
finds a writable folder there in which to start a server of its own. lsk-job records each socket's device and
inode at the start and checks them, the folder's mode and that no link is on the way, before every use: its own
adb calls run only once the server answers on the recorded socket, and get that socket as a descriptor
(`-L localfilesystem:/proc/self/fd/N`, adb's own `-L` alone: the same text as a CLIENT's `shell` word or
`instrument` value is refused, and would hand nothing on), never its path, so an adb client that finds nothing serving there starts no
server anywhere; the bridge and the console words connect through a descriptor of that very socket too. Each start
gets a run folder of a new name (`<avd>@<random>.d`): whatever knew an earlier start's folder never meets the next
one while it is still writable, before `lsk-netd` seals it. An AVD started before this check has no record: its jobs are refused
(`avd stop <avd>`, then `avd start <avd>`), and `avd stop` kills it at once, checked. `avd stop` sends `kill` on
the console from inside. A `test`
job's box reaches its AVD alone: for the job's length lsk-job bridges the box's `127.0.0.1:5037` to that
AVD's adb server, and reads each adb request on the way (S-10). Only these pass: the server's
`version`, `features`, `devices`, `track-devices`, `get-state` and the like, a switch to the AVD
(`transport`, `tport`; an `emulator-N` serial only), and then `shell` (v1 and v2), `exec`, `sync`, `abb`/`abb_exec`
(install), `framebuffer:`, JDWP and app tracking, and listing or removing reverses. Every `forward` and `reverse`
is refused (their socket specs name paths on this host, `localfilesystem:` and the like, which the AVD's adb
server would connect to or listen on), and so are the server's own commands (`kill`, `connect`, `pair`, …):
adb gets `FAIL` with the reason, the job's answer an `adb: refused in the box (N): …` line, errors.log an `ADB`
entry. A bridge relays at most 32 connections at once; one more gets `FAIL` at once. The AVD's own `127.0.0.1:5037` (`lsk-emud`'s relay to its adb server) passes the emulator's own
requests only (`host:version`, `host:emulator:<its adb port>`): nothing else in the namespace, the guest's way
to its loopback included, gets to ask that server for a forward or reverse.

The reach barrier (S-10): nothing Lanstoke runs outside a box for a CLIENT reaches the SERVER user's session or
files beyond what it needs. An AVD's chain (`lsk-emud`, its adb server, the emulator) runs in a view of this host
built from an empty root: read-only `/usr`, `/etc`, `/bin`, `/lib*` (as this host has them), `/sys`, the SDK,
`lsk-emud`, the AVD's `.ini`, this host's adb key and its `.pub` (made once with `adb keygen` when missing) and
its run folder (sealed, above), and in a `-read-only` boot the AVD's `config.ini` (what this host's own emulator
reads later; an `avd wipe` or `avd uninstall` boot keeps it writable; an AVD whose `config.ini` is a link, or has
another name, which a writable boot could have made to write it later, is not started); writable, of this host, only the AVD's folder
and `<run>.tmp` (the view's `/tmp`); private
(memory) `HOME`, `/run` (an empty `/run/user/<uid>`), `/dev` with `/dev/kvm` and the plain nodes only, and
`/dev/shm`. Of `/run` only the file `/etc/resolv.conf` names shows; a box's view gets the same (no folder of
resolved's, whose sockets are there). The chain's environment is its own (`--clearenv`: `PATH`, `HOME`,
`TMPDIR`, `XDG_RUNTIME_DIR`, the `ANDROID_*` paths, the locale): no `SSH_AUTH_SOCK`, `DBUS_SESSION_BUS_ADDRESS`
or `DISPLAY`; and everything else Lanstoke starts outside a box (adb, avdmanager, the SDK tools, the hold tool,
an AVD on this host's network) gets `settings.env_base`, an allow-list: `HOME`, the locale, `TMPDIR`, `JAVA_HOME`,
`ANDROID_*`, a proxy; `git` (`update`) also this host's ssh agent, which its fetch may need. Only `update`'s
ping of the new `lsk-job` and its restart keep lsk-server's own environment, which the restarted server needs;
both run Lanstoke's checked-out scripts, no CLIENT's word or code. Before each AVD start and each box start a probe runs inside the very bwrap argv the start then
uses, and the start is refused, fail closed, if it finds any of: a UNIX socket or named pipe of this host
(the whole view is walked, but the sandbox's own writable folders), a writable mount of this host other than
those, a file of this host at its own path that the view does not mean to show (each entry, on this host, of
the folders the view's paths lie in: `~/.ssh`, `~/.config`, other CLIENTs' work, Lanstoke's token; and by name,
wherever they lie, even under a path the view binds as it is: `~/.ssh`, `~/.gnupg`, `~/.config`, `~/.android` (of
which the view binds only this host's adb key, file by file), the session bus, ssh and gpg agents, X11 and Wayland
sockets, Lanstoke's token), this host's network namespace, a variable of the SERVER user's session. Before the
probe, what a setting or an AVD's `.ini` names for the view (the SDK, the AVD's folder, its `.ini`, the AVD home) is
refused when it is or holds the home folder or `~/.android` (an AVD home in `~/.android/avd` is fine), or is,
lies in or holds `~/.config` (tokens of gh, cloud tools, browsers), `~/.ssh`, `~/.gnupg` or Lanstoke's own home
(the rule a box's JDK goes by). That is checked by identity (device and inode of the path and each folder above
it), not by name: the real folder behind a link, a folder mounted at another path too, and a mount below the path
are all seen; for those four, by mount too (the device and the folder of its filesystem each mount shows): a path
within a mount of a folder or file inside one, or holding such a mount below it (a folder of `~/.ssh`, one key
file), is refused. A hard link to a file inside one is not chased: only the SERVER's user can make one. The CLIENT reads `avd <avd>: its sandbox could reach <kind> on this host; tell the
SERVER's user` (or `your box: …`), with the kind only; errors.log (`REACH`) names each path. A probe that cannot
run, or does not finish in 180 s, refuses too. `status` shows `reach barrier: on (…)` and the last audit's
verdict. With `LSK_NETWORK=shared` the barrier holds only for a box's files: boxes and AVDs share this host's
network, so a box reaches this host's own TCP services, its abstract UNIX sockets (X11's) and this host's adb
server (no bridge, no filter), whose `forward` and `reverse` reach the SERVER user's session; an AVD runs there
on this host's adb server, outside any view (a view could not hold it: the guest's `10.0.2.2` is this host's
loopback). That is the SERVER user's trade-off, like `LSK_SANDBOX=0`, and `status` says so (`reach barrier:
PARTLY`). `--disable-userns` is not in the AVD's view: like bwrap's own `--dev`, it nests a user namespace, from
which `lsk-emud` could not take the DNS port; a nested namespace cannot uncover what the view hides (the
mounts it inherits are locked). A
`gradle` job's box finds no adb server (a warm Gradle daemon's device-tracking request is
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
androidTest-results,connected_android_test_additional_output,mapping,native-debug-symbols}/`, `build/reports/` and
`build/test-results/`: a release build's R8 `mapping.txt` and its native debug symbols come back with its bundle.
A failed Gradle job prints its errors (Kotlin `e:` lines, failed tasks and tests, Gradle's
"What went wrong" block) before `RESULT` and saves them to `_out/<id>/errors.txt`. A build that asks for a
JDK the box lacks also gets a hint naming the JDKs it has. The box sees the JDKs under `/usr` and `/opt`
and the one in `LSK_JAVA_HOME` (all read-only); its `gradle.properties`, rewritten at every box start,
lists them in `org.gradle.java.installations.paths`. A running box keeps its mounts: after a change of
`LSK_JAVA_HOME`, `lsk-client.sh box stop` (or wait for it to idle out). `test` and
`device … instrument` clear the device log first and save `logcat.txt` and `crash.txt` (crashes
printed) into `_out/<id>/` at the end. A run whose logcat holds the platform's line for a null UiAutomation
screenshot (`E UiAutomation: mUiAutomationConnection.takeScreenshot() returned null …`: its 1 s wait for the capture
ran out in a busy guest, L-32) answers `screenshots: N null (busy)`; a test's own text about a null does not count.
**An AVD's memory (L-33).** An AVD is counted at the RAM its emulator runs it with, plus `LSK_EMU_OVERHEAD_MB`
(2048: qemu, the GPU emulation, its images' page cache), at least `LSK_EMU_MIN_MB` (3000). That RAM is the largest
of its `hw.ramSize`, the least the emulator gives its screen at boot whatever `hw.ramSize` says (2560 MB; 4096 MB at a
smallest width of 600 dp or more: pixels × 160 / `hw.lcd.density` on the shorter side; a tablet AVD with
`hw.ramSize=1907` ran with 4096 MB), and what the emulator's own log said at its last boot (`Increasing RAM size to
N`, kept in `~/lsk/emus/ram/<avd>.json` while its `config.ini` keeps the same RAM and screen; it never lowers the
figure; a boot whose log names no raise, `avd create` and `avd delete` of that name remove it). Lanstoke passes no `-memory`. `avd list` names each figure and why (`needs 6144 MB to run (RAM 4096: the
emulator's least at 800dp)`); `can start now` counts emulators with the cheapest AVD that is not running. `avd
start` stops the CLIENT's idle box when less than that is available, and refuses when it is still short. Available
memory is the kernel's `MemAvailable` plus, on ZFS, the ARC above its minimum: Linux counts the ARC as used
though it shrinks when programs need the room.

A Gradle job first takes its project (never two jobs in one project: lock `proj@<client>@<project>`; `status` shows a CLIENT only its own), then one
of `LSK_MAX_GRADLE` (1) Gradle slots (`gradle`, `gradle-2`, …). A slot beside a running build is taken only
while `LSK_GRADLE_MIN_MB` (4000) MB is available. Two builds started together never refuse each other while a slot
is free: a slot is taken by its own lock, with no look first; one that finds every slot taken tries again for about a
second (another job's look or take holds a slot for a moment), and once it holds one checks the memory and CPUs again
(a build that started meanwhile runs beside it). It waits up to `LSK_QUEUE_MIN` (20) minutes for both: for its
project `QUEUED waiting for <host>/proj@… (held by <caller>)` once, for a slot in line (below), then answers `REFUSE busy`. Two builds of one CLIENT share its box (a
second Gradle daemon starts in it) and its `/tmp`: a project that moves its build dir into `/tmp` may then
find the other build's fresh files among its `_tmp/` results, and the job says so. An AVD another CLIENT uses, or one emulator more than
`LSK_MAX_EMUS` (2), is refused at once; `avd start <avd> queue=<min>` waits in line for an AVD slot instead (below).

**The line (M-9).** A build that holds its project writes a ticket, `~/lsk/queue/gradle/<time>-<job-id>.json` (its
CLIENT, label, kind, its usual time, its process by pid, boot and start time), and only the oldest live ticket takes
a free slot: arrival order, never chance. A slot that is free with no memory or CPU room for it is still a wait, in
order. The ticket goes when the job takes its slot or gives up (refused, cancelled); one whose process is gone
(killed with -9) is skipped and removed by the next look, and the reaper removes what is left. One that cannot be read
counts and stays while the error passes (too many open files, no memory, a signal) or for its first 5 s; past that
(its mode or owner changed: EACCES, EPERM; any other error) it is moved aside to `<name>.broken` and logged once in
`errors.log` (`QUEUE`), so no ticket keeps the line waiting for good. A job sent again after it gave up comes in at
the back. The job says `QUEUED <job-id> pos=<n>/<of> start~<min> waits=gradle (ahead:
<r> running eta~<min>, <w> waiting[; <why>])` (at most 200 bytes) at once and again only when its place moves:
`pos=1` is next, `of` counts what runs and its own place; `state` adds `pos=<n>/<of> waits=gradle` to its waiting
line. `queue=no` never stands in line: it is refused at once also while jobs wait in line
(`held for the line: <n> job(s) waiting before it`). A test whose AVD booted with its build's room reserved
(below) stands in no line and tries as often as the first in line: that room is counted already, and a job in line
could otherwise wait for it. Its build goes after the builds that were in line when its AVD was admitted and before
the later ones; and while builds wait in line and a Gradle slot is free, a test's AVD is admitted only with CPU room
for the first of them too (`no CPU room: … an AVD, its build and the first build in line need <n> (LSK_CPUS_PER_AVD):
avd start <avd> queue=<min> first, then test`, one line of at most 240 bytes), and its memory (`LSK_GRADLE_MIN_MB`)
where that build would run beside another, so its reservation never keeps it out of a slot. With every slot taken
that build starts only as a running one ends, whose room it takes over: not counted again. A test refused for CPU
room is pointed to `avd start <avd> queue=<min>`, which waits in line for that room; the test then uses that AVD.
`avd start <avd> queue=<min>` (1 to `LSK_QUEUE_MIN`) does the same for an AVD slot (`~/lsk/queue/emus/`,
`waits=emus`, `start~?`): where it would be refused for `LSK_MAX_EMUS`, the CPUs or the memory, it waits in line
up to that long and starts in its turn, or answers `REFUSE …; waited <min> min in line (queue=<min>)`. One that can
never fit (`LSK_MAX_EMUS=0`, or its AVD needs more memory than the SERVER would have with every AVD, box and job of
Lanstoke's stopped) is refused at once: `REFUSE …; it never fits: <why>, so it waits in no line (queue=)`. Its first
try comes before the line (an AVD that runs for it already is used at once); the first in line leaves the line when
it finds that AVD running or booting under another job. As it launches its AVD it waits no more, but its ticket stays,
marked, until its start ends: while a stale lock's retry (L-14) launches it again, that slot stays its own
(`… 1 start(s) of the line launching again`), never taken by a start behind it. Meanwhile an AVD start without
`queue=` that needs a slot is refused at once (`<n> AVD start(s) wait in line for a slot (avd start <avd>
queue=<min>)`), a test that must boot its AVD too (`…: avd start <avd> queue=<min> first, then test`); `test` itself
takes no `queue=<min>` (refused before anything boots). Local use still comes first (below). `queue` shows both lines.

**AVD windows (M-10).** `reserve emus <count> for=<min> [in=<min>] [note=<word>]` writes
`~/lsk/queue/reservations/r<n>.json` (0600, under the flock `line-reserve`; its CLIENT, label, note, count, start and
end as this host's clock time, the AVDs started in it), so sessions plan around each other without messages. It ends
by itself: at its end; 5 min after its start for each slot no AVD of its owner was started in; when released; when the
AVDs started in it run no more (`avd stop` then says `released r<n> …: its AVD <avd> stopped`; a crash, the reaper's
idle stop or any other stop ends it too). Every reader works that out from the clock and the AVDs that run, so a window
ends on time whether the reaper ran or not; the reaper (`lsk-job reap`, each minute) only removes the files of ended
windows (one that ended unused 30 min after that end), a link or file named as one that is none, and a crash's tmp
file. A CLIENT has at most 2 windows, open or to come, whatever its labels, and one open window a label; a label whose
window ended unused (no AVD of its own started in it by 5 min after its start) reserves again 30 min after that end:
neither a CLIENT with many labels nor a label reserving again each time keeps the slots from others. An AVD that
its owner starts while its window is open (not before it opens) is the window's from then on: the window turns into
that AVD's own line and keeps no slot of its own. What a window binds is `LSK_RESERVE` (SETTINGS.md): `note`, the
default, binds nothing: another owner's AVD start says `note: reserved 14:30-14:50 by owner=<label>` (another CLIENT:
`by another CLIENT`) and goes on. `slot`: while a window is open, its slots that no AVD started in it holds are kept
from other owners' starts: such a start is refused, `busy: <host> keeps an AVD slot until 14:35 for a window reserved
14:30-14:50 by … (LSK_RESERVE=slot), or until it is released (avd start <avd> queue=<min>)` (until: 5 min after its
start, or its end if sooner: a slot no AVD of its owner holds then is no longer kept), or with `queue=<min>` waits in
M-9's line, trying again at once when the window ends or is released. Against the line: a start that stood in line
before the window opened is not kept out by it (a window never goes ahead of a start already waiting); the window's
owner, starting in its open window, waits only behind those, and passes the starts that came after it opened. A window
that is still to open binds nothing yet. This host's own user and Lanstoke are never kept out. `can start now` in
`status` leaves the kept slots out (`emulators 0 (reserved)`).

**CPUs (L-29).** Memory alone admitted a second AVD and a build beside an AVD on a 4-CPU SERVER, whose load then
reached 10-23 and failed nearly every timing-bound test of both AVDs. So each AVD of Lanstoke's that runs, and each
build, is counted at `LSK_CPUS_PER_AVD` (2) CPUs. A build beside an AVD (not its test's own AVD) starts only while
those and one more fit in the CPUs; another AVD only while it and a build beside it fit (two more), so the AVDs never
take the CPUs and leave every build waiting: at 2 each, a 4-CPU SERVER runs one AVD and a build beside it. Either way
the 1-minute load, which counts this host's own user's work, must leave as many free. A test whose AVD boots reserves
its build's room from that start until its build holds its Gradle slot: other jobs count it as a running build, and
the build itself is not held back by the load its own boot raised. A
first AVD is not held back by CPUs, whatever builds run (a test's build then waits for its slot), nor is a build with
no AVD running. An `avd start` without that room is
refused at once (`REFUSE busy: <host> has no CPU room: …`), as for memory, and so is an `itest` whose AVD is not running
yet unless its AVD and its build both fit (`an AVD and its build need …`: never an AVD booted for a build that would
then wait); a build waits
in line for its Gradle slot (`QUEUED <job-id> pos=1/… (ahead: …; no CPU room: …)`), then `REFUSE busy`. `can start now` says
`0 (cpus)`. `LSK_CPUS_PER_AVD=0` turns the count off.

**What a CLIENT sees of another's work: counts.** A CLIENT sees its own jobs, logs, streams, projects, AVD runs and locks
in full. Another CLIENT's it sees only as `another CLIENT` and in counts: `status` counts their emulators and locks
(`other CLIENTs: …`), `avd list` says `running for another CLIENT` (no serial, GPU mode or versions) and `made by another
CLIENT`, and `QUEUED`, `busy` and other refusals name the holder `another CLIENT` (never its name, its address or its
job). `queue` (M-9) shows another CLIENT's running and waiting jobs as `another CLIENT` with their times alone
(time held, usual time left, when it may start; never a project, word, job id or label); only where this host's user
set `LSK_QUEUE_NAMES=on` does it name them `CLIENT <name>`; an AVD window of another CLIENT (M-10) shows in `queue` and `reserve list` as `reserved 14:30-14:50` alone (with `emus=<n>` when it keeps more than one slot; `state` names only the caller's own), and an AVD start it touches says `by another CLIENT`; a lock that Lanstoke's own reaper holds reads `Lanstoke's reaper (since <time>)` and is no CLIENT's count. Why an AVD stopped is quoted only for the caller's own run (`… stopped at <time> by <who>: <why>`, who from its
own field in `~/lsk/emus/stopped/`); of another CLIENT's run, only `its last run, another CLIENT's, stopped at <time>`
(its errors are its own). The SERVER's own user (`local`) sees everything. Job records keep `env=<NAME>=…`: the name, never the value.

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
run (a local holder or emulator: `REFUSE busy … in local use` at once; a CLIENT reads only its kind, `an emulator
of this host's user`, `a Gradle build of this host's user` or `a hold of this host's user`, never its pid, Claude
session or project, which this host's own callers see in full), and `hold who gradle` before
each build, once it holds its Gradle slot (a local holder or running `gradlew`: `QUEUED`, up to
`LSK_QUEUE_MIN`, then `REFUSE`; this wait comes after the slot's own, so a build can wait up to twice
`LSK_QUEUE_MIN` in all). `hold who` names only its first match, and it sees Lanstoke's own builds too: when
that match is a Gradle wrapper running in `~/lsk/ws/` (another Lanstoke build), lsk-job looks behind it with
`pgrep` itself, and any wrapper whose working dir is elsewhere (or cannot be read) is local use. A process in a PID
namespace that Lanstoke recorded, or in one made inside it however deep (the kernel's own line of namespaces is
followed, `NS_GET_PARENT`), is Lanstoke's and never local use, whatever its name, command
line or working dir: a build can name a process like Gradle or an emulator. Lanstoke records the namespace of each box
and of each AVD of its own network when it starts (`~/lsk/pidns/`: its first process, bwrap's child, by pid, boot and
start time, and the namespace's inode), and a record counts only while that first process runs, in this boot. A box
never runs unrecorded: one that cannot be recorded is stopped and the job refused, and a box whose `box.sock` no
longer answers (a box can remove it) is killed through its namespace's first process before a new one starts. Every
other namespace is this host's own use: Android Studio, Gradle or an emulator in a Flatpak or another container still
comes first, and so does a process whose namespace cannot be told. An idle Gradle daemon does not count as use. Without the tool, or with
`LSK_HOLD=off`, local use is not checked, and `status` says so. If the tool fails or `jq`/`pgrep`
is missing, the job is refused. The check runs without Claude's session variables, so a server
started from a Claude session still sees that session's own use. A new emulator also skips console
ports that a local emulator already uses.

**Lanstoke stops only what it started.** A job's record and an AVD's state keep its process's pid with the boot it
ran in (`/proc/sys/kernel/random/boot_id`) and the time it started (clock ticks since boot, `/proc/<pid>/stat`).
`cancel`, `avd stop`, an idle AVD's stop and a time cap signal through a pidfd, after checking both: a pid that another
process has got since (after a restart of the SERVER, or once the process ended) is never signalled. A group (an
emulator with its lsk-netd and its namespace, an SDK tool with what it started) is signalled process by process, each
checked the same way and started no earlier than the first. An AVD state from before this check (no start time) gets
it from `/proc` while its pid runs that AVD's emulator (`-avd <avd>` in its command line) and started no later than
the state was written; else that pid is another process's, and the state is dropped with nothing signalled. A running
job's record from before this check (a job the version before an update started) is cancelled only when its pid runs
python3 (`/proc/<pid>/exe`) as `python3 -I <a Lanstoke server folder>/lsk-job` with the record's job word and project,
as this user, with the record's peer in its `LSK_PEER`, its id ends in that pid, and it started no later than the
record was written and before the lsk-server that runs now (lsk-job's parent, else its `server.pid`); else `cancel`
is refused as before. An AVD
state is never removed while its process may still run: when the kill is refused, the state stays, `avd stop` is
refused with the reason, and `errors.log` says so once (`AVD … not stopped`). A record or state written by lsk-job is written whole (a temporary file, then a rename).

**Projects:** each CLIENT has its own workspace `~/lsk/ws/<client>/`; a project is a folder there
with `./gradlew`, sent with `lsk-client.sh push`. A project that is a link is refused (the box can write the workspace and put
one there). Every file `lsk-job` reads from a workspace or a box's `/tmp` (outputs, test reports,
`gradle.properties`, an APK to install) is read following no link in its path, so a link the box puts
there never makes it read, change or remove a file elsewhere on this host. Signing files stay on the CLIENT,
and so does what git ignores there (`lsk-client.sh push` holds them back): a release is built here without its
key, and the CLIENT signs what comes back (`lsk-client.sh release`). Gradle itself, the Android Gradle plugin and the libraries come with
the project: its wrapper downloads its Gradle into the CLIENT's box, Maven the rest. The SDK packages
come from here, read-only in the box. A build that fails because this SDK lacks a platform or
build-tools package (Gradle's "Failed to install the following SDK components") gets it installed
here with the SDK's `android` tool, under the SDK lock and outside the box, and runs once more
(`LSK_SDK_AUTO_INSTALL=on`, the default). With `off`, or for an NDK or CMake, the job only names the
package: `lsk-client.sh sdk install <package>`, or Android Studio's SDK Manager here.
The `android` tool runs as long as it moves: its output is read as it comes, and an install says every
minute how far it got. When nothing moved for `LSK_SDK_STALL_MIN` minutes (no new output, no new bytes in
the package's folder or the SDK's `.temp` and `.downloadIntermediates`, under 64 KB written to disk by the tool's
processes between two measures; a line drawn again unchanged is no new output, and what cannot be read is never
taken as quiet), Lanstoke stops it; after `LSK_SDK_MAX_MIN` minutes in all (120) it stops it
anyway (`too-long`). The answer then ends `RESULT <id> aborted stalled: sdk install <package> after=<time> on-disk=<n>MB`
(`aborted too-long: …`), after the
tool's last lines and a `left behind:` line; a package folder holding only `.installer` is moved aside at
once, so the same request starts over. A stalled `sdk list` ends `RESULT sdk list fail stalled after=<time>`.

**AVDs:** an AVD needs its `<name>.ini` plus its `<name>.avd/` folder in the AVD folder, and the
matching `system-images/android-XX/<tag>/<abi>` folder in the SDK. When AVDs are copied in from
elsewhere, fix the `path=` line in each `.ini`, then check with `lsk-client.sh avd list` (or, here,
`server/lsk-job avd list`). If they live in another folder, `server/install.sh --reconfigure` asks
again.

`avd start` counts an AVD as booted once adb is authorised on it and `sys.boot_completed` is 1. While it waits,
each boot (of `avd start`, a `test`, `avd wipe`, `avd uninstall`) says the first time it reaches a stage (M-6):
`avd <avd> stage=<stage> t=<s>s` (seconds since its start), the stage one of `adb-offline`, `adb-unauthorized`
(with ` refuse-at=<s>s`: when it is stopped and refused, below), `adb-device` (adb has it, its boot property could
not be read), `booting` (`sys.boot_completed` not 1 yet), `settling` (booted: the steps below), at most one line a
stage whatever adb shows meanwhile, but `adb-unauthorized` again when its `refuse-at` moved (unauthorized, offline,
unauthorized again: a new 2 min), twice a boot at most (a guest that flaps between the two); `launched` (adb lists no such device yet) has no line, the starting line says it.
The stage, with when it began and its `refuse-at`, is in the AVD's state record (`~/lsk/emus/<avd>.json`) at every
change, so `state` shows `avd <avd> booting as <serial> for <you>: stage=<stage> t=<s>s[ refuse-at=<s>s] (<s>s in it)`
while the lsk-job that boots it runs; once booted the stage goes. Until then that job is the record's only writer
(another job's use of the AVD does not stamp it). A stage left by a job that ended before its boot did (killed) is no
boot to `state`, and stays: the next job of the same CLIENT on that AVD (`avd start`, a `test`, a `device` job) takes
that boot over, `avd <avd> stage=<stage> t=<s>s: the job that booted it (<job-id>) ended before its boot did; this job
takes that boot over`, then its stage again: it watches it as its own, within 10 min of its launch (one left longer is
looked at once), settles it and says its booted line (or stops it and refuses if it never boots), so no job uses a
guest still booting, or booted and not settled. Another job of the same CLIENT that finds the AVD booting (a `test`, a `device` job, a second
`avd start`) waits for that boot, after one line, `avd <avd> stage=<stage> t=<s>s: another job of yours boots it
(<job-id>); waiting for that boot`, within the boot's own limit (10 min, then its settling, and 2 min more), and
goes on once it booted; a boot that ended otherwise refuses it with how it ended, and one whose job ended first it
takes over, as above (of several that waited, one; the others wait for it); a `queue=no` test is refused at once instead, and a
`device` job that waited says `avd <avd> already running as <serial>`. A brief answer (`avd start` has one too) shows
the last stage line only of a boot that did not end booted, before the line that ends it. A "not
responding" dialog that has the focus while it settles or after its network check (one of System UI was seen on a
SERVER) is closed with the `CLOSE_SYSTEM_DIALOGS` broadcast and HOME, as again before each `test` and `instrument`. No system app is disabled
or stopped for that: the guest's Wi-Fi deletes every network that an app disabled for the user created, and the
image's setup app creates the AVD's only Wi-Fi network at boot (L-28). In a network of its own, before that
network check, `avd start` turns the guest's mobile data off (its cellular network carries no HTTPS through the
filter, and Android may drop Wi-Fi for it), and turns Wi-Fi off and on once when Wi-Fi is not then the default
network (`LSK_AVD_MOBILE_DATA=on` leaves both alone; L-28). An AVD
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
server mid-job, the gate on a dead link, the server on a UNIX socket); `bash lib/tests/install-test.sh` tests
`install.sh`. The smoke test also runs `server/tests/skill-coverage.py` (the CLIENT skill names every job, word and
action the code takes) and `server/tests/protocol-surface.py` (a change of what a CLIENT sends or reads moves the
protocol number in `PROTOCOL`; CONTRIBUTING.md, "The protocol number"). `bash server/tests/local-stack.sh up` runs the
whole stack on one machine for development (the real client, gate, server and lsk-job; an `ssh` stand-in; fixture
projects), and `selftest` checks it; `compat-check` runs an upgrade, a rollback and CLIENTs and a SERVER on different
code over it; `real-check` (its real mode: the real box and lsk-netd, this machine's SDK read-only, throwaway AVDs,
only inside a resource-capped scope) runs builds, AVDs and the reach barrier for real. None of them proves sshd, the
SERVER's own hardware or its local use: a pull request says what has run for real between two machines.
`server/tests/reference-suite.sh` runs the reference app from a CLIENT against the SERVER
([tests/reference-app/README.md](tests/reference-app/README.md)).
