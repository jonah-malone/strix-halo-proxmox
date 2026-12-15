#!/usr/bin/env bash
# Verify and unpack a publisher image locally before serving it to Proxmox.
set -euo pipefail
umask 077

fail() { printf '%s\n' "$*" >&2; exit 1; }

[[ $# == 3 && $1 == *.qcow2.xz && $3 == *.qcow2 ]] ||
    fail 'usage: prepare-qcow2.sh SOURCE.qcow2.xz EXPECTED_SHA256_OR_SHA512 DEST.qcow2'
expected=${2,,}
if [[ $expected =~ ^[a-f0-9]{64}$ ]]; then
    actual=$(sha256sum < "$1")
elif [[ $expected =~ ^[a-f0-9]{128}$ ]]; then
    actual=$(sha512sum < "$1")
else
    fail 'supply an independently authenticated digest of the compressed image'
fi
[[ ${actual%% *} == "$expected" ]] || fail 'compressed image checksum mismatch'

tmp=$(mktemp -- "$(dirname -- "$3")/.prepare-qcow2.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
xz --decompress --stdout -- "$1" > "$tmp"
qemu-img info -f qcow2 --output=json -- "$tmp" | jq -e '
    .format == "qcow2" and .["virtual-size"] > 0 and
    .["backing-filename"] == null and .["full-backing-filename"] == null and
    .["format-specific"].data["data-file"] == null and
    .["format-specific"].data.corrupt != true and .encrypted != true
' >/dev/null || fail 'expected a standalone, unencrypted QCOW2 image'
checksum=$(sha256sum < "$tmp")
mv -fT -- "$tmp" "$3"
printf '%s\n' "${checksum%% *}"
