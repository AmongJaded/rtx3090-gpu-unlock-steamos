#!/usr/bin/env bash
# Arm the unlock: stage module+firmware under /var/tmp/gpu-unlock, blacklist the
# driver for the next boot, install the one-shot boot unit, then reboot.
#
#   sudo bash install.sh            # arm + countdown + reboot
#   sudo bash install.sh --revert   # undo everything, back to stock
#   sudo bash install.sh --dry-run  # check preconditions only
set -euo pipefail

SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LIB=/var/tmp/gpu-unlock
UNIT=gpu-unlock-once.service
BLACKLIST=/etc/modprobe.d/99-gpu-unlock.conf
TARGET=0000:04:00.0
COUNTDOWN=${COUNTDOWN:-30}

# shellcheck disable=SC1091
. "$SRC/prompt.sh"

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
root() { [ "$(id -u)" -eq 0 ] || die "run with sudo"; }

revert() {
	local u
	for u in gpu-unlock.service gpu-unlock-once.service gpu-unlock-fallback.timer \
		gpu-unlock-fallback.service; do
		systemctl disable --now "$u" 2>/dev/null || true
		rm -f "/etc/systemd/system/$u"
	done
	rm -f "$BLACKLIST"
	systemctl daemon-reload
	rm -rf "$LIB"
	say "reverted: units, timer and blacklist removed, $LIB purged"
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
	--permanent) ;;
	"") ;;
	*) die "unknown option $1 (use --permanent, --revert or --dry-run)" ;;
	esac
	local mode=test
	[ "${1:-}" = "--permanent" ] && mode=permanent

	preflight
	local drv ko
	drv=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -1)
	ko="$SRC/prebuilt/gpu_unlock-$(uname -r).ko"
	[ -f "$ko" ] || ko=$(ls "$SRC"/prebuilt/gpu_unlock-"$(uname -r)".ko)

	mkdir -p "$LIB"
	install -m 0644 "$ko" "$LIB/gpu_unlock.ko"
	install -m 0755 "$SRC/unlock-once.sh" "$LIB/unlock-once.sh"
	install -m 0644 "$SRC/bench/benches.py" "$LIB/benches.py"
	install -m 0755 "$SRC/prompt.sh" "$LIB/prompt.sh"
	install -m 0755 "$SRC/guard.sh" "$LIB/guard.sh"
	install -m 0755 "$SRC/block.sh" "$LIB/block.sh"
	install -m 0755 "$SRC/fallback.sh" "$LIB/fallback.sh"
	install -m 0755 "$SRC/detect.py" "$LIB/detect.py"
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
	if [ "$mode" = permanent ]; then
		local u
		for u in gpu-unlock.service gpu-unlock-fallback.service gpu-unlock-fallback.timer; do
			install -m 0644 "$SRC/systemd/$u" "/etc/systemd/system/$u"
		done
		systemctl daemon-reload
		systemctl enable gpu-unlock.service gpu-unlock-fallback.timer >/dev/null
		systemctl disable gpu-unlock-once.service >/dev/null 2>&1 || true
		rm -f /etc/systemd/system/gpu-unlock-once.service
		say "installed permanent: unlock runs every boot, 45s safety net restores the stock driver if it cannot"
	else
		install -m 0644 "$SRC/systemd/$UNIT" "/etc/systemd/system/$UNIT"
		systemctl daemon-reload
		systemctl enable "$UNIT" >/dev/null
		say "armed: driver blacklisted for the next boot, unlock runs once at boot"
	fi

	# Reboot, never power off: a reboot comes back by itself, so nobody is ever
	# stranded at a dark machine. The countdown is a real popup on the desktop;
	# the console lines are only for a machine without one.
	local msg
	msg="Do you see this message?

This device will reboot in ${COUNTDOWN} seconds to unlock the RTX 3090.
Mode: ${mode} (permanent = applies on every boot).

Continue = reboot now.
Cancel   = stop here, nothing is rebooted."
	toast "gpu_unlock armed" "This device reboots in ${COUNTDOWN}s to run the unlock."
	ask_gui "gpu_unlock" "$msg" "$COUNTDOWN"
	case $? in
	1)
		say "cancelled: staying up. The driver is still blacklisted for the next boot, so run --revert to undo that."
		exit 1
		;;
	2)
		say ""
		say "Do you see this message?"
		say "No desktop found, so this text is the only prompt."
		say "This device reboots in ${COUNTDOWN}s to run the unlock (nothing on the GPU has been touched yet)."
		;;
	esac
	sync
	systemctl reboot
}

main "$@"
