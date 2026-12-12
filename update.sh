#!/usr/bin/env bash
# After a SteamOS or NVIDIA driver update: rebuild the module for the running
# kernel and refresh the staged files. Run this, then reboot.
#
#   sudo bash update.sh
set -euo pipefail

SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LIB=/var/tmp/gpu-unlock

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run with sudo"

drv=$(modinfo -F version nvidia 2>/dev/null || true)
[ -n "$drv" ] || die "cannot read the installed driver version (is nvidia installed?)"
say "installed driver: $drv, kernel: $(uname -r)"

[ "$drv" = "610.43.03" ] || die "gpu_unlock v2.0.0 only knows driver 610.43.03, this system has $drv"

bash "$SRC/build.sh" || die "module build failed for kernel $(uname -r)"
bash "$SRC/firmware/extract.sh" "$drv" "$LIB/firmware" || die "firmware extraction failed"

install -m 0644 "$SRC/prebuilt/gpu_unlock-$(uname -r).ko" "$LIB/gpu_unlock.ko"
install -m 0755 "$SRC/unlock-once.sh" "$SRC/block.sh" "$SRC/fallback.sh" "$LIB/"

PY=$(cat "$LIB/python" 2>/dev/null || true)
printf '%s' "$PY" >"$LIB/python"

systemctl daemon-reload
systemctl enable gpu-unlock.service gpu-unlock-fallback.timer >/dev/null 2>&1 || true

say "updated: module for $(uname -r), firmware for $drv"
say "reboot to apply, then check with: sudo python3 $LIB/detect.py"
