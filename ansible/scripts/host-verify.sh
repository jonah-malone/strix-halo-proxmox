#!/bin/bash
set -euo pipefail

if [[ $# -ne 0 ]]; then
  echo "Usage: PVE_NODE=<node> $0" >&2
  echo "Run after booting the pinned default, before starting a GPU guest." >&2
  exit 2
fi

ANSIBLE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
export ANSIBLE_CONFIG="$ANSIBLE_DIR/ansible.cfg" ANSIBLE_HOST_KEY_CHECKING=True

exec ansible-playbook "$ANSIBLE_DIR/host-setup.yml" --tags verify
