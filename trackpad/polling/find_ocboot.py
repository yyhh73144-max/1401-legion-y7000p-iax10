#!/usr/bin/env python3
"""通过 diskutil list -plist 动态定位 OCBOOT 分区挂载点，禁止硬编码盘号。"""

import argparse
import plistlib
import subprocess
import sys


def iter_volumes(node):
    if not isinstance(node, dict):
        return
    if "VolumeName" in node or "MountPoint" in node:
        yield node
    for key in ("Partitions", "APFSVolumes", "AllDisksAndPartitions"):
        children = node.get(key)
        if isinstance(children, list):
            for child in children:
                yield from iter_volumes(child)


def find_ocboot(label):
    proc = subprocess.run(
        ["diskutil", "list", "-plist"],
        capture_output=True,
        check=True,
    )
    data = plistlib.loads(proc.stdout)
    matches = []
    for vol in iter_volumes(data):
        if vol.get("VolumeName") == label:
            matches.append(
                {
                    "device": vol.get("DeviceIdentifier", ""),
                    "mount": vol.get("MountPoint", ""),
                    "size": vol.get("Size", 0),
                }
            )
    return matches


def main():
    parser = argparse.ArgumentParser(description="Dynamically locate OCBOOT mount point.")
    parser.add_argument("--label", default="OCBOOT", help="Volume label to locate (default: OCBOOT)")
    parser.add_argument("--device", action="store_true", help="Print device identifier instead of mount point")
    args = parser.parse_args()

    try:
        matches = find_ocboot(args.label)
    except (subprocess.CalledProcessError, plistlib.InvalidFileException, FileNotFoundError) as exc:
        print(f"error: failed to query diskutil: {exc}", file=sys.stderr)
        return 2

    if not matches:
        print(f"error: volume '{args.label}' not found via diskutil list -plist", file=sys.stderr)
        return 1

    if len(matches) > 1:
        desc = ", ".join(
            f"{m['device']}:{m['mount'] or '(unmounted)'}" for m in matches
        )
        print(
            f"error: multiple volumes named '{args.label}' found ({desc}); pass --efi explicitly",
            file=sys.stderr,
        )
        return 3

    entry = matches[0]
    if args.device:
        print(entry["device"])
        return 0

    mount_point = entry["mount"]
    if not mount_point:
        print(
            f"error: volume '{args.label}' ({entry['device']}) is not mounted; "
            f"mount it first or pass --efi <mount>",
            file=sys.stderr,
        )
        return 4

    print(mount_point)
    return 0


if __name__ == "__main__":
    sys.exit(main())
