#!/usr/bin/env bash
# Extract the firmware the module needs from the pinned NVIDIA installer.
# Nothing from the installer is executed or installed here.
#
#   bash extract.sh [driver-version] [output-dir]
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DRV=${1:-610.43.03}
OUT=${2:-/var/lib/gpu-unlock/firmware}
CACHE=${CACHE:-/var/cache/gpu-unlock}

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# The module's firmware path is compiled in, so the version is not free.
[ "$DRV" = "610.43.03" ] || die "gpu_unlock v2.0.0 only knows driver 610.43.03, not $DRV"

command -v python3 >/dev/null || die "python3 needed to unpack the installer"
mkdir -p "$CACHE/inputs" "$CACHE/assets" "$CACHE/src"

say "step 1/3: fetch the NVIDIA driver and kernel-module source"
python3 "$DIR/fetch_artifacts.py" "$CACHE/inputs"

say "step 2/3: pull the GSP firmware out of the installer"
python3 "$DIR/extract_gsp.py" "$CACHE/inputs/NVIDIA-Linux-x86_64-610.43.03-no-compat32.run" "$CACHE/assets"

say "step 3/3: build the booter/GSP boot assets from the module source"
tar -xf "$CACHE/inputs/NVIDIA-kernel-module-source-610.43.03.tar.xz" -C "$CACHE/src"
python3 "$DIR/extract_boot_assets.py" "$CACHE/src/NVIDIA-kernel-module-source-610.43.03" "$CACHE/assets"

mkdir -p "$OUT/gpu-unlock/$DRV"
cp "$CACHE"/assets/*.bin "$OUT/gpu-unlock/$DRV/"
say "firmware: $(find "$OUT/gpu-unlock/$DRV" -name '*.bin' | wc -l) files in $OUT/gpu-unlock/$DRV"
