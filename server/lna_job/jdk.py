# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""The JDKs the box sees and the one Gradle's launcher runs on."""
import os
import re
from pathlib import Path

from . import settings, jobio


# ----------------------------------------------------------------- JDKs
# The box mounts /usr and /opt read-only at the same paths: a JDK under them is one Gradle can use there.
JDK_ROOTS = [Path(p) for p in ("/usr/lib/jvm", "/usr/lib64/jvm", "/usr/java", "/opt")]
BOX_RO = ("/usr/", "/opt/")              # what box_start mounts read-only (with /etc and /sys)


def jdk_major(d):
    """The major version in <jdk>/release (JAVA_VERSION="17.0.13" -> 17, "1.8.0_x" -> 8), or None."""
    try:
        m = re.search(r'^JAVA_VERSION="(\d+)(?:\.(\d+))?', (d / "release").read_text(errors="replace"), re.M)
    except OSError:
        return None
    if not m:
        return None
    major = int(m.group(1))
    return int(m.group(2) or 0) if major == 1 else major


def mount_refusal(d):
    """Why folder d must not be mounted into a CLIENT's box (it would show more than a JDK), or ''."""
    d, home = Path(os.path.realpath(d)), Path(os.path.realpath(settings.HOME))
    if home.is_relative_to(d):
        return f"{d} holds {home}"
    for secret in (home / ".ssh", Path(os.path.realpath(settings.LNA)), home / ".gnupg"):
        if d.is_relative_to(secret) or secret.is_relative_to(d):
            return f"{d} is or holds {secret}"
    return ""


def java_home():
    """The JDK Gradle's launcher runs on in the box, its real path: LNA_JAVA_HOME from lna.local.conf, else
    the one /usr/bin/java belongs to. Refused with words when it is not usable or not safe to mount."""
    p = settings.CONF["LNA_JAVA_HOME"].strip()
    d = Path(os.path.realpath(os.path.expanduser(p))) if p else Path(os.path.realpath("/usr/bin/java")).parent.parent
    where = f"LNA_JAVA_HOME={p} in lna.local.conf" if p else "/usr/bin/java"
    if not os.access(d / "bin" / "java", os.X_OK):
        raise jobio.Refuse(f"no JDK for Gradle on {settings.HOST}: {where} gives {d}, which has no bin/java. {settings.HOST}'s user runs "
                     f"server/install.sh, which finds one (JAVA_HOME, /usr/lib/jvm) or installs it")
    why = mount_refusal(d)
    if why and not str(d).startswith(BOX_RO):
        raise jobio.Refuse(f"{where} is not used for Gradle: {why}, which a CLIENT's box must not see. {settings.HOST}'s user "
                     f"points it at the JDK's own folder (server/install.sh)")
    return str(d)


def java_line():
    try:
        jh = java_home()
    except jobio.Refuse as e:
        return f"java: {e}"
    r = jobio.run([f"{jh}/bin/java", "-version"])
    v = ((r.stderr or r.stdout or "?").splitlines() or ["?"])[0]
    return (f"java: {v}  (Gradle's launcher in the box: {jh}"
            f"{'' if jh.startswith(BOX_RO) else ', mounted read-only'})")


def jdks():
    """[(major, path)] of every JDK (bin/javac and a release file) the box can see, each listed once: those
    under /usr and /opt, and the one Gradle runs on (mounted when it is elsewhere)."""
    found = {}
    try:
        jh = Path(java_home())
        if (jh / "bin" / "javac").is_file() and jdk_major(jh):
            found[jh] = jdk_major(jh)
    except jobio.Refuse:
        pass
    for root in JDK_ROOTS:
        try:
            cands = [d for d in root.iterdir() if d.is_dir()]
            if root == JDK_ROOTS[-1]:                     # /opt/<jdk> or /opt/<vendor>/<jdk>
                cands += [s for d in cands if not (d / "bin").is_dir() for s in d.iterdir() if s.is_dir()]
        except OSError:
            continue
        for d in cands:
            real = Path(os.path.realpath(d))
            if real in found or not str(real).startswith(BOX_RO) or not (real / "bin" / "javac").is_file():
                continue
            major = jdk_major(real)
            if major:
                found[real] = major
    return sorted((v, str(k)) for k, v in found.items())


def jdks_text():
    return ", ".join(f"{v} {p}" for v, p in jdks()) or "none found"
