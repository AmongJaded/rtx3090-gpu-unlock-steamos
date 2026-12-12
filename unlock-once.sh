#!/usr/bin/env bash
# Boot phase. Runs as root, before any driver touches the card.
#
#   unlock-once.sh              one-shot test: unlock, then a desktop guard asks
#                               whether to keep it (reboots to stock if silent)
#   unlock-once.sh --permanent  every boot: unlock quietly; if the module or the
#                               driver no longer matches, fall back to the stock
#                               driver so the machine always has a GPU driver.
set -uo pipefail

LIB=/var/tmp/gpu-unlock
LOG=/var/log/gpu-unlock.log
TARGET=0000:04:00.0
DRV=610.43.03
FW=/usr/lib/firmware
BLOCK=/etc/modprobe.d/99-gpu-unlock.conf
MODE=test
[ "${1:-}" = "--permanent" ] && MODE=permanent

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >>"$LOG"; printf '%s\n' "$*"; }
say_console() { printf '\n=== gpu_unlock: %s\n' "$*" >/dev/console 2>/dev/null || true; }

# Hand the machine back on the stock driver. Used whenever the unlock cannot be
# applied, so a SteamOS update never leaves the 3090 without a driver.
fallback_stock() {
	log "fallback to the stock driver: $1"
	rm -f "$BLOCK"
	modprobe nvidia 2>>"$LOG" || modprobe --ignore-install nvidia 2>>"$LOG" || true
	modprobe --ignore-install nvidia_uvm 2>>"$LOG" || true
	# modprobe alone is not enough: CUDA needs /dev/nvidia-uvm, which only
	# nvidia-modprobe creates. Without it nvidia-smi works but CUDA fails 999.
	nvidia-modprobe -c 0 -u 2>>"$LOG" || log "WARN nvidia-modprobe failed"
	udevadm settle --timeout=5 2>/dev/null || true
	bash "$LIB/block.sh" 2>/dev/null || true
	say_console "unlock skipped ($1); the stock driver is in use"
	exit 0
}

die() {
	log "ERROR: $*"
	echo "gpu_unlock failed: $*" >/dev/console 2>/dev/null
	if [ "$MODE" = permanent ]; then fallback_stock "$*"; fi
	exit 1
}

log "unlock ($MODE): nvidia not loaded on this boot"

if [ "$MODE" = permanent ]; then
	vermagic=$(modinfo -F vermagic "$LIB/gpu_unlock.ko" 2>/dev/null | awk '{print $1}')
	[ -n "$vermagic" ] || fallback_stock "module $LIB/gpu_unlock.ko is unreadable"
	[ "$vermagic" = "$(uname -r)" ] || \
		fallback_stock "module built for $vermagic but the kernel is $(uname -r) - run update.sh"
	drv=$(modinfo -F version nvidia 2>/dev/null)
	[ "$drv" = "$DRV" ] || \
		fallback_stock "installed driver is ${drv:-unknown}, this module only knows $DRV - run update.sh"
fi

# The module reads its firmware from read-only /usr/lib/firmware, so overlay it.
rm -rf /tmp/gpu-unlock-fw
mkdir -p /tmp/gpu-unlock-fw/upper /tmp/gpu-unlock-fw/work
cp -a "$LIB/firmware/." /tmp/gpu-unlock-fw/upper/ || die "no firmware in $LIB/firmware"
if ! mount -t overlay overlay \
	-o "lowerdir=$FW,upperdir=/tmp/gpu-unlock-fw/upper,workdir=/tmp/gpu-unlock-fw/work" "$FW"; then
	log "WARN overlay failed, bind-mounting a full copy instead"
	mkdir -p /tmp/gpu-unlock-fw/full
	cp -a "$FW/." /tmp/gpu-unlock-fw/full/
	cp -a "$LIB/firmware/." /tmp/gpu-unlock-fw/full/
	mount --bind /tmp/gpu-unlock-fw/full "$FW" || die "could not make firmware visible"
fi
[ -r "$FW/gpu-unlock/$DRV/gsp_ga10x.bin" ] || die "firmware not visible under $FW"

insmod "$LIB/gpu_unlock.ko" targets="$TARGET" || die "module refused (card untouched)"
sleep 1
dmesg | grep gpu_unlock >>"$LOG" 2>&1

if ! modprobe --ignore-install nvidia; then
	log "driver did not load after the unlock"
	say_console "unlock failed: rebooting to a clean state"
	systemctl reboot
	exit 1
fi
modprobe --ignore-install nvidia_uvm || log "WARN nvidia_uvm did not load"
nvidia-modprobe -c 0 -u 2>>"$LOG" || log "WARN nvidia-modprobe failed"
udevadm settle --timeout=10 || true

ok=0
for _ in 1 2 3; do
	nvidia-smi --query-gpu=name,driver_version,clocks.sm --format=csv,noheader >>"$LOG" 2>&1 && ok=1 && break
	sleep 2
done
[ "$ok" = 1 ] || die "nvidia-smi failed after the unlock"

PY=${PY:-$(cat "$LIB/python" 2>/dev/null || true)}
if [ "${RUN_BENCH:-1}" = 1 ] && [ -n "$PY" ] && [ -x "$PY" ]; then
	log "benchmark: bf16 gemm"
	"$PY" "$LIB/benches.py" --label unlocked --json-out "$LIB/unlocked.json" >>"$LOG" 2>&1 \
		&& log "benchmark ok" || log "WARN benchmark failed"
fi

if [ "$MODE" = permanent ]; then
	log "permanent unlock applied"
	say_console "unlocked"
	exit 0
fi

# Test mode: ask the human on the desktop once the session is up. No answer
# means the display is presumed blind, so the machine reboots to the stock driver.
say_console "unlock applied; a reboot restores the stock speed selectors"
echo "Do you see this message? Answer the desktop popup, or this device reboots in ~45s back to the stock driver." >/dev/console 2>/dev/null
if systemd-run --collect --on-active=60 --unit=gpu-unlock-guard \
	/usr/bin/bash "$LIB/guard.sh" >/dev/null 2>&1; then
	log "guard popup scheduled in 60s"
else
	log "WARN could not schedule the guard popup"
fi
