#!/usr/bin/env python3
"""Parse infrastructure.yml and Ansible inventory, emit shell variables."""
import sys
import yaml

def main():
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <infrastructure.yml> <inventory>", file=sys.stderr)
        sys.exit(1)

    config_path, inventory_path = sys.argv[1], sys.argv[2]

    with open(config_path) as f:
        cfg = yaml.safe_load(f)

    with open(inventory_path) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith('['):
                continue
            tokens = dict(t.split('=', 1) for t in line.split() if '=' in t)
            print('REMOTE_HOST=' + tokens.get('ansible_host', ''))
            print('REMOTE_USER=' + tokens.get('ansible_user', 'root'))
            break

    host = cfg['host']
    gpu = host['gpu']
    ids = gpu['device_ids'].split(',')

    print('NODE=' + host['node'])
    print('GPU_MAPPING=' + gpu['gpu_mapping'])
    print('AUDIO_MAPPING=' + gpu['audio_mapping'])
    print('GPU_PCI_ID=' + gpu['pci_id'])
    print('AUDIO_PCI_ID=' + gpu['audio_pci_id'])
    print('GPU_DEVICE_ID=' + ids[0])
    print('AUDIO_DEVICE_ID=' + ids[1])

    kernel = host['kernel']
    print('PIN_VERSION=' + kernel['pin_version'])

    params = kernel['required_boot_params']
    print("REQUIRED_PARAMS='" + '\n'.join(params) + "'")

    blocked = kernel.get('blocked_packages', [])
    print("BLOCKED_PACKAGES='" + '\n'.join(blocked) + "'")

if __name__ == '__main__':
    main()
