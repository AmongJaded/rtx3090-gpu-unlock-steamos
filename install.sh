#!/usr/bin/env bash
# Arm the unlock: stage module+firmware under /var/tmp/gpu-unlock, blacklist the
# driver for the next boot, install the one-shot boot unit, power off.
#
#   sudo bash install.sh            # arm + countdown + power off
#   sudo bash install.sh --revert   # undo everything, back to stock
#   sudo bash install.sh --dry-run  # check preconditions only
set -euo pipefail

SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LIB=/var/tmp/gpu-unlock
UNIT=gpu-unlock-once.service
BLACKLIST=/etc/modprobe.d/99-gpu-unlock.conf
TARGET=0000:04:00.0
COUNTDOWN=${COUNTDOWN:-30}
# Optional: arm an RTC wake alarm so a headless machine powers itself back on.
WAKE_IN=${WAKE_IN:-0}

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
root() { [ "$(id -u)" -eq 0 ] || die "run with sudo"; }

revert() {
	rm -f "$BLACKLIST"
	systemctl disable --now "$UNIT" 2>/dev/null || true
	rm -f "/etc/systemd/system/$UNIT"
	systemctl daemon-reload
	rm -rf "$LIB"
	say "reverted: blacklist removed, boot unit removed, $LIB purged"
}

preflight() {
	local id drv ko
	id=$(lspci -D -n -s "$TARGET" 2>/dev/null | awk '{print $3}')
	[ "$id" = "10de:2204" ] || die "no RTX 3090 at $TARGET (found '${id:-nothing}')"
	drv=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)
	[ -n "$drv" ] || die "nvidia-smi does not work: is the stock driver loaded?"
	ko="$SRC/prebuilt/gpu_unlock-$(uname -r).ko"
	if [ ! -f "$ko" ]; then
		say "no prebuilt module for kernel $(uname -r), building it now"
		bash "$SRC/build.sh" || die "module build failed"
		ko=$(ls "$SRC"/prebuilt/gpu_unlock-"$(uname -r)".ko 2>/dev/null) || die "build produced no module"
	fi
	say "OK gpu $id driver $drv kernel $(uname -r)"
	[ "$(modinfo -F vermagic "$ko" | awk '{print $1}')" = "$(uname -r)" ] \
		|| die "module vermagic does not match $(uname -r)"
	say "OK module $ko"
}

main() {
	root
	case "${1:-}" in
	--revert) revert; exit 0 ;;
	--dry-run) preflight; say "dry run: nothing changed"; exit 0 ;;
	esac

	preflight
	local drv ko
	drv=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -1)
	ko="$SRC/prebuilt/gpu_unlock-$(uname -r).ko"
	[ -f "$ko" ] || ko=$(ls "$SRC"/prebuilt/gpu_unlock-"$(uname -r)".ko)

	mkdir -p "$LIB"
	install -m 0644 "$ko" "$LIB/gpu_unlock.ko"
	install -m 0755 "$SRC/unlock-once.sh" "$LIB/unlock-once.sh"
	install -m 0644 "$SRC/bench/benches.py" "$LIB/benches.py"
	install -m 0644 "$SRC/systemd/$UNIT" "/etc/systemd/system/$UNIT"

	if [ ! -f "$LIB/firmware/gpu-unlock/$drv/gsp_ga10x.bin" ]; then
		say "extracting firmware for driver $drv (this downloads the NVIDIA installer once)"
		bash "$SRC/firmware/extract.sh" "$drv" "$LIB/firmware" || die "firmware extraction failed"
	fi
	say "OK firmware $(find "$LIB/firmware/gpu-unlock/$drv" -name '*.bin' | wc -l) files"

	# The bench is optional; find a python with torch or skip it cleanly.
	local bench_py=${BENCH_PY:-}
	if [ -z "$bench_py" ]; then
		for c in /usr/bin/python3 /home/*/comfyui/.venv/bin/python /home/*/.venv/bin/python; do
			[ -x "$c" ] || continue
			"$c" -c 'import torch' >/dev/null 2>&1 && { bench_py=$c; break; }
		done
	fi
	printf '%s' "$bench_py" >"$LIB/python"
	say "benchmark interpreter: ${bench_py:-none, the unlock still works but is not measured}"

	printf 'blacklist nvidia\nblacklist nvidia_drm\nblacklist nvidia_modeset\nblacklist nvidia_uvm\ninstall nvidia /bin/false\ninstall nvidia_uvm /bin/false\n' >"$BLACKLIST"
	systemctl daemon-reload
	systemctl enable "$UNIT" >/dev/null
	say "armed: driver blacklisted for the next boot, unlock runs once at boot"

	# The reboot safety prompt: if nobody is at the keyboard, do not strand the box.
	say ""
	say "Do you see this message?"
	say "If yes, press Enter and this device will power off so the unlock can run on the next power-on."
	say "If no answer, it powers off anyway in ${COUNTDOWN}s (nothing has been changed in the GPU yet)."
	if ! read -r -t "$COUNTDOWN" _; then say "no answer, continuing"; fi
	if [ "${WAKE_IN:-0}" -gt 0 ] 2>/dev/null && [ -w /sys/class/rtc/rtc0/wakealarm ]; then
		echo 0 >/sys/class/rtc/rtc0/wakealarm
		if rtcwake -m no -s "$WAKE_IN"; then
			say "auto-wake armed: this device powers itself on in ${WAKE_IN}s"
		else
			say "WARN could not arm the wake alarm"
		fi
	fi
	sync
	systemctl poweroff
}

main "$@"
