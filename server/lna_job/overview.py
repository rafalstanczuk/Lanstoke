# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""status: capacity, SDK, JDKs, AVDs, emulators, the box, locks."""
import os
import shutil
import time
from pathlib import Path

from . import settings, avds, box, emu, host, jdk, jobio, locks, sdk


def emus_running():
    return [d for d in (emu.emu_state(f.stem) for f in settings.EMUS.glob("*.json")) if d]


def can_start_now(avail):
    """How many Gradle jobs and how many emulators would start now, without QUEUED, each with the reason
    that limits it ('' when only the free slots do). Counted as the jobs count it: a build beside a running
    one needs LNA_GRADLE_MIN_MB available, and every build is counted as taking that much; an emulator needs
    LNA_EMU_MIN_MB; a Gradle job waits while this host's own Gradle runs. Both figures are counted from the
    same available memory, and another CLIENT may take a slot first."""
    held, free = len(locks.building_peers()), max(0, len(locks.gradle_slots()) - len(locks.building_peers()))
    need = max(1, int(settings.CONF["LNA_GRADLE_MIN_MB"]))
    g, left = 0, avail
    while g < free and (held + g == 0 or left >= need):    # the first build of an idle host needs no margin
        g, left = g + 1, left - need
    gwhy = "slots full" if not free else "memory" if g < free else ""
    if g:
        try:
            if locks.local_user("gradle"):
                g, gwhy = 0, "local use"
        except jobio.Refuse:
            g, gwhy = 0, "local use not checked"
    efree = max(0, int(settings.CONF["LNA_MAX_EMUS"]) - len(emus_running()))
    e = min(efree, avail // max(1, int(settings.CONF["LNA_EMU_MIN_MB"])))
    ewhy = "slots full" if not efree else "memory" if e < efree else ""
    return g, gwhy, e, ewhy


def capacity():
    """One line for a CLIENT to read before it sends work: what runs, what a new job can get, and how many
    jobs of each kind would start now (can start now: ...)."""
    la, cpus, avail = os.getloadavg()[0], os.cpu_count() or 1, host.mem_avail_mb()
    g, gwhy, e, ewhy = can_start_now(avail)
    return (f"capacity: cpus {cpus}  load {la:.1f}  memory available {avail} MB  "
            f"gradle jobs {len(locks.building_peers())}/{len(locks.gradle_slots())} running (a build beside another needs "
            f"{settings.CONF['LNA_GRADLE_MIN_MB']} MB)  "
            f"emulators {len(emus_running())}/{settings.CONF['LNA_MAX_EMUS']} running (a new one needs {settings.CONF['LNA_EMU_MIN_MB']} MB)  "
            f"can start now: gradle {g}{f' ({gwhy})' if gwhy else ''}, emulators {e}{f' ({ewhy})' if ewhy else ''}")


def server_line():
    """When lna-server started (its pid file, checked against /proc): a CLIENT sees that an update restarted it."""
    try:
        pid = int((settings.LNA / "server.pid").read_text().split()[0])
        ticks = int(Path(f"/proc/{pid}/stat").read_text().rpartition(")")[2].split()[19])
        btime = next(int(l.split()[1]) for l in Path("/proc/stat").read_text().splitlines() if l.startswith("btime "))
        since = btime + ticks / os.sysconf("SC_CLK_TCK")
        return f"lna-server: running since {time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(since))} (pid {pid})"
    except (OSError, ValueError, IndexError, StopIteration):
        return "lna-server: no running server found in its pid file (a request on this host itself?)"


def status():
    la = os.getloadavg()
    mem = {l.split(":")[0]: int(l.split()[1]) for l in open("/proc/meminfo") if ":" in l}
    du = shutil.disk_usage(settings.LNA)
    mb = lambda k: mem.get(k, 0) // 1024
    cache = mb("Cached") + mb("Buffers") + mb("SReclaimable")
    used = mb("MemTotal") - mb("MemFree") - cache           # what htop shows as "used"
    jobio.say(f"host: {settings.HOST}  cpus: {os.cpu_count()}  load: {la[0]:.1f} {la[1]:.1f}  disk free: {du.free // 2**30} GB")
    zfs = host.zfs_cache_mb()
    jobio.say(f"mem MB: total {mb('MemTotal')}  used {used} (htop's used)  cache {cache} (of it tmpfs/shm {mb('Shmem')})  "
        f"available {mb('MemAvailable')}" + (f" + {zfs} ZFS cache that can be freed" if zfs else "")
        + f"  swap used {mb('SwapTotal') - mb('SwapFree')}")
    jobio.say(capacity())
    jobio.say(f"box /tmp: {settings.BOX_TMP} on {host.fs_type(settings.BOX_TMP.parent)}" + ("  (tmpfs = in RAM: set LNA_BOX_TMP_ROOT to a disk dir "
        "that is not eCryptfs, e.g. /var/tmp)" if host.fs_type(settings.BOX_TMP.parent) == "tmpfs" else ""))
    jobio.say(f"lna-job: {settings.HERE / 'lna-job'}  md5 {settings.code_md5()}")
    jobio.say(jdk.java_line())
    jobio.say(f"jdks the box sees (Gradle toolchains and daemon JVM criteria pick from these): {jdk.jdks_text()}")
    jobio.say("sdk: " + "  ".join(f"{d}: {' '.join(sorted(p.name for p in (settings.SDK / d).glob('*') if sdk.sdk_pkg_state(f'{d}/{p.name}') == 'ok')) or '-'}"
                            for d in ("platforms", "build-tools", "ndk", "cmake")))
    if sdk.sdk_half_line():
        jobio.say(sdk.sdk_half_line())
    jobio.say(f"sdk auto install: {settings.CONF['LNA_SDK_AUTO_INSTALL']} (a build that lacks an SDK platform or build-tools "
        f"package {'installs it here and builds again' if settings.CONF['LNA_SDK_AUTO_INSTALL'] == 'on' else 'only names it'})")
    jobio.say(avds.cmdline_tools_line())
    jobio.say(server_line())
    jobio.say(f"update from CLIENTs: {settings.CONF['LNA_REMOTE_UPDATE']} ("
        + ("lna-client.sh update takes what is pushed" if settings.CONF["LNA_REMOTE_UPDATE"] == "on" else
           f"only {settings.HOST}'s user updates lna here: server/install.sh update; LNA_REMOTE_UPDATE=on lets CLIENTs ask")
        + ")")
    jobio.say(f"sandbox: {'on (bubblewrap box per peer)' if settings.CONF['LNA_SANDBOX'] == '1' else 'OFF'}  "
        f"your box: " + (("running (warm, " + ("a network of its own" if box.box_net_mode() == "own" else
                           "this host's network") + ")") if box.box_alive() else "stopped"))
    probe = box.net_isolation_probe()
    if box.net_own():
        jobio.say("network: own (LNA_NETWORK): each box and AVD started from now on has a network of its own: public "
                  "IPv4 addresses only, through lna's filter, never this host, its adb server or its LAN; each AVD has "
                  f"an adb server of its own; possible here: {probe}"
                  + ("" if probe.startswith("box yes, AVD yes") else
                     "; NOT all possible: boxes or AVDs will not start (LNA_NETWORK=shared accepts this host's network)"))
    else:
        jobio.say("network: shared with this host ("
                  + ("LNA_NETWORK=shared" if settings.CONF["LNA_NETWORK"] == "shared" else "the sandbox is off")
                  + "): a build or an app reaches this host's adb server, every device on it, and its LAN; "
                  f"a network of their own possible here: {probe}")
    jobio.say(f"avds: {' '.join(emu.avd_names()) or '(none)'}   max emulators: {settings.CONF['LNA_MAX_EMUS']}   "
        f"a CLIENT may wipe (avd wipe): {' '.join(avds.wipe_list()) or 'none'}   "
        f"uninstall from (avd uninstall): {' '.join(avds.change_list('uninstall')) or 'none'}")
    jobio.say(avds.avd_create_line())
    jobio.say(avds.errors_line())
    jobio.say(f"emulator: {emu.emulator_version()}; AVDs start headless and cold, -read-only -no-snapshot-save -no-snapshot-load, "
        f"-gpu {emu.GPU_MODES[0]} (avd start <avd> gpu={'|'.join(emu.GPU_MODES)})")
    tool = locks.hold_tool()
    jobio.say("local use (this host's own emulators, Gradle, Claude holders): " + (
        f"checked with {tool}" if tool else "NOT checked (LNA_HOLD=off)" if settings.CONF["LNA_HOLD"] == "off"
        else f"NOT checked: no holders tool at {settings.CONF['LNA_HOLD']}"))
    for f in sorted(settings.EMUS.glob("*.json")):
        d = emu.emu_state(f.stem)
        if d:
            jobio.say(f"emulator: {d['avd']} {d['serial']} peer={d['peer']} gpu={d.get('gpu', emu.GPU_MODES[0])} "
                f"idle={int((time.time() - d['last_used']) / 60)}m network="
                + ("own" if d.get("adb") else "this-host" + (" (started before LNA_NETWORK=own took effect)"
                                                             if box.net_own() else "")))
    for o in sorted(settings.LOCKS.glob("*.owner")):
        # host-wide locks, and this peer's own project and box locks ('@' is in no peer or project name):
        # another peer's project names stay its own
        name = o.stem
        if (name.startswith("gradle") or name in ("emus", "sdk") or name.startswith((f"proj@{settings.PEER}@", f"box@{settings.PEER}"))) \
                and locks.lock_held(name):
            jobio.say(f"lock {name}: held by {o.read_text().strip()}")
    jobio.say(f"your projects: {' '.join(p.name for p in sorted(settings.WS.iterdir()) if (p / 'gradlew').exists()) or '(none)'}")
