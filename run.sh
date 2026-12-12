#!/usr/bin/env bash
# RTX 3090 gpu_unlock for SteamOS — one-line entry point.
#
#   curl -fsSL https://raw.githubusercontent.com/OWNER/rtx3090-gpu-unlock-steamos/main/run.sh | sudo bash
#
# This only arms the test and powers the machine off. The unlock itself runs on
# the next power-on, shows you a message at the console, and reboots by itself
# if you do not answer. Nothing is installed into /usr and there is no
# bootloader, initramfs or driver replacement.
set -euo pipefail

OWNER=${OWNER:-AmongJaded}
REPO=${REPO:-rtx3090-gpu-unlock-steamos}
REPO_URL="https://github.com/${OWNER}/${REPO}"
TARBALL=${TARBALL:-$REPO_URL/archive/refs/heads/main.tar.gz}
RAW="https://raw.githubusercontent.com/${OWNER}/${REPO}/main"

if [ "$(id -u)" -ne 0 ]; then
	echo "run with sudo" >&2
	exit 1
fi

cat <<'EOF'
================================ DISCLAIMER ================================
This is an experimental, unsupported modification of the GPU's firmware
registers. It is not a driver patch and not a VBIOS flash, but it is still
unsupported by NVIDIA, Valve and the person who wrote this script.

It has been measured working on one RTX 3090 (GA102, PCIe x8) on SteamOS 3.x
with driver 610.43.03. Other boards, drivers and kernel versions may misbehave
or hard-freeze the machine. Known upstream reports include stuck clocks and a
case of silently wrong results.

What it changes on disk: one file in /etc/modprobe.d, one systemd unit, and
the module/firmware under /var/lib/gpu-unlock. Nothing else. A power cycle
clears the hardware state. You can undo everything with: sudo bash install.sh --revert
No warranty. If that is not acceptable, press Ctrl-C now.
============================================================================
EOF

if [ "${ASSUME_YES:-0}" != "1" ]; then
	printf '\nType "yes" to continue: '
	read -r answer
	[ "$answer" = "yes" ] || { echo "aborted"; exit 1; }
fi

tmp=$(mktemp -d /var/tmp/gpu-unlock-XXXXXX)
trap 'rm -rf "$tmp"' EXIT
echo "fetching $TARBALL ..."
curl -fsSL "$TARBALL" | tar -xz -C "$tmp" --strip-components=1
ASSUME_YES=1 exec bash "$tmp/install.sh" "$@"
