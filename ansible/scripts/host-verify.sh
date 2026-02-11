#!/bin/bash
# Run verification checks against proxmox hosts
set -euo pipefail

REPO_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"

ansible-playbook \
  -i "$REPO_ROOT/ansible/inventory/hosts.yml" \
  "$REPO_ROOT/ansible/host-setup.yml" \
  --tags verify \
  "$@"