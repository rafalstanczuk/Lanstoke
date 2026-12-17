# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Locks and slots: file locks, Gradle slots, the owner's own use (the holders tool, local Gradle)."""
import fcntl
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

from . import settings, host, jobio


class Lock:
    """flock-based lock; wait up to `wait_s` seconds, printing QUEUED once."""

    def __init__(self, name, wait_s=0):
        self.name, self.wait_s = name, wait_s
        self.owner = settings.LOCKS / f"{name}.owner"
        self.f = open(settings.LOCKS / f"{name}.lock", "a+")

    def __enter__(self):
        t0, told = time.time(), False
        while True:
            try:
                fcntl.flock(self.f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                holder = self.owner.read_text().strip() if self.owner.exists() else "?"
                if time.time() - t0 >= self.wait_s:
                    raise jobio.Refuse(f"busy: {settings.HOST}/{self.name} held by {holder}")
                if not told:
                    jobio.say(f"QUEUED waiting for {settings.HOST}/{self.name} (held by {holder}), up to {self.wait_s // 60} min")
                    told = True
                time.sleep(3)
        self.owner.write_text(f"{settings.PEER} {settings.WHO} {jobio.JOB_ID or '-'} {time.strftime('%H:%M:%S')}\n")
        return self

    def __exit__(self, *a):
        self.owner.unlink(missing_ok=True)
        fcntl.flock(self.f, fcntl.LOCK_UN)
        self.f.close()


def lock_held(name):
    """True when a process holds lock <name> now (a .owner file left by a killed job does not count)."""
    try:
        f = open(settings.LOCKS / f"{name}.lock", "a+")
    except OSError:
        return False
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        fcntl.flock(f, fcntl.LOCK_UN)
        return False
    except BlockingIOError:
        return True
    finally:
        f.close()


def gradle_slots():
    """LSK_MAX_GRADLE lock names: gradle, gradle-2, ... (one Gradle job each)."""
    return ["gradle"] + [f"gradle-{i}" for i in range(2, max(1, int(settings.CONF["LSK_MAX_GRADLE"])) + 1)]


def building_peers():
    """The peer of every Gradle job running now, one entry per held slot."""
    out = []
    for lf in sorted(settings.LOCKS.glob("gradle*.lock")):
        if lock_held(lf.stem):
            o = settings.LOCKS / f"{lf.stem}.owner"
            out.append((o.read_text().split(" ", 1)[0] if o.exists() else "") or "?")
    return out


class GradleSlot:
    """One of the LSK_MAX_GRADLE Gradle slots. A slot beside a running build is taken only while
    LSK_GRADLE_MIN_MB is available. Waits up to wait_s, printing QUEUED once."""

    def __init__(self, wait_s):
        self.wait_s, self.f, self.name = wait_s, None, None

    def _take(self):
        """Take a free slot (self.f, self.name); else return why not."""
        slots = gradle_slots()
        held = [s for s in slots if lock_held(s)]
        free = [s for s in slots if s not in held]
        if not free:
            owners = [(settings.LOCKS / f"{s}.owner").read_text().strip() if (settings.LOCKS / f"{s}.owner").exists() else "?" for s in held]
            return "held by " + ", ".join(owners)
        need, avail = int(settings.CONF["LSK_GRADLE_MIN_MB"]), host.mem_avail_mb()
        if held and avail < need:
            return f"{len(held)} build(s) running and {avail} MB available; a build beside them needs {need} MB"
        f = open(settings.LOCKS / f"{free[0]}.lock", "a+")
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:                    # taken meanwhile: try again
            f.close()
            return "held by another job that just started"
        self.f, self.name = f, free[0]
        return ""

    def __enter__(self):
        t0, told = time.time(), False
        while why := self._take():
            if time.time() - t0 >= self.wait_s:
                raise jobio.Refuse(f"busy: {settings.HOST}/gradle {why}")
            if not told:
                jobio.say(f"QUEUED waiting for {settings.HOST}/gradle ({why}), up to {self.wait_s // 60} min")
                told = True
            time.sleep(3)
        (settings.LOCKS / f"{self.name}.owner").write_text(f"{settings.PEER} {settings.WHO} {jobio.JOB_ID or '-'} {time.strftime('%H:%M:%S')}\n")
        return self

    def __exit__(self, *a):
        (settings.LOCKS / f"{self.name}.owner").unlink(missing_ok=True)
        fcntl.flock(self.f, fcntl.LOCK_UN)
        self.f.close()


# Local use: what this host's own user and Claude sessions run outside Lanstoke. The holders tool
# (`hold who <res>`) reports a live holder, or a running emulator / gradlew chain it discovers.
# It sees Lanstoke's own emulators and builds too, so it is asked only where Lanstoke has none of its own:
# for an AVD Lanstoke does not run, and for Gradle while Lanstoke holds its host-wide gradle lock.
HOLD_ENV_DROP = ("CLAUDE_CODE_SESSION_ID", "HOLD_SESSION_ID", "CLAUDE_PID", "HOLD_PID", "HOLDERS_DIR")


def hold_tool():
    """The holders tool, or None: the owner set LSK_HOLD=off, or this host has none (then not checked)."""
    p = settings.CONF["LSK_HOLD"]
    return None if p == "off" or not os.access(p, os.X_OK) else p


def local_user(res):
    """'' when <res> (avd:<name> | gradle) is free here or not checked; else one short printable line."""
    tool = hold_tool()
    if not tool:
        return ""
    # a server started from a Claude session must not hide that session's own use
    env = {k: v for k, v in settings.env_base.items() if k not in HOLD_ENV_DROP}
    for t in ("jq", "pgrep"):                 # without them hold quietly reports nothing
        if not shutil.which(t, path=env["PATH"]):
            raise jobio.Refuse(f"cannot check local use of {res} on {settings.HOST}: {t} is missing")
    try:
        r = subprocess.run([tool, "who", res], capture_output=True, text=True, timeout=30, env=env,
                           stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError) as e:
        raise jobio.Refuse(f"cannot check local use of {res} on {settings.HOST}: {type(e).__name__}")
    if r.returncode != 0:
        raise jobio.Refuse(f"cannot check local use of {res} on {settings.HOST}: holders tool exit {r.returncode}")
    line = (r.stdout.strip().splitlines() or [""])[0]
    if not line:
        return ""
    f = line.split("|") + [""] * 5           # resource|session|pid|cwd|what-or-purpose[|since]
    m = LSK_CHAIN.match(f[4])
    if res == "gradle" and m and lsk_own(m.group(1)):
        # hold who names only its first match: here another Lanstoke build. A local build may be behind it.
        return local_gradle_chain()
    sess = "no Claude session" if f[1] in ("", "unknown") else f"Claude session {f[1][:8]}"
    text = f"{f[4] or 'held'} ({sess}, project {Path(f[3]).name or '?'})"
    return "".join(c for c in text if c.isprintable())[:160]


LSK_CHAIN = re.compile(r"^gradle chain pid [0-9]+ in (/.*)$")    # a running Gradle wrapper, as hold reports it


def lsk_own(path):
    """True for a dir in Lanstoke's workspaces (where Lanstoke's own builds run, in the box or not)."""
    ws = os.path.realpath(settings.LSK / "ws")
    return path == ws or path.startswith(ws + "/")


def local_gradle_chain():
    """A running Gradle wrapper outside Lanstoke's workspaces (local use) as one line, or ''. Looks for the
    holders tool's pattern; a wrapper whose working dir cannot be read counts as local."""
    try:
        r = subprocess.run(["pgrep", "-f", "org[.]gradle[.]appname=gradle[w]"], capture_output=True, text=True,
                           timeout=30, env=settings.env_base, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError) as e:
        raise jobio.Refuse(f"cannot check local use of gradle on {settings.HOST}: pgrep {type(e).__name__}")
    for pid in r.stdout.split():
        try:
            cwd = os.readlink(f"/proc/{pid}/cwd")
        except (FileNotFoundError, ProcessLookupError):
            continue                          # ended meanwhile
        except OSError:
            cwd = "?"
        if not lsk_own(cwd):
            return "".join(c for c in f"gradle chain pid {pid} in {cwd} (no Claude session known)" if c.isprintable())[:160]
    return ""


def wait_local(res, wait_s):
    """Wait while <res> is in local use (one QUEUED line), up to wait_s; then refuse."""
    t0, told = time.time(), False
    while who := local_user(res):
        if time.time() - t0 >= wait_s:
            raise jobio.Refuse(f"busy: {settings.HOST}/{res} in local use: {who}")
        if not told:
            jobio.say(f"QUEUED waiting for {settings.HOST}/{res} (in local use: {who}), up to {wait_s // 60} min")
            told = True
        time.sleep(10)
