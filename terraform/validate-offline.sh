#!/usr/bin/env bash
# Check the locked provider's plans without a PVE connection or persistent state.
set -euo pipefail
umask 077

[[ $# == 1 || $# == 2 ]] || {
    printf 'usage: validate-offline.sh PROVIDER_MIRROR [MODULE_DIR]\n' >&2
    exit 2
}
fixtures=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
module=$(realpath -e -- "${2:-$fixtures}")
mirror=$(realpath -e -- "$1")
[[ -d $mirror ]]
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
install -m 600 "$module/"{main.tf,providers.tf,.terraform.lock.hcl} "$work/"

# Only a pre-populated filesystem mirror is allowed. Never read the invoking
# environment's Terraform CLI overrides, Proxmox credentials, or home files.
mirror=${mirror//'${'/'$${'}
mirror=${mirror//'%{'/'%%{'}
printf 'provider_installation {\n  filesystem_mirror {\n    path = %s\n  }\n}\n' \
    "$(jq -n --arg mirror "$mirror" '$mirror')" > "$work/offline.tfrc"
tf() {
    env -i HOME="$work" PATH="$PATH" CHECKPOINT_DISABLE=1 TF_IN_AUTOMATION=1 \
        TF_CLI_CONFIG_FILE="$work/offline.tfrc" TF_VAR_pve_api_token='offline@pve!test=unused' \
        terraform -chdir="$work" "$@"
}
tf fmt -check -diff -no-color
tf init -input=false -lockfile=readonly -no-color
tf validate -no-color
tf providers schema -json > "$work/schema.json"

plan() {
    printf 'Checking %s: %s\n' "$1" "$2"
    if ! tf plan -input=false -refresh=false -no-color -var-file="$work/$1.tfvars" \
        -out="$work/check.plan" > "$work/plan.log"; then
        cat "$work/plan.log" >&2
        return 1
    fi
    tf show -json "$work/check.plan" > "$work/check.json"
}
assert_plan() {
    if ! jq -e "$@" "$work/check.json" >/dev/null; then
        printf 'Offline plan assertion failed.\n' >&2
        cat "$work/plan.log" >&2
        return 1
    fi
}

for kind in cpu gpu display; do
    # Even an edited example cannot direct this validation at a real PVE node
    # or image server. Reserved .invalid domains, no refresh, and never apply.
    example=$kind
    if [[ $kind == display ]]; then
        example=gpu
    fi
    awk -v kind="$kind" '
        /^[[:space:]]*endpoint[[:space:]]*=/ { print "  endpoint = \"https://proxmox.example.invalid:8006/\""; ++endpoint; next }
        /^[[:space:]]*image_url[[:space:]]*=/ { print "  image_url = \"https://images.example.invalid/image.qcow2\""; ++image; next }
        kind == "display" && /^[[:space:]]*gpu_passthrough[[:space:]]*=/ {
            print
            print "  physical_display = true"
            next
        }
        { print }
        END { if (endpoint != 1 || image != 1) exit 1 }
    ' "$fixtures/$example.tfvars.example" > "$work/$kind.tfvars"
    if [[ $kind == cpu ]]; then
        sed '/^[[:space:]]*gpu_passthrough[[:space:]]*=/a\  physical_display = true' "$work/cpu.tfvars" > "$work/invalid.tfvars"
        if tf plan -input=false -refresh=false -no-color -var-file="$work/invalid.tfvars" > "$work/invalid.log" 2>&1; then
            echo 'Physical display without GPU passthrough was accepted.' >&2
            exit 1
        fi
        grep -Fq 'physical_display requires gpu_passthrough' "$work/invalid.log" || { cat "$work/invalid.log" >&2; exit 1; }
    fi
    plan "$kind" "fresh creation"
    assert_plan '
        [.resource_changes[] | [.address, .change.actions]] | sort == [
            ["proxmox_download_file.image", ["create"]],
            ["proxmox_virtual_environment_vm.guest", ["create"]]
        ]
    '
    assert_plan --arg kind "$kind" '
        .variables.target.value as $target |
        (.resource_changes[] | select(.type == "proxmox_download_file").change.after |
            .content_type == "import" and .checksum_algorithm == "sha256" and
            .verify and (.overwrite_unmanaged | not) and (.overwrite | not)) and
        (.resource_changes[] | select(.type == "proxmox_virtual_environment_vm").change |
            .after.started == false and .after.on_boot == false and
            .after.reboot_after_update == false and
            .after.network_device[0].disconnected == true and
            .after.purge_on_destroy == false and .after.delete_unreferenced_disks_on_destroy == false and
            .after.serial_device[0].device == "socket" and
            all(.after.hostpci[]?; .rombar == true and .pcie == true) and
            .after_unknown.disk[0].import_from == true and
            (if $kind == "display" then [.after.vga[].type] == ["none"]
             else (.after.vga | length) == 0 end) and
            (if $kind == "cpu" then (.after.hostpci | length) == 0
             else
                 [.after.hostpci[] | [.device, .mapping, .rom_file, (.xvga // false)]] == [
                     ["hostpci0", $target.gpu_mapping, "vbios_1002_1586.bin", ($kind == "display")],
                     ["hostpci1", $target.audio_mapping, "AMDGopDriver.rom", false]
                 ]
             end))
    '

    # Simulate a successful image download first: fresh VM creation must
    # attach exactly that storage volume, not an unverified path or blank disk.
    jq -n --slurpfile plan "$work/check.json" --slurpfile schema "$work/schema.json" '
        "registry.terraform.io/bpg/proxmox" as $provider |
        $schema[0].provider_schemas[$provider].resource_schemas as $schemas |
        {
            version: 4, serial: 1, lineage: "offline-validation", outputs: {},
            resources: [$plan[0].resource_changes[] | {
                mode: "managed", type, name, provider: "provider[\"\($provider)\"]",
                instances: [{
                    schema_version: $schemas[.type].version,
                    sensitive_attributes: [.change.after_sensitive | paths(. == true) | map(
                        if type == "number" then {type: "index", value: {value: ., type: "number"}}
                        else {type: "get_attr", value: .} end
                    )],
                    attributes: (
                        .change.after | if has("content_type") then
                            .id = "\(.datastore_id):\(.content_type)/\(.file_name)" | .size = 131072
                        else
                            .id = (.vm_id | tostring) | .started = true |
                            .network_device[0] += {disconnected: false, mac_address: "02:00:00:00:00:01"} |
                            .mac_addresses = [.network_device[0].mac_address] |
                            .ipv4_addresses = [] | .ipv6_addresses = [] | .network_interface_names = [] |
                            .cpu[0] += {flags: [], units: 0} | .initialization[0].upgrade = false |
                            .disk[0].import_from = null
                        end
                    )
                }]
            }]
        }
    ' > "$work/connected.tfstate"
    jq '.resources |= map(select(.type == "proxmox_download_file"))' "$work/connected.tfstate" \
        > "$work/terraform.tfstate"
    plan "$kind" "import volume attachment"
    assert_plan --slurpfile current "$work/terraform.tfstate" '
        (.resource_changes[] | select(.type == "proxmox_virtual_environment_vm").change.after.disk[0].import_from) ==
        $current[0].resources[0].instances[0].attributes.id
    '

    # The stored state represents a running, operator-connected VM. Only the
    # two operator-owned runtime changes must be ignored on a subsequent plan.
    mv -- "$work/connected.tfstate" "$work/terraform.tfstate"
    plan "$kind" "running and connected"
    assert_plan 'all(.resource_changes[]; .change.actions == ["no-op"])'

    # Drift the synthetic state's managed fields; the plan must repair them
    # while retaining the running VM's power state and connected NIC.
    jq '(.resources[] | select(.type == "proxmox_virtual_environment_vm").instances[0].attributes) |= (
        .on_boot = true | .network_device[0].bridge = "vmbr91" | .network_device[0].vlan_id = 39
    )' "$work/terraform.tfstate" > "$work/drift.tfstate"
    mv -- "$work/drift.tfstate" "$work/terraform.tfstate"
    plan "$kind" "autostart, bridge and VLAN drift"
    assert_plan '
        .resource_changes[] | select(.type == "proxmox_virtual_environment_vm").change |
        .actions == ["update"] and .after.on_boot == false and .after.started == true and
        (.after.network_device[0] | .bridge == "vmbr0" and .disconnected == false and
            (.vlan_id == null or .vlan_id == 0))
    '
    rm -- "$work/terraform.tfstate"
done

qemu-img create -q -f qcow2 "$work/source.qcow2" 1M
xz -c -- "$work/source.qcow2" > "$work/source.qcow2.xz"
expected=$(sha512sum < "$work/source.qcow2.xz")
expanded=$(sha256sum < "$work/source.qcow2")
result=$("$fixtures/prepare-qcow2.sh" "$work/source.qcow2.xz" "${expected%% *}" "$work/prepared.qcow2")
[[ $result == "${expanded%% *}" ]]
cmp -- "$work/source.qcow2" "$work/prepared.qcow2"
qemu-img create -q -f qcow2 "$work/replacement.qcow2" 2M
xz -c -- "$work/replacement.qcow2" > "$work/replacement.qcow2.xz"
if "$fixtures/prepare-qcow2.sh" "$work/replacement.qcow2.xz" "$(printf '%064d' 0)" "$work/prepared.qcow2"; then
    printf 'expected an image checksum mismatch\n' >&2
    exit 1
fi
cmp -- "$work/source.qcow2" "$work/prepared.qcow2"
head -c -4 -- "$work/replacement.qcow2.xz" > "$work/truncated.qcow2.xz"
expected=$(sha256sum < "$work/truncated.qcow2.xz")
if "$fixtures/prepare-qcow2.sh" "$work/truncated.qcow2.xz" "${expected%% *}" "$work/prepared.qcow2"; then
    printf 'expected an XZ decompression failure\n' >&2
    exit 1
fi
cmp -- "$work/source.qcow2" "$work/prepared.qcow2"
printf 'Offline CPU, compute GPU and display GPU plans and atomic QCOW2 preparation passed.\n'
