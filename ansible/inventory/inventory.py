#!/usr/bin/env python3
"""Dynamic Ansible inventory generated from config files.

Usage:
  ansible-playbook host-setup.yml -i inventory/inventory.py
  ansible-playbook guest-setup.yml -i inventory/inventory.py
"""

import glob
import json
import os
import subprocess
import sys

import yaml

REPO_ROOT = subprocess.check_output(
    ["git", "rev-parse", "--show-toplevel"],
    cwd=os.path.dirname(os.path.abspath(__file__)),
    text=True,
).strip()
CONFIG_DIR = os.path.join(REPO_ROOT, "config")
VMS_DIR = os.path.join(CONFIG_DIR, "vms")

def build_inventory():
    inventory = {
        "proxmox_hosts": {"hosts": []},
        "guest_vms": {"hosts": []},
        "_meta": {"hostvars": {}},
    }

    with open(os.path.join(CONFIG_DIR, "host.yml")) as f:
        host_config = yaml.safe_load(f)
    with open(os.path.join(CONFIG_DIR, "secrets.yml")) as f:
        secrets = yaml.safe_load(f)

    node = host_config["host"]["node"]
    inventory["proxmox_hosts"]["hosts"].append(node)
    inventory["_meta"]["hostvars"][node] = {
        "ansible_host": secrets["host_ip"],
        "ansible_user": "root",
        "ansible_python_interpreter": "/usr/bin/python3",
    }

    for config_file in sorted(glob.glob(os.path.join(VMS_DIR, "*.yml"))):
        if config_file.endswith(".example"):
            continue

        name = os.path.splitext(os.path.basename(config_file))[0]

        with open(config_file) as f:
            config = yaml.safe_load(f)

        vm = config.get("vm", {})
        network = vm.get("network", {})

        if "address" not in network:
            continue

        inventory["guest_vms"]["hosts"].append(name)
        inventory["_meta"]["hostvars"][name] = {
            "ansible_host": network["address"].split("/")[0],
            "ansible_user": vm.get("cloud_init", {}).get("username", "fedora"),
            "ansible_python_interpreter": "/usr/bin/python3",
        }

    return inventory

if __name__ == "__main__":
    if "--list" in sys.argv:
        print(json.dumps(build_inventory(), indent=2))
    elif "--host" in sys.argv:
        host = sys.argv[sys.argv.index("--host") + 1]
        inv = build_inventory()
        print(json.dumps(inv["_meta"]["hostvars"].get(host, {})))
    else:
        print(json.dumps(build_inventory(), indent=2))