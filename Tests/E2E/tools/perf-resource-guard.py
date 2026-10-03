#!/usr/bin/env python3
"""Read-only performance telemetry and bounded memory guard.

Writes counts and sizes only. Signals are left to the owning launch harness.
A resource-stop marker means the run failed; partial evidence must be retained.
"""
import argparse
import ctypes
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

GIB = 1024 ** 3

class DarwinRUsageV2(ctypes.Structure):
    # Public macOS sys/resource.h, RUSAGE_INFO_V2. Counter times are Mach units;
    # only byte counts are exposed here, avoiding an incorrect time conversion.
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in (
        "user_time", "system_time", "pkg_idle_wkups", "interrupt_wkups", "pageins",
        "wired_size", "resident_size", "phys_footprint", "proc_start_abstime", "proc_exit_abstime",
        "child_user_time", "child_system_time", "child_pkg_idle_wkups", "child_interrupt_wkups",
        "child_pageins", "child_elapsed_abstime", "diskio_bytesread", "diskio_byteswritten")]


def darwin_rusage(pid):
    if sys.platform != "darwin": return None
    try:
        library = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
        function = library.proc_pid_rusage
        function.argtypes = (ctypes.c_int, ctypes.c_int, ctypes.c_void_p)
        function.restype = ctypes.c_int
        usage = DarwinRUsageV2()
        if function(pid, 2, ctypes.byref(usage)) != 0: return None
        return {"physical_footprint_bytes": usage.phys_footprint,
                "disk_read_bytes": usage.diskio_bytesread, "disk_written_bytes": usage.diskio_byteswritten}
    except (OSError, AttributeError):
        return None

def parse_swap(value):
    match = re.search(r"\bused\s*=\s*(\d+(?:\.\d+)?)\s*([KMG])\b", value)
    if not match: raise ValueError("Unrecognized macOS swap telemetry")
    return int(float(match.group(1)) * {"K": 1024, "M": 1024 ** 2, "G": GIB}[match.group(2)])


def sysctl_value(key):
    # Only these three read-only queries are permitted; no sysctl write path.
    if key not in ("hw.memsize", "kern.memorystatus_vm_pressure_level", "vm.swapusage"):
        raise ValueError("Unknown telemetry key")
    return subprocess.check_output(["/usr/sbin/sysctl", "-n", key], text=True, timeout=2).strip()


def host_memory():
    physical = int(sysctl_value("hw.memsize")); pressure = int(sysctl_value("kern.memorystatus_vm_pressure_level"))
    if physical <= 0 or pressure not in (1, 2, 4): raise ValueError("Unknown memory telemetry")
    return {"physical_bytes": physical, "pressure_level": pressure, "swap_used_bytes": parse_swap(sysctl_value("vm.swapusage"))}


def bounded_process_tree(root_pid):
    """Same numeric evidence as the shared sampler, with a bounded ps query.

    proc_pid_rusage is a direct read-only kernel query, not another subprocess.
    No command arguments or process environment are inspected.
    """
    if type(root_pid) is not int or root_pid <= 0: raise ValueError("Invalid owned PID")
    output = subprocess.check_output(["ps", "-axo", "pid=,ppid=,rss=,%cpu="], text=True, timeout=2)
    processes = {}
    for line in output.splitlines():
        values = line.split()
        if len(values) != 4: continue
        try:
            pid, parent, rss = map(int, values[:3])
            processes[pid] = {"pid": pid, "ppid": parent, "rss_kib": rss, "ps_cpu_percent": float(values[3])}
        except ValueError: continue
    selected = {root_pid}
    while True:
        children = {pid for pid, item in processes.items() if item["ppid"] in selected}
        if children <= selected: break
        selected |= children
    items = [processes[pid] for pid in sorted(selected) if pid in processes]
    for item in items:
        usage = darwin_rusage(item["pid"])
        if usage: item.update(usage)
    measured = [item for item in items if "physical_footprint_bytes" in item]
    return {"time": time.monotonic(), "processes": items, "process_count": len(items),
            "rss_kib": sum(item["rss_kib"] for item in items),
            "ps_cpu_percent": sum(item["ps_cpu_percent"] for item in items),
            "physical_footprint_bytes": sum(item["physical_footprint_bytes"] for item in measured) if measured and len(measured) == len(items) else None,
            "footprint_processes_measured": len(measured), "host_load_average": os.getloadavg(),
            "ps_timeout_seconds": 2,
            "memory_note": "RSS sums can double-count shared pages. Footprint sums use macOS process ledger charges; unavailable/departed processes leave the total null."}


def pressure_reason(host, owned, baseline_swap, elapsed, deadline):
    for field in ("physical_bytes", "pressure_level", "swap_used_bytes"):
        if type(host.get(field)) is not int or host[field] < 0: return "telemetry_unavailable"
    if host["physical_bytes"] <= 0 or host["pressure_level"] not in (1, 2, 4): return "telemetry_unavailable"
    if host["pressure_level"] != 1: return "host_memory_pressure"
    if host["swap_used_bytes"] - baseline_swap >= GIB: return "host_swap_growth_1gib"
    if elapsed >= deadline: return "wall_time_limit"
    if owned is not None:
        if type(owned.get("rss_kib")) is not int or owned["rss_kib"] < 0 or owned.get("process_count", 0) < 1:
            return "owned_memory_unavailable"
        footprint = owned.get("physical_footprint_bytes")
        if footprint is not None and (type(footprint) is not int or footprint < 0): return "owned_memory_unavailable"
        if footprint is not None and footprint >= min(16 * GIB, host["physical_bytes"] // 3): return "owned_footprint_limit"
        # Conservative fallback also applies when a departing child prevents a full footprint sum.
        if owned["rss_kib"] * 1024 >= min(24 * GIB, host["physical_bytes"] // 2): return "owned_rss_limit"
    return None



def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pid', type=int)
    parser.add_argument('--preflight', action='store_true')
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--deadline', type=float, default=1800)
    parser.add_argument('--baseline-swap', type=int, help='Shared baseline for every launch in a bounded batch')
    args = parser.parse_args()
    if not args.preflight and (args.pid is None or args.pid <= 0): parser.error('--pid must be positive')
    if args.baseline_swap is not None and args.baseline_swap < 0: parser.error('--baseline-swap must be nonnegative')
    args.output.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    baseline = args.baseline_swap
    samples = args.output / 'resource-samples.jsonl'
    stop = args.output / 'resource-stop'
    while True:
        try:
            sample_started = time.monotonic()
            host = host_memory()
            if baseline is None: baseline = host['swap_used_bytes']
            if args.preflight:
                reason = pressure_reason(host, None, baseline, 0, args.deadline)
                (args.output / 'resource-preflight.json').write_text(json.dumps(host, indent=2) + '\n')
                if reason: stop.write_text(reason + '\n')
                return 1 if reason else 0
            owned = bounded_process_tree(args.pid)
            if not any(p['pid'] == args.pid for p in owned['processes']): return 0
            elapsed = time.monotonic() - started
            reason = pressure_reason(host, owned, baseline, elapsed, args.deadline)
            row = dict(host, elapsed_seconds=elapsed,
                       **{k: owned[k] for k in ('process_count', 'rss_kib', 'physical_footprint_bytes', 'ps_cpu_percent')})
            # Four bounded sysctl/ps calls have a combined eight-second ceiling.
            if time.monotonic() - sample_started > 10: reason = 'stale_telemetry'
            with samples.open('a') as stream: stream.write(json.dumps(row) + '\n')
        except Exception as error:
            reason = 'telemetry_failed_' + type(error).__name__
        if reason:
            stop.write_text(reason + '\n')
            return 1
        time.sleep(2)


if __name__ == '__main__':
    sys.exit(main())
