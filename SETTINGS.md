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
| `LSK_QUEUE_MIN` | `20` | Minutes a build waits for a free slot (`QUEUED`) before `REFUSE busy`. After that it may wait as long again for the SERVER's own use to end. |
| `LSK_JAVA_HOME` | empty: the JDK of `/usr/bin/java` | The JDK that Gradle's launcher runs on in the box. `install.sh` saves it. A JDK outside `/usr` and `/opt` is mounted read-only into the box. A running box keeps its JDK until it next starts. |
| `LSK_SDK_AUTO_INSTALL` | `on` | For a build that fails because an SDK platform or build-tools package is missing. `on` installs the package here (outside the box) and builds once more. `off` only names the package; a CLIENT can still ask for it with `sdk install`. |
| **Boxes and network** | | |
| `LSK_SANDBOX` | on | Only `0` or `off` turns the sandbox off; any other value, typos included, keeps it on. With the sandbox off, Gradle runs directly as the SERVER's user, with that user's files and network, and `LSK_NETWORK=own` has no effect. |
| `LSK_NETWORK` | `own` | `own` gives each box and each AVD that Lanstoke starts a network of its own. It reaches public IPv4 addresses only, through lsk-netd's filter, and never this host, its adb server or the LAN. Each AVD gets its own adb server. This needs the sandbox. `shared` (only when written exactly so) uses this host's network. A running box switches at its next job, unless another build of that CLIENT runs in it. A running AVD switches at its next start. |
| `LSK_BOX_IDLE_MIN` | `30` | Minutes an idle box, with its warm Gradle daemon, stays up. A running box keeps the old value until it next starts. |
| `LSK_BOX_TMP_ROOT` | `/tmp` | The folder that holds each box's `/tmp`: `<root>/lsk-box-<client>`, mode 0700. Change it only while no box runs. |
| **AVDs** | | |
| `ANDROID_AVD_HOME` | empty: the environment's `ANDROID_AVD_HOME`, else `~/.android/avd` | The folder of the AVDs that CLIENTs use and make. `install.sh` saves the one it finds. When set here, it wins over the environment. |
| `LSK_MAX_EMUS` | `2` | AVDs running at once. |
| `LSK_EMU_MIN_MB` | `3000` | The least memory (MB available) an `avd start` needs; an AVD whose RAM + 1024 MB is more needs that much. When memory is short, `avd start` first stops that CLIENT's idle box. |
| `LSK_EMU_IDLE_MIN` | `60` | Minutes an unused AVD runs before Lanstoke stops it. Lanstoke does not stop it while its CLIENT builds. The change applies at lsk-server's next check. |
| `LSK_AVD_CREATE` | `on` | `on` lets CLIENTs make AVDs here with `avd create`; a missing system image is downloaded. `off` writes their orders into `setup-requests.txt`, which **SERVER:** `server/install.sh setup` works through. |
| `LSK_AVD_CREATE_MAX` | `4` | AVDs made by CLIENTs that may exist at a time. |
| `LSK_AVD_MIN_FREE_GB` | `20` | GB that must stay free where the SDK and the AVDs live. An `avd create` that would go below this is refused. |
| `LSK_WIPE_AVDS` | none | AVDs a CLIENT may reset for good with `avd wipe`. Separate names with commas or blanks. |
| `LSK_UNINSTALL_AVDS` | none | AVDs a CLIENT may remove an app from for good with `avd uninstall`, in their stored data. Separate names with commas or blanks. |
| **The SERVER's own use, updates** | | |
| `LSK_HOLD` | `~/.claude/tools/holders/hold` | The holders tool, which Lanstoke asks (`hold who`) before a new AVD and before each build, so that the SERVER's own use comes first. `off` turns the check off. A path that is not executable also means no check; `status` says which applies. |
| `LSK_REMOTE_UPDATE` | `off` | `on` lets a CLIENT bring this clone up to what is pushed with `lsk-client.sh update`. That fetches and fast-forwards the branch the clone tracks, never runs the installer, and is refused while a job runs. lsk-server restarts by itself when its own code changed. `off` means only this host's user updates, with `server/install.sh update`. |

### Read by the SSH gate (each connection)

| Key | Default | What it does |
|---|---|---|
| `LSK_GATE_STALL_S` | `300` | Seconds the gate waits for sshd to take more of an answer before it lets the CLIENT go; by then the link is dead. The gate also reads `LSK_PORT` and `LSK_HOME`. |

### Environment only

| Name | Default | What it does |
|---|---|---|
| `LSK_WRITE_TIMEOUT` | `120` | Seconds lsk-server waits for a reader that stopped taking its answer. Set it in the environment of **SERVER:** `server/lsk-server.sh start`; it is not read from the file. |

### What `server/install.sh` writes

The installer saves:

- `ANDROID_HOME`, `ANDROID_AVD_HOME` and `LSK_JAVA_HOME`;
- the sizing keys `LSK_GRADLE_WORKERS`, `LSK_MAX_EMUS` and `LSK_MAX_GRADLE`, from this machine's CPUs and
  memory, but only when you accept its proposal.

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
| `LSK_OUT` | empty: `<project>/.lsk/out/<job-id>/` | Where the one-step commands put results. When set, they go to `<dir>/<project>/<job-id>/`, outside the project. |
| `LSK_SSH_REUSE` | on | Queries and quick device actions share one SSH connection, kept 60 s after the last one. `0` or `off` gives each command its own connection. |

### Read by `client/install.sh`

The installer also reads `LSK_SERVER_NAME`, `LSK_USER`, `LSK_ALIAS`, `LSK_MDNS` and `LSK_SSH_KEY`, as in
the table above.

| Key | Default | What it does |
|---|---|---|
| `LSK_PEER_NAME` | asked; Enter takes this host's name | This CLIENT's name on the SERVER: the name of its workspace and of its key there. The installer saves it. |
| `LSK_SKILLS_DIR` | asked; Enter takes `~/.claude/skills` | Where the Claude skill is linked: all your projects, or one project's `.claude/skills`. The installer saves it. |
| `LSK_BIN_DIR` | `~/.local/bin` | Where `lsk-client.sh` is linked. |

### Environment only

Set these for one command or for a shell; they are never read from the file.

| Name | Default | What it does |
|---|---|---|
| `LSK_ADDR` | none | An IPv4 address to try first, like `--addr <ip>`. It is used only if it shows the pinned host key. |
| `LSK_PROJECT` | the folder's name | The SERVER project that `build` and `itest` use. Set it when two checkouts sit in folders with one name. |
| `LSK_PUSH_GIT` | `0` | `1` or `on` also sends `.git/` with `push`. This is needed only when the build reads git. |
| `LSK_RESUME_MIN` | `30` | Minutes `lsk-client.sh` keeps trying to print the rest of an answer that broke off. |
| `LSK_RESUME_NAP` | `5` | Seconds between those tries. |
| `LSK_NO_CACHE` | unset | Any value keeps `lsk-client.sh` from saving the address that worked (`~/.cache/lsk/<alias>.addr`). |
| `LSK_TRANSPORT`, `LSK_SERVER`, `LSK_TOKEN` | `ssh` | `LSK_TRANSPORT=http LSK_SERVER=http://<ip>:8765` talks to a SERVER with `LSK_BIND=0.0.0.0` directly, unencrypted. The token comes from `LSK_TOKEN` or `~/.config/lsk/token`. |

## Names that are not settings

- **Set by Lanstoke for each request**, never read from the file: `LSK_PEER` (the CLIENT whose workspace and
  box a job uses), `LSK_WHO` (who sent it, for the logs) and `LSK_ASKED_BY` (whose AVD order the SERVER's
  user carries out in `install.sh setup`).
- **Tests only:** `LSK_SETUP_*` and `LSK_HOST_KEY`, used by `lib/tests/install-test.sh`, and `LSK_REAL_*`,
  used by `server/tests/real-sdk.sh` (see `README.md`).
