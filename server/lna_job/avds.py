# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""AVDs changed for good (wipe, uninstall) and made or deleted by CLIENTs (avd create/delete/images)."""
import json
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

from . import settings, devices, emu, jobio, locks


# The jobs that change an AVD for good, and the setting that lists the AVDs each may change
CHANGES = {"wipe": "LNA_WIPE_AVDS", "uninstall": "LNA_UNINSTALL_AVDS"}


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


def stop_changed(avd):
    """Stop the emulator a change for good started, whatever ended it (a refusal, cancel, a lost connection).
    A writable boot gets two minutes to write its disks and quit before it is killed."""
    d = emu.emu_state(avd)
    if d and d.get("change") and d["peer"] == settings.PEER:
        return emu.emu_stop(avd, wait_s=120 if d["change"] == "uninstall" else 20,
                            why=f"stopped by lna at the end of avd {d['change']}")
    return None


def avd_wipe(avd):
    """avd wipe: reset the AVD's data (emu_start's wipe mode), boot it once to check it, then stop it,
    whatever ends the boot (a refusal, cancel, a dropped connection)."""
    t0 = time.time()
    try:
        serial = emu.emu_start(avd, quiet=True, change="wipe")
    finally:
        stop_changed(avd)
    jobio.say(f"wiped avd {avd}: its data, cache and encryption key images are reset and its snapshots removed; it booted "
        f"as {serial} and accepted {settings.HOST}'s adb key; stopped ({time.time() - t0:.0f}s). Every lna boot of it now "
        f"starts from the wiped data, as a first boot")


def avd_uninstall(avd, pkg):
    """avd uninstall: remove an app from the AVD's stored data. The AVD boots writable once (emu_start's
    uninstall mode), adb uninstalls the package, the guest syncs its disks, the emulator stops; then its
    quickboot snapshots are removed (one would bring the app back). device <avd> uninstall is the one for a
    running session, gone at avd stop."""
    if not devices.PKG.match(pkg):
        raise jobio.Refuse("usage: avd uninstall <avd> <package>")
    t0, done, stopped = time.time(), False, None
    try:
        serial = emu.emu_start(avd, quiet=True, change="uninstall")
        if not devices.pkg_path(serial, pkg):
            raise jobio.Refuse(f"{pkg} is not installed on avd {avd}; its apps are unchanged (the boot itself "
                         f"wrote its usual files)")
        change_log(avd, f"uninstall {pkg}")
        rc, out = devices.adb(serial, "uninstall", pkg)
        if rc != 0 or "Success" not in out:
            raise jobio.Refuse(f"adb uninstall {pkg} on avd {avd} failed: {out[-300:]}")
        devices.adb(serial, "shell", "sync", timeout=60)
        done = True
    finally:
        stopped = stop_changed(avd)
    if stopped == "killed":
        raise jobio.Refuse(f"avd {avd}: {pkg} was uninstalled, but the emulator did not quit within 2 minutes and was "
                     f"killed: its data image may be damaged. {settings.HOST}'s user checks it (a cold boot in Android "
                     f"Studio); its snapshots were kept")
    if done:
        with locks.Lock("emus", wait_s=60):
            if not emu.emu_state(avd):
                remove_snapshots(avd)
    jobio.say(f"uninstalled {pkg} from avd {avd} for good: it booted writable once as {serial}, adb uninstall said "
        f"Success, its quickboot snapshots were removed; stopped ({time.time() - t0:.0f}s). Every later boot "
        f"starts without {pkg}")


# ----------------------------------------------------------------- AVD settings, disk, avd create/delete
CREATED = settings.LNA / "created"                     # <avd>.json for each AVD a CLIENT made with avd create
REQUESTS = settings.LNA / "setup-requests.txt"         # what CLIENTs asked for that the owner sets up by hand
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
    try:
        return json.loads((CREATED / f"{avd}.json").read_text()).get("peer", "?")
    except (OSError, ValueError):
        return ""


def size_mb(v):
    """'2048', '2048M', '2G', '512 MB' -> MB, or 0."""
    m = re.match(r"^\s*([0-9]+)\s*([KMGT]?)B?\s*$", str(v), re.I)
    if not m:
        return 0
    return int(m.group(1)) * {"": 1, "K": 1 / 1024, "M": 1, "G": 1024, "T": 1024 * 1024}[m.group(2).upper()]


def avd_cfg(avd):
    return emu.props(emu.avd_dir(avd) / "config.ini")


def avd_run_mb(avd):
    """Memory a running emulator of this AVD takes: its RAM + 1 GB, at least LNA_EMU_MIN_MB."""
    return max(int(settings.CONF["LNA_EMU_MIN_MB"]), int(size_mb(avd_cfg(avd).get("hw.ramSize", "0"))) + 1024)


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
    return "  ".join(x for x in (" ".join(parts), f"disk {used_gb(d)} GB" + ("" if booted else " (never booted)"),
                                 f"needs {avd_run_mb(avd)} MB to run") if x)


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


def avd_create(name, image, words):
    """avd create: a new AVD for a CLIENT's tests, made with the SDK's own tools (android sdk install for a
    missing system image, avdmanager for the AVD) in this host's AVD folder; then its config.ini settings.
    On by default; with LNA_AVD_CREATE=off the order is written down for the owner instead."""
    usage = (f"usage: avd create <name> system-images/android-N/<tag>/<abi> [device=<profile>] "
             f"[{'|'.join(f'{w}=<MB>' if w != 'cores' else 'cores=<N>' for w in AVD_SETTINGS)}] [keyboard=yes|no] "
             f"(avd images lists images and profiles)")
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
    asked_by = os.environ.get("LNA_ASKED_BY", "") if owner else settings.PEER
    if not owner and settings.CONF["LNA_AVD_CREATE"] != "on":
        new = request_setup(order, "a CLIENT's test AVD")
        raise jobio.Refuse(f"{settings.HOST}'s user has turned avd create off (LNA_AVD_CREATE=off in lna.local.conf): "
                     f"not created; the order is {'written down' if new else 'already written down'} for them in "
                     f"{REQUESTS} (server/install.sh check lists it). Tell the user; meanwhile use an AVD from avd list")
    need_cmdline_tools("avd create")
    if not owner and len(created_avds()) >= int(settings.CONF["LNA_AVD_CREATE_MAX"]):
        raise jobio.Refuse(f"{settings.HOST} already has {len(created_avds())} AVDs made by CLIENTs (max {settings.CONF['LNA_AVD_CREATE_MAX']}): "
                     f"{' '.join(f'{n}({created_by(n)})' for n in created_avds())}; reuse one, or avd delete one you made")
    keep = int(settings.CONF["LNA_AVD_MIN_FREE_GB"])
    need_avd = -(-int(size_mb(cfg.get("disk.dataPartition.size", "6144M"))) // 1024) + 2
    need_sdk = 0 if image_installed(image) else IMAGE_GB
    checks = ([("the SDK and the AVD folder", emu.avd_home(), need_sdk + need_avd)] if disk_dev(settings.SDK) == disk_dev(emu.avd_home())
              else [("the SDK", settings.SDK, need_sdk), ("the AVD folder", emu.avd_home(), need_avd)])
    for where, path, need in checks:
        if need and disk_gb(path) - need < keep:
            raise jobio.Refuse(f"not enough disk on {settings.HOST} for this AVD: {where} ({path}) has {disk_gb(path)} GB free, "
                         f"the AVD may take {need} GB, and {keep} GB stay free (LNA_AVD_MIN_FREE_GB); nothing created")
    with locks.Lock("sdk", wait_s=1800):
        if not image_installed(image):
            jobio.say(f"downloading {image} into {settings.HOST}'s SDK with the SDK's android tool (1-2 GB; minutes) ...")
            r = jobio.run([settings.ANDROID_CLI, "--no-metrics", f"--sdk={settings.SDK}", "sdk", "install", image], timeout=3600)
            if not image_installed(image):
                raise jobio.Refuse(f"{image} was not installed (no system.img after the download); nothing created: "
                             f"{(r.stdout + r.stderr).strip()[-600:]}")
        profiles = device_profiles()
        if device and device not in profiles:
            raise jobio.Refuse(f"no device profile {device} on {settings.HOST}: avd images lists them; nothing created")
        d = emu.avd_home() / f"{name}.avd"
        emu.avd_home().mkdir(parents=True, exist_ok=True)
        change_log(name, order)
        r = subprocess.run([AVDMANAGER, "create", "avd", "-n", name, "-k", image.replace("/", ";"), "-p", str(d)]
                           + (["-d", device] if device else []) + (["-c", f"{sdcard}M"] if sdcard else []),
                           input="no\n", capture_output=True, text=True, timeout=300,
                           env=dict(settings.env_base, ANDROID_AVD_HOME=str(emu.avd_home())))
        if r.returncode != 0 or not (d / "config.ini").is_file() or not (emu.avd_home() / f"{name}.ini").is_file():
            shutil.rmtree(d, ignore_errors=True)
            (emu.avd_home() / f"{name}.ini").unlink(missing_ok=True)
            raise jobio.Refuse(f"avdmanager could not create avd {name}; nothing kept: {(r.stdout + r.stderr).strip()[-600:]}")
        set_config(d / "config.ini", cfg)
        CREATED.mkdir(exist_ok=True)
        (CREATED / f"{name}.json").write_text(json.dumps({"avd": name, "peer": asked_by if settings.WORD.match(asked_by) else settings.PEER,
                                                          "who": settings.WHO, "image": image, "words": words,
                                                          "created": time.time()}))
    jobio.say(f"created avd {name} on {settings.HOST}: {avd_summary(name)}. avd start {name} boots it (the first boot takes "
        f"longer); as a CLIENT's AVD it may be wiped (avd wipe) and changed (avd uninstall); avd delete {name} "
        f"removes it. {disk_gb(emu.avd_home())} GB stay free in the AVD folder")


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
        raise jobio.Refuse(f"avd {name} was made by {created_by(name)}: only that CLIENT deletes it")
    with locks.Lock("emus", wait_s=60):
        d = emu.emu_state(name)
        if d:
            raise jobio.Refuse(f"avd {name} is running for you: avd stop {name} first" if d["peer"] == settings.PEER
                         else f"busy: {settings.HOST}/avd:{name} in use by {d['peer']}")
        who = locks.local_user(f"avd:{name}")
        if who:
            raise jobio.Refuse(f"busy: {settings.HOST}/avd:{name} in local use: {who}")
        if pid := emu.avd_emulator_pid(name):
            raise jobio.Refuse(f"busy: {settings.HOST}/avd:{name} runs outside lna (emulator pid {pid})")
        folder = emu.avd_dir(name)
        if folder.is_symlink() or folder.resolve().parent != emu.avd_home().resolve():
            raise jobio.Refuse(f"avd {name}: its folder {folder} is not in {emu.avd_home()}; not deleted")
        gb = used_gb(folder)
        change_log(name, "delete")
        shutil.rmtree(folder)
        (emu.avd_home() / f"{name}.ini").unlink(missing_ok=True)
        (CREATED / f"{name}.json").unlink(missing_ok=True)
    jobio.say(f"deleted avd {name}: {gb} GB freed; {disk_gb(emu.avd_home())} GB free in the AVD folder")


def avd_images(flt):
    """avd images: what avd create can use: installed system images, ones it would download, device profiles."""
    need_cmdline_tools("avd images")
    abis = HOST_ABIS.get(os.uname().machine, ())
    have = [i for i in images_installed() if flt in i]
    jobio.say(f"system images installed on {settings.HOST} (no download): {' '.join(have) or 'none'}")
    r = jobio.run([settings.ANDROID_CLI, "--no-metrics", f"--sdk={settings.SDK}", "sdk", "list", "--all"], timeout=300)
    avail = sorted({w[0] for w in (l.split() for l in r.stdout.splitlines()) if w and IMAGE.match(w[0])
                    and w[0].rsplit("/", 1)[1] in abis and flt in w[0] and w[0] not in have})
    jobio.say(f"can be downloaded by avd create (1-2 GB each): {' '.join(avail[-60:]) or 'none'}")
    jobio.say(f"device profiles (device=): {' '.join(device_profiles()) or 'none'}")
    jobio.say(avd_create_line())


ERR_HEAD = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) (\S+) ([A-Z]+)")


def errors_line(hours=24):
    """How many refusals, failures and crashes logs/errors.log holds for the last day, by kind."""
    since = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(time.time() - hours * 3600))
    kinds = {}
    try:
        for line in (settings.LOGS / "errors.log").read_text(errors="replace").splitlines():
            m = ERR_HEAD.match(line)
            if m and m.group(1) >= since:
                kinds[m.group(3)] = kinds.get(m.group(3), 0) + 1
    except OSError:
        pass
    return (f"errors logged on {settings.HOST} in the last {hours} h ({settings.LOGS}/errors.log): "
            + (", ".join(f"{k} {n}" for k, n in sorted(kinds.items())) or "none"))


def avd_create_line():
    mode = "on" if settings.CONF["LNA_AVD_CREATE"] == "on" else f"off (orders are written down for {settings.HOST}'s user)"
    return (f"avd create: {mode}  made by CLIENTs {len(created_avds())}/{settings.CONF['LNA_AVD_CREATE_MAX']}"
            f"  disk free GB: SDK {disk_gb(settings.SDK)}, AVD folder {disk_gb(emu.avd_home())} (a new AVD needs its data size + 2, "
            f"a missing image {IMAGE_GB} more; {settings.CONF['LNA_AVD_MIN_FREE_GB']} stay free)")
