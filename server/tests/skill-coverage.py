# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Does the CLIENT skill name everything a CLIENT can ask for? Reads the names from the code itself (never a
copy of them): lsk-server.py's JOBS, the job words of lsk_job/dispatch.py's main(), the device actions of
devices.device(), the shell commands, logcat buffers, Gradle words, avd create settings, GPU modes, sdk install
packages, and lsk-client.sh's own commands. Parsed, never imported: nothing of Lanstoke runs.

The skill is its folder's .md files: SKILL.md, which a session loads each time, and the files beside it
(reference.md, results.md), which it reads when SKILL.md sends it there. A name counts where any of them names it,
so SKILL.md must name each file beside it and each of their sections ("## <section>", quoted up to its first " (").

usage: python3 -I skill-coverage.py <repo>   prints one line per name the skill lacks, then a count line;
exit 0 when none is missing, every file and section beside SKILL.md is named in it, and every kind found at least
its floor (a broken reading must not pass empty).
protocol-surface.py loads it for code_names(): the same names, read once."""
import ast
import re
import sys
from pathlib import Path

R = Path(sys.argv[1])
SKILL_DIR = R / "client" / "skills" / "lsk-android-remote"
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
    """'<job> <word>' for each branch of main() that tests both j and a's first word (avd start, box stop), or its
    first words (a[:2] == ["setup", "save"]: avd setup save)."""
    out = set()
    for n in ast.walk(func("server/lsk_job/dispatch.py", "main")):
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
                sub = " ".join(strs(c.comparators[0])) if isinstance(c.left, ast.Subscript) else first
        if job and sub:
            out.add(f"{job} {sub}")
    return out


def client_words():
    """lsk-client.sh's own commands: its case labels at the top level, and its leading options (--addr, --full, ...)."""
    text = (R / "client" / "lsk-client.sh").read_text()
    words = {w for m in re.finditer(r"^  ((?:-{0,2}[a-z]+)(?:\|-{0,2}[a-z]+)*)\)", text, re.M) for w in m.group(1).split("|")}
    words |= set(re.findall(r'"\$\{1:-\}" == (--[a-z]+)', text))
    lead = re.search(r"^# leading options.*?^done$", text, re.M | re.S)
    if not lead:
        sys.exit("skill-coverage: lsk-client.sh has no '# leading options' loop")
    words |= {w for m in re.finditer(r"^ +((?:--[a-z]+)(?:\|--[a-z]+)*)\)", lead.group(0), re.M) for w in m.group(1).split("|")}
    # for a person at a terminal, never for a session: this very text, the hook the session already ran, --help
    return words - {"-h", "--help", "skill", "hook"}


def code_names():
    """kind -> the names of that kind a CLIENT can send (client command: lsk-client.sh's own), read from the code."""
    gw = set(literal("server/lsk_job/gradle.py", "FLAGS")) | set(compared(func("server/lsk_job/gradle.py", "gradle_args"), "a"))
    gw |= set(re.findall(r"--[a-z-]+", pattern("server/lsk_job/gradle.py", "WORKERS")))
    return {
        "job": set(literal("server/lsk-server.py", "JOBS")),
        "job word": job_words(),
        "device action": set(compared(func("server/lsk_job/devices.py", "device"), "action")),
        "shell command": set(literal("server/lsk_job/devices.py", "SHELL_CMDS")),
        "logcat buffer": set(literal("server/lsk_job/devices.py", "LOG_BUFFERS")),
        # Gradle words: FLAGS, the words gradle_args() takes with a value, --max-workers, -P and env= words
        "gradle word": gw,
        "gradle word form": {"-P", "env="},
        "avd create setting": set(literal("server/lsk_job/avds.py", "AVD_SETTINGS")) | set(literal("server/lsk_job/avds.py", "AVD_FLAGS"))
        | set(compared(func("server/lsk_job/avds.py", "avd_create"), "k")),
        "gpu mode": set(literal("server/lsk_job/emu.py", "GPU_MODES")),
        # avd start's and avd keep's key=value words (gpu=, setup=, for=), and the plain words instrument and orchestrate
        # take (root)
        "avd start word": set(compared(func("server/lsk_job/dispatch.py", "main"), "k")),
        "instrument word": set(compared(func("server/lsk_job/devices.py", "instrument_args"), "kv")),
        "sdk install package": set(re.findall(r"(?:\^\(|\|)([a-z-]+)/", pattern("server/lsk_job/sdk.py", "SDK_PKG"))),
        # Lanstoke's own words in a gradle or test job (queue=no, install=replace), the owner labels' (M-8: any-owner,
        # jobs running, owner=<label>), errors' (M-12: mine, client, since=), jobs' (kind=) and reserve's (M-10: for=,
        # in=, note=)
        "lanstoke job word": set(literal("server/lsk_job/dispatch.py", "GRADLE_WORDS"))
        | set(literal("server/lsk_job/dispatch.py", "TEST_WORDS")) | set(literal("server/lsk_job/dispatch.py", "OWNER_WORDS"))
        | set(literal("server/lsk_job/overview.py", "ERRORS_WORDS")) | set(literal("server/lsk_job/jobs.py", "JOBS_WORDS"))
        | set(literal("server/lsk_job/reserve.py", "RESERVE_WORDS")),
        "client command": client_words(),
    }


def tok(w):
    """w as a whole word: '-' and '_' count as part of a word, so --rerun is not --rerun-tasks, nor clear logcat-clear."""
    return r"(?<![\w-])" + re.escape(w) + r"(?![\w-])"


def pointers(main_body, beside):
    """What SKILL.md fails to point to: a file beside it it never names, a section of one it never quotes, and a
    section it quotes after a file's name (`results.md`, "<section>") that the file lacks."""
    out = []
    for p in beside:
        text = p.read_text()
        if f"`{p.name}`" not in main_body:
            out.append(f"SKILL.md never names {p.name}: no session is sent there")
        for h in re.findall(r"^## (.+)$", text, re.M):
            if f'"{h.split(" (")[0]}"' not in main_body:
                out.append(f"SKILL.md never names {p.name}'s section \"{h.split(' (')[0]}\"")
    for f, sec in re.findall(r"`([\w.-]+\.md)`, \"([^\"]+)\"", main_body):
        p = SKILL_DIR / f
        if p.is_file() and not re.search(r"^## " + re.escape(sec) + r"( \(|$)", p.read_text(), re.M):
            out.append(f"SKILL.md names {f}, \"{sec}\": {f} has no such section")
    return out


def main():
    md = SKILL_DIR / "SKILL.md"
    if not md.is_file() or "\n---\n" not in md.read_text():
        print(f"no {md} with its frontmatter")
        return 1
    main_body = md.read_text().split("\n---\n", 1)[1]
    beside = sorted(p for p in SKILL_DIR.glob("*.md") if p.name != "SKILL.md")
    # each file from a line of its own: a name never runs on from one file into the next
    body = "\n".join([main_body] + [p.read_text() for p in beside])
    lines = body.splitlines()

    def named(rx):
        return re.search(rx, body) is not None

    def one_line_names(words, anchor):
        """Some single line with <anchor> names every word (short words like id, ps, all mean nothing elsewhere)."""
        return any(re.search(anchor, ln) and all(re.search(tok(w), ln) for w in words) for ln in lines)

    # a command ends at a blank or the code span's end: `gradle.properties` is no gradle job
    end = r"(?=[ `]|$)"
    named_as = {   # kind -> how the skill must name each: the jobs as a command (lsk-client.sh <job>, or `<job>)
        "job": lambda j: re.search(r"(lsk-client\.sh |`)" + re.escape(j) + end, body, re.M),
        "job word": lambda w: named(tok(w)),
        # device actions, as the skill writes them: device <avd> <action> ..., or after a | on such a line
        "device action": lambda a: any("device <avd>" in ln and re.search(r"(device <avd> |\| )" + re.escape(a) + r"(?![\w-])", ln)
                                       for ln in lines),
        "shell command": lambda c: one_line_names([c], r"device <avd> shell|`shell`"),
        "logcat buffer": lambda b: one_line_names([b], r"logcat \[|logcat <"),
        "gradle word": lambda w: named(tok(w)),
        "gradle word form": lambda w: named(re.escape(w) + r"<"),
        "avd create setting": lambda k: named(tok(k) + "="),
        "gpu mode": lambda g: named(tok(g)),
        "avd start word": lambda k: named(tok(k) + "="),
        "instrument word": lambda w: named(r"\[" + re.escape(w) + r"\]"),        # as [word]
        "sdk install package": lambda p: named(r"(?<![\w-])" + re.escape(p) + "/"),
        "lanstoke job word": lambda w: named(tok(w)),
        "client command": lambda c: re.search(r"lsk-client\.sh " + re.escape(c) + end, body, re.M),
    }
    floor = {"job": 15, "job word": 10, "device action": 20, "shell command": 15, "logcat buffer": 5, "gradle word": 20,
             "gradle word form": 2, "avd create setting": 7, "gpu mode": 2, "avd start word": 2, "instrument word": 1,
             "sdk install package": 4, "lanstoke job word": 2, "client command": 9}
    names = code_names()
    bad = 0
    for problem in pointers(main_body, beside):
        print(problem)
        bad += 1
    for kind, ok in named_as.items():
        for n in sorted(n for n in names[kind] if not ok(n)):
            print(f"missing {kind}: {n}")
            bad += 1
        if len(names[kind]) < floor[kind]:
            print(f"read only {len(names[kind])} {kind}s from the code (at least {floor[kind]} expected): the reading broke")
            bad += 1
    print(f"{sum(len(n) for n in names.values())} names of {len(names)} kinds read from the code")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
