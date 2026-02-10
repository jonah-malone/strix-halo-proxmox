# IAC for Proxmox on Strix Halo

### Overview

This repo bootstraps a fresh Proxmox installation on Strix Halo with **working iGPU passthrough**. It handles host configuration, guest initalization, and the fiddly little stuff that will implode your host if done incorrectly. 
It only took me two full re-installs of Proxmox to get right! 

This guide draws heavily from kyuz0's [Strix Halo Toolboxes](https://github.com/kyuz0) repositories and began with a fork of Paolo Mainardi's [Framework Desktop Ansible playbook](https://github.com/paolomainardi/framework-desktop-proxmox-iac/tree/main). 
I consider the Strix Halo Toolboxes a hard dependency - without them this repo can get you to a functioning VM with iGPU passthrough, but no further. Alternatively, you can modify configure-host-deps.sh #todo

### Prerequisites
- Proxmox VE installed on host
- BIOS 3.3 or newer *on Framework Desktop/Mainboard (other manufacturers may vary)*
- Secure Boot Disabled

##### Upgrade Host Firmware (if necessary)

This is specific to the Framework Desktop/Mainboard and may vary for other OEMs. I used `fwupdmgr` of which `udisks2` is a dependency. On the host, run:

```bash
apt install udisks2
apt install fwupd
fwupdmgr refresh --force
fwupdmgr get-updates
fwupdmgr update
```

If this doesn't work, you may have hit the same issue I did where `fwupdmgr` reported no available updates despite newer BIOS versions being availabile in their repository. It seems to be because of a bug, where `fwupd` checks `bios-vendor` instead of `system-manufacturer`. If you experience this, pull the updated BIOS directly with `wget` and run `fwupdmgr` directly:
```bash
  wget repourl.whatever
  mv "long-ass-name.cab" "short-name.cab"
  fwupdmgr install short-name.cab
  ```

##### Configure Terraform API User

Create a terraform user/token as shown below and add it to `/terraform/terraform.tfvars` in this repository. This is **not** "production-ready" RBAC; it is appropriate only in a homelab context.

```bash
  pveum user add terraform@pve                                                                                                                                                                           
  pveum user token add terraform@pve terraform-token --privsep=0                                                                                                                                         
  pveum aclmod / -user terraform@pve -role Administrator  
```

The token will only be displayed once, be sure to copy it for use in `terraform.tvars` in the following step. 

### Host Configuration

Begin by updating `/config/infrastructure.yml` to match your host. At a bare minimum, you'll need to change `host:ip` and `host:node` to align with the name/IP you specified during the initial proxmox install. **If you are blacklisting a specific PVE version**, be sure not to end it with a wildcard. This will match the base PVE metapackage - removing that would cascade to proxmox-ve itself.

Next, create a `hosts.yml` file in `ansible/inventory` and a `terraform.tfvars` file in `/terraform` - example files are provided in both locations. 

### Guest Configuration

### Limitations and Current State

- I haven't validated GRUB boot - my system uses systemd 

### FAQ

##### "How can I see the diff between an existing VM and the one this playbook would create?"

CD into `/terraform` and import your existing VM to terraform state `terraform import proxmox_virtual_environment_vm.fedora pve00/100`. You can then run `terraform plan` to see how the VM template in the repo compares. Note that if you modify the *existing VM* manually, you'll need to clear terraform state and re-import:

```bash
terraform state rm proxmox_virtual_environment_vm.fedora
terraform import proxmox_virtual_environment_vm.fedora pve00/100
```






