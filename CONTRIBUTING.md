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
  (`client/skills/lsk-android-remote/SKILL.md`); the smoke test fails while the skill lacks one
  (`server/tests/skill-coverage.py`).
- Never commit a private key, a token, `lsk.local.conf` or anything in `keys/` but its README: those
  files name the machines of whoever runs the installer.

## Tests

Run all three; none needs a network, an Android SDK or root:

```
bash server/tests/smoke-fake-sdk.sh    # lsk-job against a fake adb and emulator
bash client/tests/client-test.sh       # lsk-client.sh against a fake ssh
bash lib/tests/install-test.sh         # the installers, in a fake home with stub sudo and ssh
```

Add a check for every new capability, including the case it must refuse. Say in the pull request
what ran for real (a real SERVER, a real emulator) and what only against these fakes.

## License

By contributing you agree that your contribution is licensed under the Apache License 2.0, as the
project is ([LICENSE](LICENSE), section 5). Add your name to [AUTHORS](AUTHORS) in your first pull
request.
