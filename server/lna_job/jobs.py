# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""Job records: jobs, a peer's own job, the reaper."""
import json
import os
import re
import time

from . import settings, emu, jobio, locks


def running_ids(peer=None):
    """Ids of the lna jobs whose process still runs: one peer's, or every peer's."""
    ids = set()
    for f in settings.JOBS.glob("*.json"):
        try:
            d = json.loads(f.read_text())
            if d.get("status") == "running" and (peer is None or d.get("peer") == peer):
                os.kill(d["pid"], 0)
                ids.add(d["id"])
        except (OSError, ValueError, KeyError):
            pass
    return ids


def jobs_list():
    rows = []
    for f in sorted(settings.JOBS.glob("*.json"))[-300:]:
        d = json.loads(f.read_text())
        if d["peer"] == settings.PEER or settings.PEER == "local":
            if d["status"] == "running":
                try:
                    os.kill(d["pid"], 0)
                except OSError:
                    d["status"] = "died"
            rows.append(f"{d['id']}  {d['status']:8} {d['peer']:10} {' '.join(d['cmd'])[:80]}  {d.get('summary', '')}")
    jobio.say("\n".join(rows[-30:]) or "no jobs")


def job_for_me(jid):
    if not re.match(r"^[0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+$", jid):
        raise jobio.Refuse("bad job id")
    f = settings.JOBS / f"{jid}.json"
    if not f.exists():
        raise jobio.Refuse("no such job")
    d = json.loads(f.read_text())
    if d["peer"] != settings.PEER and settings.PEER != "local":
        raise jobio.Refuse("not your job")
    return d


def reap():
    idle = int(settings.CONF["LNA_EMU_IDLE_MIN"]) * 60
    building = locks.building_peers()
    for f in settings.EMUS.glob("*.json"):
        d = emu.emu_state(f.stem)
        if d and time.time() - d["last_used"] > idle:
            if d["peer"] in building:
                continue                      # its owner is building/testing right now
            emu.emu_stop(d["avd"], by_reaper=True, why=f"stopped by lna: idle for {idle // 60} min (LNA_EMU_IDLE_MIN; "
                         f"last used {time.strftime('%H:%M:%S', time.localtime(d['last_used']))})")
            print(f"reaped idle emulator {d['avd']} ({d['peer']})")
    cutoff = time.time() - 14 * 86400        # keep 14 days of job records and logs
    for f in settings.JOBS.glob("*.json"):
        if f.stat().st_mtime < cutoff:
            f.unlink(missing_ok=True)
            (settings.LOGS / f"{f.stem}.log").unlink(missing_ok=True)
