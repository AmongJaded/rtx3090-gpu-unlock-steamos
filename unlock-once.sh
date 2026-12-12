#!/usr/bin/env bash
# Boot phase, run once as root by gpu-unlock-once.service.
#
# The unit has already disarmed itself and removed the blacklist, so a freeze
# here cannot repeat on the next boot: the worst case is a stock machine.
#
# At the end it asks "Do you see this message?" on the console. If nobody
# answers within TIMEOUT seconds it reboots, which returns the machine to the
# stock driver, so a machine with a dead display recovers by itself.
set -uo pipefail

LIB=/var/tmp/gpu-unlock
LOG=/var/log/gpu-unlock.log
TARGET=0000:04:00.0
DRV=610.43.03
FW=/usr/lib/firmware
TIMEOUT=${UNLOCK_PROMPT_TIMEOUT:-30}
PY=${PY:-$(cat "$LIB/python" 2>/dev/null || true)}

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >>"$LOG"; printf '%s\n' "$*"; }
die() { log "ERROR: $*"; reboot_if_blind "failure: $*"; exit 1; }

say_console() { printf '\n=== gpu_unlock: %s\n' "$*" >/dev/console 2>/dev/null || true; }

# If the display is gone the user cannot answer, so give up and reboot.
reboot_if_blind() {
	say_console "$*"
	local answer=""
	if ! read -r -t "$TIMEOUT" -u 3 answer 2>/dev/null; then
		log "no answer in ${TIMEOUT}s: rebooting to the stock driver"
		say_console "no answer: rebooting in 5s to the stock driver"
		sleep 5
		systemctl reboot
		exit 0
	fi
	log "user answered, keeping the current state"
}

if [ -c /dev/console ]; then exec 3<>/dev/console; else exec 3</dev/null; fi

log "unlock: nvidia not loaded, this power-on is cold"

# The module reads its firmware from /usr/lib/firmware, which is read-only on
# SteamOS, so overlay it; the stock firmware stays visible underneath.
rm -rf /tmp/gpu-unlock-fw
mkdir -p /tmp/gpu-unlock-fw/upper /tmp/gpu-unlock-fw/work
cp -a "$LIB/firmware/." /tmp/gpu-unlock-fw/upper/ || die "no firmware in $LIB"
if ! mount -t overlay overlay \
	-o "lowerdir=$FW,upperdir=/tmp/gpu-unlock-fw/upper,workdir=/tmp/gpu-unlock-fw/work" "$FW"; then
	log "WARN overlay failed, bind-mounting a full copy instead"
	mkdir -p /tmp/gpu-unlock-fw/full
	cp -a "$FW/." /tmp/gpu-unlock-fw/full/
	cp -a "$LIB/firmware/." /tmp/gpu-unlock-fw/full/
	mount --bind /tmp/gpu-unlock-fw/full "$FW" || die "could not make firmware visible"
fi
[ -r "$FW/gpu-unlock/$DRV/gsp_ga10x.bin" ] || die "firmware not visible under $FW"

insmod "$LIB/gpu_unlock.ko" targets="$TARGET" || die "module refused (card untouched): dmesg | grep gpu_unlock"
sleep 1
dmesg | grep gpu_unlock >>"$LOG" 2>&1

modprobe --ignore-install nvidia || die "driver did not load on the unlocked card"
modprobe --ignore-install nvidia_uvm || log "WARN nvidia_uvm did not load"
udevadm settle --timeout=10 || true

local_ok=0
for _ in 1 2 3; do
	nvidia-smi --query-gpu=name,driver_version,clocks.sm --format=csv,noheader >>"$LOG" 2>&1 && local_ok=1 && break
	sleep 2
done
[ "$local_ok" = 1 ] || die "nvidia-smi failed after the unlock"

if [ "${RUN_BENCH:-1}" = 1 ] && [ -n "$PY" ] && [ -x "$PY" ]; then
	log "benchmark: bf16 gemm"
	"$PY" "$LIB/benches.py" --label unlocked --json-out /var/tmp/gpu-unlock/unlocked.json >>"$LOG" 2>&1 \
		&& log "benchmark ok" || log "WARN benchmark failed"
fi

say_console "unlock applied; a power cycle restores the stock speed selectors"
say_console 'Do you see this message?'
echo "Do you see this message?" >/dev/console 2>/dev/null
echo "If yes, press Enter within ${TIMEOUT}s to keep the unlocked state." >/dev/console 2>/dev/null
echo "If no answer, this device reboots to the stock driver automatically." >/dev/console 2>/dev/null

if ! read -r -t "$TIMEOUT" -u 3 _ 2>/dev/null; then
	log "no answer in ${TIMEOUT}s: rebooting to the stock driver"
	say_console "no answer: rebooting in 5s"
	sleep 5
	systemctl reboot
fi
log "user answered: leaving the card unlocked until the next power cycle"
say_console "kept unlocked. A power cycle restores the stock speed selectors."
