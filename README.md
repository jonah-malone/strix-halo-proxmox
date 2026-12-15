Proxmox on Strix Halo is _awesome_. This repo contains my unique-ish approach to that super dope hardware/software combo. I pass the iGPU through to VMs and it works!

It's perfect for me, but might not be perfect for you. An alternative approach is to let the host own the iGPU and run accelerated workloads in LXCs, rather than pass the iGPU between different VM guests. Wendell of Level 1 Techs has a great video and writeup on that.

I recommend my repository and IAC if:

- You want to explicitly switch the GPU between independent VMs with their own OS, drivers, etc.
- You want to drive a physical display using your Strix Halo machine's actual video out ports

I recommend Wendell's guide instead if:

- You want several containers sharing a GPU simultaneously
- You're allergic to running an older proxmox host kernel or having to shut down your GPU-enabled guests gracefully (these are limitations of my repo)

And hey, if you have two Strix Halo machines, you might want to use both!

### What this setup lets you do

If bulletpoints aren't your thing, here's what my particular setup looks like in day to day use.

I start the morning at my desk, with DesktopVM connected to my monitor and peripherals. It feels just like bare metal. When the workday ends, DesktopVM turns off and my wife uses GamingVM to Stream the Sims 4 to our living room TV. When the actual day ends, GamingVM shuts down in favor of InferenceVM, which runs asynchronous inference workloads (e.g. Hindsight memory consolidation.)

Each of these VMs has a different OS and different allocation of vCPUs and memory. Plus, any unused resources can be dedicated to running "other stuff", of which I am constantly finding more.

Across my two strix nodes, this gives me a total of 256gb of (very) fast LPDDR5X and 64 threads. It runs everything described above, the website you're reading this on, and dozens of other services I use each day.

### Getting Started

**WARNING - shut down your GPU-enabled VMs gracefully.** `qm stop` **can leave the iGPU in a weird state until you reboot the host.**

If you want to be hands off, point an agent at [SETUP.MD](SETUP.MD) and let it fly. Otherwise, here's an abridged instruction set for readers familiar enough to fill in the gaps.

1. Install Proxmox. I last used the [Proxmox VE 9.2-1 installer](https://enterprise.proxmox.com/iso/proxmox-ve_9.2-1.iso) with the default ext4/LVM-thin storage config. Ansible will install and pin the right host kernel for you, you shouldn't have to hunt down older packages.
2. Fill in the blanks! Specifically the blanks in the example files under under `/ansible`, `/terraform`, `/config` and `/compose`. You will need to add GPU and HDMI audio PCI addresses to `hosts.yml` and can find them by running `lspci -Dnn`.
3. Run the host config playbook at `ansible/host-setup.yml`, reboot, and run it again. Use `ansible/scripts/host-verify.sh` afterwards to make sure everything ran correctly.
4. Deploy your defined VMs from `/terraform`, one at a time.
5. Run your guest-config playbooks, if any, and enjoy your newly superior computing experience.

### Inside Baseball

As of December 2026, Microcenter is charging $1,200 for 64GB of DDR5. At the same time, you can pick up a Strix Halo mainboard with 64GB of significantly faster memory and an entire SOC attached for "only" $459 more.

These boards are one of the best values in homlab infrastructure right now. With Proxmox running on them, I think they're the most versatile too. Happy homelabbing!
