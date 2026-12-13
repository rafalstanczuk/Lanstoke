# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""SDK packages: their state (installed, unfinished), sdk install, a build's missing packages."""
import re
import shutil
import subprocess
import time

from . import settings, avds, jobio, locks

SDK_LIST_MAX = 6000       # characters of package lines in one sdk list answer


def sdk_list(flt=""):
    """sdk list [filter]: the SDK tool's packages under its own headings (installed, available), whole lines
    only. An installed package that is not complete here (sdk_pkg_state) is marked. System images are left
    out: avd images lists them. Installed lines come first when the answer is cut."""
    r = jobio.run([settings.ANDROID_CLI, "--no-metrics", f"--sdk={settings.SDK}", "sdk", "list", "--all"], timeout=300)
    heads, rows, cur = [], {}, None
    for line in r.stdout.splitlines():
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
        return "\n".join(l for l in r.stdout.splitlines() if flt in l and "system-images" not in l)[-SDK_LIST_MAX:]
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
    return "\n".join(out)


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


def sdk_half_aside(rel):
    """Move a half-installed package that holds nothing but the installer's .installer folder out of the SDK
    (to LNA_HOME/sdk-half/), so that an install can start over. Anything else in it stays for the owner."""
    d = settings.SDK / rel
    if sdk_pkg_state(rel) != "half":
        return False
    if {p.name for p in d.iterdir()} - {".installer"}:
        jobio.say(f"{rel}: an unfinished install with more than .installer in it; left for {settings.HOST}'s user")
        return False
    dest = settings.LNA / "sdk-half" / f"{rel.replace('/', '_')}.{int(time.time())}"
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.move(str(d), str(dest))
    jobio.say(f"{rel}: an unfinished install (only .installer) moved to {dest}")
    return True


def sdk_install(rel, timeout_s=1800):
    """Install one SDK package with the SDK's android tool, under the sdk lock. True when it is installed."""
    with locks.Lock("sdk", wait_s=600):
        if sdk_pkg_state(rel) == "ok":
            jobio.say(f"{rel}: already installed")
            return True
        if sdk_pkg_state(rel) == "installing":
            jobio.say(f"{rel}: being installed on {settings.HOST} right now (its folder changed in the last {HALF_QUIET_S // 60} "
                f"minutes); not installed over it. Try again later")
            return False
        sdk_half_aside(rel)
        r = jobio.run([settings.ANDROID_CLI, "--no-metrics", f"--sdk={settings.SDK}", "sdk", "install", rel], timeout=timeout_s)
    jobio.say((r.stdout + r.stderr)[-1500:])
    # the android tool exits 0 for a package it cannot find: the package's own files decide
    state = sdk_pkg_state(rel)
    if r.returncode == 0 and state != "ok":
        jobio.say(f"not installed: the SDK has {'only an unfinished' if state != 'missing' else 'no'} {rel} after the install")
    return r.returncode == 0 and state == "ok"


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
    return (f"sdk: unfinished installs, not usable: {' '.join(half)} (lna-client.sh sdk install <it> installs it "
            f"again; or {settings.HOST}'s user, in Android Studio's SDK Manager)") if half else ""


def sdk_auto_install():
    """After a failed build: install the SDK platforms and build-tools it asked for (LNA_SDK_AUTO_INSTALL=on).
    True when each was installed and the build may run again."""
    pkgs = [p for p in sdk_missing(jobio.job_log()) if sdk_pkg_state(p) != "ok"]
    if not pkgs or settings.CONF["LNA_SDK_AUTO_INSTALL"] != "on" or avds.cmdline_tools_missing() \
            or not all(AUTO_PKG.match(p) for p in pkgs):
        return False
    for p in pkgs:
        jobio.say(f"the build needs {p}, which {settings.HOST}'s SDK lacks{' (an unfinished install)' if sdk_pkg_state(p) != 'missing' else ''}: "
            f"installing it (LNA_SDK_AUTO_INSTALL=on) ...")
        try:
            ok = sdk_install(p)
        except (jobio.Refuse, subprocess.TimeoutExpired, OSError) as e:       # the sdk lock busy, a stuck download
            jobio.say(f"{p}: not installed now: {e}")
            ok = False
        if not ok:
            jobio.say(f"{p} could not be installed here")
            return False
        jobio.say(f"{p}: installed")
    return True
