#!/usr/bin/env bash
# Safety net, fired by a timer 45s after boot. If the unlock unit did not manage
# to load the driver, put the stock driver back so a SteamOS update can never
# leave the machine without a GPU driver.
set -uo pipefail

LIB=/var/tmp/gpu-unlock
LOG=/var/log/gpu-unlock.log
log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >>"$LOG"; }

if lsmod | grep -q '^nvidia '; then
	exit 0
fi

log "fallback: nvidia is not loaded, restoring the stock driver"
rm -f /etc/modprobe.d/99-gpu-unlock.conf
udevadm trigger --subsystem-match=pci --action=add 2>/dev/null || true
modprobe nvidia 2>>"$LOG" || log "fallback: WARN stock driver did not load"
# keep the block for the next boot so the unlock can be tried again
bash "$LIB/block.sh"
if lsmod | grep -q '^nvidia '; then
	log "fallback: stock driver is loaded again"
else
	log "fallback: stock driver still not loaded, check /var/log/gpu-unlock.log"
fi
