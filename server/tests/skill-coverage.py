# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""Does the CLIENT skill name everything a CLIENT can ask for? Reads the names from the code itself (never a
copy of them): lna-server.py's JOBS, the job words of lna_job/dispatch.py's main(), the device actions of
devices.device(), the shell commands, logcat buffers, Gradle words, avd create settings, GPU modes, sdk install
packages, and lna-client.sh's own commands. Parsed, never imported: nothing of lna runs.

usage: python3 -I skill-coverage.py <repo>   prints one line per name the skill lacks, then a count line;
exit 0 when none is missing and every kind found at least its floor (a broken reading must not pass empty)."""
import ast
import re
import sys
from pathlib import Path

R = Path(sys.argv[1])
SKILL = R / "client" / "skills" / "lna-android-remote" / "SKILL.md"
_trees = {}


def tree(p):
    if p not in _trees:
        _trees[p] = ast.parse((R / p).read_text())
    return _trees[p]


def assigned(p, name):
    """The value node assigned to <name> at the top of <p>."""
    for n in tree(p).body:
        if isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id == name for t in n.targets):
            return n.value
    sys.exit(f"skill-coverage: no {name} in {p}")


def literal(p, name):
    return ast.literal_eval(assigned(p, name))


def pattern(p, name):
    """The pattern string of <name> = re.compile(r"...")."""
    v = assigned(p, name)
    if not isinstance(v, ast.Call) or not v.args:
        sys.exit(f"skill-coverage: {name} in {p} is not re.compile(...)")
    return "".join(a.value for a in ast.walk(v.args[0]) if isinstance(a, ast.Constant) and isinstance(a.value, str))


def func(p, name):
    for n in ast.walk(tree(p)):
        if isinstance(n, ast.FunctionDef) and n.name == name:
            return n
    sys.exit(f"skill-coverage: no {name}() in {p}")


def strs(node):
    """The strings of a comparator: "x", ("x", "y"), ["x"]."""
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return [node.value]
    if isinstance(node, (ast.Tuple, ast.List, ast.Set)):
        return [s for e in node.elts for s in strs(e)]
    return []


def is_name(node, var):
    return isinstance(node, ast.Name) and node.id == var


def compared(fn, var):
    """Every string <fn> compares the variable <var> with (==, in)."""
    return [s for n in ast.walk(fn) if isinstance(n, ast.Compare) and is_name(n.left, var)
            for c in n.comparators for s in strs(c)]


def job_words():
    """'<job> <word>' for each branch of main() that tests both j and a's first word (avd start, box stop)."""
    out = set()
    for n in ast.walk(func("server/lna_job/dispatch.py", "main")):
        if not isinstance(n, ast.If):
            continue
        job = sub = None
        for c in ast.walk(n.test):
            if not (isinstance(c, ast.Compare) and isinstance(c.ops[0], ast.Eq)):
                continue
            first = (strs(c.comparators[0]) or [None])[0]
            if is_name(c.left, "j"):
                job = first
            elif is_name(c.left, "a") or (isinstance(c.left, ast.Subscript) and is_name(c.left.value, "a")):
                sub = first
        if job and sub:
            out.add(f"{job} {sub}")
    return out


def client_words():
    """lna-client.sh's own commands: its case labels at the top level, and --addr."""
    text = (R / "client" / "lna-client.sh").read_text()
    words = {w for m in re.finditer(r"^  ((?:-{0,2}[a-z]+)(?:\|-{0,2}[a-z]+)*)\)", text, re.M) for w in m.group(1).split("|")}
    words |= set(re.findall(r'"\$\{1:-\}" == (--[a-z]+)', text))
    # for a person at a terminal, never for a session: this very text, the hook the session already ran, --help
    return words - {"-h", "--help", "skill", "hook"}


body = SKILL.read_text().split("\n---\n", 1)[1]
lines = body.splitlines()


def tok(w):
    """w as a whole word: '-' and '_' count as part of a word, so --rerun is not --rerun-tasks, nor clear logcat-clear."""
    return r"(?<![\w-])" + re.escape(w) + r"(?![\w-])"


def named(rx):
    return re.search(rx, body) is not None


def one_line_names(words, anchor):
    """Some single line with <anchor> names every word (short words like id, ps, all mean nothing elsewhere)."""
    return any(re.search(anchor, ln) and all(re.search(tok(w), ln) for w in words) for ln in lines)


checks = {}       # kind -> (names, the missing ones)


def check(kind, names, ok):
    checks[kind] = (sorted(names), sorted(n for n in names if not ok(n)))


# the SERVER's jobs: as a command (lna-client.sh <job>, or `<job> in a code span)
# a command ends at a blank or the code span's end: `gradle.properties` is no gradle job
END = r"(?=[ `]|$)"
check("job", literal("server/lna-server.py", "JOBS"), lambda j: re.search(r"(lna-client\.sh |`)" + re.escape(j) + END, body, re.M))
check("job word", job_words(), lambda w: named(tok(w)))
# device actions, as the skill writes them: device <avd> <action> ..., or after a | on such a line
dev = set(compared(func("server/lna_job/devices.py", "device"), "action"))
check("device action", dev, lambda a: any("device <avd>" in ln and re.search(r"(device <avd> |\| )" + re.escape(a) + r"(?![\w-])", ln)
                                           for ln in lines))
shell = literal("server/lna_job/devices.py", "SHELL_CMDS")
check("shell command", shell, lambda c: one_line_names([c], r"device <avd> shell|`shell`"))
bufs = literal("server/lna_job/devices.py", "LOG_BUFFERS")
check("logcat buffer", bufs, lambda b: one_line_names([b], r"logcat \[|logcat <"))
# Gradle words: FLAGS, the words gradle_args() takes with a value, --max-workers, -P and env= words
gw = set(literal("server/lna_job/gradle.py", "FLAGS")) | set(compared(func("server/lna_job/gradle.py", "gradle_args"), "a"))
gw |= set(re.findall(r"--[a-z-]+", pattern("server/lna_job/gradle.py", "WORKERS")))
check("gradle word", gw, lambda w: named(tok(w)))
check("gradle word form", {"-P", "env="}, lambda w: named(re.escape(w) + r"<"))
avd_keys = set(literal("server/lna_job/avds.py", "AVD_SETTINGS")) | set(literal("server/lna_job/avds.py", "AVD_FLAGS")) \
    | set(compared(func("server/lna_job/avds.py", "avd_create"), "k"))
check("avd create setting", avd_keys, lambda k: named(tok(k) + "="))
check("gpu mode", literal("server/lna_job/emu.py", "GPU_MODES"), lambda g: named(tok(g)))
pkgs = set(re.findall(r"(?:\^\(|\|)([a-z-]+)/", pattern("server/lna_job/sdk.py", "SDK_PKG")))
check("sdk install package", pkgs, lambda p: named(r"(?<![\w-])" + re.escape(p) + "/"))
check("client command", client_words(), lambda c: re.search(r"lna-client\.sh " + re.escape(c) + END, body, re.M))

FLOOR = {"job": 15, "job word": 10, "device action": 20, "shell command": 15, "logcat buffer": 5, "gradle word": 20,
         "gradle word form": 2, "avd create setting": 7, "gpu mode": 2, "sdk install package": 4, "client command": 9}
bad = 0
for kind, (names, missing) in checks.items():
    for n in missing:
        print(f"missing {kind}: {n}")
    if len(names) < FLOOR[kind]:
        print(f"read only {len(names)} {kind}s from the code (at least {FLOOR[kind]} expected): the reading broke")
        bad += 1
    bad += len(missing)
print(f"{sum(len(n) for n, _ in checks.values())} names of {len(checks)} kinds read from the code")
sys.exit(1 if bad else 0)
