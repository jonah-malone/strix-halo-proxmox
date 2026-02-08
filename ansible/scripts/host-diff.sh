#!/bin/bash
# Show what host-config setup would change on the Proxmox host.
# Part 1: SSH-based diff for things Ansible --check can't catch (boot params, PCI mappings)
# Part 2: Ansible --check --diff for file-based tasks (modprobe, modules, ROMs)
set -euo pipefail

REPO_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
CONFIG="$REPO_ROOT/config/infrastructure.yml"
INVENTORY="$REPO_ROOT/ansible/inventory/hosts.yml"

# --- Parse config and inventory into shell variables ---

eval "$(python3 "$REPO_ROOT/ansible/scripts/parse-config.py" "$CONFIG" "$INVENTORY")"

SSH_CMD="ssh -o ConnectTimeout=5 -o BatchMode=yes ${REMOTE_USER}@${REMOTE_HOST}"

echo "=========================================="
echo "HOST-CONFIG DIFF (${REMOTE_HOST})"
echo "=========================================="
echo ""

HAS_DRIFT=0

echo "--- BOOT PARAMETERS ---"

BOOTLOADER=$($SSH_CMD "proxmox-boot-tool status 2>/dev/null | grep -q 'grub' && echo 'grub' || echo 'systemd-boot'" 2>/dev/null)

if [[ "$BOOTLOADER" == "systemd-boot" ]]; then
  CURRENT_CMDLINE=$($SSH_CMD "cat /etc/kernel/cmdline" 2>/dev/null)
  echo "  bootloader: systemd-boot"
  echo "  current cmdline: $CURRENT_CMDLINE"
elif [[ "$BOOTLOADER" == "grub" ]]; then
  CURRENT_CMDLINE=$($SSH_CMD "grep '^GRUB_CMDLINE_LINUX_DEFAULT=' /etc/default/grub | sed 's/^GRUB_CMDLINE_LINUX_DEFAULT=\"//;s/\"$//'" 2>/dev/null)
  echo "  bootloader: GRUB"
  echo "  current cmdline: $CURRENT_CMDLINE"
else
  echo "  WARNING: could not detect bootloader"
  CURRENT_CMDLINE=""
fi

MISSING_PARAMS=()
while IFS= read -r param; do
  if [[ "$CURRENT_CMDLINE" == *"$param"* ]]; then
    echo "  ok: $param"
  else
    echo "  MISSING: $param  <-- would be appended"
    MISSING_PARAMS+=("$param")
    HAS_DRIFT=1
  fi
done <<< "$REQUIRED_PARAMS"

if [[ ${#MISSING_PARAMS[@]} -gt 0 ]]; then
  echo "  -> new cmdline would be: $CURRENT_CMDLINE ${MISSING_PARAMS[*]}"
fi
echo ""

echo "--- PCI RESOURCE MAPPINGS ---"
GPU_IOMMU=$($SSH_CMD "find /sys/kernel/iommu_groups/*/devices -name '$GPU_PCI_ID' 2>/dev/null | grep -oP 'iommu_groups/\K[0-9]+'" 2>/dev/null || echo "")
AUDIO_IOMMU=$($SSH_CMD "find /sys/kernel/iommu_groups/*/devices -name '$AUDIO_PCI_ID' 2>/dev/null | grep -oP 'iommu_groups/\K[0-9]+'" 2>/dev/null || echo "")

check_pci_mapping() {
  local name="$1" desired_id="$2" desired_path="$3" desired_iommu="$4"
  local desired_map="id=${desired_id},node=${NODE},path=${desired_path},iommugroup=${desired_iommu}"

  local current
  current=$($SSH_CMD "pvesh get /cluster/mapping/pci/$name --output-format json 2>/dev/null" 2>/dev/null || echo "")

  echo "  $name:"
  if [[ -z "$current" ]]; then
    echo "    MISSING  <-- would be created: $desired_map"
    HAS_DRIFT=1
  elif [[ "$current" == *"$desired_map"* ]]; then
    echo "    ok: $desired_map"
  else
    echo "    DRIFT  <-- current does not match desired"
    echo "    desired: $desired_map"
    HAS_DRIFT=1
  fi
}

if [[ -n "$GPU_IOMMU" ]]; then
  check_pci_mapping "$GPU_MAPPING" "$GPU_DEVICE_ID" "$GPU_PCI_ID" "$GPU_IOMMU"
else
  echo "  $GPU_MAPPING: WARNING: could not discover IOMMU group for $GPU_PCI_ID"
fi

if [[ -n "$AUDIO_IOMMU" ]]; then
  check_pci_mapping "$AUDIO_MAPPING" "$AUDIO_DEVICE_ID" "$AUDIO_PCI_ID" "$AUDIO_IOMMU"
else
  echo "  $AUDIO_MAPPING: WARNING: could not discover IOMMU group for $AUDIO_PCI_ID"
fi
echo ""

echo "--- ANSIBLE CHECK MODE (file-based tasks) ---"
echo ""

ansible-playbook \
  -i "$INVENTORY" \
  "$REPO_ROOT/ansible/site.yml" \
  --tags setup \
  --check --diff \
  "$@"

echo ""
echo "=========================================="
if [[ $HAS_DRIFT -eq 1 ]]; then
  echo "DRIFT DETECTED — run setup to converge"
else
  echo "NO DRIFT — host matches desired config"
fi
echo "=========================================="