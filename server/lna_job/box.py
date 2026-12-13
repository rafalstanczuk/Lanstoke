# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""The per-peer bubblewrap box (lna-boxd): start, stop, run a command in it."""
import json
import os
import signal
import socket
import stat
import struct
import subprocess
import threading
import time
from pathlib import Path

from . import settings, jdk, jobio, locks


# ----------------------------------------------------------------- box (sandbox)
PROXY_PORT, ADB_PORT = 3128, 5037      # inside a box of its own network: lna-boxd relays them out
PROXY_URL = f"http://127.0.0.1:{PROXY_PORT}"
# a box of its own network: the proxy for curl-like tools, the wrapper and JVMs that read it from the environment
PROXY_ENV = {**{k: PROXY_URL for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY")},
             **{k: "localhost,127.0.0.1" for k in ("no_proxy", "NO_PROXY")}}


def net_own():
    """Boxes and AVDs get a network of their own (S-1, S-3): LNA_NETWORK=own (the default), with the sandbox on.
    The answer for what starts now; a box or AVD started before keeps the network it got (its state says)."""
    return settings.CONF["LNA_NETWORK"] == "own" and settings.CONF["LNA_SANDBOX"] == "1"


def net_file(kind):
    """lna's notes on a box's network, out of the box's reach (it writes all of settings.BOX): 'mode' (own or
    shared, written at its start) and 'hosts' (its /etc/hosts)."""
    d = settings.LNA / "boxnet"
    d.mkdir(mode=0o700, exist_ok=True)
    return d / f"{settings.PEER}.{kind}"


def box_net_mode():
    """'own' or 'shared': the network of the box running now ('shared' for one started before this file)."""
    try:
        return net_file("mode").read_text().strip()
    except OSError:
        return "shared"


def box_write(rel, text):
    """Write a file under the box's folder from outside the box. Code in the box may have put a symlink at
    any part of that path, and lna-job runs as the SERVER's user: no part of it is followed. A link or a file
    where a folder belongs is replaced by a folder, and the file itself replaced by a rename."""
    parts = Path(rel).parts
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open(settings.BOX, flags)
    try:
        for name in parts[:-1]:
            try:
                nfd = os.open(name, flags, dir_fd=fd)
            except FileNotFoundError:
                os.mkdir(name, 0o700, dir_fd=fd)
                nfd = os.open(name, flags, dir_fd=fd)
            except OSError:                   # ELOOP or ENOTDIR: a link or a file, not lna's folder
                os.unlink(name, dir_fd=fd)
                os.mkdir(name, 0o700, dir_fd=fd)
                nfd = os.open(name, flags, dir_fd=fd)
            os.close(fd)
            fd = nfd
        tmp = f".{parts[-1]}.lna-{os.getpid()}"
        try:
            os.unlink(tmp, dir_fd=fd)
        except FileNotFoundError:
            pass
        f = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=fd)
        with os.fdopen(f, "w") as out:
            out.write(text)
        os.replace(tmp, parts[-1], src_dir_fd=fd, dst_dir_fd=fd)
    finally:
        os.close(fd)


def bind_private(srv, path):
    """Bind a UNIX socket mode 0600 without a chmod afterwards, which would follow a link the box put there."""
    old = os.umask(0o177)
    try:
        srv.bind(str(path))
    finally:
        os.umask(old)


def write_box_props(own=None):
    """The box's user-home gradle.properties: lna's own file, rewritten at every box start (and when
    missing), so a box started after an update gets the new settings, the JDK list among them. In a box of
    its own network, Gradle (and the wrapper's download) go through lna-netd's proxy."""
    own = net_own() if own is None else own
    found = [p for _, p in jdk.jdks()]
    box_write("home/.gradle/gradle.properties", "# written by lna-job at each box start; per-peer Gradle settings on this host\n"
                  "org.gradle.daemon=true\norg.gradle.daemon.idletimeout=1800000\n"
                  f"org.gradle.workers.max={settings.CONF['LNA_GRADLE_WORKERS']}\n"
                  "org.gradle.caching=true\n"
                  + (f"org.gradle.java.installations.paths={','.join(found)}\n" if found else "")
                  + ("".join(f"systemProp.{k}={v}\n" for k, v in (
                      ("http.proxyHost", "127.0.0.1"), ("http.proxyPort", PROXY_PORT),
                      ("https.proxyHost", "127.0.0.1"), ("https.proxyPort", PROXY_PORT),
                      ("http.nonProxyHosts", "localhost|127.0.0.1"))) if own else ""))


def box_env_vars(serial=None):
    h = settings.BOX / "home"
    jh = jdk.java_home()
    e = {"HOME": str(h), "GRADLE_USER_HOME": str(h / ".gradle"), "ANDROID_USER_HOME": str(h / ".android"),
         "ANDROID_HOME": str(settings.SDK), "ANDROID_SDK_ROOT": str(settings.SDK), "LANG": "C.UTF-8",
         "PATH": f"{jh}/bin:{settings.SDK}/platform-tools:/usr/bin:/bin", "TMPDIR": "/tmp", "JAVA_HOME": jh}
    if serial:
        e["ANDROID_SERIAL"] = serial
    return e


def box_env(serial=None, extra=None):
    """The box's environment for one command; extra: the caller's env= words (checked by split_env)."""
    if not os.path.lexists(settings.BOX / "home" / ".gradle" / "gradle.properties"):
        write_box_props()
    return {**(extra or {}), **box_env_vars(serial)}


def box_socket():
    return settings.BOX / "box.sock"


def box_alive():
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(3)
    try:
        s.connect(str(box_socket()))
        s.sendall(b'{"ping":1}\n')
        return s.recv(4) == b"PONG"
    except OSError:
        return False
    finally:
        s.close()


BOX_EXIT_WAIT_S = 25      # lna-boxd: TERM, up to 10 s, KILL, up to 5 s, exit


def box_stop():
    """Ask the peer's box to exit and wait until it has: lna-boxd keeps this connection open until
    its process ends (an older lna-boxd too). False: no box ran; None: still exiting after the wait."""
    if not box_alive():
        return False
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(5)
    try:
        s.connect(str(box_socket()))
        s.sendall(b'{"exit":1}\n')
        end = time.time() + BOX_EXIT_WAIT_S
        while time.time() < end:
            s.settimeout(max(0.1, end - time.time()))
            if not s.recv(64):                 # EOF: the box process is gone
                return True
        return None
    except socket.timeout:
        return None
    except OSError:                            # reset: gone as well
        return True
    finally:
        s.close()


def box_tmp():
    """Create the box's /tmp on the host: a real dir owned by us, mode 0700 (never a planted symlink)."""
    try:
        settings.BOX_TMP.mkdir(mode=0o700)
    except FileExistsError:
        pass
    st = os.lstat(settings.BOX_TMP)
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        raise jobio.Refuse(f"{settings.BOX_TMP} on {settings.HOST} is not a directory owned by the server's user; remove it")
    os.chmod(settings.BOX_TMP, 0o700)
    return settings.BOX_TMP


def box_start():
    want = "own" if net_own() else "shared"
    if box_alive() and box_net_mode() == want:
        return
    with locks.Lock(f"box@{settings.PEER}", wait_s=60):     # two jobs of one peer may both find it stopped
        if box_alive() and box_net_mode() != want:
            had = "this host's network" if want == "own" else "a network of its own"
            # this job holds one Gradle slot itself: more of this peer's means another build runs in the box
            if locks.building_peers().count(settings.PEER) > 1:
                jobio.say(f"your box runs on {had} (started before LNA_NETWORK={settings.CONF['LNA_NETWORK']} took "
                          f"effect): it changes when it next starts (box stop, or after it idles out)")
                return
            jobio.say(f"your box ran on {had} (started before LNA_NETWORK={settings.CONF['LNA_NETWORK']} took effect): "
                      f"restarting it (its warm Gradle daemon goes)")
            if box_stop() is None:
                raise jobio.Refuse(f"your box on {settings.HOST} is still stopping; send the job again in a minute")
        if not box_alive():
            box_launch()


def box_launch():
    box_socket().unlink(missing_ok=True)
    jh = jdk.java_home()
    own = net_own()
    write_box_props(own)
    tmp = box_tmp()
    hosts = net_file("hosts")                # in a network of its own: no DNS for the box's own name
    hosts.write_text(f"127.0.0.1 localhost lna-box-{settings.PEER}\n::1 localhost ip6-localhost ip6-loopback\n")
    # after --tmpfs /home, so a JDK in a home folder shows through it, read-only, like the SDK
    jdk_bind = [] if jh.startswith(jdk.BOX_RO) else ["--ro-bind", jh, jh]
    binds = []
    for p in ("/usr", "/etc", "/sys", "/opt"):
        if Path(p).exists():
            binds += ["--ro-bind", p, p]
    if Path("/run/systemd/resolve").exists():
        binds += ["--ro-bind", "/run/systemd/resolve", "/run/systemd/resolve"]
    if own:
        binds += ["--ro-bind", str(hosts), "/etc/hosts"]
    argv = ["bwrap", *binds,
            "--symlink", "usr/bin", "/bin", "--symlink", "usr/sbin", "/sbin",
            "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
            "--proc", "/proc", "--dev", "/dev", "--bind", str(tmp), "/tmp", "--tmpfs", "/var/tmp",
            "--tmpfs", "/home",
            "--ro-bind", str(settings.SDK), str(settings.SDK), *jdk_bind,
            "--ro-bind", str(settings.HERE), str(settings.HERE),
            "--bind", str(settings.WS), str(settings.WS),
            "--bind", str(settings.BOX), str(settings.BOX),
            "--unshare-pid", "--unshare-ipc", "--unshare-uts", "--hostname", f"lna-box-{settings.PEER}",
            *(["--unshare-net", "--die-with-parent"] if own else []),
            "--new-session", "--chdir", str(settings.WS),
            "--setenv", "HOME", str(settings.BOX / "home"),
            "/usr/bin/python3", "-I", str(settings.HERE / "lna-boxd"), str(box_socket()),
            str(int(settings.CONF["LNA_BOX_IDLE_MIN"]) * 60),
            # in a network of its own: Gradle's proxy port, and adb's (a test job bridges it to its AVD)
            *([f"--relay={PROXY_PORT}={settings.BOX / 'net.sock'}", f"--relay={ADB_PORT}={settings.BOX / 'adb.sock'}"]
              if own else [])]
    if own:       # lna-netd: the box's only way out (public addresses), and the parent of its bwrap
        argv = ["/usr/bin/python3", "-I", str(settings.HERE / "lna-netd"), str(settings.BOX / "net.sock"),
                str(settings.LOGS / f"net-box-{settings.PEER}.log"), f"box {settings.PEER}", "--", *argv]
    net_file("mode").write_text("own" if own else "shared")
    log = open(settings.LOGS / f"box-{settings.PEER}.log", "a")
    subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                     start_new_session=True, env={"PATH": "/usr/bin:/bin"})
    for _ in range(100):
        if box_alive():
            jobio.say(f"box for {settings.PEER} started (sandbox; the Gradle daemon stays warm in it)"
                      + ("; network of its own: public addresses only, through lna's filter" if own else ""))
            return
        time.sleep(0.2)
    raise jobio.Refuse(f"sandbox failed to start; see {settings.LOGS}/box-{settings.PEER}.log on {settings.HOST}")


NET_PROBE = ("import socket\ns = socket.socket(); s.bind(('127.0.0.1', 0)); s.listen()\n"
             "socket.create_connection(s.getsockname(), timeout=2).close(); print('lo ok')")
# an AVD's own network (S-3) needs more: a user namespace whose CAP_NET_BIND_SERVICE lets lna-emud take DNS on
# 127.0.0.53:53, /dev/kvm read-write through --dev-bind, and no USB devices (an empty /dev/bus)
AVD_PROBE = ("import os, socket\n"
             "u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.bind(('127.0.0.53', 53))\n"
             "assert not os.listdir('/dev/bus'), 'USB devices visible'\n"
             "os.close(os.open('/dev/kvm', os.O_RDWR))\n"
             "print('avd ok')")
AVD_NS = ["--bind", "/", "/", "--dev-bind", "/dev", "/dev", "--tmpfs", "/dev/bus", "--proc", "/proc",
          "--unshare-user", "--unshare-pid", "--unshare-net", "--cap-add", "CAP_NET_BIND_SERVICE", "--die-with-parent"]


def _probe(argv, want):
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=15, env={"PATH": "/usr/bin:/bin"})
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"no ({type(e).__name__})"
    if r.returncode == 0 and r.stdout.strip() == want:
        return "yes"
    why = (r.stderr.strip().splitlines() or [f"exit {r.returncode}"])[-1][:160]
    return f"no ({why})"


def net_isolation_probe():
    """Whether a box (S-1) and an AVD (S-3) could have a network of their own here: throwaway bwraps with
    the same namespaces they would get. Reads only; nothing uses the answer yet but status."""
    import shutil
    if not shutil.which("bwrap"):
        return "no (bwrap is not installed)"
    box_ns = _probe(["bwrap", "--ro-bind", "/usr", "/usr", "--symlink", "usr/bin", "/bin", "--symlink", "usr/lib", "/lib",
                     "--symlink", "usr/lib64", "/lib64", "--proc", "/proc", "--dev", "/dev", "--unshare-net",
                     "/usr/bin/python3", "-I", "-c", NET_PROBE], "lo ok")
    avd_ns = (_probe(["bwrap", *AVD_NS, "/usr/bin/python3", "-I", "-c", AVD_PROBE], "avd ok")
              if Path("/dev/kvm").exists() else "no (no /dev/kvm)")
    return f"box {box_ns}, AVD {avd_ns} (DNS port, /dev/kvm, no USB)"


class AdbBridge:
    """For one test job: the box's 127.0.0.1:5037 (lna-boxd relays it to <box>/adb.sock) reaches this AVD's own
    adb server (S-3), which knows only that AVD, and only while the job runs. Without it, adb in a box of its own
    network finds no server at all."""

    def __init__(self, target):
        self.target, self.path, self.srv = target, settings.BOX / "adb.sock", None

    def __enter__(self):
        self.path.unlink(missing_ok=True)
        self.srv = socket.socket(socket.AF_UNIX)
        bind_private(self.srv, self.path)
        self.srv.listen(16)
        threading.Thread(target=self._serve, daemon=True).start()
        return self

    def _serve(self):
        while True:
            try:
                conn, _ = self.srv.accept()
            except OSError:
                return
            up = socket.socket(socket.AF_UNIX)
            try:
                up.connect(self.target)
            except OSError:
                conn.close()
                up.close()
                continue
            threading.Thread(target=_bridge, args=(conn, up), daemon=True).start()

    def __exit__(self, *exc):
        try:
            self.srv.close()
        except OSError:
            pass
        self.path.unlink(missing_ok=True)


def _pump(src, dst):
    clean = False
    try:
        while True:
            data = src.recv(65536)
            if not data:
                clean = True
                break
            dst.sendall(data)
    except OSError:
        pass
    try:
        if clean:
            dst.shutdown(socket.SHUT_WR)
        else:
            src.shutdown(socket.SHUT_RDWR)
            dst.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass


def _bridge(a, b):
    t = threading.Thread(target=_pump, args=(b, a), daemon=True)
    t.start()
    _pump(a, b)
    t.join()
    a.close()
    b.close()


STOP_WAIT_S = 20          # lna-boxd: TERM, up to 10 s, then KILL
ALARM_MARGIN_S = 60       # the backstop alarm fires this long after a command's own deadline


class BoxTimeout(Exception):
    """A command's time cap, raised by SIGALRM wherever lna-job waits (a write that blocks included)."""


def _alarm(signum, frame):
    raise BoxTimeout


def box_run(argv, cwd, env, timeout_s):
    """Run argv inside the peer's box; stream output; return exit code (124 = timeout).
    On a cancel or the timeout the command is stopped and waited for (bounded) before this returns,
    so the gradle lock is never free while the command still runs."""
    if settings.CONF["LNA_SANDBOX"] != "1":           # the owner turned the sandbox off
        p = subprocess.Popen(argv, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             start_new_session=True)
        expired = threading.Event()

        def expire():                       # a command that prints nothing is stopped at its deadline too
            expired.set()
            for sig, delay in ((signal.SIGTERM, 0), (signal.SIGKILL, STOP_WAIT_S)):
                time.sleep(delay)
                if p.poll() is not None:
                    return
                try:
                    os.killpg(p.pid, sig)
                except OSError:
                    return
        timer = threading.Timer(timeout_s, expire)
        timer.daemon = True
        timer.start()
        try:
            for line in p.stdout:
                jobio.tee(line)
            rc = p.wait()
            return 124 if expired.is_set() else rc
        finally:
            timer.cancel()
            if p.poll() is None:
                os.killpg(p.pid, signal.SIGTERM)
                try:
                    p.wait(timeout=STOP_WAIT_S)
                except (subprocess.TimeoutExpired, KeyboardInterrupt):
                    pass
                try:
                    os.killpg(p.pid, signal.SIGKILL)
                except OSError:
                    pass
    box_start()
    if box_net_mode() == "own":      # the box that runs it: one that could not restart keeps this host's network
        env = {**env, **PROXY_ENV}
    s = socket.socket(socket.AF_UNIX)
    s.connect(str(box_socket()))
    s.sendall((json.dumps({"argv": argv, "cwd": str(cwd), "env": env}) + "\n").encode())

    def recv_n(n, until):
        buf = b""
        while len(buf) < n:
            s.settimeout(max(0.1, until - time.time()))
            chunk = s.recv(n - len(buf))
            if not chunk:
                raise ConnectionError
            buf += chunk
        return buf

    def frames(until):
        while True:
            hdr = recv_n(5, until)
            data = recv_n(struct.unpack(">I", hdr[1:])[0], until)
            if hdr[:1] == b"O":
                jobio.tee(data)
            elif hdr[:1] == b"X":
                return int(data)
            if time.time() > until:          # a command that never stops printing
                raise socket.timeout

    def stop_command():
        """Half-close: the box stops the command (TERM, then KILL), sends its X frame and closes. Wait
        for that close, bounded; an older lna-boxd notices only its next write, so the bound ends the
        wait then. Read to EOF, not frame by frame: a cancel can land between a header and its data."""
        try:
            s.shutdown(socket.SHUT_WR)
            end = time.time() + STOP_WAIT_S
            while time.time() < end:
                s.settimeout(max(0.1, end - time.time()))
                if not s.recv(65536):
                    break
        except (OSError, KeyboardInterrupt):
            pass

    # The deadline is kept by the receive timeouts; the alarm is a backstop for a wait anywhere else
    # (seen 2026-12-12: a build ran 7 h past its 45 min cap; BACKLOG P-5).
    old_alarm = signal.signal(signal.SIGALRM, _alarm)
    signal.alarm(int(timeout_s) + ALARM_MARGIN_S)
    try:
        return frames(time.time() + timeout_s)
    except (socket.timeout, BoxTimeout):
        signal.alarm(0)
        stop_command()
        return 124
    except ConnectionError:
        return 255
    except KeyboardInterrupt:                  # cancel (SIGTERM from `cancel <id>`)
        signal.alarm(0)
        stop_command()
        raise
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, old_alarm)
        s.close()
