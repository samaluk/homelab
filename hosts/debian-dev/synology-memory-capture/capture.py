"""Store daily telemetry files and summarize completed samples on Debian."""

import argparse
import json
import math
import statistics
import subprocess
import time
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

MIB = 1024 * 1024
DURATION = 7 * 24 * 60 * 60


def iso(timestamp):
    return datetime.fromtimestamp(timestamp, timezone.utc).isoformat(timespec="seconds")


def collect(state, host):
    start_path = state / "started"
    if not start_path.exists():
        start_path.write_text(str(time.time()))
    if time.time() >= float(start_path.read_text()) + DURATION:
        return

    source = Path(__file__).with_name("sample.py")
    cmd = [
        "/usr/bin/ssh", "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
        "-o", "ConnectTimeout=8", host, "/usr/bin/python3", "-",
    ]
    try:
        result = subprocess.run(cmd, input=source.read_text(), text=True,
                                capture_output=True, check=True, timeout=25)
        sample = json.loads(result.stdout)
        if not {"at", "memory_kib", "containers", "disks", "vm"} <= sample.keys():
            raise ValueError("incomplete sample")
    except (subprocess.SubprocessError, ValueError) as error:
        sample = {"at": time.time(), "error": type(error).__name__}

    with (state / (iso(sample["at"])[:10] + ".jsonl")).open("a") as log:
        print(json.dumps(sample, separators=(",", ":")), file=log)


def samples(state):
    for path in sorted(state.glob("????-??-??.jsonl")):
        with path.open() as log:
            for line in log:
                # The timer may be writing the last line while a report runs.
                if line.endswith("\n"):
                    yield json.loads(line)


def summary(values):
    ordered = sorted(values)
    rank = math.ceil(len(ordered) * 0.95) - 1
    return "{:.1f} / {:.1f} / {:.1f}".format(
        statistics.median(ordered), ordered[rank], ordered[-1]
    )


def report(state, hours, device):
    start_path = state / "started"
    if not start_path.exists():
        print("Capture has not started.")
        return
    end = float(start_path.read_text()) + hours * 3600
    rows = sorted((x for x in samples(state) if x["at"] < end), key=lambda x: x["at"])
    good = [x for x in rows if "error" not in x]
    if not good:
        print("No successful samples in the requested window.")
        return

    print("Samples {}–{} · {} successful · {} failed".format(
        iso(good[0]["at"]), iso(good[-1]["at"]), len(good), len(rows) - len(good)
    ))
    print("Median / p95 / peak")
    swap = [(s["memory_kib"]["SwapTotal"] - s["memory_kib"]["SwapFree"]) / 1024 for s in good]
    print("Host swap used (MiB): " + summary(swap))
    free = [s["memory_kib"]["MemFree"] / 1024 for s in good]
    print("Host free RAM (MiB): " + summary(free) + " · low {:.1f}".format(min(free)))
    available = [s["memory_kib"]["MemAvailable"] / 1024 for s in good if "MemAvailable" in s["memory_kib"]]
    if available:
        print("Host available RAM (MiB): " + summary(available) + " · low {:.1f}".format(min(available)))
    zram = [sum(d["physical_bytes"] for d in s["zram"].values()) / MIB for s in good]
    print("Compressed swap RAM (MiB): " + summary(zram))
    rates = defaultdict(list)
    for previous, current in zip(good, good[1:]):
        if previous["boot_id"] != current["boot_id"]:
            print("NAS boot detected by " + iso(current["at"]))
            continue
        if previous["docker"] != current["docker"]:
            print("Docker process changed by " + iso(current["at"]))
        elapsed = current["at"] - previous["at"]
        if not 0 < elapsed <= 150:
            continue
        for key, label in (("pswpin", "Swap-in MiB/s"), ("pswpout", "Swap-out MiB/s")):
            before, after = previous["vm"].get(key), current["vm"].get(key)
            if before is not None and after is not None and after >= before:
                rates[label].append((after - before) * current["page_bytes"] / MIB / elapsed)
        for key, label in (("allocstall", "Direct reclaim stalls/s"), ("pgmajfault", "Major page faults/s")):
            before, after = previous["vm"].get(key), current["vm"].get(key)
            if before is not None and after is not None and after >= before:
                rates[label].append((after - before) / elapsed)
        before, after = previous["disks"].get(device), current["disks"].get(device)
        if before and after and all(after[key] >= val for key, val in before.items()):
            delta = {key: after[key] - val for key, val in before.items()}
            operations = delta["reads"] + delta["writes"]
            rates[device + " busy %"].append(min(100, delta["busy_ms"] / elapsed / 10))
            if operations:
                rates[device + " I/O latency ms"].append((delta["read_ms"] + delta["write_ms"]) / operations)
    for label, values in rates.items():
        print(label + ": " + summary(values))

    name_path = state / "container-names.json"
    names = json.loads(name_path.read_text()) if name_path.exists() else {}
    ram, swapped = defaultdict(list), defaultdict(list)
    for row in good:
        for identifier, stats in row["containers"].items():
            name = names.get(identifier, identifier[:12])
            ram[name].append(stats["working_bytes"] / MIB)
            if "total_swap" in stats:
                swapped[name].append(stats["total_swap"] / MIB)
    print("\nContainers by peak RAM (MiB). Swap is logical MiB.")
    for name in sorted(ram, key=lambda key: max(ram[key]), reverse=True):
        swap_summary = summary(swapped[name]) if swapped[name] else "unavailable"
        print("{} · {} samples · RAM {} · swap {}".format(name, len(ram[name]), summary(ram[name]), swap_summary))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["collect", "report"])
    parser.add_argument("--state", type=Path, default=Path.home() / ".local/state/synology-memory-capture")
    parser.add_argument("--host", default="synology")
    parser.add_argument("--hours", type=float, default=168)
    parser.add_argument("--device", default="dm-0")
    args = parser.parse_args()
    if args.mode == "collect":
        args.state.mkdir(mode=0o700, parents=True, exist_ok=True)
        collect(args.state, args.host)
    else:
        report(args.state, args.hours, args.device)


if __name__ == "__main__":
    main()
