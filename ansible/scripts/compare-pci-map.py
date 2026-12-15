#!/usr/bin/env python3
"""Compare desired PCI map fields with pvesh JSON from stdin; print match/mismatch."""
import json
import sys


def fields(entry):
    if isinstance(entry, str):
        entry = dict(part.split("=", 1) for part in entry.split(","))
    return {key: str(value) for key, value in entry.items()}


def main():
    desired = fields(sys.argv[1])
    mappings = json.load(sys.stdin)["map"]
    matches = any(desired.items() <= fields(entry).items() for entry in mappings)
    print("match" if matches else "mismatch")


if __name__ == "__main__":
    main()
