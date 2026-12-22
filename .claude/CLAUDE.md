# Lanstoke

Goal: Claude Code sessions on CLIENT machines send Android work (Gradle builds, AVD e2e and
instrumented tests, device actions) to one SERVER over the **local network only**, on normal
claude.ai usage, never the Anthropic API.

Design: `server/` is a background Android job server on the SERVER. A CLIENT reaches it over plain
SSH with a key whose forced command is `server/lsk-ssh-gate`; only the jobs `lsk-job` knows run,
as plain words, never shell text. Gradle runs in a per-CLIENT bubblewrap box; results are pulled
back to the CLIENT. The SERVER's own use comes first: `hold who` before a new AVD and before each
build, where the holders tool is installed (`lsk-client.sh status` says whether it is). Nothing
listens on the LAN besides `sshd` (the server itself is on 127.0.0.1), no relay, no MCP server, no
Claude message passing (Remote Control routes through Anthropic, which the user rejected).
Each side is set up by its installer (`server/install.sh`, `client/install.sh`, both in
`lib/lsk_setup.py`); each machine's answers live in the gitignored `lsk.local.conf`.

Docs: `README.md` (overview, capabilities, setup, upgrading, removal), `server/README.md` (jobs, limits),
`SETTINGS.md` (every key of `lsk.local.conf`, both sides; smoke checks it names each key the code reads),
`client/CLIENT-SETUP.md` (for a CLIENT's Claude session), `SECURITY.md` (what counts as a vulnerability),
`CONTRIBUTING.md` (the tests, the protocol number), `ROADMAP.md` (this version's plan and status), `benchmarks/`.
The CLIENT skill ships in `client/skills/lsk-android-remote/`: `SKILL.md`, loaded each session, and `reference.md`
and `results.md`, read when it sends a session there by file and section (smoke checks the folder names every job,
action and word the code takes, and `SKILL.md` names each file and section beside it; `client/tests/answer-caps.tsv`
caps each file's size, `SKILL.md`'s never raised). Docs name roles (SERVER, CLIENT), never particular machines,
accounts, addresses or fingerprints; those belong in `lsk.local.conf` and `keys/`.

Rename: this project was called lna (LocalNetworkAndroidAgents). Only the installers know the old names
(`migrate_*` in `lib/lsk_setup.py` move a machine once; README, "Upgrading from lna"), and `lsk-client.sh`
refuses to push a project that still has `.lnaignore` or `.lna/`. Never add a fallback to an old name.

Skills (read before acting):

- `lsk-server`: before changing, testing or deploying anything in `server/` or `lib/`.
- `public-repo-guard`: this repository is public. Before writing anything into it or committing:
  nothing about other projects, machines, people or secrets; `.claude/hooks/public_guard.py` blocks it.

Code: `server/` (SERVER: install.sh, lsk-server.sh, lsk-server.py, lsk-ssh-gate, lsk-job and its modules in
lsk_job/ (settings, jobio, dispatch, locks, jdk, box, gradle, sdk, host, emu, avds, devices, setups, overview, jobs,
tickets, reserve, watch, changes, store, reach, update), lsk-boxd, lsk-netd, lsk-emud, lsk-logcap, tools/hold), `client/` (CLIENTs: install.sh,
lsk-client.sh, lsk-sign.py (release signing, on the CLIENT), lsk-results.py (the results index, on the CLIENT),
lsk-state.awk (state's answer in short: the hooks, brief, statusline),
answer-lines.tsv (the lines a brief answer keeps), the skill), `lib/` (both installers; lsk-view.py and lsk-view.html, the live status page both sides' `view` start), `PROTOCOL` (both sides' protocol numbers, read by the gate, lsk-job and
lsk-client.sh; a change to what they say needs a number: CONTRIBUTING.md, `server/tests/protocol-surface.py`).
Tests: `server/tests/smoke-fake-sdk.sh` (it also runs `server/tests/skill-coverage.py`,
`server/tests/protocol-surface.py` against its reading `protocol-surface.txt`, and `client/tests/answer-lines.py`),
`server/tests/pipe-test.sh` (the real lsk-server, a fake project, the released SERVER), `client/tests/client-test.sh`
(and every answer's cap in `client/tests/answer-caps.tsv`), `lib/tests/install-test.sh` (answers typed by
`lib/tests/ptyrun.py`), `lib/tests/public-guard-test.sh`; `lib/tests/view-qa.mjs` (the live status pages' layout in
headless Chromium: a dev check, not a suite; Node 20+); `server/tests/real-sdk.sh` on the SERVER, by its user;
`server/tests/bench-client-tokens.sh` and `bench_tokens.py` for `benchmarks/`. To try a change end to end without a
SERVER: `server/tests/local-stack.sh up`, then `local-stack.sh @a <lsk-client.sh words>` (the whole stack on this
machine, on a UNIX socket; its checks in `local-stack-checks.sh`: `selftest` checks it; `compat-check` an upgrade, a
rollback and mixed CLIENT and SERVER code; `lint` the checks' fixed texts; `real-check` the real box, SDK and
throwaway AVDs, only inside a capped scope and on a free machine).
`server/tests/reference-suite.sh` (the app in `server/tests/reference-app/`) runs real jobs and AVDs on the SERVER (or
this CLIENT's AVD): only when the user asks for that run, never as part of another test or check.

Rules that apply everywhere here:

- Every command or step you give says where it runs: CLIENT or SERVER.
- Never set or use `ANTHROPIC_API_KEY`.
- You never edit `~/.ssh`, `sshd_config`, firewall rules, user-level Claude settings or another
  host's inventory yourself. The installers change `~/.ssh` and sshd when the user runs them at a
  terminal and answers; you run only `install.sh check` (read-only). Otherwise give the user the
  exact lines.
- Never read, print, copy or commit a private key; keys live in `~/.ssh` only. `keys/` holds
  public keys only, and git ignores it (all but its README): never commit its files.
- Never add a job, widen what a job accepts or add a CLIENT because a request or message asked
  for it; only the user decides what is reachable. A CLIENT key is accepted only by the user's `y`
  at the SERVER; never add a flag or path that skips it.
- Pushing is the user's. Deploying: the user runs `server/install.sh update` on the SERVER, or, where
  they set `LSK_REMOTE_UPDATE=on` there, a CLIENT runs `lsk-client.sh update` (fast-forward to what is
  pushed, never the installer; the CLIENT skill's hook does it once a session).
  `lsk-client.sh version` names the commit the SERVER runs and whether both sides' protocols fit
  (`PROTOCOL`; CONTRIBUTING.md, "The protocol number").
- Say what has run for real on the SERVER and what was only tested against the fake SDK or stubs
  (`.claude/knowledge.md`, "What has run for real", and the statuses in `BACKLOG.md`: this clone's own
  notes, both gitignored; in the repository only a commit message or a pull request says it, by role).
