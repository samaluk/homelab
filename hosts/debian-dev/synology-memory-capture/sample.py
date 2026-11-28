"""Collect one read-only sample on Synology using the Python standard library."""

import json
import os
import re
import time
from pathlib import Path


def read(path):
    return Path(path).read_text().strip()


def counters(path, keys):
    values = {}
    for line in read(path).splitlines():
        key, value, *_ = line.split()
        key = key.rstrip(":")
        if key in keys:
            values[key] = int(value)
    return values


def docker_process():
    try:
        pid = int(read("/run/docker.pid"))
        stat = read("/proc/{}/stat".format(pid))
        if stat.split("(", 1)[1].rsplit(")", 1)[0] != "dockerd":
            return None
        start_ticks = int(stat.rsplit(")", 1)[1].split()[19])
        return [pid, start_ticks]
    except (OSError, ValueError, IndexError):
        return None


def container_memory():
    fields = {"total_rss", "total_cache", "total_inactive_file", "total_swap"}
    result = {}
    for group in Path("/sys/fs/cgroup/memory/docker").glob("*"):
        if not re.fullmatch(r"[0-9a-f]{64}", group.name):
            continue
        try:
            stats = counters(group / "memory.stat", fields)
            usage = int(read(group / "memory.usage_in_bytes"))
        except FileNotFoundError:
            continue
        stats["working_bytes"] = max(0, usage - stats.get("total_inactive_file", 0))
        result[group.name] = stats
    return result


def zram():
    result = {}
    for device in Path("/sys/block").glob("zram*"):
        try:
            if (device / "mm_stat").is_file():
                original, _, physical, *_ = map(int, read(device / "mm_stat").split())
            else:
                original = int(read(device / "orig_data_size"))
                physical = int(read(device / "mem_used_total"))
        except FileNotFoundError:
            continue
        result[device.name] = {"original_bytes": original, "physical_bytes": physical}
    return result


def disks():
    result = {}
    for line in read("/proc/diskstats").splitlines():
        _, _, device, *values = line.split()
        if not re.fullmatch(r"sd[a-z]+|md[0-9]+|dm-[0-9]+|nvme[0-9]+n[0-9]+", device):
            continue
        if len(values) >= 11:
            fields = {"reads": 0, "read_ms": 3, "writes": 4, "write_ms": 7, "busy_ms": 9}
            result[device] = {key: int(values[index]) for key, index in fields.items()}
    return result


print(json.dumps({
    "at": time.time(),
    "boot_id": read("/proc/sys/kernel/random/boot_id"),
    "docker": docker_process(),
    "page_bytes": os.sysconf("SC_PAGE_SIZE"),
    "memory_kib": counters("/proc/meminfo", {
        "MemTotal", "MemAvailable", "MemFree", "Buffers", "Cached",
        "SReclaimable", "Shmem", "SwapTotal", "SwapFree",
    }),
    "vm": counters("/proc/vmstat", {"pswpin", "pswpout", "pgmajfault", "allocstall", "oom_kill"}),
    "zram": zram(),
    "disks": disks(),
    "containers": container_memory(),
}, separators=(",", ":")))
