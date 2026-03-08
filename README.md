
This repo bootstraps a fresh Proxmox installation on Strix Halo with **working iGPU passthrough**. It handles host configuration, guest initialization, and the fiddly little stuff that will implode your host if done incorrectly. It only took me four full re-installs of Proxmox to get right!

I made this because I wanted to run kyuz0's excellent [Strix Halo Toolboxes](https://github.com/kyuz0) in a virtualized environment. This repo began with a fork of Paolo Mainardi's [Framework Desktop Ansible playbook](https://github.com/paolomainardi/framework-desktop-proxmox-iac/tree/main). I'm sharing it because, to my knowledge, nobody has shared a "one-click" (or several click) process to get to a known-good configuration of Proxmox + Strix Halo + iGPU VM passthrough. Having to spend many hours and reboots fiddling with different host and guest configurations gets old fast. The various guides and how-to's on the Level1 Forums and Framework Community Forums were incredibly helpful, but IAC brings a level of consistency and reproducibility that's hard to match.

The structure of this is pretty simple. `/config` holds configuration details shared between Terraform and Ansible. Populate `secrets.yml` with your host IP and SSH public key. Then add your desired VM configuration(s) in `config/vms/`. `host.yml` is likely good as-is but your hardware of choice may vary.

The below graphic shows the base config files you need to create or modify before running the playbook and what they cascade down to.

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

# reboot the host
ssh root@<PVE-IP> reboot

# deploy GPU-enabled VM
cd terraform
terraform init && terraform apply 

# update VM kernel, install packages, run toolboxes as user-services
ansible-playbook ansible/guest-setup.yml -i ansible/inventory/inventory.py
```

### GPU Accelerated VMs

This repo assumes GPU-accelerated workloads are defined in published fedora toolbox images. You *could* install GPU drivers directly on the guest and run GPU accelerated stuff without a container, but I personally do not. The guest config doesn't install any guest-level drivers. Workloads for a given VM are defined in that VM's config file in /vms.

```text
guest.services (in VM config)
    │
    ▼
toolboxes.yml (Ansible, --tags services)
    │
    ├─ loginctl enable-linger (services survive logout)
    ├─ Template: ~/.config/systemd/user/<name>.service
    └─ machinectl shell: systemctl --user enable --now <name>
```

Each service entry in the VM config maps to:
- A toolbox container (created via `user_setup`)
- A systemd user unit (created via `services` tag)
- An `ExecStart` that runs `toolbox run -c <toolbox> bash -c '<cmd>'`

When changing a service in the VM config (e.g., `llama-gpt-oss-20b` → `llama-qwen35-35b`), the old service is **not cleaned up automatically**. Ansible only creates/enables services listed in the current config. The commands to do this are listed below for convenience.

```bash
systemctl --user disable --now <old-service-name>
rm ~/.config/systemd/user/<old-service-name>.service
systemctl --user daemon-reload
rm -rf ~/models/<old-model-dir>
```

### CPU-Only VMs with Podman Compose

This repo is the foundation for my "homelab in a box" and therefore, has support for deploying CPU-only VMs with podman compose stacks. Stacks can be defined in the `/compose` directory and propagate via Ansible. The flowchart at the start of this repo does **not** cover the configuration needed to set up podman compose services or SMB mounts.

`config/vms/cpu-only.yml.example` has examples of the syntax for smb mounts, compose stacks, and service-specific config. **If you're new to podman compose, watch out for these three things.** I stumbled over them a few times. *LLMs know docker better than podman and will sprint face first into these anti-patterns unless you correct them.*

##### 1. Don't set `user:` in Podman Compose Files

In Docker, `user: 1000:1000` means "run as host uid 1000". In rootless podman, it means "run as uid 1000 in the namespace" which maps to a high subordinate UID (~100999) on the host. This UID owns nothing and can't read files owned by fedora. **I never set `user:` in compose files for rootless podman.** Similarly, never use `sudo cp` for volume files. It preserves the source file's ownership and won't map correctly in the container's namespace. Always use `podman unshare`.

##### 2. Don't use  bind mounts for database containers

If your service involves a database, use a named volume for it instead of a bind mount. If you bind-mount a host directory (e.g. `- /srv/app/postgres:/var/lib/postgresql/data`), rootless Podman will often fail. This is because the containers startup script likely tries to run `chown` on the data directory but the container is rootless, it can't change ownership of host-mounted directories... so the container just crashes. Named volumes bypass this issue.

##### 3. Disable SELinux labeling for containers accessing CIFS/SMB Mounts

CIFS/SMB mounts do not support extended attributes (xattrs), which means standard SELinux labeling commands fail. Here are the commands I tried and how they failed:

| Approach | Result                                                 |
|---|--------------------------------------------------------|
| `:z` or `:Z` volume flag | Silently fails — CIFS doesn't support xattr relabeling |
| `context=...` mount option | Mount fails with "Invalid argument"                    |
| `restorecon` | No effect — CIFS has no SELinux label (shows `?`)      |

So yeah, disable SELinux by adding `security_opt: - label:disable` to any compose service that mounts a CIFS host path. Other containers on the same host are completely unaffected by this. (The container still runs in a user namespace with no host root access, which is what you want.) Here's how the syntax looks when you put it all together:

```yaml
services:
  myservice:
    image: docker.io/org/image:tag
    volumes:
      - data:/data                     # Named volume — SELinux fine
      - /mnt/smb-share:/media:ro       # CIFS mount — needs label:disable
    security_opt:
      - label:disable                  # Disables SELinux
```


### FAQ

**Why Podman Compose instead of Docker Compose?**

Just my opinion. It's trivial to adapt a docker compose stack to run with podman compose, and it's arguably more secure. Fedora Toolboxes are also podman based so it seemed a natural fit.

**This repo doesn't support XYZ.**

Hey fair, it's pretty opinionated but PRs are welcome as long as they don't add bloat or interfere with existing functionality.

**I found a host config and kernel that works better, why aren't you using it?**   
THANK YOU!! Please tell me, I wrote this repo to make it easier to pin and validate the combos that actually work. The ones pinned in `host.yml` are just the first ones I found that worked, if you're getting better performance with a different config I'd love to merge yours in.

**Why isn't there a branch with the whole stack configured?**

...good question. I'll probably sanitize my "homelab in a box" and add it to this repo as a separate branch.

### Limitations and Current State

- I haven't built in any configuration for more advanced networking.
- I haven't validated ZFS boot yet, only lvm.
- I've only validated GRUB boot end to end, systemd I haven't tested fully.