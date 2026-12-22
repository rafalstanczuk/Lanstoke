# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Saved AVD setups (L-34, D-3): a CLIENT's own steps, each a device action, saved once and run in one job."""
import json
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

from . import settings, devices, emu, jobio

# A setup line is what follows `device <avd>`: one of these quick actions, its words checked by devices.check_action,
# the same code device runs. Nothing that makes a job or files (screenshot, ui-dump, logcat, pull, instrument,
# orchestrate) and no reboot.
STEPS = ("install", "uninstall", "clear", "stop-app", "launch", "shell", "tap", "swipe", "text", "key", "finger",
         "logcat-clear", "logcat-size", "clear-outputs", "dismiss-dialogs")
# lsk-ssh-gate's WORD: a request's words pass it at the gate; a setup's come from a file and pass it here
REQUEST_WORD = re.compile(r"^[A-Za-z0-9._:=,/@+*#$%-]{1,256}$")
MAX_BYTES, MAX_STEPS, MAX_WORDS, MAX_SETUPS = 16384, 60, 58, 50
USAGE = "usage: avd setup save <name> <workspace-file> (name: letters, digits, . _ -)"


def setups_dir():
    """~/lsk/setups/<peer>/: the caller's setups only, out of the box's reach (the box can write the workspace)."""
    return settings.LSK / "setups" / settings.PEER


def names():
    return sorted(p.stem for p in setups_dir().glob("*.json")) if setups_dir().is_dir() else []


def check_line(words, where):
    """(action, args) of one setup line's words, checked as the gate and device check them; Refuse names the line."""
    bad = next((w for w in words if not REQUEST_WORD.match(w)), None)
    if bad is not None:
        raise jobio.Refuse(f"{where}: {ascii(bad[:40])} is no plain word (letters, digits and ._:=,/@+*#$%-, "
                           f"at most 256)")
    if len(words) > MAX_WORDS:
        raise jobio.Refuse(f"{where}: {len(words)} words (at most {MAX_WORDS})")
    action, args = words[0], words[1:]
    if action not in STEPS:
        raise jobio.Refuse(f"{where}: {action} is no setup step; a line is what follows device <avd>, one of: "
                           f"{' '.join(STEPS)}")
    try:
        devices.check_action(action, args)
    except jobio.Refuse as e:
        raise jobio.Refuse(f"{where} ({' '.join(words)[:100]}): {e}") from None
    return action, args


def save(name, rel):
    """avd setup save <name> <workspace-file>: read the file from the caller's workspace (following no link), check
    every line, keep the steps under the name (replacing a setup of that name)."""
    if not settings.WORD.match(name):
        raise jobio.Refuse(USAGE)
    rel = jobio.ws_rel(rel)
    got = jobio.read_under(settings.WS / rel, limit=MAX_BYTES + 1)
    if got is None:
        raise jobio.Refuse(f"no such file in your workspace: {rel} (or a link, or no regular file)")
    if len(got[0]) > MAX_BYTES:
        raise jobio.Refuse(f"{rel} is longer than {MAX_BYTES} bytes")
    try:
        text = got[0].decode("utf-8")
    except UnicodeDecodeError:
        raise jobio.Refuse(f"{rel} is no UTF-8 text") from None
    steps = []
    for n, line in enumerate(text.splitlines(), 1):
        words = line.split()
        if words and not words[0].startswith("#"):
            steps.append([n, *check_line(words, f"setup {name}: {rel} line {n}")])
    if not steps or len(steps) > MAX_STEPS:
        raise jobio.Refuse(f"setup {name}: {rel} has {len(steps)} steps (1..{MAX_STEPS}; # starts a comment line)")
    d = setups_dir()
    d.mkdir(mode=0o700, parents=True, exist_ok=True)
    f = d / f"{name}.json"
    replaced = f.exists()
    if not replaced and len(names()) >= MAX_SETUPS:
        raise jobio.Refuse(f"you have {MAX_SETUPS} setups on {settings.HOST} ({', '.join(names())}): save under one of "
                           f"those names to replace it")
    tmp = d / f".{name}.{os.getpid()}.tmp"
    tmp.write_text(json.dumps({"name": name, "from": rel, "saved": time.time(), "steps": steps}))
    os.replace(tmp, f)
    kinds = {}
    for _, action, _ in steps:
        kinds[action] = kinds.get(action, 0) + 1
    jobio.say(f"setup {name} saved{' again' if replaced else ''}: {len(steps)} steps ("
              + ", ".join(f"{a} {k}" for a, k in kinds.items()) + f"); avd start <avd> setup={name} runs it")


def load(name):
    """The caller's setup <name>, every step checked again as at save (the rules may have changed since): a refusal
    before any AVD starts. Another CLIENT's setups are not looked at."""
    if not settings.WORD.match(name):
        raise jobio.Refuse(USAGE)
    f = setups_dir() / f"{name}.json"
    if not f.is_file():
        have = names()
        raise jobio.Refuse(f"no setup {name} of yours on {settings.HOST}" + (f"; yours: {', '.join(have)}" if have else
                           "; avd setup save <name> <workspace-file> saves one"))
    try:
        d = json.loads(f.read_text())
        steps = [(int(n), *check_line([action, *args], f"setup {name} line {n}")) for n, action, args in d["steps"]]
    except (OSError, ValueError, KeyError, TypeError):
        raise jobio.Refuse(f"setup {name} could not be read on {settings.HOST}: save it again") from None
    return steps


def list_line():
    """'your setups: <name> (<n> steps), ...' for avd list, '' when the caller has none."""
    found = []
    for name in names():
        try:
            found.append(f"{name} ({len(json.loads((setups_dir() / f'{name}.json').read_text())['steps'])} steps)")
        except (OSError, ValueError, KeyError, TypeError):
            found.append(f"{name} (unreadable: save it again)")
    return f"your setups: {', '.join(found)} (avd start <avd> setup=<name>)" if found else ""


def first_line(text, rc):
    lines = [x for x in (text or "").splitlines() if x.strip()]
    return devices.printable(lines[0], 200) if lines else f"exit {rc}"


def run(avd, serial, name, steps):
    """Run a setup's steps on the caller's running AVD, in order, in this job; the first that fails stops the rest.
    An install step whose file's sha256 is installed in the AVD already (installed_hashes, read from the guest, and
    read again after a step that may have removed an app) is skipped. One line: RESULT device setup pass|fail ...
    (the CLIENT reads it as a device action's)."""
    head = f"{name} on {avd}"
    tmp = settings.LSK / "tmp" / f"setup-{os.getpid()}"
    shutil.rmtree(tmp, ignore_errors=True)
    tmp.mkdir(mode=0o700, parents=True)
    have, done, skipped, replaced, shas = None, 0, 0, 0, []
    try:
        for i, (n, action, args) in enumerate(steps, 1):
            try:
                devices.root_guard(avd)           # a run with root that began meanwhile: no step runs beside it
                if action == "install":
                    # a copy made from the workspace following no link (S-4), as device install makes it
                    (tmp / str(i)).mkdir(mode=0o700)
                    apk = tmp / str(i) / Path(args[0]).name
                    got = jobio.copy_under(settings.WS / args[0], apk)
                    if not got:
                        rc, out = 1, f"no such file in your workspace: {args[0]} (or a link, or no regular file)"
                    else:
                        shas.append(got[0])
                        if have is None:
                            have = devices.installed_hashes(serial)
                        if got[0] in have:
                            skipped += 1
                            continue
                        rc, out, notes = devices.install_file(serial, avd, apk, args[1:])
                        if rc == 0:
                            have.add(got[0])
                            replaced += 1 if notes else 0
                elif action == "shell":
                    rc, out = devices.adb(serial, "shell", *args, timeout=300)
                else:
                    rc, out = devices.quick_action(serial, avd, action, args)
                if action in ("uninstall", "shell"):
                    have = None                   # it may have removed an app: the guest is read again
            except subprocess.TimeoutExpired as e:
                rc, out = 124, f"timed out after {e.timeout:.0f}s"
            except jobio.Refuse as e:                 # the AVD stopped meanwhile
                rc, out = 1, str(e)
            if rc != 0:
                jobio.say(f"RESULT device setup fail exit={rc} {head}: step {i} of {len(steps)} (line {n}: "
                          f"{' '.join([action, *args])[:120]}) failed: {first_line(out, rc)}; {done} done and {skipped} "
                          f"skipped before it, the rest not run")
                return 1
            done += 1
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    emu.emu_touch(avd)
    jobio.say(f"RESULT device setup pass exit=0 {head}: {len(steps)} steps, {done} done, {skipped} skipped (installed "
              f"already)" + (f", {replaced} over an app signed with another key (replace)" if replaced else "")
              + jobio.sha_field(shas))
    return 0
