#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Tests .claude/hooks/public_guard.py in a throwaway workspace: a git repository holding a copy of the
# guard, a project folder beside it, a fake home (an SSH alias, an AVD) and a local extra word. The
# machine's own host name and account are read at run time, never written here. Nothing outside the
# temp folder is touched. Exit 0 when every check passed.
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/pg-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
W="$T/work"; R="$W/myrepo"; H="$T/home"
mkdir -p "$R/.claude/hooks" "$W/OtherSecretApp" "$W/install" "$H/.ssh" "$H/.android/avd" "$T/elsewhere"
cp "$REPO/.claude/hooks/public_guard.py" "$R/.claude/hooks/"
printf 'Host buildbox-lsk\n  HostName 192.0.2.7\n' > "$H/.ssh/config"
: > "$H/.android/avd/secret_phone34.ini"
printf '.claude/public-guard.local\nlocal.conf\n' > "$R/.gitignore"
printf 'PersonName\n' > "$R/.claude/public-guard.local"
printf 'hello\nan old line naming OtherSecretApp stays\n' > "$R/README.md"
printf 'build with --max-workers 2, then run install.sh\nLSK_MAX=1 install\nmax install\n' > "$R/BUILD.md"
git -C "$R" init -q && git -C "$R" config user.email t@example.com && git -C "$R" config user.name t
git -C "$R" add -A && git -C "$R" -c core.hooksPath=/dev/null commit -qm init
git init -q --bare "$T/origin.git" && git -C "$R" remote add origin "$T/origin.git" \
  && git -C "$R" -c core.hooksPath=/dev/null push -q origin HEAD 2>/dev/null   # the old line is published already

HOME="$H" USER=max R="$R" T="$T" python3 -I -B - <<'PY'
import json, os, pwd, socket, subprocess, sys
R, T = os.environ["R"], os.environ["T"]
GUARD = [sys.executable, "-I", "-B", f"{R}/.claude/hooks/public_guard.py"]
fails = 0

def hook(tool, cwd=R, **inp):
    call = {"tool_name": tool, "tool_input": inp, "cwd": cwd}
    return subprocess.run(GUARD + ["hook"], input=json.dumps(call), capture_output=True, text=True)

def check(name, r, want, text=None):
    global fails
    if r.returncode == want and (text is None or text in r.stderr + r.stdout):
        print(f"PASS {name}")
    else:
        fails += 1
        print(f"FAIL {name} (exit {r.returncode}, want {want}): {(r.stderr + r.stdout).strip()[:300]}")

def git(*a):
    return subprocess.run(["git", "-C", R, "-c", "core.hooksPath=/dev/null", *a], capture_output=True, text=True)

host = socket.gethostname().split(".")[0]
home = pwd.getpwuid(os.getuid()).pw_dir
# file tools: only what is added, only in files that can be committed
check("Write: another project's name, beside this one", hook("Write", file_path=f"{R}/notes.md", content="built OtherSecretApp\n"), 2,
      "'OtherSecretApp'  (a project folder beside this one")
check("Write: a gitignored file may hold it", hook("Write", file_path=f"{R}/local.conf", content="X=OtherSecretApp\n"), 0)
check("Write: outside the repository it is not guarded", hook("Write", file_path=f"{T}/elsewhere/n.md", content="OtherSecretApp\n"), 0)
check("Write: a line already in the file does not block", hook("Write", file_path=f"{R}/README.md",
      content="hello\nan old line naming OtherSecretApp stays\nnew neutral line\n"), 0)
check("Edit: an AVD of this machine", hook("Edit", file_path=f"{R}/README.md", old_string="hello", new_string="hello secret_phone34"), 2,
      "an AVD on this machine")
check("Edit: an SSH host alias, also by its parts", hook("Edit", file_path=f"{R}/README.md", old_string="hello", new_string="on buildbox"), 2,
      "~/.ssh/config")
check("Edit: a word from public-guard.local", hook("Edit", file_path=f"{R}/README.md", old_string="hello", new_string="by personname"), 2,
      ".claude/public-guard.local")
if len(host) >= 3:
    check("Edit: this machine's host name", hook("Edit", file_path=f"{R}/README.md", old_string="hello", new_string=f"see {host} now"), 2,
          "this machine's host name")
check("Edit: a real account's home path", hook("Edit", file_path=f"{R}/README.md", old_string="hello", new_string=f"in {home}/x"), 2)
check("Edit: a made-up home path is fine", hook("Edit", file_path=f"{R}/README.md", old_string="hello", new_string="in /home/someuser9/x"), 0)
check("Edit: example and noreply addresses are fine", hook("Edit", file_path=f"{R}/README.md", old_string="hello",
      new_string="mail a@example.com or 1+x@users.noreply.github.com, clone git@github.com:x/y"), 0)
check("Edit: an SSH key fingerprint", hook("Edit", file_path=f"{R}/README.md", old_string="hello",
      new_string="SHA256:" + "A" * 43), 2, "an SSH key fingerprint")
check("Edit: the file's own path", hook("Edit", file_path=f"{R}/OtherSecretApp-notes.md", old_string="", new_string="x"), 2, "(its path)")
open(f"{R}/.claude/public-guard.allow", "w").write("OtherSecretApp\n")
check("Edit: a word in public-guard.allow passes", hook("Edit", file_path=f"{R}/README.md", old_string="hello", new_string="OtherSecretApp"), 0)
os.remove(f"{R}/.claude/public-guard.allow")
# another machine: an account (USER=max) and a folder (install) named like words the code already uses
check("Edit: the account name, already a word of the published code", hook("Edit", file_path=f"{R}/README.md",
      old_string="hello", new_string="LSK_X_MAX=3 and --max-workers 3"), 0)
check("Edit: a folder name the published code already uses", hook("Edit", file_path=f"{R}/README.md",
      old_string="hello", new_string="then run install.sh again"), 0)
check("Edit: the account name alone is still checked where it is new", hook("Edit", file_path=f"{R}/notes.md",
      old_string="", new_string="ask OtherSecretApp"), 2)
r = subprocess.run(GUARD + ["check"], cwd=R, capture_output=True, text=True)
check("check: still reports the account name in tracked files", r, 1, "'max'")
open(f"{R}/.claude/public-guard.local", "a").write("!max\n!install\n")
r = subprocess.run(GUARD + ["check"], cwd=R, capture_output=True, text=True)
check("check: !max and !install in public-guard.local silence them", subprocess.CompletedProcess(r.args,
      0 if "'max'" not in r.stderr and "'install'" not in r.stderr else 1, r.stdout, r.stderr), 0)
# git through Claude's Bash tool
open(f"{R}/staged.md", "w").write("about OtherSecretApp\n"); git("add", "staged.md")
check("Bash: git commit with a private word staged", hook("Bash", command='git commit -m "neutral"'), 2, "the changes to commit")
git("rm", "-q", "--cached", "staged.md"); os.remove(f"{R}/staged.md")
open(f"{R}/new.md", "w").write("about OtherSecretApp\n")
check("Bash: git add && git commit of a new file", hook("Bash", command="git add new.md && git commit -m neutral"), 2, "the changes to commit")
os.remove(f"{R}/new.md")
check("Bash: git commit -F - with a heredoc message", hook("Bash", command="git commit -F - <<'EOF'\nfix for buildbox\nEOF\n"), 2,
      "the commit message")
check("Bash: git commit, a private word in the message", hook("Bash", command="git commit -m 'works on buildbox'"), 2, "the commit message")
check("Bash: git commit, a private path only in cd", hook("Bash", command=f"cd {home} && cd {R} && git commit -m neutral"), 0)
check("Bash: git commit in another repository", hook("Bash", cwd=f"{T}/elsewhere", command="git commit -m buildbox"), 0)
check("Bash: not a publishing command", hook("Bash", command="ls OtherSecretApp"), 0)
open(f"{R}/new.md", "w").write("about OtherSecretApp\n")
check("Bash: git add of a file named commit-msg is not a commit", hook("Bash", command="git add .githooks/commit-msg new.md"), 0)
check("Bash: git -C dir commit is a commit", hook("Bash", command=f"git -C {R} commit -m neutral"), 2, "the changes to commit")
os.remove(f"{R}/new.md")
check("Bash: git push, nothing private unpushed", hook("Bash", command="git push"), 0)
open(f"{R}/leak.md", "w").write("PersonName\n"); git("add", "leak.md"); git("commit", "-qm", "leak")
check("Bash: git push of a commit holding a private word", hook("Bash", command="git push origin HEAD"), 2, "the commits to push")
check("Edit: a word committed here but not pushed still blocks", hook("Edit", file_path=f"{R}/README.md",
      old_string="hello", new_string="PersonName again"), 2, ".claude/public-guard.local")
check("Bash: gh pr create with a private word", hook("Bash", command='gh pr create --title "fix" --body "seen on buildbox"'), 2)
# git hooks and the full check, for work without Claude
check("check: a tracked file holds a private word", subprocess.run(GUARD + ["check"], cwd=R, capture_output=True, text=True), 1, "leak.md")
git("rm", "-q", "leak.md"); git("commit", "-qm", "unleak")
open(f"{R}/s.md", "w").write("OtherSecretApp\n"); git("add", "s.md")
check("pre-commit: staged private word", subprocess.run(GUARD + ["pre-commit"], cwd=R, capture_output=True, text=True), 1)
git("rm", "-q", "--cached", "s.md"); os.remove(f"{R}/s.md")
open(f"{T}/msg", "w").write("fix for buildbox\n")
check("commit-msg: a private word in the message", subprocess.run(GUARD + ["commit-msg", f"{T}/msg"], cwd=R, capture_output=True, text=True), 1)
r = subprocess.run(GUARD + ["check"], cwd=R, capture_output=True, text=True)
check("check: the history still has the leak, the files do not", r, 1, "the commits not pushed yet")
print(f"### {fails} failed")
sys.exit(1 if fails else 0)
PY
