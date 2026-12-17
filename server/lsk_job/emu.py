# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Emulators: the AVDs here, their state, start and stop (cold, -read-only), the peer's own."""
import json
import os
import re
import shutil
import signal
import socket
import stat
import subprocess
import time
from pathlib import Path

from . import settings, avds, box, host, jobio, locks


# ----------------------------------------------------------------- emulators
def avd_names():
    r = jobio.run([settings.EMULATOR, "-list-avds"])
    return [l.strip() for l in r.stdout.splitlines() if l.strip() and not l.startswith("INFO")]


def emu_state(avd):
    f = settings.EMUS / f"{avd}.json"
    if not f.exists():
        return None
    d = json.loads(f.read_text())
    try:
        os.kill(d["pid"], 0)
        return d
    except OSError:
        try:
            f.unlink()
        except FileNotFoundError:
            return None                 # another job saw it go first, and wrote why
        last = last_stop(avd)
        if not last or last.get("time", 0) < d.get("started", 0):     # no stop from Lanstoke: it ended by itself
            why = exited_why(avd, d)
            note_stop(avd, d, why)
            settings.elog("AVD", f"avd {avd} ({d.get('serial')}, {d.get('peer')}) {why}")
        if d.get("adb"):
            clear_run_dir(avd)          # its namespace is gone: lsk-emud's folder (read-only) with it
        return None


# ----------------------------------------------------------------- why an AVD stopped (L-19)
def stops_dir():
    """emus/stopped/<avd>.json: why each AVD last stopped. A folder of its own: emus/*.json are running AVDs."""
    d = settings.EMUS / "stopped"
    d.mkdir(mode=0o700, exist_ok=True)
    return d


def note_stop(avd, d, why):
    """Write why an AVD of Lanstoke stops, before it goes (tmp + rename); a later refusal for it quotes this."""
    rec = {"avd": avd, "serial": d.get("serial"), "peer": d.get("peer"), "started": d.get("started"),
           "time": time.time(), "why": why}
    tmp = stops_dir() / f".{avd}.{os.getpid()}.tmp"
    tmp.write_text(json.dumps(rec))
    os.replace(tmp, stops_dir() / f"{avd}.json")


def last_stop(avd=None, serial=None):
    """The newest stop record of an AVD, or of whichever AVD last ran as a serial; None."""
    recs = []
    for f in ([stops_dir() / f"{avd}.json"] if avd else stops_dir().glob("*.json")):
        try:
            r = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        if avd or r.get("serial") == serial:
            recs.append(r)
    return max(recs, key=lambda r: r.get("time", 0), default=None)


def stop_text(r):
    """'avd <avd> stopped at <time>: <why>' for a refusal."""
    return f"avd {r['avd']} stopped at {time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(r['time']))}: {r['why']}"


def who_stops():
    """Who asks lsk-job to stop an AVD: a CLIENT (its key's name), the SERVER's user, or Lanstoke itself."""
    return {"local": f"{settings.HOST}'s user", "_system": "lsk"}.get(settings.PEER, f"CLIENT {settings.PEER}")


EXIT_LINE = re.compile(r"lsk-emud: the emulator exited (-?[0-9]+)")


def exited_why(avd, d):
    """Why an emulator Lanstoke started ended with no stop from Lanstoke: its exit code (lsk-emud's line, for an AVD of its
    own network) and its last ERROR and FATAL lines since this start."""
    text = ""
    try:
        with open(settings.LOGS / f"emu-{avd}.log", "rb") as f:
            size = f.seek(0, os.SEEK_END)
            start = d.get("log_from")                     # this start's first byte (a state from before: the tail)
            f.seek(start if isinstance(start, int) and 0 <= start <= size else max(0, size - 2_000_000))
            text = f.read(4_000_000).decode(errors="replace")
    except OSError:
        pass
    code = EXIT_LINE.findall(text)
    errs = []
    for line in text.splitlines():
        m = re.match(r"^\s*(?:ERROR|FATAL)\s*\|\s*(.+)$", line)
        if m and m.group(1).strip() not in errs:
            errs.append(m.group(1).strip())
    return ("the emulator exited without a stop from Lanstoke (no avd stop, idle stop or refusal)"
            + (f", exit code {code[-1]}" if code else ", exit code not known")
            + (f"; its last errors: {'; '.join(errs[-3:])[-300:]}" if errs else "")
            + f"; its log: avd log {avd}")


def port_busy(port):
    """True when something on this host already listens on 127.0.0.1:<port>."""
    with socket.socket() as s:
        s.settimeout(0.3)
        return s.connect_ex(("127.0.0.1", port)) == 0


def emu_save(avd, d):
    (settings.EMUS / f"{avd}.json").write_text(json.dumps(d))


def emu_touch(avd):
    d = emu_state(avd)
    if d:
        d["last_used"] = time.time()
        emu_save(avd, d)


GPU_MODES = ("swiftshader_indirect", "swiftshader")    # software rendering only: no host GPU or window here


def props(path):
    """KEY=VALUE lines of a .properties or .ini file, {} when it cannot be read."""
    out = {}
    try:
        for line in Path(path).read_text(errors="replace").splitlines():
            k, sep, v = line.partition("=")
            if sep:
                out[k.strip()] = v.strip()
    except OSError:
        pass
    return out


def emulator_version():
    return props(settings.SDK / "emulator" / "source.properties").get("Pkg.Revision", "unknown")


def avd_home():
    return Path(settings.CONF["ANDROID_AVD_HOME"] or os.environ.get("ANDROID_AVD_HOME")
                or Path(os.environ.get("ANDROID_USER_HOME") or settings.HOME / ".android") / "avd")


def avd_dir(avd):
    """The AVD's folder: its .ini's path= when that is a folder, else <AVD home>/<avd>.avd."""
    ini = props(avd_home() / f"{avd}.ini")
    return Path(ini["path"]) if ini.get("path") and Path(ini["path"]).is_dir() else avd_home() / f"{avd}.avd"


def avd_image(avd):
    """'<api>/<tag>/<abi> r<revision>' of the AVD's system image (its .ini, config.ini and the image's
    source.properties), or '' when they cannot be read."""
    d = avd_dir(avd)
    sysdir = props(d / "config.ini").get("image.sysdir.1", "").strip("/")
    if not sysdir or ".." in sysdir.split("/"):
        return ""
    rev = props(settings.SDK / sysdir / "source.properties").get("Pkg.Revision", "?")
    return f"{sysdir.removeprefix('system-images/')} r{rev}"


def check_avd(avd):
    if not settings.WORD.match(avd):
        raise jobio.Refuse("bad avd name")
    if avd not in avd_names():
        raise jobio.Refuse(f"avd '{avd}' not on {settings.HOST} (see: avd list)")


PROC = Path("/proc")


def avd_emulator_pid(avd):
    """The pid of an emulator process running <avd> on this host, whoever started it (Android Studio, a
    terminal, Lanstoke), or ''. Read from /proc, so it holds without the holders tool."""
    for p in PROC.iterdir():
        if not p.name.isdigit():
            continue
        try:
            argv = [a.decode(errors="replace") for a in (p / "cmdline").read_bytes().split(b"\0")]
        except OSError:
            continue
        if not argv or not (os.path.basename(argv[0]).startswith("qemu-system") or os.path.basename(argv[0]) == "emulator"):
            continue
        if f"@{avd}" in argv or any(a == "-avd" and b == avd for a, b in zip(argv, argv[1:])):
            return p.name
    return ""


def ensure_emu_memory(avd=None):
    """An emulator needs LSK_EMU_MIN_MB available, or its AVD's own RAM + 1 GB when that is more. This
    peer's idle box (warm Gradle + Kotlin daemons) is stopped to make room; a box that is building right
    now is left alone, and the start refused."""
    need = avds.avd_run_mb(avd) if avd else int(settings.CONF["LSK_EMU_MIN_MB"])
    if host.mem_avail_mb() >= need:
        return
    building = settings.PEER in locks.building_peers()
    if not building and box.box_stop() is not False:   # None: still exiting; the wait below covers it
        for _ in range(15):
            time.sleep(1)
            if host.mem_avail_mb() >= need:
                break
        jobio.say(f"stopped your idle box to free memory for the emulator ({host.mem_avail_mb()} MB available now)")
    if host.mem_avail_mb() < need:
        raise jobio.Refuse(f"low memory on {settings.HOST}: {host.mem_avail_mb()} MB available, an emulator "
                     + (f"of avd {avd} " if avd else "") + f"needs {need} MB")


AUTH_WAIT_S = 120        # a device "unauthorized" this long never accepts this host's adb key


# ----------------------------------------------------------------- an AVD's network of its own (S-3)
def run_dir(avd):
    """lsk-emud's folder for a running AVD: adb.sock (its own adb server), ctl.sock (its console words),
    net.sock and dns.sock (lsk-netd), ready. Read-only once ready; <dir>.tmp holds the adb server's log."""
    return settings.EMUS / f"{avd}.d"


def clear_run_dir(avd):
    for d in (run_dir(avd), Path(f"{run_dir(avd)}.tmp")):
        if d.exists():
            os.chmod(d, 0o700)
            shutil.rmtree(d, ignore_errors=True)


def state_of_serial(serial):
    for f in settings.EMUS.glob("*.json"):
        d = emu_state(f.stem)
        if d and d.get("serial") == serial:
            return d
    return None


FAIL_LINE = re.compile(r"^(?:(?:ERROR|FATAL)\s*\|\s*(.+)|(bwrap: .+)|(?:\S+ \S+ )?(lsk-emud: .+))$")


def start_failure(avd, log_from):
    """Why an emulator exited while avd start waited for it, from its log since this start: the emulator's
    ERROR and FATAL lines, bwrap's and lsk-emud's own (BACKLOG L-13), and for a cause Lanstoke knows, who fixes
    it and how. '' when the log says nothing."""
    try:
        with open(settings.LOGS / f"emu-{avd}.log", "rb") as f:
            f.seek(log_from)
            text = f.read(2_000_000).decode(errors="replace")
    except OSError:
        return ""
    found = []
    for line in text.splitlines():
        m = FAIL_LINE.match(line.strip())
        why = m and next(g for g in m.groups() if g)
        if why and "relays up; starting the emulator" not in why and "the emulator exited" not in why \
                and why not in found:
            found.append(why)
    out = f": {'; '.join(found)[-400:]}" if found else ""
    if m := re.search(r"unknown skin name '([^']*)'", text):
        # an AVD made in Android Studio names a skin folder (its SDK's skins/<name>); a headless AVD needs it too
        name, path = m.group(1), props(avd_dir(avd) / "config.ini").get("skin.path", "")
        ours = settings.SDK / "skins" / name
        out += (f". Its config.ini names the skin {name}" + (f" at {path}, which is not on {settings.HOST}" if path else "")
                + (f" ({ours} is: set skin.path to it in that config.ini)" if ours.is_dir() and str(ours) != path else "")
                + f". Only {settings.HOST}'s user can fix that AVD: in Android Studio's Device Manager, edit it, pick a"
                f" skin or none, save; or correct skin.path in its config.ini. Meanwhile use another AVD from avd list")
    return out


# ----------------------------------------------------------------- locks an emulator left in its AVD's folder (L-14)
PENDING = "is pending and timeout has expired"          # the emulator's FATAL when its AVD's lock looks held
LOCK_PID = re.compile(rb"^[0-9]{1,10}\0?\n?$")


class StaleLock(jobio.Refuse):
    """avd start: the emulator exited waiting for a lock in its AVD's folder (BACKLOG L-14)."""


def avd_pid_locks(avd):
    """The emulator's own lock files directly in the AVD's folder: <file>.lock holding its owner's pid (the
    emulator's filelock, e.g. hardware-qemu.ini.lock). Read without following links. [(name, pid, mtime)]."""
    try:
        dfd = os.open(avd_dir(avd), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return []
    found = []
    try:
        for name in sorted(os.listdir(dfd)):
            if not name.endswith(".lock"):
                continue
            try:
                st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
                if not stat.S_ISREG(st.st_mode) or not 0 < st.st_size <= 16:
                    continue                    # empty ones (multiinstance.lock) are flock files: nothing left in them
                fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
                try:
                    data = os.read(fd, 32)
                finally:
                    os.close(fd)
            except OSError:
                continue
            if LOCK_PID.match(data):
                found.append((name, int(data.strip(b"\0\n")), st.st_mtime))
    finally:
        os.close(dfd)
    return found


def locks_text(found):
    return ", ".join(f"{n} (pid {p}, {time.strftime('%Y-%m-%d %H:%M', time.localtime(t))})" for n, p, t in found)


def clear_stale_locks(avd, why):
    """Remove the emulator's pid locks from an AVD's folder, only while nothing runs that AVD: no Lanstoke state, no
    emulator process on this host (/proc), no local use. An emulator in a network of its own runs in a PID namespace
    of its own: a lock it could not remove (killed) holds a pid that the next start's namespace may give to another
    process, so the emulator takes the lock for held and gives up. The caller holds the emus lock. Logged in
    logs/avd-changes.log first. Returns (names removed, why nothing was removed)."""
    if emu_state(avd):
        return [], "Lanstoke runs that AVD"
    if pid := avd_emulator_pid(avd):
        return [], f"an emulator runs that AVD outside Lanstoke (pid {pid}): its lock is not stale"
    try:
        if who := locks.local_user(f"avd:{avd}"):
            return [], f"that AVD is in local use: {who}"
    except jobio.Refuse as e:
        return [], str(e)
    found = avd_pid_locks(avd)
    if not found:
        return [], "its folder holds no lock with a pid in it"
    avds.change_log(avd, f"stale emulator locks removed ({why}): {locks_text(found)}")
    removed = []
    try:
        dfd = os.open(avd_dir(avd), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return [], "its folder could not be opened"
    try:
        for name, _, _ in found:
            try:
                os.unlink(name, dir_fd=dfd)
                removed.append(name)
            except OSError:
                pass
    finally:
        os.close(dfd)
    return removed, ""


def lock_refusal(avd, msg, tried):
    """The refusal for an AVD whose emulator found its lock held: what Lanstoke saw, and who can go further."""
    left = avd_pid_locks(avd)
    return (f"{msg}. The emulator found a lock in that AVD's folder held (L-14): {tried}"
            + (f"; its lock files now: {locks_text(left)}" if left else "")
            + f". Only {settings.HOST}'s user can look further (the AVD's folder: {avd_dir(avd)}); meanwhile use another "
            f"AVD from avd list, or avd create one")


def own_ready(d):
    """An AVD's own adb socket may be used: lsk-emud wrote ready and made the folder read-only. Before that, or
    once the server is gone and the folder writable, an adb client would start a server of its own on that path,
    outside the namespace, and that one would see every device of this host."""
    sock = Path(d["adb"])
    try:
        return ((sock.parent / "ready").exists() and stat.S_IMODE(os.stat(sock.parent).st_mode) == 0o500
                and stat.S_ISSOCK(os.stat(sock).st_mode))
    except OSError:
        return False


def adb_argv(serial, *a):
    """adb for one of Lanstoke's emulators: its own adb server when it runs in a network of its own, else this
    host's (one started before LSK_NETWORK=own). Refused when no AVD of Lanstoke runs as that serial any more:
    an AVD of its own network leaves its port free on this host, where another emulator (the SERVER user's)
    may take the same serial. Refused too while its own server is not ready (see own_ready)."""
    d = state_of_serial(serial)
    if not d:
        last = last_stop(serial=serial)
        raise jobio.Refuse(f"no AVD of Lanstoke runs as {serial} (any more): "
                           + (f"{stop_text(last)}; avd start {last['avd']} again" if last else "it stopped; avd start it again"))
    if d.get("adb"):
        if not own_ready(d):
            raise jobio.Refuse(f"avd {d['avd']}: its own adb server is not ready, or gone; avd stop {d['avd']}, "
                               f"then avd start {d['avd']}")
        return [settings.ADB, "-L", f"localfilesystem:{d['adb']}", "-s", serial, *a]
    return [settings.ADB, "-s", serial, *a]


def console(serial, word):
    """A console word (kill, finger touch N, finger remove): through lsk-emud's ctl.sock for an AVD in a network
    of its own (adb emu reaches the console from the client's side, which cannot get in), else adb emu.
    Returns (rc, reply)."""
    d = state_of_serial(serial)
    if not d:
        return 1, f"KO: no AVD of Lanstoke runs as {serial}"
    if d.get("ctl"):
        try:
            with socket.socket(socket.AF_UNIX) as s:
                s.settimeout(30)
                s.connect(d["ctl"])
                s.sendall((word + "\n").encode())
                out = s.makefile().readline().strip()
            return (0 if out.startswith("OK") else 1), out
        except OSError as e:
            return 1, f"KO: {e}"
    r = jobio.run([settings.ADB, "-s", serial, "emu", *word.split()], timeout=20)
    return r.returncode, (r.stdout + r.stderr).strip()


def adb_state(serial):
    """The serial's state in `adb devices` (device, offline, unauthorized, ...), or '' when it is not listed
    (an AVD of its own network: also while its own adb server is not ready)."""
    d = state_of_serial(serial)
    if not d:
        return ""
    if d.get("adb"):
        if not own_ready(d):
            return ""
        argv = [settings.ADB, "-L", f"localfilesystem:{d['adb']}", "devices"]
    else:
        argv = [settings.ADB, "devices"]
    try:
        r = jobio.run(argv, timeout=15)
    except subprocess.TimeoutExpired:
        return ""
    for line in r.stdout.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[0] == serial:
            return parts[1]
    return ""


def emu_start(avd, quiet=False, gpu=None, change=None):
    """Start (or reuse) an emulator for this peer; return its serial. gpu: a mode from GPU_MODES that the
    caller asked for (None: the default for a new start, anything for a running one). change: a new start
    that changes the AVD for good, only for an AVD its setting in CHANGES lists and no emulator runs:
    'wipe' boots -read-only with -wipe-data after removing the snapshots (avd wipe); 'uninstall' boots
    writable, without -read-only, for avd_uninstall to remove an app from the stored data.
    An emulator that exits finding its AVD's lock held, with nothing running that AVD: its stale locks are
    removed and it starts once more (L-14)."""
    try:
        return start_once(avd, quiet, gpu, change)
    except StaleLock as e:
        with locks.Lock("emus", wait_s=60):
            removed, why_not = clear_stale_locks(avd, "avd start: the emulator found its lock held")
        if not removed:
            raise jobio.Refuse(lock_refusal(avd, str(e), f"Lanstoke removed nothing, since {why_not}")) from None
        jobio.say(f"avd {avd}: the emulator found a lock that an earlier emulator of it left (it was stopped hard); "
                  f"nothing runs that AVD, so Lanstoke removed {', '.join(removed)} (logged in avd-changes.log) and starts "
                  f"it once more")
        try:
            return start_once(avd, quiet, gpu, change)
        except StaleLock as e2:
            raise jobio.Refuse(lock_refusal(avd, str(e2), f"Lanstoke had removed {', '.join(removed)}, and it still "
                                                          "did not start")) from None


def start_once(avd, quiet=False, gpu=None, change=None):
    """emu_start's one try."""
    check_avd(avd)
    if change and avd in avds.created_avds() and avds.created_by(avd) not in (settings.PEER, "") and settings.PEER != "local" \
            and avd not in [n for n in re.split(r"[\s,]+", settings.CONF[avds.CHANGES[change]]) if n]:
        raise jobio.Refuse(f"avd {avd} was made for {avds.created_by(avd)} (avd create): only that CLIENT changes it for good")
    if change and avd not in avds.change_list(change):
        raise jobio.Refuse(f"avd {avd} may not be changed by avd {change} from a CLIENT: {settings.HOST}'s user lists the AVDs "
                     f"that may in {avds.CHANGES[change]} (lsk.local.conf)" + ("; none are listed" if not avds.change_list(change) else ""))
    with locks.Lock("emus", wait_s=60):
        d = emu_state(avd)
        if d and d.get("change"):
            raise jobio.Refuse(f"busy: {settings.HOST}/avd:{avd} is being changed for good (avd {d['change']}, asked by {d['peer']}); "
                         f"it stops when that ends")
        if d and change:
            raise jobio.Refuse(f"avd {avd} is running for you: avd stop {avd} first, then avd {change} {avd}" if d["peer"] == settings.PEER
                         else f"busy: {settings.HOST}/avd:{avd} in use by {d['peer']}")
        if d:
            if d["peer"] != settings.PEER:
                raise jobio.Refuse(f"busy: {settings.HOST}/avd:{avd} in use by {d['peer']}")
            if gpu and d.get("gpu", GPU_MODES[0]) != gpu:
                raise jobio.Refuse(f"avd {avd} runs with gpu={d.get('gpu', GPU_MODES[0])}; avd stop {avd} first, "
                             f"then avd start {avd} gpu={gpu}")
            emu_touch(avd)
            if not quiet:
                jobio.say(f"avd {avd} already running as {d['serial']}")
            return d["serial"]
        who = locks.local_user(f"avd:{avd}")       # Lanstoke does not run this AVD, so any use is local
        if who:
            raise jobio.Refuse(f"busy: {settings.HOST}/avd:{avd} in local use: {who}")
        if change and (pid := avd_emulator_pid(avd)):
            raise jobio.Refuse(f"busy: {settings.HOST}/avd:{avd} runs outside Lanstoke (emulator pid {pid}); an AVD is never changed "
                         f"for good under a running emulator")
        running = [r for r in (emu_state(f.stem) for f in settings.EMUS.glob("*.json")) if r]
        if len(running) >= int(settings.CONF["LSK_MAX_EMUS"]):
            raise jobio.Refuse(f"busy: {settings.HOST} already runs {len(running)} emulator(s) (max {settings.CONF['LSK_MAX_EMUS']}): "
                         + ", ".join(f"{r['avd']}({r['peer']})" for r in running))
        ensure_emu_memory(avd)
        used = {r["port"] for r in running}
        # skip ports Lanstoke's own emulators use, and any a local emulator listens on (console or adb port)
        port = next((p for p in range(5554, 5586, 2)
                     if p not in used and not port_busy(p) and not port_busy(p + 1)), None)
        if port is None:
            raise jobio.Refuse(f"busy: {settings.HOST} has no free emulator port (5554-5584)")
        own = box.net_own()
        if not own:
            # adb writes this host's key (~/.android/adbkey) on its first start: have it before the AVD boots
            # (an AVD's own adb server, with the same HOME, does that itself)
            jobio.run([settings.ADB, "start-server"], timeout=30)
        if change == "wipe":
            # Device Manager's Wipe Data: the snapshots go, then the emulator's -wipe-data resets the data,
            # cache and encryption key images (it does so even together with -read-only)
            avds.change_log(avd, "wipe")
            avds.remove_snapshots(avd)
        log_path = settings.LOGS / f"emu-{avd}.log"
        log_from = log_path.stat().st_size if log_path.exists() else 0     # this start's lines begin here
        log = open(log_path, "a")
        argv = ([settings.EMULATOR, "-avd", avd, "-port", str(port), "-no-window", "-no-audio",
                 "-no-boot-anim", "-gpu", gpu or GPU_MODES[0]]
                + ([] if change == "uninstall" else ["-read-only"])
                # cold: a -read-only AVD failed to load its snapshot on both machines tried,
                # and each failed load is written into the snapshot's own snapshot.pb
                + ["-no-snapshot-save", "-no-snapshot-load"] + (["-wipe-data"] if change == "wipe" else []))
        net = {}
        if own:
            # S-3: a network namespace of its own (lsk-emud inside: its own adb server, relays), the guest's
            # TCP through -http-proxy and its DNS to lsk-netd outside: public addresses only, never this host's
            # loopback (10.0.2.2), its adb server or the LAN
            clear_run_dir(avd)
            rd = run_dir(avd)
            rd.mkdir(mode=0o700, parents=True)
            argv = ["/usr/bin/python3", "-I", str(settings.HERE / "lsk-netd"), str(rd / "net.sock"),
                    str(settings.LOGS / f"net-avd-{avd}.log"), f"avd {avd} ({settings.PEER})", "--dns", str(rd / "dns.sock"),
                    "--", "bwrap", *box.AVD_NS,
                    "/usr/bin/python3", "-I", str(settings.HERE / "lsk-emud"), str(rd), settings.ADB, "--",
                    *argv, "-http-proxy", box.PROXY_URL, "-dns-server", "127.0.0.53"]
            net = {"net": "own", "adb": str(rd / "adb.sock"), "ctl": str(rd / "ctl.sock")}
        p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=log, stderr=log, env=settings.env_base,
                             start_new_session=True)
        serial = f"emulator-{port}"
        emu_save(avd, {"avd": avd, "peer": settings.PEER, "pid": p.pid, "port": port, "serial": serial,
                       "gpu": gpu or GPU_MODES[0], "started": time.time(), "last_used": time.time(), "log_from": log_from, **net,
                       **({"change": change} if change else {})})
    wiped = f" ({avd}'s data was wiped at its launch)" if change == "wipe" else ""
    jobio.say(f"wiping avd {avd}: its snapshots are removed, its data reset at launch; booting it once as {serial} to "
        f"check it ..." if change == "wipe" else
        f"booting avd {avd} writable, once, as {serial}: what changes in it now stays ..." if change == "uninstall" else
        f"starting avd {avd} as {serial} (headless, -read-only, cold: its disk images and snapshots stay "
        f"unchanged) ..." + ("" if not own else " In a network of its own: the app reaches public addresses only "
                             "(through Lanstoke's filter), never this host or its LAN."))
    t0, unauth_since = time.time(), None
    while time.time() - t0 < 600:
        if p.poll() is not None:
            note_stop(avd, {"serial": serial, "peer": settings.PEER, "started": t0},
                      f"the emulator exited at avd start (code {p.returncode}); its log: avd log {avd}")
            (settings.EMUS / f"{avd}.json").unlink(missing_ok=True)
            if own:
                clear_run_dir(avd)          # lsk-emud's folder (read-only) with its namespace
            why = start_failure(avd, log_from)
            raise (StaleLock if PENDING in why else jobio.Refuse)(
                f"avd {avd} did not start: the emulator exited (code {p.returncode}){wiped}" + why
                + f"; log: {settings.LOGS}/emu-{avd}.log on {settings.HOST}")
        state = adb_state(serial)
        # Booted = sys.boot_completed read through an authorised adb. A guest that does not accept this
        # host's adb key stays "unauthorized" for good (nobody can tap Allow on a headless AVD).
        if state == "unauthorized":
            unauth_since = unauth_since or time.time()
            if time.time() - unauth_since >= AUTH_WAIT_S:
                emu_stop(avd, why=f"stopped by Lanstoke: it stayed 'device unauthorized' for {AUTH_WAIT_S // 60} min at avd start")
                if change == "wipe":
                    raise jobio.Refuse(f"avd {avd} stayed 'device unauthorized' for {AUTH_WAIT_S // 60} min{wiped}: not "
                                 f"expected after a wipe; stopped it; details: avd log {avd}")
                # -skip-adb-auth does not help here: run for real (emulator 37.1.11, a Google Play AVD first booted
                # with another key), the guest stayed unauthorized; it only doubled the time to this refusal
                fix = (f"You may wipe it: avd wipe {avd} (erases its data; then it accepts {settings.HOST}'s key)"
                       if avds.wipe_allowed(avd) else
                       f"The SERVER's user makes the AVD on this host, or wipes its data once (server/README.md, Jobs)")
                raise jobio.Refuse(f"avd {avd} stayed 'device unauthorized' for {AUTH_WAIT_S // 60} min"
                             f": the AVD does not accept {settings.HOST}'s adb key (seen with a Google Play image whose data "
                             f"was booted on another machine: it trusts only that machine's key); stopped it. {fix}; "
                             f"details: avd log {avd}")
        else:
            unauth_since = None
        if state == "device":
            try:
                r = jobio.run(adb_argv(serial, "shell", "getprop", "sys.boot_completed"), timeout=15)
                if r.stdout.strip() == "1":
                    break
            except subprocess.TimeoutExpired:
                pass
        time.sleep(5)
    else:
        emu_stop(avd, why="stopped by Lanstoke: it did not boot in 10 min at avd start")
        raise jobio.Refuse(f"emulator {avd} did not boot in 10 min{wiped}")
    for k in ("window_animation_scale", "transition_animation_scale", "animator_duration_scale"):
        jobio.run(adb_argv(serial, "shell", "settings", "put", "global", k, "0"))
    jobio.run(adb_argv(serial, "shell", "input", "keyevent", "82"))
    # L-15: only in a -read-only boot (never a change boot: a writable one would keep it)
    notes = [] if change else quiet_setup(serial) + [n for n in [close_anr(serial)] if n]
    jobio.say(f"avd {avd} booted as {serial} in {time.time() - t0:.0f}s"
              + (f"; {'; '.join(notes)} (this session only: the AVD's data is unchanged)" if notes else ""))
    return serial


# ----------------------------------------------------------------- a dialog over the screen after a boot (L-15)
# google_apis images' setup app: at a first boot its "not responding" dialog sits over the app under test
SETUP_PKGS = ("com.google.android.googlesdksetup",)
ANR_FOCUS = re.compile(r"mCurrentFocus=Window\{\S+ \S+ Application Not Responding: ([A-Za-z0-9_.]+)\}")


def adb_text(serial, *a, timeout=30):
    """(exit code, stdout) of one adb call; (1, '') when it times out."""
    try:
        r = jobio.run(adb_argv(serial, *a), timeout=timeout)
        return r.returncode, r.stdout
    except subprocess.TimeoutExpired:
        return 1, ""


def quiet_setup(serial):
    """In a -read-only boot: the setup app, where the image has it, disabled and stopped for this session (the
    package list is Lanstoke's own, never a CLIENT's word). What was done, as phrases."""
    done = []
    for pkg in SETUP_PKGS:
        rc, out = adb_text(serial, "shell", "pm", "path", pkg)
        if rc == 0 and "package:" in out:
            _, said = adb_text(serial, "shell", "pm", "disable-user", "--user", "0", pkg)
            adb_text(serial, "shell", "am", "force-stop", pkg)
            done.append(f"{pkg} disabled" if "new state: disabled" in said
                        else f"{pkg} not disabled ({said.strip()[:120] or 'no answer'})")
    return done


def close_anr(serial):
    """A "not responding" dialog that has the focus, over the app under test: closed with CLOSE_SYSTEM_DIALOGS
    (BACK does not close it: seen for real on a System UI one), then HOME. What was done, or ''."""
    _, out = adb_text(serial, "shell", "dumpsys", "window")
    m = ANR_FOCUS.search(out)
    if not m:
        return ""
    adb_text(serial, "shell", "am", "broadcast", "-a", "android.intent.action.CLOSE_SYSTEM_DIALOGS")
    adb_text(serial, "shell", "input", "keyevent", "KEYCODE_HOME")
    time.sleep(1)
    _, out = adb_text(serial, "shell", "dumpsys", "window")
    still = ANR_FOCUS.search(out)
    return (f"a 'not responding' dialog of {m.group(1)} had the focus: "
            + (f"still there after CLOSE_SYSTEM_DIALOGS (of {still.group(1)}): screens may show it" if still
               else "closed (CLOSE_SYSTEM_DIALOGS, HOME)"))


def pid_alive(pid):
    """True while the process runs. A child of this process that ended is reaped here: until then it is a
    zombie that kill(pid, 0) still finds (avd wipe and avd uninstall stop the emulator they started)."""
    try:
        if os.waitpid(pid, os.WNOHANG)[0] == pid:
            return False
    except ChildProcessError:
        pass
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def emu_stop(avd, by_reaper=False, wait_s=20, why=None):
    """Ask the emulator to quit (adb emu kill) and wait up to wait_s for it; kill it only after that.
    why: the reason, written before it goes (L-19); a refusal for that AVD later quotes it.
    Returns False if it was not running, "killed" if it had to be killed, else True."""
    d = emu_state(avd)
    if not d:
        return False
    if not by_reaper and d["peer"] != settings.PEER and settings.PEER != "local":
        raise jobio.Refuse(f"avd {avd} belongs to {d['peer']}")
    note_stop(avd, d, why or f"stopped by {who_stops()}")
    try:
        console(d["serial"], "kill")
    except subprocess.TimeoutExpired:
        pass
    killed = False
    for _ in range(wait_s):
        if not pid_alive(d["pid"]):
            break
        time.sleep(1)
    else:
        try:
            os.killpg(d["pid"], signal.SIGKILL)
            killed = True
        except OSError:
            pass
    (settings.EMUS / f"{avd}.json").unlink(missing_ok=True)
    if d.get("adb"):
        clear_run_dir(avd)
    if killed:
        # a killed emulator leaves its pid locks in the AVD's folder; in a PID namespace of its own (an AVD of its own
        # network) the next start may take one for held (L-14): removed once its processes are gone
        for _ in range(10):
            if not avd_emulator_pid(avd):
                break
            time.sleep(1)
        try:
            with locks.Lock("emus", wait_s=60):
                clear_stale_locks(avd, "Lanstoke killed its emulator, which had no time to remove them")
        except jobio.Refuse:
            pass
    return "killed" if killed else True


def my_emu(avd):
    check_avd(avd)
    d = emu_state(avd)
    if not d:
        last = last_stop(avd)
        raise jobio.Refuse(f"avd {avd} is not running (avd start {avd})" + (f"; {stop_text(last)}" if last else ""))
    if d.get("change"):
        raise jobio.Refuse(f"avd {avd} is being changed for good (avd {d['change']}); it stops when that ends")
    if d["peer"] != settings.PEER and settings.PEER != "local":
        raise jobio.Refuse(f"avd {avd} belongs to {d['peer']}")
    emu_touch(avd)
    return d["serial"]
