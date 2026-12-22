# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""The protocol a CLIENT and its SERVER share (ROADMAP Step 2d), read from the code, held against PROTOCOL's numbers.

Each side's surface, read from the code (parsed, never imported: nothing of Lanstoke runs):
  server  the jobs (lsk-server.py's JOBS and QUERY_JOBS, is_query), every name a CLIENT can send (the kinds
          skill-coverage.py reads: job words, device actions, shell commands, Gradle words, ...), the rules a CLIENT's
          words pass (the regexes WORD_RULES names), the shapes of the lines a CLIENT reads (RESULT, ACK, QUEUED,
          STREAM, END, REFUSE, DOWN, HUNG, ERROR, state's and follow's lines, follow's empty keepalive line, the
          announcement; their first words, or the whole line where the CLIENT reads all of it) and the exit codes of
          the gate, lsk-server (HTTP) and lsk-job
  client  how lsk-client.sh reads an answer (its *_RE patterns, SID_SED; its follow reader's patterns and the texts
          it tells lines apart by), its queries (is_query), its rule for a word, the words it adds to a request
          (stream, events <id> from=, v=, follow's from=, fid= and idle) and its exit codes
PROTOCOL keeps, beside each side's number, the hash of that side's surface (SERVER_SURFACE=<n>:<hash>), and
protocol-surface.txt (beside this file) the surface itself, so a review sees what changed. A surface that changed
under the same number fails; CONTRIBUTING.md, "The protocol number", says which number goes up. PROTOCOL's
SERVER_FEATURES (but v) and the features lsk-client.sh's needed() names must be the same list.

usage: python3 -I protocol-surface.py <repo>           check: exit 0 when each side's hash is its number's
       python3 -I protocol-surface.py <repo> --write   after a number went up: record its surface and its hash
       python3 -I protocol-surface.py <repo> --show    print the surface
       python3 -I protocol-surface.py <repo> --selftest   changes it must catch (MUTANTS), each in a copy: each fails"""
import ast
import difflib
import hashlib
import importlib.util
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True          # skill-coverage.py is loaded as a module: no __pycache__ in server/tests
R = Path(sys.argv[1])
PROTOCOL = R / "PROTOCOL"
FIXTURE = R / "server" / "tests" / "protocol-surface.txt"
CLIENT = R / "client" / "lsk-client.sh"
_spec = importlib.util.spec_from_file_location("skill_coverage", R / "server" / "tests" / "skill-coverage.py")
sc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(sc)            # reads its names only: its check of the skill runs as a script alone

# the regexes a CLIENT's words pass, by file and name (one that reads a tool's output is no part of the protocol)
WORD_RULES = {
    "server/lsk-ssh-gate": ("WORD", "PROJECT", "VERSION_WORD"),
    "server/lsk-server.py": ("WORD", "PEER_RE", "SID_RE", "FROM_RE", "JOB_ID_RE", "OWNER_RE", "FROM_AT_RE", "FID_RE",
                             "IDLE_RE"),
    "server/lsk_job/settings.py": ("WORD",),
    "server/lsk_job/dispatch.py": ("PROJECT",),
    "server/lsk_job/devices.py": ("PKG", "COMP", "INT", "SHELL_WORD", "EXTRA_KEY", "LOG_FILTER", "LOGCAT_SIZE", "DEV_PATH"),
    "server/lsk_job/gradle.py": ("TASK", "PROP", "TESTS", "WORKERS", "ENV_WORD"),
    "server/lsk_job/avds.py": ("IMAGE",),
    "server/lsk_job/sdk.py": ("SDK_PKG",),
    "server/lsk_job/jobs.py": ("CURSOR_RE",),
    "server/lsk_job/jobio.py": ("OWNER_WORD",),
    "server/lsk_job/setups.py": ("REQUEST_WORD",),
    "server/lsk_job/overview.py": ("ERRORS_ARG",),
    "server/lsk_job/reserve.py": ("COUNT", "FOR_WORD", "IN_WORD", "NOTE_WORD", "RESERVE_ID"),
}
# a line a CLIENT reads, by how it starts: how many of its words count (0: all of it); the first that matches decides
HEADS = (("REFUSE malformed request", 0), ("RESULT ", 4), ("ACK ", 2), ("QUEUED ", 1), ("STREAM ", 2), ("END ", 3),
         ("detail: results in workspace ", 5), ("PONG ", 1), ("lsk-server commit ", 3), ("cursor: ", 2),
         ("errors (", 0), ("device crashes (", 0), ("job {} ", 3), (" protocol=", 0), ("FOLLOWING ", 1),
         ("no job of owner=", 4), ("avd {} idle={}m stops-in=", 0), ("avd {} runs, stops-in=", 0),
         ("avd {} runs{} (avd keep ", 0),
         ("REFUSE ", 1), ("DOWN ", 2), ("HUNG ", 2), ("ERROR ", 2))
SOURCES = (sorted((R / "server" / "lsk_job").glob("*.py"))
           + [R / "server" / "lsk-job", R / "server" / "lsk-server.py", R / "server" / "lsk-ssh-gate"])
CLIENT_RES = ("RESULT_RE", "DEVICE_RESULT_RE", "SDK_RESULT_RE", "SDKLIST_RESULT_RE", "SETTLE_RE", "SID_SED",
              "JOB_ID_RE", "STREAM_ID_RE")
# the words lsk-client.sh adds to a request, as its code writes them
CLIENT_ADDS = {"stream": r"pre=\(stream\)", "events <stream-id> from=<n>": r'events "\$sid" "from=\$n"',
               "v=<CLIENT_PROTOCOL>": r'VWORD=\("v=\$CLIENT_PROTOCOL"\)', "owner=<label>": r'OWORD=\("owner=\$OWNER"\)',
               "follow from=<n> | from=<job-id>:<n>": r'print\(f"from=\{j\}:\{n\}" if len\(sys\.argv\) > 2 else f"from=\{n\}"\)',
               "follow fid=<id>": r'\$\{fid:\+"fid=\$fid"\}', "follow owner=<label> idle": r"words\+=\(idle\)"}
FOLLOW_FN = "_follow"     # lsk-server.py's follow: its functions' names start so (an empty line, bytes, is a keepalive)


def render(node):
    """A string's text, each value it formats as {}; None for anything else."""
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return node.value
    if isinstance(node, ast.JoinedStr):
        return "".join(v.value if isinstance(v, ast.Constant) else "{}" for v in node.values)
    return None


def shapes():
    """The lines a CLIENT reads, as the server's code writes them (a logging format, %s, is none of them)."""
    out = set()
    for f in SOURCES:
        tree = ast.parse(f.read_text())
        inner = {id(v) for n in ast.walk(tree) if isinstance(n, ast.JoinedStr) for v in n.values}
        for n in ast.walk(tree):
            s = None if id(n) in inner else render(n)
            if s is None or "%s" in s:
                continue
            s = s.split("\n", 1)[0]
            for head, words in HEADS:
                if s.startswith(head):
                    out.add(s if not words else " ".join(s.split(" ")[:words]))
                    break
    return out


def keepalives():
    """The bytes follow sends as a line of its own (its empty keepalive line): each bytes text a name is set to in
    lsk-server.py's _follow functions, a whole line, as repr."""
    return sorted({repr(n.value.value) for n, fn in walk_in(sc.tree("server/lsk-server.py"))
                   if fn.startswith(FOLLOW_FN) and isinstance(n, ast.Assign) and isinstance(n.value, ast.Constant)
                   and isinstance(n.value.value, bytes) and n.value.value.endswith(b"\n")})


def follow_reads(text):
    """How lsk-client.sh's follow reader (FOLLOW_PY) tells the SERVER's lines apart: its patterns by name, and each text
    a line is compared with, starts with or holds."""
    m = re.search(r"^FOLLOW_PY='(.*?)^'", text, re.M | re.S)
    if not m:
        sys.exit("protocol-surface: lsk-client.sh has no FOLLOW_PY='...' as it is read here")
    py = m.group(1)
    out = [f"follow reads {n}: {p}" for n, p in re.findall(r'^([A-Z_]+) = re\.compile\(rb"([^"]*)"\)', py, re.M)]
    out += [f"follow tells a line by: == {t}" for t in sorted(set(re.findall(r'\bline == b"([^"]*)"', py)))]
    out += [f"follow tells a line by: starts {t}" for t in sorted(set(re.findall(r'\bline\.startswith\(b"([^"]*)"\)', py)))]
    out += [f"follow tells a line by: holds {t}" for t in sorted(set(re.findall(r'\bb"([^"]*)" in line\b', py)))]
    if len(out) < 4:
        sys.exit("protocol-surface: lsk-client.sh's FOLLOW_PY no longer reads lines as it is read here: read it anew")
    return out


def ints(nodes):
    return {n.value for n in nodes if isinstance(n, ast.Constant) and type(n.value) is int}


def brief(node):
    """A short, stable name for an expression: what a call site is about, never its whole text (an argument added to a
    call elsewhere on the line moves nothing)."""
    if render(node) is not None:                       # a text: its first words (a reworded message moves nothing)
        return repr(" ".join(render(node).split(" ")[:4]))
    if isinstance(node, ast.Constant):
        return repr(node.value)
    if isinstance(node, ast.Name):
        return node.id
    if isinstance(node, ast.Attribute):
        return f"{brief(node.value)}.{node.attr}"
    if isinstance(node, ast.Call):
        return f"{brief(node.func)}()"
    if isinstance(node, ast.BoolOp):
        return (" or " if isinstance(node.op, ast.Or) else " and ").join(brief(v) for v in node.values)
    if isinstance(node, ast.Compare):
        ops = {ast.Eq: "==", ast.NotEq: "!=", ast.Lt: "<", ast.LtE: "<=", ast.Gt: ">", ast.GtE: ">=", ast.In: "in",
               ast.NotIn: "not in", ast.Is: "is", ast.IsNot: "is not"}
        return " ".join([brief(node.left)] + [f"{ops.get(type(o), '?')} {brief(c)}" for o, c in zip(node.ops, node.comparators)])
    if isinstance(node, ast.IfExp):
        return f"{brief(node.body)} if {brief(node.test)} else {brief(node.orelse)}"
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, ast.Not):
        return f"not {brief(node.operand)}"
    return type(node).__name__


def walk_in(tree):
    """(node, the name of the function it is in, '-' at the top) for every node."""
    def go(node, fn):
        for child in ast.iter_child_nodes(node):
            yield child, fn
            yield from go(child, child.name if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef)) else fn)
    yield from go(tree, "-")


def exit_sites(p, returns_in=()):
    """Each way <p> ends, by its call site: sys.exit(n), os._exit(n), _reply(code, text), refuse(text, code) (its default
    code when none is given), and each return of the functions <returns_in> names; '<function>: <what> -> <code>',
    sorted, one per site (a code that changes at one site of many shows)."""
    tree = sc.tree(p)
    default = next((d.value for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == "refuse"
                    for d in n.args.defaults if isinstance(d, ast.Constant) and type(d.value) is int), None)
    out = []
    for n, fn in walk_in(tree):
        if isinstance(n, ast.Call) and isinstance(n.func, (ast.Attribute, ast.Name)):
            f = n.func.attr if isinstance(n.func, ast.Attribute) else n.func.id
            if f in ("exit", "_exit") and n.args:
                out.append(f"{fn}: {f} -> {brief(n.args[0])}")
            elif f == "_reply" and len(n.args) >= 2:
                out.append(f"{fn}: {brief(n.args[1])} -> {brief(n.args[0])}")
            elif f == "refuse" and n.args:
                code = brief(n.args[1]) if len(n.args) > 1 else f"{default} (its default)"
                out.append(f"{fn}: refuse {brief(n.args[0])} -> {code}")
        elif isinstance(n, ast.Return) and fn in returns_in and n.value is not None:
            v = n.value
            if not (isinstance(v, ast.Call) and brief(v.func) == "refuse"):      # a refusal: its own line above
                out.append(f"{fn}: return {brief(v)}")
    return sorted(out)


def arms(node):
    """The values an expression can take, by its arms (a if c else b, nested): the literal texts, else what it is."""
    if isinstance(node, ast.IfExp):
        return arms(node.body) + arms(node.orelse)
    return [render(node) if render(node) is not None else brief(node)]


def verdicts():
    """The verdicts lsk-job's jobs end with (job_end's first argument, the RESULT line's verdict word), by file and
    function: the literal words; for a name, the words assigned to it in that function (alone or in a tuple), each
    as name=word, so a word changed where it is set shows as well as one written in the call."""
    out = {}
    for f in sorted((R / "server" / "lsk_job").glob("*.py")):
        tree = ast.parse(f.read_text())
        sets = {}                                  # (function, name) -> the values assigned to it there
        for n, fn in walk_in(tree):
            if isinstance(n, ast.Assign):
                for t in n.targets:
                    pairs = [(t, n.value)] if isinstance(t, ast.Name) else (
                        list(zip(t.elts, n.value.elts)) if isinstance(t, ast.Tuple) and isinstance(n.value, ast.Tuple) else [])
                    for name, value in pairs:
                        if isinstance(name, ast.Name):
                            sets.setdefault((fn, name.id), []).extend(arms(value))
        for n, fn in walk_in(tree):
            if isinstance(n, ast.Call) and n.args and (getattr(n.func, "attr", None) == "job_end"
                                                      or getattr(n.func, "id", None) == "job_end"):
                words = []
                for c in arms(n.args[0]):
                    held = sets.get((fn, c)) if isinstance(c, str) and c.isidentifier() else None
                    words += [f"{c}={w}" for w in held] if held else [c]
                out.setdefault(f"{f.name} {fn}()", []).extend(words)
    return [f"verdict {k}: {' '.join(sorted(v))}" for k, v in sorted(out.items())]


def gate_words():
    """The words and texts the gate itself tells requests apart by (the stream word, rsync's, events, --sender): every
    text a comparison or a startswith() of the request or its words holds."""
    out = set()

    def texts(node):
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            return [node.value]
        if isinstance(node, (ast.List, ast.Tuple, ast.Set)):
            return [x for e in node.elts for x in texts(e)]
        return []

    def about_request(node):
        return any(isinstance(x, ast.Name) and x.id in ("req", "words") for x in ast.walk(node))
    for n in ast.walk(sc.tree("server/lsk-ssh-gate")):
        if isinstance(n, ast.Compare) and about_request(n):
            out.update(x for side in [n.left, *n.comparators] for x in texts(side))
        elif (isinstance(n, ast.Call) and getattr(n.func, "attr", None) == "startswith"
              and about_request(n.func.value)):
            out.update(x for a in n.args for x in texts(a))
    return sorted(out)


def announced():
    """The lines that end with the announcement (settings.announcement()), by their head: ping's and help's last."""
    out = set()
    for f in SOURCES:
        for n in ast.walk(ast.parse(f.read_text())):
            if not (isinstance(n, ast.Call) and getattr(n.func, "attr", getattr(n.func, "id", None)) == "say" and n.args):
                continue
            if not any(isinstance(c, ast.Call) and getattr(c.func, "attr", getattr(c.func, "id", None)) == "announcement"
                       for c in ast.walk(n.args[0])):
                continue
            arg = n.args[0].left if isinstance(n.args[0], ast.BinOp) else n.args[0]
            out.add(" ".join((render(arg) or brief(arg)).split(" ")[:2]))
    return sorted(out)


def server_surface():
    s = []
    for kind, names in sorted(sc.code_names().items()):
        if kind != "client command":          # lsk-client.sh's own commands: no part of what goes over the wire
            s += [f"names {kind}: {n}" for n in sorted(names)]
    s += [f"query job: {j}" for j in sorted(sc.literal("server/lsk-server.py", "QUERY_JOBS"))]
    src = (R / "server" / "lsk-server.py").read_text()
    s.append("is_query: " + " ".join(ast.get_source_segment(src, sc.func("server/lsk-server.py", "is_query").body[-1]).split()))
    for p, names in WORD_RULES.items():
        s += [f"rule {p} {n}: {sc.pattern(p, n)}" for n in names]
    s += [f"line: {x}" for x in sorted(shapes())]
    s += [f"line of follow, alone: {x}" for x in keepalives()]
    s += [f"announced at the end of: {x}" for x in announced()]
    s.append("never refused for a number: " + " ".join(sorted(sc.literal("server/lsk-ssh-gate", "NEVER_REFUSED"))))
    s += [f"the gate tells requests apart by: {w!r}" for w in gate_words()]
    s += verdicts()
    s += [f"exit lsk-ssh-gate {x}" for x in exit_sites("server/lsk-ssh-gate", ("main",))]
    s += [f"exit lsk-server.py (HTTP) {x}" for x in exit_sites("server/lsk-server.py")]
    s += [f"exit lsk-job {x}" for x in exit_sites("server/lsk_job/dispatch.py", ("main",))]
    return s


def client_surface():
    text = CLIENT.read_text()
    s = []
    for name in CLIENT_RES:
        m = re.search(rf"^{name}='([^']*)'", text, re.M)
        if not m:
            sys.exit(f"protocol-surface: no {name}='...' in lsk-client.sh")
        s.append(f"reads {name}: {m.group(1)}")
    m = re.search(r"^is_query\(\) \{\n(.*?)\n\}", text, re.M | re.S)
    word = re.search(r"^check_words\(\) \{.*?=~ (\^\S+\$) \]\]", text, re.M | re.S)
    if not m or not word:
        sys.exit("protocol-surface: lsk-client.sh has no is_query() or check_words() as it is read here")
    s.append("is_query: " + " ".join(m.group(1).split()))
    s.append(f"word rule: {word.group(1)}")
    fid = re.search(r'\[\[ "\$fid" =~ (\^\S+\$) \]\]', text)
    if not fid:
        sys.exit("protocol-surface: lsk-client.sh no longer checks the fid it makes as it did: read it anew here")
    s.append(f"fid rule: {fid.group(1)}")
    s += follow_reads(text)
    for w, rx in CLIENT_ADDS.items():
        if not re.search(rx, text):
            sys.exit(f"protocol-surface: lsk-client.sh no longer adds {w} as it did ({rx}): read it anew here")
        s.append(f"adds: {w}")
    never = re.search(r'^proto_gate\(\) \{.*?^  case "\$\{1:-\}" in ([a-z|]+)\) return 0;; esac', text, re.M | re.S)
    if not never:
        sys.exit("protocol-surface: lsk-client.sh's proto_gate() no longer names the jobs it never leads with v=")
    s.append("never leads with v= on: " + " ".join(sorted(never.group(1).split("|"))))
    codes = {int(c) for c in re.findall(r"\b(?:exit|return) ([0-9]+)\b", text)}
    codes |= {int(c) for c in re.findall(r"^(?:GONE|STILL_RUNNING|QUIET)=([0-9]+)", text, re.M)}
    s.append(f"exit lsk-client.sh: {sorted(codes)}")
    return s


def protocol():
    out = {}
    for line in PROTOCOL.read_text().splitlines():
        k, sep, v = line.partition("=")
        if sep and re.match(r"^[A-Z_]+$", k):
            out[k] = v.strip()
    return out


def digest(lines):
    return hashlib.sha256("\n".join(lines).encode()).hexdigest()[:16]


def features_problem(p):
    """'' when PROTOCOL's SERVER_FEATURES (but v) are the features lsk-client.sh's needed() names."""
    listed = set(filter(None, p.get("SERVER_FEATURES", "").split(","))) - {"v"}
    body = re.search(r"^needed\(\) \{.*?^\}", CLIENT.read_text(), re.M | re.S)
    named = set(re.findall(r"\bneed ([a-z][a-z0-9-]*) ", body.group(0))) if body else set()
    if not body or listed != named:
        return (f"PROTOCOL's SERVER_FEATURES (but v) are {sorted(listed)}, lsk-client.sh's needed() names "
                f"{sorted(named)}: they must be the same (a CLIENT refuses a word by them)")
    return ""


def fixture_side(side):
    try:
        text = FIXTURE.read_text()
    except OSError:
        return []
    m = re.search(rf"^\[{side}\]\n(.*?)(?=^\[|\Z)", text, re.M | re.S)
    return m.group(1).splitlines() if m else []


# --selftest: changes the protocol must catch, each made alone in a copy of the code, where the check must then fail;
# (what, file, pattern, replacement). A pattern that no longer matches exactly once fails the self-test: renew it here
MUTANTS = (
    ("the gate's exit for a refused answer: 2 -> 1", "server/lsk-ssh-gate",
     r"return 0 if r\.status == 200 else 2", "return 0 if r.status == 200 else 1"),
    ("ping's announcement removed", "server/lsk_job/dispatch.py",
     r'(peer=\{settings\.PEER\}")\s*\+\s*settings\.announcement\(\)\)', r"\1)"),
    ("NEVER_REFUSED cut to ping", "server/lsk-ssh-gate", r"^NEVER_REFUSED = \([^)]*\)", 'NEVER_REFUSED = ("ping",)'),
    ("REFUSE protocol's exit: 2 -> 1", "server/lsk-ssh-gate", r"return refuse\(wrong\)", "return refuse(wrong, 1)"),
    ("a device action's verdict pass -> ok", "server/lsk_job/devices.py",
     r'(logcat\.txt; last lines:.*?jobio\.job_end\()"pass"', r'\1"ok"'),
    ("a build's verdict pass -> ok, where it is set", "server/lsk_job/gradle.py",
     r'(verdict = )"pass"( if rc == 0 else)', r'\1"ok"\2'),
    ("the gate's stream word renamed", "server/lsk-ssh-gate", r'words\[:1\] == \["stream"\]', 'words[:1] == ["resume"]'),
    ("follow's first line FOLLOWING renamed", "server/lsk-server.py", r'f"FOLLOWING \{args\[0\]\}\\n"',
     r'f"FOLLOW {args[0]}\\n"'),
    ("follow's keepalive line: a space", "server/lsk-server.py", r'out = b"\\n"( +# an empty line)', r'out = b" \\n"\1'),
    ("the follow reader's stall text", "client/lsk-client.sh", r'b" stalled quiet=" in line', 'b" stalled=" in line'),
)


def selftest():
    """Each mutant in its own copy of the code the check reads: the copy as it is passes, each mutant fails."""
    import shutil
    import subprocess
    import tempfile
    files = ["PROTOCOL", "client/lsk-client.sh", "server/lsk-ssh-gate", "server/lsk-server.py", "server/lsk-job",
             "server/tests/skill-coverage.py", "server/tests/protocol-surface.txt"]
    bad = 0
    with tempfile.TemporaryDirectory() as t:
        def copy():
            c = Path(t) / "c"
            shutil.rmtree(c, ignore_errors=True)
            for f in files:
                (c / f).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(R / f, c / f)
            shutil.copytree(R / "server" / "lsk_job", c / "server" / "lsk_job", ignore=shutil.ignore_patterns("__pycache__"))
            return c

        def check(c):
            return subprocess.run([sys.executable, "-I", "-B", __file__, str(c)], capture_output=True, text=True)
        r = check(copy())
        if r.returncode != 0:
            print(f"FAIL the code as it is, copied, does not pass: {r.stdout.strip()[-300:]}")
            return 1
        for what, f, pat, new in MUTANTS:
            c = copy()
            text = (c / f).read_text()
            mutated, n = re.subn(pat, new, text, count=0, flags=re.M | re.S)
            if n != 1:
                print(f"FAIL mutant '{what}': its pattern matches {n} times in {f}, not once: renew it in MUTANTS")
                bad += 1
                continue
            (c / f).write_text(mutated)
            r = check(c)
            if r.returncode == 1 and "changed under" in r.stdout:
                print(f"PASS mutant '{what}': caught")
            else:
                print(f"FAIL mutant '{what}': not caught (exit {r.returncode}): {r.stdout.strip()[-300:]}")
                bad += 1
    print(f"protocol-surface self-test: {len(MUTANTS)} mutants, {bad} problem(s)")
    return 1 if bad else 0


def main():
    mode = sys.argv[2] if len(sys.argv) > 2 else ""
    if mode == "--selftest":
        return selftest()
    sides = {"server": server_surface(), "client": client_surface()}
    if mode == "--show":
        for side, lines in sides.items():
            print(f"[{side}]", *lines, sep="\n")
        return 0
    p = protocol()
    bad = []
    if why := features_problem(p):
        bad.append(why)
    write = {}
    for side, lines in sides.items():
        key = side.upper()
        num, h = p.get(f"{key}_PROTOCOL", ""), digest(lines)
        m = re.match(r"^([0-9]{1,6}):([0-9a-f]{16})$", p.get(f"{key}_SURFACE", ""))
        if not num.isdigit():
            bad.append(f"PROTOCOL has no {key}_PROTOCOL number")
        elif m and m.group(1) == num and m.group(2) == h:
            if fixture_side(side) != lines and mode != "--write":
                bad.append(f"{FIXTURE.name} is not the {side}'s surface PROTOCOL holds: "
                           "python3 -I server/tests/protocol-surface.py . --write")
        elif m and m.group(1) == num:
            old = fixture_side(side)
            diff = [d for d in difflib.unified_diff(old, lines, lineterm="", n=0) if d[:1] in "+-" and d[:3] not in ("+++", "---")]
            bad.append(f"the {side}'s protocol changed under {key}_PROTOCOL={num} (its surface hashes to {h}, PROTOCOL "
                       f"says {m.group(2)}): raise {key}_PROTOCOL (CONTRIBUTING.md, \"The protocol number\"), then "
                       f"python3 -I server/tests/protocol-surface.py . --write"
                       + "".join(f"\n    {d}" for d in diff[:40]) + (f"\n    ... {len(diff) - 40} more" if len(diff) > 40 else ""))
        else:
            write[side] = (num, h)
            if mode != "--write":
                bad.append(f"{key}_PROTOCOL is {num}, but PROTOCOL keeps the surface of "
                           f"{m.group(1) if m else 'none'}: python3 -I server/tests/protocol-surface.py . --write")
    if mode == "--write" and not bad:
        text = PROTOCOL.read_text()
        for side, (num, h) in write.items():
            key = f"{side.upper()}_SURFACE"
            text, n = re.subn(rf"^{key}=.*$", f"{key}={num}:{h}", text, flags=re.M)
            if not n:
                text = text.rstrip("\n") + f"\n{key}={num}:{h}\n"
            print(f"recorded {key}={num}:{h}")
        if write:
            PROTOCOL.write_text(text)
        FIXTURE.write_text("# What protocol-surface.py reads from the code: each side's surface for its number in PROTOCOL"
                           " (written by its --write).\n"
                           + "".join(f"[{side}]\n" + "".join(f"{x}\n" for x in lines) for side, lines in sides.items()))
    for b in bad:
        print(f"FAIL {b}")
    n = {side: len(lines) for side, lines in sides.items()}
    print(f"protocol surface: {n['server']} server lines, {n['client']} client lines; {len(bad)} problem(s)")
    return 1 if bad else 0


sys.exit(main())
