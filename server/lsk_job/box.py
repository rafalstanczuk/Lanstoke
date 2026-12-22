# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""The per-peer bubblewrap box (lsk-boxd): start, stop, run a command in it."""
import json
import os
import re
import signal
import socket
import stat
import struct
import subprocess
import threading
import time
from pathlib import Path

from . import settings, jdk, jobio, locks, reach


# ----------------------------------------------------------------- box (sandbox)
PROXY_PORT, ADB_PORT = 3128, 5037      # inside a box of its own network: lsk-boxd relays them out
PROXY_URL = f"http://127.0.0.1:{PROXY_PORT}"
# a box of its own network: the proxy for curl-like tools, the wrapper and JVMs that read it from the environment
PROXY_ENV = {**{k: PROXY_URL for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY")},
             **{k: "localhost,127.0.0.1" for k in ("no_proxy", "NO_PROXY")}}
# the same proxy for a JVM, as system properties (Java ignores http(s)_proxy). Direct: loopback (adb's relay is there;
# the JDK's own default list) and the box's own host name (box_run's --hostname), for a library that reads the property
JVM_PROXY_PROPS = (("http.proxyHost", "127.0.0.1"), ("http.proxyPort", PROXY_PORT), ("https.proxyHost", "127.0.0.1"),
                   ("https.proxyPort", PROXY_PORT), ("http.nonProxyHosts", "localhost|127.*|[::1]|lsk-box-*"))
# a test JVM's (L-38): Robolectric's own downloader of its android-all jars also reads robolectric.dependency.proxy.*
TEST_PROXY_PROPS = JVM_PROXY_PROPS + (("robolectric.dependency.proxy.host", "127.0.0.1"),
                                      ("robolectric.dependency.proxy.port", PROXY_PORT))
TEST_PROXY_INIT = "home/.gradle/init.d/lsk-test-proxy.gradle"          # under the box's folder: its Gradle home


def net_own():
    """Boxes and AVDs get a network of their own (S-1, S-3): LSK_NETWORK=own (the default), with the sandbox on.
    The answer for what starts now; a box or AVD started before keeps the network it got (its state says)."""
    return settings.CONF["LSK_NETWORK"] == "own" and settings.CONF["LSK_SANDBOX"] == "1"


def net_file(kind):
    """Lanstoke's notes on a box's network, out of the box's reach (it writes all of settings.BOX): 'mode' (own or
    shared, written at its start), 'hosts' (its /etc/hosts) and 'idle' (its idle limit in seconds, M-11); and on its
    use: 'used' (note_use; the end of its last command: note_end)."""
    d = settings.LSK / "boxnet"
    d.mkdir(mode=0o700, exist_ok=True)
    return d / f"{settings.PEER}.{kind}"


def note_use():
    """M-8: the box's last use, as box_run sends it a command: the job and its session's label (none: '')."""
    jobio.write_record(net_file("used"), {"job": jobio.JOB_ID, "owner": settings.OWNER, "time": time.time()})


def last_use():
    """The box's last use (note_use), or None."""
    return jobio.read_record(net_file("used"))


def note_end():
    """M-11: the end of a command box_run sent, beside the box's last use: lsk-boxd's idle time runs from there."""
    jobio.write_record(net_file("used"), {**(last_use() or {}), "end": time.time()})


def box_stops_in(now=None):
    """M-11: 'stops-in=<n>m', the whole minutes (rounded up) to the idle exit of the caller's running box: the idle
    limit it started with (LSK_BOX_IDLE_MIN then), from the end of its last command (lsk-boxd's own clock, which it
    reads every 30 s); '' while a build of this CLIENT runs, or when that end is not known (a command sent since)."""
    now = time.time() if now is None else now
    u, num = last_use() or {}, lambda v: isinstance(v, (int, float))
    if settings.PEER in locks.building_peers() or not num(u.get("end")) or (num(u.get("time")) and u["time"] > u["end"]):
        return ""
    try:
        idle = int(net_file("idle").read_text().strip())
    except (OSError, ValueError):
        idle = int(settings.CONF["LSK_BOX_IDLE_MIN"]) * 60
    return f"stops-in={max(0, int(-(-(u['end'] + idle - now) // 60)))}m"


def box_net_mode():
    """'own' or 'shared': the network of the box running now ('shared' for one started before this file)."""
    try:
        return net_file("mode").read_text().strip()
    except OSError:
        return "shared"


def box_write(rel, text):
    """Write a file under the box's folder from outside the box. Code in the box may have put a symlink at
    any part of that path, and lsk-job runs as the SERVER's user: no part of it is followed. A link or a file
    where a folder belongs is replaced by a folder, and the file itself replaced by a rename."""
    jobio.write_under(settings.BOX, rel, text, dir_mode=0o700, mode=0o600)


def bind_private(srv, path):
    """Bind a UNIX socket mode 0600 without a chmod afterwards, which would follow a link the box put there."""
    old = os.umask(0o177)
    try:
        srv.bind(str(path))
    finally:
        os.umask(old)


def write_box_props(own=None):
    """Lanstoke's own files in the box's Gradle home, rewritten at every box start (and when one is missing), so a
    box started after an update gets the new settings, the JDK list among them: gradle.properties and the init
    script test_proxy_init() writes. In a box of its own network, Gradle (and the wrapper's download) go through
    lsk-netd's proxy, and so do the test JVMs it forks."""
    own = net_own() if own is None else own
    found = [p for _, p in jdk.jdks()]
    box_write("home/.gradle/gradle.properties", "# written by lsk-job at each box start; per-peer Gradle settings on this host\n"
                  "org.gradle.daemon=true\norg.gradle.daemon.idletimeout=1800000\n"
                  f"org.gradle.workers.max={settings.CONF['LSK_GRADLE_WORKERS']}\n"
                  "org.gradle.caching=true\n"
                  + (f"org.gradle.java.installations.paths={','.join(found)}\n" if found else "")
                  + ("".join(f"systemProp.{k}={v}\n" for k, v in JVM_PROXY_PROPS) if own else ""))
    box_write(TEST_PROXY_INIT, test_proxy_init(own))


def test_proxy_init(own):
    """The box's Gradle init script (L-38). A JVM that Gradle forks for a Test task reads no gradle.properties, and
    Java ignores http(s)_proxy in the environment: without it a test's own download (Robolectric fetching its
    android-all jars) finds no network in a box of its own. With it, every Test task's JVM gets the box's proxy as
    system properties, set by Lanstoke alone (a CLIENT's JAVA_TOOL_OPTIONS and the like stay refused in env=).
    Literal values set while Gradle configures, nothing read when tasks run: configuration-cache safe. On Gradle 8.8
    and later through gradle.lifecycle.beforeProject, which Isolated Projects allows (allprojects it does not), the
    values written out in each branch so that its closure captures nothing; allprojects on older Gradle. Each
    closure names what it is given (the project, the task) rather than resolving names through its delegate. Written in
    both networks, so a box that changes back to this host's network keeps no proxy that nothing serves."""
    head = ("// Written by lsk-job at each start of this box: Lanstoke's own file, rewritten then (see server/README.md,\n"
            "// Network).\n")
    if not own:
        return head + "// This box runs on this host's network: nothing to set.\n"
    props = ",\n".join(f"                '{k}': '{v}'" for k, v in TEST_PROXY_PROPS)
    each = ("        p.tasks.withType(Test).configureEach { t ->\n"
            "            t.systemProperties([\n" + props + "\n"
            "            ])\n"
            "        }\n")
    return (head + "// In a box of its own network, the JVM of every Test task gets the box's proxy (lsk-netd, on 127.0.0.1:"
            f"{PROXY_PORT}\n// here) as system properties, so a test's own downloads go through Lanstoke's filter.\n"
            "if (org.gradle.util.GradleVersion.current() >= org.gradle.util.GradleVersion.version('8.8')) {\n"
            "    gradle.lifecycle.beforeProject { p ->\n" + each + "    }\n"
            "} else {\n"
            "    allprojects { p ->\n" + each + "    }\n"
            "}\n")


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
    """The box's environment for one command; extra: the caller's env= words (checked by split_env). Lanstoke's files
    in the box's Gradle home are written when one is missing (a box started before an update lacks the newer ones),
    for the network of the box that runs now."""
    if not all(os.path.lexists(settings.BOX / rel) for rel in ("home/.gradle/gradle.properties", TEST_PROXY_INIT)):
        write_box_props(box_net_mode() == "own" if box_alive() else None)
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


BOX_EXIT_WAIT_S = 25      # lsk-boxd: TERM, up to 10 s, KILL, up to 5 s, exit


def box_stop():
    """Ask the peer's box to exit and wait until it has: lsk-boxd keeps this connection open until
    its process ends (an older lsk-boxd too). False: no box ran; None: still exiting after the wait."""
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


def box_start(no_queue=False):
    """Start this peer's box unless it runs on the network wanted. no_queue (queue=no, L-22): another of this peer's
    jobs starting it refuses at once."""
    want = "own" if net_own() else "shared"
    if box_alive() and box_net_mode() == want:
        return
    with locks.Lock(f"box@{settings.PEER}", wait_s=60, no_queue=no_queue):     # two jobs of one peer may both find it stopped
        if box_alive() and box_net_mode() != want:
            had = "this host's network" if want == "own" else "a network of its own"
            # this job holds one Gradle slot itself: more of this peer's means another build runs in the box
            if locks.building_peers().count(settings.PEER) > 1:
                jobio.say(f"your box runs on {had} (started before LSK_NETWORK={settings.CONF['LSK_NETWORK']} took "
                          f"effect): it changes when it next starts (box stop, or after it idles out)")
                return
            jobio.say(f"your box ran on {had} (started before LSK_NETWORK={settings.CONF['LSK_NETWORK']} took effect): "
                      f"restarting it (its warm Gradle daemon goes)")
            if box_stop() is None:
                raise jobio.Refuse(f"your box on {settings.HOST} is still stopping; send the job again in a minute")
        if not box_alive():
            box_launch()


BOX_GONE_WAIT_S = 10     # an earlier box's namespace, killed: the longest wait for it to end
USERNS_OFF = ["--unshare-user", "--disable-userns"]
USERNS_PROBED = []


def userns_off():
    """Whether this host's bwrap keeps a box from making user (and so PID) namespaces of its own (--disable-userns,
    bubblewrap 0.8): probed once per lsk-job. Without it, code in the box can still nest namespaces; lanstoke_pidns
    follows them anyway (S-6)."""
    if not USERNS_PROBED:
        try:
            r = subprocess.run(["bwrap", *USERNS_OFF, "--ro-bind", "/", "/", "/bin/true"], capture_output=True,
                               timeout=15, env={"PATH": "/usr/bin:/bin"})
            USERNS_PROBED.append(r.returncode == 0)
        except (OSError, subprocess.TimeoutExpired):
            USERNS_PROBED.append(False)
    return USERNS_PROBED[0]


def end_unanswering_box():
    """Before a box starts: the namespace recorded for this peer's box (S-6) must not run on beside the new one. A box
    can remove its own box.sock (its folder is its to write): then no lsk-boxd answers, yet its processes run, and a
    new record would leave them unrecorded, so they would count as this host's local use. Such a box is killed through
    its namespace's first process (all of the namespace goes with it), and the new one starts once it is gone. One
    that answers after all (busy) is kept: True, no new box then."""
    rec = jobio.read_record(jobio.PIDNS / f"box-{settings.PEER}.json")
    if not rec or not jobio.stamped(rec) or not jobio.rec_alive(rec):
        return False
    for _ in range(3):
        if box_alive():
            return True
        time.sleep(2)
    n, why = jobio.signal_recorded(rec, signal.SIGKILL)
    gone = jobio.wait_gone(rec, BOX_GONE_WAIT_S)
    settings.elog("BOX", f"box {settings.PEER}: its namespace ran with no lsk-boxd answering (box.sock gone): "
                         + ("killed before a new start" if gone else f"not ended ({why or 'still there'}): no new box"))
    if not gone:
        raise jobio.Refuse(f"your earlier box on {settings.HOST} still runs without answering and could not be stopped; "
                           f"ask {settings.HOST}'s user (errors.log, BOX)")
    return False


def box_view(own, tmp, hosts, jh):
    """The box's view of this host (reach.view_of): /usr, /etc, /sys and /opt read-only, the SDK, its JDK and
    Lanstoke's server folder read-only; its workspace, its folder and its /tmp writable; /home, /var/tmp private. Of
    /run only the file /etc/resolv.conf names (resolved's own sockets stay out). In a network of its own: its own
    /etc/hosts, no DNS."""
    ops = [*reach.system_ops()]
    for p in ("/sys", "/opt"):
        if Path(p).exists():
            ops.append(("ro", p, p))
    if own:
        ops.append(("ro", str(hosts), "/etc/hosts"))
    ops += [("proc", None, "/proc"), ("devfs", None, "/dev"), ("rw", str(tmp), "/tmp"), ("tmpfs", None, "/var/tmp"),
            ("tmpfs", None, "/home"), ("ro", str(settings.SDK), str(settings.SDK)),
            # after --tmpfs /home (a sort by depth), so a JDK in a home folder shows through it, read-only, like the SDK
            *([] if jh.startswith(jdk.BOX_RO) else [("ro", jh, jh)]),
            ("ro", str(settings.HERE), str(settings.HERE)),
            ("rw", str(settings.WS), str(settings.WS)), ("rw", str(settings.BOX), str(settings.BOX))]
    ns = ["--unshare-pid", "--unshare-ipc", "--unshare-uts", "--hostname", f"lsk-box-{settings.PEER}",
          *(USERNS_OFF if userns_off() else []),
          # its parent is lsk-netd or lsk-logcap, which live as long as the box: killing their session ends it too
          *(["--unshare-net"] if own else []), "--die-with-parent",
          "--new-session", "--chdir", str(settings.WS)]
    return reach.view_of(ops, ns, {"HOME": str(settings.BOX / "home")}, net=own, clearenv=False, sources=(settings.SDK,))


def box_launch():
    if end_unanswering_box():
        return
    box_socket().unlink(missing_ok=True)
    jh = jdk.java_home()
    own = net_own()
    write_box_props(own)
    tmp = box_tmp()
    hosts = net_file("hosts")                # in a network of its own: no DNS for the box's own name
    hosts.write_text(f"127.0.0.1 localhost lsk-box-{settings.PEER}\n::1 localhost ip6-localhost ip6-loopback\n")
    view = box_view(own, tmp, hosts, jh)
    idle_s = int(settings.CONF["LSK_BOX_IDLE_MIN"]) * 60
    # S-10: nothing of the SERVER user's session or files shows in it (fail closed): audited in that very view
    reach.audit(view, "your box")
    argv = ["bwrap", *view["argv"],
            "/usr/bin/python3", "-I", str(settings.HERE / "lsk-boxd"), str(box_socket()),
            str(idle_s),
            # in a network of its own: Gradle's proxy port, and adb's (a test job bridges it to its AVD)
            *([f"--relay={PROXY_PORT}={settings.BOX / 'net.sock'}", f"--relay={ADB_PORT}={settings.BOX / 'adb.sock'}"]
              if own else [])]
    if own:       # lsk-netd: the box's only way out (public addresses), and the parent of its bwrap
        argv = ["/usr/bin/python3", "-I", str(settings.HERE / "lsk-netd"), str(settings.BOX / "net.sock"),
                str(settings.LOGS / f"net-box-{settings.PEER}.log"), f"box {settings.PEER}",
                "--log-max", str(jobio.log_max()), "--", *argv]
    # S-7: the box writes its log only through a pipe that lsk-logcap reads outside it, at most LSK_LOG_MAX_MB. Given
    # the log file itself as its stdout, lsk-boxd's /proc/<pid>/fd/1 let the box reopen that file and fill the disk
    log_path = settings.LOGS / f"box-{settings.PEER}.log"
    argv = ["/usr/bin/python3", "-I", str(settings.HERE / "lsk-logcap"), str(log_path), str(jobio.log_max()), "--", *argv]
    net_file("mode").write_text("own" if own else "shared")
    net_file("idle").write_text(f"{idle_s}\n")      # M-11: the idle limit it runs with, for its stops-in= (box_stops_in)
    log = open(log_path, "a")                  # lsk-logcap's own words (its usage); none of the box's
    p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                         start_new_session=True, env=view["popen_env"])
    started = jobio.proc_stamp(p.pid)
    log.close()
    for _ in range(100):
        if box_alive():
            # its PID namespace (bwrap's child, the box's first process): what runs there is Lanstoke's, never this
            # host's local use, whatever it is called (S-6). Never a box without that record: stopped (its session,
            # then bwrap's --die-with-parent), refused
            if not jobio.record_pidns(f"box-{settings.PEER}", p.pid):
                jobio.signal_recorded(started, signal.SIGKILL, group=True)
                try:
                    p.wait(timeout=BOX_GONE_WAIT_S)
                except subprocess.TimeoutExpired:
                    pass
                settings.elog("BOX", f"box {settings.PEER}: its PID namespace could not be recorded "
                                     f"(/proc/{p.pid} and its children): stopped it")
                raise jobio.Refuse(f"sandbox started, but {settings.HOST} could not record its PID namespace, so it "
                                   f"was stopped; see errors.log (BOX) on {settings.HOST}")
            jobio.say(f"box for {settings.PEER} started (sandbox; the Gradle daemon stays warm in it)"
                      + ("; network of its own: public addresses only, through Lanstoke's filter" if own else ""))
            return
        time.sleep(0.2)
    raise jobio.Refuse(f"sandbox failed to start; see {settings.LOGS}/box-{settings.PEER}.log on {settings.HOST}")


NET_PROBE = ("import socket\ns = socket.socket(); s.bind(('127.0.0.1', 0)); s.listen()\n"
             "socket.create_connection(s.getsockname(), timeout=2).close(); print('lo ok')")
# an AVD's own network (S-3) needs more: a namespace set up from outside (reach.view_run) so lsk-emud takes DNS on
# 127.0.0.53:53 with no capability, and /dev/kvm read-write; its view (reach.avd_view, S-10) has no USB devices and no
# host socket
AVD_PROBE = ("import os, socket\n"
             "u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.bind(('127.0.0.53', 53))\n"
             "assert not os.path.exists('/dev/bus'), 'USB devices visible'\n"
             "os.close(os.open('/dev/kvm', os.O_RDWR))\n"
             "print('avd ok')")


def _probe(argv, want, view=None):
    try:
        if view:
            rc, out, err = reach.view_run(view, argv, timeout=15, env={"PATH": "/usr/bin:/bin"})
        else:
            r = subprocess.run(argv, capture_output=True, text=True, timeout=15, env={"PATH": "/usr/bin:/bin"})
            rc, out, err = r.returncode, r.stdout, r.stderr
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"no ({type(e).__name__})"
    if rc == 0 and out.strip() == want:
        return "yes"
    why = (err.strip().splitlines() or [f"exit {rc}"])[-1][:160]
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
    avd_got = (_probe(["/usr/bin/python3", "-I", "-c", AVD_PROBE], "avd ok", view=reach.avd_view())
               if Path("/dev/kvm").exists() else "no (no /dev/kvm)")
    return f"box {box_ns}, AVD {avd_got} (DNS port, /dev/kvm, no USB)"


# What a box's adb may ask its AVD's own adb server through the bridge: adb's requests are 4 hex digits of length,
# then the service (adb's SERVICES.TXT). Host requests below; everything else is refused, the server's own
# (kill, connect, pair, emulator), and every forward and reverse above all: their socket specs name paths on this
# host (localfilesystem:, localabstract:, ...) that the AVD's adb server would connect to or listen on.
ADB_SERIAL = r"(?:emulator-[0-9]{1,5})"            # the AVD's own adb server knows no other device
ADB_INFO = (r"(?:version|features|host-features|devices|devices-l|track-devices|track-devices-l"
            r"|track-devices-proto-(?:binary|text)|get-state|get-serialno|get-devpath|server-status"
            r"|mdns:check|mdns:services|list-forward|killforward-all|killforward:[^;]{1,200}"
            r"|wait-for-(?:any|usb|local)-(?:device|recovery|rescue|sideload|bootloader|disconnect|any))")
ADB_HOST_OK = re.compile(rf"host(?:-serial:{ADB_SERIAL}|-transport-id:[0-9]{{1,20}}|-usb|-local)?:{ADB_INFO}")
# a switch to the device: the requests after it go to the device (adbd), and stay in this protocol until one is taken
ADB_SWITCH = re.compile(rf"host:(?:transport:{ADB_SERIAL}|transport-id:[0-9]{{1,20}}|transport-(?:any|usb|local)"
                        rf"|tport:(?:serial:{ADB_SERIAL}|transport-id:[0-9]{{1,20}}|any|usb|local))")
# on the device, after a switch: shell (v1, v2), exec, sync (push, pull), abb (install), the frame buffer (screencap
# through ddmlib), app and JDWP tracking, and a reverse's list or removal, never a new one
ADB_DEVICE_OK = re.compile(r"(?:shell(?:,[^:]{0,200})?|exec|abb|abb_exec):.*|sync:|framebuffer:|track-jdwp|track-app"
                           r"|jdwp:[0-9]{1,10}|reverse:list-forward|reverse:killforward-all|reverse:killforward:[^;]{1,200}",
                           re.S)
ADB_REQ_MAX = 64 * 1024
ADB_REFUSED_MAX = 20        # refused requests kept per job, to say at its end and in errors.log
ADB_CONNS_MAX = 32          # connections through one bridge at once; more get adb's FAIL (a box cannot pile up threads)


def adb_verdict(service, switched):
    """'switch', 'pass', or None (refused) for one adb request from a box."""
    if ADB_SWITCH.fullmatch(service):
        return "switch"
    if ADB_HOST_OK.fullmatch(service) or (switched and ADB_DEVICE_OK.fullmatch(service)):
        return "pass"
    return None


def _recv_exact(s, n):
    data = b""
    while len(data) < n:
        got = s.recv(n - len(data))
        if not got:
            return None
        data += got
    return data


def _adb_fail(conn, text):
    """adb's FAIL with a reason, then the end of this side; what the client still sends is read and dropped for a
    moment, so closing does not reset the connection before the client has read the reason."""
    msg = text.encode()[:4000]
    try:
        conn.sendall(b"FAIL" + f"{len(msg):04x}".encode() + msg)
        conn.shutdown(socket.SHUT_WR)
        conn.settimeout(1)
        for _ in range(16):
            if not conn.recv(4096):
                break
    except OSError:
        pass


class AdbBridge:
    """For one test job: the box's 127.0.0.1:5037 (lsk-boxd relays it to <box>/adb.sock) reaches this AVD's own
    adb server (S-3), which knows only that AVD, and only while the job runs. Without it, adb in a box of its own
    network finds no server at all. Each connection's requests are read here, one at a time, and only those adb_verdict
    lets pass reach the server, rebuilt from what was parsed; once one is handed to the device or answered, the rest
    of the connection is relayed as it comes. A refused one gets adb's FAIL and is said at the job's end (S-10).
    connect: returns a new connection to the AVD's own adb server (emu.own_connect: the socket lsk-netd made, checked,
    never a path the AVD's view could change). At most ADB_CONNS_MAX connections at once."""

    def __init__(self, connect):
        self.connect, self.path, self.srv, self.refused = connect, settings.BOX / "adb.sock", None, []
        self.slots = threading.BoundedSemaphore(ADB_CONNS_MAX)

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
            if not self.slots.acquire(blocking=False):
                msg = f"Lanstoke: more than {ADB_CONNS_MAX} adb connections at once from a box".encode()
                try:                                     # never waits here: the accepting thread stays free
                    conn.setblocking(False)
                    conn.send(b"FAIL" + f"{len(msg):04x}".encode() + msg)
                except OSError:
                    pass
                conn.close()
                continue
            threading.Thread(target=self._one, args=(conn,), daemon=True).start()

    def _one(self, conn):
        try:
            self._relay(conn)
        finally:
            self.slots.release()

    def _relay(self, conn):
        up = None
        try:
            switched = False
            while True:
                head = _recv_exact(conn, 4)
                if head is None:
                    return
                body = _recv_exact(conn, int(head, 16)) if re.fullmatch(rb"[0-9a-fA-F]{4}", head) \
                    and 0 < int(head, 16) <= ADB_REQ_MAX else None
                # latin-1: one character per byte, so a pattern sees every byte (abb's arguments are split by NULs)
                service = body.decode("latin-1") if body is not None else ""
                verdict = adb_verdict(service, switched) if body is not None else None
                if verdict is None:
                    shown = "".join(c if c.isprintable() else "?" for c in (service or repr(head)))[:120]
                    if len(self.refused) < ADB_REFUSED_MAX:
                        self.refused.append(shown)
                    _adb_fail(conn, f"Lanstoke: '{shown}' is not offered to a box's adb (only devices, shell, exec, "
                                    f"sync, install and the like; no forward, reverse or server command)")
                    return
                if up is None:
                    up = self.connect()
                    # no timeout once connected, whatever the connect used (emu.own_connect's): adb keeps connections
                    # quiet for long (track-devices, am instrument -w while a test prints nothing, install waiting on
                    # the package manager, wait-for-device), and a timeout would cut them
                    up.settimeout(None)
                up.sendall(f"{len(body):04x}".encode() + body)
                if verdict != "switch":
                    break
                status = _recv_exact(up, 4)
                if status is None:
                    return
                if status == b"OKAY" and service.startswith("host:tport:"):
                    status += _recv_exact(up, 8) or b""
                conn.sendall(status)
                if not status.startswith(b"OKAY"):
                    break                                # FAIL: its reason follows, as it comes
                switched = True
            _bridge(conn, up)
            conn = up = None
        except OSError:
            pass
        finally:
            for s in (conn, up):
                if s is not None:
                    s.close()

    def __exit__(self, *exc):
        try:
            self.srv.close()
        except OSError:
            pass
        self.path.unlink(missing_ok=True)
        if self.refused:
            text = "; ".join(dict.fromkeys(self.refused))
            jobio.say(f"adb: refused in the box ({len(self.refused)}{'+' if len(self.refused) >= ADB_REFUSED_MAX else ''}"
                      f"): {text} (forward, reverse and the adb server's own commands are not offered)")
            settings.elog("ADB", f"a box's adb asked for what the bridge does not offer: {text}")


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


STOP_WAIT_S = 20          # lsk-boxd: TERM, up to 10 s, then KILL
ALARM_MARGIN_S = 60       # the backstop alarm fires this long after a command's own deadline


class BoxTimeout(Exception):
    """A command's time cap, raised by SIGALRM wherever lsk-job waits (a write that blocks included)."""


def _alarm(signum, frame):
    raise BoxTimeout


RUN_SID = [0]          # the session of the command box_run runs now without the sandbox (0: none)


def run_procs():
    """What a build runs now, for the job's watcher: without the sandbox, the command's session; in the box, all of
    the box's processes (this CLIENT's other builds and its warm Gradle daemon too: their moves count as this one's),
    from the box's PID namespace record; [] when neither can be found."""
    if RUN_SID[0]:
        return [("session", RUN_SID[0])]
    d = jobio.read_record(jobio.PIDNS / f"box-{settings.PEER}.json")
    return [("tree", d["pid"], d["ticks"])] if d and jobio.stamped(d) and jobio.rec_alive(d) else []


def box_run(argv, cwd, env, timeout_s):
    """Run argv inside the peer's box; stream output; return exit code (124 = timeout).
    On a cancel or the timeout the command is stopped and waited for (bounded) before this returns,
    so the gradle lock is never free while the command still runs."""
    if settings.CONF["LSK_SANDBOX"] != "1":           # the owner turned the sandbox off
        write_box_props(False)                        # this host's network: no proxy left from a box of its own
        p = subprocess.Popen(argv, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             start_new_session=True)
        rec = jobio.proc_stamp(p.pid)                # its group is signalled through pidfds, by start time (S-5)
        RUN_SID[0] = p.pid
        expired = threading.Event()

        def expire():                       # a command that prints nothing is stopped at its deadline too
            expired.set()
            for sig, delay in ((signal.SIGTERM, 0), (signal.SIGKILL, STOP_WAIT_S)):
                time.sleep(delay)
                if p.poll() is not None:
                    return
                jobio.signal_recorded(rec, sig, group=True)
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
            RUN_SID[0] = 0
            if p.poll() is None:
                jobio.signal_recorded(rec, signal.SIGTERM, group=True)
                try:
                    p.wait(timeout=STOP_WAIT_S)
                except (subprocess.TimeoutExpired, KeyboardInterrupt):
                    pass
                jobio.signal_recorded(rec, signal.SIGKILL, group=True)
    box_start()
    note_use()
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
        for that close, bounded; an older lsk-boxd notices only its next write, so the bound ends the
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
        try:
            note_end()                         # M-11: the box's idle time runs from here
        except OSError:
            pass
