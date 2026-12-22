# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Does client/answer-lines.tsv decide every line the SERVER can send a CLIENT? A brief answer (lsk-client.sh, M-2)
prints only the lines the file keeps; a line it does not know is dropped. So each line lsk-job can say, and each
refusal lsk-server and the gate send, must be named there, kept or dropped, or a new line would vanish from brief
answers unseen. Read from the code (parsed, never imported): every say(), print(), sys.stdout.write() and
sys.stderr.write() of server/lsk-job and server/lsk_job/, the _reply() texts of lsk-server.py, the refuse() texts of
lsk-ssh-gate (and their sys.std*.write()).

A line's text is rendered with X for each value it formats; its first line must match a pattern of the file (an
ERE, from the line's start). A value that leads a line is read where the code shows its text: a variable set in the
same function, or what a function of these files returns (say(anr) with anr := emu.close_anr(...), refuse(down())).
A line whose text still starts with a value (say(out) of adb's output, a join) is named as a site instead,
@<file>.<function>:<name>, and its entry says what a brief answer does with it: drop (left out), block (the lines of
the errors or the crash block, which a brief answer cuts by its header: the function must say that header), or
whole (in an answer brief leaves whole; never in gradle.py, emu.py or device_logs_save, which serve brief answers).
A site cannot be kept: a brief answer keeps a line by its text only. The limits of the two blocks a brief answer
cuts (the errors and the crash lines) are read from the code and compared with lsk-client.sh's.

usage: python3 -I answer-lines.py <repo>   prints one line per line not decided, then a count line; exit 0 when
every line is decided, the file's patterns are sound and the code read at least its floor."""
import ast
import re
import sys
from pathlib import Path

R = Path(sys.argv[1])
TSV = R / "client" / "answer-lines.tsv"
SOURCES = (sorted((R / "server" / "lsk_job").glob("*.py"))
           + [R / "server" / "lsk-job", R / "server" / "lsk-server.py", R / "server" / "lsk-ssh-gate"])
CALLS = {"lsk-server": {"_reply": 1}, "lsk-ssh-gate": {"refuse": 0}}     # file -> {function: which argument}
FLOOR = 110                                                             # lines read: a broken reading must not pass


BRIEF_CODE = ("gradle.", "emu.", "devices.device_logs_save")   # sites there are in brief answers: never "whole"
HEADER = re.compile(r"^(errors|device crashes) \(X lines, all in _out/X/(errors|crash)\.txt\):$")


def entries():
    out = []
    for n, line in enumerate(TSV.read_text().splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        f = line.split("\t")
        site = f[1].startswith("@") if len(f) > 1 else False
        if len(f) < 3 or not f[1] or f[0] not in (("drop", "block", "whole") if site else ("keep", "drop")):
            sys.exit(f"answer-lines: {TSV.name}:{n}: not keep|drop<TAB>pattern<TAB>what, or drop|block|whole<TAB>@site"
                     f"<TAB>what (a brief answer keeps a line by its text, never by its site): {line!r}")
        out.append((f[0], f[1], n))
    return out


def name(node):
    """What a site's value is called: a variable's or attribute's name, a called function's."""
    if isinstance(node, ast.Name):
        return node.id
    if isinstance(node, ast.Attribute):
        return node.attr
    if isinstance(node, ast.Call):
        return name(node.func)
    if isinstance(node, ast.Subscript):
        return name(node.value)
    if isinstance(node, ast.BinOp):
        return name(node.left)
    if isinstance(node, ast.BoolOp):
        return name(node.values[0])
    if isinstance(node, ast.IfExp):
        return name(node.body)
    return type(node).__name__


TREES = {(p.stem if p.suffix == ".py" else p.name): ast.parse(p.read_text()) for p in SOURCES}
DEFS = {}                                          # (file stem, function name) -> its def, module level or in a class
for _stem, _tree in TREES.items():
    for _f in ast.walk(_tree):
        if isinstance(_f, (ast.FunctionDef, ast.AsyncFunctionDef)):
            DEFS.setdefault((_stem, _f.name), _f)


def own_nodes(fn):
    """The nodes of a function, without those of the functions and lambdas inside it."""
    todo = list(ast.iter_child_nodes(fn))
    while todo:
        n = todo.pop()
        if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
            continue
        yield n
        todo += ast.iter_child_nodes(n)


def resolve(node, fn, stem, i=None, depth=0):
    """The texts a value can have, as the code shows them (X for what it does not), or None. i: the element of a
    tuple the value is unpacked from."""
    if depth > 12:
        return None
    if i is not None:
        if isinstance(node, ast.Tuple):
            return resolve(node.elts[i], fn, stem, None, depth + 1) if i < len(node.elts) else None
        if not isinstance(node, ast.Call):
            return None
    if isinstance(node, ast.Name) and fn is not None:       # a variable set in the same function, by = or :=
        if node.id in {a.arg for a in ast.walk(fn.args) if isinstance(a, ast.arg)}:
            return None                                      # a parameter: its text is the caller's
        out, read = [], set()
        for n in own_nodes(fn):
            if isinstance(n, ast.NamedExpr) and n.target.id == node.id:
                got = resolve(n.value, fn, stem, None, depth + 1)
                read.add(id(n.target))
            elif isinstance(n, ast.Assign) and len(n.targets) == 1 and isinstance(n.targets[0], (ast.Name, ast.Tuple)):
                t = n.targets[0]
                elts = [t] if isinstance(t, ast.Name) else t.elts
                k = next((k for k, e in enumerate(elts) if isinstance(e, ast.Name) and e.id == node.id), None)
                if k is None:
                    continue
                got = resolve(n.value, fn, stem, None if isinstance(t, ast.Name) else k, depth + 1)
                read.add(id(elts[k]))
            else:
                continue
            if got is None:
                return None
            out += got
        # set any other way too (a loop, +=, with ... as, except ... as): its text is not read
        if any(isinstance(n, ast.Name) and n.id == node.id and isinstance(n.ctx, ast.Store) and id(n) not in read
               for n in own_nodes(fn)):
            return None
        return out or None
    if isinstance(node, ast.Call):                           # what a function of these files returns
        f = node.func
        where = stem
        if isinstance(f, ast.Attribute) and isinstance(f.value, ast.Name) and f.value.id in TREES:
            where = f.value.id
        elif not isinstance(f, ast.Name):
            return None
        d = DEFS.get((where, name(f)))
        if d is None:
            return None
        out = []
        for r in own_nodes(d):
            if not isinstance(r, ast.Return) or r.value is None:
                continue
            v = r.value
            if i is None and isinstance(v, ast.Constant) and v.value in ("", None):
                continue                                     # no line
            got = resolve(v, d, where, i, depth + 1)
            if got is None:
                return None
            out += got
        return out or None
    texts, _ = render(node, fn, stem, depth + 1)
    return texts


def render(node, fn=None, stem="", depth=0):
    """(the texts the expression can start with, X for a value) or (None, the site's name)."""
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return [node.value], None
    if isinstance(node, ast.JoinedStr):
        rest = "".join(v.value if isinstance(v, ast.Constant) else "X" for v in node.values[1:])
        head = node.values[0] if node.values else None
        if isinstance(head, ast.FormattedValue):
            plain = head.format_spec is None and head.conversion == -1          # no :spec, no !r
            lead = resolve(head.value, fn, stem, None, depth + 1) if plain else None
            return [t + rest for t in (lead or ["X"])], None
        return [(head.value if head is not None else "") + rest], None
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
        left, site = render(node.left, fn, stem, depth + 1)
        if left is None:
            return None, site
        right, _ = render(node.right, fn, stem, depth + 1)
        return [a + b for a in left for b in (right or ["X"])], None
    if isinstance(node, (ast.IfExp, ast.BoolOp)):
        out = []
        for v in ([node.body, node.orelse] if isinstance(node, ast.IfExp) else node.values):
            texts, site = render(v, fn, stem, depth + 1)
            if texts is None:
                return None, name(node)
            out += texts
        return out, None
    if isinstance(node, (ast.Name, ast.Call)) and depth < 12:
        texts = resolve(node, fn, stem, None, depth + 1)
        if texts is not None:
            return texts, None
    return None, name(node)


def lines():
    """(where, the texts it can start with, or the site's name, its function) for each line the SERVER can send a
    CLIENT."""
    for p in SOURCES:
        stem = p.stem if p.suffix == ".py" else p.name
        tree = TREES[stem]
        owner = {}
        for fn in ast.walk(tree):
            if isinstance(fn, (ast.FunctionDef, ast.AsyncFunctionDef)):
                for c in ast.walk(fn):
                    owner.setdefault(id(c), fn)           # the innermost function: ast.walk goes outside in
        for n in ast.walk(tree):
            if not isinstance(n, ast.Call):
                continue
            fn = name(n.func)
            # sys.stdout.write / sys.stderr.write reach a CLIENT too (lsk-server sends lsk-job's stderr on); a file's
            # write does not
            std = (fn == "write" and isinstance(n.func, ast.Attribute) and isinstance(n.func.value, ast.Attribute)
                   and isinstance(n.func.value.value, ast.Name) and n.func.value.value.id == "sys"
                   and n.func.value.attr in ("stdout", "stderr"))
            want = 0 if std else CALLS.get(stem, {"say": 0, "print": 0}).get(fn)
            if want is None or len(n.args) <= want:
                continue
            fn = owner.get(id(n))
            texts, site = render(n.args[want], fn, stem)
            where = f"{stem}.{fn.name if fn else '<module>'}"
            yield f"{p.name}:{n.lineno}", texts, f"@{where}:{site}" if site else None, where


def limits():
    """The block limits in the code: build_errors(limit=N), lines[:N] in device_logs_save."""
    g = ast.parse((R / "server" / "lsk_job" / "gradle.py").read_text())
    d = ast.parse((R / "server" / "lsk_job" / "devices.py").read_text())
    err = next(f.args.defaults[0].value for f in ast.walk(g) if isinstance(f, ast.FunctionDef) and f.name == "build_errors")
    fn = next(f for f in ast.walk(d) if isinstance(f, ast.FunctionDef) and f.name == "device_logs_save")
    crash = next(s.slice.upper.value for s in ast.walk(fn) if isinstance(s, ast.Subscript) and isinstance(s.slice, ast.Slice)
                 and isinstance(s.value, ast.Name) and s.value.id == "lines")
    return err, crash


es = entries()
bad = 0
pats = []
for kind, p, n in es:
    if p.startswith("@"):
        continue
    try:
        rx = re.compile(p)
    except re.error as e:
        print(f"{TSV.name}:{n}: pattern {p!r} does not compile: {e}")
        bad += 1
        continue
    if rx.match("") or rx.match("zq7 unmatched line") or rx.match("X"):
        print(f"{TSV.name}:{n}: pattern {p!r} matches any line: name a line by its text")
        bad += 1
    if re.search(r"\\[dswDSWb]|\{", p):
        print(f"{TSV.name}:{n}: pattern {p!r} uses \\d, \\s, \\w, \\b or {{n}}, which not every CLIENT's awk knows")
        bad += 1
    pats.append((kind, rx))
sites = {p: kind for kind, p, n in es if p.startswith("@")}
seen, used, heads = 0, set(), set()
found = list(lines())
for where, texts, site, fn in found:
    if texts and any(HEADER.match(t) for t in texts):
        heads.add(fn)
for where, texts, site, fn in found:
    seen += 1
    if site:
        used.add(site)
        if site not in sites:
            print(f"undecided: {where}: a line that starts with a value: add  drop|block|whole<TAB>{site}<TAB><what it is>"
                  " (or say a text first: a brief answer keeps a line by its text)")
            bad += 1
        elif sites[site] == "block" and fn not in heads:
            print(f"{TSV.name}: {site}: block, but {fn} says no errors or crash block header")
            bad += 1
        elif sites[site] == "whole" and fn.startswith(BRIEF_CODE):
            print(f"{TSV.name}: {site}: whole, but {fn} serves brief answers: keep it by its text, block or drop")
            bad += 1
        continue
    for t in texts:
        first = t.split("\n")[0]
        if not first:
            continue                                 # an empty line says nothing: no brief answer misses it
        kinds = {kind for kind, rx in pats if rx.match(first)}
        if not kinds:
            print(f"undecided: {where}: {first[:90]!r}: add  keep|drop<TAB><pattern of its start><TAB><what it is>")
            bad += 1
        elif len(kinds) > 1:
            print(f"both kept and dropped: {where}: {first[:90]!r}: one pattern only")
            bad += 1
for site in sorted(set(sites) - used):
    print(f"{TSV.name}: {site}: no such site now (its line is read by its text, or gone): remove it")
    bad += 1
client = (R / "client" / "lsk-client.sh").read_text()
err, crash = limits()
for what, code, var in (("errors block", err, "ERR_LIMIT"), ("crash block", crash, "CRASH_LIMIT")):
    m = re.search(rf"^(?:[A-Z_]+=\d+ +)*{var}=(\d+)", client, re.M)
    if not m or int(m.group(1)) != code:
        print(f"lsk-client.sh's {var} is {m.group(1) if m else 'missing'}, lsk-job's {what} holds at most {code} lines")
        bad += 1
if seen < FLOOR:
    print(f"read only {seen} lines from the code (at least {FLOOR} expected): the reading broke")
    bad += 1
print(f"{seen} lines the SERVER can send read from the code; {len(es)} entries in {TSV.name}; {bad} problem(s)")
sys.exit(1 if bad else 0)
