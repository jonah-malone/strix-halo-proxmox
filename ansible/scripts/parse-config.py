#!/usr/bin/env python3
"""Parse host.yml and secrets.yml, emit shell variables for host-diff.sh."""
import sys
import yaml

def main():
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <host.yml> <secrets.yml>", file=sys.stderr)
        sys.exit(1)

    config_path, secrets_path = sys.argv[1], sys.argv[2]

    with open(config_path) as f:
        cfg = yaml.safe_load(f)

    with open(secrets_path) as f:
        secrets = yaml.safe_load(f)

    print('REMOTE_HOST=' + secrets['host_ip'])
    print('REMOTE_USER=root')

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
