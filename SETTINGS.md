# Settings: `lsk.local.conf`

Each machine keeps its settings in `lsk.local.conf` at the root of its clone. Git ignores the file. The
installers write it: `server/install.sh` on the SERVER, `client/install.sh` on a CLIENT. You may add or
change lines yourself.

Below is every key Lanstoke reads, with its default and when a change takes effect. Lanstoke reads no other key,
and no other settings file.

## The format

- **Lines.** Write one `KEY=VALUE` per line. Nothing in the file is executed. Blanks around the key and
  the value are dropped.
- **Comments.** A comment is a line of its own that starts with `#`. A `#` after a value becomes part of
  the value.
- **Case.** Keys may be written in any case: `lsk_remote_update = ON` is `LSK_REMOTE_UPDATE=on`. So may
  `on`/`off` switches. Paths and AVD names keep their case.
- **Repeats.** When a key is set twice, its last line counts.
- **Home folder.** A value that starts with `~/` means the home folder of the account that reads it.
- **Another file.** `LSK_CONF=<file>` in the environment makes Lanstoke read that file instead; the tests use it.

## SERVER

### Read when lsk-server starts

`server/lsk-server.sh` reads these when it starts lsk-server; after you change one, run
**SERVER:** `server/lsk-server.sh restart`. If the shell that runs `lsk-server.sh` sets one of these, its
value wins over the file.

| Key | Default | What it does |
|---|---|---|
| `ANDROID_HOME` | `~/Android/Sdk` | The Android SDK: adb, the emulator, platforms, build-tools and system images. `install.sh` saves the one it finds. |
| `LSK_HOME` | `~/lsk` | Workspaces, results, boxes, logs, `setup-requests.txt` and lsk-server's token. |
| `LSK_PORT` | `8765` | lsk-server's port. The SSH gate connects to it on 127.0.0.1. |
| `LSK_BIND` | `127.0.0.1` | `127.0.0.1` means requests arrive through SSH only. `0.0.0.0` also accepts direct HTTP from the LAN with the token, unencrypted. |
| `LSK_ALLOW` | this host's LAN /24 networks when lsk-server starts, plus `127.0.0.1/32` | The networks lsk-server accepts, comma-separated. If you set it, keep `127.0.0.1/32` in it, because requests through SSH come from there. `install.sh` also writes these networks into each CLIENT key's `from="…"`, so after a change also run **SERVER:** `server/install.sh`; it offers to update the keys. |

### Read by each request

Every request starts `lsk-job` afresh, so a change applies from the next request, apart from the
exceptions noted in the table. The SERVER's environment does not override these keys.

| Key | Default | What it does |
|---|---|---|
| **Builds** | | |
| `LSK_MAX_GRADLE` | `1` | Gradle jobs at once, across all CLIENTs. Two jobs never run in one project. |
| `LSK_GRADLE_MIN_MB` | `4000` | Memory (MB available) a build needs before it starts beside another one. |
| `LSK_GRADLE_WORKERS` | `3` | The highest `--max-workers` Lanstoke picks for a build that names none. Lanstoke picks the CPUs the load leaves free, at least 1. A CLIENT's own `--max-workers=N` may go up to the CPU count. |
| `LSK_GRADLE_MAX_MIN` | `45` | Minutes a Gradle job, an `instrument` or an `orchestrate` may run before it is stopped. |
| `LSK_QUEUE_MIN` | `20` | Minutes a build waits for a free slot (`QUEUED`, in line: M-9) before `REFUSE busy`. After that it may wait as long again for the SERVER's own use to end. Also the most an `avd start <avd> queue=<min>` may ask to wait in line for an AVD slot. |
| `LSK_QUEUE_NAMES` | `off` | `queue` (M-9) shows another CLIENT's running and waiting jobs as `another CLIENT`, with only their times (S-8: other CLIENTs as counts). `on`, this host's user's choice, names them `CLIENT <name>` instead, still with only their times (never a project, word, job id or label); anything but `on` counts as `off`. |
| `LSK_RESERVE` | `note` | What an AVD window (`reserve emus <n> for=<min>`, M-10) binds. `note`: it is an announcement, shown in `queue` and `reserve list` (to another CLIENT as `reserved 14:30-14:50` alone, `emus=<n>` past one slot) and, the caller's own, in `state`; another owner's `avd start` says `note: reserved 14:30-14:50 by …` and goes on. `slot`: while a window is open, its slots that no AVD started in it holds are its owner's: another owner's `avd start` is refused, naming when the slot goes (5 min after the window's start, or its end), or waits in line with `queue=<min>` (a start already in line when it opened goes first). `off`: `reserve` is refused and no window is read. Anything else counts as `note`. This host's own user is never kept out. |
| `LSK_JAVA_HOME` | empty: the JDK of `/usr/bin/java` | The JDK that Gradle's launcher runs on in the box. `install.sh` saves it. A JDK outside `/usr` and `/opt` is mounted read-only into the box. A running box keeps its JDK until it next starts. |
| `LSK_SDK_AUTO_INSTALL` | `on` | For a build that fails because an SDK platform or build-tools package is missing. `on` installs the package here (outside the box) and builds once more. `off` only names the package; a CLIENT can still ask for it with `sdk install`. |
| `LSK_SDK_STALL_MIN` | `5` | Minutes in which nothing moves before Lanstoke stops the SDK's `android` tool (`sdk install`, `sdk list`, `avd create`'s image download, `avd images`): no new output (a progress line drawn again unchanged is none), no new bytes in the package's folder or the SDK's download folders, and under 64 KB written to disk by the tool's processes between two measures (`write_bytes`; reads, pipes and sockets do not count). When neither the folders nor those counts can be read, it is never taken as quiet. An `sdk install` then ends `RESULT <id> aborted stalled: …`, after the tool's last lines and what it left behind; `avd create` and a list end with a `fail` line. A list stops after 2 minutes of that (or `LSK_SDK_STALL_MIN`, when that is shorter), or 5 minutes in all. |
| `LSK_SDK_MAX_MIN` | `120` | Minutes after which an `sdk install` or `avd create`'s image download is stopped even when it keeps moving (a tool that only redraws a spinner never stalls): `aborted too-long: …` (`sdk install`), `fail too-long after=<time>` (`avd create`). |
| **Watching a running job** | | |
| `LSK_WATCH` | `warn` | Each job's watcher (a thread in the job) measures, every 10 s, whether its run moves: new output (a line drawn again unchanged is none), CPU (5% of a core), writes to disk (64 KB, `write_bytes`), IP traffic of its own network (64 KB; a box or AVD of `LSK_NETWORK=own` only), bytes under its folders. A process waiting for the disk (state D) or for a CPU (half the time) is starved, not quiet; processes that cannot be found are unknown, never quiet. `warn`: a run with nothing moving for `LSK_WATCH_QUIET_MIN` says `quiet: <time> in <phase>: …` once, and `moving again: …` once when it moves again. `off` (only when written so) says nothing. Either way the watcher writes `jobs/<id>.progress` and keeps each phase's time and longest quiet gap in the job's record. It never stops a job: the limits above do. |
| `LSK_WATCH_QUIET_MIN` | `10` | Minutes of nothing moving before the watcher says `quiet:`, `state` reads the job `quiet` and `lsk-client.sh wait` returns at it (exit 10). A value under 1 means 1; a value that is no number above 0 means 10. |
| **Boxes and network** | | |
| `LSK_SANDBOX` | on | Only `0` or `off` turns the sandbox off; any other value, typos included, keeps it on. With the sandbox off, Gradle runs directly as the SERVER's user, with that user's files and network, and `LSK_NETWORK=own` has no effect. |
| `LSK_NETWORK` | `own` | `own` gives each box and each AVD that Lanstoke starts a network of its own. It reaches public IPv4 addresses only, through lsk-netd's filter, and never this host, its adb server or the LAN. Each AVD gets its own adb server. This needs the sandbox. `shared` (only when written exactly so) uses this host's network, and leaves open what `own` closes: a box then reaches this host's own TCP services and its abstract UNIX sockets (X11's among them), and this host's adb server, whose `forward` and `reverse` reach the SERVER user's session (its D-Bus, its agents): CLIENT code can run outside the box. An AVD then runs on this host's adb server, outside any view. The SERVER user's choice, like `LSK_SANDBOX=0`; `status` says `reach barrier: PARTLY`. A running box switches at its next job, unless another build of that CLIENT runs in it. A running AVD switches at its next start. |
| `LSK_AVD_MOBILE_DATA` | `off` | An AVD in a network of its own (`LSK_NETWORK=own`). `off` (any value but `on`): after each boot (not the boot of `avd wipe` or `avd uninstall`) `avd start` turns the guest's mobile data off (`svc data disable`), because its cellular network carries no HTTPS through Lanstoke's filter (only port 80 gets through) and Android may drop Wi-Fi for it; when Wi-Fi is then not the default network within a few seconds, it turns Wi-Fi off and on once and notes that in `errors.log`. `on`: the guest's mobile data and Wi-Fi are left as they come up, for an app that tests cellular behaviour, with that limit; `on` also gives the AVD's namespace the IPv6 address its modem needs (`fd00::1` on `lo`; with `off` the modem does not connect, and the booted line does not say `modem=none` for it), and with that address an older image's HTTPS through the filter breaks too, not only its cellular network's (seen on an API 30 image: nothing but port 80 got through, Wi-Fi too). Takes effect at the next `avd start`. |
| `LSK_BOX_IDLE_MIN` | `30` | Minutes an idle box, with its warm Gradle daemon, stays up after its last command (`state` and `status` say `stops-in=<n>m` of a CLIENT's own box). A running box keeps the old value until it next starts. |
| `LSK_BOX_TMP_ROOT` | `/tmp` | The folder that holds each box's `/tmp`: `<root>/lsk-box-<client>`, mode 0700. Change it only while no box runs. |
| **AVDs** | | |
| `ANDROID_AVD_HOME` | empty: the environment's `ANDROID_AVD_HOME`, else `avd` in the environment's `ANDROID_USER_HOME`, else `~/.android/avd` | The folder of the AVDs that CLIENTs use and make. `install.sh` saves the one it finds. When set here, it wins over the environment. |
| `LSK_MAX_EMUS` | `2` | AVDs running at once. `server/install.sh` proposes about one per 4 GB after 6 GB for your own use, 1 to 4, and no more than `LSK_CPUS_PER_AVD` admits: the CPUs divided by it, less one (an AVD beside another needs a build's room too), at least 1. So 2 CPUs: 1 per AVD, 1 AVD; 4: 2, 1; 8: 2, 3; 12: 3, 3; 16: 4, 3. |
| `LSK_EMU_MIN_MB` | `3000` | The least memory (MB available) an `avd start` needs. An AVD needs its RAM plus `LSK_EMU_OVERHEAD_MB` when that is more: the largest of its `hw.ramSize`, the least the emulator gives its screen (2560 MB; 4096 MB at a smallest width of 600 dp or more, from `hw.lcd.width`, `hw.lcd.height` and `hw.lcd.density`), and the RAM its emulator's log named at its last boot (`Increasing RAM size to N`, kept while its `config.ini` says the same and its boots say so). `avd list` names each AVD's figure; `can start now` counts with the cheapest stopped one. When memory is short, `avd start` first stops that CLIENT's idle box. |
| `LSK_CPUS_PER_AVD` | `2` | CPUs counted for each running AVD of Lanstoke's and each build (and the build of a test whose AVD boots, from that start until it holds its slot). A build beside an AVD (not a test's own) starts only while those and one more fit in the CPUs, another AVD only while it and a build beside it fit, and the 1-minute load must leave as many free (a first AVD is never held back, whatever builds run); else `avd start` is refused, a test whose AVD is not running is refused unless its AVD and its build both fit, a build waits (`QUEUED`), and `can start now` says `0 (cpus)`. At 2, a 4-CPU host runs one AVD and a build beside it. `0`: CPUs are not counted. `server/install.sh` proposes 1 below 4 CPUs (at 2, a build beside an AVD would never fit), else a quarter of the CPUs, 2 to 4. |
| `LSK_EMU_SETTLE_S` | `180` | After a boot, `avd start` (and an `itest`'s AVD) waits until this host's 1-minute load is below its CPUs + 1 (that load trails the boot by about a minute) and the launcher has the focus (a "not responding" dialog met meanwhile is closed, the lock screen dismissed), at most this many seconds, then says `settled after N s (…)` or `not settled after N s: <why>; going on` in its booted line, right after the boot's time, and goes on. `0`: no wait. |
| `LSK_EMU_OVERHEAD_MB` | `2048` | Memory an emulator takes beyond its guest's RAM (qemu, the GPU emulation, its images' page cache), added to each AVD's RAM above. |
| `LSK_EMU_IDLE_MIN` | `60` | Minutes an unused AVD runs before Lanstoke stops it. The change applies at lsk-server's next check. `state`, `avd list`, `status` and `queue` say `stops-in=<n>m` of a CLIENT's own AVDs (none while it boots); a session's open `watch mine` says it once, 10 minutes before (half the limit when that is less), and at its end how long the session's AVDs still run (one line). The first build of the AVD's CLIENT in those 10 minutes or past the stop holds it (`stops-in=after-build`); once that build ended, the warning comes and the stop 10 minutes later. That grace comes once an idle period: after it, a build holds the stop only while it runs, and the AVD stops at Lanstoke's first check with none. A device action, or `avd keep <avd>`, counts as a use. |
| `LSK_EMU_KEEP_MAX_MIN` | `120` | The most minutes `avd keep <avd> for=<min>` holds an AVD beyond `LSK_EMU_IDLE_MIN`: its idle time then starts that much later. A larger `for=` is refused, naming this limit. `0` turns `for=` off, and so does any value that is no whole number of minutes (`off`, `no`, `-1`); `avd keep` alone still counts as a use. `server/install.sh check` does not read it. |
| `LSK_AVD_CREATE` | `on` | `on` lets CLIENTs make AVDs here with `avd create`; a missing system image is downloaded. `off` writes their orders into `setup-requests.txt`, which **SERVER:** `server/install.sh setup` works through. |
| `LSK_AVD_CREATE_MAX` | `4` | AVDs made by CLIENTs that may exist at a time. |
| `LSK_AVD_MIN_FREE_GB` | `20` | GB that must stay free where the SDK and the AVDs live. An `avd create` that would go below this is refused. |
| `LSK_WIPE_AVDS` | none | AVDs a CLIENT may reset for good with `avd wipe`. Separate names with commas or blanks. |
| `LSK_UNINSTALL_AVDS` | none | AVDs a CLIENT may remove an app from for good with `avd uninstall`, in their stored data. Separate names with commas or blanks. |
| **The SERVER's own use, updates** | | |
| `LSK_HOLD` | `~/.claude/tools/holders/hold` | The holders tool, which Lanstoke asks (`hold who`) before a new AVD and before each build, so that the SERVER's own use comes first. `off` turns the check off. A path that is not executable also means no check; `status` says which applies. |
| `LSK_REMOTE_UPDATE` | `off` | `on` lets a CLIENT bring this clone up to what is pushed with `lsk-client.sh update`. That fetches and fast-forwards the branch the clone tracks, never runs the installer, and is refused while a job runs. lsk-server restarts by itself when its own code changed. `off` means only this host's user updates, with `server/install.sh update`. |
| **Logs** | | |
| `LSK_LOG_MAX_MB` | `64` | The most, in MB, that a job's answer (its event file), a job's log, a box's log (`box-<client>.log`), an AVD's log (`emu-<avd>.log`, an AVD in a network of its own) and a network log (`net-box-…`, `net-avd-…`) hold. Past that, only the first part and the last part (a quarter of it, at most 4 MB) are kept, with a `dropped: <n> bytes …` line between them. At least 1. A running box and a running AVD keep the value they started with. |

### Read by `server/lsk-server.sh view` (the live status page)

The page is off until this host's user runs **SERVER:** `server/lsk-server.sh view`; the installer never starts it.

| Key | Default | What it does |
|---|---|---|
| `LSK_VIEW_IDLE_MIN` | `30` | Minutes the page's process stays after the last page closed; then it ends by itself. Read when `view` starts it; the environment's value comes before the file's. A value that is no number of minutes (decimals are taken): `view` refuses to start (exit 2). |
| `LSK_VIEW_OPEN` | empty | `never`: `view --open` neither asks nor opens a browser; the URL still prints. Answering `N` to its question writes it. |

### Read by the SSH gate (each connection)

| Key | Default | What it does |
|---|---|---|
| `LSK_GATE_STALL_S` | `300` | Seconds the gate waits for sshd to take more of an answer before it lets the CLIENT go; by then the link is dead. The gate also reads `LSK_PORT` and `LSK_HOME`. |
| `LSK_GATE_HUNG_S` | `60` | Seconds without a heartbeat from lsk-server (`~/lsk/server.beat`, written every 10 s from the loop that accepts connections) after which the gate, while it waits for an answer, says `HUNG lsk-server on this host runs (pid …) but does not answer …` and ends with exit 3, as for `DOWN`; only while the process the heartbeat names still runs (a stopped or killed one is `DOWN`). A request that finds lsk-server not answering at all gets `HUNG` when its process runs and the heartbeat is that old, else the usual `DOWN`. At least three of the heartbeat's own periods. The job, if one started, goes on. |

### Environment only

| Name | Default | What it does |
|---|---|---|
| `LSK_WRITE_TIMEOUT` | `120` | Seconds lsk-server waits for a reader that stopped taking its answer. Set it in the environment of **SERVER:** `server/lsk-server.sh start`; it is not read from the file. |
| `LSK_BEAT_S` | `10` | Seconds between two heartbeats of lsk-server (`~/lsk/server.beat`; at least about 0.5, the accept loop's own pace). A test setup's: keep it well under `LSK_GATE_HUNG_S`. Read from lsk-server's environment only. |
| `LSK_FOLLOW_KEEPALIVE_S` | `60` | Seconds a `follow` (`watch`, `wait`) that has nothing to say waits before it sends an empty line, which the CLIENT reads past: a link that went silently then dies within TCP's retries (minutes, not TCP keepalive's two hours), and frees its follower. A test setup's (pipe-test) to make it short; read from the environment of lsk-server only, never from the file. |
| `LSK_WATCH_QUIET_S` | (none) | A test setup's (`server/tests/local-stack.sh`, smoke): the watcher's quiet limit in seconds, instead of `LSK_WATCH_QUIET_MIN` and its one-minute floor. Read from the environment of lsk-server (its jobs get it) or lsk-job only; never from the file. |
| `LSK_SOCKET` | (none) | A test setup's (`server/tests/local-stack.sh`): the path of a UNIX socket that lsk-server listens on instead of any TCP port, and that the SSH gate then connects to (never TCP). Its folder must be a 0700 folder of the account's own, outside the clone, `ws`, `box`, a box's `/tmp`, `/usr`, `/etc`, `/sys` and `/opt` (keep it out of the SDK and the JDK too: lsk-server cannot tell where they are); a connection from another account is closed, and the token is still asked. lsk-server refuses it together with a LAN address in `LSK_BIND`. Read from the environment of lsk-server and of the gate only, never from the file, so `lsk-server.sh` and a real SERVER's gate never use it. |

### What `server/install.sh` writes

The installer saves:

- `ANDROID_HOME`, `ANDROID_AVD_HOME` and `LSK_JAVA_HOME`;
- the sizing keys `LSK_GRADLE_WORKERS`, `LSK_MAX_EMUS`, `LSK_MAX_GRADLE` and `LSK_CPUS_PER_AVD`, from this machine's
  CPUs and memory, but only when you accept its proposal.

It proposes each sizing key only while the file lacks it, and never changes one you set. Every other key
keeps its default until you write it.

## CLIENT

### Read by `lsk-client.sh` (each command)

The environment wins over the file.

| Key | Default | What it does |
|---|---|---|
| `LSK_SERVER_NAME` | written by `client/install.sh` | The SERVER's host name. Without it `lsk-client.sh` answers "no server set up". |
| `LSK_USER` | written by `client/install.sh` | The account on the SERVER. |
| `LSK_ALIAS` | `<server>-lsk` | The name the SERVER's host key is pinned under in `~/.ssh/known_hosts`. |
| `LSK_MDNS` | `<server>.local` | The mDNS name tried when the last address that worked no longer answers. |
| `LSK_SSH_KEY` | `~/.ssh/lsk_<server>` | This CLIENT's private key for the SERVER. It never leaves `~/.ssh`. |
| `LSK_OUT` | empty: `<project>/.lsk/out/<job-id>/` | Where the one-step commands put results. When set, they go to `<dir>/<project>/<job-id>/`, outside the project. Each pull adds its job's line to the results index, `<dir>/index.tsv` (empty: `<project>/.lsk/out/index.tsv`, the folder `build` pulls into, found from a subfolder: the nearest with `gradlew` or a `.lsk/out/` of this user's alone, never above a repository's root or into `~/`; another user's is never read or written, group and other write bits are taken off this user's own; `results sync` refuses a folder that is no project), under a lock waited for 10 s at most, and `LATEST` in the project's folder names its newest; `lsk-client.sh results` reads it, each folder relative to it. Only `<dir>/<project>/<job-id>/` and `<dir>/<job-id>/` (`wait pull=` there; no project, no `LATEST`) get a line: a `wait pull=` elsewhere none. Plain file names, no links: it may be an NTFS disk. |
| `LSK_SSH_REUSE` | on | Queries and quick device actions share one SSH connection, kept 60 s after the last one. `0` or `off` gives each command its own connection. |
| `LSK_ANSWER` | `auto` | How much of a build's or a test's answer `lsk-client.sh` prints (`gradle`, `test`, `build`, `itest`, `device <avd> instrument` or `orchestrate`, and `run` with those). `brief` keeps the lines `client/answer-lines.tsv` names: `ACK`, `QUEUED`, `REFUSE`, `RESULT`, `artifact:`, `tests:`, hints, the first 10 error lines and 5 crash lines, then a count of what it left out and the job's `_out/<job-id>/job.log`, which holds all of it; the one-step commands also leave out rsync's counts and the `pulled` line. `full` prints every line. `auto` is brief when stdout is not a terminal (a Claude session), full at a terminal. `--full` and `--brief` choose for one command. The exit code is the same either way. |
| `LSK_VIEW_IDLE_MIN` | `30` | Minutes `lsk-client.sh view`'s page stays after the last page closed; then it ends by itself. The environment's value comes before the file's; one that is no number of minutes (decimals are taken): `view` refuses to start (exit 2). |
| `LSK_VIEW_OPEN` | empty | `never`: `lsk-client.sh view --open` neither asks nor opens a browser; the URL still prints. Answering `N` to its question writes it. |

### Read by `client/install.sh`

The installer also reads `LSK_SERVER_NAME`, `LSK_USER`, `LSK_ALIAS`, `LSK_MDNS` and `LSK_SSH_KEY`, as in
the table above.

| Key | Default | What it does |
|---|---|---|
| `LSK_PEER_NAME` | asked; Enter takes this host's name | This CLIENT's name on the SERVER: the name of its workspace and of its key there. The installer saves it. |
| `LSK_SKILLS_DIR` | asked; Enter takes `~/.claude/skills` | Where the Claude skill is linked: all your projects, or one project's `.claude/skills`. The installer saves it. |
| `LSK_BIN_DIR` | `~/.local/bin` | Where `lsk-client.sh` is linked. |
| `LSK_BRIEF_HOOK` | unset: offered | `no` (also `off` or `0`): the person answered `n` when the installer offered the `SessionStart` hook `lsk-client.sh brief` for Claude Code's settings, and it is not offered again; `--reconfigure` offers it again, and writes `yes` when it then adds it. The installer saves it. Whether the hook is there is read from the settings file itself (`~/.claude/settings.json`, or `$CLAUDE_CONFIG_DIR/settings.json`), never from here. |
| `LSK_STOP_HOOK` | unset: offered | The same for the `Stop` hook `lsk-client.sh brief --stop`. |

### Environment only

Set these for one command or for a shell; they are never read from the file.

| Name | Default | What it does |
|---|---|---|
| `LSK_ADDR` | none | An IPv4 address to try first, like `--addr <ip>`. It is used only if it shows the pinned host key. |
| `LSK_ADDR_KNOWN_ONLY` | none | `1`: the command tries only the address this CLIENT knows (`LSK_ADDR`, else the last that worked) and does nothing, quietly, when it does not answer: no mDNS, no scan. `lsk-client.sh view`'s page sets it for what it asks, as the status line's refresh does. |
| `LSK_PROJECT` | the folder's name | The SERVER project that `build` and `itest` use. Set it when two checkouts sit in folders with one name. |
| `LSK_OWNER` | the first 8 characters of `CLAUDE_CODE_SESSION_ID`, else none | This session's label (1 to 32 of `A-Z a-z 0-9 . _ -`; set and empty: none). A command carries it as `owner=<label>` after its job word, to a SERVER that announces `owner`; the SERVER keeps it with the session's jobs, AVDs, locks and box use, `jobs mine` lists that label's jobs, and `avd stop`, `box stop` and `cancel` of another label's are refused unless `any-owner`. The agents of one Claude Code session share its default (an agent's `CLAUDE_CODE_SESSION_ID` starts with its session's, and nothing else tells them apart): an agent has a label of its own only when every `lsk-client.sh` call it makes starts with `LSK_OWNER=<label> ` (an `export` does not last from one Bash call to the next), and the session that starts it names that label in its brief. What the CLIENT says it is, no permission. |
| `LSK_PUSH_GIT` | `0` | `1` or `on` also sends `.git` with `push`: the folder, or the file a git worktree or a submodule has in its place (it holds this CLIENT's path to the repository). This is needed only when the build reads git. |
| `LSK_PUSH_SIGNING` | `0` | `1` or `on` also sends release signing material and secrets with `push`: `*.jks`, `*.keystore` (not `debug.keystore`, which Android's tools make with a well-known password), `*.p12`, `*.pfx`, `*.bks`, `*.pem`, `*.key`, `keystore.properties`, `signing.properties`, `secrets.properties`, `.env` and `.env.*`, matched in any case. Without it they stay on the CLIENT, `push` names them, and a copy an earlier push left on the SERVER is deleted, unless the project's `.lskignore` excludes it or a folder it is in: rsync keeps that on the SERVER (`lsk-client.sh remove <project>`, then a push, clears it). With it they are sent though git ignores them. |
| `LSK_PUSH_IGNORED` | `0` | `1` or `on` also sends what git ignores with `push`. Without it, in a git work tree, `push` holds back what `git ls-files -o -i --exclude-standard --directory` lists there and in each submodule and nested repository in it (untracked and ignored; a file git tracks is sent, though an ignore pattern names it), names it in one line (`not sent (git ignores them; .lskinclude sends one): ...`; a `+` line of `.lskignore` does not send it), and deletes a copy an earlier push left on the SERVER, `.lskignore` or not; but not one in a folder `.lskignore` excludes, which rsync keeps whole on the SERVER and never looks into: `push` says so then (`earlier copies of what push holds back under <folder> stay on the SERVER ...`), and `lsk-client.sh remove <project>`, then a push, clears it. Nor, past 10,000 paths `.lskignore` could keep on the SERVER (a file it excludes, any folder git ignores when there is a `.lskignore`), one of those: rsync would check each file against so many rules for minutes, so `push` names none of them and says so (`old copies on the SERVER of <n> paths git ignores may stay there ...`). Its own exclusions (`build/`, `.gradle/`, `local.properties` and the like) come first and stay on the SERVER. `push` gives rsync one rule for each path it holds back, but one for 8 or more files of one ending (`*.tmp`) in a folder where nothing else ends so. Git answers before rsync reads the folders: a file made in between is not held back. With no `.git` (a folder or a file) in the project's folder or a folder above it, `push` sends as before and says it could not ask git. With one there, nothing is sent when git cannot list what it ignores there or in a submodule or nested repository (no git, a moved or damaged repository, `core.bare`, a submodule with files but no `.git`) or git ignores the project's folder itself; nor when a path git ignores is so long that its rsync rule would pass 4,000 bytes (rsync drops such a rule, and would send the path); `LSK_PUSH_IGNORED=1` sends it. `.lskinclude` in the project (a git worktree without one: its main working tree's, as for `.lskignore`) names what a build needs though git ignores it, a `google-services.json` say: one path or rsync-style pattern per line (`*`, `**`, `?`, `[...]` with `[:alpha:]` and the like, a leading `/` anchors, a trailing `/` takes folders only), `#` comments. A pattern decides on what git lists (a file it ignores, or a folder it ignores whole), and sends a folder only when it ends in `/` or `/***`: `config*` sends `config.yml`, not `config-local/`. Inside a folder it sends, what git ignores by a pattern of its own (an `apikeys.properties` ignored everywhere) stays on the CLIENT unless a line that does not send the folder names it too. A path that exists is found inside a folder git ignores whole too. `push` names what it sends this way (`sent (.lskinclude): ...`). It never sends signing material (that needs `LSK_PUSH_SIGNING`), Lanstoke's own exclusions or what `.lskignore` excludes. |
| `LSK_STORE_PASS`, `LSK_KEY_PASS` | none | The upload key's store and key passwords for `lsk-client.sh sign` and `release`, when the project's `signing.properties` or `keystore.properties` has none; without them the passwords are asked at a terminal (with no echo), and the key password defaults to the store's. Never read from `lsk.local.conf`. Only `keytool`, `jarsigner` and `apksigner` get them, in their own environment; `release` keeps them from the SERVER lookup (`ssh-keyscan`, `nc`), `ssh` and `rsync`, and nothing sends them to the SERVER. |
| `LSK_RESUME_MIN` | `30` | Minutes `lsk-client.sh` keeps trying to print the rest of an answer that broke off (`watch` and a `wait` on `follow` too: they ask again from the last whole line they took). |
| `LSK_RESUME_NAP` | `5` | Seconds between those tries. |
| `LSK_WAIT_NAP` | `20` | Seconds between the questions `lsk-client.sh wait <job-id>` asks a SERVER that does not announce `follow` (`log <job-id> 2`; `state <job-id>` at the first and then every sixth, for a job that died or turned quiet), or one whose 4 followers for this CLIENT are taken, and those a one-step command asks after its answer broke off for good. A SERVER that announces `follow` tells `wait` each change on one connection: nothing is asked again. |
| `LSK_DETACH_WAIT` | `20` | Seconds `lsk-client.sh --detach` waits for the job's `ACK` (after a test's AVD boot, or the job's turn in the queue) before it leaves with the stream's id instead (`detached: stream <stream-id> ...`; `wait <stream-id>` reads the `ACK` later). |
| `LSK_RUN_WAIT_MIN` | `120` | Minutes a one-step command (`build`, `itest`, `run`) whose answer broke off for good waits for the job's end on the SERVER; then it says `still running: <job-id> ...` (exit 10) and `lsk-client.sh wait <job-id>` pulls the results where it would have. |
| `LSK_NO_CACHE` | unset | Any value keeps `lsk-client.sh` from saving the address that worked (`~/.cache/lsk/<alias>.addr`), the SERVER's protocol announcement (`~/.cache/lsk/<alias>.protocol`, used for 10 minutes) and the answers to `state` and `queue` that `statusline` prints from (`~/.cache/lsk/<alias>.state`, `<alias>.queue`). |
| `CLAUDE_CONFIG_DIR` | `~/.claude` | Claude Code's own: the folder of its `settings.json`, where `client/install.sh` offers the hooks `lsk-client.sh brief` and `brief --stop`, and where `check`, `clean` and `lsk-client.sh hook` look for them. |
| `ANDROID_HOME` | `~/Android/Sdk` (`~/Library/Android/sdk` on macOS) | This CLIENT's Android SDK, for `sign` and `release`: `zipalign` and `apksigner` from its newest complete build-tools. |
| `JAVA_HOME` | the `PATH`'s, else Android Studio's bundled JDK | The JDK whose `keytool` and `jarsigner` `sign` and `release` run. |
| `LSK_TRANSPORT`, `LSK_SERVER`, `LSK_TOKEN` | `ssh` | `LSK_TRANSPORT=http LSK_SERVER=http://<ip>:8765` talks to a SERVER with `LSK_BIND=0.0.0.0` directly, unencrypted. The token comes from `LSK_TOKEN` or `~/.config/lsk/token`. |

## Names that are not settings

- **Set by Lanstoke for each request**, never read from the file: `LSK_PEER` (the CLIENT whose workspace and
  box a job uses), `LSK_WHO` (who sent it, for the logs) and `LSK_ASKED_BY` (whose AVD order the SERVER's
  user carries out in `install.sh setup`).
- **Set by Lanstoke for this host's own user's view:** `LSK_SERVER_VIEW=1` (`lsk-server.sh state`, `top`, the
  SERVER's live page and lsk-server's stop: the view of every CLIENT's work). The gate and lsk-server drop it from
  their environment, and lsk-job refuses any other value, or the variable for any peer but this host's user.
- **Set by Lanstoke for the processes it starts:** `ANDROID_SDK_ROOT` (the SDK, beside `ANDROID_HOME`; the server
  installer also looks for the SDK in it), `ANDROID_USER_HOME`, `ANDROID_EMULATOR_HOME` and `ANDROID_SERIAL` inside a
  box or an AVD's view.
- **Tests only:** `LSK_SETUP_*` and `LSK_HOST_KEY`, used by `lib/tests/install-test.sh`; `LSK_REAL_*`, used by
  `server/tests/real-sdk.sh` (see `README.md`); `LSK_STACK_*`, used by `server/tests/local-stack.sh`; `LSK_BENCH_*`,
  used by `server/tests/bench-client-tokens.sh`; `LSK_CLIENT` and `LSK_REF_GRADLE`, used by
  `server/tests/reference-suite.sh` (its `--help`); and the test scripts' own `LSK_TEST_*` and `LSK_T_*`.
