#!/usr/bin/python3 -I
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""lsk_setup: set up, update, check and clean a Lanstoke SERVER or CLIENT.

Run it through server/install.sh or client/install.sh:
  <side>/install.sh [install]    set up or repair this machine; asks before every change
  <side>/install.sh update       git pull --ff-only, then install with the new code
  <side>/install.sh check        report only; changes nothing
  <side>/install.sh clean        list what this tool set up here; with --apply, remove it
  server/install.sh add-peer <name> [<file>|-]    accept one CLIENT public key
  server/install.sh remove-peer <name>            revoke one CLIENT
  server/install.sh setup                         make what CLIENTs asked for (AVDs, JDKs), each after a y
  client/install.sh rotate-key                    make a new CLIENT key (the SERVER accepts it again)

Every line starts with SERVER or CLIENT. Questions are read from the terminal (/dev/tty), never
from stdin: accepting a CLIENT key, changing sshd or cleaning up needs a person at this machine.
Settings go to <repo>/lsk.local.conf (KEY=VALUE, never executed, not committed).
"""
import argparse
import base64
import fcntl
import grp
import hashlib
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
HOME = Path.home()
CONF = Path(os.environ.get("LSK_CONF") or REPO / "lsk.local.conf")
OLD_CONF = REPO / "lna.local.conf"          # from lna: the settings file's name before the rename
if not os.environ.get("LSK_CONF") and OLD_CONF.is_file() and not CONF.exists():
    CONF = OLD_CONF                         # read (check) until migrate_conf() moves it
SIDE = "SERVER"
PROBLEMS = []
WARNINGS = []
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$")
RESERVED = {"local"}          # lsk-job's name for the SERVER's own user (it may stop any AVD): never a CLIENT's


def client_name_ok(name):
    return bool(NAME_RE.match(name or "")) and name not in RESERVED
BRIDGE = re.compile(r"^(virbr|docker|br-|veth|vboxnet|vmnet|lxcbr|lxdbr|podman|cni)")


# ------------------------------------------------------------------ output and questions
TRANSCRIPT = None      # every line of a run also goes here: SERVER ~/lsk/logs/install.log, CLIENT ~/.cache/lsk/


def log_line(line):
    if TRANSCRIPT:
        try:
            with open(TRANSCRIPT, "a") as f:
                f.write(line + "\n")
        except OSError:
            pass


def say(tag, msg):
    line = f"{SIDE} {tag:<5} {msg}"
    print(line, flush=True)
    log_line(line)


def ok(m): say("ok", m)
def did(m): say("done", m)
def warn(m):
    say("warn", m)
    WARNINGS.append(m)
def info(m): say("", m)


def fail(m):
    say("FAIL", m)
    PROBLEMS.append(m)


def ask(question, default=""):
    """The answer typed at this machine's terminal; None when there is none (a script, an agent).
    Only the controlling terminal counts, never stdin: a pipe or a file cannot answer."""
    try:
        with open("/dev/tty", "w") as out, open("/dev/tty") as inp:   # "r+" fails: a tty can't seek
            out.write(f"{SIDE} ?     {question} ")
            out.flush()
            line = inp.readline()
    except OSError:
        return None
    log_line(f"{SIDE} ?     {question} -> {line.strip()!r}" if line else f"{SIDE} ?     {question} -> (no answer)")
    if not line:
        return None
    return line.strip() or default


def confirm(question, default_yes=False, strong=False):
    """Yes or no from the terminal. strong: only the typed word 'yes' counts."""
    hint = "type yes to go on" if strong else ("Y/n" if default_yes else "y/N")
    a = ask(f"{question} [{hint}]", "y" if default_yes and not strong else "")
    if a is None:
        say("skip", f"no terminal to ask on: {question}")
        return False
    return a == "yes" if strong else a.lower() in ("y", "yes")


def run(argv, **kw):
    kw.setdefault("capture_output", True)
    kw.setdefault("text", True)
    kw.setdefault("timeout", 60)
    try:
        return subprocess.run([str(a) for a in argv], **kw)
    except (OSError, subprocess.SubprocessError) as e:
        return subprocess.CompletedProcess(argv, 127, "", str(e))


# ------------------------------------------------------------------ lsk.local.conf
CONF_HEADER = ["# This machine's Lanstoke setup, written by server/install.sh and client/install.sh.",
               "# KEY=VALUE lines, never executed; no comment after a value. Not committed (.gitignore)."]


def read_conf(path=None):
    """Keys in any case, kept UPPER; when one is set twice, the last line wins (as lsk-job reads it)."""
    out = {}
    try:
        for line in Path(path or CONF).read_text().splitlines():
            k, sep, v = line.partition("=")
            k, v = k.strip(), v.strip()
            if sep and re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", k):
                k = k.upper()
                k = "LSK_" + k[4:] if k.startswith("LNA_") else k      # from lna: a key not moved yet
                out[k] = str(HOME / v[2:]) if v.startswith("~/") else v
    except OSError:
        pass
    return out


def conf_set(updates):
    lines = CONF.read_text().splitlines() if CONF.exists() else list(CONF_HEADER)
    changed = []
    for k, v in updates.items():
        # the key in any case, every line that sets it: a second line further down would win when read
        at = [i for i, line in enumerate(lines) if "=" in line and not line.lstrip().startswith("#")
              and line.partition("=")[0].strip().upper() == k.upper()]
        for i in at:
            if lines[i] != f"{k}={v}":
                lines[i] = f"{k}={v}"
                if k not in changed:
                    changed.append(k)
        if not at:
            lines.append(f"{k}={v}")
            changed.append(k)
    if changed:
        tmp = CONF.with_name(CONF.name + ".tmp")
        tmp.write_text("\n".join(lines) + "\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, CONF)
        did(f"saved {', '.join(changed)} in {CONF}")


# ------------------------------------------------------------------ keys
PUB_RE = re.compile(r"^(ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa) ([A-Za-z0-9+/]+={0,3})(?: +(.*))?$")


def fingerprint(blob):
    digest = hashlib.sha256(base64.b64decode(blob)).digest()
    return "SHA256:" + base64.b64encode(digest).decode().rstrip("=")


def parse_pub(text):
    """(type, blob, comment, fingerprint) of ONE public-key line; ValueError for anything else."""
    if "PRIVATE KEY" in text:
        raise ValueError("this is a PRIVATE key: it must never leave its machine")
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    if len(lines) != 1:
        raise ValueError(f"{len(lines)} lines; a public key is exactly one line")
    m = PUB_RE.match(lines[0])
    if not m:
        raise ValueError("not an ssh public key line (ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa <data> [name])")
    kt, kb, comment = m.group(1), m.group(2), m.group(3) or ""
    try:
        raw = base64.b64decode(kb, validate=True)
    except ValueError:
        raise ValueError("the key data is not base64")
    n = int.from_bytes(raw[:4], "big")
    if raw[4:4 + n].decode(errors="replace") != kt:
        raise ValueError("the key data does not match its type")
    return kt, kb, comment, fingerprint(kb)


# ------------------------------------------------------------------ tools and packages
PKG_BASE = {"python3": "python3", "git": "git", "ssh": "openssh-client", "ssh-keygen": "openssh-client",
            "ssh-keyscan": "openssh-client", "sshd": "openssh-server", "rsync": "rsync", "rrsync": "rsync",
            "bwrap": "bubblewrap", "jq": "jq", "pgrep": "procps",
            "fuser": "psmisc", "ip": "iproute2", "nc": "netcat-openbsd", "avahi-daemon": "avahi-daemon",
            "script": "util-linux"}
PKG = {
    "apt-get": dict(PKG_BASE),
    "dnf": dict(PKG_BASE, ssh="openssh-clients", **{"ssh-keygen": "openssh-clients", "ssh-keyscan": "openssh-clients",
                "pgrep": "procps-ng", "ip": "iproute", "nc": "nmap-ncat",
                "avahi-daemon": "avahi"}),
    "zypper": dict(PKG_BASE, ssh="openssh-clients", **{"ssh-keygen": "openssh-clients", "ssh-keyscan": "openssh-clients",
                   "avahi-daemon": "avahi"}),
    "pacman": dict(PKG_BASE, python3="python", ssh="openssh", **{"ssh-keygen": "openssh", "ssh-keyscan": "openssh",
                   "sshd": "openssh", "pgrep": "procps-ng", "nc": "openbsd-netcat",
                   "avahi-daemon": "avahi"}),
}
INSTALL = {"apt-get": ["apt-get", "install", "-y"], "dnf": ["dnf", "install", "-y"],
           "zypper": ["zypper", "--non-interactive", "install"], "pacman": ["pacman", "-S", "--needed", "--noconfirm"]}


def which(tool):
    if tool == "rrsync":                       # lsk-ssh-gate runs exactly this path
        return "/usr/bin/rrsync" if os.access("/usr/bin/rrsync", os.X_OK) else None
    return shutil.which(tool) or shutil.which(tool, path="/usr/sbin:/sbin")


JAVA = os.environ.get("LSK_SETUP_JAVA", "/usr/bin/java")   # its JDK is one server_java considers


def pkg_manager():
    return next((pm for pm in ("apt-get", "dnf", "zypper", "pacman") if shutil.which(pm)), None)


def ensure_tools(tools, mode, why):
    """Check the tools; in install mode offer to install what is missing, then check again."""
    tools = tools + [t for t in os.environ.get("LSK_SETUP_EXTRA_TOOLS", "").split() if t]   # tests
    missing = [t for t in tools if not which(t)]
    if not missing:
        ok(f"tools: {' '.join(tools)}")
        return True
    pm = pkg_manager() or ""
    pkgs = sorted({PKG[pm].get(t, t) for t in missing}) if pm else []
    cmd = (["sudo"] + INSTALL[pm] + pkgs) if pm else []
    label = ", ".join(missing)
    if mode == "check" or not pm:
        fail(f"missing: {label} ({why})" + (f"; install with: {' '.join(cmd)}" if pm else "; no known package manager"))
        return False
    warn(f"missing: {label} ({why})")
    if not confirm(f"install them now with: {' '.join(cmd)} ?", default_yes=True):
        fail(f"missing: {label}; install with: {' '.join(cmd)}")
        return False
    if subprocess.run(cmd).returncode != 0 and pm == "apt-get":
        subprocess.run(["sudo", "apt-get", "update"])
        subprocess.run(cmd)
    still = [t for t in missing if not which(t)]
    if still:
        fail(f"still missing after the install: {', '.join(still)}")
        return False
    did(f"installed {' '.join(pkgs)}")
    return True


def lan_subnets():
    """This machine's LAN /24s, without VM and container bridges."""
    r = run(["ip", "-4", "-o", "addr", "show", "scope", "global"])
    nets = set()
    for line in (r.stdout or "").splitlines():
        f = line.split()
        if len(f) > 3 and not BRIDGE.match(f[1]):
            o = f[3].split("/")[0].split(".")
            if len(o) == 4:
                nets.add(".".join(o[:3]) + ".0/24")
    return ",".join(sorted(nets))


def git_head():
    r = run(["git", "-C", REPO, "describe", "--always", "--dirty", "--abbrev=7"])
    return r.stdout.strip() if r.returncode == 0 else "unknown"


def git_update(after_args):
    """git pull --ff-only in this clone, then run install again with the new code."""
    before = run(["git", "-C", REPO, "rev-parse", "HEAD"]).stdout.strip()
    info(f"git pull in {REPO} ...")
    if subprocess.run(["git", "-C", str(REPO), "pull", "--ff-only"]).returncode != 0:
        fail("git pull failed (local changes or a diverged branch?): see git status in " + str(REPO))
        return 1
    after = run(["git", "-C", REPO, "rev-parse", "HEAD"]).stdout.strip()
    (ok if before == after else did)(f"this clone is at {git_head()}" + ("" if before == after else f" (was {before[:7]})"))
    script = REPO / SIDE.lower() / "install.sh"
    args = [str(script), "install", *after_args]
    if before != after:
        args.append("--code-changed")
    os.execv(script, args)


def summary(ready_msg):
    if PROBLEMS:
        say("FAIL", f"{len(PROBLEMS)} problem(s), see the FAIL lines above")
        return 1
    ok(ready_msg + (f" ({len(WARNINGS)} warning(s) above)" if WARNINGS else ""))
    return 0


# ================================================================== SERVER
HOLD = HOME / ".claude" / "tools" / "holders" / "hold"
HOLD_MARK = HOLD.with_name(".installed-by-lsk")
HOLD_SRC = REPO / "server" / "tools" / "hold"
DROPIN = Path("/etc/ssh/sshd_config.d/00-no-password.conf")
DROPIN_TEXT = "PasswordAuthentication no\nKbdInteractiveAuthentication no\n"
GATE = REPO / "server" / "lsk-ssh-gate"
AK = HOME / ".ssh" / "authorized_keys"
GATE_RE = re.compile(r'^command="(?P<gate>\S*l(?:sk|na)-ssh-gate) (?P<name>[A-Za-z0-9._-]+)",restrict,from="(?P<frm>[^"]*)" '
                     r'(?P<kt>\S+) (?P<kb>\S+)(?: (?P<comment>.*))?$')


def lsk_home(conf):
    """LSK_HOME; else ~/lsk; else ~/lna while only that exists (from lna: migrate_home moves it; nothing but the
    installers reads ~/lna)."""
    default = HOME / "lna" if (HOME / "lna").is_dir() and not (HOME / "lsk").exists() else HOME / "lsk"
    return Path(os.environ.get("LSK_HOME") or conf.get("LSK_HOME") or default)


def host_key_file():
    return Path(os.environ.get("LSK_HOST_KEY", "/etc/ssh/ssh_host_ed25519_key.pub"))


def this_host():
    """This machine's short name, as `hostname` gives it: CLIENTs know the SERVER by it."""
    return (run(["hostname"]).stdout.strip().split(".") or [""])[0] or socket.gethostname().split(".")[0]


def allowed_subnets(conf):
    """Where CLIENT keys may connect from: LSK_ALLOW, else this machine's LAN /24s (never loopback)."""
    nets = os.environ.get("LSK_ALLOW") or conf.get("LSK_ALLOW") or lan_subnets()
    return ",".join(n for n in nets.split(",") if n and not n.startswith("127."))


def same_path(a, b):
    return os.path.realpath(a) == os.path.realpath(b)


def gate_line(name, kt, kb, frm):
    return f'command="{GATE} {name}",restrict,from="{frm}" {kt} {kb} lsk:{name}\n'


def ak_read():
    return AK.read_text().splitlines(keepends=True) if AK.exists() else []


def ak_write(lines):
    """Back up authorized_keys, then replace it in one step (a temp file renamed over it).
    The backup is a new file: mode 600, dated now (a copy keeping the old date looked like no
    backup in ls). Returns its path, or None when there was no file to back up."""
    AK.parent.mkdir(mode=0o700, exist_ok=True)
    bak = None
    if AK.exists():
        stamp, n = time.strftime("%Y%m%d-%H%M%S"), 0
        bak = AK.with_name(f"authorized_keys.bak.{stamp}")
        while bak.exists():
            n += 1
            bak = AK.with_name(f"authorized_keys.bak.{stamp}.{n}")
        fd = os.open(bak, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(AK.read_bytes())
    tmp = AK.with_name("authorized_keys.lsk-tmp")
    tmp.write_text("".join(line if line.endswith("\n") else line + "\n" for line in lines))
    os.chmod(tmp, 0o600)
    os.replace(tmp, AK)
    return str(bak) if bak else None


def saved(bak):
    return f"{AK} saved" + (f", backup {bak}" if bak else "")


def gate_entries(lines):
    out = []
    for i, line in enumerate(lines):
        m = GATE_RE.match(line.rstrip("\n"))
        if m:
            out.append(dict(m.groupdict(), index=i))
    return out


def sdk_ok(p):
    return bool(p) and os.access(Path(p) / "platform-tools" / "adb", os.X_OK) \
        and os.access(Path(p) / "emulator" / "emulator", os.X_OK)


def avds_in(sdk, avd_home):
    if sdk_ok(sdk):
        r = run([Path(sdk) / "emulator" / "emulator", "-list-avds"],
                env=dict(os.environ, ANDROID_AVD_HOME=str(avd_home)), timeout=30)
        names = [x.strip() for x in (r.stdout or "").splitlines() if x.strip() and not x.startswith("INFO")]
        if names:
            return names
    return sorted(f.stem for f in Path(avd_home).glob("*.ini"))


def pick_dir(label, current, candidates, valid, describe, mode, reconfigure, hint, optional=False):
    """A folder from the config if usable, else asked for (Enter takes the first usable candidate)."""
    if current and valid(current) and not reconfigure:
        ok(f"{label}: {current} ({describe(current)})")
        return current
    if current and not valid(current):
        warn(f"{label}: {current} (from {CONF.name}) is not usable: {hint}")
    found = next((str(c) for c in candidates if c and valid(c)), "")
    if mode == "check":
        if found:
            warn(f"{label}: not saved yet; found {found} ({describe(found)})")
        elif optional:
            warn(f"{label}: none found ({hint})")
        else:
            fail(f"{label}: none found ({hint})")
        return found
    while True:
        extra = f", or Enter for {found}" if found else (", or Enter to skip" if optional else "")
        a = ask(f"{label}: paste its folder{extra}:", found)
        if a is None:
            if found:
                say("skip", f"no terminal to ask on: using {found}")
                return found
            (warn if optional else fail)(f"{label}: none found and no terminal to ask ({hint})")
            return ""
        p = os.path.abspath(os.path.expanduser(a.strip().strip("'\"")))
        if a and valid(p):
            ok(f"{label}: {p} ({describe(p)})")
            return p
        if not a and optional:
            warn(f"{label}: skipped ({hint})")
            return ""
        warn(f"{label}: {p} is not usable: {hint}")


def server_tools(mode):
    ensure_tools(["python3", "git", "ssh", "ssh-keygen", "sshd", "rsync", "rrsync", "bwrap",
                  "jq", "pgrep", "ip"], mode, "the server, its sandbox and the local-use check need them")


JVM_DIR = Path(os.environ.get("LSK_SETUP_JVM_DIR", "/usr/lib/jvm"))   # tests move it
# where lsk-job looks for JDKs: the box mounts /usr and /opt read-only (tests: only JVM_DIR)
JDK_ROOTS = [JVM_DIR] if os.environ.get("LSK_SETUP_JVM_DIR") else \
    [Path(p) for p in ("/usr/lib/jvm", "/usr/lib64/jvm", "/usr/java", "/opt")]
BOX_RO = tuple(os.environ.get("LSK_SETUP_BOX_RO", "/usr/ /opt/").split())   # tests widen it
JDK_PKG = {"apt-get": "openjdk-{}-jdk-headless", "dnf": "java-{}-openjdk-devel", "zypper": "java-{}-openjdk-devel",
           "pacman": "jdk{}-openjdk"}
JDKS_OFFERED = (17, 21)


def jdk_release_major(d):
    """The major version in <jdk>/release (JAVA_VERSION="17.0.13" -> 17, "1.8.0_x" -> 8), or 0."""
    try:
        m = re.search(r'^JAVA_VERSION="(\d+)(?:\.(\d+))?', (Path(d) / "release").read_text(errors="replace"), re.M)
    except OSError:
        return 0
    if not m:
        return 0
    return int(m.group(2) or 0) if m.group(1) == "1" else int(m.group(1))


def jdk_ok(d):
    """A JDK Gradle can run on: bin/java, bin/javac and a release file; its major, else 0."""
    d = Path(d)
    return jdk_release_major(d) if os.access(d / "bin" / "java", os.X_OK) and (d / "bin" / "javac").is_file() else 0


def root_jdks():
    """{real path: major} of the JDKs (bin/javac and a release file) under /usr/lib/jvm, /opt and the like:
    the ones lsk-job lists for the Gradle toolchains in each box."""
    found = {}
    for root in JDK_ROOTS:
        try:
            cands = [d for d in root.iterdir() if d.is_dir()]
            if str(root) == "/opt":                     # /opt/<jdk> or /opt/<vendor>/<jdk>
                cands += [s for d in cands if not (d / "bin").is_dir() for s in d.iterdir() if s.is_dir()]
        except OSError:
            continue
        for d in cands:
            real = Path(os.path.realpath(d))
            if real not in found and (real / "bin" / "javac").is_file() and jdk_release_major(real):
                found[real] = jdk_release_major(real)
    return found


def jdk_majors(java_home=""):
    """Majors of the JDKs the box sees: those under the roots and the one Gradle runs on (LSK_JAVA_HOME)."""
    have = set(root_jdks().values())
    if java_home and (Path(java_home) / "bin" / "javac").is_file() and jdk_release_major(java_home):
        have.add(jdk_release_major(java_home))
    return have


def box_sees(d):
    return str(d).startswith(BOX_RO) or any(Path(d).is_relative_to(r) for r in JDK_ROOTS)


def mount_refusal(d, conf):
    """Why folder d must not be mounted into a CLIENT's box (it would show more than a JDK), or ''."""
    d, home = Path(os.path.realpath(d)), Path(os.path.realpath(HOME))
    if home.is_relative_to(d):
        return f"{d} holds {home}"
    for secret in (home / ".ssh", Path(os.path.realpath(lsk_home(conf))), home / ".gnupg"):
        if d.is_relative_to(secret) or secret.is_relative_to(d):
            return f"{d} is or holds {secret}"
    return ""


def java_of(java):
    """The JDK folder a java binary belongs to (<jdk>/bin/java, or <jdk>/jre/bin/java of a Java 8)."""
    d = Path(os.path.realpath(java)).parent.parent
    return d.parent if d.name == "jre" and (d.parent / "bin" / "java").exists() else d


def server_java(mode, conf, reconfigure):
    """The JDK (17 or newer) Gradle's launcher runs on in each CLIENT's box, saved as LSK_JAVA_HOME. Looked
    for in this order: the one saved, JAVA_HOME, /usr/bin/java's, then the oldest 17+ under /usr/lib/jvm and
    /opt (Gradle before 8.5 does not start on Java 21). One outside /usr and /opt is used only after a y:
    the box then mounts that one folder read-only. Toolchains still get every JDK the box sees."""
    saved = "" if reconfigure else conf.get("LSK_JAVA_HOME", "")
    cands = [(saved, f"LSK_JAVA_HOME in {CONF.name}")] if saved else []
    if os.environ.get("JAVA_HOME"):
        cands.append((os.environ["JAVA_HOME"], "JAVA_HOME"))
    if os.path.exists(JAVA):
        cands.append((str(java_of(JAVA)), JAVA))
    cands += [(str(p), "") for p, v in sorted(root_jdks().items(), key=lambda kv: (kv[1], str(kv[0]))) if v >= 17]
    seen = set()
    for p, where in cands:
        real = Path(os.path.realpath(os.path.expanduser(p)))
        if real in seen:
            continue
        seen.add(real)
        named = f"{where}: {p}" if where else p
        v = jdk_ok(real)
        if not v:
            if where:
                warn(f"{named} is not a JDK (bin/java, bin/javac and a release file): not used for Gradle")
            continue
        if v < 17:
            if where:
                warn(f"{named} is JDK {v}: Gradle in the box needs 17 or newer; not used")
            continue
        why = mount_refusal(real, conf)
        if why:
            warn(f"{named}: not used for Gradle: {why}, which a CLIENT's box must not see; point it at the JDK's "
                 f"own folder")
            continue
        desc = f"JDK {v} at {real}" + (f" ({where})" if where else "")
        mounted = not box_sees(real)
        if mounted and p != saved:
            if mode == "check":
                warn(f"Gradle in the box: install would offer {desc}; it is outside /usr and /opt, so the box "
                     f"would mount that one folder read-only")
                return str(real)
            if not confirm(f"Gradle in each CLIENT's box needs a JDK 17+. Use {desc}? It is outside /usr and "
                           f"/opt: the box mounts this one folder read-only", default_yes=True):
                continue
        ok(f"Gradle in the box runs on {desc}" + ("; the box mounts it read-only" if mounted else "")
           + ("" if p == saved else ("; saved as LSK_JAVA_HOME" if mode != "check" else "; install saves it")))
        return str(real)
    pm = pkg_manager()
    cmd = ["sudo"] + INSTALL[pm] + [JDK_PKG[pm].format(17)] if pm in JDK_PKG else []
    what = (f"no JDK 17 or newer for Gradle (looked at JAVA_HOME, {JAVA} and {', '.join(map(str, JDK_ROOTS))}; "
            f"a JDK has bin/java, bin/javac and a release file)")
    if mode == "check" or not cmd:
        fail(what + (f"; install with: {' '.join(cmd)}" if cmd else "; install one"))
        return ""
    if not confirm(f"{what}. Install with: {' '.join(cmd)} ?", default_yes=True):
        fail(f"{what}; CLIENTs' builds cannot run until one is there: {' '.join(cmd)}")
        return ""
    subprocess.run(cmd)
    new = sorted((v, str(p)) for p, v in root_jdks().items() if v >= 17)
    if new:
        did(f"installed JDK {new[0][0]}: Gradle in the box runs on {new[0][1]}")
        return new[0][1]
    fail(f"{what}, still, after the install")
    return ""


def server_jdks(mode, java_home=""):
    """CLIENT projects may pin their Gradle daemon or toolchain to a JDK; Gradle in the box finds the JDKs
    under /usr/lib/jvm and /opt, and the one it runs on. Offer the usual ones that are missing; never required."""
    have = jdk_majors(java_home)
    want = [v for v in JDKS_OFFERED if v not in have]
    if not want:
        ok(f"JDKs for CLIENT projects' Gradle toolchains: {' '.join(map(str, sorted(have)))}")
        return
    pm = pkg_manager()
    cmd = ["sudo"] + INSTALL[pm] + [JDK_PKG[pm].format(v) for v in want] if pm in JDK_PKG else []
    what = (f"no JDK {' or '.join(map(str, want))} for Gradle toolchains (JDKs here: "
            f"{' '.join(map(str, sorted(have))) or 'none'}): a CLIENT project whose toolchain asks for it fails here")
    if mode == "check" or not cmd:
        warn(what + (f"; install with: {' '.join(cmd)}" if cmd else ""))
        return
    if not confirm(f"{what}. Install with: {' '.join(cmd)} ?"):
        warn(what + f"; install later with: {' '.join(cmd)}")
        return
    subprocess.run(cmd)
    still = [v for v in want if v not in jdk_majors(java_home)]
    if still:
        warn(f"JDK {' '.join(map(str, still))} still missing in {JVM_DIR} after the install")
    else:
        did(f"installed JDK {' '.join(map(str, want))}")


KVM_DEV = Path(os.environ.get("LSK_SETUP_KVM_DEV", "/dev/kvm"))     # tests move it


def server_kvm(mode, sdk):
    """Emulators need /dev/kvm. A desktop login may reach it through its own access (an ACL) while the
    account is not in the device's group: then it fails with no one logged in at the SERVER (headless,
    after a reboot). So the account belongs in that group: sudo usermod -aG kvm <account>, after a y."""
    user = os.environ.get("USER") or HOME.name
    if not KVM_DEV.exists():
        warn(f"no {KVM_DEV}: emulators cannot start here. Turn on hardware virtualization (Intel VT-x or AMD-V/SVM) "
             f"in the BIOS/UEFI setup and reboot; builds work without it")
        return
    try:
        group = os.environ.get("LSK_SETUP_KVM_GROUP") or grp.getgrgid(KVM_DEV.stat().st_gid).gr_name
    except (KeyError, OSError):
        group = "kvm"
    try:
        g = grp.getgrnam(group)
        gid, listed = g.gr_gid, user in g.gr_mem
    except KeyError:
        gid, listed = None, False
    usable = os.access(KVM_DEV, os.R_OK | os.W_OK)
    if gid is not None and (gid == os.getgid() or gid in os.getgroups()):
        ok(f"KVM: {KVM_DEV} usable, {user} is in group {group}")
        accel_check(sdk)
        return
    if listed:
        warn(f"KVM: {user} is in group {group}, but this login started before that: log in again (or reboot), "
             f"then server/lsk-server.sh restart, so the emulators Lanstoke starts can use {KVM_DEV}")
        return
    fix = ["sudo", "usermod", "-aG", group, user]
    what = (f"KVM: {KVM_DEV} works now only through this desktop login's own access, which ends with it: a Lanstoke "
            f"server started over SSH, or after you log out, cannot start emulators" if usable else
            f"KVM: {KVM_DEV} is not usable by {user}: emulators cannot start") \
        + f". Usually that means the account is not in the {group} group"
    if mode == "check":
        warn(f"{what}; fix: {' '.join(fix)}, then log in again")
        return
    if not confirm(f"{what}. Add it now: {' '.join(fix)} ?", default_yes=True):
        warn(f"{what}; later: {' '.join(fix)}, then log in again")
        return
    if subprocess.run(fix).returncode == 0:
        did(f"added {user} to group {group}: log in again (or reboot), then server/lsk-server.sh restart, so the "
            f"emulators Lanstoke starts can use {KVM_DEV}")
    else:
        warn(f"{' '.join(fix)} failed; run it by hand, then log in again")


def accel_check(sdk):
    """The emulator's own word on hardware acceleration. It prints "accel:", a number, its sentence,
    "accel": only the sentence is shown."""
    emu = Path(sdk or "") / "emulator" / "emulator"
    if not sdk or not os.access(emu, os.X_OK):
        return
    r = run([str(emu), "-accel-check"], timeout=60)
    text = ((r.stdout or "") + (r.stderr or "")).strip()
    line = next((l.strip() for l in text.splitlines() if l.strip() and not re.fullmatch(r"accel:?|[0-9]+", l.strip())), "")
    (ok if r.returncode == 0 else warn)(f"emulator -accel-check: {line or ('usable' if r.returncode == 0 else 'failed')}")


def server_cmdline_tools(sdk):
    """The SDK Command-line Tools (latest): android (sdk list/install, avd images, avd create's downloads) and
    avdmanager (avd create). Older versions have avdmanager but no android. Builds and the AVDs already here
    work without them, so a gap is a warning, with the exact fix."""
    if not sdk:
        return
    d = Path(sdk) / "cmdline-tools" / "latest"
    missing = [t for t in ("android", "avdmanager") if not os.access(d / "bin" / t, os.X_OK)]
    try:
        m = re.search(r"^Pkg\.Revision=(\S+)", (d / "source.properties").read_text(errors="replace"), re.M)
    except OSError:
        m = None
    ver = f" {m.group(1)}" if m else ""
    if not missing:
        ok(f"SDK Command-line Tools{ver}: android and avdmanager (CLIENTs' sdk install, avd images, avd create)")
        return
    studio = ("in Android Studio, Tools > SDK Manager, tab SDK Tools: tick Android SDK Command-line Tools (latest), "
              "Apply")
    unzip = (f"without Studio, the \"Command line tools only\" zip from developer.android.com/studio: "
             f"mkdir -p {d.parent} && cd {d.parent} && unzip ~/Downloads/commandlinetools-linux-*_latest.zip && "
             f"mv cmdline-tools latest")
    cannot = "CLIENTs cannot use sdk install, avd images or avd create (builds and the AVDs here work)"
    if d.is_dir():
        warn(f"SDK Command-line Tools{ver} in {d} have no {' or '.join(missing)}: {cannot}. Update them: {studio} "
             f"(it shows the update); or {unzip.replace(' && unzip', ' && mv latest latest.old && unzip')}")
    else:
        warn(f"no SDK Command-line Tools in {d}: {cannot}. Install them: {studio}; or {unzip}")


def sshd_unit():
    for u in ("ssh", "sshd"):
        if run(["systemctl", "list-unit-files", f"{u}.service"]).stdout.count(f"{u}.service"):
            return u
    return "ssh"


def server_sshd(mode):
    unit = sshd_unit()
    active = any(run(["systemctl", "is-active", u]).stdout.strip() == "active" for u in (unit, f"{unit}.socket"))
    if active:
        ok(f"sshd is running ({unit})")
        return
    if mode != "check" and confirm(f"sshd is not running: start it now and at boot (sudo systemctl enable --now {unit})?",
                                   default_yes=True):
        subprocess.run(["sudo", "systemctl", "enable", "--now", unit])
        if run(["systemctl", "is-active", unit]).stdout.strip() == "active":
            did(f"sshd started ({unit})")
            return
    fail(f"sshd is not running: CLIENTs cannot connect (sudo systemctl enable --now {unit})")


def server_android(mode, conf, reconfigure):
    env_sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    sdk = pick_dir("SERVER Android SDK", conf.get("ANDROID_HOME"),
                   [env_sdk, HOME / "Android" / "Sdk", "/opt/android-sdk", "/usr/lib/android-sdk"],
                   sdk_ok, lambda p: "adb and emulator found", mode, reconfigure,
                   "it must contain platform-tools/adb and emulator/emulator; install Android Studio or the "
                   "command-line tools, then: sdkmanager \"platform-tools\" \"emulator\"")
    avd_home = pick_dir("SERVER AVD folder", conf.get("ANDROID_AVD_HOME"),
                        [os.environ.get("ANDROID_AVD_HOME"), HOME / ".android" / "avd"],
                        lambda p: Path(p).is_dir() and bool(avds_in(sdk, p)),
                        lambda p: f"AVDs: {' '.join(avds_in(sdk, p))}", mode, reconfigure,
                        "it must contain <name>.ini files and their <name>.avd folders; builds work without AVDs",
                        optional=True)
    return sdk, avd_home


def server_hold(mode, conf):
    path = conf.get("LSK_HOLD", str(HOLD))
    if path.strip().lower() == "off":
        ok("local-use check: turned off (LSK_HOLD=off)")
        return
    p = Path(path)
    if os.access(p, os.X_OK):
        same = p.read_bytes() == HOLD_SRC.read_bytes()
        ok(f"local-use check: holders tool at {p}" + ("" if same else " (another version than the repo's, left as is)"))
        return
    if mode == "check":
        warn(f"local-use check: no holders tool at {p}; install puts the repo's copy there")
        return
    if p != HOLD:
        fail(f"local-use check: LSK_HOLD={p} is not an executable file")
        return
    if confirm(f"install the holders tool to {HOLD} (CLIENT jobs then wait for this SERVER's own use)?",
               default_yes=True):
        HOLD.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(HOLD_SRC, HOLD)
        os.chmod(HOLD, 0o755)
        HOLD_MARK.write_text("installed by Lanstoke server/install.sh; clean --remove-hold deletes it\n")
        did(f"local-use check: holders tool installed at {HOLD}")
    else:
        warn("local-use check: off until a holders tool is installed")


def peer_files():
    out = []
    for f in sorted((REPO / "keys" / "peers").glob("*.pub")):
        if not client_name_ok(f.stem):
            fail(f"keys/peers/{f.name}: bad CLIENT name (letters, digits, . _ - only; not 'local')")
            continue
        try:
            out.append((f.stem, *parse_pub(f.read_text())))
        except (ValueError, OSError) as e:
            fail(f"keys/peers/{f.name}: {e}; not used")
    return out


def server_peers(mode, conf, subnet):
    """CLIENT keys: a key works only after a 'y' typed here. Only Lanstoke's own lines change."""
    lines = ak_read()
    changed = False
    seen = set()
    declined = []
    for name, kt, kb, _comment, fp in peer_files():
        seen.add(name)
        entries = gate_entries(lines)
        have = [e for e in entries if e["name"] == name]
        if any(e["kb"] == kb for e in have):
            ok(f"CLIENT {name} is onboarded ({fp})")
            continue
        other = [e["name"] for e in entries if e["kb"] == kb]
        if other:
            warn(f"CLIENT {name}: the same key is onboarded as {', '.join(other)}")
        if mode == "check":
            warn(f"CLIENT {name}: {'a new key' if have else 'not onboarded yet'} ({fp}); install asks you to accept it")
            continue
        if have:
            old = ", ".join(fingerprint(e["kb"]) for e in have)
            q = f"CLIENT {name} has a NEW key: old {old}, new {fp}. Replace the old one?"
        else:
            q = f"accept CLIENT {name} with key {fp} (from keys/peers/{name}.pub)?"
        if not confirm(q):
            info(f"CLIENT {name}: not accepted")
            declined.append(name)
            continue
        drop = {e["index"] for e in have}
        lines = [x for i, x in enumerate(lines) if i not in drop] + [gate_line(name, kt, kb, subnet)]
        changed = True
        (lsk_home(conf) / "ws" / name / "_out").mkdir(parents=True, exist_ok=True)
        did(f"CLIENT {name} accepted ({fp}), from {subnet} only")
    for e in gate_entries(lines):
        if e["name"] not in seen:
            info(f"CLIENT {e['name']} is onboarded without a keys/peers file ({fingerprint(e['kb'])}); kept")
    # the gate path (a moved clone) and the allowed subnet (another network) of every Lanstoke line
    stale = [e for e in gate_entries(lines) if not same_path(e["gate"], GATE) or set(e["frm"].split(",")) != set(subnet.split(","))
             or os.path.basename(e["gate"]) != GATE.name]     # from lna: a line through the old gate's name
    if any(os.path.basename(e["gate"]) != GATE.name for e in stale):
        info("key lines through lna-ssh-gate (its name before the rename) move to lsk-ssh-gate: the same keys")
    if stale:
        names = ", ".join(sorted({e["name"] for e in stale}))
        what = "point at another clone or allow another network than " + subnet
        if mode == "check":
            warn(f"CLIENT key lines of {names} {what}; install offers to update them")
        elif confirm(f"the CLIENT key lines of {names} {what}. Update them to {GATE} and {subnet}?"):
            for e in stale:
                lines[e["index"]] = gate_line(e["name"], e["kt"], e["kb"], subnet)
            changed = True
            did(f"CLIENT key lines updated: {names}")
        else:
            warn(f"CLIENT key lines of {names} left as they are")
    if changed:
        did(saved(ak_write(lines)))
    if not gate_entries(lines):
        if declined:      # 4. the keys are there; the user said no to them this time
            more = len(declined) > 1
            warn(f"CLIENT{'s' if more else ''} {', '.join(declined)} {'were' if more else 'was'} not accepted; "
                 f"run server/install.sh again to accept {'them' if more else 'it'}")
        elif seen:
            warn(f"no CLIENT is onboarded yet: run server/install.sh to accept {', '.join(sorted(seen))}")
        elif keys_stay_local():
            warn("no CLIENT is onboarded yet: run client/install.sh on a CLIENT, copy the keys/peers/<name>.pub it "
                 "writes into keys/peers/ here, then run server/install.sh again (or: server/install.sh add-peer "
                 "<name> with the line it prints)")
        else:
            warn("no CLIENT is onboarded yet: run client/install.sh on a CLIENT, git push there, then "
                 "server/install.sh update here")


def password_login(user):
    """True/False: does sshd here still offer password login? None when it can't be told."""
    r = run(["ssh", "-F", "none", "-o", "BatchMode=yes", "-o", "PubkeyAuthentication=no",
             "-o", "PreferredAuthentications=password,keyboard-interactive", "-o", "StrictHostKeyChecking=no",
             "-o", "UserKnownHostsFile=/dev/null", "-o", "ConnectTimeout=5", f"{user}@127.0.0.1", "true"], timeout=20)
    m = re.search(r"Permission denied \(([^)]*)\)", r.stderr or "")
    if not m:
        return None
    return bool({"password", "keyboard-interactive"} & set(m.group(1).split(",")))


def server_password(mode, user):
    offered = password_login(user)
    if offered is False:
        ok("sshd: password login is off (keys only)")
        return
    if offered is None:
        warn("sshd: could not tell whether password login is on")
        return
    if mode == "check":
        warn("sshd: password login is ON; install offers to turn it off")
        return
    warn("sshd: password login is ON. CLIENTs never need it; anyone on the network can try passwords.")
    if os.environ.get("SSH_CONNECTION"):
        warn("you are logged in over SSH: if YOUR login uses a password, turning it off locks you out of "
             "SSH (this session stays open). Do it at this machine's keyboard if unsure.")
    if not confirm(f"turn password login off ({DROPIN}, sshd -t, reload)?", strong=True):
        warn("sshd: password login stays on")
        return
    if subprocess.run(["sudo", "tee", str(DROPIN)], input=DROPIN_TEXT, text=True,
                      stdout=subprocess.DEVNULL).returncode != 0 \
            or subprocess.run(["sudo", "sshd", "-t"]).returncode != 0:
        subprocess.run(["sudo", "rm", "-f", str(DROPIN)])       # sshd must still start next time
        fail(f"sshd: could not write or validate {DROPIN}; removed it again, nothing reloaded")
        return
    unit = sshd_unit()
    if subprocess.run(["sudo", "systemctl", "reload", unit]).returncode != 0:
        subprocess.run(["sudo", "systemctl", "restart", unit])
    if password_login(user) is False:
        did("sshd: password login is off")
    else:
        fail(f"sshd: password login still offered; check that sshd_config includes sshd_config.d/ "
             f"(sudo sshd -T | grep -i passwordauthentication)")


def server_network(mode):
    if Path("/etc/ufw/ufw.conf").exists() and re.search(r"^ENABLED=yes", Path("/etc/ufw/ufw.conf").read_text(), re.M):
        warn("ufw firewall is on: CLIENTs need port 22 from the LAN (sudo ufw allow from <lan>/24 to any port 22 proto tcp)")
    if run(["systemctl", "is-active", "avahi-daemon"]).stdout.strip() == "active":
        ok(f"mDNS: CLIENTs can find this SERVER as {socket.gethostname()}.local")
        return
    msg = "mDNS (avahi-daemon) is off: CLIENTs find this SERVER by scanning the LAN (slower)"
    if mode == "check":
        warn(msg)
        return
    warn(msg)
    if shutil.which("avahi-daemon", path="/usr/sbin:/sbin:/usr/bin") or ensure_tools(["avahi-daemon"], mode, "mDNS name"):
        if confirm("start mDNS now and at boot (sudo systemctl enable --now avahi-daemon)?", default_yes=True):
            subprocess.run(["sudo", "systemctl", "enable", "--now", "avahi-daemon"])


SIZING_DEFAULTS = {"LSK_GRADLE_WORKERS": 3, "LSK_MAX_EMUS": 2, "LSK_MAX_GRADLE": 1,     # lsk-job's own defaults
                   "LSK_CPUS_PER_AVD": 2}


def mem_total_gb():
    try:
        for line in open("/proc/meminfo"):
            if line.startswith("MemTotal:"):
                return int(line.split()[1]) / 2**20
    except OSError:
        pass
    return 0.0


def sizing_proposal():
    """Limits from this machine's CPUs and memory: a build's workers (all CPUs but one; each job is then
    sized from the load when it starts), Gradle jobs at once (two from 8 CPUs and 24 GB; a second one still waits for
    LSK_GRADLE_MIN_MB available), the CPUs counted for each AVD and each build (L-29: 1 below 4 CPUs, where 2 would
    leave a build beside an AVD no room at all; else a quarter of the CPUs, 2 to 4), and AVDs at once: about 4 GB
    each after 6 GB for the owner's own use and a build, and no more than that CPU rule admits (a first AVD, then
    each one more only with room for a build beside them: the CPUs // that count - 1, at least 1)."""
    cpus, gb = int(os.environ.get("LSK_SETUP_CPUS") or 0) or os.cpu_count() or 1, mem_total_gb()     # tests set CPUs
    per = 1 if cpus < 4 else max(2, min(4, cpus // 4))
    return ({"LSK_GRADLE_WORKERS": max(1, cpus - 1), "LSK_MAX_EMUS": max(1, min(4, int((gb - 6) // 4), cpus // per - 1)),
             "LSK_MAX_GRADLE": 2 if cpus >= 8 and gb >= 24 else 1, "LSK_CPUS_PER_AVD": per},
            f"{cpus} CPUs, {gb:.0f} GB memory")


def server_sizing(mode, conf):
    """Propose each sizing setting lsk.local.conf lacks, once; one the owner set is never touched."""
    prop, measured = sizing_proposal()
    have = {k: conf[k] for k in prop if k in conf}
    missing = {k: v for k, v in prop.items() if k not in conf}
    if have:
        ok(f"sizing: {' '.join(f'{k}={v}' for k, v in have.items())} in lsk.local.conf (measured {measured})")
    if not missing:
        return
    text = " ".join(f"{k}={v}" for k, v in missing.items())
    if mode == "check":
        info(f"sizing: install proposes {text} (measured {measured}; Lanstoke's defaults until then)")
        return
    if confirm(f"sizing from this SERVER ({measured}): {text} (a build's workers at most, AVDs and Gradle jobs "
               f"at once, the CPUs each AVD takes). Save it in lsk.local.conf?", default_yes=True):
        conf_set({k: str(v) for k, v in missing.items()})
    else:
        info("sizing: Lanstoke's defaults kept (" + " ".join(f"{k}={SIZING_DEFAULTS[k]}" for k in missing) + ")")


def server_port(conf):
    return int(os.environ.get("LSK_PORT") or conf.get("LSK_PORT") or 8765)


def server_pong(conf):
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{server_port(conf)}/ping", timeout=3) as r:
            return r.read().decode(errors="replace").startswith("PONG")
    except OSError:
        return False


def server_running(conf):
    """Whether the pid server.pid names is a live lsk-server: its command line runs lsk-server.py, as lsk-server.sh
    checks it. A pid the system gave another process since (the server gone, the file left) is not it: never stopped
    or reported running as the server."""
    try:
        pid = int((lsk_home(conf) / "server.pid").read_text().strip())
        args = Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0") if pid > 0 else []
    except (OSError, ValueError):
        return False
    return any(a == b"lsk-server.py" or a.endswith(b"/lsk-server.py") for a in args)


def server_process(mode, conf, args):
    ctl = REPO / "server" / "lsk-server.sh"
    running = server_running(conf)
    if mode == "check" or args.no_start:
        (ok if running and server_pong(conf) else warn)(
            "server: " + ("running, answers on 127.0.0.1" if running and server_pong(conf) else "not running"))
        return
    # a running server keeps the code and settings it started with: restart when either is newer
    newer = [f.name for f in (REPO / "server" / "lsk-server.py", REPO / "server" / "lsk-server.sh", CONF)
             if running and f.exists() and f.stat().st_mtime > (lsk_home(conf) / "server.pid").stat().st_mtime]
    if running and not (args.code_changed or args.restart or newer):
        verb = None
    else:
        verb = "restart" if running else "start"
        if newer:
            info(f"server: {', '.join(newer)} changed since it started")
    if verb:
        r = run([ctl, verb], timeout=60)
        if r.returncode != 0:
            fail(f"server: {verb} failed: {(r.stdout + r.stderr).strip()[-300:]}")
            return
        did(f"server {verb}ed ({git_head()})")
    for _ in range(10):
        if server_pong(conf):
            ok(f"server: running, answers on 127.0.0.1:{server_port(conf)}" + (f" ({git_head()})" if verb else ""))
            return
        time.sleep(0.5)
    fail("server: started but does not answer; see ~/lsk/logs/server.out")


def server_host_key(mode):
    """sshd's ed25519 host key (made when missing, after a y), and its public half in keys/servers/<name>.pub:
    the file to copy into each CLIENT's clone. Returns its fingerprint, or None."""
    f = host_key_file()
    if not f.exists() and mode != "check" and confirm(
            f"sshd has no ed25519 host key ({f}): make the missing host keys (sudo ssh-keygen -A)?", default_yes=True):
        subprocess.run(["sudo", "ssh-keygen", "-A"])
    try:
        kt, kb, _c, fp = parse_pub(f.read_text())
    except (OSError, ValueError) as e:
        fail(f"host key {f}: {e}")
        return None
    name, user = this_host(), os.environ.get("USER") or HOME.name
    repo_f = REPO / "keys" / "servers" / f"{name}.pub"
    try:
        had = parse_pub(repo_f.read_text())[1] if repo_f.exists() else None
    except (OSError, ValueError):
        had = ""
    if had == kb:
        ok(f"keys/servers/{name}.pub holds this SERVER's host key ({fp}): a copy goes into each CLIENT's keys/servers/")
    elif mode == "check":
        warn(f"keys/servers/{name}.pub {'holds another host key (reinstalled?)' if had is not None else 'is missing'}: "
             f"install writes it")
    else:
        repo_f.parent.mkdir(parents=True, exist_ok=True)
        repo_f.write_text(f"{kt} {kb} {user}@{name}\n")
        did(f"keys/servers/{name}.pub written ({fp}){': it replaces another host key (reinstalled?)' if had is not None else ''}."
            f" Copy it into each CLIENT's clone (keys/servers/), then run client/install.sh there")
    return fp


# ------------------------------------------------------------------ from lna: moving a machine set up before
# Lanstoke (lsk) was called lna. Nothing else in Lanstoke reads an old name: these steps move each one, after
# a y, and check reports what is left. A step that cannot finish ends the run, since the moved code would not
# find what kept its old name.
BUSY_RE = re.compile(r"(^|/)l(sk|na)-(boxd|netd|emud)( |$)")


def move_cache():
    """CLIENT: ~/.cache/lna into ~/.cache/lsk, entry by entry (lsk-client.sh may have made the new one already);
    what the new one has already stays. Returns True when the old folder is gone."""
    old, new = HOME / ".cache" / "lna", HOME / ".cache" / "lsk"
    if not old.is_dir():
        return True
    try:
        new.mkdir(mode=0o700, parents=True, exist_ok=True)
        for f in old.iterdir():
            if not (new / f.name).exists():
                f.rename(new / f.name)
        for f in old.iterdir():             # the same name in both: the new one is newer
            shutil.rmtree(f) if f.is_dir() and not f.is_symlink() else f.unlink()
        old.rmdir()
    except OSError:
        return False
    return True


def lna_busy(home):
    """What of Lanstoke's still runs in this home: {"jobs", "boxes" (peers), "avds", "other" (processes)}. Boxes
    and AVD relays are found by process (each names its socket or run folder in the home), jobs and AVDs by
    their records."""
    busy = {"jobs": [], "boxes": [], "avds": [], "other": []}
    homes = {str(home), os.path.realpath(home)}
    for pid in run(["pgrep", "-u", str(os.getuid()), "-f", "l[sn][ka]-(boxd|netd|emud)"]).stdout.split():
        try:
            cmd = Path(f"/proc/{pid}/cmdline").read_bytes().replace(b"\0", b" ").decode(errors="replace")
        except OSError:
            continue
        prog = next((w for w in cmd.split()[:3] if BUSY_RE.search(w)), None)
        at = next((m for h in homes for m in [re.search(re.escape(h) + r"/(box|emus)/([^/ ]+)", cmd)] if m), None)
        if not prog or not at:
            continue                        # not one of this home's
        name = at.group(2)[:-2] if at.group(1) == "emus" and at.group(2).endswith(".d") else at.group(2)
        kind = "boxes" if at.group(1) == "box" else "avds"
        if name not in busy[kind]:
            busy[kind].append(name)
    for kind, folder, key in (("jobs", "jobs", "id"), ("avds", "emus", "avd")):
        for f in sorted((home / folder).glob("*.json")):
            try:
                d = json.loads(f.read_text())
                if kind == "jobs" and d.get("status") != "running":
                    continue
                os.kill(int(d["pid"]), 0)
                if str(d.get(key, f.stem)) not in busy[kind]:
                    busy[kind].append(str(d.get(key, f.stem)))
            except (OSError, ValueError, KeyError, TypeError):
                pass
    return busy if any(busy.values()) else None


def busy_text(busy):
    return "; ".join(f"{k} {', '.join(v[:8])}" for k, v in busy.items() if v)


def stop_commands(home, busy):
    """The SERVER commands that stop the boxes and AVDs of a home (a CLIENT cannot reach this SERVER meanwhile)."""
    job = REPO / "server" / "lsk-job"
    return ([f"LSK_HOME={home} LSK_PEER={p} {job} box stop" for p in busy["boxes"]]
            + [f"LSK_HOME={home} {job} avd stop {a}" for a in busy["avds"]])


def migrate_conf(mode):
    """lna.local.conf -> lsk.local.conf, its LNA_ keys renamed LSK_; the old file kept in ~/.cache/lsk/backups."""
    global CONF
    new = REPO / "lsk.local.conf"
    if os.environ.get("LSK_CONF") or not OLD_CONF.is_file():
        return True
    if new.exists():
        warn(f"settings: both {new.name} and {OLD_CONF.name} are in {REPO}: only {new.name} is read; remove "
             f"{OLD_CONF.name} once it holds nothing you still need")
        return True
    if mode == "check":
        warn(f"settings: {OLD_CONF.name} still has its name from before the rename (Lanstoke reads only "
             f"{new.name}): {SIDE.lower()}/install.sh install moves it")
        return True
    if not confirm(f"settings: move {OLD_CONF.name} to {new.name}, its LNA_ keys renamed LSK_ (the old file is "
                   f"kept in ~/.cache/lsk/backups)?", default_yes=True):
        fail(f"settings: {OLD_CONF.name} not moved, and Lanstoke reads only {new.name}: nothing else done")
        return False
    lines = []
    for line in OLD_CONF.read_text().splitlines():
        if line.startswith("# This machine's lna setup"):
            line = CONF_HEADER[0]
        k, sep, v = line.partition("=")
        if sep and re.match(r"^\s*lna_[A-Za-z0-9_]*\s*$", k, re.I):
            line = "LSK_" + k.strip()[4:].upper() + "=" + v
        lines.append(line)
    bak = HOME / ".cache" / "lsk" / "backups" / f"lna.local.conf.{time.strftime('%Y%m%d-%H%M%S')}"
    bak.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    shutil.copy2(OLD_CONF, bak)
    os.chmod(bak, 0o600)
    tmp = new.with_name(new.name + ".tmp")
    tmp.write_text("\n".join(lines) + "\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, new)
    OLD_CONF.unlink()
    CONF = new
    did(f"settings: {OLD_CONF.name} moved to {new.name}, keys renamed; the old file is in {bak}")
    return True


def home_server_pid(home):
    """The pid <home>/server.pid names while that process is the server: lna-server.py (from before the rename) or
    lsk-server.py by its command line, else None. Only the installers know the old name (server_running does not)."""
    try:
        pid = int((home / "server.pid").read_text().strip())
        args = Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0") if pid > 0 else []
    except (OSError, ValueError):
        return None
    return pid if any(os.path.basename(a) in (b"lna-server.py", b"lsk-server.py") for a in args) else None


def migrate_home(mode, conf):
    """SERVER: ~/lna -> ~/lsk, after a y and only while nothing of Lanstoke's runs; an explicit LSK_HOME stays."""
    old, new = HOME / "lna", HOME / "lsk"
    if os.environ.get("LSK_HOME") or conf.get("LSK_HOME") or not old.is_dir():
        return True
    again = "then run server/install.sh install again"
    if new.exists():
        (warn if mode == "check" else fail)(
            f"home: both {old} and {new} exist, and Lanstoke uses only {new}: {old} holds what ran before the rename "
            f"(workspaces, records, the token). Keep the one you need as {new}, remove the other, {again}")
        return mode == "check"
    if mode == "check":
        warn(f"home: {old} still has its name from before the rename (Lanstoke uses only {new}): "
             f"server/install.sh install moves it")
        return True
    busy = lna_busy(old)
    if busy and busy["jobs"]:
        fail(f"home: {old} not moved while a job runs ({busy_text(busy)}): wait until it ends, {again}")
        return False
    if busy and not busy["other"]:
        if confirm(f"home: in {old} still run: {busy_text(busy)}. Stop them now (a box stops between builds; "
                   f"an AVD shuts down)?", default_yes=True):
            for p in busy["boxes"]:
                lsk_job(conf, p, "box", "stop", timeout=180)
            for a in busy["avds"]:
                lsk_job(conf, "local", "avd", "stop", a, timeout=180)
            busy = lna_busy(old)
    if busy:
        fail(f"home: {old} not moved, these still run: {busy_text(busy)}. Stop them on this SERVER: "
             f"{'; '.join(stop_commands(old, busy)) or 'see ps'}; {again}")
        return False
    if not confirm(f"home: move {old} to {new} (a rename on one disk: workspaces, logs, records and the token "
                   f"stay as they are; the server is stopped first and started again later)?", default_yes=True):
        fail(f"home: {old} not moved, and Lanstoke uses only {new}: nothing else done")
        return False
    if pid := home_server_pid(old):        # stopped as lsk-server.sh stop does: TERM (CONT for a stopped one)
        for sig in (signal.SIGTERM, signal.SIGCONT):
            try:
                os.kill(pid, sig)
            except OSError:
                pass
        for _ in range(50):
            if home_server_pid(old) != pid:
                break
            time.sleep(0.1)
        else:
            fail(f"home: the server (pid {pid}) did not stop within 5 s: {old} not moved; {again}")
            return False
        (old / "server.pid").unlink(missing_ok=True)
    busy = lna_busy(old)
    if busy:
        fail(f"home: {old} not moved, these started meanwhile: {busy_text(busy)}; {again}")
        return False
    old.rename(new)
    global TRANSCRIPT
    if TRANSCRIPT and Path(TRANSCRIPT).is_relative_to(old):    # this run's log moved with the home
        TRANSCRIPT = new / Path(TRANSCRIPT).relative_to(old)
    did(f"home: {old} moved to {new}")
    return True


def old_variables():
    """An LNA_ variable in this environment: Lanstoke reads only LSK_ ones (a shell profile may still set it)."""
    for k in sorted(k for k in os.environ if k.startswith("LNA_")):
        warn(f"{k} is set in this environment, and Lanstoke reads only LSK_{k[4:]}: rename it where it is set")


def migrate_marks(mode):
    """SERVER: the holders tool's mark (it says Lanstoke installed the tool) under its new name."""
    old = HOLD.with_name(".installed-by-lna")
    if not old.exists() or HOLD_MARK.exists():
        return
    if mode == "check":
        warn(f"holders tool: its mark {old.name} still has its name from before the rename")
        return
    old.rename(HOLD_MARK)
    did(f"holders tool: mark {old.name} renamed {HOLD_MARK.name}")


def migrate_client(mode, conf, server):
    """CLIENT: keep the key pair made before the rename and move the cache (the links: migrate_links, later)."""
    old_key, new_key = HOME / ".ssh" / f"lna_{server}", HOME / ".ssh" / f"lsk_{server}"
    if server and not (os.environ.get("LSK_SSH_KEY") or conf.get("LSK_SSH_KEY")) and old_key.exists() \
            and not new_key.exists():
        if mode == "check":
            warn(f"key: {old_key} is used (its name from before the rename); client/install.sh records it as "
                 f"LSK_SSH_KEY, so no new key and no new y at the SERVER")
        else:
            conf_set({"LSK_SSH_KEY": f"~/.ssh/{old_key.name}"})
            did(f"key: the pair made before the rename stays ({old_key}): saved as LSK_SSH_KEY, no new y needed")
    old_cache = HOME / ".cache" / "lna"
    if old_cache.is_dir():
        if mode == "check":
            warn(f"cache: {old_cache} still has its name from before the rename")
        elif move_cache():
            did(f"cache: {old_cache} moved into {HOME / '.cache' / 'lsk'}")
        else:
            warn(f"cache: {old_cache} could not be moved; it is not used any more and may be removed")


def old_links(conf):
    """[(old link, its new name)]: the CLIENT's links from before the rename into this clone (they point at
    nothing once the clone has the new names)."""
    clone = os.path.realpath(REPO)
    bins = Path(conf.get("LSK_BIN_DIR") or HOME / ".local" / "bin")
    skills = Path(conf.get("LSK_SKILLS_DIR") or HOME / ".claude" / "skills")
    return [(old, new) for old, new in ((bins / "lna-client.sh", bins / "lsk-client.sh"),
                                        (skills / "lna-android-remote", skills / "lsk-android-remote"))
            if old.is_symlink() and os.path.realpath(old).startswith(clone + os.sep)]


def migrate_links(mode, conf):
    """CLIENT, after the new links are made: the old ones go. What still calls lna-client.sh (another project's
    script or notes) must call lsk-client.sh."""
    clone = os.path.realpath(REPO)
    for old, new in old_links(conf):
        if mode == "check":
            warn(f"old link {old}: still there (client/install.sh install removes it once {new.name} is linked)")
        elif new.is_symlink() and os.path.realpath(new).startswith(clone + os.sep):
            old.unlink()
            did(f"old link {old} removed ({new.name} replaces it"
                + (f"; what calls {old.name} must call {new.name})" if old.name.endswith(".sh") else ")"))


def server_install(mode, args):
    conf = read_conf()
    if os.geteuid() == 0:
        fail("run this as the account that runs Lanstoke, not as root")
        return 1
    old_variables()
    if not migrate_conf(mode):              # from lna: before anything reads the settings
        return summary("")
    conf = read_conf()
    if not migrate_home(mode, conf):
        return summary("")
    migrate_marks(mode)
    info(f"{'checking' if mode == 'check' else 'setting up'} this machine as a Lanstoke SERVER ({socket.gethostname()}, "
         f"account {os.environ.get('USER', '?')}, clone {REPO})")
    server_tools(mode)
    java_home = server_java(mode, conf, args.reconfigure)
    server_jdks(mode, java_home)
    server_sshd(mode)
    sdk, avd_home = server_android(mode, conf, args.reconfigure)
    server_kvm(mode, sdk)
    server_cmdline_tools(sdk)
    subnet = allowed_subnets(conf)
    if not subnet:
        fail("no LAN address on this machine: connect it to the network CLIENTs use")
    if mode != "check":
        updates = {}
        if sdk:
            updates["ANDROID_HOME"] = sdk
        if avd_home:
            updates["ANDROID_AVD_HOME"] = avd_home
        if java_home:
            updates["LSK_JAVA_HOME"] = java_home
        conf_set(updates)
        conf = read_conf()
    server_hold(mode, conf)
    server_peers(mode, conf, subnet)
    server_password(mode, os.environ.get("USER") or HOME.name)
    server_network(mode)
    server_sizing(mode, read_conf())
    server_requests(mode, read_conf())
    server_errors(read_conf())
    server_process(mode, read_conf(), args)
    # M-19: named only; the installer never starts the live status page and installs no autostart for it
    info("Live status page: server/lsk-server.sh view (off until you run it)")
    fp = server_host_key(mode)
    ips = run(["hostname", "-I"]).stdout.split()
    if fp:
        info(f"CLIENTs: copy keys/servers/{this_host()}.pub into each CLIENT's clone (keys/servers/), then run "
             f"client/install.sh there. Without that file it asks: this SERVER is {this_host()} "
             f"({' '.join(i for i in ips if '.' in i)}), account {os.environ.get('USER', '?')}, host key {fp}")
    return summary("this SERVER is ready" if mode != "check" else "check done: nothing failed")


def server_add_peer(name, src):
    if not client_name_ok(name):
        fail("CLIENT name: letters, digits, . _ - (up to 32); not 'local', Lanstoke's name for this host's own user")
        return 1
    if src in (None, "-"):
        if sys.stdin.isatty():
            print(f"{SIDE} ?     paste the CLIENT's public key line (from its client/install.sh), then Enter:", flush=True)
        text = sys.stdin.readline()
    else:
        try:
            text = Path(src).read_text()
        except (OSError, UnicodeDecodeError) as e:
            fail(f"CLIENT {name}: cannot read {src}: {e.strerror if isinstance(e, OSError) else e}")
            return 1
    try:
        kt, kb, _c, fp = parse_pub(text)
    except ValueError as e:
        fail(f"CLIENT {name}: {e}")
        return 1
    conf = read_conf()
    subnet = allowed_subnets(conf)
    if not subnet:
        fail("no LAN address on this machine: connect it to the network CLIENTs use")
        return 1
    lines = ak_read()
    have = [e for e in gate_entries(lines) if e["name"] == name]
    if any(e["kb"] == kb for e in have):
        ok(f"CLIENT {name} is already onboarded ({fp})")
        return 0
    q = (f"CLIENT {name} has a NEW key: old {', '.join(fingerprint(e['kb']) for e in have)}, new {fp}. Replace?"
         if have else f"accept CLIENT {name} with key {fp}?")
    if not confirm(q):
        info(f"CLIENT {name}: not accepted")
        return 1
    drop = {e["index"] for e in have}
    bak = ak_write([x for i, x in enumerate(lines) if i not in drop] + [gate_line(name, kt, kb, subnet)])
    (lsk_home(conf) / "ws" / name / "_out").mkdir(parents=True, exist_ok=True)
    did(f"CLIENT {name} accepted ({fp}), from {subnet} only; {saved(bak)}")
    return 0


def lsk_job(conf, peer, *words, timeout=120, extra=None):
    env = dict(os.environ, LSK_PEER=peer, LSK_HOME=str(lsk_home(conf)), LSK_CONF=str(CONF), **(extra or {}))
    return run([REPO / "server" / "lsk-job", *words], env=env, timeout=timeout)


REQUEST_RE = re.compile(r"^(?P<item>avd create [A-Za-z0-9._=/ -]+?|jdk (?:[89]|[12][0-9]|30))  "
                        r"# (?P<note>.*asked by (?P<peer>[A-Za-z0-9._-]+) .*)$")


def setup_requests(conf):
    """[(line, item, note, peer)] from lsk-job's setup-requests.txt: what CLIENTs asked for that this host's
    user sets up. Lines lsk-job did not write are returned with item None."""
    f = lsk_home(conf) / "setup-requests.txt"
    if not f.is_file() or f.is_symlink():
        return []
    out = []
    for line in f.read_text(errors="replace").splitlines():
        m = REQUEST_RE.match(line)
        out.append((line, m["item"], m["note"], m["peer"]) if m else (line, None, "", ""))
    return out


def server_requests(mode, conf):
    items = setup_requests(conf)
    if not items:
        ok("setup requests from CLIENTs: none")
        return
    for line, item, note, _ in items:
        warn(f"a CLIENT asked for: {item}  ({note})" if item else f"setup-requests.txt: a line Lanstoke did not write: {line}")
    info("make them with: server/install.sh setup (it asks y for each); AVDs are ordered here only while "
         "LSK_AVD_CREATE=off is in lsk.local.conf: without it CLIENTs make them themselves within its limits")


def setup_jdk(v, note):
    """A JDK a CLIENT's build asked for, from the package manager after a y. True when it is there."""
    if v in jdk_majors(read_conf().get("LSK_JAVA_HOME", "")):
        did(f"JDK {v} is already here")
        return True
    pm = pkg_manager()
    if pm not in JDK_PKG:
        warn(f"JDK {v} ({note}): no package manager this installer knows; install it into {JVM_DIR} by hand")
        return False
    cmd = ["sudo"] + INSTALL[pm] + [JDK_PKG[pm].format(v)]
    if not confirm(f"JDK {v} ({note}). Install with: {' '.join(cmd)} ?"):
        return False
    subprocess.run(cmd)
    if v in jdk_majors(read_conf().get("LSK_JAVA_HOME", "")):
        did(f"installed JDK {v}; a CLIENT's box sees it after its next start (lsk-client.sh box stop)")
        return True
    warn(f"JDK {v} is still not in {JVM_DIR}: the package manager may not have it (newer JDKs often are not "
         f"packaged); the CLIENT's project can let Gradle download it (Foojay resolver plugin)")
    return False


def server_errors(conf, days=7):
    """What lsk-job, lsk-server and lsk-ssh-gate logged in logs/errors.log lately, by kind; crashes warn."""
    f = lsk_home(conf) / "logs" / "errors.log"
    since = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(time.time() - days * 86400))
    kinds = {}
    try:
        for line in f.read_text(errors="replace").splitlines():
            m = re.match(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) (\S+) ([A-Z]+)", line)
            if m and m.group(1) >= since:
                kinds[m.group(3)] = kinds.get(m.group(3), 0) + 1
    except OSError:
        pass
    text = ", ".join(f"{k} {n}" for k, n in sorted(kinds.items())) or "none"
    crashes = kinds.get("ERROR", 0) + kinds.get("JOB", 0)
    (warn if crashes else ok)(f"errors logged in the last {days} days ({f}): {text}"
                              + ("; crashes are in there with their tracebacks: server/lsk-server.sh errors" if crashes else ""))


def server_setup(args):
    """server/install.sh setup: make what CLIENTs asked for (setup-requests.txt), each after a typed y."""
    conf = read_conf()
    items = setup_requests(conf)
    if not items:
        info("setup requests from CLIENTs: none")
        return 0
    made = set()
    for line, item, note, peer in items:
        if not item:
            warn(f"skipped, not Lanstoke's: {line}")
            continue
        if item.startswith("jdk "):
            if setup_jdk(int(item.split()[1]), note):
                made.add(line)
            continue
        if not confirm(f"{item}  ({note}). Make it now? A missing system image is downloaded (1-2 GB)"):
            continue
        r = lsk_job(conf, "local", *item.split(), timeout=7200, extra={"LSK_ASKED_BY": peer})
        out = (r.stdout + r.stderr).strip()
        if r.returncode == 0:
            did(out.splitlines()[-1] if out else f"done: {item}")
            made.add(line)
        else:
            warn(f"not made: {out[-400:]}")
    # CLIENTs may have asked for more meanwhile: read the file again under lsk-job's own lock and take out
    # only what was made here
    home = lsk_home(conf)
    f = home / "setup-requests.txt"
    (home / "locks").mkdir(parents=True, exist_ok=True)
    with open(home / "locks" / "requests.lock", "a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        now = f.read_text(errors="replace").splitlines() if f.is_file() else []
        left = [l for l in now if l not in made]
        tmp = f.with_name(f.name + ".tmp")
        tmp.write_text("".join(f"{l}\n" for l in left))
        os.replace(tmp, f)
    return summary("setup done" if not left else f"setup done; {len(left)} request(s) left")


def server_remove_peer(name):
    lines = ak_read()
    have = [e for e in gate_entries(lines) if e["name"] == name]
    if not have:
        info(f"CLIENT {name} is not onboarded")
        return 0
    if not confirm(f"revoke CLIENT {name} ({', '.join(fingerprint(e['kb']) for e in have)})?"):
        return 1
    drop = {e["index"] for e in have}
    bak = ak_write([x for i, x in enumerate(lines) if i not in drop])
    lsk_job(read_conf(), name, "box", "stop")
    did(f"CLIENT {name} revoked; {saved(bak)}; its workspace stays in {lsk_home(read_conf()) / 'ws' / name}")
    if (REPO / "keys" / "peers" / f"{name}.pub").exists():
        info(f"keys/peers/{name}.pub is still in this clone: delete it or the next install asks again")
    return 0


def _writable_retry(func, path, exc_info):
    """rmtree's onerror: a folder Lanstoke made read-only (an AVD's ~/lsk/emus/<avd>.d, left by a crash) is made
    writable and the removal tried once more; any other failure stands."""
    if func not in (os.unlink, os.rmdir) or not isinstance(exc_info[1], PermissionError):
        raise exc_info[1]
    os.chmod(os.path.dirname(path), 0o700)
    func(path)


def slow_delete(paths, label):
    """Delete files and folders, first saying how much: on a slow disk this takes minutes."""
    if not paths:
        return
    r = run(["du", "-sch", *paths], timeout=120)
    total = (r.stdout.strip().splitlines() or ["?"])[-1].split()[0] if r.returncode == 0 else "size unknown"
    say("...", f"deleting {label} ({total}), this can take minutes")
    for p in paths:
        try:
            if p.is_dir() and not p.is_symlink():
                shutil.rmtree(p, onerror=_writable_retry)
            else:
                p.unlink(missing_ok=True)
        except OSError as e:
            warn(f"could not delete all of {p}: {e}")


def server_clean(args):
    conf = read_conf()
    home = lsk_home(conf)
    plan = []
    if server_running(conf):
        plan.append(("stop the Lanstoke server", lambda: run([REPO / "server" / "lsk-server.sh", "stop"])))
    emus = sorted(f.stem for f in (home / "emus").glob("*.json"))
    if emus:
        plan.append((f"stop the emulators Lanstoke started: {' '.join(emus)}",
                     lambda: [lsk_job(conf, "local", "avd", "stop", a) for a in emus]))
    peers = sorted(d.name for d in (home / "ws").iterdir()) if (home / "ws").is_dir() else []
    if peers:
        plan.append((f"stop the CLIENT sandboxes: {' '.join(peers)}",
                     lambda: [lsk_job(conf, p, "box", "stop") for p in peers]))
    lines = ak_read()
    gates = gate_entries(lines)
    if gates:
        drop = {e["index"] for e in gates}
        plan.append((f"remove {len(gates)} CLIENT key line(s) ({', '.join(e['name'] for e in gates)}) from {AK}; "
                     f"other lines stay; a backup is made first",
                     lambda: f"backup {ak_write([x for i, x in enumerate(lines) if i not in drop])}"))
    if home.exists():
        if args.keep_workspaces:
            plan.append((f"delete {home} except its workspaces (ws/)",
                         lambda: slow_delete([p for p in home.iterdir() if p.name != "ws"], f"{home} except ws/")))
        else:
            plan.append((f"delete {home} (workspaces, results, logs, token)", lambda: slow_delete([home], str(home))))
    tmp_root = Path(conf.get("LSK_BOX_TMP_ROOT", "/tmp"))
    boxes = sorted(tmp_root.glob("lsk-box-*")) + sorted(tmp_root.glob("lna-box-*"))     # from lna: old boxes' too
    if boxes:
        plan.append((f"delete the sandboxes' /tmp folders: {' '.join(str(b) for b in boxes)}",
                     lambda: slow_delete(boxes, "the sandboxes' /tmp folders")))
    if CONF.exists():
        plan.append((f"delete {CONF}", lambda: CONF.unlink()))
    old_mark = HOLD.with_name(".installed-by-lna")     # from lna: the mark under its old name
    if args.remove_hold and HOLD.exists():
        if HOLD_MARK.exists() or old_mark.exists():
            plan.append((f"delete the holders tool {HOLD}",
                         lambda: [HOLD.unlink(), HOLD_MARK.unlink(missing_ok=True), old_mark.unlink(missing_ok=True)]))
        else:
            info(f"{HOLD} was not installed by Lanstoke (no {HOLD_MARK.name}): kept")
    if args.remove_ssh_hardening and DROPIN.exists() and DROPIN.read_text() == DROPIN_TEXT:
        plan.append((f"delete {DROPIN} (password login comes BACK) and reload sshd",
                     lambda: [subprocess.run(["sudo", "rm", "-f", str(DROPIN)]),
                              subprocess.run(["sudo", "systemctl", "reload", sshd_unit()])]))
    if not plan:
        ok("nothing of Lanstoke is set up here")
        return 0
    for i, (what, _f) in enumerate(plan, 1):
        say("plan", f"{i}. {what}")
    kept = ["installed packages", f"this clone ({REPO})"]
    if not args.remove_hold and HOLD.exists():
        kept.append(f"the holders tool (--remove-hold)")
    if not args.remove_ssh_hardening and DROPIN.exists():
        kept.append(f"password login off (--remove-ssh-hardening)")
    info("kept: " + ", ".join(kept))
    if not args.apply:
        info("nothing changed. To do the above: server/install.sh clean --apply" +
             "".join(f" {o}" for o in ("--keep-workspaces", "--remove-hold", "--remove-ssh-hardening")
                     if getattr(args, o[2:].replace("-", "_"))))
        return 0
    if not confirm("remove all of the above?", strong=True):
        info("nothing changed")
        return 1
    for what, f in plan:
        res = f()
        did(what + (f"; {res}" if isinstance(res, str) else ""))
    info(f"to delete the clone too: rm -rf {REPO}")
    return 0


# ================================================================== CLIENT
def client_tools(mode):
    tools = ["python3", "git", "ssh", "ssh-keygen", "ssh-keyscan", "rsync", "nc"]
    tools.append("ip" if shutil.which("ip") or not shutil.which("ifconfig") else "ifconfig")
    ensure_tools(tools, mode, "lsk-client.sh needs them")


def server_descriptors():
    """keys/servers/<name>.pub: '<type> <data> <account>@<name>', the SERVER's host key."""
    out = {}
    for f in sorted((REPO / "keys" / "servers").glob("*.pub")):
        try:
            kt, kb, comment, fp = parse_pub(f.read_text())
            out[f.stem] = dict(kt=kt, kb=kb, fp=fp, user=comment.partition("@")[0] if "@" in comment else "")
        except (ValueError, OSError) as e:
            warn(f"keys/servers/{f.name}: {e}; not used")
    return out


def known_hosts():
    return HOME / ".ssh" / "known_hosts"


def pinned(alias):
    r = run(["ssh-keygen", "-F", alias, "-f", known_hosts()])
    for line in (r.stdout or "").splitlines():
        f = line.split()
        if len(f) >= 3 and not line.startswith("#") and f[1] == "ssh-ed25519":
            return f[2]
    return None


def host_key_at(addr):
    r = run(["ssh-keyscan", "-4", "-T", "3", "-t", "ed25519", addr], timeout=15)
    for line in (r.stdout or "").splitlines():
        f = line.split()
        if len(f) >= 3 and f[1] == "ssh-ed25519":
            return f[2]
    return None


def local_prefixes():
    r = run(["ip", "-4", "-o", "addr", "show", "scope", "global"])
    out = set()
    for line in (r.stdout or "").splitlines():
        f = line.split()
        if len(f) > 3 and not BRIDGE.match(f[1]):
            out.add(".".join(f[3].split("/")[0].split(".")[:3]))
    return sorted(out)


def ssh_hosts_on_lan():
    def probe(a):
        try:
            with socket.create_connection((a, 22), timeout=0.8):
                return a
        except OSError:
            return None
    addrs = [f"{p}.{i}" for p in local_prefixes() for i in range(1, 255)]
    with ThreadPoolExecutor(64) as ex:
        return [a for a in ex.map(probe, addrs) if a]


OTHER_KEY = {}      # find_server: a host at the SERVER's name or last address that showed another host key


def find_server(alias, mdns, want_blob):
    """(address, host key) of the SERVER: LSK_ADDR, the cached address, mDNS, then a LAN scan.
    A host found by name or address with another key is never taken; it is noted in OTHER_KEY."""
    def cached():
        try:
            return (HOME / ".cache" / "lsk" / f"{alias}.addr").read_text().strip()
        except OSError:
            return ""

    def by_mdns():
        try:
            return str(socket.getaddrinfo(mdns, 22, socket.AF_INET)[0][4][0])
        except (OSError, IndexError):
            return ""
    for get in (lambda: os.environ.get("LSK_ADDR", ""), cached, by_mdns):
        a = get()
        k = host_key_at(a) if a else None
        if k and (want_blob is None or k == want_blob):
            return a, k
        if k and not OTHER_KEY:
            OTHER_KEY.update(addr=a, key=k)
    if want_blob:
        info("looking for the SERVER on the LAN (about 15 s) ...")
        for a in ssh_hosts_on_lan():
            if host_key_at(a) == want_blob:
                return a, want_blob
    return None, None


def keys_stay_local():
    """True when this clone's .gitignore keeps keys/ out of git, as the public repository does. A CLIENT
    key then reaches the SERVER by add-peer (the line pasted there), never by a push."""
    return run(["git", "-C", REPO, "check-ignore", "-q", "--", "keys/peers/x.pub"]).returncode == 0


def add_peer_hint(peer):
    pub = REPO / "keys" / "peers" / f"{peer}.pub"
    line = pub.read_text().strip() if pub.exists() else f"(the line in keys/peers/{peer}.pub)"
    return (f"copy keys/peers/{peer}.pub into the SERVER's clone (keys/peers/), then on the SERVER run "
            f"server/install.sh; or there run  server/install.sh add-peer {peer}  and paste this line: {line}")


def git_commit_file(path, message, mode, args):
    """Commit one file of this clone (only that path); the user pushes. Not when the clone ignores it."""
    rel = path.relative_to(REPO)
    if args.no_git or keys_stay_local():
        return False
    run(["git", "-C", REPO, "add", "--", rel])
    if run(["git", "-C", REPO, "diff", "--cached", "--quiet", "--", rel]).returncode == 0:
        return False
    r = run(["git", "-C", REPO, "commit", "-q", "-m", message, "--", rel])
    if r.returncode == 0:
        did(f"committed {rel} in this clone: push it (git push) so the SERVER gets it")
        return True
    warn(f"could not commit {rel}: {(r.stderr or r.stdout).strip()[:200]}")
    return False


def client_server_choice(mode, conf):
    servers = server_descriptors()
    name = os.environ.get("LSK_SERVER_NAME") or conf.get("LSK_SERVER_NAME")
    if not name and len(servers) == 1:
        name = next(iter(servers))
    if not name and mode != "check":
        a = ask("SERVER name (its hostname; server/install.sh prints it):" +
                (f" one of {', '.join(servers)}" if servers else ""))
        name = (a or "").strip()
    if not name or not NAME_RE.match(name):
        fail("no SERVER chosen: run client/install.sh at a terminal, or set LSK_SERVER_NAME")
        return None, None, {}
    desc = servers.get(name, {})
    user = os.environ.get("LSK_USER") or conf.get("LSK_USER") or desc.get("user")
    if not user and mode != "check":
        user = (ask(f"SERVER {name}: the account Lanstoke runs under there (server/install.sh prints it):") or "").strip()
    if not user:
        fail(f"SERVER {name}: no account name")
    return name, user, desc


def client_install(mode, args):
    old_variables()
    if not migrate_conf(mode):              # from lna: before anything reads the settings
        return summary("")
    conf = read_conf()
    info(f"{'checking' if mode == 'check' else 'setting up'} this machine as a Lanstoke CLIENT ({socket.gethostname()}, clone {REPO})")
    client_tools(mode)
    server, user, desc = client_server_choice(mode, conf)
    if not server:
        return summary("")
    migrate_client(mode, conf, server)      # from lna
    conf = read_conf()
    peer = os.environ.get("LSK_PEER_NAME") or conf.get("LSK_PEER_NAME")
    if not peer and mode != "check":
        default = re.sub(r"[^A-Za-z0-9._-]", "-", socket.gethostname().split(".")[0])[:32]
        peer = (ask(f"this CLIENT's name on the SERVER, or Enter for {default}:", default) or default).strip()
    if not peer or not client_name_ok(peer):
        fail("this CLIENT has no usable name (letters, digits, . _ -; not 'local')")
        return summary("")
    alias = os.environ.get("LSK_ALIAS") or conf.get("LSK_ALIAS") or f"{server}-lsk"
    mdns = os.environ.get("LSK_MDNS") or conf.get("LSK_MDNS") or f"{server}.local"
    key = Path(os.path.expanduser(os.environ.get("LSK_SSH_KEY") or conf.get("LSK_SSH_KEY") or f"~/.ssh/lsk_{server}"))
    if mode != "check":
        conf_set({"LSK_SERVER_NAME": server, "LSK_USER": user or "", "LSK_PEER_NAME": peer})

    # 1. this CLIENT's key pair; the private half never leaves ~/.ssh
    if key.exists():
        ok(f"key: {key}")
    elif mode == "check":
        fail(f"key: {key} does not exist yet")
    else:
        key.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        r = run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", peer, "-f", key])
        if r.returncode != 0:
            fail(f"key: ssh-keygen failed: {r.stderr.strip()}")
            return summary("")
        did(f"key: made {key} (private, stays here) and {key}.pub")
    if key.exists() and key.stat().st_mode & 0o077:
        if mode == "check":
            warn(f"key: {key} can be read by others (install sets it to 600)")
        else:
            os.chmod(key, 0o600)
            did(f"key: {key} set to 600")
    pub_f = Path(str(key) + ".pub")
    mine = None
    try:
        kt, kb, _c, fp = parse_pub(pub_f.read_text())
        mine = (kt, kb, fp)
    except (OSError, ValueError) as e:
        if key.exists():
            fail(f"key: {pub_f}: {e}")
    # 2. the public half goes to the SERVER through the repo (keys/peers/<name>.pub); the SERVER asks to accept it
    if mine:
        repo_pub = REPO / "keys" / "peers" / f"{peer}.pub"
        try:
            in_repo = parse_pub(repo_pub.read_text())[1] if repo_pub.exists() else None
        except ValueError:
            in_repo = None
        if in_repo == mine[1]:
            ok(f"keys/peers/{peer}.pub holds this CLIENT's key ({mine[2]})")
        elif mode == "check":
            warn(f"keys/peers/{peer}.pub {'holds another key' if in_repo else 'is missing'}: install writes it")
        elif in_repo and not confirm(f"keys/peers/{peer}.pub holds ANOTHER key ({fingerprint(in_repo)}): "
                                     f"replace it with this CLIENT's ({mine[2]})?"):
            fail(f"keys/peers/{peer}.pub holds another CLIENT's key: choose another name (LSK_PEER_NAME)")
        else:
            repo_pub.parent.mkdir(parents=True, exist_ok=True)
            repo_pub.write_text(f"{mine[0]} {mine[1]} {peer}\n")
            did(f"keys/peers/{peer}.pub written ({mine[2]})")
            if not git_commit_file(repo_pub, f"keys: CLIENT {peer} public key", mode, args) and not args.no_git:
                info(add_peer_hint(peer) + "   (keys/ stays in this clone, never in git)")
        if args.no_git:
            info(f"without git: on the SERVER run  server/install.sh add-peer {peer}  and paste this line: "
                 f"{mine[0]} {mine[1]} {peer}")
    # 3. the SERVER's host key: from the repo, else confirmed by you; pinned under an alias, never an IP
    want = desc.get("kb")
    pin = pinned(alias)
    found = None
    if pin and want and pin != want:
        # keys/servers/<server>.pub was replaced (by the user, from a reinstalled SERVER): the pin follows it
        # only when a host on this network shows that key and the user says y
        if mode == "check":
            fail(f"host key: the pin for {alias} ({fingerprint(pin)}) differs from keys/servers/{server}.pub "
                 f"({fingerprint(want)}): install asks before replacing the pin")
            return summary("")
        found = find_server(alias, mdns, want)
        if not found[0]:
            fail(f"host key: keys/servers/{server}.pub holds {fingerprint(want)}, {alias} is pinned to "
                 f"{fingerprint(pin)}, and no host on this network shows the key in the file: nothing changed")
            return summary("")
        if not confirm(f"SERVER {server} at {found[0]} shows the host key in keys/servers/{server}.pub "
                       f"({fingerprint(want)}), but {alias} is pinned to another one ({fingerprint(pin)}). Did you "
                       f"copy that file from the SERVER after reinstalling it? Replace the pin?"):
            fail(f"host key: the pin for {alias} was not replaced: nothing changed")
            return summary("")
        r = run(["ssh-keygen", "-R", alias, "-f", known_hosts()])
        if r.returncode != 0 or pinned(alias):
            fail(f"host key: could not remove the old pin for {alias}: {r.stderr.strip()}")
            return summary("")
        did(f"old pin for {alias} removed ({fingerprint(pin)}; the previous file is {known_hosts()}.old)")
        pin = None
    addr, got = found or find_server(alias, mdns, want or pin)
    if not addr and not want and not pin and mode != "check":
        a = ask(f"SERVER {server} not found by name ({mdns}): its IP address (server/install.sh prints it):")
        if a and re.match(r"^\d{1,3}(\.\d{1,3}){3}$", a.strip()):
            addr, got = a.strip(), host_key_at(a.strip())
    if not addr or not got:
        fail(f"SERVER {server} not found on this network with {'its known host key' if want or pin else 'ssh'} "
             f"(is it on, and on this network?)")
        if (want or pin) and OTHER_KEY:
            # never pinned from here: only the user can tell a reinstalled SERVER from another machine
            info(f"{OTHER_KEY['addr']} (its name or last address) shows another host key: "
                 f"{fingerprint(OTHER_KEY['key'])}. Only if you reinstalled the SERVER: copy keys/servers/{server}.pub "
                 f"from the SERVER's clone (its server/install.sh writes it) into this clone's keys/servers/, then "
                 f"run client/install.sh again; it checks that the SERVER shows that key and asks before replacing "
                 f"the pin. Otherwise stop: it is another machine")
        return summary("")
    ok(f"SERVER {server} is at {addr}")
    if not want and not pin:
        if mode == "check":
            fail(f"host key of {server} not known yet ({fingerprint(got)}): install asks you to confirm it")
            return summary("")
        if not confirm(f"SERVER {server} at {addr} shows host key {fingerprint(got)}. Is that the fingerprint "
                       f"server/install.sh printed on the SERVER?"):
            fail("host key not confirmed: nothing pinned")
            return summary("")
        want = got
    srv_f = REPO / "keys" / "servers" / f"{server}.pub"
    if not srv_f.exists() and mode != "check":
        srv_f.parent.mkdir(parents=True, exist_ok=True)
        srv_f.write_text(f"ssh-ed25519 {want or pin} {user}@{server}\n")
        did(f"keys/servers/{server}.pub written ({fingerprint(want or pin)})")
        git_commit_file(srv_f, f"keys: SERVER {server} host key", mode, args)
    if pin:
        ok(f"host key of {server} is pinned as {alias} ({fingerprint(pin)})")
    elif mode == "check":
        fail(f"host key of {server} is not pinned yet")
    else:
        kh = known_hosts()
        kh.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with open(kh, "a") as f:
            f.write(f"{alias} ssh-ed25519 {want}\n")
        os.chmod(kh, 0o600)
        did(f"host key of {server} pinned as {alias} in {kh} ({fingerprint(want)})")
    if mode != "check":
        cache = HOME / ".cache" / "lsk" / f"{alias}.addr"
        cache.parent.mkdir(parents=True, exist_ok=True)
        cache.write_text(addr + "\n")
    # 4. lsk-client.sh on PATH and the Claude skill, both as links into this clone (git pull updates them)
    client_links(mode, conf, args)
    migrate_links(mode, conf)               # from lna: after the new links exist
    # 5. first contact
    client_contact(mode, server, peer)
    return summary(f"this CLIENT is ready: lsk-client.sh reaches SERVER {server}" if mode != "check"
                   else "check done: nothing failed")


def link(target, at, mode, what):
    """at -> target. A wrong link is replaced; a real file or folder is moved aside after asking."""
    at = Path(at)
    if at.is_symlink() and os.path.realpath(at) == os.path.realpath(target):
        ok(f"{what}: {at} -> {target}")
        return True
    if mode == "check":
        (warn if at.exists() or at.is_symlink() else fail)(f"{what}: {at} is not a link to {target}")
        return False
    if at.is_symlink():
        at.unlink()
    elif at.exists():
        same = run(["diff", "-rq", at, target]).returncode == 0
        if not same and not confirm(f"{at} exists and is not Lanstoke's link: move it aside to {at}.bak.<time>?"):
            fail(f"{what}: {at} left as it is; nothing linked")
            return False
        bak = f"{at}.bak.{int(time.time())}"
        at.rename(bak)
        info(f"{what}: the old {at} is kept as {bak}")
    at.parent.mkdir(parents=True, exist_ok=True)
    at.symlink_to(target)
    did(f"{what}: {at} -> {target}")
    return True


def client_links(mode, conf, args):
    bin_dir = Path(conf.get("LSK_BIN_DIR") or HOME / ".local" / "bin")
    link(REPO / "client" / "lsk-client.sh", bin_dir / "lsk-client.sh", mode, "lsk-client.sh")
    if str(bin_dir) not in os.environ.get("PATH", "").split(":"):
        warn(f"{bin_dir} is not on PATH: add  export PATH=\"{bin_dir}:$PATH\"  to ~/.bashrc (or ~/.zshrc)")
    skills = conf.get("LSK_SKILLS_DIR")
    if (not skills or args.reconfigure) and mode != "check":
        default = str(HOME / ".claude" / "skills")
        a = ask(f"where should the Claude skill go? Enter for {default} (all your projects), or paste a "
                f"project's .claude/skills folder:", default)
        skills = os.path.abspath(os.path.expanduser((a or default).strip().strip("'\"")))
        conf_set({"LSK_SKILLS_DIR": skills})
    skills = skills or str(HOME / ".claude" / "skills")
    link(REPO / "client" / "skills" / "lsk-android-remote", Path(skills) / "lsk-android-remote", mode, "Claude skill")
    client_hook(Path(skills) / "lsk-android-remote" / "SKILL.md")
    client_claude_hooks(mode, conf, args)


def client_hook(skill_md):
    """The skill's hook, as Claude Code reads it from the frontmatter: once a session, before the first Bash
    command, lsk-client.sh update --hook. Reported only: lsk-client.sh hook runs it and shows what it tells."""
    try:
        text = skill_md.read_text()
    except OSError:
        return                                   # the link line above says why
    fm = text.split("\n---", 1)[0] if text.startswith("---") else ""
    need = {"hooks:": re.search(r"^hooks:\s*$", fm, re.M), "PreToolUse": re.search(r"^\s+PreToolUse:\s*$", fm, re.M),
            "matcher: Bash": re.search(r"matcher:\s*Bash\s*$", fm, re.M), "lsk-client.sh update --hook":
            "lsk-client.sh update --hook" in fm, "once: true": re.search(r"^\s+once:\s*true\s*$", fm, re.M)}
    missing = [k for k, v in need.items() if not v]
    if missing:
        warn(f"Claude skill hook: {skill_md} lacks {', '.join(missing)}: sessions are not brought up to date by it "
             f"(lsk-client.sh update does it by hand)")
    else:
        ok("Claude skill hook: before a session's first Bash command, once: lsk-client.sh update --hook "
           "(lsk-client.sh hook runs it and shows what it tells the session)")
    if not (shutil.which("timeout") or shutil.which("gtimeout")):
        warn("no timeout (or gtimeout) command: the hook's update runs without its 60 s limit "
             "(macOS: brew install coreutils)")


# M-14 (b, c): two hooks in Claude Code's user settings, each added only after a typed y. Claude Code runs a
# SessionStart hook's command as a session starts and gives Claude what it prints as JSON (additionalContext); a Stop
# hook's systemMessage is shown to the person, and the session stops all the same. A "no" is kept in lsk.local.conf
# (LSK_BRIEF_HOOK=no, LSK_STOP_HOOK=no): install asks again only with --reconfigure
CLAUDE_HOOKS = (
    ("SessionStart", "LSK_BRIEF_HOOK", "lsk-client.sh brief 2>/dev/null; exit 0",
     "a SessionStart hook: as each Claude Code session starts, one line tells it what of this CLIENT runs, waits or "
     "is reserved on the SERVER (lsk-client.sh brief: at most 5 s, nothing when nothing runs)"),
    ("Stop", "LSK_STOP_HOOK", "lsk-client.sh brief --stop 2>/dev/null; exit 0",
     "a Stop hook: when a session stops and leaves an AVD up or a job running there, you see one line, once for "
     "each change (lsk-client.sh brief --stop; the session stops all the same)"),
)


def claude_settings():
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or HOME / ".claude") / "settings.json"


def read_settings(path):
    """(settings, text, why): Claude Code's settings as a dict ({} with no file), its text; or None and why it is
    left alone: not JSON, not an object, or hooks (or one of the two events) not of the shape Claude Code reads."""
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return {}, "", ""
    except (OSError, UnicodeDecodeError) as e:
        return None, "", f"cannot be read ({e})"
    try:
        d = json.loads(text) if text.strip() else {}
    except ValueError as e:
        return None, text, f"is not valid JSON ({e})"
    if not isinstance(d, dict):
        return None, text, "is not a JSON object"
    if not isinstance(d.get("hooks", {}), dict):
        return None, text, '"hooks" is not an object'
    for event, _key, _cmd, _what in CLAUDE_HOOKS:
        if not isinstance(d.get("hooks", {}).get(event, []), list):
            return None, text, f'"hooks"."{event}" is not a list'
    return d, text, ""


def is_brief_hook(one, event):
    c = one.get("command") if isinstance(one, dict) else None
    return isinstance(c, str) and "lsk-client.sh brief" in c and ("--stop" in c) == (event == "Stop")


def has_brief_hook(d, event):
    return any(is_brief_hook(one, event) for group in d.get("hooks", {}).get(event, []) if isinstance(group, dict)
               for one in (group.get("hooks") if isinstance(group.get("hooks"), list) else []))


def write_settings(path, d, text):
    """d into the settings file, in place of the file a link names: its mode kept, its indentation followed, its
    other text (keys, their order, any language) as it was; written whole beside it, then moved over it."""
    real = Path(os.path.realpath(path))
    real.parent.mkdir(parents=True, exist_ok=True)
    m = re.search(r"\n([ \t]+)\S", text)
    indent = m.group(1) if m else 2
    mode = real.stat().st_mode & 0o7777 if real.exists() else 0o600
    tmp = real.with_name(real.name + ".lsk-tmp")
    data = (json.dumps(d, indent=indent, ensure_ascii=False) + "\n").encode("utf-8")
    try:
        # made with its final mode (never the umask's, not for a moment), and only by this run (O_EXCL)
        fd = os.open(tmp, os.O_CREAT | os.O_EXCL | os.O_WRONLY, mode)
    except FileExistsError:
        tmp.unlink()                             # one a killed run left
        fd = os.open(tmp, os.O_CREAT | os.O_EXCL | os.O_WRONLY, mode)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.chmod(tmp, mode)                      # the umask takes bits off at creation
        os.replace(tmp, real)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def edit_settings(path, change, what):
    """Claude Code's settings read afresh right before they are written (Claude Code may have changed them since
    they were first read, while the person answered), change(d) applied to that copy, then written. A file no longer
    of a shape read here, or one that cannot be written, is left as it is: a warning saying why, then <what>; False."""
    d, text, why = read_settings(path)
    if d is None:
        warn(f"Claude Code settings: {path} {why} (changed since it was read): left as it is; {what}")
        return False
    if not change(d):
        return True
    try:
        write_settings(path, d, text)
    except OSError as e:
        warn(f"Claude Code settings: {path} could not be written ({e}): {what}")
        return False
    return True


def client_claude_hooks(mode, conf, args):
    path = claude_settings()
    d, text, why = read_settings(path)
    if d is None:
        warn(f"Claude Code settings: {path} {why}: left as it is; its SessionStart and Stop hooks were not looked at "
             f"(lsk-client.sh brief, brief --stop). Fix the file, then client/install.sh again")
        return
    for event, key, cmd, what in CLAUDE_HOOKS:
        if has_brief_hook(d, event):
            ok(f"Claude Code {event} hook: in {path} ({cmd.split(' 2>')[0]}; lsk-client.sh hook shows what it says)")
            continue
        declined = (conf.get(key) or "").lower() in ("no", "off", "0")
        if mode == "check" or (declined and not args.reconfigure):
            info(f"Claude Code {event} hook: not in {path} "
                 + ("(declined: client/install.sh --reconfigure offers it again)" if declined
                    else "(client/install.sh offers it)"))
            continue
        a = ask(f"add {what} to {path}? [y/N]")
        if a is None:
            say("skip", f"no terminal to ask on: the Claude Code {event} hook is not added")
            continue
        if a.lower() not in ("y", "yes"):
            info(f"Claude Code {event} hook: not added")
            conf_set({key: "no"})
            continue
        race = os.environ.get("LSK_SETUP_SETTINGS_RACE")    # tests only: a command run between the answer and the write
        if race:
            subprocess.run(["sh", "-c", race], check=False)

        def add(fresh, event=event, cmd=cmd):
            if has_brief_hook(fresh, event):
                return False
            fresh.setdefault("hooks", {}).setdefault(event, []).append(
                {"hooks": [{"type": "command", "command": cmd, "timeout": 10}]})
            return True
        if not edit_settings(path, add, f"the {event} hook not added"):
            break                                   # the next hook would meet the same file
        did(f"Claude Code {event} hook added to {path}: {cmd}")
        if conf.get(key):
            conf_set({key: "yes"})


def claude_hooks_removal():
    """For clean: (what, how) to take this CLIENT's two hooks out of Claude Code's settings, or None."""
    path = claude_settings()
    d, _text, _why = read_settings(path)
    if not d or not any(has_brief_hook(d, event) for event, _k, _c, _w in CLAUDE_HOOKS):
        return None

    def take_out(d):
        if not any(has_brief_hook(d, event) for event, _k, _c, _w in CLAUDE_HOOKS):
            return False
        hooks = d["hooks"]
        for event, _key, _cmd, _what in CLAUDE_HOOKS:
            groups = []
            for group in hooks.get(event, []):
                if isinstance(group, dict) and isinstance(group.get("hooks"), list):
                    left = [one for one in group["hooks"] if not is_brief_hook(one, event)]
                    if not left and len(left) < len(group["hooks"]):
                        continue                    # a group that held only this hook goes with it
                    group = dict(group, hooks=left)
                groups.append(group)
            if groups:
                hooks[event] = groups
            elif event in hooks:
                del hooks[event]
        if not hooks:
            del d["hooks"]
        return True

    def remove():
        edit_settings(path, take_out, "the hooks lsk-client.sh brief and brief --stop not removed")
    return f"remove the hooks lsk-client.sh brief and brief --stop from {path}", remove


def client_contact(mode, server, peer):
    cli = REPO / "client" / "lsk-client.sh"
    env = dict(os.environ, LSK_CONF=str(CONF), LSK_NO_CACHE="1" if mode == "check" else "")
    r = run([cli, "ping"], env=env, timeout=180)
    out = (r.stdout + r.stderr).strip()
    if "PONG" in out:
        ok(f"SERVER {server} answers: {out.splitlines()[-1]}")
    elif "Permission denied" in out:
        if keys_stay_local():
            fail(f"SERVER {server} does not accept this CLIENT's key yet: {add_peer_hint(peer)}   "
                 f"(it asks you to accept CLIENT {peer})")
        else:
            fail(f"SERVER {server} does not accept this CLIENT's key yet. Push this clone (git push), then on "
                 f"the SERVER run: server/install.sh update   (it asks you to accept CLIENT {peer})")
        return
    elif "HUNG " in out:                              # its process runs but does not answer (heartbeat)
        fail(f"SERVER {server}: Lanstoke runs there but does not answer. On the SERVER run: server/lsk-server.sh restart")
        return
    elif "DOWN lsk-server is running" in out:         # its process lives, the request got no answer (why: errors.log)
        fail(f"SERVER {server}: Lanstoke runs there but did not answer ({out.split('did not answer: ', 1)[-1][:160]}). "
             "On the SERVER: ~/lsk/logs/errors.log says why; if it stays so, server/lsk-server.sh restart")
        return
    elif "DOWN " in out or "not running" in out:     # DOWN: the gate's line since L-12; older SERVERs: REFUSE
        fail(f"SERVER {server}: Lanstoke is not running there. On the SERVER run: server/install.sh")
        return
    else:
        fail(f"SERVER {server}: {out[-300:] or 'no answer'}")
        return
    srv = run([cli, "help"], env=env, timeout=60).stdout
    m = re.search(r"^lsk-server commit (\S+)", srv, re.M)
    # the protocols (ROADMAP Step 2d): its fit line names the side to update when they do not fit
    ver = run([cli, "version"], env=env, timeout=60)
    fit = next((line for line in ver.stdout.splitlines() if line.startswith("fit: ")), "")
    if fit:
        (ok if ver.returncode == 0 else fail)(f"protocols {fit}")
    st = run([cli, "status"], env=env, timeout=60).stdout
    upd = next((line for line in st.splitlines() if line.startswith("update from CLIENTs:")), "")
    remote = upd.startswith("update from CLIENTs: on")
    if upd:
        ok(f"SERVER {upd}")
    mine = git_head()
    ahead = run(["git", "-C", REPO, "rev-list", "--count", "@{u}..HEAD"]).stdout.strip()
    if ahead and ahead != "0":
        warn(f"this clone has {ahead} commit(s) not pushed yet: git push")
    if m and m.group(1).replace("-dirty", "") == mine.replace("-dirty", ""):
        ok(f"SERVER runs the same commit as this clone ({mine})")
    elif m:
        warn(f"SERVER runs {m.group(1)}, this clone is at {mine}: push, then "
             + ("here: lsk-client.sh update" if remote else "on the SERVER run: server/install.sh update"))
    lu = next((line for line in st.splitlines() if line.startswith("local use")), "")
    if lu:
        (ok if "checked with" in lu else warn)(f"SERVER {lu}")


def client_rotate(args):
    conf = read_conf()
    server = conf.get("LSK_SERVER_NAME")
    if not server:
        fail("no SERVER set up here yet: run client/install.sh first")
        return 1
    key = Path(conf.get("LSK_SSH_KEY") or HOME / ".ssh" / f"lsk_{server}")
    if not confirm(f"make a NEW key instead of {key}? Jobs stop working until the SERVER accepts it "
                   f"(server/install.sh {'add-peer' if keys_stay_local() else 'update'} there)"):
        return 1
    stamp = int(time.time())
    for p in (key, Path(str(key) + ".pub")):
        if p.exists():
            p.rename(f"{p}.old.{stamp}")
    did(f"old key kept as {key}.old.{stamp}")
    return client_install("install", args)


def client_clean(args):
    conf = read_conf()
    server = conf.get("LSK_SERVER_NAME", "")
    alias = conf.get("LSK_ALIAS") or (f"{server}-lsk" if server else "")
    plan = []
    for at, target in ((Path(conf.get("LSK_BIN_DIR") or HOME / ".local" / "bin") / "lsk-client.sh",
                        REPO / "client" / "lsk-client.sh"),
                       (Path(conf.get("LSK_SKILLS_DIR") or HOME / ".claude" / "skills") / "lsk-android-remote",
                        REPO / "client" / "skills" / "lsk-android-remote")):
        if at.is_symlink() and os.path.realpath(at) == os.path.realpath(target):
            plan.append((f"remove the link {at}", lambda at=at: at.unlink()))
    for at, _new in old_links(conf):        # from lna
        plan.append((f"remove the link {at}", lambda at=at: at.unlink()))
    for a in dict.fromkeys([alias] + ([f"{server}-lna"] if server else [])):     # from lna: the old alias too
        if a and pinned(a):
            plan.append((f"remove the pinned host key {a} from {known_hosts()} (ssh-keygen -R)",
                         lambda a=a: run(["ssh-keygen", "-R", a, "-f", known_hosts()])))
    hooks = claude_hooks_removal()          # M-14 (b, c): only the two hooks install added; the rest of the file stays
    if hooks:
        plan.append(hooks)
    for cache in (HOME / ".cache" / "lsk", HOME / ".cache" / "lna"):
        if cache.exists():
            plan.append((f"delete {cache}", lambda cache=cache: shutil.rmtree(cache)))
    key = Path(conf.get("LSK_SSH_KEY") or (HOME / ".ssh" / f"lsk_{server}" if server else HOME / ".ssh" / "-"))
    if not conf.get("LSK_SSH_KEY") and server and not key.exists():
        key = HOME / ".ssh" / f"lna_{server}"   # from lna: a pair made before the rename
    if args.remove_key and key.exists():
        plan.append((f"delete the key pair {key} and {key}.pub",
                     lambda: [key.unlink(), Path(str(key) + ".pub").unlink(missing_ok=True)]))
    for c in dict.fromkeys([CONF, REPO / "lsk.local.conf", OLD_CONF]):
        if c.exists():
            plan.append((f"delete {c}", lambda c=c: c.unlink()))
    if not plan:
        ok("nothing of Lanstoke is set up here")
        return 0
    for i, (what, _f) in enumerate(plan, 1):
        say("plan", f"{i}. {what}")
    peer = conf.get("LSK_PEER_NAME", "<name>")
    info(f"kept: installed packages, this clone, keys/peers/{peer}.pub in the repo"
         + ("" if args.remove_key else ", the key pair (--remove-key)"))
    info(f"on the SERVER, revoke this CLIENT with: server/install.sh remove-peer {peer}")
    if not args.apply:
        info("nothing changed. To do the above: client/install.sh clean --apply" + (" --remove-key" if args.remove_key else ""))
        return 0
    if not confirm("remove all of the above?", strong=True):
        info("nothing changed")
        return 1
    for what, f in plan:
        f()
        did(what)
    return 0


# ================================================================== main
def start_transcript(a, argv):
    """Keep what this run printed and was answered, for finding problems later (not for check)."""
    global TRANSCRIPT
    if a.command == "check":            # check changes nothing, not even this log
        return
    d = lsk_home(read_conf()) / "logs" if a.side == "server" else HOME / ".cache" / "lsk"
    if a.side == "client":
        move_cache()                        # from lna: before this log is made in the new cache
    try:
        d.mkdir(parents=True, exist_ok=True)
        f = d / "install.log"
        if f.exists() and f.stat().st_size > 2 * 2**20:
            os.replace(f, f.with_name("install.log.1"))
    except OSError:
        return
    TRANSCRIPT = f
    log_line(f"==== {time.strftime('%Y-%m-%d %H:%M:%S')} {a.side}/install.sh {' '.join(argv[1:])} "
             f"(host {socket.gethostname()}, account {os.environ.get('USER', '?')}, commit {repo_commit()})")


def repo_commit():
    r = run(["git", "-C", str(REPO), "rev-parse", "--short", "HEAD"])
    return r.stdout.strip() or "?"


def main(argv):
    global SIDE
    p = argparse.ArgumentParser(prog="install.sh", description=(__doc__ or "").split("\n\n")[0])
    p.add_argument("side", choices=["server", "client"])
    p.add_argument("command", nargs="?", default="install",
                   choices=["install", "update", "check", "clean", "add-peer", "remove-peer", "rotate-key", "setup"])
    p.add_argument("name", nargs="?")
    p.add_argument("source", nargs="?")
    p.add_argument("--reconfigure", action="store_true", help="ask again for folders and names")
    p.add_argument("--restart", action="store_true", help="SERVER: restart the server even if it runs")
    p.add_argument("--no-start", action="store_true", help="SERVER: set up, but don't start the server")
    p.add_argument("--no-git", action="store_true", help="CLIENT: don't commit keys; print the SERVER command")
    p.add_argument("--apply", action="store_true", help="clean: really remove (asks for 'yes')")
    p.add_argument("--keep-workspaces", action="store_true", help="SERVER clean: keep ~/lsk/ws")
    p.add_argument("--remove-hold", action="store_true", help="SERVER clean: also delete the holders tool")
    p.add_argument("--remove-ssh-hardening", action="store_true", help="SERVER clean: password login back on")
    p.add_argument("--remove-key", action="store_true", help="CLIENT clean: also delete the key pair")
    p.add_argument("--code-changed", action="store_true", help=argparse.SUPPRESS)
    a = p.parse_args(argv)
    SIDE = a.side.upper()
    start_transcript(a, argv)
    if a.side == "server":
        if a.command == "update":
            return git_update([f"--{k.replace('_', '-')}" for k in ("reconfigure", "restart", "no_start") if getattr(a, k)])
        if a.command in ("install", "check"):
            return server_install(a.command, a)
        if a.command == "add-peer":
            return server_add_peer(a.name, a.source)
        if a.command == "remove-peer":
            return server_remove_peer(a.name or "")
        if a.command == "clean":
            return server_clean(a)
        if a.command == "setup":
            return server_setup(a)
    else:
        if a.command == "update":
            return git_update([f"--{k.replace('_', '-')}" for k in ("reconfigure", "no_git") if getattr(a, k)])
        if a.command in ("install", "check"):
            return client_install(a.command, a)
        if a.command == "rotate-key":
            return client_rotate(a)
        if a.command == "clean":
            return client_clean(a)
    fail(f"'{a.command}' is not a {SIDE} command")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
