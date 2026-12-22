# Security policy

## Reporting a vulnerability

Report it privately through GitHub: the repository's **Security** tab, **Report a vulnerability**.
Please don't open a public issue for it. Include what you ran (SERVER or CLIENT, the command or job
words), what happened, and what you expected.

Only the `main` branch is maintained.

## What Lanstoke promises, and what counts as a vulnerability

Lanstoke runs Android jobs on a SERVER for CLIENT machines on the same LAN, over SSH. A report is a
vulnerability when any of these fails:

- **A CLIENT key runs Lanstoke jobs and nothing else.** It gets no shell, no port or agent forwarding and
  no command of its own, and works only from the SERVER's LAN (`restrict`, `from=`, the forced
  command `lsk-ssh-gate`).
- **Job words never reach a shell on the SERVER.** Every word passes a fixed character set and then
  the job's own rules; `lsk-job` runs programs with argument lists only.
- **A CLIENT stays in its workspace.** Files go to and come from `~/lsk/ws/<client>/` only (rsync
  through `rrsync`); paths a CLIENT names are checked to stay inside it.
- **Gradle runs in the CLIENT's bubblewrap sandbox**, which sees that workspace, its own Gradle home
  and the read-only SDK, and not the rest of the SERVER's home.
- **What Lanstoke runs for a CLIENT sees only what it needs** (the reach barrier). With
  `LSK_NETWORK=own`, the default:
  - An AVD's emulator, its own adb server and `lsk-emud` run in a view of the SERVER built from an empty
    root: the system folders, the SDK and this host's adb key read-only; writable, of this host, only the
    AVD's folder and the start's own temporary folder (the view's `/tmp`); a private home, `/run` and `/dev`
    (with `/dev/kvm`); an environment of its own (no agent, bus or display variables). Nothing in the view holds a
    capability, and `NoNewPrivs` is set; its network namespace is set up from outside, by `lsk-netd`, and
    `lsk-emud` takes its DNS port before anything else, so it starts nothing in a namespace left unset.
  - lsk-job's adb reaches an AVD's adb server only through a descriptor of its socket that it checked
    (`-L localfilesystem:/proc/self/fd/N`), never by a path; that socket's folder is read-only in the view.
    A test's box reaches its own AVD's adb server alone, through a bridge that passes the requests tests need
    and refuses every `forward`, `reverse` and server command.
  - A box sees its workspace, its folder and its `/tmp` writable; the SDK, its JDK and Lanstoke's code
    read-only; `/home` private.
  - Before each AVD start and each box start, a probe runs in the very view the start then uses. The start
    is refused, fail closed, when the probe finds a UNIX socket or named pipe of this host, a writable folder
    of this host other than the view's own, a file of this host the view does not mean to show (by device and
    inode: `~/.ssh`, `~/.gnupg`, `~/.config`, `~/.android`, agent, bus and display sockets, Lanstoke's token,
    other CLIENTs' work), this host's network namespace, a capability, or a variable of the SERVER user's
    session; or when it cannot run.
  - Before that, a path a setting or an AVD's `.ini` names for a view (the SDK, the AVD's folder, its
    `.ini`, the AVD home, the box's JDK) is refused when it is or holds the home folder or `~/.android`, or
    is, lies in or holds `~/.config`, `~/.ssh`, `~/.gnupg` or Lanstoke's home. That is judged by identity
    (device and inode: a link, another mount of the folder, a mount below the path), and for those four also
    by mount (a mount of a folder or file inside one).

  With `LSK_NETWORK=shared` only a box's files are audited (`status`: `reach barrier: PARTLY`); with
  `LSK_SANDBOX=0` there is no box (`reach barrier: OFF`). Both are the SERVER user's choice (below).
- **Lanstoke signals only processes it started**: a record that names a process keeps its boot and its start
  time, and every signal goes through a pidfd after both are checked. A record from another boot is never
  signalled, nor one without a start time (written by the version before an update) unless `/proc` shows its
  pid is still that job's `lsk-job`.
- **A CLIENT follows only its own jobs**: `follow` (`watch`, `wait`) is refused for another CLIENT's job, reads
  nothing of a job whose record is gone or another CLIENT's (each read checks the record again), and holds at most
  4 connections a CLIENT; a follower whose CLIENT went ends with its gate, and one whose link went silently within
  TCP's retries (it writes an empty line a minute), or when its own resume takes its place (the same `fid=`, which
  its reader makes: another follower's never).
- **A CLIENT is shown another CLIENT's work only as counts**: `status`, `jobs` and `state` count it, and
  `avd list` or a lock's holder in a `QUEUED` line says `another CLIENT`, never its name, job ids or words.
  `queue` shows another CLIENT's running and waiting jobs as `another CLIENT` with their times alone; only
  where the SERVER's user sets `LSK_QUEUE_NAMES=on` does it name them (`CLIENT <name>`), never a project,
  word, job id or label. Another CLIENT's AVD window (`reserve`) shows as `reserved 14:30-14:50` alone (with
  `emus=<n>` past one slot): never its number, label or note, and it cannot be released from another CLIENT.
  Job records keep an `env=` word's name, not its value. The view of every CLIENT's work (`server/lsk-server.sh
  state`, `top`, `view`) is the SERVER's own user's alone: the gate and `lsk-server.py` drop the variable that
  asks for it (`LSK_SERVER_VIEW`), and `lsk-job` refuses it for any CLIENT.
- **The live status pages listen on nothing but 127.0.0.1** (`server/lsk-server.sh view`, `lsk-client.sh view`):
  each is a process of its own, started only by its machine's user, that answers 403 to a request without the
  random token in its URL or for another host name, loads nothing from the network (a strict
  Content-Security-Policy, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store`) and
  only reads. A CLIENT never reaches the SERVER's page, which alone shows every CLIENT's work.
- **Device actions run inside the emulator**, which starts `-read-only` and cold, so an AVD's disk images
  and snapshots stay as they are; only `avd wipe` and `avd uninstall` change one, for an AVD the SERVER's user
  lists for it or one a CLIENT made.
- **A key is accepted only by a person at the SERVER**: `server/install.sh` adds one only after a
  `y` typed at the SERVER's terminal, never from a pipe, a flag or the environment.
- **The CLIENT checks the SERVER's host key**: it connects only to a host showing the pinned key.
- **What goes up stays the CLIENT's to decide.** `push` holds back files named as release signing
  material or secrets (keystores but `debug.keystore`, keys, `keystore.properties`, `signing.properties`,
  `secrets.properties`, `.env` files) unless `LSK_PUSH_SIGNING=1`, and in a git work tree what git ignores
  but what `.lskinclude` names (never signing material) unless `LSK_PUSH_IGNORED=1`. As a safety net,
  `release` also refuses a word that looks like it carries signing material or a password to the SERVER
  (which logs every word).
- **No link comes back from the SERVER.** Every pull of a job's results (any path through `_out`: `pull`,
  `build`, `itest`, `run`, `release`, `wait`, `results sync`) is made with rsync's `--no-links`, so a symbolic
  link the SERVER put there never arrives on the CLIENT, where it could point at one of the CLIENT's files (a
  key in `~/.ssh`).
- **Release signing happens only on the CLIENT, with the CLIENT's own key.** The SERVER builds a release
  unsigned: the upload key, its properties and its passwords never go there (`push` holds them back, above).
  `release` signs what came back on the CLIENT (`client/lsk-sign.py`) and checks the signer: each package it
  signs, and one the build already signed, must carry the upload key alone, or `release` fails. It looks for
  the upload key and its properties in the CLIENT's project folder only, never in the results it pulled; `sign`
  uses what `ks=` or `props=` names, else walks from the file (or `project=`) up to its project's root, never
  into a `.lsk` folder or a folder named as a job id (where `build`, `itest`, `run` and `release` pull results
  to). Both write the signed file never through a link nor over a file. The passwords reach only `keytool`,
  `jarsigner` and `apksigner`, in their environment.
- **No secret is written where others can read it**: the server's token and the CLIENT keys stay
  mode 600 in `~/lsk` and `~/.ssh`.

## By design, not vulnerabilities

- A session label (`owner=<label>`, `LSK_OWNER`) is what the CLIENT says it is, not checked: it keeps the honest
  sessions of one CLIENT from stopping each other's AVDs, box and jobs by mistake, and `any-owner` goes past it.
  It is no permission: the CLIENT's key is. Another CLIENT never sees a label.
- A CLIENT whose key was accepted may run every listed job. Building a project means running that
  project's code (Gradle scripts and plugins) inside the CLIENT's sandbox, with network access so
  Gradle can download dependencies. Accept only keys of machines and people you trust.
- The reach barrier does not chase hard links: a hard link to a file in `~/.ssh`, `~/.gnupg`, `~/.config`
  or Lanstoke's home, made elsewhere, shows that file wherever it lies. Only the SERVER's own user can make one.
- In a `-read-only` boot the AVD's folder is still writable in its view (the emulator writes its launch and
  lock files there at every boot); only its `config.ini` is bound read-only. An overlay that would keep the
  whole folder as it was is not built.
- An AVD's own adb server signs with this host's adb key (`~/.android/adbkey`), which its view binds
  read-only, so the view holds the key the SERVER user's own adb uses. A key of Lanstoke's own is not built.
- `sign` knows pulled results only by where Lanstoke puts them (a `.lsk` folder, a folder named as a job id).
  Results pulled by hand into a folder of another name (`lsk-client.sh pull _out/<id> ./out`) are not known
  as such: sign a file there with `ks=` or `props=`.
- `LSK_NETWORK=shared` and `LSK_SANDBOX=0` are the SERVER user's trade-off. With `shared`, boxes and AVDs
  share this host's network: a box reaches this host's own services, its adb server among them, whose
  `forward` and `reverse` reach the SERVER user's session, and AVDs run outside any view. With
  `LSK_SANDBOX=0`, builds run as the SERVER's user with all it reaches. `status` says which holds.
- The SERVER trusts its LAN. Lanstoke does not protect against someone who already controls the SERVER's
  account, its sshd or its network.
- The optional HTTP transport (`LSK_BIND=0.0.0.0`) sends its token over plain HTTP on the LAN. It is
  off by default; SSH is the default.
- The SERVER's own user comes first: jobs wait or are refused while the SERVER uses an emulator or
  Gradle itself.
