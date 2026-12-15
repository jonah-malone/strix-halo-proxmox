# Set up a Strix Halo Proxmox host and its first guests

Use this guide for a **fresh, standalone host**. You install Proxmox. Ansible configures the host, Terraform creates one stopped VM per state, and Ansible configures the guest after you verify its identity. You can stop after the first CPU or GPU guest. No cluster, shared storage, external secrets manager or hosted controller is required.

**GPU rule: one owner at a time.** Shut the guest down gracefully and wait for `stopped` before handing the GPU to another VM. A forced `qm stop` left the next guest reachable by SSH but unable to initialize the GPU. An orderly **host** reboot restored compute and video. Plan for downtime of every guest if recovery is needed.

## Before running anything

Run controller commands in Bash from the checkout root. Host commands run as root on Proxmox; guest commands run as the provisioned user inside the VM. Keep the same controller shell, or restore its paths and environment before resuming. Do not paste this document into a shell as one script.

Keep console and management access independent of the guests. Keep passwords, private keys, tokens, Terraform state and saved plans out of the checkout.

### Tested hardware and software example

| Component | What was exercised |
| --- | --- |
| Host | Framework Desktop, Ryzen AI Max+ 395, Radeon 8060S, BIOS 03.06. SVM and IOMMU enabled. No specific UMA menu setting established. |
| Installation | [PVE 9.2-1 ISO](https://enterprise.proxmox.com/iso/proxmox-ve_9.2-1.iso), UEFI GRUB, ext4/LVM. Bootstrap kernel `7.0.2-6-pve` → signed `6.14.11-4-pve`. Verify the [ISO signature](https://enterprise.proxmox.com/iso/proxmox-ve_9.2-1.iso.asc) with trusted vendor keys before writing media. |
| Guests | Fedora Cloud 44 x86-64, `6.19.10-300.fc44.x86_64`, OVMF/q35. Example sizes: CPU 4 vCPU, 4 GiB RAM, 32 GiB disk; GPU 8 vCPU, 32 GiB fixed RAM, 64 GiB disk. Neither Fedora nor these sizes are required. |
| Workloads | Rootless Podman Compose (Podman 5.8.1, `podman-compose` 1.5.0), RADV Vulkan inference and physical HDMI. This does not establish ROCm, game streaming, HDMI audio or USB input support. |

The pin is a compatibility decision, not a security recommendation. It prevents automatically moving to newer kernel fixes. Review advisories, restrict access, and evaluate replacement kernels on disposable hardware before changing the pin. The test does not establish that every newer kernel fails.

Install to a disk you have identified **by model, serial and capacity**, not just `nvme0n1`. Device numbering can change across boots. Select ext4 with LVM in the installer, set a stable management address and hostname, and verify console access before changing the boot configuration.

**Start on a disposable, isolated host.** The setup play changes host storage, kernel, initramfs, boot and PCI configuration. This guide does not cover existing-VM adoption, host migration or clusters. Use new Terraform state for each VM.

## 1. Prepare the host and controller

- Start with a fresh x86-64 Proxmox VE installation on Strix Halo, using **UEFI GRUB, ext4 on LVM, and LVM-thin guest storage**. Keep physical/out-of-band console and direct management access independent of the iGPU and guests. SVM and IOMMU must be available; some boards enable them without exposing firmware toggles. Verify availability of the signed `proxmox-kernel-6.14.11-4-pve-signed` package from your trusted PVE repository before proceeding. Do not start any GPU guest before booting and verifying **`6.14.11-4-pve`**.
- The ROM and mappings target the Strix GPU/audio pair `1002:1586` / `1002:1640` (for example Radeon 8060S). BDFs vary between machines. The host needs a usable ACPI VFCT table for the VBIOS extractor unless you already have a verified VBIOS for that host. No other GPU model is implied to work by changing the device IDs.
- Choose a guest bridge with only the network access your guests need. Verify that your image datastore allows `import`, that the VM datastore supports VM disks and EFI/cloud-init volumes, and that both have space. `local` and `local-lvm` in the examples are storage IDs, not directories.
- On the controller, install Bash, OpenSSH, Python 3, `ansible-core`, and Terraform 1.10 or later in the 1.x series. Use an SSH key, verify the host key independently at the console (for example `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`), and enroll the key for the exact address used by Ansible. Keep host key checking on, including for guests. For Terraform, use a management DNS name matching a trusted PVE certificate and a scoped API token for the required VM, storage and mappings. Never disable certificate or SSH host-key checks to get past a mismatch.

From the release root, use a fresh Bash session without inherited Ansible overrides, Terraform CLI flags or debug logging. Use a private directory for SSH settings and Terraform state. **Keep its path and state** until you have accounted for the VMs and their downloads. Stop on any unexpected error or target.

```bash
set +x
umask 077
run_root="${XDG_STATE_HOME:-$HOME/.local/state}/strix-halo"
install -d -m 700 "$run_root"
run=$(mktemp -d "$run_root/run.XXXXXXXX")
install -m 600 ansible/inventory/hosts.yml.example "$run/hosts.yml"
install -m 600 config/guest.yml.example "$run/cpu.yml"
install -m 600 config/guest.yml.example "$run/gpu.yml"
install -m 600 terraform/cpu.tfvars.example "$run/cpu.tfvars"
install -m 600 terraform/gpu.tfvars.example "$run/gpu.tfvars"
export ANSIBLE_CONFIG="$PWD/ansible/ansible.cfg" ANSIBLE_INVENTORY="$run/hosts.yml"
export ANSIBLE_HOST_KEY_CHECKING=True
```

Replace documentation values in the copies, not the examples. Keep exactly one entry under `proxmox_hosts`; its inventory name, `target_node` and `host.node` must match the host's short hostname. Set the management address/prefix/gateway, choose `host.apt_repository` (`enterprise` with entitlement or `no-subscription`), and list **all** desired `local` content types, including `import` when using `local` for downloads. The role sets exactly that list. Keep `host.network.manage` and `host.vlan_aware_bridge` false for this walkthrough. The separate isolated bridge is your responsibility; do not reuse a management bridge just because the example names it.

On the Proxmox console, inspect both the display and audio functions and their IOMMU group membership, not just their addresses:

```sh
lspci -Dnnk -d 1002:1586
lspci -Dnnk -d 1002:1640
find /sys/kernel/iommu_groups/ -type l -path '*/devices/*' -print
```

Put their full domain:bus:slot.function addresses in `host.gpu.pci_id` and `host.gpu.audio_pci_id`, respectively. `host.gpu.device_ids` is the comma-separated vendor/device pair, **not** the PCI class codes. Stop if the identities do not match or either IOMMU group includes an unrelated device. Pick distinct logical mapping names; copy the names (not the BDFs) into the GPU Terraform input. Retain the pin and review `host.kernel.required_boot_params` for your firmware and boot setup rather than copying an old machine's command line.

Local checks do not contact either host or guest:

```bash
ansible-inventory --graph
ansible-playbook --syntax-check ansible/host-setup.yml
ansible-playbook --syntax-check ansible/guest-setup.yml -e "guest_config=$run/cpu.yml"
terraform -chdir=terraform fmt -check
```

Provide controller SSH access to the guest and a trusted package source on the isolated network. For offline provisioning, make any additional packages and container images available inside that network. The host needs access to its PVE package repository, the approved firmware sources and the cloud image URL.

## 2. Configure and verify the host

Before changing the host, verify console access and make sure no guests will start on reboot. No ROM is bundled. The role extracts `vbios_1002_1586.bin` from the host and installs `AMDGopDriver.rom` under `/usr/share/kvm/`.

Ansible downloads [AMDGopDriver.rom from this repository’s public history](https://github.com/jonah-malone/strix-halo-proxmox/raw/3b902d3849a5f92930c7c7f956863a1768430a57/ansible/roles/host-config/files/AMDGopDriver.rom). For an offline install, put that same file in `ansible/roles/host-config/files/AMDGopDriver.rom` on the controller. Both paths use SHA-256 `1c2b9dc8bd931b98e0a0097b3169bff8e00636eb6c144a86be9873ebfd6e3331`. Confirm provenance and that you may obtain and use the GOP ROM. Do not substitute a ROM from another host or bypass the checksum.

To permit changes, set `allow_changes: true` in your inventory. Set `PVE_NODE` to the verified short hostname; it must match the inventory for both playbooks and the verification wrappers.

```bash
read -r -p 'Verified Proxmox short hostname: ' PVE_NODE
export PVE_NODE
ansible-playbook ansible/host-setup.yml --limit "$PVE_NODE"
```

On a fresh install, the first pass installs and pins `6.14.11-4-pve`. Leave all guests off. Check the boot handlers and generated GRUB default, then reboot with console access. Do not manually select a kernel: the default must work. The second pass creates PCI mappings using the pinned kernel's live IOMMU groups.

```bash
ansible "$PVE_NODE" -m ansible.builtin.command -a 'uname -r'
# Continue only on 6.14.11-4-pve, with the GPU idle and its groups checked again.
ansible-playbook ansible/host-setup.yml --limit "$PVE_NODE"
ansible/scripts/host-verify.sh
ansible/scripts/host-diff.sh
```

Verify the persistent pin, boot arguments, live IOMMU groups and PCI mappings. Require successful `gpu-warmup.service` on this boot, `amdgpu` on the idle display function, `vfio-pci` on audio, and no new PSP/SMU/TMR, VFIO or IOMMU failures in the kernel journal. Service ordering alone doesn't guarantee success. After mapping, rerun the same setup command and require zero changes.

**Why the warmup?** VFIO takes both PCI functions initially. The boot unit releases just the display function to host `amdgpu` for PSP/SMU/TMR initialization. QEMU takes the prepared device back through VFIO when you deliberately start the GPU guest. Blacklisting host `amdgpu` breaks this handoff. An older `6.17.4-2-pve` test crashed in `isp_genpd_remove_device`; do not use it as a fallback.

For a cold-start check, separately shut down the empty host and power it back on with physical recovery available. Repeat the idle verification without selecting a kernel manually. A software reboot does not establish cold-start behavior.

## 3. Create one fresh VM

Choose a Linux cloud image that boots under OVMF/q35 and supports Proxmox cloud-init. Use a standalone **x86-64 QCOW2** from an immutable trusted HTTPS URL reachable by Proxmox. Verify the image against authenticated upstream checksums and choose a VM disk at least as large as its virtual size. Guest provisioning needs SSH key login, sudo, Python 3 at the inventory interpreter path, and a working package manager. Optional rootless Compose also needs systemd and the runtime requirements below. Fedora Cloud is the tested example; other images such as an Ubuntu or Debian cloud image need their own package names and testing, especially for GPU passthrough.

For an XZ-compressed upstream artifact, prepare it outside the release first:

```bash
bash terraform/prepare-qcow2.sh "$compressed_image" "$published_digest" "$qcow2_output"
```

Set `compressed_image`, `published_digest` and `qcow2_output` to the local source path, authenticated SHA-256 or SHA-512 of that compressed file, and local output path. The helper needs Bash, standard Linux core utilities, `xz`, `qemu-img` and `jq`, plus room beside the output for a full decompressed copy. It checks for a standalone QCOW2 (no backing file or external data) and replaces the output atomically only after verification. Check architecture and virtual disk size separately. Publish the resulting uncompressed QCOW2 under a new immutable HTTPS URL, then use its URL and the printed **uncompressed** SHA-256 in `guest.image_url` and `guest.image_checksum`. Do not point Terraform directly at `.xz`, a mutable rolling URL, or an image with external dependencies.

Use the image's documented cloud user (for example `fedora` on Fedora Cloud or `ubuntu` on Ubuntu Cloud), or a username the image can create as a login-capable user with sudo. `clouduser` in the examples is illustrative; do not choose an existing system account.

Edit each selected `*.tfvars`: verify the TLS endpoint, node, isolated bridge, storage IDs, unused VM ID/name/IP, gateway/VLAN, and your actual **public** SSH key. Match the Terraform `guest.username` in both inventory `ansible_user` and `vm.cloud_init.username`, and match the guest address and cloud-init hostname to Terraform. CPU guests have no PCI mappings; GPU guests need both mappings and fixed RAM sized for the workload. Check for VM/container ID collisions and existing imports.

### Fedora Cloud example and GPU settings

The tested image was the [Fedora Cloud 44-1.7 x86-64 QCOW2](https://dl.fedoraproject.org/pub/fedora/linux/releases/44/Cloud/x86_64/images/Fedora-Cloud-Base-Generic-44-1.7.x86_64.qcow2). Verify the [signed CHECKSUM](https://dl.fedoraproject.org/pub/fedora/linux/releases/44/Cloud/x86_64/images/Fedora-Cloud-44-1.7-x86_64-CHECKSUM) with the independently trusted Fedora 44 key (`36F612DCF27F7D1A48A835E4DBFCF71C6D9F90A6`). Compare the full filename and digest. If upstream retires the image, use a trusted mirror of the same authenticated bytes or verify a different image separately.

For this Fedora example, replace the corresponding fields **inside** the `guest` object in your `.tfvars` copy, and update both inventory usernames to `fedora`:

```hcl
image_url      = "https://dl.fedoraproject.org/pub/fedora/linux/releases/44/Cloud/x86_64/images/Fedora-Cloud-Base-Generic-44-1.7.x86_64.qcow2"
image_checksum = "28680fe5b371a5a82ebf43a31926e086a168e59949d03969c5093e7071f90b7f"
username       = "fedora"
```

| Goal | `guest` settings | Expected hardware |
| --- | --- | --- |
| CPU only | `gpu_passthrough = false` | No PCI passthrough |
| GPU compute | `gpu_passthrough = true`; `physical_display` defaults to `false` | Both mapped functions, no primary GPU override |
| Physical display | `gpu_passthrough = true` and `physical_display = true` | `x-vga=1` on display only, virtual VGA disabled, serial retained |

Enabling physical output does not install a desktop environment. The physical monitor connects to the board. The virtual graphical console is not the output to watch. USB devices require separate configuration. Do not add arbitrary QEMU flags. Review the [GPU example](terraform/gpu.tfvars.example) and [CPU example](terraform/cpu.tfvars.example) separately: `vmbr0` is illustrative and often carries management traffic. Replace it before planning.

### Plan and apply

The following uses the CPU example. Repeat with `kind=gpu` and the GPU inputs to create a second VM using distinct paths. Never reset paths for an existing VM. This locks the `bpg/proxmox` provider to the shipped lock file (0.118.0).

```bash
kind=cpu
mkdir -m 700 "$run/$kind-data" "$run/$kind-workspaces"
tf() (
  export TF_DATA_DIR="$run/$kind-data" TF_WORKSPACE=default
  terraform -chdir=terraform "$@"
)
tf init -input=false -lockfile=readonly \
  -backend-config="path=$run/$kind.tfstate" \
  -backend-config="workspace_dir=$run/$kind-workspaces"
tf validate
```

Supply the token in memory, not in Git, `tfvars`, a command argument or a shell history entry. Keep Terraform logging off and restrict access to plans, state and backups.

```bash
read -rs -p 'Proxmox token (user@realm!tokenid=secret): ' TF_VAR_pve_api_token; printf '\n'
export TF_VAR_pve_api_token
tf plan -input=false -var-file="$run/$kind.tfvars" -out="$run/$kind.create.tfplan"
tf show "$run/$kind.create.tfplan"
```

Review the saved plan before authorizing apply. It should create only the intended checksum-verified import and one new VM, with no deletion, replacement or import into state. Require the intended node, stores, bridge and VLAN, `started=false`, `on_boot=false` and NIC disconnected. Verify CPU has no passed devices and GPU has exactly the two right mappings/ROMs. Recheck free IDs and target before applying only that plan:

```bash
tf apply -input=false "$run/$kind.create.tfplan"
unset TF_VAR_pve_api_token
```

**Before an offline first boot**, if the image would run cloud-init package upgrades, disable them on the stopped VM (`qm set VMID --ciupgrade 0` on the host, then `qm cloudinit update VMID`). Otherwise the package upgrade can fail and leave cloud-init incomplete, as it did for the Fedora example. The provider restricts this setting to `root@pam`; don't broaden the Terraform token. Patch from a trusted source before exposing the guest.

Set the seed once, before boot. Changing it later can change the cloud-init instance identity and regenerate SSH host keys. Check `qm cloudinit dump VMID user` locally for unintended package upgrades, without posting the seed or recording secrets.

In Proxmox inspect the actual VM and pending config: stopped, Start at boot off, `net0` showing Link down (`link_down=1`) on the isolated bridge. Before first boot, verify the bridge, VLAN, MAC and firewall settings, then clear **Disconnect** on that NIC when ready to give the guest network access. Before manually starting the GPU VM, verify that no other guest owns the iGPU and that the idle host checks pass. Leave autostart off.

Terraform ignores post-create power and NIC link state, **not** bridge, VLAN or autostart. It does not automatically reboot on configuration updates. After starting and connecting the guest, check `tf plan -input=false -detailed-exitcode -var-file="$run/$kind.tfvars"` with the token supplied again. Exit 0 means no changes, 2 means changes, 1 means error. Inspect unexpected drift rather than applying it. Unset the token after each Terraform work window.

## 4. Configure one guest at a time

Each guest has a serial socket. From a trusted host console, attach with `qm terminal VMID` immediately after starting the guest. If the image emits cloud-init SSH host keys there, use the ED25519 key or compare its SHA-256 fingerprint before enrolling the guest. If you miss it, use an independent trusted path such as a read-only inspection of the stopped guest disk. Never trust an unauthenticated network scan alone. Repeat enrollment after VM recreation.

Check `cloud-init status --wait --long` in the guest. Some Proxmox versions generate the deprecated string `user` field; the tested Fedora image could report status 2 for that deprecation alone. Review the diagnostics instead of ignoring warnings or failures. Use a UTF-8 controller locale for Ansible.

Wait for cloud-init to finish and verify the expected hostname, address and architecture. Edit the selected guest YAML under `guest:`; this is separate from the Terraform `guest` input. Restrict file permissions if it contains sensitive data. Limit the play to exactly one inventory entry:

```bash
read -r -p 'Guest inventory name: ' guest_alias
ansible-playbook ansible/guest-setup.yml --limit "$guest_alias" \
  -e "guest_config=$run/$kind.yml"
```

Check that exactly the intended guest ran, then repeat with unchanged inputs and expect `changed=0` and no failures. Packages, user commands, SMB mounts and Compose stacks are optional. Use the guest's own package names and refresh its package index if needed. The Proxmox kernel pin applies to the **host**, not the VM.

### Optional: verify rootless Compose with a loopback HTTP stack

The guest needs rootless Podman and `podman-compose` (available as `/usr/bin/podman-compose`), subordinate UID and GID ranges for the cloud-init user, and systemd with a working user manager. The role enables lingering for that user. The smoke check uses `curl` in the guest and needs the fixture image available via the registry or in the user's local Podman image store.

On the controller, copy the fixture to a directory outside the checkout:

```bash
install -d -m 700 "$run/compose/acceptance"
install -m 600 compose/acceptance.yml.example "$run/compose/acceptance/compose.yml"
printf '%s\n' "$run/compose"
```

In `$run/cpu.yml`, set `compose_dir` to the literal absolute **controller** path printed above (YAML does not expand `$run`). The `packages` list below uses Fedora package names; adapt it to your image.

```yaml
guest:
  packages: [podman, podman-compose, curl]
  compose_dir: /absolute/path/to/compose
  compose_stacks:
    - name: acceptance
```

Use `kind=cpu` and run the guest play from this section with `guest_alias` set to the CPU guest. Then, **in the guest as the cloud-init user** (not root), check the service and its real HTTP response:

```bash
systemctl --user is-active compose-acceptance.service
curl -q --noproxy '*' --retry 5 --retry-connrefused --max-time 5 -fsS http://127.0.0.1:18080/
```

Expect the nginx welcome page. Repeat the guest play with no changes and expect `changed=0` and the same response. To check whether the unit restarted, compare `systemctl --user show -p InvocationID --value compose-acceptance.service` before and after the play; it should stay the same on an unchanged run.

For an update, copy `compose/acceptance.conf.example` to `$run/compose/acceptance/acceptance.conf` on the controller. Under `services.web` in `$run/compose/acceptance/compose.yml`, add this alongside `ports`:

```yaml
    volumes:
      - './acceptance.conf:/etc/nginx/conf.d/default.conf:ro,Z'
```

Run the play again. The unit restarts, and the same `curl` command should now return `hello from the updated Compose stack`. Repeat unchanged and expect `changed=0` and the updated response. To remove the update, remove the `volumes` entry and delete `acceptance.conf` from the controller stack directory. Run the play again: the welcome page should return, and `$HOME/.config/compose/acceptance/acceptance.conf` should no longer exist in the guest. Repeat once more unchanged.

For other stacks, give each `guest.compose_stacks` entry a unique `name`: start with a lowercase letter or digit and use only lowercase letters, digits, `_` and `-`. Put `compose.yml` and any needed relative files in `<compose_dir>/<name>/`. Use a dedicated controller source directory for each guest. The role deploys those files under `$HOME/.config/compose/<name>/` and manages `compose-<name>.service` as a user unit. Express configuration in Compose files, not additional keys in `guest.compose_stacks`. Keep writable application data outside the deployed configuration, for example in named volumes. Removing a source file removes its deployed copy, not unrelated guest files. Removing a stack name from the list does not tear down that stack.

### GPU: prove compute, not just a visible PCI device

Check that your guest kernel provides `amdgpu` for the passed-through device, along with matching AMD firmware, a Vulkan loader, the Mesa RADV driver and diagnostic tools. For the Fedora Cloud example, the image had `kernel-modules-core` but needed the exact `kernel-modules-<guest uname -r>` package for `amdgpu`, plus `amd-gpu-firmware`, `mesa-vulkan-drivers`, `vulkan-tools` and `pciutils`. Put the appropriate packages for your image in `guest.packages`. Do not use the Proxmox kernel version or modules from a different guest kernel.

After the guest play, verify `amdgpu` binding, a usable Strix render node, and hardware Vulkan (RADV, not a software device). Load the module with sudo if it is not already bound; run `vulkaninfo` as the guest workload user.

```sh
modinfo -n amdgpu
sudo modprobe amdgpu  # only if the module isn't already loaded
lspci -nnk -d 1002:1586
ls -l /dev/dri/renderD*
vulkaninfo --summary
```

### GPU: verify physical video

For `physical_display = true`, inspect `qm config VMID` on Proxmox. Expect `x-vga=1` on the display function, **not** the audio function, and `vga: none` or `vga: memory=16,type=none`. Keep `serial0: socket`. With the monitor connected, check from the guest:

```bash
for port in /sys/class/drm/card*-HDMI-*; do
  [ -f "$port/status" ] || continue
  printf '%s: ' "$port"
  cat "$port/status" "$port/enabled"
done
sudo journalctl -b -k | grep -Ei 'amdgpu|frame buffer|HDMI'
```

Look for `connected`, `enabled` and the AMD framebuffer. Verify the actual picture: on an unused VT, `sudo systemctl start getty@tty2` then `sudo chvt 2` should show the guest login on HDMI. Do not switch a VT in use. A working render node alone does not prove scanout.

For a graphical check, run a DRM compositor on a free local logind seat as a normal user. Verify a visible window and hardware rendering on the connected monitor. An SSH session alone is not an active local seat.

The primary-GPU and virtual VGA settings produced a Fedora login over physical HDMI at 1920×1080. An independent guest with the same primary-GPU settings ran Weston 15 and foot at 1080p60. The HDMI vendor-infoframe warning `-22` occurred even with a working picture. A PSP timeout followed by failed driver initialization and no render node is a different failure.

### GPU: run a small Vulkan inference test

Use the unprivileged guest workload account with access to the Strix render node. Use appropriate group membership and a new login rather than world-writable device permissions. The tested example used Mesa 26.0.3, the [llama.cpp b13171 Linux x86-64 Vulkan build](https://github.com/ggml-org/llama.cpp/releases/download/b13171/llama-b13171-bin-ubuntu-vulkan-x64.tar.gz) (SHA-256 `40233e459624654c2d05cc4e43df51c3072be4ac255e3d83e69380fe1a2708b0`), and the [TinyStories 15M Q4_0 GGUF](https://huggingface.co/ggml-org/models/resolve/499bc8821c6b12b4e53c5bffcb21ec206f212d81/tinyllamas/stories15M-q4_0.gguf) (SHA-256 `66967fbece6dbe97886593fdbb73589584927e29119ec31f08090732d1861739`). Verify the files before extracting or running them. The archive name says Ubuntu, but this build was tested on Fedora 44; check the Vulkan loader, C/C++ runtime, OpenSSL 3 and OpenMP libraries on your guest.

Keep the full unpacked runtime and set `model` to the absolute path to the verified GGUF. Run the following in Bash from the directory containing `llama-b13171`:

```bash
runtime="$(realpath ./llama-b13171)"
export LD_LIBRARY_PATH="$runtime" VK_LOADER_DRIVERS_SELECT='*radeon*'
vulkaninfo --summary
"$runtime/llama-server" --list-devices
# Continue only if Vulkan0 is the Strix/RADV device and 18081 is unused.
"$runtime/llama-server" --host 127.0.0.1 --port 18081 --device Vulkan0 \
  --n-gpu-layers 999 --ctx-size 512 --parallel 1 --log-verbosity 4 \
  --model "$model"
```

From another shell in that guest, wait for `curl -q --noproxy '*' -fsS http://127.0.0.1:18081/health`, then issue:

```bash
curl -q --noproxy '*' -fsS --max-time 45 -H 'Content-Type: application/json' \
  -d '{"prompt":"The next number after four is","n_predict":24,"temperature":0,"cache_prompt":false}' \
  http://127.0.0.1:18081/completion
```

Check for generated tokens and nonzero GPU layer offload. To confirm actual GPU work, inspect `/proc/<inference-pid>/fdinfo/*` during a longer generation for the Strix PCI function and rising `drm-engine-gfx` or `drm-engine-compute` counters. Seeing the PCI device, a render node or an HTTP response alone does not establish GPU inference.

## 5. Handoff and recovery

On the **host**, identify the running guest by name and ID in `qm list`. Stop its workload and use the OS shutdown action. Alternatively, after checking the ID:

```bash
read -r -p 'Verified running GPU VM ID: ' vmid
qm shutdown "$vmid" --timeout 120 --forceStop 0 && qm status "$vmid"
```

If shutdown times out or the status is not `stopped`, **stop the procedure**. Never escalate automatically. Check that no guest owns the GPU before starting the next one. The boot warmup check is for an idle, freshly booted host; do not rerun initialization or force a driver rebind between guests. After handoff, verify the new guest's driver and actual workload, not just `qm status`.

A forced stop caused an AMD PSP ring timeout on the next guest boot, with no render node. If that happens, save the host and guest kernel journals, gracefully stop the affected guest, and plan an orderly host reboot with console access. Recheck the host kernel and warmup before starting one guest. This recovered the tested machine without a power cycle.

## 6. Remove a disposable test VM

Keep the original backend, run directory and VM inputs. Confirm independent backups for anything you need to retain. Disconnect only the selected guest's NIC, gracefully shut it down and verify it is stopped. Use the same `kind`, `tf` function and token setup from section 3. If you cannot prove which state owns the disks, stop.

```bash
tf plan -destroy -input=false -var-file="$run/$kind.tfvars" -out="$run/$kind.destroy.tfplan"
tf show "$run/$kind.destroy.tfplan"
```

Review the node, VM ID, attached disks and exact downloaded image. Verify no other guest, template or backing chain needs the image. Apply only the reviewed plan with `tf apply -input=false "$run/$kind.destroy.tfplan"`. Image deletion may require storage permissions such as `Datastore.Allocate`; if your token lacks them, work with the storage administrator rather than broadening the provisioning token or editing state to hide an import.

Check `tf state list`, verify the VM and import are absent on the host, and unset `TF_VAR_pve_api_token`. Retire the run directory only after accounting for its resources. Independently verify and re-enroll guest host keys if you create a replacement.

## Troubleshooting

| Symptom | What to check before retrying |
| --- | --- |
| Wrong target, SSH key or TLS failure | Verify the physical host/VM, IP, DNS SAN, trust chain and independent fingerprints. Don't accept a changed guest key until you can account for its replacement. |
| Wrong kernel after reboot, or lost SSH | Stop and use the independent console. Inspect the signed package, initramfs, persistent pin and generated GRUB entry. Recover the verified pinned boot and known-good network config; don't experiment with kernels or purge boot entries. |
| Warmup failed, device still busy or no guest render node | Keep the GPU VM stopped. Verify BIOS IOMMU, full PCI identities/groups, exclusive ownership, checked ROMs and current-boot journal. Don't manually rebind the GPU or blacklist host `amdgpu`. Use the recovery sequence in section 5. |
| Failed download or stale state | Check that PVE can reach the trusted HTTPS image, its checksum matches, `import` is supported, storage has space, and IDs and import filenames are unused. Stop on partial/ambiguous ownership or unexpected Terraform replacement; don't delete volumes or edit state to make a plan pass. |
| No guest SSH or Compose HTTP | Inspect the guest link and cloud-init from the console. As the cloud-init user, check rootless Podman, the user systemd manager, image availability and `journalctl --user -u compose-acceptance.service`. Check the fixture inside the guest on `127.0.0.1:18080`. |
