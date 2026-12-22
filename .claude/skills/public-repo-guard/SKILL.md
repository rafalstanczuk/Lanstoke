---
name: public-repo-guard
description: This repository is public. Use before writing anything into it (docs, tests, code comments, commit messages, PR text) and before git commit or push; when you are about to "remember", "note down" or "record" a finding, a test result or a lesson; when work for another project, another machine or a real device brought you here; when a "BLOCKED by public-guard" message appears.
---

# This repository is public

Anything written into this repository may be read by anyone, now and later: git keeps every commit,
and a pushed commit stays reachable even after it is replaced. So nothing private from the machine
you work on may get into it.

## Never into the repository

- **Other projects:** their names, folders, package or application ids, AVD names, versions,
  findings, code, logs, errors, file names. A lesson learned in another project comes here only as
  the general rule, with no trace of where it came from.
- **This machine and the others it talks to:** host names, account names, home paths, LAN
  addresses, SSH aliases, key fingerprints, MAC addresses, serial numbers, disk labels.
- **People:** names, e-mail addresses, user names, beyond what git already records as the author.
- **Secrets of any kind:** private keys, tokens, passwords, keystores, `.env` values.

## Where it goes instead

- **Your own notes about this user, their machines and their other projects:** your memory for this
  project (outside the repository), never a file in the repository.
- **This machine's settings, names and keys:** the repository's gitignored files (each one is listed
  in `.gitignore`). Check with `git check-ignore -v <file>` before you write a private value into one.
- **What ran on this user's machines, dated (deploys, runs, their state):** `.claude/knowledge.md`
  and `BACKLOG.md`, both gitignored. In the repository only a commit message or a pull request says it,
  by role.
- **Scratch work, logs and test projects:** a temp folder outside the repository.
- **In the repository:** roles and made-up stand-ins. Write "the SERVER", "a CLIENT", "a test
  project", "an AVD", `<user>`, `<host>`, `~/` instead of the real home path, `192.0.2.x` (an address
  range reserved for documentation), `example.com`.

## The harness

`.claude/hooks/public_guard.py` runs before each Write, Edit, MultiEdit and NotebookEdit into a file
of this repository that git would commit, and before each `git commit`, `git push`, `git tag` and
`gh pr|release|issue` here (the project's `.claude/settings.json`). It reads the machine it runs on
each time, so no list of private words is kept in the repository and it works on every computer and
for every person who clones it:

- the project folders beside this clone and in the usual project folders (in a git worktree under
  `.claude/worktrees/`, the other worktrees' folders: a commit message or merge names no worktree folder,
  nor a branch named like one)
- this machine's host name, account, the home paths of its accounts, its LAN addresses, git e-mail
- `~/.ssh`: Host aliases, known hosts, the user@host of public keys (also those in gitignored folders here)
- the local AVD names
- patterns: e-mail addresses (not `example.*` or noreply), SSH key fingerprints, private key blocks
- extra words of this machine: `.claude/public-guard.local` (gitignored), one per line; a line
  `!word` there marks a word as not private on this machine

Only what is being added is checked; a line already in the file does not block an edit. A name the
published repository (its remote branches) already uses 3 times or more does not block either: on
another machine an account or a folder may be named like a word of the code. `check` still lists it.

`python3 -I .claude/hooks/public_guard.py check` checks every tracked file and the commits not yet
pushed. For people working without Claude: `git config core.hooksPath .githooks` runs the same
check on each `git commit`. Test: `bash lib/tests/public-guard-test.sh`.

## When it blocks

1. Rewrite the text with roles or stand-ins, or move the private part to a gitignored file or a
   temp folder. Then retry.
2. Never get around it: no splitting, encoding, misspelling or renaming the word, no writing the file
   by another route (a shell redirect, a copy), no `--no-verify`, no turning the hook off.
3. If the word is not private after all (an ordinary word that happens to be a folder name), tell
   the user. Only the user decides: `!word` in `.claude/public-guard.local` (gitignored) for this
   machine, or `.claude/public-guard.allow` for everyone. The allow file is committed and therefore
   public itself: never put a private word there.
4. A private word already committed but not pushed: amend or rewrite the commit before any push.
   Already pushed: tell the user at once, with the commit. Removing it needs a history rewrite and a
   force push, which is the user's decision.

The guard is a net, not the rule: it catches only what this machine can recognize. A name it does
not know is still private. Read what you write as a stranger would.
