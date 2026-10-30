#!/usr/bin/env python3
"""Symbolicates the engine frames of a macOS crash report (.ips) with an official engine's saved dSYMs.

Usage: scripts/symbolicate-engine-crash.py <report.ips> <dist>/symbols [--all-threads]

For every image in the report that has a dSYM with the same UUID in the symbols folder (the framework, libEGL, …),
runs atos on that image's frames and prints the crashed thread (or every thread) with the names filled in. Images
without a matching dSYM keep what the report says. The dSYMs come from scripts/build-codec-cef.sh --official."""
import json
import subprocess
import sys
from pathlib import Path


def dsym_uuids(symbols):
    found = {}
    for dsym in Path(symbols).glob("*.dSYM"):
        out = subprocess.run(["dwarfdump", "--uuid", str(dsym)], check=True, capture_output=True, text=True).stdout
        for line in out.splitlines():   # UUID: 4C4C4465-… (arm64) <path to the DWARF file>
            parts = line.split(" ", 3)
            if len(parts) == 4 and parts[0] == "UUID:":
                found[parts[1].lower()] = parts[3]
    return found


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    report, symbols, all_threads = Path(sys.argv[1]), sys.argv[2], "--all-threads" in sys.argv
    header, body = report.read_text().split("\n", 1)
    data = json.loads(body)
    images = data["usedImages"]
    dwarf = dsym_uuids(symbols)
    threads = data["threads"] if all_threads else [data["threads"][data.get("faultingThread", 0)]]
    # One atos call per image: every frame of the printed threads in that image.
    wanted = {}
    for thread in threads:
        for frame in thread["frames"]:
            image = images[frame["imageIndex"]]
            if image.get("uuid", "").lower() in dwarf:
                wanted.setdefault(frame["imageIndex"], set()).add(frame["imageOffset"])
    # atos -i: each address's inline chain, innermost first, a blank line between addresses. A report that repeats an
    # address once per inlined frame gets the chain one name per frame; otherwise the frame shows the outermost
    # function with the inlined ones after it.
    names = {}
    for index, offsets in wanted.items():
        image, offsets = images[index], sorted(offsets)
        out = subprocess.run(["atos", "-i", "-arch", image.get("arch", "arm64"), "-o", dwarf[image["uuid"].lower()],
                              "-l", hex(image["base"])] + [hex(image["base"] + o) for o in offsets],
                             check=True, capture_output=True, text=True).stdout
        chains = [chain.splitlines() for chain in out.strip("\n").split("\n\n")]
        if len(chains) == len(offsets):
            names.update({(index, o): chain for o, chain in zip(offsets, chains)})
    print(f"{json.loads(header).get('name', report.name)}: {data['exception'].get('type')} {data['exception'].get('signal')}")
    print(f"dSYMs matched: {', '.join(sorted(images[i].get('name', '?') for i in wanted)) or 'none'}")
    for number, thread in enumerate(threads):
        crashed = " (crashed)" if thread.get("triggered") else ""
        print(f"\nThread {thread.get('id', number)}{crashed} {thread.get('name', '')}".rstrip())
        count, seen = {}, {}
        for frame in thread["frames"]:
            key = (frame["imageIndex"], frame["imageOffset"])
            count[key] = count.get(key, 0) + 1
        for depth, frame in enumerate(thread["frames"]):
            image, key = images[frame["imageIndex"]], (frame["imageIndex"], frame["imageOffset"])
            chain, name = names.get(key), None
            if chain and count[key] == len(chain):
                name = chain[seen.get(key, 0)]
            elif chain:
                name = chain[-1] + (f"  [inlined: {' ← '.join(c.split(' (in ')[0] for c in chain[:-1])}]" if len(chain) > 1 else "")
            seen[key] = seen.get(key, 0) + 1
            if name is None:
                name = frame.get("symbol", "?") + (f" + {frame['symbolLocation']}" if "symbolLocation" in frame else "")
            print(f"{depth:3} {image.get('name', '?')[:32]:32} 0x{frame['imageOffset']:x}  {name}")


if __name__ == "__main__":
    main()
