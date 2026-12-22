#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""lsk-view.py: the live status page, one static page (lib/lsk-view.html) served on 127.0.0.1 only, behind a random
token in its URL. Two sides run it, each only when its person asks:

  SERVER (M-19), started only by server/lsk-server.sh view: what runs for every CLIENT (lsk-job state as this host's
    own user, LSK_SERVER_VIEW=1, as lsk-server.sh state runs it), this host's CPU load and memory (/proc), its disk
    (at most every 10 min), the last 20 entries of errors.log, the last 24 h of job records (jobs/*.json, read only);
    a process of its own (never lsk-server), at nice 19 and the idle I/O class (lsk-server.sh starts it so).
  CLIENT (M-18), started only by lsk-client.sh view: this CLIENT's own work, from what M-15's status line keeps in
    ~/.cache/lsk/ (state, queue), refreshed by one `lsk-client.sh statusline --refresh` per 10 s at most (state and
    queue, under the status line's own lock), `status` for the SERVER's memory every 10 min, `errors client` every
    minute, `results` (read here) every minute.

Both work only while a page is connected (a stream of server-sent events): with none connected nothing is asked or
read, and the process ends IDLE minutes after the last page closed (or after it started, when none came). It reads
only: it starts no job, AVD or adb call, and writes nothing but its own state file (port, token, pid: mode 0600).

  lsk-view.py serve server --state <file> --idle-min <m> --home <LSK_HOME> --job <lsk-job>
  lsk-view.py serve client --state <file> --idle-min <m> --client <lsk-client.sh> --cache <dir> --alias <alias>
              [--out-root <dir>]
  lsk-view.py ctl <state-file> url | status | stop | wait
  lsk-view.py ctl <state-file> show --side SERVER|CLIENT --conf <lsk.local.conf> [--open] [--yes]
"""
import sys

sys.dont_write_bytecode = True

import base64  # noqa: E402
import collections  # noqa: E402
import fcntl  # noqa: E402
import hashlib  # noqa: E402
import hmac  # noqa: E402
import html  # noqa: E402
import http.server  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import re  # noqa: E402
import secrets  # noqa: E402
import select  # noqa: E402
import shutil  # noqa: E402
import signal  # noqa: E402
import socket  # noqa: E402
import subprocess  # noqa: E402
import threading  # noqa: E402
import time  # noqa: E402
import urllib.parse  # noqa: E402
import urllib.request  # noqa: E402
from pathlib import Path  # noqa: E402

PAGE = Path(__file__).resolve().with_name("lsk-view.html")
PAGES_MAX = 8                 # streams at once (tabs): more get 503
SERVER_EVERY_S = 5            # SERVER: an update a page gets, while the load is within the cores
STATE_EVERY_S = 20            # SERVER: lsk-job state at most this often (about 0.2 s of CPU each), sooner after a change
STATE_SOON_S = 5              # ... of jobs/, emus/, queue/ or pidns/, but never sooner than this
CLIENT_EVERY_S = 10           # CLIENT: one state (statusline --refresh) at most this often
STOP_WAIT_S = 10              # view stop: how long it waits for the process to be gone
KILL_WAIT_S = 3               # at the end: how long a child has after SIGTERM before SIGKILL
CLIENT_TICK_S = 5             # CLIENT: what the status line keeps, read again this often (a local file)
DISK_EVERY_S = 600            # disk usage at most every 10 min
DAY_EVERY_S = 60              # the 24 h bars: job records read at most once a minute
LOCAL_EVERY_S = 30            # local use: one walk of /proc at most every 30 s
STATUS_EVERY_S = 600          # CLIENT: status (the SERVER's memory) at most every 10 min
ERRORS_EVERY_S = 60           # CLIENT: errors client, results: at most once a minute
TREND_S = 1800                # sparklines: the last 30 min, kept only while a page is connected
FOLD_S = 600                  # a row that ended stays this long with its verdict, then folds away
JOB_ID = re.compile(r"^[0-9]{8}-[0-9]{6}-[a-z-]{1,24}-[0-9]{1,10}$")


# ---- small helpers ------------------------------------------------------------------------------------------------

def secs(text):
    """'5m10s', '42s', '1h03m' (lsk-job's watch.span): seconds; None for anything else."""
    if not text or not re.fullmatch(r"(?:[0-9]+h)?(?:[0-9]+m)?(?:[0-9]+s)?", text):
        return None
    t = 0
    for n, u in re.findall(r"([0-9]+)([hms])", text):
        t += int(n) * {"h": 3600, "m": 60, "s": 1}[u]
    return t


def human(s):
    """Seconds as a person reads them: 42 s, 7 min, 1 h 5 min."""
    s = max(0, int(s))
    if s < 60:
        return f"{s} s"
    if s < 3600:
        return f"{s // 60} min"
    return f"{s // 3600} h {s % 3600 // 60} min" if s % 3600 >= 60 else f"{s // 3600} h"


def gb(mb):
    return f"{mb / 1024:.1f} GB"


def plain(text, n=400):
    """Printable text, at most n characters."""
    return "".join(c if c.isprintable() else " " for c in str(text))[:n]


def proc_ticks(pid):
    """A process's start time in clock ticks since boot (Linux), or None."""
    try:
        s = Path(f"/proc/{pid}/stat").read_text()
        return int(s[s.rindex(")") + 2:].split()[19])
    except (OSError, ValueError, IndexError):
        return None


def boot_id():
    try:
        return Path("/proc/sys/kernel/random/boot_id").read_text().strip()
    except OSError:
        return ""


def read_conf_key(conf, key):
    """A key's value: the environment, then lsk.local.conf (KEY=VALUE lines, never executed, the key in any case, its
    last line)."""
    if os.environ.get(key):
        return os.environ[key]
    v = ""
    try:
        for line in Path(conf).read_text(errors="replace").splitlines():
            k, eq, val = line.partition("=")
            if eq and k.strip().upper() == key:
                v = val.strip()
    except OSError:
        pass
    return v


def write_conf_key(conf, key, value):
    """KEY=value in lsk.local.conf: its lines of that key (any case) replaced by one, else one appended."""
    p = Path(os.path.realpath(conf))     # a linked lsk.local.conf stays a link: the file it names is written
    try:
        lines = p.read_text(errors="replace").splitlines()
    except FileNotFoundError:
        lines = []
    out, done = [], False
    for line in lines:
        k, eq, _ = line.partition("=")
        if eq and k.strip().upper() == key:
            if not done:
                out.append(f"{key}={value}")
                done = True
            continue
        out.append(line)
    if not done:
        out.append(f"{key}={value}")
    try:
        mode = p.stat().st_mode & 0o777
    except OSError:
        mode = 0o600
    tmp = p.with_name(p.name + f".{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)     # made with that mode, never the umask's
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w") as f:
            f.write("\n".join(out) + "\n")
        os.replace(tmp, p)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


# ---- the state file (port, token, pid) and ctl ----------------------------------------------------------------------

def read_state(path):
    """The running viewer's record, or None: a live process, the one recorded (its start ticks, this boot), whose
    command line runs this script. Never a pid the system gave another process since."""
    try:
        d = json.loads(Path(path).read_text())
        pid = int(d["pid"])
    except (OSError, ValueError, KeyError, TypeError):
        return None
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return None
    except PermissionError:
        return None
    if Path("/proc").is_dir():
        if d.get("boot") != boot_id() or proc_ticks(pid) != d.get("ticks"):
            return None
        try:
            cmd = Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0")
        except OSError:
            return None
    else:
        r = subprocess.run(["ps", "-o", "command=", "-p", str(pid)], capture_output=True, text=True)
        cmd = [w.encode() for w in r.stdout.split()]
    if not any(w.endswith(b"lsk-view.py") for w in cmd) or str(path).encode() not in cmd:
        return None
    return d


def url_of(d):
    return f"http://127.0.0.1:{d['port']}/?t={d['token']}"


def ctl(argv):
    if len(argv) < 2:
        print(__doc__.strip().splitlines()[-1])
        return 2
    path, what, rest = argv[0], argv[1], argv[2:]
    d = read_state(path)
    if what == "url":
        if not d:
            return 1
        print(url_of(d))
        return 0
    if what == "wait":                       # after a start: the new viewer's URL once it listens (at most 5 s)
        for _ in range(50):
            d = read_state(path)
            if d:
                print(url_of(d))
                return 0
            time.sleep(0.1)
        return 1
    if what == "status":
        if not d:
            print("view: not running")
            return 0
        pages = "?"
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{d['port']}/stats?t={d['token']}", timeout=3) as r:
                pages = json.loads(r.read())["pages"]
        except (OSError, ValueError, KeyError):
            pass
        idle = d.get("idle_min", 30)
        print(f"view: running, pid {d['pid']}, since {time.strftime('%H:%M', time.localtime(d.get('started', 0)))}, "
              f"{pages} page{'' if pages == 1 else 's'} connected, on 127.0.0.1:{d['port']} only; it ends {idle:g} min "
              "after the last page closes (view url: its address)")
        return 0
    if what == "stop":
        if not d:
            print("view: not running")
            return 0
        pid = int(d["pid"])
        try:
            if hasattr(os, "pidfd_open"):
                fd = os.pidfd_open(pid)
                try:
                    if proc_ticks(pid) != d.get("ticks"):      # read again with the pidfd held
                        print("view: not running")
                        return 0
                    signal.pidfd_send_signal(fd, signal.SIGTERM)
                finally:
                    os.close(fd)
            else:
                os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            print("view: not running")
            return 0
        end = time.monotonic() + STOP_WAIT_S        # gone, not only asked: view right after it starts a new one
        while time.monotonic() < end:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                break
            if proc_ticks(pid) not in (None, d.get("ticks")):        # the pid now names another process
                break
            time.sleep(0.05)
        else:
            print(f"view: asked to stop, still running after {STOP_WAIT_S} s (pid {pid})")
            return 1
        print("view: stopped")
        return 0
    if what == "show":
        return show(d, rest, path)
    print(f"usage: lsk-view.py ctl <state-file> url|status|stop|wait|show ... (not {what[:40]})")
    return 2


def open_file(state_path, url):
    """<state>.open.html, mode 0600, made anew: a page that goes on to url at once (no referrer); its path."""
    path = str(state_path) + ".open.html"
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    esc = html.escape(url, quote=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    with os.fdopen(fd, "w") as f:
        f.write('<!DOCTYPE html><meta charset="utf-8"><meta name="referrer" content="no-referrer">'
                f'<meta http-equiv="refresh" content="0;url={esc}"><title>Lanstoke</title>'
                f'<a href="{esc}">Open the live view</a>\n')
    return path


def opener():
    """The command that opens a URL in this machine's browser: xdg-open (Linux), open (macOS), or None."""
    for c in ("xdg-open", "open"):
        if shutil.which(c):
            return c
    return None


def show(d, args, state_path):
    """view [--open [--yes]]: one line with the URL. Opened only after a yes: at a terminal the question, Enter alone
    meaning Not now; with no terminal only with --yes (a person asked first); never with LSK_VIEW_OPEN=never."""
    side, conf, want, yes = "CLIENT", "", False, False
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--side" and i + 1 < len(args):
            side, i = args[i + 1], i + 2
        elif a == "--conf" and i + 1 < len(args):
            conf, i = args[i + 1], i + 2
        elif a == "--open":
            want, i = True, i + 1
        elif a == "--yes":
            yes, i = True, i + 1
        else:
            print(f"usage: view [--open [--yes]] (not {a[:40]})")
            return 2
    if not d:
        print("view: not running")
        return 1
    url = url_of(d)
    if yes and not want:
        print(f"view {url} (not opened: --yes goes with --open)")
        return 2
    if not want:
        print(f"view {url} (not opened)")
        return 0
    if read_conf_key(conf, "LSK_VIEW_OPEN").lower() == "never":
        print(f"view {url} (not opened: LSK_VIEW_OPEN=never)")
        return 0
    if not yes:
        try:                              # the terminal of the person who typed it (as the installers ask), if any
            tin, tout = open("/dev/tty"), open("/dev/tty", "w")
        except OSError:
            print(f"view {url} (not opened)")
            print("REFUSE view --open: no terminal to ask at: ask the person first, then: view --open --yes")
            return 2
        with tin, tout:
            tout.write("Open the live view in the browser? [y/N/Not now] ")
            tout.flush()
            answer = tin.readline().strip().lower()
        if answer in ("n", "no"):
            try:
                write_conf_key(conf, "LSK_VIEW_OPEN", "never")
                print(f"view {url} (not opened; from now on never: LSK_VIEW_OPEN=never in {conf}, the URL still prints)")
            except OSError as e:
                print(f"view {url} (not opened; LSK_VIEW_OPEN=never not written to {conf}: {e.strerror})")
            return 0
        if answer not in ("y", "yes"):
            print(f"view {url} (not opened: not now; view --open asks again)")
            return 0
    cmd = opener()
    if not cmd:
        print(f"view {url} (not opened: no xdg-open or open on this {side})")
        return 1
    # the browser gets a file of this user's alone that leads to the URL: the token never stands in a command line,
    # where every account of this machine reads it (ps)
    try:
        target = open_file(state_path, url)
    except OSError as e:
        print(f"view {url} (not opened: {e.strerror})")
        return 1
    try:
        subprocess.Popen([cmd, target], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True)
    except OSError as e:
        print(f"view {url} (not opened: {cmd}: {e.strerror})")
        return 1
    print(f"view {url} (opened in the browser)")
    return 0


# ---- the programs it runs: each in a process group of its own, ended with the page ------------------------------------

CHILDREN = set()
CHILD_LOCK = threading.Lock()


def run_child(argv, timeout, env=None):
    """argv to its end (at most timeout s, then its group killed): a CompletedProcess. Known to kill_children."""
    p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                         env=env, start_new_session=True)
    with CHILD_LOCK:
        CHILDREN.add(p)
    try:
        try:
            out, err = p.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            killpg(p, signal.SIGKILL)
            p.communicate()
            raise
        return subprocess.CompletedProcess(argv, p.returncode, out, err)
    finally:
        with CHILD_LOCK:
            CHILDREN.discard(p)


def killpg(p, sig):
    try:
        os.killpg(p.pid, sig)
    except (ProcessLookupError, PermissionError):
        pass


def reap(child):
    """Waits for a child started on its own, then forgets it."""
    child.wait()
    with CHILD_LOCK:
        CHILDREN.discard(child)


def kill_children(bound=KILL_WAIT_S):
    """At the page's end: SIGTERM to each running child's group, SIGKILL to what is left after bound seconds."""
    with CHILD_LOCK:
        kids = list(CHILDREN)
    for p in kids:
        killpg(p, signal.SIGTERM)
    end = time.monotonic() + bound
    for p in kids:
        try:
            p.wait(timeout=max(0.0, end - time.monotonic()))
        except subprocess.TimeoutExpired:
            killpg(p, signal.SIGKILL)


def known_only_env():
    """The page's own lsk-client.sh calls try only the address this CLIENT knows, as the status line's refresh does:
    never mDNS or a scan of the network from a page left open."""
    return {**os.environ, "LSK_ADDR_KNOWN_ONLY": "1"}


# ---- the hub: pages connected, the latest snapshot --------------------------------------------------------------------

class Hub:
    def __init__(self):
        self.cond = threading.Condition()
        self.pages = 0
        self.snap, self.snap_t, self.ver = b"", 0.0, 0
        self.last_page = time.monotonic()     # when the last page closed (or the start)
        self.stop = False
        self.counts = collections.Counter()   # what it asked: state, status, errors, results, log (/stats, tests)
        self.wake = False

    def join(self):
        with self.cond:
            if self.pages >= PAGES_MAX:
                return False
            self.pages += 1
            self.cond.notify_all()
            return True

    def leave(self):
        with self.cond:
            self.pages -= 1
            if self.pages == 0:
                self.last_page = time.monotonic()
            self.cond.notify_all()

    def publish(self, snap):
        with self.cond:
            self.snap, self.snap_t = json.dumps(snap, separators=(",", ":")).encode(), time.monotonic()
            self.ver += 1
            self.cond.notify_all()

    def nap(self, s):
        """Sleep s seconds, or until the stop."""
        with self.cond:
            self.cond.wait_for(lambda: self.stop, timeout=s)


# ---- the SERVER's view ------------------------------------------------------------------------------------------------

JOB_LINE = re.compile(r"^job (?P<id>[0-9]{8}-[0-9]{6}-[a-z-]{1,24}-[0-9]{1,10})(?: client=(?P<client>\S+))?"
                      r"(?: project=(?P<project>\S+))? (?P<rest>.*)$")
RUNNING = re.compile(r"^running, (?P<tok>[a-z]+), started (?P<el>[0-9hms]+) ago"
                     r"(?:, about (?P<left>[0-9hms]+) left \(usually (?P<usual>[0-9hms]+)[^)]*\)"
                     r"|, (?P<over>[0-9hms]+) past its usual (?P<usual2>[0-9hms]+) \([^)]*\))?"
                     r": (?P<words>[^;]*)(?:; (?P<text>.*))?$")
ENDED = re.compile(r"^(?P<status>[a-z]+) (?P<took>[0-9hms]+), ended (?P<ago>[0-9hms]+) ago: (?P<words>[^;]*)"
                   r"(?:; (?P<summary>.*))?$")
DIED = re.compile(r"^died: (?P<words>[^;]*)(?:; (?P<text>.*))?$")
AVD_LINE = re.compile(r"^avd (?P<avd>\S+) (?P<what>running|booting) as (?P<serial>\S+) for (?P<peer>[^ :]+)"
                      r"(?: owner=(?P<owner>[^ :]+))?: (?P<rest>.*)$")
BOX_SERVER = re.compile(r"^box (?P<peer>\S+) running(?: owner=(?P<owner>[^ ,]+))?(?:, (?P<how>building|idle (?P<idle>[0-9hms]+)))?$")
BOX_CLIENT = re.compile(r"^box: (?P<how>running|stopped)(?P<rest>.*)$")
QUEUE_LINE = re.compile(r"^queue (?P<kind>gradle|emus) (?P<n>[0-9]+)/(?P<of>[0-9]+): (?P<rest>.*)$")
RESERVED = re.compile(r"^reserved (?P<span>[0-9]{2}:[0-9]{2}-[0-9]{2}:[0-9]{2})(?: emus=(?P<emus>[0-9]+))? (?P<id>r[0-9]+) "
                      r"(?:CLIENT (?P<peer>\S+)|(?P<who>[a-z][a-z ']*?))(?: owner=(?P<owner>\S+))?(?: note=(?P<note>\S+))?"
                      r": (?P<state>.*)$")
OTHERS = re.compile(r"^other CLIENTs: (?P<jobs>[0-9]+) jobs? running, (?P<avds>[0-9]+) AVDs? running, "
                    r"(?P<boxes>[0-9]+) box(?:es)? running")
KINDS = {"gradle": "Build", "test": "Tests", "instrument": "Tests", "orchestrate": "Tests", "avd-start": "AVD start",
         "avd-wipe": "AVD wipe", "avd-uninstall": "AVD uninstall", "avd-create": "AVD create", "sdk-install": "SDK install",
         "screenshot": "Screenshot", "ui-dump": "UI dump", "logcat": "Logcat", "shell": "Shell", "pull": "Pull"}


def kind_of(jid):
    m = re.match(r"^[0-9]{8}-[0-9]{6}-([a-z-]{1,24})-[0-9]+$", jid)
    k = m.group(1) if m else "?"
    return KINDS.get(k, k.capitalize())


def name_of(words):
    """A job's words as its row names it: the project, then the rest; its job word and label left out."""
    w = [x for x in words.split() if not x.startswith("owner=")]
    w = w[1:] if w else w
    if w and w[0] in ("start", "create", "wipe", "uninstall", "install") and len(w) > 1:
        return " · ".join([w[1], " ".join([w[0]] + w[2:])]).strip(" ·")
    return " · ".join(x for x in [w[0] if w else "", " ".join(w[1:])] if x) or "?"


def owner_of(words):
    m = re.search(r"(?:^| )owner=([A-Za-z0-9._-]{1,32})(?: |$)", words)
    return m.group(1) if m else ""


def in_line(text):
    m = re.search(r"pos=([0-9]+)/([0-9]+) waits=([a-z]+)", text or "")
    if not m:
        return ""
    what = "a build slot" if m.group(3) == "gradle" else "an AVD slot" if m.group(3) == "emus" else m.group(3)
    return f"{m.group(1)} of {m.group(2)} in line for {what}"


def job_row(line, drift, key_prefix=""):
    """A job's line of state as a row (None: not a job line); drift: seconds since state answered."""
    m = JOB_LINE.match(line)
    if not m:
        return None
    jid, rest = m.group("id"), m.group("rest")
    row = {"key": key_prefix + jid, "kind": kind_of(jid), "detail": line, "log": jid, "p": None, "owner": "",
           "client": m.group("client") or "", "final": False}
    if r := RUNNING.match(rest):
        words, text, tok = r.group("words"), r.group("text") or "", r.group("tok")
        el = (secs(r.group("el")) or 0) + drift
        row.update(name=name_of(words), owner=owner_of(words))
        word, st = {"moving": ("Running", "run"), "waiting": ("Waiting", "wait"), "quiet": ("Quiet", "stop"),
                    "starved": ("Starved", "stop"), "unknown": ("Unknown", "wait")}.get(tok, (tok.capitalize(), "wait"))
        row.update(word=word, st=st, tok=tok)
        t = human(el)
        usual = secs(r.group("usual") or r.group("usual2") or "")
        if r.group("left") is not None:
            left = max(0, (secs(r.group("left")) or 0) - drift)
            t += f", about {human(left)} left"
            if usual:
                row["p"] = max(0.0, min(0.99, 1 - left / usual))
        elif r.group("over") is not None:
            t += f", {human((secs(r.group('over')) or 0) + drift)} past its usual {human(usual or 0)}"
            row["p"] = 0.99
        if tm := re.search(r"\btests=([0-9]+)/([0-9]+) failed=([0-9]+)", text):
            done, total, failed = map(int, tm.groups())
            row["p"] = min(1.0, done / total) if total else row["p"]
            row["name"] += f" · {done} of {total} tests" + (f", {failed} failed" if failed else "")
        if tok == "waiting" and (q := in_line(text)):
            row["name"] += f" · {q}"
        elif tok == "quiet" and (qm := re.search(r"quiet ([0-9hms]+)", text)):
            row["name"] += f" · quiet {human((secs(qm.group(1)) or 0) + drift)}"
            row["quiet_s"] = (secs(qm.group(1)) or 0) + drift
        row["time"] = t
        return row
    if r := ENDED.match(rest):
        status, words = r.group("status"), r.group("words")
        ago = (secs(r.group("ago")) or 0) + drift
        word, st = {"pass": ("Done", "done"), "fail": ("Failed", "fail"), "aborted": ("Aborted", "fail")}.get(
            status, (status.capitalize(), "fail"))
        summary = r.group("summary") or ""
        row.update(name=name_of(words) + (f" · {plain(summary, 80)}" if st == "fail" and summary else ""),
                   owner=owner_of(words), word=word, st=st, final=True, ago=ago,
                   time=f"ended {human(ago)} ago, took {human(secs(r.group('took')) or 0)}")
        return row
    if r := DIED.match(rest):
        row.update(name=name_of(r.group("words")), owner=owner_of(r.group("words")), word="Died", st="fail", final=True,
                   ago=0, time="ended without a verdict")
        return row
    row.update(name=plain(rest, 120), word="?", st="wait", time="")
    return row


def avd_row(line, drift):
    m = AVD_LINE.match(line)
    if not m:
        return None
    rest = m.group("rest")
    row = {"key": f"avd:{m.group('avd')}", "kind": "AVD", "detail": line, "log": None, "p": None,
           "owner": m.group("owner") or "", "client": m.group("peer"), "final": False}
    if m.group("what") == "booting":
        stage = re.search(r"stage=(\S+)", rest)
        t = re.search(r" t=([0-9]+)s", rest)
        row.update(word="Booting", st="run", name=f"{m.group('avd')} · {stage.group(1) if stage else 'booting'}",
                   time=f"booting for {human(int(t.group(1)) + drift)}" if t else "booting",
                   unauthorized=bool(stage and stage.group(1) == "adb-unauthorized"))
        return row
    up = re.search(r"up ([0-9hms]+)", rest)
    used = re.search(r"used ([0-9hms]+) ago", rest)
    stops = re.search(r"stops-in=([0-9]+)m", rest)
    idle = (secs(used.group(1)) or 0) + drift if used else None
    if "stops-in=after-build" in rest:
        row.update(word="In use", st="run", name=f"{m.group('avd')} · in use by a build")
    elif stops:
        left = max(0, int(stops.group(1)) * 60 - drift)
        row.update(word=f"Stops in {human(left)}", st="stop",
                   name=f"{m.group('avd')} · idle {human(idle)}" if idle is not None else m.group("avd"))
    else:
        row.update(word="Running", st="run", name=m.group("avd"))
    row["time"] = f"up {human((secs(up.group(1)) or 0) + drift)}" if up else ""
    return row


def window_row(m, peer):
    return {"key": f"win:{m.group('id')}", "kind": "AVD window", "st": "wait", "word": "Reserved", "p": None,
            "name": f"{m.group('span')}" + (f", {m.group('emus')} AVDs" if m.group("emus") else "")
                    + f" · {plain(m.group('state'), 100)}", "owner": m.group("owner") or "", "client": peer,
            "time": "", "detail": m.group(0), "log": None, "final": False}


def parse_state(lines, drift, server=True):
    """state's lines: rows by CLIENT, the boxes, the slots, how many wait, other CLIENTs' counts (a CLIENT's), the
    lines cut (more:)."""
    out = {"rows": [], "boxes": {}, "slots": {}, "waiting": 0, "others": None, "more": 0}
    for line in lines:
        if line.startswith("job "):
            if row := job_row(line, drift):
                out["rows"].append(row)
        elif line.startswith("avd "):
            if row := avd_row(line, drift):
                out["rows"].append(row)
        elif m := BOX_SERVER.match(line):
            out["boxes"][m.group("peer")] = ("building" if m.group("how") == "building" else
                                             f"warm, idle {human(secs(m.group('idle')) or 0)}" if m.group("idle") else "warm")
        elif m := BOX_CLIENT.match(line):
            stops = re.search(r"stops-in=([0-9]+)m", m.group("rest"))
            last = re.search(r"last used by owner=([A-Za-z0-9._-]+)", m.group("rest"))
            out["boxes"][""] = ("stopped (the next build starts it)" if m.group("how") == "stopped" else
                                "warm" + (f", stops in {human(int(stops.group(1)) * 60)}" if stops else "")
                                + (f", last used by {last.group(1)}" if last else ""))
        elif m := QUEUE_LINE.match(line):
            out["slots"][m.group("kind")] = f"{m.group('n')}/{m.group('of')}"
            if w := re.search(r"waiting ([0-9]+)", m.group("rest")):
                out["waiting"] += int(w.group(1))
        elif m := RESERVED.match(line):
            out["rows"].append(window_row(m, m.group("peer") or ""))
        elif m := OTHERS.match(line):
            out["others"] = {k: int(m.group(k)) for k in ("jobs", "avds", "boxes")}
        elif line.startswith("cursor: ") and "; " in line:
            field = line.split("; ", 1)[1]
            for w in re.finditer(r"reserved (?P<span>[0-9]{2}:[0-9]{2}-[0-9]{2}:[0-9]{2})(?: emus=(?P<emus>[0-9]+))? "
                                 r"(?P<id>r[0-9]+) yours(?: owner=(?P<owner>[A-Za-z0-9._-]+))?(?P<state>)", field):
                out["rows"].append(window_row(w, ""))
        elif m := re.match(r"^more: \+([0-9]+) lines", line):
            out["more"] = int(m.group(1))
    return out


def count_words(n, one, many=None):
    return f"{n} {one if n == 1 else many or one + 's'}"


def busy_text(builds, avds, queued, last=", "):
    """'1 build, 2 AVDs, 1 queued' (last: the joiner before the last part, ' and ' on a CLIENT's page)."""
    parts = [count_words(builds, "build")] if builds else []
    parts += [count_words(avds, "AVD")] if avds else []
    parts += [f"{queued} queued"] if queued else []
    return last.join([", ".join(parts[:-1]), parts[-1]]) if len(parts) > 1 else "".join(parts)


def visible(rows, now_fold=FOLD_S):
    """Rows that run, and those that ended within FOLD_S (their verdict): newest first by kind of state."""
    return [r for r in rows if not r.get("final") or r.get("ago", 0) <= now_fold]


def mem_info():
    m = {}
    try:
        for line in Path("/proc/meminfo").read_text().splitlines():
            k, _, v = line.partition(":")
            m[k] = int(v.split()[0]) // 1024
    except (OSError, ValueError, IndexError):
        pass
    return m.get("MemTotal", 0), m.get("MemAvailable", 0)


def load1():
    try:
        return float(Path("/proc/loadavg").read_text().split()[0])
    except (OSError, ValueError, IndexError):
        return 0.0


ERR_ENTRY = re.compile(r"^([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}) (lsk-job|lsk-server|lsk-ssh-gate) "
                       r"([A-Z]{2,12}):? (.*)$")


def error_entries(data, n):
    """The last n entries of errors.log's bytes, newest first: (key, time, kind word, class, one line, full text)."""
    entries = []
    for raw in data.decode(errors="replace").split("\n"):
        if m := ERR_ENTRY.match(raw):
            entries.append([m, [raw]])
        elif entries and raw.startswith(" ") and len(entries[-1][1]) < 40:
            entries[-1][1].append(raw)
    out = []
    for m, full in entries[-n:][::-1]:
        when, prog, kind, rest = m.groups()
        peer = re.search(r"peer='?([A-Za-z0-9._-]{1,64})'?", rest)
        words = re.search(r"(?:job|request)=(['\"])(.*?)\1: ", rest)
        msg = rest[words.end():] if words else rest.split(": ", 1)[-1]
        who = peer.group(1) if peer else prog
        word, cls = (("Failed", "fail") if kind == "FAIL" else ("Refused", "ref") if kind in ("REFUSE", "DENY")
                     else (kind.capitalize(), "fail"))
        shown = " ".join(w for w in words.group(2).split() if not w.startswith("owner=")) if words else ""
        text = f"{who} · {plain(shown, 80) + ' | ' if shown else ''}{plain(msg.split(' | ')[0], 160)}"
        out.append({"key": hashlib.sha1("\n".join(full).encode()).hexdigest()[:12], "t": when[11:16],
                    "day": when[5:10], "k": word, "cls": cls, "text": text, "full": plain("\n".join(full), 6000)
                    .replace("\x00", "")})
    return out



class ServerView:
    """M-19: what runs for every CLIENT, as this host's own user sees it."""

    def __init__(self, hub, home, job, idle_min):
        self.hub, self.home, self.job, self.idle_min = hub, Path(home), job, idle_min
        self.cpus = os.cpu_count() or 1
        self.trend = collections.deque()          # (wall time, 1-min load, memory available MB)
        self.trend_from = None
        self.disk, self.disk_t = None, -1e9
        self.state_t, self.state_lines, self.state_err, self.dirs = -1e9, [], "", None
        self.day_t, self.day = -1e9, []
        self.err_sig, self.errors = None, []
        self.local_t, self.local = -1e9, ""
        self.load = 0.0

    def period(self):
        return SERVER_EVERY_S * (1 if self.load <= self.cpus else 3 if self.load <= 2 * self.cpus else 6)

    def dir_marks(self):
        out = []
        for d in ("jobs", "emus", "queue", "queue/gradle", "queue/emus", "queue/reservations", "pidns"):
            try:
                out.append((self.home / d).stat().st_mtime_ns)
            except OSError:
                out.append(0)
        return out

    def run_state(self, now):
        env = {k: v for k, v in os.environ.items() if k != "LSK_WHO"}
        env.update(LSK_PEER="local", LSK_SERVER_VIEW="1")
        self.hub.counts["state"] += 1
        try:
            r = run_child([self.job, "state"], 30, env)
            self.state_lines = r.stdout.splitlines()
            self.state_err = "" if r.returncode == 0 else plain(((r.stdout + r.stderr).strip().splitlines()[-1:] or
                                                                [f"exit {r.returncode}"])[0], 200)
        except (OSError, subprocess.SubprocessError) as e:
            self.state_err = f"lsk-job state: {type(e).__name__}"
        self.state_t = now

    def read_day(self, wall):
        """jobs/*.json of the last 24 h, read only: per CLIENT its jobs by the hour they ended, passed and failed, and
        its builds' average time."""
        per = {}
        start_hour = int(wall // 3600) * 3600 - 23 * 3600
        try:
            files = list(os.scandir(self.home / "jobs"))
        except OSError:
            files = []
        for e in files:
            if not e.name.endswith(".json"):
                continue
            try:
                if e.stat(follow_symlinks=False).st_mtime < start_hour or not e.is_file(follow_symlinks=False):
                    continue
                with open(e.path, "rb") as f:
                    d = json.loads(f.read(256 * 1024))
            except (OSError, ValueError):
                continue
            if not isinstance(d, dict) or d.get("status") not in ("pass", "fail", "aborted"):
                continue
            end, start, peer = d.get("end"), d.get("start"), d.get("peer")
            if not isinstance(end, (int, float)) or end < start_hour or not isinstance(peer, str):
                continue
            p = per.setdefault(peer, {"hours": [[0, 0] for _ in range(24)], "pass": 0, "fail": 0, "build_s": []})
            h = min(23, max(0, int((end - start_hour) // 3600)))
            ok = d["status"] == "pass"
            p["hours"][h][0 if ok else 1] += 1
            p["pass" if ok else "fail"] += 1
            if ok and str(d.get("id", "")).split("-")[2:3] == ["gradle"] and isinstance(start, (int, float)):
                p["build_s"].append(end - start)
        out = []
        for peer in sorted(per, key=lambda x: (x != "local", x)):
            p = per[peer]
            n = p["pass"] + p["fail"]
            avg = sum(p["build_s"]) / len(p["build_s"]) if p["build_s"] else None
            labels = [f"{time.strftime('%H:00', time.localtime(start_hour + i * 3600))}: {a} passed, {b} failed"
                      for i, (a, b) in enumerate(p["hours"])]
            out.append({"key": peer, "name": "this SERVER's user" if peer == "local" else peer,
                        "line": f"{count_words(n, 'job')} · {p['pass']} passed · {p['fail']} failed",
                        "note": f"build {human(avg)} on average" if avg is not None else "no build passed",
                        "hours": p["hours"], "labels": labels,
                        "from": time.strftime("%H:00", time.localtime(start_hour)) + " yesterday"})
        self.day = out

    def read_errors(self):
        f = self.home / "logs" / "errors.log"
        try:
            st = f.stat()
        except OSError:
            self.errors, self.err_sig = [], None
            return
        sig = (st.st_ino, st.st_size, st.st_mtime_ns)
        if sig == self.err_sig:
            return
        self.err_sig = sig
        try:
            with open(f, "rb") as fh:
                fh.seek(max(0, st.st_size - 256 * 1024))
                data = fh.read(256 * 1024)
        except OSError:
            return
        if st.st_size > 256 * 1024 and b"\n" in data:
            data = data[data.index(b"\n") + 1:]
        self.errors = error_entries(data, 20)

    def read_local(self):
        """This host's own use, seen by process name in /proc (at most every 30 s): emulators (qemu-system) and Gradle
        wrappers in this host's PID namespace that Lanstoke did not start (not an AVD it recorded, nor a child of one;
        not a build in its workspaces). A look for the page only: lsk-job decides local use its own way."""
        try:
            own_ns = os.readlink("/proc/self/ns/pid")
        except OSError:
            self.local = ""
            return
        recorded = set()
        for f in (self.home / "emus").glob("*.json"):
            try:
                pid = json.loads(f.read_text()).get("pid")
                if isinstance(pid, int):
                    recorded.add(pid)
            except (OSError, ValueError, AttributeError):
                pass
        ws = str(self.home / "ws") + "/"
        avds = builds = 0
        parents = {}
        for p in os.scandir("/proc"):
            if not p.name.isdigit():
                continue
            try:
                comm = Path(p.path, "comm").read_text().strip()
                if not (comm.startswith("qemu-system") or comm == "java"):
                    continue
                if os.readlink(f"{p.path}/ns/pid") != own_ns:
                    continue
                if comm == "java":
                    cmd = Path(p.path, "cmdline").read_bytes()
                    if b"org.gradle.appname=gradle" not in cmd or os.readlink(f"{p.path}/cwd").startswith(ws):
                        continue
                    builds += 1
                    continue
                pid, ancestors = int(p.name), set()
                cur = pid
                for _ in range(12):
                    if cur in parents:
                        ppid = parents[cur]
                    else:
                        s = Path(f"/proc/{cur}/stat").read_text()
                        ppid = parents[cur] = int(s[s.rindex(")") + 2:].split()[1])
                    ancestors.add(cur)
                    if ppid <= 1:
                        break
                    cur = ppid
                if not ancestors & recorded:
                    avds += 1
            except (OSError, ValueError, IndexError):
                continue
        self.local = (f"Your own use here: {count_words(avds, 'AVD') if avds else 'no AVD'}, "
                      f"{count_words(builds, 'build') if builds else 'no build'} (seen by process name every 30 s)")

    def server_pid(self):
        try:
            pid = int((self.home / "server.pid").read_text().split()[0])
            if any(w.endswith(b"lsk-server.py") for w in Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0")):
                return pid
        except (OSError, ValueError, IndexError):
            pass
        return None

    def collect(self):
        now, wall = time.monotonic(), time.time()
        self.load = load1()
        total, avail = mem_info()
        self.trend.append((wall, round(self.load, 2), avail))
        while self.trend and self.trend[0][0] < wall - TREND_S:
            self.trend.popleft()
        if self.trend_from is None:
            self.trend_from = wall
        if now - self.disk_t >= DISK_EVERY_S:
            try:
                self.disk = shutil.disk_usage(self.home if self.home.exists() else self.home.parent)
            except OSError:
                self.disk = None
            self.disk_t = now
        marks = self.dir_marks()
        slow = 3 if self.load > self.cpus else 1
        if now - self.state_t >= STATE_EVERY_S * slow or (marks != self.dirs and now - self.state_t >= STATE_SOON_S):
            self.run_state(now)
            self.dirs = marks
        if now - self.day_t >= DAY_EVERY_S:
            self.read_day(wall)
            self.day_t = now
        self.read_errors()
        if now - self.local_t >= LOCAL_EVERY_S:
            self.read_local()
            self.local_t = now
        st = parse_state(self.state_lines, now - self.state_t)
        rows = visible(st["rows"])
        running = [r for r in rows if not r["final"]]
        builds = sum(1 for r in running if r["kind"] in ("Build", "Tests") and r["st"] != "wait")
        avds = sum(1 for r in running if r["kind"] == "AVD")
        queued = max(st["waiting"], sum(1 for r in running if r.get("tok") == "waiting"))
        alerts = []
        spid = self.server_pid()
        up = None
        if spid is None:
            alerts.append({"b": "lsk-server is not running:", "t": "CLIENTs get DOWN; jobs already running go on "
                                                               "(server/lsk-server.sh start)."})
        else:
            t = proc_ticks(spid)
            try:
                up = time.clock_gettime(time.CLOCK_BOOTTIME) - t / os.sysconf("SC_CLK_TCK") if t is not None else None
            except (OSError, ValueError):
                up = None
            if up is not None and up < 300:
                # said, but not the headline: a start by its user is no alarm, a restart nobody asked for is worth a look
                alerts.append({"b": "lsk-server started", "t": f"{human(up)} ago (a start or a restart; its log: "
                                                              "~/lsk/logs/server.log).", "info": True})
        for r in running:
            if r.get("tok") in ("quiet", "starved"):
                alerts.append({"b": f"{r['kind']} {r['word'].lower()}:", "t": f"{r['client'] or '?'} · {r['name']}"})
            if r.get("unauthorized"):
                alerts.append({"b": "AVD not authorised:", "t": f"{r['client']} · {r['name']} (adb does not trust it yet)"})
        if total and (avail < 2048 or avail < total * 0.1):
            alerts.append({"b": "Memory low:", "t": f"{gb(avail)} available of {gb(total)}; a new AVD may wait in line."})
        if self.disk and (self.disk.free < 10 * 2**30 or self.disk.free < self.disk.total * 0.05):
            alerts.append({"b": "Disk nearly full:", "t": f"{self.disk.free / 2**30:.0f} GB free of "
                                                          f"{self.disk.total / 2**30:.0f} GB under {self.home}."})
        if self.state_err:
            alerts.append({"b": "state did not answer:", "t": self.state_err})
        word = busy_text(builds, avds, queued)
        loud = [x for x in alerts if not x.get("info")]
        head = ({"tone": "alert", "lead": "Alert:", "word": loud[0]["b"].rstrip(":")} if loud else
                {"tone": "busy", "lead": "Busy:", "word": word} if word else {"tone": "free", "lead": "", "word": "Free"})
        groups = {}
        for r in rows:
            groups.setdefault(r["client"] or "?", []).append(r)
        for peer in st["boxes"]:
            groups.setdefault(peer, [])
        out_groups = []
        for peer in sorted(groups, key=lambda x: (x != "local", x)):
            rs = groups[peer]
            n_run = sum(1 for r in rs if not r["final"])
            projects = sorted({m.group("project") for r in rs if r.get("log") and
                               (m := JOB_LINE.match(r["detail"])) and m.group("project")})
            sub = [f"project{'s' if len(projects) > 1 else ''} {', '.join(projects)}"] if projects else []
            sub.append(f"{count_words(len(rs), 'item')}, {n_run} running")
            if peer in st["boxes"]:
                sub.append(f"box {st['boxes'][peer]}")
            out_groups.append({"key": peer, "name": "this SERVER's user" if peer == "local" else peer,
                               "sub": " · ".join(sub), "rows": rs})
        cpu_frac = min(1.0, self.load / self.cpus)
        trend_from = time.strftime("%H:%M", time.localtime(self.trend[0][0] if self.trend else wall))
        cap = (f"both lines: the last 30 min, kept only while a page is open (here since {trend_from})"
               if not self.trend or self.trend[0][0] > wall - TREND_S + 60 else "both lines: the last 30 min")
        meters = [
            {"key": "cpu", "label": "CPU load", "value": f"{self.load:.1f} of {self.cpus} cores", "frac": cpu_frac,
             "warn": self.load > self.cpus,
             "spark": {"pts": [[round(t - wall), v] for t, v, _ in self.trend], "max": max(self.cpus, self.load),
                       "span": TREND_S, "cap": ""}},
            {"key": "mem", "label": "Memory available", "value": f"{gb(avail)} of {gb(total)}",
             "frac": avail / total if total else 0, "warn": bool(total and (avail < 2048 or avail < total * 0.1)),
             "spark": {"pts": [[round(t - wall), round(m / 1024, 2)] for t, _, m in self.trend],
                       "max": round(total / 1024, 2) or 1, "span": TREND_S, "cap": cap, "amber": True}},
        ]
        if self.disk:
            meters.append({"key": "disk", "label": "Disk free", "value": f"{self.disk.free / 2**30:.0f} GB of "
                                                                         f"{self.disk.total / 2**30:.0f} GB",
                           "frac": self.disk.free / self.disk.total if self.disk.total else 0,
                           "warn": self.disk.free < 10 * 2**30, "note": "read every 10 min"})
        sub = f"updated {time.strftime('%H:%M:%S', time.localtime(wall))}" + (
            f" · lsk-server up {human(up)}" if up is not None else "")
        if st["more"]:
            sub += f" · {st['more']} lines of state not shown (lsk-server.sh state)"
        return {
            "mode": "server", "at": wall, "next": self.period(), "head": head, "sub": sub,
            "busy": word, "alerts": alerts,
            "host": {"title": "This SERVER", "meters": meters,
                     "slots": [{"key": "builds", "label": "Builds", "value": st["slots"].get("gradle", "?")},
                               {"key": "avds", "label": "AVDs", "value": st["slots"].get("emus", "?")},
                               {"key": "queue", "label": "Queue", "value": str(queued)}],
                     "note": self.local},
            "groups_title": "Work by CLIENT", "groups": out_groups,
            "empty": "Nothing runs on this SERVER. No CLIENT has a job, an AVD or a box.",
            "errors_title": "Errors and refusals, newest first", "errors": self.errors,
            "errors_empty": "No errors or refusals in errors.log.",
            "lower_title": "Last 24 hours", "day": self.day, "day_empty": "No job ended in the last 24 hours.",
            "idle": self.idle_min,
            "foot": f"Served on 127.0.0.1 only · started by server/lsk-server.sh view · stops {self.idle_min:g} min after "
                    "the last page closes · reads only, at the lowest priority",
        }



# ---- the CLIENT's view ------------------------------------------------------------------------------------------------

class ClientView:
    """M-18: this CLIENT's own work, from what the status line keeps (~/.cache/lsk/<alias>.state, .queue)."""

    def __init__(self, hub, client, cache, alias, out_root, idle_min):
        self.hub, self.client, self.cache, self.alias = hub, client, Path(cache), alias
        self.out_root, self.idle_min = out_root, idle_min
        self.refresh_t = -1e9
        self.status_t, self.mem = -1e9, None          # (available MB, total MB, wall time)
        self.errors_t, self.errors = -1e9, []
        self.results_t, self.results = -1e9, []
        self.busy = set()                               # background asks under way (one of each at a time)
        self.lock = threading.Lock()

    def period(self):
        return CLIENT_TICK_S

    def cached(self, kind):
        """(the kept answer's lines, the epoch it was kept), or ([], None)."""
        try:
            lines = (self.cache / f"{self.alias}.{kind}").read_text(errors="replace").splitlines()
        except OSError:
            return [], None
        m = re.match(rf"^lsk-cache {kind} ([0-9]+)$", lines[0]) if lines else None
        return (lines[1:], int(m.group(1))) if m else ([], None)

    def refresh(self, kept):
        """One state (and queue) on the shared connection, as the status line's own refresh asks it: under its lock
        folder (none while one runs; one a killed refresh left goes after 2 min), at most once per CLIENT_EVERY_S."""
        now = time.monotonic()
        if now - self.refresh_t < CLIENT_EVERY_S or (kept is not None and time.time() - kept < CLIENT_EVERY_S - 2):
            return
        lock = self.cache / f"{self.alias}.refresh"
        try:
            self.cache.mkdir(parents=True, exist_ok=True)
            os.mkdir(lock)
        except FileExistsError:
            try:
                if time.time() - lock.stat().st_mtime > 120:
                    os.rmdir(lock)
                    os.mkdir(lock)
                else:
                    return
            except OSError:
                return
        except OSError:
            return
        self.refresh_t = now
        try:
            (self.cache / f"{self.alias}.try").write_text(f"{int(time.time())}\n")
        except OSError:
            pass
        self.hub.counts["state"] += 1
        try:
            # its EXIT trap removes the lock folder, however it ends
            child = subprocess.Popen(["bash", self.client, "statusline", "--refresh"], stdin=subprocess.DEVNULL,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            with CHILD_LOCK:                      # ended with the page, if it still runs then
                CHILDREN.add(child)
            threading.Thread(target=reap, args=(child,), daemon=True).start()
        except OSError:
            try:
                os.rmdir(lock)
            except OSError:
                pass

    def ask(self, what, words, timeout, then):
        """lsk-client.sh <words> in the background, one of each kind at a time; then(stdout) with its answer."""
        with self.lock:
            if what in self.busy:
                return
            self.busy.add(what)
        self.hub.counts[what] += 1

        def go():
            try:
                r = run_child(["bash", self.client, *words], timeout, known_only_env())
                then(r.stdout)
            except (OSError, subprocess.SubprocessError):
                pass
            finally:
                with self.lock:
                    self.busy.discard(what)
        threading.Thread(target=go, daemon=True).start()

    def got_status(self, out):
        avail = re.search(r"memory available ([0-9]+) MB", out)
        total = re.search(r"^mem MB: total ([0-9]+)", out, re.M)
        if avail and total:
            self.mem = (int(avail.group(1)), int(total.group(1)), time.time())

    def got_errors(self, out):
        rows = []
        for line in out.splitlines():
            m = re.match(r"^([0-9]{2}-[0-9]{2}) ([0-9]{2}:[0-9]{2}) ([A-Z]{2,12}) (.*)$", line)
            if not m:
                continue
            kind = m.group(3)
            word, cls = (("Failed", "fail") if kind == "FAIL" else ("Refused", "ref") if kind in ("REFUSE", "DENY")
                         else (kind.capitalize(), "fail"))
            rows.append({"key": hashlib.sha1(line.encode()).hexdigest()[:12], "t": m.group(2), "day": m.group(1),
                         "k": word, "cls": cls, "text": plain(m.group(4), 200), "full": plain(line, 400)})
        self.errors = rows

    def got_results(self, out):
        rows = []
        base = self.out_root or os.path.join(os.getcwd(), ".lsk", "out")
        for line in out.splitlines():
            m = re.match(r"^([a-z]+) ([0-9]+s|-)(.*?) (\S+/)$", line)
            if not m:
                continue
            rel = m.group(4)
            path = rel if rel.startswith(("/", "~/")) else os.path.join(base, rel)
            rows.append({"key": rel, "word": {"pass": "Passed", "fail": "Failed"}.get(m.group(1), m.group(1).capitalize()),
                         "st": "done" if m.group(1) == "pass" else "fail",
                         "text": plain(f"{rel} · {m.group(2)}{m.group(3)}", 200), "path": plain(path, 400)})
        self.results = rows

    def collect(self):
        wall = time.time()
        lines, kept = self.cached("state")
        qlines, qkept = self.cached("queue")
        self.refresh(kept)
        now = time.monotonic()
        fail_t = 0
        try:
            fail_t = int((self.cache / f"{self.alias}.fail").read_text().split()[0])
        except (OSError, ValueError, IndexError):
            pass
        # while the last try failed after the last answer kept, the SERVER is not asked more than the status line's
        # own refresh asks it (that one finds out when it answers again)
        quiet = fail_t and (kept is None or fail_t >= kept)
        if quiet:
            pass
        elif now - self.status_t >= STATUS_EVERY_S:
            self.status_t = now
            self.ask("status", ["status"], 60, self.got_status)
        if now - self.errors_t >= ERRORS_EVERY_S:
            self.errors_t = now
            if not quiet:
                self.ask("errors", ["errors", "client", "5"], 60, self.got_errors)
            self.ask("results", ["results", "10"], 30, self.got_results)     # this CLIENT's own index: no SSH
        drift = wall - kept if kept else 0
        st = parse_state(lines + (qlines if qkept and wall - qkept < 300 else []), drift, server=False)
        rows = [r for r in visible(st["rows"])]
        mine_run = [r for r in rows if not r["final"]]
        others = st["others"] or {"jobs": 0, "avds": 0, "boxes": 0}
        my_builds = sum(1 for r in mine_run if r["kind"] in ("Build", "Tests") and r["st"] != "wait")
        my_avds = sum(1 for r in mine_run if r["kind"] == "AVD")
        alerts = []
        if kept is None:
            head = {"tone": "busy", "lead": "Server:", "word": "asking it now"}
        elif fail_t >= kept and wall - kept >= 60:
            head = {"tone": "down", "lead": "Server:", "word": f"not answering for {human(wall - kept)}"}
            alerts.append({"b": "No answer:", "t": f"the SERVER's last answer came {human(wall - kept)} ago "
                                                    "(lsk-client.sh ping tells why)."})
        else:
            total_builds = my_builds + others["jobs"]
            total_avds = my_avds + others["avds"]
            word = busy_text(total_builds, total_avds, st["waiting"], " and ")
            if word:
                yours = busy_text(my_builds, my_avds, 0, " and ")
                head = {"tone": "busy", "lead": "Server: busy,", "word": word,
                        "yours": f"yours: {yours}" if yours else "none of it yours"}
            else:
                head = {"tone": "free", "lead": "Server:", "word": "free"}
        meters = []
        if self.mem:
            a, t, at = self.mem
            meters.append({"key": "mem", "label": "Memory available", "value": f"{gb(a)} of {gb(t)}",
                           "frac": a / t if t else 0, "warn": a < 2048,
                           "note": f"as of {time.strftime('%H:%M', time.localtime(at))} (asked every 10 min)"})
        box = st["boxes"].get("")
        sub = f"updated {time.strftime('%H:%M:%S', time.localtime(wall))}" + (
            f" · the SERVER answered at {time.strftime('%H:%M:%S', time.localtime(kept))}" if kept else "")
        return {
            "mode": "client", "at": wall, "next": self.period(), "head": head, "sub": sub, "alerts": alerts,
            "host": {"title": "The SERVER", "meters": meters,
                     "slots": [{"key": "builds", "label": "Builds", "value": st["slots"].get("gradle", "?")},
                               {"key": "avds", "label": "AVDs", "value": st["slots"].get("emus", "?")},
                               {"key": "queue", "label": "Queue", "value": str(st["waiting"])}],
                     "note": (f"Other CLIENTs: {count_words(others['jobs'], 'job')}, {count_words(others['avds'], 'AVD')}"
                              f" running." if st["others"] else "") + (f" Your box: {box}." if box else "")},
            "groups_title": "Your work on the SERVER",
            "groups": [{"key": "mine", "name": "", "sub": "", "rows": rows}] if rows else [],
            "empty": "Nothing of yours runs on the server.",
            "errors_title": "Your recent errors", "errors": self.errors,
            "errors_empty": "No errors of this CLIENT in the last 24 hours.",
            "lower_title": "Results here", "results": self.results,
            "results_empty": "No results pulled here yet (each pull adds its job; lsk-client.sh results).",
            "idle": self.idle_min,
            "foot": f"Served on 127.0.0.1 only · started by lsk-client.sh view · stops {self.idle_min:g} min after the "
                    "last page closes · at most one state query per 10 s while a page is open",
        }

    def log(self, jid):
        self.hub.counts["log"] += 1
        try:
            r = run_child(["bash", self.client, "log", jid, "50"], 30, known_only_env())
            return r.stdout[-20000:]
        except (OSError, subprocess.SubprocessError) as e:
            return f"(no answer: {type(e).__name__})"


def server_log(home, jid):
    """The last 50 lines of a job's log, read here (the SERVER's own files), following no link."""
    try:
        fd = os.open(Path(home) / "logs" / f"{jid}.log", os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError:
        return "(no log)"
    with os.fdopen(fd, "rb") as f:
        size = f.seek(0, os.SEEK_END)
        f.seek(max(0, size - 64 * 1024))
        data = f.read(64 * 1024).decode(errors="replace")
    return plain("\n".join(data.splitlines()[-50:]), 20000).replace("\x00", "") if data else "(empty log)"


# ---- HTTP ----------------------------------------------------------------------------------------------------------------

def page_and_csp():
    """The page, and its Content-Security-Policy: its own inline style and script by their hashes, nothing else (no
    external script, font, frame or connection but this server's own)."""
    html = PAGE.read_bytes()
    text = html.decode()
    h = lambda body: "'sha256-" + base64.b64encode(hashlib.sha256(body.encode()).digest()).decode() + "'"
    styles = [h(m) for m in re.findall(r"<style>(.*?)</style>", text, re.S)]
    scripts = [h(m) for m in re.findall(r"<script>(.*?)</script>", text, re.S)]
    csp = (f"default-src 'none'; script-src {' '.join(scripts)}; style-src {' '.join(styles)}; connect-src 'self'; "
           "img-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
    return html, csp


def make_handler(hub, view, token, port_box, page, csp, mode, home):
    class Handler(http.server.BaseHTTPRequestHandler):
        server_version = "lsk-view"
        sys_version = ""
        protocol_version = "HTTP/1.1"
        timeout = 10                       # a request that does not come whole within it ends its connection

        def log_message(self, *a):        # no access log: each URL holds the token
            pass

        def headers_out(self, code, ctype, length=None):
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Content-Security-Policy", csp)
            if length is not None:
                self.send_header("Content-Length", str(length))
            self.end_headers()

        def small(self, code, text):
            body = (text + "\n").encode()
            self.headers_out(code, "text/plain; charset=utf-8", len(body))
            self.wfile.write(body)

        def do_GET(self):
            u = urllib.parse.urlsplit(self.path)
            q = urllib.parse.parse_qs(u.query)
            host = self.headers.get("Host", "")
            if host not in (f"127.0.0.1:{port_box[0]}", f"localhost:{port_box[0]}") \
                    or not hmac.compare_digest((q.get("t") or [""])[0].encode(), token.encode()):
                return self.small(403, "403: this page needs the URL its view command printed (the token is missing or "
                                       "wrong)")
            if u.path == "/":
                self.headers_out(200, "text/html; charset=utf-8", len(page))
                self.wfile.write(page)
            elif u.path == "/events":
                self.events()
            elif u.path == "/stats":
                body = json.dumps({"pages": hub.pages, "asked": dict(hub.counts), "mode": mode}).encode()
                self.headers_out(200, "application/json", len(body))
                self.wfile.write(body)
            elif u.path == "/log":
                jid = (q.get("id") or [""])[0]
                if not JOB_ID.match(jid):
                    return self.small(400, "bad job id")
                text = server_log(home, jid) if mode == "server" else view.log(jid)
                self.small(200, text)
            else:
                self.small(404, "not found")

        def gone(self):
            """The page closed its stream (a page sends nothing on it: readable means closed), within a second."""
            try:
                if select.select([self.connection], [], [], 0)[0]:
                    return self.connection.recv(1, socket.MSG_PEEK) == b""
            except (OSError, ValueError):
                return True
            return False

        def events(self):
            if not hub.join():
                return self.small(503, f"at most {PAGES_MAX} pages at once")
            try:
                self.connection.settimeout(20)
                self.headers_out(200, "text/event-stream")
                self.wfile.write(b"retry: 5000\n\n")
                self.wfile.flush()
                with hub.cond:
                    fresh = hub.ver and time.monotonic() - hub.snap_t < view.period() + 2
                    ver = 0 if fresh else hub.ver
                wrote = time.monotonic()
                while not hub.stop:
                    with hub.cond:
                        hub.cond.wait_for(lambda: hub.ver != ver or hub.stop, timeout=1)
                        new, snap = hub.ver, hub.snap
                    if hub.stop or self.gone():
                        break
                    if new != ver and snap:
                        self.wfile.write(b"data: " + snap + b"\n\n")
                        ver = new
                    elif time.monotonic() - wrote < 15:
                        continue
                    else:
                        self.wfile.write(b": still here\n\n")
                    self.wfile.flush()
                    wrote = time.monotonic()
            except (OSError, ValueError):
                pass
            finally:
                hub.leave()
                self.close_connection = True

    return Handler


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = False


def collector(hub, view):
    while True:
        with hub.cond:
            hub.cond.wait_for(lambda: hub.pages > 0 or hub.stop)
            if hub.stop:
                return
        try:
            snap = view.collect()
        except Exception as e:          # the page says it; the viewer goes on
            snap = {"mode": getattr(view, "mode", ""), "at": time.time(), "next": view.period(),
                    "head": {"tone": "alert", "lead": "Alert:", "word": "the view failed to read"},
                    "alerts": [{"b": "The view failed:", "t": f"{type(e).__name__}: {plain(e, 200)}"}]}
            print(f"{time.strftime('%F %T')} lsk-view ERROR {type(e).__name__}: {plain(e, 400)}", file=sys.stderr,
                  flush=True)
        hub.publish(snap)
        hub.nap(view.period())


def serve(argv):
    import argparse
    p = argparse.ArgumentParser(prog="lsk-view.py serve")
    p.add_argument("mode", choices=("server", "client"))
    p.add_argument("--state", required=True)
    p.add_argument("--idle-min", type=float, default=30.0)
    p.add_argument("--home")
    p.add_argument("--job")
    p.add_argument("--client")
    p.add_argument("--cache")
    p.add_argument("--alias")
    p.add_argument("--out-root", default="")
    a = p.parse_args(argv)
    if a.idle_min <= 0:
        a.idle_min = 30.0
    state = Path(a.state)
    state.parent.mkdir(parents=True, exist_ok=True)
    lock = open(state.with_name(state.name + ".lock"), "a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return 0                          # another viewer runs: the view command reads its URL
    hub = Hub()
    if a.mode == "server":
        if not (a.home and a.job):
            p.error("server needs --home and --job")
        view = ServerView(hub, a.home, a.job, a.idle_min)
    else:
        if not (a.client and a.cache and a.alias):
            p.error("client needs --client, --cache and --alias")
        view = ClientView(hub, a.client, a.cache, a.alias, a.out_root, a.idle_min)
    view.mode = a.mode
    page, csp = page_and_csp()
    token = secrets.token_urlsafe(24)
    port_box = [0]
    httpd = Server(("127.0.0.1", 0), make_handler(hub, view, token, port_box, page, csp, a.mode, a.home))
    port_box[0] = httpd.server_address[1]
    rec = {"pid": os.getpid(), "ticks": proc_ticks(os.getpid()), "boot": boot_id(), "port": port_box[0],
           "token": token, "mode": a.mode, "started": time.time(), "idle_min": a.idle_min}
    tmp = state.with_name(state.name + f".{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(rec, f)
    os.replace(tmp, state)

    def stop(*_):
        with hub.cond:
            hub.stop = True
            hub.cond.notify_all()
    for s in (signal.SIGTERM, signal.SIGINT):
        signal.signal(s, stop)
    signal.signal(signal.SIGHUP, signal.SIG_IGN)   # a closed terminal does not end it: view stop or the idle end does
    threading.Thread(target=httpd.serve_forever, kwargs={"poll_interval": 0.5}, daemon=True).start()
    threading.Thread(target=collector, args=(hub, view), daemon=True).start()
    idle_s = a.idle_min * 60
    while True:
        with hub.cond:
            hub.cond.wait_for(lambda: hub.stop, timeout=1)
            if hub.stop or (hub.pages == 0 and time.monotonic() - hub.last_page >= idle_s):
                hub.stop = True
                hub.cond.notify_all()
                break
    httpd.shutdown()
    httpd.server_close()
    kill_children()
    try:
        d = json.loads(state.read_text())
        if d.get("pid") == os.getpid():
            state.unlink()
            Path(str(state) + ".open.html").unlink(missing_ok=True)
    except (OSError, ValueError):
        pass
    return 0


def main(argv):
    if argv[:1] == ["serve"]:
        return serve(argv[1:])
    if argv[:1] == ["ctl"]:
        return ctl(argv[1:])
    print(__doc__.strip())
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
