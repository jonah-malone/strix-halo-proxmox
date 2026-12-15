#!/bin/bash
set -euo pipefail

ANSIBLE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
export ANSIBLE_CONFIG="$ANSIBLE_DIR/ansible.cfg" ANSIBLE_HOST_KEY_CHECKING=True

VERBOSE=0
case "${1:-}" in
  "") ;;
  --verbose|-v) VERBOSE=1; shift ;;
esac
if [[ $# -ne 0 ]]; then
  echo "Usage: PVE_NODE=<node> $0 [--verbose]" >&2
  exit 2
fi

inputs="$(ansible-inventory --list | python3 "$ANSIBLE_DIR/scripts/parse-config.py")"
eval "$inputs"

ssh_host() {
  ssh -o ConnectTimeout=5 -o BatchMode=yes -o StrictHostKeyChecking=yes \
    -- "$REMOTE_USER@$REMOTE_HOST" "$@"
}

if [[ "$(ssh_host 'hostname -s')" != "$NODE" ]]; then
  echo "Cannot confirm the selected host's identity through SSH." >&2
  exit 1
fi

echo "=========================================="
echo "HOST-CONFIG DIFF (${REMOTE_HOST})"
echo "=========================================="
echo ""

HAS_DRIFT=0

echo "--- BOOT PARAMETERS ---"

BOOTLOADER=$(ssh_host "dpkg -l grub-efi-amd64 grub-pc 2>/dev/null | grep -q '^ii' && echo 'grub' || echo 'systemd-boot'")

if [[ "$BOOTLOADER" == "systemd-boot" ]]; then
  CURRENT_CMDLINE=$(ssh_host "cat /etc/kernel/cmdline" 2>/dev/null || true)
  echo "  bootloader: systemd-boot"
  echo "  current cmdline: $CURRENT_CMDLINE"
elif [[ "$BOOTLOADER" == "grub" ]]; then
  CURRENT_CMDLINE=$(ssh_host "grep '^GRUB_CMDLINE_LINUX_DEFAULT=' /etc/default/grub | sed 's/^GRUB_CMDLINE_LINUX_DEFAULT=\"//;s/\"$//'" 2>/dev/null || true)
  echo "  bootloader: GRUB"
  echo "  current cmdline: $CURRENT_CMDLINE"
else
  echo "  WARNING: could not detect bootloader"
  HAS_DRIFT=1
  CURRENT_CMDLINE=""
fi

BOOT_TOKENS=()
if [[ -n "$CURRENT_CMDLINE" ]]; then
  read -r -a BOOT_TOKENS <<< "$CURRENT_CMDLINE"
fi

# Setup drops stale single-valued tokens (including duplicates), keeps
# additive tokens and then appends missing required values in order.
DESIRED=()
for token in "${BOOT_TOKENS[@]}"; do
  key="${token%%=*}"
  if grep -qxF -- "$key" <<< "$SINGLE_VALUED_PARAMS"; then
    grep -qxF -- "$token" <<< "$REQUIRED_PARAMS" || continue
    printf '%s\n' "${DESIRED[@]}" | grep -qxF -- "$token" && continue
  fi
  DESIRED+=("$token")
done
while IFS= read -r token; do
  [[ -z "$token" ]] && continue
  if ! printf '%s\n' "${DESIRED[@]}" | grep -qxF -- "$token"; then
    DESIRED+=("$token")
  fi
done <<< "$REQUIRED_PARAMS"

if [[ "${BOOT_TOKENS[*]}" != "${DESIRED[*]}" ]]; then
  echo "  DRIFT: managed cmdline would become: ${DESIRED[*]}"
  HAS_DRIFT=1
else
  echo "  ok: required boot tokens already configured"
fi
echo ""

echo "--- KERNEL PINNING ---"
CURRENT_PIN=$(ssh_host "proxmox-boot-tool kernel list | grep -A1 'Pinned kernel:' | tail -1" 2>/dev/null || echo "")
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

if [[ "$BOOTLOADER" == "grub" ]]; then
  GRUB_PIN=$(ssh_host "cat /etc/default/grub.d/99-pinned-kernel.cfg" 2>/dev/null || true)
  if [[ "$GRUB_PIN" == *"GRUB_TOP_LEVEL=\"/boot/vmlinuz-$PIN_VERSION\""* && "$GRUB_PIN" == *"GRUB_DEFAULT=0"* ]]; then
    echo "  ok: GRUB defaults to $PIN_VERSION"
  else
    echo "  DRIFT: GRUB default does not select $PIN_VERSION"
    HAS_DRIFT=1
  fi
fi

KERNEL_POLICY=$(ssh_host "cat /etc/apt/preferences.d/proxmox-kernel-blocked" 2>/dev/null || true)
while IFS= read -r pattern; do
  [[ -z "$pattern" ]] && continue
  expected_policy="Package: $pattern"$'\nPin: version *\nPin-Priority: -1'
  if [[ "$KERNEL_POLICY" == *"$expected_policy"* ]]; then
    echo "  ok: upgrades blocked for $pattern (installed recovery kernels retained)"
  else
    echo "  DRIFT: missing upgrade block for $pattern"
    HAS_DRIFT=1
  fi
done <<< "$BLOCKED_PACKAGES"
echo ""

echo "--- PCI RESOURCE MAPPINGS ---"
GPU_IOMMU=$(ssh_host "find /sys/kernel/iommu_groups/*/devices -name '$GPU_PCI_ID' 2>/dev/null | grep -oP 'iommu_groups/\K[0-9]+'" 2>/dev/null || echo "")
AUDIO_IOMMU=$(ssh_host "find /sys/kernel/iommu_groups/*/devices -name '$AUDIO_PCI_ID' 2>/dev/null | grep -oP 'iommu_groups/\K[0-9]+'" 2>/dev/null || echo "")
GPU_SUBSYSTEM=$(ssh_host "cat /sys/bus/pci/devices/$GPU_PCI_ID/subsystem_vendor /sys/bus/pci/devices/$GPU_PCI_ID/subsystem_device | sed 's/0x//' | paste -sd ':'" 2>/dev/null || echo "")
AUDIO_SUBSYSTEM=$(ssh_host "cat /sys/bus/pci/devices/$AUDIO_PCI_ID/subsystem_vendor /sys/bus/pci/devices/$AUDIO_PCI_ID/subsystem_device | sed 's/0x//' | paste -sd ':'" 2>/dev/null || echo "")

check_pci_mapping() {
  local name="$1" desired_id="$2" desired_path="$3" desired_iommu="$4" desired_subsystem="$5"
  local desired_map="id=${desired_id},node=${NODE},path=${desired_path},iommugroup=${desired_iommu},subsystem-id=${desired_subsystem}"

  local current
  current=$(ssh_host "pvesh get /cluster/mapping/pci/$name --output-format json 2>/dev/null" 2>/dev/null || echo "")
  local comparison=""
  if [[ -n "$current" ]]; then
    comparison=$(python3 "$ANSIBLE_DIR/scripts/compare-pci-map.py" "$desired_map" <<< "$current")
  fi

  echo "  $name:"
  if [[ -z "$current" ]]; then
    echo "    MISSING  <-- would be created: $desired_map"
    HAS_DRIFT=1
  elif [[ "$comparison" == "match" ]]; then
    echo "    ok: $desired_map"
  else
    echo "    DRIFT  <-- current does not match desired"
    echo "    desired: $desired_map"
    echo "    current: $current"
    HAS_DRIFT=1
  fi
}

if [[ -n "$GPU_IOMMU" ]]; then
  check_pci_mapping "$GPU_MAPPING" "$GPU_DEVICE_ID" "$GPU_PCI_ID" "$GPU_IOMMU" "$GPU_SUBSYSTEM"
else
  echo "  $GPU_MAPPING: WARNING: could not discover IOMMU group for $GPU_PCI_ID"
  HAS_DRIFT=1
fi

if [[ -n "$AUDIO_IOMMU" ]]; then
  check_pci_mapping "$AUDIO_MAPPING" "$AUDIO_DEVICE_ID" "$AUDIO_PCI_ID" "$AUDIO_IOMMU" "$AUDIO_SUBSYSTEM"
else
  echo "  $AUDIO_MAPPING: WARNING: could not discover IOMMU group for $AUDIO_PCI_ID"
  HAS_DRIFT=1
fi
echo ""

if [[ $VERBOSE -eq 1 ]]; then
  echo "--- ANSIBLE CHECK MODE (file-based tasks) ---"
  echo ""

  ansible-playbook \
    "$ANSIBLE_DIR/host-setup.yml" \
    --tags setup --check --diff

  echo ""
fi

echo "=========================================="
if [[ $HAS_DRIFT -eq 1 ]]; then
  echo "DRIFT DETECTED — run setup to converge"
else
  echo "NO DRIFT — host matches desired config"
fi
echo "=========================================="
exit "$HAS_DRIFT"