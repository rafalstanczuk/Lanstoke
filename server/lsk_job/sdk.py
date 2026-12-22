# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""SDK packages: their state (installed, unfinished), the SDK tool's runs (the stall rule), sdk install and list,
a build's missing packages."""
import os
import re
import select
import shutil
import signal
import subprocess
import time
import types

from . import settings, avds, emu, jobio, locks, watch

SDK_LIST_MAX = 6000       # characters of package lines in one sdk list answer

# ----------------------------------------------------------------- the SDK tool's runs: read as they come (L-27, M-7)
SDK_TEMP_DIRS = (".temp", ".downloadIntermediates")   # in the SDK: where its tools keep a download (sdkmanager's)
SDK_DISK_EVERY_S = 30     # the bytes on disk and the tool's own I/O are measured this often (a quarter of the stall
                          # limit when that is shorter)
SDK_SAY_EVERY_S = 60      # an install or a download says how it goes at most this often
SDK_LIST_STALL_S = 120    # a list (a query) stops after this much stillness, or LSK_SDK_STALL_MIN when shorter,
SDK_LIST_MAX_S = 300      # and after this long whatever it prints
SDK_STOP_WAIT_S = 10      # TERM, then this long, then KILL
SDK_EOF_WAIT_S = 30       # a tool that closed its output may take this long to end by itself
SDK_RAW_KEEP = 4_000_000  # the tool's output kept: its last bytes (a list is far shorter)
SDK_WRITE_MIN = 64 * 1024 # what the tool's processes write toward storage between two measures counts from this much


def sdk_stall_s():
    """LSK_SDK_STALL_MIN in seconds (a value that is no number above 0: the default, 5 minutes)."""
    try:
        v = float(settings.CONF["LSK_SDK_STALL_MIN"])
    except ValueError:
        v = 0
    return (v if 0 < v < 1e6 else 5.0) * 60


def sdk_max_s():
    """LSK_SDK_MAX_MIN in seconds: the most an install or a download may take, moving or not (a value that is no
    number above 0: the default, 120 minutes)."""
    try:
        v = float(settings.CONF["LSK_SDK_MAX_MIN"])
    except ValueError:
        v = 0
    return (v if 0 < v < 1e6 else 120.0) * 60


def sdk_temp():
    return [settings.SDK / n for n in SDK_TEMP_DIRS]


def took(secs):
    """5m10s, 42s."""
    s = int(secs)
    return f"{s // 60}m{s % 60}s" if s >= 60 else f"{s}s"


# The progress measures (tree_bytes, session_writes, writes_delta, new_output) are watch.py's: a job's watcher
# reads the same ones.


def screen(raw):
    """The tool's output as a terminal shows it: a line redrawn with \\r keeps only its last drawing."""
    return [seg for line in raw.decode(errors="replace").split("\n")
            if (seg := line.rstrip("\r").rsplit("\r", 1)[-1].rstrip())]


def sdk_tool(words, what, folders=(), stall_s=None, cap_s=None, say_every_s=None, phase=None):
    """Run the SDK's android tool (outside the box) with words, its output read as it comes. It ends by itself, or
    Lanstoke stops it once nothing moved for stall_s (LSK_SDK_STALL_MIN): no new output (a progress line drawn
    again unchanged is none), no change in the bytes under the folders, less than SDK_WRITE_MIN written
    toward storage by the tool's processes between two measures. A stop needs one of the last two known: when
    their counts cannot be read and there is no folder to look at, it is never quiet. A tool that keeps moving is cut
    only at cap_s (default LSK_SDK_MAX_MIN: a spinner moves forever). what: the request, for the
    progress lines (say_every_s: at most that often). Its stdin is empty: it never gets an answer to a question (a
    license), and never waits for one. Whatever of it is left when this returns is killed. phase: the name the job's
    watcher gives the run (its session, output and folders are the phase's). Returns rc (None when Lanstoke stopped
    it), out (as a terminal shows it; its last SDK_RAW_KEEP bytes), last (its last lines), stalled ('' or why it was
    stopped), why ('', 'stalled' or 'too-long'), secs, disk (bytes under the folders)."""
    stall_s = stall_s or sdk_stall_s()
    max_name = "" if cap_s else " (LSK_SDK_MAX_MIN)"
    cap_s = cap_s or sdk_max_s()
    poll_s = max(0.05, min(SDK_DISK_EVERY_S, stall_s / 4))
    p = subprocess.Popen([settings.ANDROID_CLI, "--no-metrics", f"--sdk={settings.SDK}", *words], stdin=subprocess.DEVNULL,
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=settings.env_base, start_new_session=True)
    rec = jobio.proc_stamp(p.pid)                    # its group is signalled through pidfds, by start time (S-5)
    fd, raw, seg, stalled, why, eof = p.stdout.fileno(), bytearray(), b"", "", "", False
    t0 = last = said = time.monotonic()
    disk, writes = watch.tree_bytes(folders), watch.session_writes(p.pid)
    next_poll, ended = t0 + poll_s, None
    seen = watch.phase(phase, procs=[("session", p.pid)], folders=folders).begin() if phase else None
    try:
        while True:
            now = time.monotonic()
            wait = min(next_poll, last + stall_s, t0 + cap_s) - now
            if select.select([fd], [], [], max(0.0, min(wait, 1.0)))[0]:
                chunk = os.read(fd, 65536)
                if not chunk:                                  # the tool and all it started closed the output
                    eof = True
                    break
                raw += chunk
                watch.saw(chunk)                               # the job's watcher, when there is one
                if len(raw) > SDK_RAW_KEEP * 2:                # a tail only, from a line's start
                    del raw[:len(raw) - SDK_RAW_KEEP]
                    del raw[:raw.find(b"\n") + 1]
                seg, moved = watch.new_output(seg, chunk)
                if moved:                                      # something new on its screen
                    last = time.monotonic()
            now = time.monotonic()
            if p.poll() is not None:                           # ended, but a child of it may hold the output open
                ended = ended or now
                if now - ended >= 5:
                    break
            if now >= next_poll:
                now_disk, now_writes = watch.tree_bytes(folders), watch.session_writes(p.pid)
                if (now_disk != disk
                        or (now_writes is not None and writes is not None
                            and watch.writes_delta(writes, now_writes) >= SDK_WRITE_MIN)
                        or (now_writes is None and not folders)):    # nothing known besides its output: never quiet
                    last = now
                disk, writes = now_disk, (writes if now_writes is None else now_writes)
                next_poll = now + poll_s
                if say_every_s and now - said >= min(say_every_s, stall_s):
                    said = now
                    jobio.say(f"{what}: {took(now - t0)} so far, {disk[0] / 1e6:.0f} MB on disk; the SDK tool: "
                              f"{seg.decode(errors='replace')[:160] or 'nothing printed yet'}"
                              + (f"; nothing new for {took(now - last)} (stopped at {took(stall_s)} of that)"
                                 if now - last >= poll_s * 2 else ""))
            if now - last >= stall_s:
                stalled = (f"no new output from the SDK tool, no new bytes in its folders and next to nothing written "
                           f"by it for {took(now - last)} (LSK_SDK_STALL_MIN={settings.CONF['LSK_SDK_STALL_MIN']})")
                why = "stalled"
                break
            if now - t0 >= cap_s:
                stalled, why = f"still running after {took(cap_s)}, the most a {what} may take{max_name}", "too-long"
                break
    finally:
        if seen:
            seen.end()
        if eof:                                                # it may still end by itself, with its own code
            try:
                p.wait(timeout=SDK_EOF_WAIT_S)
            except subprocess.TimeoutExpired:
                pass
        jobio.signal_recorded(rec, signal.SIGTERM, group=True)  # whatever of the tool is left: never writing the SDK
        try:
            p.wait(timeout=SDK_STOP_WAIT_S)                     # after the sdk lock is free
        except subprocess.TimeoutExpired:
            pass
        jobio.signal_recorded(rec, signal.SIGKILL, group=True)
        p.wait()
        p.stdout.close()
    out = screen(bytes(raw))
    return types.SimpleNamespace(rc=None if stalled else p.returncode, out="\n".join(out), last=out[-5:], stalled=stalled,
                                 why=why, secs=time.monotonic() - t0, disk=watch.tree_bytes(folders)[0])


def stall_lines(r, what):
    """What a stopped SDK tool leaves to say: why, and its last lines."""
    return (f"{what}: stopped after {took(r.secs)}: {r.stalled}\nthe SDK tool's last lines:\n"
            + ("\n".join(f"  {l[:300]}" for l in r.last) or "  (none: it printed nothing)"))


def sdk_list(flt=""):
    """sdk list [filter]: the SDK tool's packages under its own headings (installed, available), whole lines
    only. An installed package that is not complete here (sdk_pkg_state) is marked. System images are left
    out: avd images lists them. Installed lines come first when the answer is cut. (text, '' or why the tool was
    stopped: it stalled, or ran too long)."""
    r = sdk_tool(["sdk", "list", "--all"], "sdk list", stall_s=min(sdk_stall_s(), SDK_LIST_STALL_S), cap_s=SDK_LIST_MAX_S)
    if r.stalled:
        return stall_lines(r, "sdk list"), f"{r.why} after={took(r.secs)}"
    heads, rows, cur = [], {}, None
    for line in r.out.splitlines():
        if line.strip() and not line[:1].isspace() and line.rstrip().endswith(":"):
            cur = line.strip()
            heads.append(cur)
            rows[cur] = []
            continue
        if cur is None or not line.strip() or "system-images" in line or flt not in line:
            continue
        row = "  " + re.sub(r"\s{2,}", "  ", line.strip())
        path = line.split()[0]
        state = sdk_pkg_state(path) if cur.lower().startswith("installed") and path.split("/")[0] in \
            ("platforms", "build-tools", "ndk", "cmake") else "ok"
        if state in ("half", "installing"):
            row += "  (unfinished here: not usable; sdk install it again)"
        elif state == "missing":
            row += "  (not found in this SDK)"
        rows[cur].append(row)
    if not heads:                                  # an answer without headings: the matching lines, as they are
        return "\n".join(l for l in r.out.splitlines() if flt in l and "system-images" not in l)[-SDK_LIST_MAX:], ""
    out, budget, cut = [], SDK_LIST_MAX, 0
    for h in heads:
        out.append(h if rows[h] else f"{h} none" + (f" matching '{flt}'" if flt else ""))
        # installed: from the top; available: from the bottom, where the newest versions are
        tail = not h.lower().startswith("installed")
        kept = []
        for row in (reversed(rows[h]) if tail else rows[h]):
            if len(row) + 1 > budget:
                cut += 1
                continue
            kept.append(row)
            budget -= len(row) + 1
        out += (kept[::-1] if tail else kept)
    if cut:
        out.append(f"... {cut} more lines not shown; a narrower filter shows them (e.g. sdk list ndk/27)")
    return "\n".join(out), ""


SDK_PKG = re.compile(r"^(platforms/android-[0-9]+(\.[0-9]+)?(-ext[0-9]+)?|build-tools/[0-9.]+(-rc[0-9]+)?|"
                     r"ndk/[0-9.]+|cmake/[0-9.]+)$")
AUTO_PKG = re.compile(r"^(platforms/android-[0-9]+(\.[0-9]+)?(-ext[0-9]+)?|build-tools/[0-9.]+(-rc[0-9]+)?)$")
SDK_MISSING = re.compile(r"Failed to install the following (?:Android )?SDK (?:components|packages)")
HALF_QUIET_S = 1800       # an unfinished install untouched this long is no longer running


def sdk_pkg_state(rel):
    """'ok' (installed: package.xml, or source.properties in older packages), 'half' (a folder an install
    left unfinished, untouched for 30 minutes), 'installing' (one being written now) or 'missing'."""
    d = settings.SDK / rel
    if (d / "package.xml").is_file() or (d / "source.properties").is_file():
        return "ok"
    if not d.is_dir():
        return "missing"
    try:
        newest = max([d.stat().st_mtime] + [p.stat().st_mtime for p in d.rglob("*")])
    except OSError:
        newest = time.time()
    return "half" if time.time() - newest > HALF_QUIET_S else "installing"


def sdk_half_aside(rel, force=False):
    """Move a half-installed package that holds nothing but the installer's .installer folder out of the SDK
    (to LSK_HOME/sdk-half/), so that an install can start over. Anything else in it stays for the owner.
    force: Lanstoke stopped the tool that wrote it just now, so its folder need not have been still for 30
    minutes. The folder's name where it went, or ''."""
    d = settings.SDK / rel
    if sdk_pkg_state(rel) != "half" and not (force and sdk_pkg_state(rel) == "installing"):
        return ""
    if {p.name for p in d.iterdir()} - {".installer"}:
        jobio.say(f"{rel}: an unfinished install with more than .installer in it; left for {settings.HOST}'s user")
        return ""
    dest = settings.LSK / "sdk-half" / f"{rel.replace('/', '_')}.{int(time.time())}"
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.move(str(d), str(dest))
    jobio.say(f"{rel}: an unfinished install (only .installer) moved to {dest}")
    return str(dest)


def left_behind(rel):
    """What a stopped install left in the SDK: its package folder, the SDK tools' download folders."""
    d, parts = settings.SDK / rel, []
    if os.path.isdir(d) and not os.path.islink(d):
        n, files, _ = watch.tree_bytes([d])
        names = sorted(p.name for p in d.iterdir())
        parts.append(f"{rel} holds {', '.join(names[:6]) + (' ...' if len(names) > 6 else '') or 'nothing'} "
                     f"({files} files, {n / 1e6:.0f} MB)")
    else:
        parts.append(f"no {rel} folder")
    for t in sdk_temp():
        n, files, _ = watch.tree_bytes([t])
        if files:
            parts.append(f"{t.relative_to(settings.SDK)}: {files} files, {n / 1e6:.0f} MB")
    return "; ".join(parts)


def running_avds():
    """The AVDs running on this host: Lanstoke's (emus/, whoever's) and any other this host's user runs (Android
    Studio, a terminal: emu.avd_emulator_pid, read from /proc), by name, sorted."""
    names = {d.get("avd") for d in (emu.emu_state(n) for n in emu.lsk_avd_names()) if d}
    names |= {n for n in emu.avd_names() if n not in names and emu.avd_emulator_pid(n)}
    return sorted(n for n in names if isinstance(n, str) and n)


def avd_sysdir(avd):
    """The system image an AVD boots from, as sdk install names it (system-images/<api>/<tag>/<abi>), or ''."""
    try:
        return emu.props(emu.avd_dir(avd) / "config.ini").get("image.sysdir.1", "").strip().strip("/")
    except (jobio.Refuse, OSError):
        return ""


def under_running_avd(rel):
    """'' when installing rel changes nothing a running AVD runs on; else the refusal. Never the SDK's emulator
    package while any AVD runs, nor the system image a running AVD boots from: the SDK tool may put either in place
    again under it (seen once). Every other package: ''."""
    if rel != "emulator" and not rel.startswith("system-images/"):
        return ""
    on = [n for n in running_avds() if rel == "emulator" or avd_sysdir(n) == rel]
    if not on:
        return ""
    names = " ".join(on[:3]) + (f" +{len(on) - 3} more" if len(on) > 3 else "")
    return (f"sdk install {rel}: not while {'AVDs' if len(on) > 1 else 'the AVD'} {names} "
            f"{'run' if len(on) > 1 else 'runs'} on it on {settings.HOST}; avd stop <avd> first, then sdk install again")


def image_download_refusal(image):
    """'' when avd create may download the system image now; else its refusal. A system image declares the least
    emulator version it needs, and the SDK tool updates the emulator package with it: so no download while any AVD
    runs here (nor of an image a running AVD boots from, under_running_avd)."""
    if why := under_running_avd(image):
        return why + "; nothing created"
    on = running_avds()
    if not on:
        return ""
    names = " ".join(on[:3]) + (f" +{len(on) - 3} more" if len(on) > 3 else "")
    return (f"{image} not downloaded while {'AVDs' if len(on) > 1 else 'the AVD'} {names} "
            f"{'run' if len(on) > 1 else 'runs'} on {settings.HOST}: an image download can update the AVD tool under "
            f"it; avd stop <avd> first, then avd create again; nothing created")


def sdk_install(rel):
    """Install one SDK package with the SDK's android tool, under the sdk lock. (ok, note): ok when it is
    installed; note: what the RESULT line adds (why it ended, when Lanstoke stopped the tool), or ''. The tool
    runs as long as it moves (sdk_tool): a slow download is never cut, a stalled one is stopped. Refused at once,
    and again once the lock is taken (an AVD may start meanwhile), while a running AVD runs on rel
    (under_running_avd)."""
    if why := under_running_avd(rel):
        raise jobio.Refuse(why)
    with locks.Lock("sdk", wait_s=600):
        if why := under_running_avd(rel):
            raise jobio.Refuse(why)
        if sdk_pkg_state(rel) == "ok":
            jobio.say(f"{rel}: already installed")
            return True, ""
        if sdk_pkg_state(rel) == "installing":
            jobio.say(f"{rel}: being installed on {settings.HOST} right now (its folder changed in the last {HALF_QUIET_S // 60} "
                f"minutes); not installed over it. Try again later")
            return False, ""
        sdk_half_aside(rel)
        what = f"sdk install {rel}"
        r = sdk_tool(["sdk", "install", rel], what, folders=[settings.SDK / rel, *sdk_temp()], say_every_s=SDK_SAY_EVERY_S,
                     phase="sdk-install")
        if r.stalled:
            jobio.say(stall_lines(r, what))
            moved = sdk_half_aside(rel, force=True)
            jobio.say(f"left behind: {left_behind(rel)}" + (
                "; sending the same sdk install again starts over" if moved or not os.path.lexists(settings.SDK / rel) else
                f"; sending the same sdk install again waits until that folder has been still for {HALF_QUIET_S // 60} "
                "minutes, then moves it aside if it holds only .installer"))
            return False, f"{r.why} after={took(r.secs)} on-disk={r.disk / 1e6:.0f}MB"
    jobio.say("\n".join(r.out.splitlines()[-20:])[-1500:])
    # the android tool exits 0 for a package it cannot find: the package's own files decide
    state = sdk_pkg_state(rel)
    if r.rc == 0 and state != "ok":
        jobio.say(f"not installed: the SDK has {'only an unfinished' if state != 'missing' else 'no'} {rel} after the install")
    return r.rc == 0 and state == "ok", ""


def sdk_missing(text):
    """The SDK packages a failed build asked for, as sdk install names them (platforms/android-36)."""
    pkgs, after = [], False
    for line in text.splitlines():
        if SDK_MISSING.search(line):
            after = True
            continue
        m = re.match(r"^\s+([a-z-]+;[A-Za-z0-9._-]+)(\s|$)", line) if after else None
        if m:
            pkgs.append(m.group(1).replace(";", "/"))
        else:
            after = False
    for m in re.finditer(r"Failed to find target with hash string '(android-[0-9.]+)'", text):
        pkgs.append(f"platforms/{m.group(1)}")
    for m in re.finditer(r"Failed to find Build Tools revision ([0-9.]+(?:-rc[0-9]+)?)", text):
        pkgs.append(f"build-tools/{m.group(1)}")
    return list(dict.fromkeys(p for p in pkgs if SDK_PKG.match(p)))


def sdk_half_line():
    half = [f"{d}/{p.name}" for d in ("platforms", "build-tools", "ndk", "cmake") for p in sorted((settings.SDK / d).glob("*"))
            if p.is_dir() and sdk_pkg_state(f"{d}/{p.name}") in ("half", "installing")]
    return (f"sdk: unfinished installs, not usable: {' '.join(half)} (lsk-client.sh sdk install <it> installs it "
            f"again; or {settings.HOST}'s user, in Android Studio's SDK Manager)") if half else ""


def sdk_auto_install():
    """After a failed build: install the SDK platforms and build-tools it asked for (LSK_SDK_AUTO_INSTALL=on).
    True when each was installed and the build may run again."""
    pkgs = [p for p in sdk_missing(jobio.job_log()) if sdk_pkg_state(p) != "ok"]
    if not pkgs or settings.CONF["LSK_SDK_AUTO_INSTALL"] != "on" or avds.cmdline_tools_missing() \
            or not all(AUTO_PKG.match(p) for p in pkgs):
        return False
    for p in pkgs:
        jobio.say(f"the build needs {p}, which {settings.HOST}'s SDK lacks{' (an unfinished install)' if sdk_pkg_state(p) != 'missing' else ''}: "
            f"installing it (LSK_SDK_AUTO_INSTALL=on) ...")
        try:
            ok, _ = sdk_install(p)                     # a stalled download is stopped there, and said
        except (jobio.Refuse, OSError) as e:           # the sdk lock busy
            jobio.say(f"{p}: not installed now: {e}")
            ok = False
        if not ok:
            jobio.say(f"{p} could not be installed here")
            return False
        jobio.say(f"{p}: installed")
    return True
