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
- **Device actions run inside the emulator**, which starts read-only, so the AVD files never change.
- **A key is accepted only by a person at the SERVER**: `server/install.sh` adds one only after a
  `y` typed at the SERVER's terminal, never from a pipe, a flag or the environment.
- **The CLIENT checks the SERVER's host key**: it connects only to a host showing the pinned key.
- **No secret is written where others can read it**: the server's token and the CLIENT keys stay
  mode 600 in `~/lsk` and `~/.ssh`.

## By design, not vulnerabilities

- A CLIENT whose key was accepted may run every listed job. Building a project means running that
  project's code (Gradle scripts and plugins) inside the CLIENT's sandbox, with network access so
  Gradle can download dependencies. Accept only keys of machines and people you trust.
- The SERVER trusts its LAN. Lanstoke does not protect against someone who already controls the SERVER's
  account, its sshd or its network.
- The optional HTTP transport (`LSK_BIND=0.0.0.0`) sends its token over plain HTTP on the LAN. It is
  off by default; SSH is the default.
- The SERVER's own user comes first: jobs wait or are refused while the SERVER uses an emulator or
  Gradle itself.
