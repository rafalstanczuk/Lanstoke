# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""AVDs changed for good (wipe, uninstall) and made or deleted by CLIENTs (avd create/delete/images)."""
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

from . import settings, devices, emu, jobio, locks, sdk


# The jobs that change an AVD for good, and the setting that lists the AVDs each may change
CHANGES = {"wipe": "LSK_WIPE_AVDS", "uninstall": "LSK_UNINSTALL_AVDS"}


def change_list(change):
    """The AVDs a CLIENT may change for good with avd <change>: those the owner lists, and those a CLIENT
    made with avd create."""
    listed = [n for n in re.split(r"[\s,]+", settings.CONF[CHANGES[change]]) if n]
    return listed + [n for n in created_avds() if n not in listed]


def wipe_list():
    return change_list("wipe")


def wipe_allowed(avd):
    return avd in wipe_list()


def change_log(avd, what):
    """One line in logs/avd-changes.log, written before the change is made."""
    with open(settings.LOGS / "avd-changes.log", "a") as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {settings.PEER} {settings.WHO} {avd} {what} image={emu.avd_image(avd)}\n")


def remove_snapshots(avd):
    """Remove the AVD's quickboot snapshots: after a change for good they would bring the old state back."""
    snaps = emu.avd_dir(avd) / "snapshots"
    if snaps.is_symlink():
        raise jobio.Refuse(f"avd {avd}: its snapshots folder is a symlink; not removed")
    if snaps.is_dir():
        shutil.rmtree(snaps)


# M-6: a cancel waits while a change for good and its stop run (jobio.term_held), at most this long: the uninstall,
# its sync (60 s), its stop (STOP_WAIT_S) and the snapshots' removal; a stop alone
UNINSTALL_HOLD_S = 360
STOP_HOLD_S = 150
STOP_WAIT_S = {"uninstall": 120, "wipe": 20}       # a writable boot's time to write its disks and quit; the reaper's too


def stop_changed(avd):
    """Stop the emulator a change for good started, whatever ended it (a refusal, cancel, a lost connection).
    A writable boot gets two minutes to write its disks and quit before it is killed; a cancel meanwhile waits
    for that stop (M-6), and so does a second one."""
    with jobio.term_held(STOP_HOLD_S):
        d = emu.emu_state(avd)
        if d and d.get("change") and d["peer"] == settings.PEER:
            return emu.emu_stop(avd, wait_s=STOP_WAIT_S.get(d["change"], 20),
                                why=f"at the end of avd {d['change']}", by="_system")
        return None


def avd_wipe(avd):
    """avd wipe: reset the AVD's data (emu_start's wipe mode), boot it once to check it, then stop it,
    whatever ends the boot (a refusal, cancel, a dropped connection)."""
    emu.check_avd(avd)                     # before stop_changed below reads its state
    t0 = time.time()
    try:
        serial = emu.emu_start(avd, quiet=True, change="wipe")
    finally:
        stop_changed(avd)
    jobio.say(f"wiped avd {avd}: its data, cache and encryption key images are reset and its snapshots removed; it booted "
        f"as {serial} and accepted {settings.HOST}'s adb key; stopped ({time.time() - t0:.0f}s). Every Lanstoke boot of it now "
        f"starts from the wiped data, as a first boot")


def avd_uninstall(avd, pkg):
    """avd uninstall: remove an app from the AVD's stored data. The AVD boots writable once (emu_start's
    uninstall mode), adb uninstalls the package, the guest syncs its disks, the emulator stops; then its
    quickboot snapshots are removed (one would bring the app back). device <avd> uninstall is the one for a
    running session, gone at avd stop."""
    if not devices.PKG.match(pkg):
        raise jobio.Refuse("usage: avd uninstall <avd> <package>")
    emu.check_avd(avd)
    t0, stopped = time.time(), None
    try:
        serial = emu.emu_start(avd, quiet=True, change="uninstall")
        if not devices.pkg_path(serial, pkg):
            raise jobio.Refuse(f"{pkg} is not installed on avd {avd}; its apps are unchanged (the boot itself "
                         f"wrote its usual files)")
        # M-6: from the uninstall on, a cancel waits for its end: the sync, the stop, the snapshots' removal (a
        # cancel between them left the app gone and the snapshots that bring it back); its RESULT then says so
        with jobio.term_held(UNINSTALL_HOLD_S):
            change_log(avd, f"uninstall {pkg}")
            rc, out = devices.adb(serial, "uninstall", pkg)
            if rc != 0 or "Success" not in out:
                raise jobio.Refuse(f"adb uninstall {pkg} on avd {avd} failed: {out[-300:]}")
            jobio.CHANGED[:] = ["uninstalled", "snapshots kept"]
            devices.adb(serial, "shell", "sync", timeout=60)
            stopped = stop_changed(avd)
            if stopped == "killed":
                raise jobio.Refuse(f"avd {avd}: {pkg} was uninstalled, but the emulator did not quit within 2 minutes "
                             f"and was killed: its data image may be damaged. {settings.HOST}'s user checks it (a cold "
                             f"boot in Android Studio); its snapshots were kept")
            with locks.Lock("emus", wait_s=60):
                if not emu.emu_state(avd):
                    remove_snapshots(avd)
                    jobio.CHANGED[:] = ["uninstalled", "snapshots removed"]
    finally:
        if stopped is None:
            stop_changed(avd)
    jobio.say(f"uninstalled {pkg} from avd {avd} for good: it booted writable once as {serial}, adb uninstall said "
        f"Success, its quickboot snapshots were removed; stopped ({time.time() - t0:.0f}s). Every later boot "
        f"starts without {pkg}")


# ----------------------------------------------------------------- AVD settings, disk, avd create/delete
CREATED = settings.LSK / "created"                     # <avd>.json for each AVD a CLIENT made with avd create
REQUESTS = settings.LSK / "setup-requests.txt"         # what CLIENTs asked for that the owner sets up by hand
AVDMANAGER = str(settings.SDK / "cmdline-tools" / "latest" / "bin" / "avdmanager")
IMAGE = re.compile(r"^system-images/android-[0-9]+(\.[0-9]+)?(-ext[0-9]+)?/[a-z][a-z0-9_-]*/"
                   r"(x86_64|x86|arm64-v8a|armeabi-v7a)$")
HOST_ABIS = {"x86_64": ("x86_64", "x86"), "aarch64": ("arm64-v8a",), "arm64": ("arm64-v8a",)}
# avd create's settings: word -> (config.ini key, lowest, highest, how config.ini writes it); sizes in MB
AVD_SETTINGS = {"ram": ("hw.ramSize", 1024, 16384, "{}"), "heap": ("vm.heapSize", 64, 2048, "{}"),
                "data": ("disk.dataPartition.size", 2048, 65536, "{}M"), "cores": ("hw.cpu.ncore", 1, 16, "{}"),
                "sdcard": ("sdcard.size", 0, 8192, "{}M")}
AVD_FLAGS = {"keyboard": "hw.keyboard"}       # word=yes|no
IMAGE_GB = 8                                  # room a missing system image takes: download and unpacked


def cmdline_tools_missing():
    """The SDK Command-line Tools' android and avdmanager (sdk list/install, avd images/create): the names of
    those not there. Older versions of the tools have avdmanager but no android."""
    return [Path(p).name for p in (settings.ANDROID_CLI, AVDMANAGER) if not os.access(p, os.X_OK)]


def cmdline_tools_line():
    missing = cmdline_tools_missing()
    if missing:
        return (f"sdk command-line tools: no {' or '.join(missing)} in {settings.SDK}/cmdline-tools/latest/bin: sdk list/install "
                f"and avd images/create cannot run ({settings.HOST}'s user: server/install.sh check says how to install them)")
    try:
        v = re.search(r"^Pkg\.Revision=(\S+)", (settings.SDK / "cmdline-tools" / "latest" / "source.properties").read_text(),
                      re.M).group(1)
    except (OSError, AttributeError):
        v = ""
    return f"sdk command-line tools: {v + ' ' if v else ''}(android, avdmanager)"


def need_cmdline_tools(what):
    missing = cmdline_tools_missing()
    if missing:
        raise jobio.Refuse(f"{what} needs the Android SDK Command-line Tools (latest) on {settings.HOST}, and "
                     f"{settings.SDK}/cmdline-tools/latest/bin has no {' or '.join(missing)}: nothing done. {settings.HOST}'s user "
                     f"installs or updates them (server/install.sh check says how). Tell the user")


def created_avds():
    """AVDs avd create made that still exist (one deleted by hand, e.g. in Device Manager, no longer counts)."""
    return sorted(f.stem for f in CREATED.glob("*.json") if (emu.avd_home() / f"{f.stem}.ini").exists()) \
        if CREATED.is_dir() else []


def created_by(avd):
    """The peer that made avd through avd create; '' for one it did not make ('?' for a record without a peer)."""
    if not settings.WORD.match(avd) or not (CREATED / f"{avd}.json").exists():
        return ""
    rec = jobio.read_record(CREATED / f"{avd}.json")       # a broken one: moved aside, logged (S-9)
    return "" if rec is None else str(rec.get("peer", "?"))


def size_mb(v):
    """'2048', '2048M', '2G', '512 MB' -> MB, or 0."""
    m = re.match(r"^\s*([0-9]+)\s*([KMGT]?)B?\s*$", str(v), re.I)
    if not m:
        return 0
    return int(m.group(1)) * {"": 1, "K": 1 / 1024, "M": 1, "G": 1024, "T": 1024 * 1024}[m.group(2).upper()]


def avd_cfg(avd):
    return emu.props(emu.avd_dir(avd) / "config.ini")


# ----------------------------------------------------------------- the memory an AVD takes to run (L-33)
# The emulator raises an AVD's RAM at boot to a least for its screen class, whatever hw.ramSize says: seen for real, a
# tablet AVD with hw.ramSize=1907 ran with 4096 MB ("Increasing RAM size to 4096MB" in its log); a phone-sized AVD's 2048
# becomes 2560. Those two figures are all Lanstoke knows of that rule; what the emulator really did is read from its log
# after each boot and kept (emus/ram/<avd>.json), for as long as config.ini says what it said then.
RAISE_MB = ((600, 4096), (0, 2560))      # (a smallest width in dp the screen reaches, the RAM the emulator gives at least)
RAM_LINE = re.compile(r"Increasing RAM size to ([0-9]{3,6}) ?MB")
RAM_KEYS = ("hw.ramSize", "hw.lcd.width", "hw.lcd.height", "hw.lcd.density")


def smallest_dp(cfg):
    """The screen's smallest width in dp (pixels * 160 / density, on its shorter side), or None when config.ini does
    not say."""
    try:
        w, h, dens = (int(cfg[k]) for k in ("hw.lcd.width", "hw.lcd.height", "hw.lcd.density"))
    except (KeyError, ValueError):
        return None
    return min(w, h) * 160 // dens if min(w, h, dens) > 0 else None


def ram_dir():
    """emus/ram/: the RAM each AVD's emulator last ran with. A folder of its own: emus/*.json are running AVDs."""
    d = settings.EMUS / "ram"
    d.mkdir(mode=0o700, exist_ok=True)
    return d


def ram_cfg(cfg):
    return {k: cfg.get(k, "") for k in RAM_KEYS}


def ram_record(avd):
    """emus/ram/<avd>.json; a name outside the AVD-name rule is refused."""
    return ram_dir() / f"{jobio.avd_word(avd)}.json"


def measured_ram(avd, cfg):
    """The RAM the emulator gave this AVD at a boot whose log said so, while config.ini still says what it said then;
    else 0 (an AVD name outside the AVD-name rule has no record)."""
    if not settings.WORD.match(avd):
        return 0
    d = jobio.read_record(ram_record(avd))
    if not d or d.get("cfg") != ram_cfg(cfg) or not isinstance(d.get("ram_mb"), int):
        return 0
    return d["ram_mb"]


def keep_measured_ram(avd, log_path, log_from, log_ino=None):
    """After a boot: the emulator's own "Increasing RAM size to N" in this start's part of its log (log_from, log_ino:
    jobio.log_mark's), kept for the next count of this AVD; returns N, or 0 when the log does not say: its RAM was not
    raised at this boot, so a figure kept from an earlier one goes (hw.ramSize and the least for its screen count
    again). A log that cannot be read changes nothing. A figure outside 512..65536 MB is no measure."""
    jobio.avd_word(avd)
    if not os.path.exists(log_path) and not (log_ino is not None and os.path.exists(f"{log_path}.1")):
        return 0
    text = jobio.log_since(log_path, log_from, log_ino)
    found = [int(n) for n in RAM_LINE.findall(text) if 512 <= int(n) <= 65536]
    if not found:
        ram_record(avd).unlink(missing_ok=True)
        return 0
    jobio.write_record(ram_record(avd), {"avd": avd, "ram_mb": found[-1], "time": time.time(),
                                                   "emulator": emu.emulator_version(), "cfg": ram_cfg(avd_cfg(avd))})
    return found[-1]


def avd_ram(avd):
    """(MB, why) of the RAM an emulator of this AVD runs with: the largest of what the emulator gave it at its last boot
    (its log), hw.ramSize, and the least the emulator gives its screen. Lanstoke passes no -memory."""
    cfg = avd_cfg(avd)
    dp = smallest_dp(cfg)
    least = next(mb for at, mb in RAISE_MB if (dp or 0) >= at)
    return max((measured_ram(avd, cfg), "measured at its last boot"),
               (int(size_mb(cfg.get("hw.ramSize", "0"))), "hw.ramSize"),
               (least, f"the emulator's least at {dp}dp" if dp else "the emulator's least"), key=lambda c: c[0])


def emu_overhead_mb():
    """What an emulator takes beyond its guest's RAM: qemu, the GPU emulation, its images' page cache."""
    return max(0, int(settings.CONF["LSK_EMU_OVERHEAD_MB"]))


def avd_run_mb(avd):
    """Memory a running emulator of this AVD takes: its RAM (avd_ram) + LSK_EMU_OVERHEAD_MB, at least LSK_EMU_MIN_MB."""
    return max(int(settings.CONF["LSK_EMU_MIN_MB"]), avd_ram(avd)[0] + emu_overhead_mb())


def least_run_mb():
    """What any AVD needs at least: the emulator's least RAM + the overhead, at least LSK_EMU_MIN_MB."""
    return max(int(settings.CONF["LSK_EMU_MIN_MB"]), RAISE_MB[-1][1] + emu_overhead_mb())


def need_text(avd):
    """'<N> MB (RAM <g> MB: <why>, + <o> MB)': what avd_run_mb counts, for a refusal and avd list."""
    ram, why = avd_ram(avd)
    return f"{avd_run_mb(avd)} MB (RAM {ram} MB: {why}, + {emu_overhead_mb()} MB)"


def existing(path):
    """path, or its nearest parent that exists."""
    p = Path(path)
    while not p.exists() and p != p.parent:
        p = p.parent
    return p


def disk_gb(path):
    """Free GB on the filesystem that holds path."""
    return shutil.disk_usage(existing(path)).free // 2**30


def disk_dev(path):
    return os.stat(existing(path)).st_dev


def used_gb(d):
    """Disk the folder really takes (sparse images count by their blocks), in GB with one decimal."""
    n = 0
    for root, _, files in os.walk(d):
        for f in files:
            try:
                n += os.lstat(os.path.join(root, f)).st_blocks * 512
            except OSError:
                pass
    return round(n / 2**30, 1)


def avd_summary(avd):
    """The settings a CLIENT picks an AVD by, and what it takes on disk."""
    c, d = avd_cfg(avd), emu.avd_dir(avd)
    word = {"hw.device.name": "device", "hw.ramSize": "ram", "disk.dataPartition.size": "data",
            "hw.cpu.ncore": "cores", "hw.keyboard": "keyboard", "PlayStore.enabled": "playstore"}
    parts = [f"{w}={c[k]}" for k, w in word.items() if c.get(k)]
    booted = any(d.glob("userdata-qemu.img*"))
    ram, why = avd_ram(avd)
    return "  ".join(x for x in (" ".join(parts), f"disk {used_gb(d)} GB" + ("" if booted else " (never booted)"),
                                 f"needs {avd_run_mb(avd)} MB to run (RAM {ram}: {why})") if x)


def image_installed(image):
    d = settings.SDK / image
    return (d / "system.img").is_file() and (d / "source.properties").is_file()


def images_installed():
    return sorted(str(p.parent.relative_to(settings.SDK)) for p in settings.SDK.glob("system-images/*/*/*/system.img")
                  if IMAGE.match(str(p.parent.relative_to(settings.SDK))))


def device_profiles():
    r = jobio.run([AVDMANAGER, "list", "device", "-c"], timeout=120)
    return [l.strip() for l in r.stdout.splitlines() if settings.WORD.match(l.strip())]


def request_setup(item, why):
    """Write down what a CLIENT asked for that the owner sets up by hand (server/install.sh check lists
    them); each item once. Returns False when it was already written."""
    if REQUESTS.is_symlink():
        raise jobio.Refuse(f"{REQUESTS} is a symlink; nothing written")
    with locks.Lock("requests", wait_s=30):
        lines = REQUESTS.read_text().splitlines() if REQUESTS.is_file() else []
        if any(l.split("  #")[0] == item for l in lines):
            return False
        if len(lines) >= 200:
            raise jobio.Refuse(f"{settings.HOST} already has 200 setup requests waiting for its user; nothing written")
        with open(REQUESTS, "a") as f:
            f.write(f"{item}  # {why}; asked by {settings.PEER} ({settings.WHO}) {time.strftime('%Y-%m-%d %H:%M')}\n")
    return True


def create_usage():
    return (f"usage: avd create <name> system-images/android-N/<tag>/<abi> [device=<profile>] "
            f"[{'|'.join(f'{w}=<MB>' if w != 'cores' else 'cores=<N>' for w in AVD_SETTINGS)}] [keyboard=yes|no] "
            f"(avd images lists images and profiles)")


def avd_create(name, image, words):
    """avd create: a new AVD for a CLIENT's tests, made with the SDK's own tools (android sdk install for a
    missing system image, avdmanager for the AVD) in this host's AVD folder; then its config.ini settings.
    On by default; with LSK_AVD_CREATE=off the order is written down for the owner instead."""
    usage = create_usage()
    if not settings.WORD.match(name) or not IMAGE.match(image):
        raise jobio.Refuse(usage)
    abis = HOST_ABIS.get(os.uname().machine, ())
    if image.rsplit("/", 1)[1] not in abis:
        raise jobio.Refuse(f"{settings.HOST} is {os.uname().machine}: it runs {' or '.join(abis) or 'no'} system images, "
                     f"not {image.rsplit('/', 1)[1]}")
    device, cfg, sdcard = "", {}, 0
    for w in words:
        k, sep, v = w.partition("=")
        if k == "device" and sep and settings.WORD.match(v):
            device = v
        elif k in AVD_SETTINGS and sep and devices.INT.match(v):
            key, lo, hi, fmt = AVD_SETTINGS[k]
            if not lo <= int(v) <= hi:
                raise jobio.Refuse(f"avd create: {k} must be {lo}-{hi}")
            if k == "sdcard":
                sdcard = int(v)
            cfg[key] = fmt.format(int(v))
        elif k in AVD_FLAGS and v in ("yes", "no"):
            cfg[AVD_FLAGS[k]] = v
        else:
            raise jobio.Refuse(usage)
    if name in emu.avd_names() or (emu.avd_home() / f"{name}.ini").exists() or (emu.avd_home() / f"{name}.avd").exists():
        raise jobio.Refuse(f"avd {name} already exists on {settings.HOST}: pick another name, or use it (avd list)")
    # reuse first: an AVD with the same image, device and settings is the same AVD
    for n in emu.avd_names():
        c = avd_cfg(n)
        if c.get("image.sysdir.1", "").strip("/") == image and (not device or c.get("hw.device.name") == device) \
                and all(size_mb(c.get(k, "")) == size_mb(v) if k not in AVD_FLAGS.values() else c.get(k) == v
                        for k, v in cfg.items()):
            raise jobio.Refuse(f"avd {n} on {settings.HOST} already has {image}" + (f", device {device}" if device else "")
                         + (" and these settings" if cfg else "") + f": use it (avd start {n}); nothing created")
    order = " ".join(["avd create", name, image, *words])
    # this host's user (server/install.sh setup) makes a CLIENT's written-down order: no switch, no count
    owner = settings.PEER == "local"
    asked_by = os.environ.get("LSK_ASKED_BY", "") if owner else settings.PEER
    if not owner and settings.CONF["LSK_AVD_CREATE"] != "on":
        new = request_setup(order, "a CLIENT's test AVD")
        raise jobio.Refuse(f"{settings.HOST}'s user has turned avd create off (LSK_AVD_CREATE=off in lsk.local.conf): "
                     f"not created; the order is {'written down' if new else 'already written down'} for them in "
                     f"{REQUESTS} (server/install.sh check lists it). Tell the user; meanwhile use an AVD from avd list")
    need_cmdline_tools("avd create")
    if not owner and len(made := created_avds()) >= int(settings.CONF["LSK_AVD_CREATE_MAX"]):
        mine = [f"{n}({created_by(n)})" for n in made if jobio.sees(created_by(n))]     # another CLIENT's: counted (S-8)
        raise jobio.Refuse(f"{settings.HOST} already has {len(made)} AVDs made by CLIENTs (max {settings.CONF['LSK_AVD_CREATE_MAX']}): "
                     + " ".join(mine + ([f"{len(made) - len(mine)} of other CLIENTs"] if len(made) > len(mine) else []))
                     + "; reuse one, or avd delete one you made")
    keep = int(settings.CONF["LSK_AVD_MIN_FREE_GB"])
    need_avd = -(-int(size_mb(cfg.get("disk.dataPartition.size", "6144M"))) // 1024) + 2
    need_sdk = 0 if image_installed(image) else IMAGE_GB
    checks = ([("the SDK and the AVD folder", emu.avd_home(), need_sdk + need_avd)] if disk_dev(settings.SDK) == disk_dev(emu.avd_home())
              else [("the SDK", settings.SDK, need_sdk), ("the AVD folder", emu.avd_home(), need_avd)])
    for where, path, need in checks:
        if need and disk_gb(path) - need < keep:
            raise jobio.Refuse(f"not enough disk on {settings.HOST} for this AVD: {where} ({path}) has {disk_gb(path)} GB free, "
                         f"the AVD may take {need} GB, and {keep} GB stay free (LSK_AVD_MIN_FREE_GB); nothing created")
    if not image_installed(image) and (why := sdk.image_download_refusal(image)):
        raise jobio.Refuse(why)
    with locks.Lock("sdk", wait_s=1800):
        if not image_installed(image):
            if why := sdk.image_download_refusal(image):     # again: an AVD may have started while this waited
                raise jobio.Refuse(why)
            jobio.say(f"downloading {image} into {settings.HOST}'s SDK with the SDK's android tool (1-2 GB; minutes) ...")
            what = f"download of {image}"
            r = sdk.sdk_tool(["sdk", "install", image], what, folders=[settings.SDK / image, *sdk.sdk_temp()],
                             say_every_s=sdk.SDK_SAY_EVERY_S)
            if r.stalled:
                jobio.say(sdk.stall_lines(r, what))
                jobio.say(f"left behind: {sdk.left_behind(image)}")
                raise jobio.Refuse(f"{image} was not installed: the SDK tool was stopped after {sdk.took(r.secs)} "
                                   f"({r.why}); nothing created")
            if not image_installed(image):
                raise jobio.Refuse(f"{image} was not installed (no system.img after the download); nothing created: "
                             f"{r.out.strip()[-600:]}")
        profiles = device_profiles()
        if device and device not in profiles:
            raise jobio.Refuse(f"no device profile {device} on {settings.HOST}: avd images lists them; nothing created")
        d, ini = emu.avd_home() / f"{name}.avd", emu.avd_home() / f"{name}.ini"
        emu.avd_home().mkdir(parents=True, exist_ok=True)
        # what this create makes: the AVD's folder and .ini, neither there now (checked above, and again here under the
        # sdk lock); whatever ends it before its record is written (avdmanager failing, a cancel, an error) removes
        # those, and only those: never an AVD it did not make (M-6: a cancel left a half-made AVD no CLIENT could clear)
        made = [x for x in (d, ini) if not os.path.lexists(x)]
        if len(made) < 2:
            raise jobio.Refuse(f"avd {name} already exists on {settings.HOST}: pick another name, or use it (avd list)")
        recorded = False
        try:
            change_log(name, order)
            r = subprocess.run([AVDMANAGER, "create", "avd", "-n", name, "-k", image.replace("/", ";"), "-p", str(d)]
                               + (["-d", device] if device else []) + (["-c", f"{sdcard}M"] if sdcard else []),
                               input="no\n", capture_output=True, text=True, timeout=300,
                               env=dict(settings.env_base, ANDROID_AVD_HOME=str(emu.avd_home())))
            if r.returncode != 0 or not (d / "config.ini").is_file() or not ini.is_file():
                raise jobio.Refuse(f"avdmanager could not create avd {name}; nothing kept: "
                                   f"{(r.stdout + r.stderr).strip()[-600:]}")
            with jobio.term_held(30):                  # its settings and its record, whole, or neither (a cancel waits)
                set_config(d / "config.ini", cfg)
                ram_record(name).unlink(missing_ok=True)   # one of an earlier AVD of that name: this one is measured anew
                CREATED.mkdir(exist_ok=True)
                jobio.write_record(CREATED / f"{name}.json", {"avd": name, "peer": asked_by if settings.WORD.match(asked_by)
                                                              else settings.PEER, "who": settings.WHO, "image": image,
                                                              "words": words, "created": time.time()})
                recorded = True
                jobio.CHANGED[:] = [f"created avd {name}"]
        except BaseException:
            if not recorded:
                with jobio.term_held(30, act=False):   # the job ends anyway: removing what it made is not cut short
                    unmake(made)
            raise
    jobio.say(f"created avd {name} on {settings.HOST}: {avd_summary(name)}. avd start {name} boots it (the first boot takes "
        f"longer); as a CLIENT's AVD it may be wiped (avd wipe) and changed (avd uninstall); avd delete {name} "
        f"removes it. {disk_gb(emu.avd_home())} GB stay free in the AVD folder")


def unmake(paths):
    """Remove what an avd create made and did not finish (an AVD's folder, its .ini): a link or a file is unlinked,
    never followed; a folder removed whole."""
    for x in paths:
        try:
            if x.is_symlink() or not x.is_dir():
                x.unlink(missing_ok=True)
            else:
                shutil.rmtree(x)
        except OSError as e:
            settings.elog("AVD", f"avd create: {x} could not be removed after the create ended unfinished: {e}")


def set_config(path, cfg):
    """Set KEY=VALUE lines in an AVD's config.ini: replace the key's line, or add it."""
    lines, seen = path.read_text(errors="replace").splitlines(), set()
    for i, l in enumerate(lines):
        k = l.partition("=")[0].strip()
        if k in cfg:
            lines[i] = f"{k}={cfg[k]}"
            seen.add(k)
    lines += [f"{k}={v}" for k, v in cfg.items() if k not in seen]
    path.write_text("\n".join(lines) + "\n")


def avd_delete(name):
    """avd delete: remove an AVD a CLIENT made with avd create (only that CLIENT), stopped, run by no one."""
    emu.check_avd(name)
    if name not in created_avds():
        raise jobio.Refuse(f"avd {name} was not made by avd create: only {settings.HOST}'s user deletes it")
    if created_by(name) != settings.PEER and settings.PEER != "local":
        raise jobio.Refuse(f"avd {name} was made by {jobio.shown_peer(created_by(name))}: only that CLIENT deletes it")
    with locks.Lock("emus", wait_s=60):
        d = emu.emu_state(name)
        if d:
            raise jobio.Refuse(f"avd {name} is running for you: avd stop {name} first" if d["peer"] == settings.PEER
                         else f"busy: {settings.HOST}/avd:{name} in use by {jobio.shown_peer(d['peer'])}")
        who = locks.local_user(f"avd:{name}")
        if who:
            raise jobio.Refuse(f"busy: {settings.HOST}/avd:{name} in local use: {who}")
        if pid := emu.avd_emulator_pid(name):
            raise jobio.Refuse(f"busy: {settings.HOST}/avd:{name} runs outside Lanstoke (emulator pid {pid})")
        folder = emu.avd_dir(name)
        if folder.is_symlink() or folder.resolve().parent != emu.avd_home().resolve():
            raise jobio.Refuse(f"avd {name}: its folder {folder} is not in {emu.avd_home()}; not deleted")
        gb = used_gb(folder)
        change_log(name, "delete")
        shutil.rmtree(folder)
        (emu.avd_home() / f"{name}.ini").unlink(missing_ok=True)
        (CREATED / f"{name}.json").unlink(missing_ok=True)
        ram_record(name).unlink(missing_ok=True)       # a new AVD of that name is measured anew
    jobio.say(f"deleted avd {name}: {gb} GB freed; {disk_gb(emu.avd_home())} GB free in the AVD folder")


def avd_images(flt):
    """avd images: what avd create can use: installed system images, ones it would download, device profiles."""
    need_cmdline_tools("avd images")
    abis = HOST_ABIS.get(os.uname().machine, ())
    have = [i for i in images_installed() if flt in i]
    jobio.say(f"system images installed on {settings.HOST} (no download): {' '.join(have) or 'none'}")
    r = sdk.sdk_tool(["sdk", "list", "--all"], "avd images", stall_s=min(sdk.sdk_stall_s(), sdk.SDK_LIST_STALL_S),
                     cap_s=sdk.SDK_LIST_MAX_S)
    avail = sorted({w[0] for w in (l.split() for l in r.out.splitlines()) if w and IMAGE.match(w[0])
                    and w[0].rsplit("/", 1)[1] in abis and flt in w[0] and w[0] not in have})
    jobio.say(f"can be downloaded by avd create (1-2 GB each): "
              + (f"unknown: the SDK tool's list was stopped after {sdk.took(r.secs)}: {r.stalled}" if r.stalled
                 else ' '.join(avail[-60:]) or 'none'))
    jobio.say(f"device profiles (device=): {' '.join(device_profiles()) or 'none'}")
    jobio.say(avd_create_line())


def avd_create_line():
    mode = "on" if settings.CONF["LSK_AVD_CREATE"] == "on" else f"off (orders are written down for {settings.HOST}'s user)"
    return (f"avd create: {mode}  made by CLIENTs {len(created_avds())}/{settings.CONF['LSK_AVD_CREATE_MAX']}"
            f"  disk free GB: SDK {disk_gb(settings.SDK)}, AVD folder {disk_gb(emu.avd_home())} (a new AVD needs its data size + 2, "
            f"a missing image {IMAGE_GB} more; {settings.CONF['LSK_AVD_MIN_FREE_GB']} stay free)")
