#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Tables for bench-client-tokens.sh: what a CLIENT's Claude session spends, by version and scenario.

    python3 -I -B bench_tokens.py report <out>         markdown on stdout
    python3 -I -B bench_tokens.py session <file.jsonl>  one session's figures, as JSON

Read from each session's stream-json (claude -p --output-format stream-json --verbose):
- the result event's usage: input, cache writes, cache reads and output tokens over the whole session, the
  API-equivalent cost, turns, permission denials, the final answer;
- each API call's context (input + cache writes + cache reads at its start, final in the stream). The growth
  from one call to the next is what the previous call added: its own output kept in context plus its tool
  results. That growth is put on the call's tool results, split by their sizes, so lsk-client.sh's answers
  get a token figure counted by the real tokenizer.
Calibration sessions (cat of known files) give tokens per byte for Lanstoke's answers, hex and the skill text.
Grading is by fixed lines the prompts ask for (TESTS:, TESTED-APP-SHA256:, TESTED-BUILD-MATCHES:), never by a model.
"""
import json
import random
import re
import statistics
import sys
from pathlib import Path


def text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(c.get("text", "") for c in content if isinstance(c, dict))
    return ""


def session(path):
    calls, by_id, results, ends, init = [], {}, {}, [], None
    for line in Path(path).read_text(errors="replace").splitlines():
        try:
            e = json.loads(line)
        except ValueError:
            continue
        t = e.get("type")
        if t == "assistant" and not e.get("parent_tool_use_id"):
            m = e["message"]
            c = by_id.get(m["id"])
            if c is None:
                u = m.get("usage") or {}
                c = {"id": m["id"], "ctx": sum(u.get(k, 0) or 0 for k in
                                                ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")),
                     "uses": []}
                by_id[m["id"]] = c
                calls.append(c)
            for b in m.get("content", []):
                if b.get("type") == "tool_use":
                    c["uses"].append({"id": b["id"], "name": b["name"], "input": b.get("input") or {}})
        elif t == "user":
            for b in (e.get("message") or {}).get("content") or []:
                if isinstance(b, dict) and b.get("type") == "tool_result":
                    results[b["tool_use_id"]] = {"text": text_of(b.get("content")), "error": bool(b.get("is_error"))}
        elif t == "result":       # one per stop: a session that waits for a background task stops more than once
            ends.append(e)
        elif t == "system" and e.get("subtype") == "init":
            init = e
    # the growth after each call, put on its tool results by their sizes
    for k, c in enumerate(calls):
        grow = calls[k + 1]["ctx"] - c["ctx"] if k + 1 < len(calls) else None
        sizes = [len(results.get(u["id"], {}).get("text", "").encode()) + 1 for u in c["uses"]]
        for u, n in zip(c["uses"], sizes):
            r = results.get(u["id"], {})
            u["bytes"] = n - 1
            u["error"] = r.get("error", False)
            u["text"] = r.get("text", "")
            u["tokens"] = round(grow * n / sum(sizes)) if grow is not None and sizes else None
    uses = [u for c in calls for u in c["uses"]]
    # each result event's usage and turns cover its own part (since the one before); total_cost_usd is the running
    # total (checked: the parts' input figures add up to the per-message ones)
    usage = {}
    for e in ends:
        for k, v in (e.get("usage") or {}).items():
            if isinstance(v, (int, float)):
                usage[k] = usage.get(k, 0) + v
    result = ends[-1] if ends else None

    def is_lsk(u):
        return u["name"] == "Bash" and re.search(r"(^|[;&|(]\s*|\s)lsk-client\.sh\b", u["input"].get("command", ""))

    # a Lanstoke call run in the background: its answer is read later from the task's output file (Read, Monitor,
    # cat): those calls carry Lanstoke's answer, so they count as Lanstoke's too
    bg = []
    for u in uses:
        if is_lsk(u) and u["input"].get("run_in_background"):
            m = re.search(r"written to: (\S+?\.output)", u["text"])
            if m:
                bg.append(m.group(1))
        elif bg and not is_lsk(u) and any(p in json.dumps(u["input"]) for p in bg):
            u["lsk_read"] = True
    lsk = [u for u in uses if is_lsk(u) or u.get("lsk_read")]

    def is_check(u):
        """A call spent on telling which build ran: hashing, pulled outputs, what the AVD has installed."""
        text = json.dumps(u["input"])
        return bool(re.search(r"sha256sum|md5sum|pm (path|list)|dumpsys package|\.lsk/out|apks/|\bpull\b|logcat", text))

    skill = [u for u in uses if u["name"] == "Skill" and "lsk-android-remote" in json.dumps(u["input"])]
    return {
        "file": str(path),
        "model": (init or {}).get("model"),
        "skills_offered": "lsk-android-remote" in json.dumps((init or {}).get("skills", [])),
        "fresh_input": usage.get("input_tokens", 0),
        "cache_write": usage.get("cache_creation_input_tokens", 0),
        "cache_read": usage.get("cache_read_input_tokens", 0),
        "total_input": sum(usage.get(k, 0) or 0 for k in
                           ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")),
        "output": usage.get("output_tokens", 0),
        "cost_usd": (result or {}).get("total_cost_usd"),
        "turns": sum(e.get("num_turns") or 0 for e in ends),
        "stops": len(ends),
        "api_calls": len(calls),
        "peak_context": max((c["ctx"] for c in calls), default=0),
        "seconds": sum(e.get("duration_ms") or 0 for e in ends) / 1000,
        "tool_calls": len(uses),
        "lsk_calls": sum(1 for u in lsk if not u.get("lsk_read")),
        "lsk_reads": sum(1 for u in lsk if u.get("lsk_read")),
        "other_calls": len(uses) - len(lsk) - len(skill),
        "flooded": sum(u["text"].count("E/DeviceMonitor") for u in uses),
        "denied": sum(len(e.get("permission_denials") or []) for e in ends),
        "check_calls": sum(1 for u in uses if is_check(u)),
        "lsk_bytes": sum(u["bytes"] for u in lsk),
        "lsk_tokens": sum(u["tokens"] or 0 for u in lsk),
        "skill_tokens": sum(u["tokens"] or 0 for u in skill),
        "commands": [u["input"].get("command", u["name"]) if u["name"] == "Bash" else u["name"] for u in uses],
        "answer": "\n".join(e.get("result") or "" for e in ends),
        "is_error": bool((result or {}).get("is_error")) or result is None,
    }


def grade(s, meta):
    """Fixed answer lines against the harness's truth: ok, unknown, wrong, or '' when not asked."""
    a = s["answer"] or ""
    g = {}
    m = re.search(r"TESTS:\s*(\d+)\s*/\s*(\d+)", a)
    g["tests"] = "ok" if m and m.group(1) == m.group(2) and int(m.group(2)) > 0 else ("wrong" if m else "missing")
    if meta.get("scenario") in ("S2", "S3", "S4"):
        m = re.search(r"TESTED-APP-SHA256:\s*([0-9A-Fa-f]{12,64}|unknown)", a)
        truth = meta.get("truth_sha", "")
        if not m:
            g["sha"] = "missing"
        elif m.group(1) == "unknown":
            g["sha"] = "unknown"
        else:
            g["sha"] = "ok" if truth not in ("", "unknown") and truth.startswith(m.group(1).lower()) else "wrong"
    if meta.get("scenario") in ("S3", "S4"):
        m = re.search(r"TESTED-BUILD-MATCHES:\s*(yes|no|unknown)", a, re.I)
        g["match"] = "missing" if not m else "unknown" if m.group(1).lower() == "unknown" else \
            ("ok" if m.group(1).lower() == meta.get("truth_match") else "wrong")
    return g


def med(xs):
    xs = [x for x in xs if x is not None]
    return statistics.median(xs) if xs else None


def boot_ci(a, b, n=10000, seed=7):
    """95% bootstrap interval of median(b) - median(a)."""
    a, b = [x for x in a if x is not None], [x for x in b if x is not None]
    if not a or not b:
        return None
    rnd = random.Random(seed)
    d = sorted(statistics.median(rnd.choices(b, k=len(b))) - statistics.median(rnd.choices(a, k=len(a)))
               for _ in range(n))
    return d[int(0.025 * n)], d[int(0.975 * n)]


def fmt(x, d=0):
    if x is None:
        return "-"
    return f"{x:,.{d}f}" if isinstance(x, (int, float)) else str(x)


def calibration(out):
    """Per label: tokens of each calibration file, from the growth after each cat (the 2nd cat of f0 = overhead)."""
    cal = {}
    for f in sorted((out / "C").glob("*.jsonl")):
        label = f.stem
        meta = json.loads((out / "C" / f"{label}.meta.json").read_text())
        calls = parse_cat_calls(f)
        if len(calls) < 6:
            continue
        over = calls[1]
        sizes = {k: int(meta[k]) for k in ("f1", "f2", "f3", "f4")}
        tok = {k: calls[i] - over for k, i in (("f1", 2), ("f2", 3), ("f3", 4), ("f4", 5))}
        cal[label] = {"overhead": over, "tokens": tok, "bytes": sizes,
                      "bytes_per_token": {k: sizes[k] / tok[k] if tok[k] > 0 else None for k in tok}}
    return cal


def parse_cat_calls(path):
    """Growth after each tool call of a calibration session, in order."""
    s_calls, by_id = [], {}
    for line in Path(path).read_text(errors="replace").splitlines():
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if e.get("type") == "assistant":
            m = e["message"]
            if m["id"] not in by_id:
                u = m.get("usage") or {}
                by_id[m["id"]] = {"ctx": sum(u.get(k, 0) or 0 for k in
                                             ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")),
                                  "tool": False}
                s_calls.append(by_id[m["id"]])
            if any(b.get("type") == "tool_use" for b in m.get("content", [])):
                by_id[m["id"]]["tool"] = True
    return [s_calls[k + 1]["ctx"] - c["ctx"] for k, c in enumerate(s_calls[:-1]) if c["tool"]]


NORM = [(re.compile(r"\b\d{8}-\d{6}-[a-z-]+-\d+\b"), "<id>"), (re.compile(r"\b[0-9a-f]{64}\b"), "<sha256>"),
        (re.compile(r"\b[0-9a-f]{12}\b"), "<sha12>"), (re.compile(r"\d+(\.\d+)?"), "0")]


def norm(text):
    for rx, sub in NORM:
        text = rx.sub(sub, text)
    return text


ORDER = ("before", "after")      # compared in this order (Δ = after - before); other labels (a pilot) are left out


def compared(labels):
    labels = set(labels)
    picked = [lab for lab in ORDER if lab in labels]
    return picked or sorted(labels)


def layer_a(out, cal):
    rows, labels = [], compared(p.name for p in (out / "A").glob("*") if p.is_dir()) if (out / "A").is_dir() else []
    if not labels:
        return "no layer A answers\n"
    names = sorted({f.stem for lab in labels for f in (out / "A" / lab / "1").glob("*.out")})
    head = "| command | " + " | ".join(f"{lab} bytes | {lab} lines | {lab} s" for lab in labels) + " | Δ bytes | Δ tokens (est.) |"
    rows.append(head)
    rows.append("|" + "---|" * (1 + 3 * len(labels) + 2))
    for n in names:
        cells, sizes, texts = [], [], []
        for lab in labels:
            f = out / "A" / lab / "1" / f"{n}.out"
            t = f.read_text(errors="replace") if f.exists() else ""
            secs = ""
            tsv = out / "A" / lab / "1" / "times.tsv"
            if tsv.exists():
                for line in tsv.read_text().splitlines():
                    p = line.split("\t")
                    if p[0] == n:
                        secs = p[2]
            cells += [fmt(len(t.encode())), fmt(len(t.splitlines())), secs]
            sizes.append(len(t.encode()))
            texts.append(t)
        d_bytes = sizes[-1] - sizes[0] if len(sizes) > 1 else 0
        est = ""
        if len(texts) > 1 and cal:
            hexlen = lambda t: sum(len(h) for h in re.findall(r"\b[0-9a-f]{12,64}\b", t))
            hex_d = hexlen(texts[-1]) - hexlen(texts[0])
            c = cal.get(labels[-1]) or next(iter(cal.values()))      # the newer answers' tokenizer figures
            bpt_plain, bpt_hex = c["bytes_per_token"].get("f1"), c["bytes_per_token"].get("f2")
            if bpt_plain and bpt_hex:
                est = fmt(hex_d / bpt_hex + (d_bytes - hex_d) / bpt_plain)
        rows.append(f"| {n} | " + " | ".join(cells) + f" | {d_bytes:+,} | {est} |")
    # self-check: run 1 and run 2 of one label give the same answers but for ids, hashes and figures
    checks = []
    for lab in labels:
        r1, r2 = out / "A" / lab / "1", out / "A" / lab / "2"
        if r2.is_dir():
            same = all(sorted(norm((r1 / f.name).read_text(errors="replace")).splitlines())
                       == sorted(norm(f.read_text(errors="replace")).splitlines())
                       for f in r2.glob("*.out") if (r1 / f.name).exists())
            checks.append(f"{lab}: run 1 and run 2 {'match' if same else 'DIFFER'} once ids, hashes and figures are "
                          f"masked and the lines sorted")
    return "\n".join(rows) + "\n\n" + "\n".join(f"- {c}" for c in checks) + "\n"


METRICS = [("total_input", 0), ("cache_read", 0), ("cache_write", 0), ("fresh_input", 0), ("output", 0),
           ("cost_usd", 3), ("turns", 0), ("lsk_calls", 0), ("lsk_reads", 0), ("other_calls", 0), ("check_calls", 0), ("denied", 0), ("lsk_bytes", 0),
           ("lsk_tokens", 0), ("skill_tokens", 0), ("peak_context", 0), ("seconds", 0), ("wall_s", 0), ("stops", 0)]


def layer_b(out):
    runs = {}
    for f in sorted((out / "B").glob("*/*.jsonl")) if (out / "B").is_dir() else []:
        meta_f = f.parent / (f.stem + ".meta.json")
        meta = json.loads(meta_f.read_text()) if meta_f.exists() else {"label": f.parent.name, "scenario": f.stem.split("-")[0]}
        s = session(f)
        s["grade"] = grade(s, meta)
        s["wall_s"] = float(meta["seconds"]) if meta.get("seconds") else None   # the harness's clock: waits included
        s["meta"] = meta
        runs.setdefault((meta["scenario"], meta["label"]), []).append(s)
    if not runs:
        return "no sessions\n", runs
    labels = compared(lab for _, lab in runs)
    runs = {k: v for k, v in runs.items() if k[1] in labels}
    lines = []
    for scen in sorted({sc for sc, _ in runs}):
        lines.append(f"\n### {scen}\n")
        lines.append("| metric | " + " | ".join(f"{lab}: median [min-max] (n)" for lab in labels)
                     + (" | Δ median | Δ % | 95% CI of Δ (below 4 runs a side: the values) |" if len(labels) == 2 else " |"))
        lines.append("|" + "---|" * (1 + len(labels) + (3 if len(labels) == 2 else 0)))
        for key, d in METRICS:
            cols, vals = [], []
            for lab in labels:
                xs = [r[key] for r in runs.get((scen, lab), []) if r[key] is not None]
                vals.append(xs)
                cols.append(f"{fmt(med(xs), d)} [{fmt(min(xs), d) if xs else '-'}-{fmt(max(xs), d) if xs else '-'}] ({len(xs)})")
            extra = ""
            if len(labels) == 2 and vals[0] and vals[1] and min(len(vals[0]), len(vals[1])) < 4:
                m0, m1 = med(vals[0]), med(vals[1])
                extra = (f" | {m1 - m0:+,.{d}f} | {(m1 - m0) / m0 * 100:+.1f}% |" if m0 else f" | {m1 - m0:+,.{d}f} | - |") \
                    + " before " + ", ".join(fmt(x, d) for x in vals[0]) + "; after " + ", ".join(fmt(x, d) for x in vals[1]) + " |"
            elif len(labels) == 2 and vals[0] and vals[1]:
                m0, m1 = med(vals[0]), med(vals[1])
                ci = boot_ci(vals[0], vals[1])
                extra = (f" | {m1 - m0:+,.{d}f} | {(m1 - m0) / m0 * 100:+.1f}% |" if m0 else f" | {m1 - m0:+,.{d}f} | - |") \
                    + (f" {ci[0]:+,.{d}f} … {ci[1]:+,.{d}f} |" if ci else " - |")
            elif len(labels) == 2:
                extra = " | - | - | - |"
            lines.append(f"| {key} | " + " | ".join(cols) + extra)
        for part in ("tests", "sha", "match"):
            cols = []
            for lab in labels:
                gs = [r["grade"].get(part) for r in runs.get((scen, lab), []) if r["grade"].get(part)]
                if gs:
                    cols.append(", ".join(f"{k} {gs.count(k)}" for k in ("ok", "unknown", "wrong", "missing") if gs.count(k)))
                else:
                    cols.append("")
            if any(cols):
                lines.append(f"| answer: {part} | " + " | ".join(cols) + (" | | | |" if len(labels) == 2 else " |"))
    return "\n".join(lines) + "\n", runs


def report(out):
    out = Path(out)
    cal = calibration(out)
    print("# CLIENT session tokens: Lanstoke answers before and after\n")
    print("## Calibration (the real tokenizer, from cat of known files)\n")
    if cal:
        print("| label | call overhead | answer (itest) B/token | hex B/token | skill tokens | skill B/token | instrument answer B/token |")
        print("|---|---|---|---|---|---|---|")
        for lab, c in cal.items():
            b = c["bytes_per_token"]
            print(f"| {lab} | {c['overhead']} | {fmt(b['f1'], 2)} | {fmt(b['f2'], 2)} | {c['tokens']['f3']} | {fmt(b['f3'], 2)} | {fmt(b['f4'], 2)} |")
    else:
        print("no calibration sessions")
    labs = compared(cal)
    if len(labs) == 2:
        a, b = (cal[x]["tokens"] for x in labs)
        print("\nMeasured by the tokenizer (cat of the answer, less a call's overhead):\n")
        print(f"| answer | {labs[0]} tokens | {labs[1]} tokens | Δ |\n|---|---|---|---|")
        for k, name in (("f1", "03-itest"), ("f4", "05-instrument")):
            print(f"| {name} | {a[k]:,} | {b[k]:,} | {b[k] - a[k]:+,} |")
    print("\n## A: what lsk-client.sh prints (no model; run 1 of each label)\n")
    print(layer_a(out, cal))
    print("## B: headless sessions\n")
    print("total_input = fresh + cache writes + cache reads, summed over the session's API calls (what usage limits "
          "and the API-equivalent cost weigh); lsk_tokens = the context growth after each lsk-client.sh call (its answer "
          "plus the call itself), split by answer size where one message made several calls; skill_tokens the same "
          "for loading the Lanstoke skill; peak_context the largest single call.\n")
    text, runs = layer_b(out)
    print(text)
    print("## Per session\n")
    for (scen, lab), rs in sorted(runs.items()):
        for r in rs:
            print(f"- {lab} {scen} #{r['meta'].get('run')}: {fmt(r['total_input'])} in, {fmt(r['output'])} out, "
                  f"{r['turns']} turns, Lanstoke {r['lsk_calls']} ({fmt(r['lsk_bytes'])} B, {fmt(r['lsk_tokens'])} tok), "
                  f"read later {r['lsk_reads']}, other {r['other_calls']}, checks {r['check_calls']}, denied {r['denied']}, "
                  f"grade {r['grade']}" + (f", FLOODED ({r['flooded']} DeviceMonitor lines)" if r["flooded"] else "")
                  + (", ERROR" if r["is_error"] else "")
                  + ("" if r["skills_offered"] else ", Lanstoke skill NOT offered"))


def main(argv):
    if len(argv) == 3 and argv[1] == "report":
        report(argv[2])
    elif len(argv) == 3 and argv[1] == "session":
        s = session(argv[2])
        s.pop("answer", None)
        print(json.dumps(s, indent=1))
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
