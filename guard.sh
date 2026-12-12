#!/usr/bin/env bash
# Runs a minute or so after the unlock, once the desktop is up, and asks the
# human whether the machine came back sane. No answer means the unlock is
# presumed blind and the machine reboots to the stock driver.
set -uo pipefail

LIB=/var/tmp/gpu-unlock
LOG=/var/log/gpu-unlock.log
TITLE="gpu_unlock"
TEXT='Do you see this message?

The 3090 has been unlocked. If you do not answer, this device reboots in 45 seconds and the GPU goes back to the stock driver.

Continue = keep it unlocked until the next boot.
Cancel  = reboot to stock now.'
TIMEOUT=${GUARD_PROMPT_TIMEOUT:-45}

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >>"$LOG"; }
# shellcheck disable=SC1091
. "$LIB/prompt.sh"

# Wait for the desktop session so the box is a popup, not console text.
for _ in $(seq 1 60); do desktop_ready && break; sleep 2; done

toast "GPU unlocked" "BF16 tensor rate is lifted until the next boot. Answer the dialog to keep it."
ask_gui "$TITLE" "$TEXT" "$TIMEOUT"
case $? in
0)
	log "guard: user chose to keep the unlock"
	;;
1)
	log "guard: user chose to reboot to stock now"
	sync
	systemctl reboot
	;;
*)
	log "guard: no answer in ${TIMEOUT}s, rebooting to stock"
	sync
	systemctl reboot
	;;
esac
