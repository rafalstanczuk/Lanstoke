# Contributing

Thanks for helping. Issues and pull requests are welcome; for a larger change, open an issue first
so the design can be agreed before the work.

## Principles a change must keep

- **LAN only.** Nothing listens on the network besides `sshd`; the job server stays on 127.0.0.1.
  No relays or cloud services.
- **Jobs are words, never shell text.** Every word passes the fixed character set in
  `lsk-ssh-gate` and `lsk-server.py`, then the job's own rule in `lsk-job`. No `shell=True`, no
  host paths from a CLIENT. A change that widens what a job accepts needs its reason in the pull
  request (see [SECURITY.md](SECURITY.md)).
- **A CLIENT key is accepted only by a person at the SERVER** (a `y` typed at its terminal). No
  flag, file or variable may skip that.
- **What runs for a CLIENT sees only what it needs** (the reach barrier, [SECURITY.md](SECURITY.md)). A
  change that widens an AVD's or a box's view, the adb requests a box may send, or what a start's audit lets
  through needs its reason in the pull request, like a wider job word; never to get a refused start through.
- **The CLIENT decides what goes up and how a release is signed.** Signing material stays on the CLIENT
  unless asked; what a SERVER sends back is data: no links in pulled results, no key or setting taken from
  them.
- **The SERVER's own use comes first** (the holders check before an emulator or a build).
- **Docs name roles, not machines.** Write SERVER and CLIENT, and say on which one every command
  runs. No host names, accounts, addresses or fingerprints in docs or code.

## Code

- Python 3, standard library only, run with `python3 -I`. Bash scripts start with
  `set -euo pipefail`; the tests use `set -u`, so one failed check doesn't stop the rest.
- A new source file starts with the two lines every file has:
  `SPDX-License-Identifier: Apache-2.0` and the copyright line.
- Where a new capability goes on the SERVER: `.claude/skills/lsk-server/SKILL.md`. A job a CLIENT
  can run is listed in `server/README.md`, in `lsk-job`'s help and in the CLIENT skill
  (`client/skills/lsk-android-remote/`: `SKILL.md`, which a session loads each time, or, for what a session needs
  only in a given case, `reference.md` or `results.md` beside it, which `SKILL.md` names by file and section); the
  smoke test fails while the skill lacks one, or `SKILL.md` does not name a file or section beside it
  (`server/tests/skill-coverage.py`).
- Never commit a private key, a token, `lsk.local.conf` or anything in `keys/` but its README: those
  files name the machines of whoever runs the installer.

## The protocol number

A CLIENT and its SERVER are updated apart, so each side has a protocol number in `PROTOCOL` and
the lowest number of the other side's it still works with. The SERVER announces its number, that
lowest number and its features at the end of `ping`'s answer and of `help`'s last line; a CLIENT
tells its number with a leading word `v=<n>`, only to a SERVER that lists `v`. No number at all is
protocol 1 (Lanstoke from before `PROTOCOL`); only a declared number below the other side's lowest
is refused. `ping`, `help` and `update` are never refused, so a pair can always be repaired.

`server/tests/protocol-surface.py` (run by the smoke test) reads each side's protocol from the
code: the jobs and every word a CLIENT can send, the rules those words pass, the lines a CLIENT
reads (RESULT, ACK, REFUSE, END, ...) and the verdict words, the lines that carry the announcement,
the jobs never refused for a number, the words lsk-client.sh adds, and each exit code where it is
given; `--selftest` checks that it catches such changes. `PROTOCOL`
keeps its hash beside each side's number, `server/tests/protocol-surface.txt` the reading itself.
A change to it under the same number fails, with what changed. Then:

- **A new word, job, action or line the other side may ignore** (a feature): that side's number
  goes up, the other side's lowest stays. A SERVER feature also gets a name in `SERVER_FEATURES`,
  and lsk-client.sh's `needed()` says which words need it, so a CLIENT refuses them before
  sending to a SERVER that does not list it (the test holds the two lists together).
- **A change the other side cannot take** (a word or line that changes meaning or goes away, a
  verdict line in a new shape, an exit code with a new meaning): that side's number goes up, and
  the other side's lowest goes up to it, in the same commit.
- Then record it: `python3 -I server/tests/protocol-surface.py . --write`.
- **A change only to how the test reads the code** (the protocol itself stays): no number moves.
  Put the hash the failure names into `PROTOCOL` by hand, run `--write` to refresh the reading,
  and say why in the commit message.

A number is frozen once it reaches main: from then on, the rules above hold. Until then it is
still being made, and it takes in every change made under it: put the new hash into `PROTOCOL`
by hand, run `--write`, and say in the commit message what changed. Its number does not move.

**Update the SERVER first.** A CLIENT sends a word that needs a feature only to a SERVER that
announces that feature, and treats a SERVER that announces nothing as the released baseline. So a
SERVER built from a commit that serves new words but does not announce them yet (between two
commits of one change, or a SERVER checked out by hand) gets those words refused by the CLIENT
before they are sent. That is right for the released SERVER; when you try such a change, update
the SERVER to the commit that announces it before the CLIENT that sends it.

## Tests

Run all of them before a pull request. None needs a network, an Android SDK or root; a check that needs a
tool this machine lacks (`rsync`, a JDK's `jarsigner`, the SDK's `apksigner`) is skipped, and says so:

```
bash server/tests/smoke-fake-sdk.sh    # lsk-job against a fake adb and emulator; then the three checks below
bash server/tests/pipe-test.sh         # the real lsk-server and gate, a fake project, the released SERVER
bash client/tests/client-test.sh       # lsk-client.sh against a fake ssh; every answer within its cap
bash lib/tests/install-test.sh         # the installers, in a fake home with stub sudo and ssh
bash lib/tests/public-guard-test.sh    # the public guard
python3 -I .claude/hooks/public_guard.py check    # nothing private in a tracked file or an unpushed commit
```

Three checks read the code itself (parsed, never run). The smoke test runs them; each runs alone too, from
the clone's root:

```
python3 -I server/tests/skill-coverage.py "$PWD"     # the CLIENT skill names every job, word, action and command the code takes
python3 -I server/tests/protocol-surface.py "$PWD"   # each side's protocol is the one PROTOCOL records under its number
python3 -I client/tests/answer-lines.py "$PWD"       # client/answer-lines.tsv keeps or leaves out every line the SERVER can send
```

- **A job, word, action, shell command or `lsk-client.sh` command** a CLIENT can use goes into the CLIENT
  skill in the same commit (`skill-coverage.py`). Where it changes what a CLIENT and the SERVER say to each
  other, a protocol number moves too (above): `protocol-surface.py` fails until it does, and its `--selftest`
  shows that it catches such changes.
- **A line lsk-job, lsk-server or the gate can send** goes into `client/answer-lines.tsv`, kept by a brief
  answer or left out, in the same commit (`answer-lines.py`).
- **The live status pages' layout.** `lib/tests/view-qa.mjs` is a dev check, not part of the suites: it needs
  Node 20 or later and Chromium (without Chromium it says `NOT RUN`). Start a page with some work on it
  (`server/lsk-server.sh view` or `lsk-client.sh view` prints its URL), then
  `node --experimental-websocket lib/tests/view-qa.mjs <page-url> <seconds> <out-dir> <name>`: in headless
  Chromium at 1280x800, light and dark, after each update no list holds a key twice, the slot tiles are there and
  nothing leaves its panel; it saves a screenshot in each scheme and exits 1 on a FAIL. Run it after a change to
  `lib/lsk-view.html` or to what `lib/lsk-view.py` sends.
- **Answer caps.** `client/tests/answer-caps.tsv` holds the most lines and bytes of each answer a CLIENT's
  Claude session reads, and of the CLIENT skill (`SKILL.md` whole and its section on waiting; each file beside
  it whole, `skill-<name>`); `client-test.sh` fails a row over its cap, a row it has no check for, and a file of
  the skill's folder without its row. A cap is raised only by a reviewed change of that file, with the reason in
  its commit message; a `SKILL.md` that must say more takes as many bytes out elsewhere, or moves what a session
  needs only in a given case to a file beside it.

The local stack runs the whole path on one machine, in a folder of its own: two CLIENTs' real
`lsk-client.sh`, an `ssh` stand-in that runs the real gate as sshd's forced command would, `lsk-server`
on a UNIX socket and `lsk-job`. Nothing leaves the machine; `~/.ssh`, `~/lsk` and a real SERVER are
never used. Its commands and settings are in the header of `server/tests/local-stack.sh`.

```
bash server/tests/local-stack.sh selftest        # the stack's own checks, on stub SDK tools (two CLIENTs in the real box)
bash server/tests/local-stack.sh compat-check    # a SERVER upgraded and rolled back over its records; CLIENT and SERVER
                                                 # on different code (default: from main to this tree)
bash server/tests/local-stack.sh real-check --dry-run   # what the real mode would check, and whether it may start
```

`real-check` is the real mode: the real box on a network of its own (lsk-netd its only way out),
this machine's Android SDK read-only, and throwaway AVDs that Lanstoke's own `avd create` makes in
the env's folder from system images already installed (never the machine's own AVDs). It builds and
tests the reference app (`server/tests/reference-app`). It runs only inside a capped scope (a systemd
scope named `claude-capped-<kind>-…`, as a resource wrapper makes; kind `emu` for the AVD groups), and
does not start while another session holds an AVD, a device or a build. An AVD boot or a build of the
reference app runs only while `real-check` runs (it checks first and takes the hold): after a bare
`up --real`, the stand-in refuses them. Each check prints PASS, FAIL or NOT RUN and what it proves; a
check of a feature the code under test lacks is NOT RUN, and `local-stack.sh lint` fails when the
features it finds in this tree are not the ones `FEATURES_HERE` names. What only a real SERVER shows:
sshd's forced command, the SERVER's hardware, load and memory, its installer, its home's filesystem,
and its own use coming first.

`server/tests/reference-suite.sh` runs the reference app's instrumented tests from a CLIENT, on the real
SERVER (one AVD idle, one beside a build, two at once) or on the CLIENT's own AVD, to compare. It reaches the
real SERVER and drives AVDs, so only a person starts it, never another test (`--dry-run` shows what it would
send). `server/tests/real-sdk.sh` drives lsk-job against the real SDK on the SERVER, by its user (README,
"Tests").

Add a check for every new capability, including the case it must refuse. Say in the pull request
what ran for real (a real SERVER, a real emulator), what in the local stack's real mode, and what
only against fakes.

## License

By contributing you agree that your contribution is licensed under the Apache License 2.0, as the
project is ([LICENSE](LICENSE), section 5). Add your name to [AUTHORS](AUTHORS) in your first pull
request.
