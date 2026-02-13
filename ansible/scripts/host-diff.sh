#!/bin/bash
set -euo pipefail

REPO_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
CONFIG="$REPO_ROOT/config/host.yml"
INVENTORY="$REPO_ROOT/ansible/inventory/inventory.py"

VERBOSE=0
PASSTHROUGH_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --verbose|-v) VERBOSE=1 ;;
    *) PASSTHROUGH_ARGS+=("$arg") ;;
  esac
done

eval "$(python3 "$REPO_ROOT/ansible/scripts/parse-config.py" "$CONFIG" "$REPO_ROOT/config/secrets.yml")"

SSH_CMD="ssh -o ConnectTimeout=5 -o BatchMode=yes ${REMOTE_USER}@${REMOTE_HOST}"

if ! $SSH_CMD true 2>/dev/null; then
  echo "ERROR: Cannot connect to ${REMOTE_USER}@${REMOTE_HOST}"
  echo "Check that the host is reachable and SSH keys are configured."
  exit 1
fi

echo "=========================================="
echo "HOST-CONFIG DIFF (${REMOTE_HOST})"
echo "=========================================="
echo ""

HAS_DRIFT=0

echo "--- BOOT PARAMETERS ---"

BOOTLOADER=$($SSH_CMD "dpkg -l grub-efi-amd64 grub-pc 2>/dev/null | grep -q '^ii' && echo 'grub' || echo 'systemd-boot'" 2>/dev/null)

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

echo "--- KERNEL PINNING ---"
CURRENT_PIN=$($SSH_CMD "proxmox-boot-tool kernel list | grep -A1 'Pinned kernel:' | tail -1" 2>/dev/null || echo "")
CURRENT_PIN=$(echo "$CURRENT_PIN" | tr -d '[:space:]')

if [[ -z "$CURRENT_PIN" ]]; then
  echo "  WARNING: no kernel pinned"
  HAS_DRIFT=1
elif [[ "$CURRENT_PIN" == "$PIN_VERSION" ]]; then
  echo "  ok: pinned to $PIN_VERSION"
else
  echo "  DRIFT: pinned to $CURRENT_PIN, expected $PIN_VERSION"
  HAS_DRIFT=1
fi

while IFS= read -r pattern; do
  [[ -z "$pattern" ]] && continue
  installed=$($SSH_CMD "dpkg -l '$pattern' 2>/dev/null | awk '/^ii/ {print \$2}'" 2>/dev/null || echo "")
  if [[ -n "$installed" ]]; then
    while IFS= read -r pkg; do
      echo "  BLOCKED: $pkg installed  <-- would be removed"
      HAS_DRIFT=1
    done <<< "$installed"
  else
    echo "  ok: no packages matching $pattern"
  fi
done <<< "$BLOCKED_PACKAGES"
echo ""

echo "--- PCI RESOURCE MAPPINGS ---"
GPU_IOMMU=$($SSH_CMD "find /sys/kernel/iommu_groups/*/devices -name '$GPU_PCI_ID' 2>/dev/null | grep -oP 'iommu_groups/\K[0-9]+'" 2>/dev/null || echo "")
AUDIO_IOMMU=$($SSH_CMD "find /sys/kernel/iommu_groups/*/devices -name '$AUDIO_PCI_ID' 2>/dev/null | grep -oP 'iommu_groups/\K[0-9]+'" 2>/dev/null || echo "")
GPU_SUBSYSTEM=$($SSH_CMD "cat /sys/bus/pci/devices/$GPU_PCI_ID/subsystem_vendor /sys/bus/pci/devices/$GPU_PCI_ID/subsystem_device | sed 's/0x//' | paste -sd ':'" 2>/dev/null || echo "")
AUDIO_SUBSYSTEM=$($SSH_CMD "cat /sys/bus/pci/devices/$AUDIO_PCI_ID/subsystem_vendor /sys/bus/pci/devices/$AUDIO_PCI_ID/subsystem_device | sed 's/0x//' | paste -sd ':'" 2>/dev/null || echo "")

check_pci_mapping() {
  local name="$1" desired_id="$2" desired_path="$3" desired_iommu="$4" desired_subsystem="$5"
  local desired_map="id=${desired_id},node=${NODE},path=${desired_path},iommugroup=${desired_iommu},subsystem-id=${desired_subsystem}"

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
  check_pci_mapping "$GPU_MAPPING" "$GPU_DEVICE_ID" "$GPU_PCI_ID" "$GPU_IOMMU" "$GPU_SUBSYSTEM"
else
  echo "  $GPU_MAPPING: WARNING: could not discover IOMMU group for $GPU_PCI_ID"
fi

if [[ -n "$AUDIO_IOMMU" ]]; then
  check_pci_mapping "$AUDIO_MAPPING" "$AUDIO_DEVICE_ID" "$AUDIO_PCI_ID" "$AUDIO_IOMMU" "$AUDIO_SUBSYSTEM"
else
  echo "  $AUDIO_MAPPING: WARNING: could not discover IOMMU group for $AUDIO_PCI_ID"
fi
echo ""

if [[ $VERBOSE -eq 1 ]]; then
  echo "--- ANSIBLE CHECK MODE (file-based tasks) ---"
  echo ""

  ansible-playbook \
    -i "$INVENTORY" \
    "$REPO_ROOT/ansible/host-setup.yml" \
    --tags setup \
    --check --diff \
    "${PASSTHROUGH_ARGS[@]}"

  echo ""
fi

echo "=========================================="
if [[ $HAS_DRIFT -eq 1 ]]; then
  echo "DRIFT DETECTED — run setup to converge"
else
  echo "NO DRIFT — host matches desired config"
fi
echo "=========================================="