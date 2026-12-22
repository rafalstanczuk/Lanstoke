# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""This host's measurements: available memory (ZFS cache counted), the load, the CPUs, file system types."""
import os
from pathlib import Path


ARCSTATS = Path("/proc/spl/kstat/zfs/arcstats")
LOADAVG = Path("/proc/loadavg")


def cpus():
    """This host's CPU count (what the load is measured against)."""
    return os.cpu_count() or 1


def load1():
    """This host's load average over the last minute, or None when /proc does not say."""
    try:
        return float(LOADAVG.read_text().split()[0])
    except (OSError, ValueError, IndexError):
        return None


def zfs_cache_mb():
    """What the ZFS ARC can give back: its size above its minimum (c_min). Linux counts the ARC as used
    memory, outside MemAvailable, though it shrinks when programs need the room. 0 without ZFS."""
    vals = {}
    try:
        for line in ARCSTATS.read_text().splitlines():
            parts = line.split()
            if len(parts) == 3 and parts[0] in ("size", "c_min") and parts[2].isdigit():
                vals[parts[0]] = int(parts[2])
    except OSError:
        return 0
    return max(0, vals.get("size", 0) - vals.get("c_min", 0)) // 2**20


def mem_avail_mb():
    """MemAvailable plus the ZFS cache that can be freed: what a new AVD or build can get."""
    for line in open("/proc/meminfo"):
        if line.startswith("MemAvailable:"):
            return int(line.split()[1]) // 1024 + zfs_cache_mb()
    return zfs_cache_mb()


# ----------------------------------------------------------------- other jobs
def fs_type(path):
    """Filesystem type of the longest /proc/mounts entry that contains path."""
    best, kind = "", "?"
    for line in open("/proc/mounts"):
        parts = line.split()
        if len(parts) > 2 and (str(path) == parts[1] or str(path).startswith(parts[1].rstrip("/") + "/")) \
                and len(parts[1]) > len(best):
            best, kind = parts[1], parts[2]
    return kind
