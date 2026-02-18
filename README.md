This repo bootstraps a fresh Proxmox installation on Strix Halo with **working iGPU passthrough**. It handles host configuration, guest initialization, and the fiddly little stuff that will implode your host if done incorrectly. It only took me four full re-installs of Proxmox to get right!

I made this because I wanted to run kyuz0's excellent [Strix Halo Toolboxes](https://github.com/kyuz0) in a virtualized environment. This repo began with a fork of Paolo Mainardi's [Framework Desktop Ansible playbook](https://github.com/paolomainardi/framework-desktop-proxmox-iac/tree/main). I'm sharing it because, to my knowledge, nobody has shared a "one-click" (or several click) process to get to a known-good configuration of Proxmox + Strix Halo + iGPU VM passthrough. Having to spend many hours and reboots fiddling with different host and guest configurations gets old fast. The various guides and how-to's on the Level1 Forums and Framework Community Forums were incredibly helpful, but IAC brings a level of consistency and reproducibility that's hard to match.

The structure of this is pretty simple. `/config` holds configuration details shared between Terraform and Ansible. Populate `secrets.yml` with your host IP and SSH public key. Then add your desired VM configuration(s) in `config/vms/`. `host.yml` is likely good as-is but your hardware of choice may vary.

The below graphic shows the config files you need to create or modify before running the playbook and what they cascade down to.
```text
┌─────────────────────────────────────────────────────────────────┐
│                            config/                              │
│       secrets.yml          host.yml            /vms             │
└───────────────┬───────────────────────┬────────────────────────┬┘
                │                       │                        |
      ┌─────────▼─────────┐   ┌─────────▼─────────┐   ┌──────────▼─────────┐
      │  Ansible Host     │   │   Terraform VM    │   │   Ansible VM       │
      │     *as-is*       │   │ terraform.tfvars  │   │     *as-is*        │
      └─────────┬─────────┘   └─────────┬─────────┘   └──────────┬─────────┘
                │                       │                        │
                ▼                       ▼                        ▼
      ┌───────────────────┐   ┌───────────────────┐    ┌───────────────────┐
      │ PVE w/ GPU Ready  │   │    VM Deployed    │    │VM + Services Ready│
      └───────────────────┘   └───────────────────┘    └───────────────────┘
```

If you run with the default `/vms` configuration, you’ll have a working `llama-server` endpoint ready on your LAN in a few simple steps:

```bash 
# configure GPU pass-through and match known-good host config 
ansible-playbook ansible/host-setup.yml -i ansible/inventory/inventory.py

#reboot the host
ssh root@<PVE-IP> reboot

# deploy GPU-enabled VM
cd terraform
terraform init && terraform apply 

# update VM kernel, install packages, run toolboxes as user-services
ansible-playbook ansible/guest-setup.yml -i ansible/inventory/inventory.py
```

I intend to update this readme in the near future with an extremely verbose walkthrough for those new to Proxmox and IAC generally.

### Limitations and Current State

- Support for multiple VMs, including CPU-only ones, is coming in a future commit. Next couple days probably.
- I haven't built in any configuration for more advanced networking.
- I haven't validated ZFS boot yet, only lvm.
- I've only validated GRUB boot end to end, systemd I haven't tested fully. 
