# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""This CLIENT's results index (M-13), run by lsk-client.sh: one line a job whose results it pulled, in
<LSK_OUT>/index.tsv, else <dir>/.lsk/out/index.tsv for a job pulled into <dir>/.lsk/out/<job-id>/. A line is added
under index.lock (one write, once a job), and the project's results folder (<LSK_OUT>/<project>/, <dir>/.lsk/out/)
gets LATEST, a file holding the folder name of its newest job. Plain files with plain names: LSK_OUT may be on an
NTFS disk (no : ? * " < > | \\ in a name); no link is followed or made. Nothing here reaches the SERVER.

  add <out-root|-> <job-id> <folder> <project|-> <owner|-> now|job|gone <RESULT line|-> [<job word>...]
        end: now (the RESULT just came), job (the job id's start and its seconds, where the line has them); gone: as
        job, its results were not on the SERVER any more (results sync: it never asks again). Only a
        folder of the index's own shapes gets a line: <LSK_OUT>/<project>/<id> (LATEST beside it), <LSK_OUT>/<id>
        (of no project, no LATEST), <dir>/.lsk/out/<id> (LATEST beside it); another (wait pull=<dir>) none
  show <out-root|-> <owner|-> [<n>] [mine] [fail] [project=<name>]       results, read here: the newest jobs by id
        (with no LSK_OUT the index of the project folder found from here, project_root)
  plan <out-root|-> <owner|-> <LSK_PROJECT|-> <kind,...> project=|known=[<name>,...]   stdin: the rows of jobs; out:
        the ended jobs of those kinds (and that label's) the index lacks, one <job-id> TAB <folder> TAB <project> TAB
        <owner> TAB <its RESULT line> TAB <its words> a line, the oldest first; then other TAB <how many belong to
        another project's folder>. project=: each row ends in project=<name> (jobs kind=); known=: rows of a SERVER
        from before it, and the names of the projects it holds (projects), whole

An index line: end, id, verdict, secs, kind, project, owner, tests, failed, words, folder, pulled (yes, or gone: none
on the SERVER) (TAB between them; - for none). results shows a line only when each of its fields has its shape and its folder is the index's own (an index
a cloned project brought along shows nothing of another machine's). Exit 0 done, 1 a file could not be read or
written (a line says which), 2 a refusal, 3 no line added (one line says why): the index was busy for LOCK_WAIT_S,
or, with no LSK_OUT, its folder is not this user's alone (own_alone: another user's, a link). With no LSK_OUT the
project folder is the one build pulls into (project_root): results and results sync from anywhere below it."""
import fcntl
import os
import re
import stat
import sys
import time

COLUMNS = ("end", "id", "verdict", "secs", "kind", "project", "owner", "tests", "failed", "words", "folder", "pulled")
HEADER = "# lsk-client.sh results index (M-13): " + "\t".join(COLUMNS) + "\n"
JOB_ID = re.compile(r"^([0-9]{8}-[0-9]{6})-([a-z-]{1,24})-[0-9]{1,10}$")
PROJECT = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
LABEL = re.compile(r"^[A-Za-z0-9._-]{1,32}$")
ENDED = ("pass", "fail", "aborted", "died")
VERDICTS = ENDED + ("unknown",)
END = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$")
NUMBER = {"secs": re.compile(r"^[0-9]{1,7}$"), "tests": re.compile(r"^[0-9]{1,9}$"), "failed": re.compile(r"^[0-9]{1,9}$")}
UNSHOWN = re.compile("[\x00-\x1f\x7f-\x9f\u2028\u2029]")      # a TAB, a line break, a character that moves the cursor
WORDS_MAX = 120                 # characters of a job's words in its line
SHOW_N, SHOW_MAX = 10, 200      # lines results shows: by default, at most
LINE_MAX = 160                  # bytes of a line of results, its newline counted (M-1: 10 within 1,600): by its
                                # fields' shapes, the folder never cut (a project's 64 characters, the longest id)
LOCK_WAIT_S = 10                # the index's lock waited for, at most: a build's end is never held up longer
WORDS_WIDTH = 80                # a row's words in jobs, its owner= field counted, at most (lsk_job/jobio.words_owned)
# a row of jobs: <id>  <status> <peer> <words>  <summary> (lsk_job/jobs.py, jobs_list)
ROW = re.compile(r"^([0-9]{8}-[0-9]{6}-[a-z-]{1,24}-[0-9]{1,10})  (pass|fail|aborted|died) +[A-Za-z0-9._-]{1,64} +(.*)$")
NOFOLLOW = os.O_NOFOLLOW
REFUSE_LABEL = "REFUSE results mine: this session has no label (set LSK_OWNER=<label>; a Claude Code session has one)"


def plain(text, n=None):
    """text as one field of a line: no TAB, line break or cursor mover; at most n characters."""
    text = UNSHOWN.sub(" ", str(text)).strip()
    return (text[:n] if n else text) or "-"


GRADLE_ROOT = "gradlew"         # a project's folder, as lsk-client.sh push takes one (build <dir>: <dir>/.lsk/out/)


def own_alone(path, folder):
    """Whether path (a folder, or the index: folder False) may be taken: None when it is not there; False when it is a
    link, of another kind, or another user's; else True, and no one else may write it: group and other write bits
    (a umask of 002 makes them) are taken off. Where they stay (NTFS, FAT: modes do not stick) the owner is all there
    is to go by."""
    try:
        fd = os.open(path, os.O_RDONLY | NOFOLLOW | (os.O_DIRECTORY if folder else 0))
    except FileNotFoundError:
        return None
    except OSError:                                 # a link (ELOOP), a file where a folder is (ENOTDIR), unreadable
        return False
    try:
        st = os.fstat(fd)
        if st.st_uid != os.geteuid() or (stat.S_ISDIR(st.st_mode) != folder) \
                or not (folder or stat.S_ISREG(st.st_mode)):
            return False
        if st.st_mode & 0o022:
            try:
                os.fchmod(fd, stat.S_IMODE(st.st_mode) & ~0o022)
            except OSError:
                pass
        return True
    finally:
        os.close(fd)


def results_own(d):
    """<dir>/.lsk/out (d) and its .lsk: None when .lsk/out is not there, False when either is not this user's alone
    (own_alone), else True."""
    lsk = own_alone(os.path.dirname(d), True)
    return lsk if not lsk else own_alone(d, True)


def project_root(start):
    """With no LSK_OUT, the project folder whose .lsk/out/ results reads and results sync fills, and whether it was
    found: the nearest at or above start that build would put results in, by lsk-client.sh's own rule (a folder with
    gradlew: build <dir> pulls into <dir>/.lsk/out/; run <dir> <job> of no project also into <dir>/.lsk/out/), so a
    folder with gradlew, or with a .lsk/out/ of this user's alone (results_own; another's is passed over). The walk
    never goes above a repository's root (a .git there) or into ~/ (start may be ~/), and ends at /: then start, not
    found."""
    home, start = os.path.realpath(os.path.expanduser("~")), os.path.abspath(start)
    d = start
    while True:
        if d != start and os.path.realpath(d) == home:
            return start, False
        if os.path.isfile(os.path.join(d, GRADLE_ROOT)) or results_own(os.path.join(d, ".lsk", "out")):
            return d, True
        if os.path.lexists(os.path.join(d, ".git")) or os.path.dirname(d) == d:
            return start, False
        d = os.path.dirname(d)


NOT_OWN = "is not this user's alone (another user's, or a link)"


def index_dir(out_root, folder=None):
    """The folder of the index a job's line goes in: LSK_OUT, else the .lsk/out a folder sits in; else None."""
    if out_root != "-":
        return os.path.abspath(out_root)
    parent = os.path.dirname(os.path.abspath(folder)) if folder else ""
    if os.path.basename(parent) == "out" and os.path.basename(os.path.dirname(parent)) == ".lsk":
        return parent
    return None


def place(folder, d, jid, lsk_out):
    """A job's folder as the index's own: [<id>] (<index folder>/<id>) or, under LSK_OUT (lsk_out), [<project>, <id>]
    (<LSK_OUT>/<project>/<id>), relative to the index's folder d; None for any other place."""
    if not os.path.isabs(folder) or os.path.normpath(folder) != folder:
        return None
    rel = os.path.relpath(folder, d).split(os.sep)
    if rel == [jid] or (lsk_out and len(rel) == 2 and rel[1] == jid and PROJECT.match(rel[0])):
        return rel
    return None


def checked(r, d, lsk_out):
    """An index line r (a dict of COLUMNS) with its place (rel) when every field has its shape and its folder is the
    index's own (place): else None. What reaches an answer is ids, words of a few kinds, numbers and that place."""
    m = JOB_ID.match(r["id"])
    rel = place(r["folder"], d, r["id"], lsk_out) if m else None
    if rel is None or r["kind"] != m.group(2) or r["verdict"] not in VERDICTS \
            or not (r["end"] == "-" or END.match(r["end"])) \
            or any(not (r[k] == "-" or rx.match(r[k])) for k, rx in NUMBER.items()) \
            or not (r["project"] == "-" or PROJECT.match(r["project"])) or (len(rel) == 2 and rel[0] != r["project"]) \
            or not (r["owner"] == "-" or LABEL.match(r["owner"])) or UNSHOWN.search(r["words"]) \
            or r["pulled"] not in ("yes", "gone"):
        return None
    return {**r, "rel": "/".join(rel)}


def read_index(path, lsk_out):
    """The index's lines whose fields are all well formed (checked), oldest first; None when there is none. A link is
    not followed."""
    try:
        fd = os.open(path, os.O_RDONLY | NOFOLLOW)
    except FileNotFoundError:
        return None
    with os.fdopen(fd, "rb") as f:
        data = f.read()
    rows, d = [], os.path.dirname(os.path.abspath(path))
    for line in data.decode(errors="replace").split("\n"):
        f = line.split("\t")
        if not line.startswith("#") and len(f) == len(COLUMNS) and (r := checked(dict(zip(COLUMNS, f)), d, lsk_out)):
            rows.append(r)
    return rows


def parse_result(res, jid):
    """(verdict, secs, tests, failed) from a RESULT line (or wait's died: / ended: line); - for each it lacks."""
    w = res.split()
    if len(w) > 2 and w[0] == "RESULT" and w[1] == jid and w[2] in ENDED:
        verdict = w[2]
    elif res.startswith("died:"):
        verdict = "died"
    else:
        m = re.search(r"\((pass|fail|aborted) on ", res)
        verdict = m.group(1) if m else "unknown"
    def first(pattern):
        return next((m.group(1) for x in w[3:] if (m := re.fullmatch(pattern, x))), "-")
    return verdict, first(r"([0-9]{1,7})s"), first(r"tests=([0-9]{1,9})"), first(r"failed=([0-9]{1,9})")


def end_time(mode, jid, secs):
    if mode in ("job", "gone"):
        try:
            start = time.mktime(time.strptime(JOB_ID.match(jid).group(1), "%Y%m%d-%H%M%S"))
        except ValueError:                          # an id whose time is no time: its end not known
            return "-"
        if secs == "-":
            return "-"
        return time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(start + int(secs)))
    return time.strftime("%Y-%m-%dT%H:%M:%S")


def id_key(jid):
    m = JOB_ID.match(jid)
    return (m.group(1), int(jid.rsplit("-", 1)[1])) if m else ("", -1)


def add(out_root, jid, folder, project, owner, mode, res, *words):
    folder = os.path.abspath(folder)
    d = index_dir(out_root, folder)
    if d is None:
        return 0                                    # pulled elsewhere (wait pull=<dir>), with no LSK_OUT: no index
    if not JOB_ID.match(jid) or UNSHOWN.search(folder):
        print(f"results index: no job id, or a TAB or line break in its folder: {plain(folder, 200)}", file=sys.stderr)
        return 1
    rel = place(folder, d, jid, out_root != "-")
    if rel is None:
        return 0                                    # not where the index's jobs go (wait pull=<dir>): no line
    if len(rel) == 2:
        project = rel[0]                            # <LSK_OUT>/<project>/<id>: the folder names it
    elif out_root != "-":
        project = "-"                               # <LSK_OUT>/<id>: of no project's folder
    elif project == "-" or not PROJECT.match(project):
        guess = os.path.basename(os.path.dirname(os.path.dirname(d)))       # <dir>/.lsk/out/<id>: <dir>'s name
        project = guess if PROJECT.match(guess) else "-"
    if out_root == "-" and (results_own(d) is False or own_alone(os.path.join(d, "index.tsv"), False) is False):
        print(f"results index: {plain(d, 120)} {NOT_OWN}: {jid} not added", file=sys.stderr)
        return 3
    verdict, secs, tests, failed = parse_result(res, jid)
    # an env=NAME=value word keeps its name only, as the SERVER logs it (S-8): a value may be a secret
    shown = [f"env={w[4:].partition('=')[0]}=…" if w.startswith("env=") else w for w in " ".join(words).split(" ")]
    line = "\t".join((end_time(mode, jid, secs), jid, verdict, secs, JOB_ID.match(jid).group(2), project,
                      owner if LABEL.match(owner) else "-", tests, failed, plain(" ".join(shown), WORDS_MAX),
                      folder, "gone" if mode == "gone" else "yes")) + "\n"
    mask = os.umask(0o022)                          # made writable by this user alone (own_alone): 022 added to
    os.umask(mask | 0o022)                          # the umask, never one stricter loosened
    try:
        os.makedirs(d, exist_ok=True)
    finally:
        os.umask(mask)
    lock = os.open(os.path.join(d, "index.lock"), os.O_WRONLY | os.O_CREAT | NOFOLLOW, 0o644)
    try:
        # two pulls at once: each line whole, each job once. Waited for LOCK_WAIT_S at most (a lock held by a process
        # that hangs, a disk that stalls): then this job gets no line, and its pull goes on as it is
        until = time.monotonic() + LOCK_WAIT_S
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= until:
                    print(f"results index: busy for {LOCK_WAIT_S} s ({plain(d, 120)}/index.lock): {jid} not added",
                          file=sys.stderr)
                    return 3
                time.sleep(0.1)
        path = os.path.join(d, "index.tsv")
        rows = read_index(path, out_root != "-")
        if rows is None or all(r["id"] != jid for r in rows):
            fd = os.open(path, os.O_RDWR | os.O_APPEND | os.O_CREAT | NOFOLLOW, 0o644)
            try:
                size = os.fstat(fd).st_size
                # a last line without its newline (a write cut short) ends first: never glued to this one
                head = HEADER if size == 0 else "\n" if os.pread(fd, 1, size - 1) != b"\n" else ""
                os.write(fd, (head + line).encode())
            finally:
                os.close(fd)
        if mode != "gone" and (len(rel) == 2 or out_root == "-"):   # a project's results folder (<LSK_OUT>/<project>/,
                                                                    # <dir>/.lsk/out/)
            latest(folder, jid)
    finally:
        os.close(lock)
    return 0


def latest(folder, jid):
    """<project's results folder>/LATEST: the folder name of its newest job (by id), a file written whole."""
    parent = os.path.dirname(folder)
    if not os.path.isdir(folder):
        return
    path = os.path.join(parent, "LATEST")
    try:
        fd = os.open(path, os.O_RDONLY | NOFOLLOW)
        with os.fdopen(fd) as f:
            old = f.read(100).strip()
        if id_key(old) >= id_key(jid):
            return
    except (FileNotFoundError, UnicodeDecodeError):
        pass
    tmp = os.path.join(parent, f"LATEST.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | NOFOLLOW, 0o644)
    try:
        os.write(fd, f"{jid}\n".encode())
    finally:
        os.close(fd)
    os.replace(tmp, path)


def shown_path(folder):
    """A path as results names its index: from the current folder when it is under it, else from ~/, else whole."""
    cwd, home = os.getcwd(), os.path.expanduser("~")
    for base, head in ((cwd, ""), (home, "~/")):
        if base not in ("", "/") and folder.startswith(base.rstrip("/") + "/"):
            return head + os.path.relpath(folder, base)
    return folder


def show_line(r):
    """'<verdict> <secs>s [tests=N failed=M] [(gone)] <place>/': the place relative to the index (<project>/<id>/ or
    <id>/: its kind in the id), whole; (gone) before it when that folder is not there, (gone on the SERVER) when it
    never came, as the SERVER held none by then. The counts go first when the line would be over LINE_MAX: by the
    fields' shapes (checked) it then fits."""
    gone = "" if os.path.isdir(r["folder"]) and not os.path.islink(r["folder"]) else \
        " (gone on the SERVER)" if r["pulled"] == "gone" else " (gone)"
    secs = f"{r['secs']}s" if r["secs"] != "-" else "-"
    counts = "".join(f" {k}={r[k]}" for k in ("tests", "failed") if r[k] != "-")
    line = f"{r['verdict']} {secs}{counts}{gone} {r['rel']}/"
    return line if len(line.encode()) < LINE_MAX else f"{r['verdict']} {secs}{gone} {r['rel']}/"


def show(out_root, owner, *words):
    usage = f"usage: lsk-client.sh results [<n>: 1 to {SHOW_MAX}, {SHOW_N}] [mine] [fail] [project=<name>] | results sync"
    n, mine, fail, project = None, False, False, None
    for w in words:
        if re.fullmatch(r"[0-9]{1,3}", w) and n is None and 1 <= int(w) <= SHOW_MAX:
            n = int(w)
        elif w == "mine" and not mine:
            mine = True
        elif w == "fail" and not fail:
            fail = True
        elif w.startswith("project=") and project is None and PROJECT.match(w[8:]):
            project = w[8:]
        else:
            print(usage)
            return 2
    if mine and (owner == "-" or not LABEL.match(owner)):
        print(REFUSE_LABEL if owner == "-" else
              f"REFUSE not sent: LSK_OWNER={owner[:40]} is no label (1 to 32 of A-Z a-z 0-9 . _ -; empty: none)")
        return 2
    path = os.path.join(index_dir(out_root) or os.path.join(project_root(os.getcwd())[0], ".lsk", "out"), "index.tsv")
    if out_root == "-" and (results_own(os.path.dirname(path)) is False or own_alone(path, False) is False):
        print(f"results index at {shown_path(path)} not read: {shown_path(os.path.dirname(path))} or its index {NOT_OWN}")
        return 2
    rows = read_index(path, out_root != "-")
    if rows is None:
        print(f"no results index at {shown_path(path)} (a pull adds a job to it; lsk-client.sh results sync pulls the "
              f"ended jobs it lacks" + ("; with no LSK_OUT each project has its own: run it in the project's folder)"
                                        if out_root == "-" else ")"))
        return 0
    last = {r["id"]: (i, r) for i, r in enumerate(rows)}             # a job once: its last line
    # the newest job first, by its id (its start on the SERVER): never by the order of the lines, which two pulls at
    # once, or a results sync of older jobs, append in any order
    picked = [r for _, r in sorted(last.values(), key=lambda x: (id_key(x[1]["id"]), x[0]), reverse=True)
              if (not mine or r["owner"] == owner) and (not fail or r["verdict"] != "pass")
              and (project is None or r["project"] == project)][:n or SHOW_N]
    which = " mine" * mine + " fail" * fail + (f" project={project}" if project else "")
    print("\n".join(show_line(r) for r in picked) or f"no results{which} in {shown_path(path)}")
    return 0


def plan(out_root, owner, here_project, kinds, how):
    """The ended jobs of jobs' rows that the index lacks, of those kinds (and of that label, but -), the oldest
    first, each with the folder it goes in: as `run <project folder> <job>` would pull it (<LSK_OUT>/<project>/<id>,
    else <project folder>/.lsk/out/<id>, the jobs of that project and those of none). The project folder: the
    current one's (project_root); its name the project's, but LSK_PROJECT (here_project, else -). A job's project:
    its row's project= (how: project=, jobs kind=), whole; else its second word, which jobs may have cut at
    WORDS_WIDTH: then the one project of those known (how: known=<the SERVER's projects>, and this folder's) that
    starts with it, else not known (-): under LSK_OUT at its top, with no LSK_OUT none of this folder's."""
    kinds, field = kinds.split(","), how == "project="
    known = {p for p in how[6:].split(",") if PROJECT.match(p)} if how.startswith("known=") else set()
    root, found = project_root(os.getcwd())
    if out_root == "-" and not found:
        # a folder that is no project (the parent of projects, ~/): its name would file every job of no project
        print("results sync: no project here (no gradlew or .lsk/out/ here or above, up to a .git or ~): run it in "
              "the project", file=sys.stderr)
        return 2
    here_project = here_project if here_project != "-" else os.path.basename(root)
    d = index_dir(out_root) or os.path.join(root, ".lsk", "out")
    if out_root == "-" and (results_own(d) is False or own_alone(os.path.join(d, "index.tsv"), False) is False):
        print(f"results sync: {plain(shown_path(d), 120)} or its index {NOT_OWN}: nothing pulled", file=sys.stderr)
        return 2
    if UNSHOWN.search(d):
        print(f"results sync: LSK_OUT holds a TAB or a line break: {plain(d, 200)}", file=sys.stderr)
        return 2
    have = {r["id"] for r in (read_index(os.path.join(d, "index.tsv"), out_root != "-") or [])}
    todo, other = [], 0
    for line in sys.stdin.read().split("\n"):
        m = ROW.match(line)
        if not m or m.group(1) in have or JOB_ID.match(m.group(1)).group(2) not in kinds:
            continue
        rest, row_project = m.group(3), None
        if field:          # jobs kind=: the row's last field, project=<name> whole (- none); a row without it is none
            f = re.search(r"  project=(-|[A-Za-z0-9][A-Za-z0-9._-]{0,63})$", rest)
            if not f:
                continue
            row_project, rest = f.group(1), rest[:f.start()]
        words, _, summary = rest.partition("  ")
        if o := re.match(r"owner=[A-Za-z0-9._-]{1,32}(?:  |$)", summary):   # words cut just after a word: two blanks
            words, summary = f"{words} {o.group(0).strip()}", summary[o.end():]
        w, row_owner = words.split(" "), "-"
        if len(w) > 1 and re.fullmatch(r"owner=[A-Za-z0-9._-]{1,32}", w[-1]):
            row_owner, w = w[-1][6:], w[:-1]
        if owner != "-" and row_owner != owner:
            continue
        here = here_project if PROJECT.match(here_project) else None
        project = None                              # of no project (a device job's)
        if len(w) > 1 and w[0] in ("gradle", "test"):
            if field:
                project = row_project
            elif not (len(words) >= WORDS_WIDTH and len(w) == 2) and PROJECT.match(w[1]):
                project = w[1]
            else:
                # jobs cut a row's words at WORDS_WIDTH, and the project is their last word there: it may be cut. The
                # one known project that starts with it, else not known: never a guess between two
                names = {x for x in known | ({here} if here else set()) if x.startswith(w[1])}
                project = names.pop() if len(names) == 1 else "-"
        if out_root != "-":
            p = here if project is None else project
            if p is None:
                other += 1
                continue
            folder = os.path.join(d, m.group(1)) if p == "-" else os.path.join(d, p, m.group(1))
        elif project is None or (project == here and here):
            p, folder = here or "-", os.path.join(d, m.group(1))
        else:                                       # another project's, or one not known: none of this folder's
            other += 1
            continue
        todo.append((m.group(1), folder, p, row_owner, plain(f"RESULT {m.group(1)} {m.group(2)} {summary}"),
                     plain(" ".join(w))))
    for t in sorted(todo, key=lambda t: id_key(t[0])):
        print("\t".join(t))
    print(f"other\t{other}")
    return 0


def main(argv):
    try:
        if len(argv) >= 8 and argv[0] == "add" and argv[6] in ("now", "job", "gone"):
            return add(*argv[1:])
        if len(argv) >= 3 and argv[0] == "show":
            return show(*argv[1:])
        if len(argv) == 6 and argv[0] == "plan" and re.fullmatch(r"project=|known=[A-Za-z0-9._,-]*", argv[5]):
            return plan(*argv[1:])
    except OSError as e:
        print(f"results index: {e.strerror or e}: {plain(e.filename or '', 200)}", file=sys.stderr)
        return 1
    print(__doc__.split("\n\n")[1], file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
