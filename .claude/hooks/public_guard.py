#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""public-guard: this repository is public. Nothing private from the machine it is worked on may get
into it: other projects' names, this machine's host name, account, home path and addresses, the hosts
and keys SSH knows, AVD names, e-mail addresses, key fingerprints, private keys.

Nothing to set up and no list in the repository: the guard reads the machine it runs on each time.
  - the projects beside this one (the folders next to the clone) and in the usual project folders
  - this machine's host name, account, home path, IPv4 addresses and git e-mail
  - ~/.ssh: Host aliases, unhashed known_hosts entries, the user@host of the public keys; also the
    user@host of public keys kept in this clone's gitignored folders; host names also by their parts
  - the local AVD names (~/.android/avd, ANDROID_AVD_HOME)
  - the home paths of this machine's real accounts (/home/<name> of a made-up <name> is fine)
  - patterns: an e-mail address (not noreply, not example.*), an SSH key fingerprint, a private key block
  - optional extras: .claude/public-guard.local (gitignored), one word per line, # comments; a line
    !word there says that word is not private on this machine (an account named like a common word)
.claude/public-guard.allow (committed) lists words that are not private for anyone; never a private one.
Only what is being added is checked: text already in a file does not block an edit, and a name the
published repository (its remote branches) already uses 3 times or more blocks nothing new (an account
named max, a folder named gradle); `check` still reports it.

  public_guard.py hook          Claude Code PreToolUse hook (the tool call as JSON on stdin): exit 2 blocks
  public_guard.py pre-commit    git pre-commit hook: the staged additions
  public_guard.py commit-msg F  git commit-msg hook: the message in file F
  public_guard.py check         every tracked file and every commit message not yet pushed
Git hooks for people working without Claude: git config core.hooksPath .githooks
"""
import json
import os
import re
import shlex
import socket
import subprocess
import sys
from pathlib import Path
try:
    import pwd                                            # not on Windows
except ImportError:
    pwd = None

ROOT = Path(__file__).resolve().parents[2]
HOME = Path.home()
LOCAL = ROOT / ".claude" / "public-guard.local"
ALLOW = ROOT / ".claude" / "public-guard.allow"
PROJECT_DIRS = ("Projects", "projects", "src", "code", "git", "repos", "workspace", "dev",
                "AndroidStudioProjects", "IdeaProjects", "StudioProjects", "work")
# folder and account names too common to mean anything private
COMMON = {"projects", "project", "src", "source", "code", "git", "repos", "repo", "workspace", "work",
          "dev", "test", "tests", "tmp", "temp", "build", "docs", "doc", "backup", "backups", "archive",
          "android", "java", "python", "scripts", "tools", "notes", "downloads", "desktop", "documents",
          "music", "pictures", "videos", "public", "private", "old", "new", "misc", "lib", "bin", "data",
          "client", "server", "keys", "root", "user", "users", "admin", "guest", "ubuntu", "debian",
          "fedora", "localhost", "pi", "runner", "builder", "home", "host", "main", "master", "default",
          "github", "gitlab", "bitbucket", "local", "shared", "share", "games", "templates", "snap",
          "keystore", "keystores", "releases", "assets", "resources", "config", "configs", "examples",
          "azure", "google", "googlesource", "amazonaws", "heroku", "sourceforge", "codeberg"}
# public hosts many people's ~/.ssh names: not private
PUBLIC_HOSTS = {"github.com", "ssh.github.com", "gitlab.com", "altssh.gitlab.com", "bitbucket.org",
                "altssh.bitbucket.org", "codeberg.org", "gitea.com", "sr.ht", "git.sr.ht", "sourceforge.net",
                "ssh.dev.azure.com", "vs-ssh.visualstudio.com", "source.developers.google.com",
                "heroku.com", "huggingface.co", "hf.co"}
# virtual network interfaces: their addresses are the same defaults on every machine
VIRTUAL_IF = re.compile(r"^(virbr|docker|br-|veth|lxc|lxd|vboxnet|vmnet|podman|cni|flannel|kube)")
PATTERNS = [
    (re.compile(r"(?<![A-Za-z0-9._%+-])(?!git@)[A-Za-z0-9._%+-]+@(?!(?:[A-Za-z0-9-]+\.)*example(?:\.[a-z]+)?\b)"
                r"(?!users\.noreply\.github\.com)[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}"),
     "an e-mail address"),
    (re.compile(r"SHA256:[A-Za-z0-9+/]{43}"), "an SSH key fingerprint"),
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"), "a private key"),
]


# git's subcommand, after its own options (git -C dir -c k=v commit …), and gh's publishing commands
GIT_PUBLISH = r"(?<![\w./-])git(?:\s+(?:-[Cc]\s+\S+|--?[\w-]+(?:=\S+)?))*\s+(commit|push|tag)(?![\w-])"
GH_PUBLISH = r"(?<![\w./-])gh\s+(?:pr|release|issue)\s"


def run(argv, cwd=None, **kw):
    try:
        return subprocess.run(argv, cwd=cwd or ROOT, capture_output=True, text=True, timeout=20, **kw)
    except (OSError, subprocess.SubprocessError):
        return subprocess.CompletedProcess(argv, 1, "", "")


def lines_of(p):
    try:
        return [l.split("#", 1)[0].strip() for l in Path(p).read_text(errors="replace").splitlines()]
    except OSError:
        return []


def own_names():
    """This repository's own names: never treated as private."""
    names = {ROOT.name.lower()}
    url = run(["git", "remote", "get-url", "origin"]).stdout.strip()
    if url:
        names.add(re.sub(r"\.git$", "", url.rstrip("/").rsplit("/", 1)[-1].rsplit(":", 1)[-1]).lower())
    return names


def derived_words():
    """What is private on this machine, read from it now. Each entry: (word, where it came from)."""
    words = {}

    def add(w, src, min_len=4):
        w = (w or "").strip()
        if len(w) >= min_len and w.lower() not in COMMON:
            words.setdefault(w, src)

    def add_host(h, src):
        if h.lower() in PUBLIC_HOSTS:
            return
        add(h, src, 3)
        for part in re.split(r"[-._]", h):                # box-lna, box.local: the parts name the host too
            if not part.isdigit():
                add(part, src, 4)

    own = own_names()
    folders = {ROOT.parent} | {HOME / d for d in PROJECT_DIRS}
    for folder in folders:
        try:
            for d in folder.iterdir():
                if d.is_dir() and not d.name.startswith(".") and d.resolve() != ROOT \
                        and not any(o in d.name.lower() or d.name.lower() in o for o in own):
                    add(d.name, f"a project folder beside this one ({folder.name}/)")
        except OSError:
            pass
    add(socket.gethostname().split(".")[0], "this machine's host name", 3)
    add(os.environ.get("USER") or HOME.name, "this account's name", 3)
    add(str(HOME), "this account's home path", 3)
    for u in pwd.getpwall() if pwd else []:                             # real accounts' homes, not made-up ones in tests
        if u.pw_uid >= 1000 and u.pw_dir.startswith(("/home/", "/Users/")) and os.path.isdir(u.pw_dir):
            add(u.pw_dir, "an account's home path on this machine", 3)
    r = run(["ip", "-4", "-o", "addr", "show", "scope", "global"])
    for l in r.stdout.splitlines() if r.returncode == 0 else []:
        f = l.split()
        if len(f) > 3 and not VIRTUAL_IF.match(f[1]):
            add(f[3].split("/")[0], "an address of this machine", 7)
    email = run(["git", "config", "user.email"]).stdout.strip()
    if email and "noreply" not in email:
        add(email, "the git e-mail of this clone", 3)
    ssh = HOME / ".ssh"
    for l in lines_of(ssh / "config"):
        m = re.match(r"(?i)host(?:name)?\s+(.+)", l)
        if m:
            for h in m.group(1).split():
                if "*" not in h and "?" not in h:
                    add_host(h, "~/.ssh/config")
    for l in lines_of(ssh / "known_hosts"):
        first = l.split(" ", 1)[0]
        if first and not first.startswith("|"):
            for h in first.split(","):
                add_host(re.sub(r"^\[([^\]]+)\]:\d+$", r"\1", h), "~/.ssh/known_hosts")
    ignored = run(["git", "ls-files", "--others", "--ignored", "--exclude-standard", "-z", "--", "*.pub"]).stdout.split("\0")
    pubs = [(p, f"~/.ssh/{p.name}") for p in ssh.glob("*.pub")] + \
        [(ROOT / f, f"{f} (gitignored)") for f in ignored if f.endswith(".pub")]
    for pub, src in pubs:
        parts = (lines_of(pub) or [""])[0].split()
        if len(parts) >= 3:
            u, _, h = parts[2].rpartition("@")
            add(u, src, 3)
            if "." not in h:                              # a machine name; with a dot it is a mail domain
                add_host(h, src)
        if pub.parent != ssh:                             # a key kept in the clone is named after its host
            add_host(pub.stem, src)
    for avd_home in {HOME / ".android" / "avd", Path(os.environ.get("ANDROID_AVD_HOME") or HOME / ".android" / "avd")}:
        for ini in avd_home.glob("*.ini"):
            add(ini.stem, "an AVD on this machine", 3)
    for w in lines_of(LOCAL):
        if not w.startswith("!"):
            add(w, ".claude/public-guard.local", 2)
    allow = allowed()
    return {w: s for w, s in words.items() if w.lower() not in allow}


def allowed():
    """Words that are not private: .claude/public-guard.allow (everyone), !word in public-guard.local (here)."""
    return {w.lower() for w in lines_of(ALLOW) if w} | \
        {w[1:].strip().lower() for w in lines_of(LOCAL) if w.startswith("!") and w[1:].strip()}


def published_refs():
    """What others can already read: the tips of the remote branches this clone knows."""
    r = run(["git", "for-each-ref", "--format=%(objectname)", "refs/remotes"])
    return sorted(set(r.stdout.split()))[:32]


def news(words):
    """words without the names the published repository already uses as ordinary words, 3 times or more:
    on another machine an account or folder may share a name with the code (max, gradle, install). A name
    published once or twice may be a slip, so it still blocks. Only plain names; paths, addresses and
    e-mail addresses always count."""
    refs = published_refs()
    names = [w for w in words if re.fullmatch(r"[A-Za-z0-9_-]+", w)]
    if not refs or not names:
        return words
    r = run(["git", "grep", "-I", "-i", "-h", "-o", "-E", "-e",
             "(^|[^A-Za-z0-9])(" + "|".join(names) + ")([^A-Za-z0-9]|$)", *refs, "--"])
    uses = {}
    for m in r.stdout.splitlines():
        for w in names:
            if word_re(w).search(m):
                uses[w.lower()] = uses.get(w.lower(), 0) + 1
    return {w: s for w, s in words.items() if uses.get(w.lower(), 0) < 3}


def word_re(w):
    return re.compile(r"(?<![A-Za-z0-9])" + re.escape(w) + r"(?![A-Za-z0-9])", re.I)


def findings(text, where, words):
    """[(where, what, source)] for each private word or pattern in text."""
    out = []
    for w, src in words.items():
        if word_re(w).search(text):
            out.append((where, w, src))
    allow = allowed()
    for rx, what in PATTERNS:
        for m in rx.finditer(text):
            if m.group(0).lower() not in allow:
                out.append((where, m.group(0), what))
                break
    return out


def added(old, new):
    """The lines of new that old does not have."""
    have = set(old.splitlines())
    return "\n".join(l for l in new.splitlines() if l not in have)


def in_repo(path):
    """True when path is inside this repository and not gitignored (so it can be committed)."""
    try:
        p = Path(path).resolve()
        p.relative_to(ROOT)
    except (ValueError, OSError):
        return False
    return run(["git", "check-ignore", "-q", str(p)]).returncode != 0


def diff_additions(*args):
    r = run(["git", "diff", "-U0", "--no-color", *args])
    return "\n".join(l[1:] for l in r.stdout.splitlines() if l.startswith("+") and not l.startswith("+++"))


def staged_additions():
    return diff_additions("--cached")


def pending_additions():
    """What a commit started from Claude may take: staged and unstaged changes and new files that are not
    ignored (a `git add … && git commit` stages them only after this hook ran)."""
    head = run(["git", "rev-parse", "-q", "--verify", "HEAD"]).returncode == 0
    texts = [diff_additions("HEAD") if head else diff_additions("--cached") + "\n" + diff_additions()]
    for f in run(["git", "ls-files", "--others", "--exclude-standard", "-z"]).stdout.split("\0"):
        p = ROOT / f
        try:
            if f and p.is_file() and p.stat().st_size <= 2_000_000:
                texts.append(p.read_text(errors="replace"))
        except OSError:
            pass
    return "\n".join(texts)


def unpushed():
    r = run(["git", "log", "--branches", "--not", "--remotes", "-p", "-U0", "--no-color", "--format=%B"])
    return "\n".join(l[1:] if l.startswith("+") and not l.startswith("+++") else l
                     for l in r.stdout.splitlines() if not l.startswith(("-", "@@", "diff ", "index ")))


def message_words(segment):
    """The texts a git commit/tag or gh command would publish: -m, --message, --title, --body, --notes
    values and -F/--file/--body-file contents; everything but paths when it cannot be parsed."""
    try:
        toks = shlex.split(segment)
    except ValueError:
        return " ".join(t for t in segment.split() if not t.startswith(("/", "./", "~", "$")))
    texts, i = [], 0
    while i < len(toks):
        t = toks[i]
        key, _, val = t.partition("=")
        if key in ("-m", "--message", "--title", "-t", "--body", "-b", "--notes", "-n") and not val:
            if i + 1 < len(toks):
                texts.append(toks[i + 1])
            i += 2
            continue
        if key in ("--message", "--title", "--body", "--notes") and val:
            texts.append(val)
        elif key in ("-F", "--file", "--body-file", "--notes-file") and i + 1 < len(toks) and not val:
            try:
                texts.append(Path(toks[i + 1]).read_text(errors="replace"))
            except OSError:
                pass
        elif t.startswith("-m") and len(t) > 2:
            texts.append(t[2:])
        i += 1
    return "\n".join(texts)


def block(found, action):
    w = max(len(f[0]) for f in found)
    lines = "\n".join(f"  {where:<{w}}  '{what}'  ({src})" for where, what, src in found[:12])
    sys.stderr.write(
        f"BLOCKED by public-guard: this repository is public, and {action} would publish what is private on "
        f"this machine:\n{lines}\nWrite it with roles instead (the SERVER, a CLIENT, a test project, an AVD, "
        f"<user>, <host>, 192.0.2.x), or keep it out of the repository (a temp folder, a gitignored file). "
        f"Do not get around this by splitting, encoding or renaming the word. Only the user may mark a word "
        f"as not private: !word in .claude/public-guard.local (this machine) or .claude/public-guard.allow "
        f"(everyone, and public itself).\n")
    return 2


def hook():
    try:
        call = json.load(sys.stdin)
    except ValueError:
        return 0
    tool, inp = call.get("tool_name", ""), call.get("tool_input") or {}
    if tool in ("Write", "Edit", "MultiEdit", "NotebookEdit"):
        path = inp.get("file_path") or inp.get("notebook_path") or ""
        if not path or not in_repo(path):
            return 0
        rel = str(Path(path).resolve().relative_to(ROOT))
        if tool == "Write":
            try:
                old = Path(path).read_text(errors="replace")
            except OSError:
                old = ""
            text = added(old, inp.get("content", ""))
        elif tool == "Edit":
            text = added(inp.get("old_string", ""), inp.get("new_string", ""))
        elif tool == "MultiEdit":
            text = "\n".join(added(e.get("old_string", ""), e.get("new_string", "")) for e in inp.get("edits", []))
        else:
            text = inp.get("new_source", "")
        words = news(derived_words())
        found = findings(text, rel, words) + findings(rel, f"{rel} (its path)", words)
        return block(found, f"this change to {rel}") if found else 0
    if tool != "Bash":
        return 0
    cmd = inp.get("command", "")
    if not (re.search(GIT_PUBLISH, cmd) or re.search(GH_PUBLISH, cmd)):
        return 0
    heredocs = [m.group(2) for m in
                re.finditer(r"<<-?\s*['\"]?(\w+)['\"]?[^\n]*\n(.*?)\n\s*\1\s*(?:\n|$)", cmd, re.S)]
    bare = re.sub(r"(<<-?\s*['\"]?(\w+)['\"]?[^\n]*\n).*?\n\s*\2\s*(?:\n|$)", r"\1", cmd, flags=re.S)
    cwd = call.get("cwd") or os.getcwd()
    top = run(["git", "rev-parse", "--show-toplevel"], cwd=cwd).stdout.strip()
    if not top or Path(top).resolve() != ROOT:
        return 0
    words, found = news(derived_words()), []
    for seg in re.split(r"&&|\|\||;|\n", bare):
        sub = re.search(GIT_PUBLISH, seg)
        if sub and sub.group(1) == "commit":
            found += findings(pending_additions(), "the changes to commit", words)
            found += findings(message_words(seg), "the commit message", words)
            found += findings("\n".join(heredocs), "the commit message", words)
        elif sub and sub.group(1) == "push":
            found += findings(unpushed(), "the commits to push", words)
        elif sub or re.search(GH_PUBLISH, seg):
            found += findings(message_words(seg), "the published text", words)
            found += findings("\n".join(heredocs), "the published text", words)
    return block(found, "this command") if found else 0


def main(argv):
    mode = argv[1] if len(argv) > 1 else "check"
    if mode == "hook":
        return hook()
    words = derived_words()
    if mode == "pre-commit":
        found = findings(staged_additions(), "the staged changes", news(words))
        return 1 if found and block(found, "this commit") else 0
    if mode == "commit-msg":
        found = findings(Path(argv[2]).read_text(errors="replace"), "the commit message", news(words))
        return 1 if found and block(found, "this commit message") else 0
    if mode == "check":
        found = findings("\n".join(run(["git", "ls-files"]).stdout.splitlines()), "the tracked file names", words)
        for f in run(["git", "ls-files", "-z"]).stdout.split("\0"):
            p = ROOT / f
            if f and p.is_file() and p.stat().st_size <= 2_000_000:
                try:
                    found += findings(p.read_text(errors="replace"), f, words)
                except (OSError, UnicodeDecodeError):
                    pass
        found += findings(unpushed(), "the commits not pushed yet", words)
        if found:
            block(found, "what is tracked")
            return 1
        print(f"public-guard: nothing private found ({len(words)} words from this machine checked)")
        return 0
    sys.stderr.write(__doc__ or "")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
