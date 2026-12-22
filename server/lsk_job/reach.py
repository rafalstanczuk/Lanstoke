# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""reach: the reach barrier (S-10). Nothing Lanstoke runs outside a box for a CLIENT (an AVD's emulator, its own adb
server, lsk-emud) reaches the SERVER user's session or files beyond what it needs:

- avd_view: a view of this host built from an empty root, read-only but for the AVD's own folders, with an
  environment of its own (no SSH_AUTH_SOCK, DBUS_SESSION_BUS_ADDRESS, DISPLAY or the like);
- audit: before each AVD start and each box start, a probe runs inside the very bwrap argv the start then uses. It
  looks for this host's UNIX sockets and named pipes, writable folders of this host other than the sandbox's own, the
  SERVER user's and Lanstoke's files by their identity (device and inode), this host's network, and the environment.
  Anything found refuses the start (fail closed, and so does a probe that cannot run): the CLIENT is told only the
  kind, errors.log (REACH) the paths.

A box's own view is built in box.py (box_view); its start is audited here the same way."""
import json
import os
import re
import select
import signal
import subprocess
import time
from pathlib import Path

from . import settings, jobio

AUDIT_TIMEOUT_S = 180            # a cold walk of a large SDK on a slow disk; past it the start is refused
STATE = "reach.json"             # the last audit's verdict, for status (under settings.LSK)
DEV_NODES = ("null", "zero", "full", "random", "urandom", "tty")
ENV_ADDED = ("PWD", "LC_CTYPE")  # what bwrap (PWD) and Python's C locale coercion (LC_CTYPE) add inside


def both(p):
    """A path as named and, when it differs, as it really is: a view binds both, so either name works inside."""
    p = str(p)
    r = os.path.realpath(p)
    return [p] if r == p else [p, r]


def system_ops():
    """/usr and /etc read-only as this host has them; /bin, /sbin and /lib* as its merged-/usr links, or read-only.
    /etc/resolv.conf links into /run on most hosts: that one file is bound, never its folder (resolved's own sockets
    are there)."""
    ops = [("ro", "/usr", "/usr"), ("ro", "/etc", "/etc")]
    for p in ("/bin", "/sbin", "/lib", "/lib32", "/lib64", "/libx32"):
        if os.path.islink(p):
            ops.append(("symlink", os.readlink(p), p))
        elif os.path.isdir(p):
            ops.append(("ro", p, p))
    conf = os.path.realpath("/etc/resolv.conf")
    if os.path.isfile(conf) and not conf.startswith(("/etc/", "/usr/")):
        ops.append(("ro", conf, conf))
    return ops


def dev_ops():
    """/dev of an AVD's view: a tmpfs with the plain nodes, /dev/kvm (the emulator's), its own /dev/shm; no USB, no
    camera or sound, no terminal of this host's user. Built node by node: bwrap's --dev would mount a devpts, and for
    that it nests a second user namespace, whose capabilities no longer cover the network namespace, so lsk-emud
    could not take the DNS port (53) there."""
    ops = [("tmpfs", None, "/dev"), ("tmpfs", None, "/dev/shm")]
    ops += [("dev", f"/dev/{n}", f"/dev/{n}") for n in (*DEV_NODES, "kvm") if os.path.exists(f"/dev/{n}")]
    ops += [("symlink", "/proc/self/fd", "/dev/fd")] + [("symlink", f"/proc/self/fd/{i}", f"/dev/{n}")
                                                       for i, n in enumerate(("stdin", "stdout", "stderr"))]
    return ops


def ops_argv(ops):
    """bwrap options for ops, a folder before what is mounted in it (a stable sort by depth)."""
    out = []
    for op, src, dest in sorted(ops, key=lambda o: len(Path(o[2]).parts)):
        out += {"ro": ["--ro-bind", src, dest], "rw": ["--bind", src, dest], "dev": ["--dev-bind", src, dest],
                "tmpfs": ["--tmpfs", dest], "dir": ["--perms", "0700", "--dir", dest], "proc": ["--proc", dest],
                "devfs": ["--dev", dest], "symlink": ["--symlink", src, dest]}[op]
    return out


def view_of(ops, ns, env, net, popen_env=None, clearenv=True, sources=(), setup_ns=False):
    """A view: its bwrap options (argv), and what the audit needs to know of it: the folders it may write (rw), the
    paths bound as they are (same: meant to show), every path it mounts (dests), whether it has a network of its own,
    the names its environment may have. env: set inside (--setenv); with clearenv, nothing else is (--clearenv), else
    the started process's own environment (popen_env) goes in too. sources: paths a setting or a file names (the SDK,
    an AVD's folder), which the audit refuses when they are or hold the SERVER user's secrets (secret_in). setup_ns:
    its network namespace is set up from outside before anything runs in it (lsk-netd --setup-ns; view_run); lo6
    (avd_view's, from LSK_AVD_MOBILE_DATA): that setup gives lo fd00::1 too (--lo6)."""
    popen_env = popen_env or {"PATH": "/usr/bin:/bin"}
    argv = ops_argv(ops) + ns + (["--clearenv"] if clearenv else [])
    argv += [x for k, v in sorted(env.items()) for x in ("--setenv", k, v)]
    return {"argv": argv, "rw": sorted({d for op, _, d in ops if op == "rw"}),
            "same": sorted({d for op, s, d in ops if op in ("ro", "rw", "dev") and s == d}),
            "dests": sorted({d for op, _, d in ops if op != "symlink"}), "net": net, "sources": [str(s) for s in sources if s],
            "env": sorted(set(env) | (set() if clearenv else set(popen_env))), "popen_env": popen_env, "setup_ns": setup_ns,
            "lo6": False}


NS_WAIT_S = 30


def parent_of(pid):
    with open(f"/proc/{pid}/stat", "rb") as f:
        return int(f.read().rsplit(b")", 1)[1].split()[1])


def first_pidfd(p, pid):
    """A pidfd of the first process of bwrap's (Popen p) sandbox, pid from its --info-fd, opened while its parent is
    p; else None. Signalled through it, it is that very process even once bwrap is gone (it is then reparented) or
    the pid is reused."""
    fd = os.pidfd_open(pid)
    try:
        if parent_of(pid) == p.pid:
            return fd
    except (OSError, ValueError, IndexError):
        pass
    os.close(fd)
    return None


def end_blocked(p, pfd=None):
    """End a bwrap (Popen p) whose sandbox still waits on --block-fd: first its sandbox's first process, through pfd
    (first_pidfd's) or, before bwrap named it, as a child of p (through a pidfd, while its parent is p), then bwrap
    itself. Killing bwrap alone leaves that process waiting (--die-with-parent is not set yet), and at the block fd's
    end of file it would go on."""
    if pfd is not None:
        try:
            signal.pidfd_send_signal(pfd, signal.SIGKILL)
        except OSError:
            pass
    try:
        pids = [int(x) for x in open(f"/proc/{p.pid}/task/{p.pid}/children").read().split()]
    except (OSError, ValueError):
        pids = []
    for pid in pids:
        try:
            fd = os.pidfd_open(pid)
        except OSError:
            continue
        try:
            if parent_of(pid) == p.pid:
                signal.pidfd_send_signal(fd, signal.SIGKILL)
        except (OSError, ValueError, IndexError):
            pass
        finally:
            os.close(fd)
    try:
        p.kill()
    except OSError:
        pass


def ns_setup_argv(pid, ino):
    """What sets up the network namespace bwrap made (its first process pid, the namespace's inode), from outside."""
    return ["/usr/bin/python3", "-I", str(settings.HERE / "lsk-netd"), "--ns-setup-in", str(int(pid)), str(int(ino))]


def view_run(view, tail, input=None, timeout=60, env=None):
    """bwrap with the view's options and tail as its command: (exit code, stdout, stderr). A view whose network
    namespace is set up from outside (setup_ns, an AVD's) waits on bwrap's --block-fd while lsk-netd --ns-setup-in
    sets it up (port 53 unprivileged; fd00::1 on lo with the view's lo6), as lsk-netd --setup-ns does for the AVD's
    chain: what runs in
    it, a probe too, sees what the chain will. Not set up: exit 1, why on stderr, nothing ran. Any exception meanwhile
    (a stop) ends the blocked sandbox too, before it could go on, and is raised again."""
    if not view.get("setup_ns"):
        r = subprocess.run(["bwrap", *view["argv"], *tail], input=input, capture_output=True, text=True,
                           timeout=timeout, env=env)
        return r.returncode, r.stdout, r.stderr
    info_r, info_w = os.pipe()
    block_r, block_w = os.pipe()
    p = pfd = None
    try:
        p = subprocess.Popen(["bwrap", "--info-fd", str(info_w), "--block-fd", str(block_r), *view["argv"], *tail],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env,
                             pass_fds=(info_w, block_r))
        fd, info_w = info_w, None    # bwrap's ends of the pipes: closed here, or (an exception before) in finally
        os.close(fd)
        fd, block_r = block_r, None
        os.close(fd)
        why, info, t0 = "", b"", time.time()
        while not info.rstrip().endswith(b"}") and time.time() - t0 < NS_WAIT_S:
            if select.select([info_r], [], [], 1)[0]:
                got = os.read(info_r, 4096)
                if not got:
                    break
                info += got
        try:
            d = json.loads(info)
            first = int(d["child-pid"])
            pfd = first_pidfd(p, first)
            if pfd is None:
                why = f"bwrap's first process ({first}) is not its own"
            else:
                r = subprocess.run([*ns_setup_argv(first, d["net-namespace"]), *(["--lo6"] if view.get("lo6") else [])],
                                   capture_output=True, text=True, timeout=NS_WAIT_S, env=settings.env_base)
                why = "" if r.returncode == 0 else (r.stderr.strip() or f"exit {r.returncode}").splitlines()[-1]
        except (ValueError, KeyError, TypeError, OSError, subprocess.TimeoutExpired) as e:
            why = f"bwrap named no namespace ({type(e).__name__})"
        if why:
            end_blocked(p, pfd)            # before block_w closes: at its end of file bwrap would go on
        else:
            os.write(block_w, b"1")
    except BaseException:
        if p is not None:
            end_blocked(p, pfd)
            try:
                p.communicate(timeout=10)
            except (OSError, ValueError, subprocess.TimeoutExpired):
                pass
        raise
    finally:
        for fd in (info_w, block_r, block_w, info_r, pfd):
            if fd is not None:
                os.close(fd)
    if why:
        p.communicate()
        return 1, "", f"its network namespace could not be set up: {why}"
    try:
        out, err = p.communicate(input, timeout=timeout)
    except subprocess.TimeoutExpired:
        p.kill()
        p.communicate()
        raise
    return p.returncode, out, err


def adb_key_dir():
    return Path(os.environ.get("ANDROID_USER_HOME") or settings.HOME / ".android")


def ensure_adb_key(what):
    """This host's adb key: an AVD's own adb server signs with it (the guest trusts it). Made once with adb keygen when
    missing; the view binds it read-only (it was made on the real disk by that server, when the AVD saw all of it)."""
    key = adb_key_dir() / "adbkey"
    if not key.is_file():
        key.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        try:
            jobio.run([settings.ADB, "keygen", str(key)], timeout=60)
        except (OSError, subprocess.TimeoutExpired):
            pass
    if not key.is_file():
        settings.elog("REACH", f"{what}: no adb key at {key}, and adb keygen made none")
        raise jobio.Refuse(f"{what}: this host has no adb key and could not make one; tell the SERVER's user "
                           f"(errors.log, REACH)")
    return key


def avd_view(avd=None, ini=None, avd_dir=None, rd=None, rtmp=None, avd_home=None, config_ro=False):
    """The view an AVD's chain runs in, in a network of its own (S-3): lsk-netd's bwrap, then lsk-emud, its adb server
    and the emulator. Read-only: /usr, /etc, /bin, /lib* (as this host has them), /sys (the emulator reads the CPUs
    there), the SDK (the emulator and adb), lsk-emud, the AVD's .ini, this host's adb key and its .pub (the adb server
    signs with it; the emulator gives the .pub to the guest), and its run folder: lsk-netd's sockets, made and sealed
    outside the view, which the view uses but can never replace (S-10). Read-write, of this host: only the AVD's
    folder (its locks, and what a writable boot changes) and <run>.tmp (the adb server's log, and the view's /tmp: a
    -read-only AVD's overlays grow there, on disk). Private (memory, gone with the view): HOME
    (the emulator writes its settings and its console token there; lsk-emud reads that token from the same HOME),
    /run (an empty /run/user/<uid> for XDG_RUNTIME_DIR), /dev/shm. Without an AVD: the same view with /tmp private,
    for status's probe."""
    home = str(settings.HOME)
    uid = os.getuid()
    andr = f"{home}/.android"
    ops = [*system_ops(), ("ro", "/sys", "/sys"), ("proc", None, "/proc"), *dev_ops(),
           ("tmpfs", None, "/run"), ("dir", None, f"/run/user/{uid}"), ("tmpfs", None, home), ("dir", None, andr)]
    ops.append(("rw", str(Path(rtmp) / "tmp"), "/tmp") if rtmp else ("tmpfs", None, "/tmp"))
    for p in both(settings.SDK):
        ops.append(("ro", p, p))
    emud = str(settings.HERE / "lsk-emud")
    ops.append(("ro", emud, emud))
    for f in ("adbkey", "adbkey.pub"):
        if (adb_key_dir() / f).is_file():
            ops.append(("ro", str(adb_key_dir() / f), f"{andr}/{f}"))
    if ini and os.path.isfile(ini):
        ops += [("ro", p, p) for p in both(ini)]
    if rd and os.path.isdir(rd):
        ops += [("ro", p, p) for p in both(rd)]
    for d in (avd_dir, rtmp):
        if d and os.path.isdir(d):
            ops += [("rw", p, p) for p in both(d)]
    # config_ro (a -read-only boot, which may not change the AVD): its config.ini read-only, so nothing in the view
    # rewrites what the SERVER user's own emulator reads later. A boot that changes the AVD (wipe, uninstall) keeps it
    # writable: the emulator may write it then
    cfg = os.path.join(str(avd_dir), "config.ini") if avd_dir else ""
    if config_ro and cfg and os.path.isfile(cfg) and not os.path.islink(cfg):
        ops += [("ro", os.path.join(p, "config.ini"), os.path.join(p, "config.ini")) for p in both(avd_dir)]
    env = {"PATH": "/usr/bin:/bin", "HOME": home, "TMPDIR": "/tmp", "XDG_RUNTIME_DIR": f"/run/user/{uid}",
           "ANDROID_HOME": str(settings.SDK), "ANDROID_SDK_ROOT": str(settings.SDK), "ANDROID_USER_HOME": andr,
           "ANDROID_EMULATOR_HOME": andr}
    if avd_home:
        env["ANDROID_AVD_HOME"] = str(avd_home)
    for k, v in os.environ.items():
        if k in ("LANG", "LANGUAGE", "TZ", "USER", "LOGNAME") or k.startswith("LC_"):
            env[k] = v
    # no capability in the view at all (the audit checks every set is empty): its network namespace is set up from
    # outside (setup_ns: lsk-netd --setup-ns, view_run), port 53 made unprivileged there for lsk-emud's DNS; lo gets
    # fd00::1 there only with LSK_AVD_MOBILE_DATA=on (lo6: the modem; see MODEM_GONE in emu.py)
    ns = ["--unshare-user", "--unshare-pid", "--unshare-net", "--die-with-parent", "--remount-ro", "/"]
    # no --disable-userns: it nests a user namespace, not tried yet with a real emulator. Nothing in the view can
    # uncover what it hides even so: mounts a nested namespace inherits are locked
    # what lsk.local.conf and the AVD's .ini name: never the SERVER user's home, keys or Lanstoke's own files
    view = view_of(ops, ns, env, net=True, sources=(settings.SDK, ini, avd_dir, avd_home), setup_ns=True)
    view["lo6"] = settings.CONF["LSK_AVD_MOBILE_DATA"] == "on"
    return view


# ---------------------------------------------------------------------------------------------- the audit
def kinds():
    """(path or prefix, kind) pairs: what a finding is called to a CLIENT (never its path). A prefix ending in '-'
    matches names that start with it."""
    home, lsk = str(settings.HOME), str(settings.LSK)
    xdg = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    out = [(home, "the SERVER user's files"), (lsk, "Lanstoke's own files (its token, other CLIENTs' work)"),
           (xdg, "the SERVER user's session sockets"), (f"{xdg}/bus", "the SERVER user's session bus"),
           (f"{xdg}/gnupg", "a gpg agent"), (f"{home}/.gnupg", "the SERVER user's gpg keys and agent"),
           (f"{home}/.ssh", "the SERVER user's ssh keys"), (f"{xdg}/keyring", "an ssh agent"),
           (f"{xdg}/openssh_agent", "an ssh agent"), (f"{xdg}/gcr", "an ssh agent"), ("/tmp/ssh-", "an ssh agent"),
           (f"{xdg}/wayland-", "a Wayland display"), ("/tmp/.X11-unix", "an X11 display"),
           ("/run/dbus", "the system bus"), ("/var/run/dbus", "the system bus"), ("/run", "this host's services")]
    if os.environ.get("SSH_AUTH_SOCK"):
        out.append((os.environ["SSH_AUTH_SOCK"], "an ssh agent"))
    bus = os.environ.get("DBUS_SESSION_BUS_ADDRESS", "")
    if bus.startswith("unix:path="):
        out.append((bus[len("unix:path="):].split(",")[0], "the SERVER user's session bus"))
    return out


def ident(p):
    """(device, inode) of what p is (links followed), or None."""
    try:
        s = os.stat(p)
        return s.st_dev, s.st_ino
    except OSError:
        return None


def chain(p):
    """Identities of what p is and of each folder above it, up to /: what holds it, whatever it is called. [] when
    p is not there (a secret this host does not have holds nothing)."""
    r = Path(os.path.realpath(p))
    first = ident(r)
    return [first, *(i for i in map(ident, r.parents) if i)] if first else []


def mountinfo():
    """(device major:minor, root, mount point) of each mount this process sees, in mount order (a later one on top):
    root is the folder of that device's filesystem shown at the mount point."""
    def dec(s):
        return re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), s)
    out = []
    try:
        with open("/proc/self/mountinfo") as f:
            for line in f:
                x = line.split()
                root = dec(x[3])
                out.append((x[2], Path(root[:-len(" (deleted)")] if root.endswith(" (deleted)") else root), Path(dec(x[4]))))
    except (OSError, IndexError):
        pass
    return out


def fs_place(r, mounts):
    """(device, path in that device's filesystem) of real path r, by the mount it lies in (the deepest, the top one),
    or None."""
    best = None
    for dev, root, mp in mounts:
        if r.is_relative_to(mp) and (best is None or len(mp.parts) >= len(best[2].parts)):
            best = (dev, root, mp)
    return (best[0], best[1] / r.relative_to(best[2])) if best else None


def secret_paths():
    """(path, lying in it refused too): the SERVER user's home folder (a path in it is fine: the SDK is there) and
    ~/.android (fine below it: an AVD home is ~/.android/avd), and ~/.config, ~/.ssh, ~/.gnupg and Lanstoke's home,
    nothing below which may show (~/.config holds tokens: gh, cloud tools, browsers)."""
    home = settings.HOME
    return [(home, False), (home / ".android", False), (home / ".config", True), (home / ".ssh", True),
            (home / ".gnupg", True), (settings.LSK, True)]


def secret_in(p):
    """(why, the secret) when path p must not be bound into a view, else ('', None): it is or holds one of secret_paths(),
    or lies in one that refuses that too (the rule a box's JDK goes by as well). By name (real paths), and by identity
    (device and inode): the real folder behind a link, a folder bind-mounted at another path, a mount below p are all
    seen. For those that refuse lying in them, by mount too (device and the folder of its filesystem a mount shows):
    p within a mount of something in one, or holding such a mount below it (~/.ssh/<folder>, a key file). A path
    not there (yet) is judged by its name and by the folders that would hold it. A hard link to a file in one is
    not chased: only the SERVER user can make one."""
    r = Path(os.path.realpath(p))
    src = [ident(r), *(i for i in map(ident, r.parents) if i)]     # [0] is None when p is not there
    mounts = mountinfo()
    below = [(dev, root, mp) for dev, root, mp in mounts if mp != r and mp.is_relative_to(r)]
    below_ids = [i for i in (ident(mp) for _, _, mp in below) if i]
    at = fs_place(r, mounts)
    for secret, strict in secret_paths():
        s, sch = Path(os.path.realpath(secret)), chain(secret)
        if strict and (r.is_relative_to(s) or (sch and sch[0] in src)):
            return f"{r} is or lies in {secret}", secret
        if s.is_relative_to(r) or (src[0] and src[0] in sch):
            return f"{r} is or holds {secret}", secret
        if any(i in sch for i in below_ids):
            return f"{r} holds a mount of {secret}", secret
        if strict and sch and (sp := fs_place(s, mounts)):
            if at and at[0] == sp[0] and at[1].is_relative_to(sp[1]):
                return f"{r} lies in a mount of {secret}", secret
            if any(dev == sp[0] and root.is_relative_to(sp[1]) for dev, root, _ in below):
                return f"{r} holds a mount of something in {secret}", secret
    return "", None


def path_kind(p, default):
    """What a path of this host is called to a CLIENT: the longest prefix of kinds() it lies under."""
    best = ("", default)
    for pre, k in kinds():
        if (p == pre or p.startswith(pre.rstrip("/") + "/") or (pre.endswith("-") and p.startswith(pre))) \
                and len(pre) > len(best[0]):
            best = (pre, k)
    return best[1]


def named():
    """Paths of this host worth naming in the audit whatever the view binds: agents, buses, displays, keys, ~/.config
    and ~/.android (the view binds only this host's adb key from there, file by file), and Lanstoke's token and
    socket."""
    home = settings.HOME
    xdg = Path(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}")
    out = [xdg / "bus", home / ".ssh", home / ".gnupg", home / ".config", home / ".android", Path("/run/dbus/system_bus_socket"),
           settings.LSK / "server.token", *(xdg / "gnupg").glob("*"), *home.glob(".gnupg/S.*"),
           *Path("/tmp/.X11-unix").glob("*"), *xdg.glob("wayland-*"), *Path("/tmp").glob("ssh-*/agent.*")]
    for k in ("SSH_AUTH_SOCK", "LSK_SOCKET"):
        if os.environ.get(k):
            out.append(Path(os.environ[k]))
    return out


def targets(view):
    """[path, dev, ino]: what of this host must not show at its own path in the view. From / down every folder the
    view's paths lie in (and each path it mounts from elsewhere or makes private), each entry this host has there;
    a path bound as it is (meant to show) is neither listed nor entered. /proc, /sys and /dev are the view's own."""
    same = set(view["same"])
    walk_into = set(view["dests"]) - same
    for d in view["dests"]:
        walk_into.update(str(p) for p in Path(d).parents)
    seen, out = set(), []

    def add(p):
        try:
            s = os.lstat(p)
        except OSError:
            return
        if p not in seen:
            seen.add(p)
            out.append([p, s.st_dev, s.st_ino])
    for d in sorted(walk_into, key=lambda p: len(Path(p).parts)):
        if (d in same or d == "/proc" or d.startswith(("/proc/", "/sys", "/dev")) or os.path.islink(d)
                or any(d.startswith(s + "/") for s in same)):
            continue
        try:
            names = os.listdir(d)
        except OSError:
            continue
        for n in names:
            p = os.path.join(d, n)
            if p not in same:
                add(p)
    for p in named():              # by name, wherever it is: under a path the view binds as it is too
        add(str(p))
    return out


def host_devs():
    """The devices (major:minor) of this host's mounts: a mount in the view on one of them shows this host's files;
    one on another is the view's own (a tmpfs, its /proc)."""
    with open("/proc/self/mountinfo") as f:
        return sorted({line.split()[2] for line in f})


# Runs inside the view (python3 -I -c), reads its task on stdin, prints one JSON line: what it found.
PROBE = r'''
import json, os, re, stat, sys, time
a = json.load(sys.stdin)
t0, found, n = time.time(), [], 0
def under(p, r):
    return p == r or p.startswith(r.rstrip("/") + "/")
def kind(p, default):
    best = ("", default)
    for pre, k in a["kinds"]:
        if (under(p, pre) or (pre.endswith("-") and p.startswith(pre))) and len(pre) > len(best[0]):
            best = (pre, k)
    return best[1]
def note(k, p):
    if len(found) < 40 and [k, p] not in found:
        found.append([k, p])
for p, dev, ino in a["targets"]:
    try:
        s = os.lstat(p)
    except OSError:
        continue
    if (s.st_dev, s.st_ino) == (dev, ino):
        note(kind(p, "this host's files"), p)
mounts = []
for line in open("/proc/self/mountinfo"):
    f = line.split(" - ")[0].split()
    mp = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), f[4])
    mounts.append(mp)
    if "rw" in f[5].split(",") and f[2] in a["host_devs"] and mp not in a["rw"]:
        try:
            m = os.stat(mp).st_mode
            if stat.S_ISCHR(m) or stat.S_ISBLK(m):
                continue
        except OSError:
            pass
        note(kind(mp, "a writable folder of this host"), mp)
skip = set(a["rw"]) | {"/proc", "/sys"}
starts = ["/"] + [m for m in mounts if m not in skip and not under(m, "/proc") and not under(m, "/sys")
                  and any(under(m, s) for s in skip)]
for top in starts:
    stack = [top]
    while stack:
        d = stack.pop()
        try:
            it = os.scandir(d)
        except OSError:
            continue
        with it:
            for e in it:
                n += 1
                if e.path in skip:
                    continue
                try:
                    if e.is_dir(follow_symlinks=False):
                        stack.append(e.path)
                    elif not e.is_file(follow_symlinks=False) and not e.is_symlink():
                        m = e.stat(follow_symlinks=False).st_mode
                        if stat.S_ISSOCK(m):
                            note(kind(e.path, "a UNIX socket of this host"), e.path)
                        elif stat.S_ISFIFO(m):
                            note(kind(e.path, "a named pipe of this host"), e.path)
                except OSError:
                    pass
if a["netns"]:
    s = os.stat("/proc/self/ns/net")
    if [s.st_dev, s.st_ino] == a["netns"]:
        note("this host's own network (its loopback services, this host's adb server among them)", "network namespace")
caps = dict(l.split(":", 1) for l in open("/proc/self/status") if l.startswith(("Cap", "NoNewPrivs")))
if any(int(caps.get(k, "1"), 16) for k in ("CapInh", "CapPrm", "CapEff", "CapBnd", "CapAmb")) \
        or caps.get("NoNewPrivs", "").strip() != "1":
    note("capabilities in its sandbox", "capabilities " + " ".join(f"{k}={v.strip()}" for k, v in sorted(caps.items())))
if a["netsetup"]:
    devs = sorted(l.split(":")[0].strip() for l in open("/proc/net/dev").readlines()[2:])
    try:
        v6 = sorted((l.split()[0], l.split()[-1]) for l in open("/proc/net/if_inet6"))
    except OSError:
        v6 = []
    port = open("/proc/sys/net/ipv4/ip_unprivileged_port_start").read().strip()
    lo6 = {("fd00" + "0" * 27 + "1", "lo")} if a["lo6"] else set()
    if devs != ["lo"] or not set(v6) <= {("0" * 31 + "1", "lo")} | lo6 or port != a["netsetup"]:
        note("a network other than the one Lanstoke sets up for it", f"network {devs} {v6} ports from {port}")
for k in os.environ:
    if k not in a["env"]:
        note("the SERVER user's session, through its environment", "environment " + k)
print(json.dumps({"found": found, "walked": n, "secs": round(time.time() - t0, 2)}))
'''


def save_state(ok, kind, secs):
    try:
        jobio.write_record(settings.LSK / STATE, {"when": time.time(), "ok": ok, "kind": kind, "secs": secs})
    except OSError:
        pass


def audit(view, what):
    """Run the probe in the view; Refuse (fail closed) when it finds anything, or cannot run. what: 'avd <name>' or
    'your box', as the CLIENT reads it."""
    for src in view.get("sources", ()):
        why, secret = secret_in(src)
        if why:
            kind = path_kind(str(secret), "the SERVER user's files")
            settings.elog("REACH", f"{what}: its view would bind {src}: {why}")
            save_state(False, kind, 0)
            raise jobio.Refuse(f"{what}: its sandbox could reach {kind} on this host; tell the SERVER's user")
    s = os.stat("/proc/self/ns/net")
    task = {"targets": targets(view), "kinds": kinds(), "rw": view["rw"], "host_devs": host_devs(),
            "netns": [s.st_dev, s.st_ino] if view["net"] else None, "env": [*view["env"], *ENV_ADDED],
            "netsetup": "53" if view.get("setup_ns") else "", "lo6": bool(view.get("lo6"))}
    t0 = time.time()
    got, why = None, ""
    try:
        rc, out, err = view_run(view, ["/usr/bin/python3", "-I", "-c", PROBE], input=json.dumps(task),
                                timeout=AUDIT_TIMEOUT_S, env=view["popen_env"])
        if rc == 0:
            got = json.loads(out.strip().splitlines()[-1])
        else:
            why = (err.strip().splitlines() or [f"exit {rc}"])[-1][:300]
    except subprocess.TimeoutExpired:
        why = f"it did not finish in {AUDIT_TIMEOUT_S} s"
    except (OSError, ValueError, IndexError) as e:
        why = repr(e)[:300]
    secs = round(time.time() - t0, 1)
    if got is None:
        settings.elog("REACH", f"{what}: the reach audit could not run: {why}")
        save_state(False, "its audit could not run", secs)
        raise jobio.Refuse(f"{what}: its sandbox's reach audit could not run on this host; tell the SERVER's user "
                           f"(errors.log, REACH)")
    if got["found"]:
        settings.elog("REACH", f"{what}: its sandbox could reach: " + "; ".join(f"{k}: {p}" for k, p in got["found"]))
        save_state(False, got["found"][0][0], secs)
        raise jobio.Refuse(f"{what}: its sandbox could reach {got['found'][0][0]} on this host; tell the SERVER's user")
    save_state(True, "", secs)


def status_line():
    """The barrier's state for status: what holds in this setup, and the last audit's verdict."""
    if settings.CONF["LSK_SANDBOX"] != "1":
        return "reach barrier: OFF (LSK_SANDBOX=0: builds run as this host's user, with all it reaches)"
    last = jobio.read_record(settings.LSK / STATE) or {}
    seen = ("no start audited yet" if not last else
            f"last audit {time.strftime('%F %T', time.localtime(last.get('when', 0)))}: "
            + ("passed" if last.get("ok") else f"REFUSED a start ({last.get('kind', '?')})"))
    if settings.CONF["LSK_NETWORK"] == "own":
        return ("reach barrier: on (a box, and an AVD's emulator, adb server and lsk-emud, see of this host only what "
                "they need, in a network of their own; each start is first audited in its own view, and refused if more "
                f"shows; {seen})")
    return ("reach barrier: PARTLY (LSK_NETWORK=shared: a box's view of this host's files is audited at its start, but "
            "boxes and AVDs share this host's network: they reach its own TCP services, this host's adb server among "
            "them (whose forward and reverse reach the SERVER user's session), and its abstract UNIX sockets (X11's); "
            f"AVDs run on this host's adb server, outside any view; {seen})")
