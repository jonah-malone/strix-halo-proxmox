#!/usr/bin/env python3
"""Emit shell-quoted host drift inputs from the explicitly selected inventory."""
import ipaddress
import json
import os
import re
import shlex
import sys


def matching(pattern, value):
    if not re.fullmatch(pattern, value):
        raise ValueError
    return value


def drift_inputs(inventory, node):
    matching(r"[a-z][a-z0-9-]{0,62}", node)
    if inventory["proxmox_hosts"]["hosts"] != [node]:
        raise ValueError
    target = inventory["_meta"]["hostvars"][node]
    pin = "6.14.11-4-pve"
    if (target["target_node"] != node or target["architecture"] != "x86_64"
            or target["allow_changes"] is not True):
        raise ValueError
    host = target["host"]
    gpu, kernel = host["gpu"], host["kernel"]
    if host["node"] != node or kernel["pin_version"] != pin:
        raise ValueError
    ids = matching(r"[0-9a-f]{4}:[0-9a-f]{4},[0-9a-f]{4}:[0-9a-f]{4}", gpu["device_ids"]).split(",")
    bdf = r"[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}[.][0-7]"
    return {
        "REMOTE_HOST": str(ipaddress.IPv4Address(target["ansible_host"])),
        "REMOTE_USER": matching(r"[a-z_][a-z0-9_-]*", target["ansible_user"]),
        "NODE": node,
        "GPU_MAPPING": matching(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*", gpu["gpu_mapping"]),
        "AUDIO_MAPPING": matching(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*", gpu["audio_mapping"]),
        "GPU_PCI_ID": matching(bdf, gpu["pci_id"]),
        "AUDIO_PCI_ID": matching(bdf, gpu["audio_pci_id"]),
        "GPU_DEVICE_ID": ids[0],
        "AUDIO_DEVICE_ID": ids[1],
        "PIN_VERSION": pin,
        "REQUIRED_PARAMS": "\n".join(kernel["required_boot_params"]),
        "SINGLE_VALUED_PARAMS": "\n".join(kernel.get("single_valued_boot_params", ["iommu", "kvm-amd.avic"])),
        "BLOCKED_PACKAGES": "\n".join(kernel["blocked_packages"]),
    }


def main():
    try:
        values = drift_inputs(json.load(sys.stdin), os.environ.get("PVE_NODE", ""))
    except (KeyError, TypeError, ValueError):
        sys.exit("Host drift checks require complete inventory inputs for the selected Strix host.")
    for name, value in values.items():
        print(f"{name}={shlex.quote(value)}")


if __name__ == "__main__":
    main()
