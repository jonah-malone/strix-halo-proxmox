#!/usr/bin/env python3
"""Read-only preflight for /etc/network/interfaces.

The host role rewrites the whole file when host.network.manage is enabled, so
every active (non-comment) line must be one the template reproduces. Anything
else would be silently dropped, so it is reported instead.

Usage: interfaces-preflight.py <bridge_port> <vlan> <vlan_aware>
  vlan is empty when host.network.vlan is null
  vlan_aware is "yes" or "no"

Reads the interfaces file on stdin and prints a single JSON object:
  {"ok": bool, "errors": [str, ...]}

Always exits 0 so Ansible can present the structured errors.
"""
import json
import sys


def main():
    bridge_port = sys.argv[1] if len(sys.argv) > 1 else ""
    vlan = sys.argv[2] if len(sys.argv) > 2 else ""
    vlan_aware = (sys.argv[3] if len(sys.argv) > 3 else "no").lower() == "yes"

    text = sys.stdin.read()
    errors = []

    vlan_iface = "vmbr0.%s" % vlan if vlan else None
    address_ifaces = {vlan_iface} if vlan else {"vmbr0"}

    current = None  # {"iface": name, "line": lineno}
    iface_counts = {}
    option_counts = {}
    bridge_ports = []

    def error(lineno, message):
        errors.append("line %d: %s" % (lineno, message))

    for lineno, raw in enumerate(text.splitlines(), 1):
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        parts = line.split()
        keyword = parts[0]

        if keyword == "auto":
            if len(parts) < 2:
                error(lineno, "empty auto stanza")
            for name in parts[1:]:
                if name not in ("lo", "vmbr0") and name != vlan_iface:
                    error(lineno, "unsupported auto interface %r" % name)
            current = None
            continue

        if keyword == "iface":
            if len(parts) != 4:
                error(lineno, "malformed iface stanza %r" % line)
                current = None
                continue
            name, family, method = parts[1], parts[2], parts[3]
            if name == "lo":
                valid = family == "inet" and method == "loopback"
            elif name == bridge_port:
                valid = family == "inet" and method == "manual"
            elif name == "vmbr0":
                valid = family == "inet" and method in ("static", "manual")
            elif vlan_iface and name == vlan_iface:
                valid = family == "inet" and method == "static"
            else:
                valid = False
            if not valid:
                error(lineno, "unsupported iface stanza %r" % line)
            iface_counts[name] = iface_counts.get(name, 0) + 1
            if iface_counts[name] == 2:
                error(lineno, "duplicate iface stanza for %s" % name)
            current = {"iface": name, "line": lineno}
            continue

        if keyword in ("source", "source-directory"):
            if " ".join(parts) != "source /etc/network/interfaces.d/*":
                error(lineno, "unsupported include %r" % line)
            current = None
            continue

        if current is None:
            error(lineno, "unsupported directive %r outside an iface stanza" % line)
            continue

        ifname = current["iface"]
        option_counts[keyword] = option_counts.get(keyword, 0) + 1
        if option_counts[keyword] == 2:
            error(lineno, "duplicate %s directive" % keyword)

        if keyword == "address":
            if len(parts) != 2:
                error(lineno, "address takes exactly one value")
            elif ":" in parts[1]:
                error(lineno, "IPv6 address %s would be dropped" % parts[1])
            if ifname not in address_ifaces:
                error(lineno, "address on %s would be dropped" % ifname)
        elif keyword == "gateway":
            if len(parts) != 2:
                error(lineno, "gateway takes exactly one value")
            elif ":" in parts[1]:
                error(lineno, "IPv6 gateway %s would be dropped" % parts[1])
            if ifname not in address_ifaces:
                error(lineno, "gateway on %s would be dropped" % ifname)
        elif keyword == "bridge-ports":
            bridge_ports.extend(parts[1:])
            if ifname != "vmbr0":
                error(lineno, "bridge-ports on %s would be dropped" % ifname)
            if parts[1:] != [bridge_port]:
                error(
                    lineno,
                    "bridge-ports %s does not match host.network.bridge_port %s"
                    % (" ".join(parts[1:]) or "(empty)", bridge_port),
                )
        elif keyword == "bridge-stp":
            if ifname != "vmbr0" or parts[1:] != ["off"]:
                error(lineno, "unsupported bridge-stp setting %r" % line)
        elif keyword == "bridge-fd":
            if ifname != "vmbr0" or parts[1:] != ["0"]:
                error(lineno, "unsupported bridge-fd setting %r" % line)
        elif keyword == "bridge-vlan-aware":
            if not (vlan_aware and ifname == "vmbr0" and parts[1:] == ["yes"]):
                error(lineno, "unsupported bridge-vlan-aware setting %r" % line)
        elif keyword == "bridge-vids":
            if not (vlan_aware and ifname == "vmbr0" and parts[1:] == ["2-4094"]):
                error(lineno, "unsupported bridge-vids setting %r" % line)
        else:
            error(lineno, "unsupported directive %r would be dropped" % line)

    if len(bridge_ports) > 1:
        errors.append(
            "existing bridge lists %d ports (%s); the template manages exactly one"
            % (len(bridge_ports), " ".join(bridge_ports))
        )

    print(json.dumps({"ok": not errors, "errors": errors}))


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:  # structured failure instead of a traceback
        print(json.dumps({"ok": False, "errors": ["preflight parser error: %s" % exc]}))
    sys.exit(0)
