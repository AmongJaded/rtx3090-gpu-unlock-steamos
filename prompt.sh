#!/usr/bin/env bash
# Desktop popups for the gpu_unlock flow, so a reboot is never something you
# only find out about afterwards.
#
# ask_gui returns: 0 = yes/continue, 1 = no/cancel, 2 = no answer or no desktop.

DU_UID=${DU_UID:-$(id -u deck 2>/dev/null || echo 1000)}
DU_USER=${DU_USER:-$(id -un "$DU_UID" 2>/dev/null || echo deck)}
DU_RUNTIME=/run/user/$DU_UID

desktop_ready() { [ -S "$DU_RUNTIME/bus" ]; }

as_user() {
	runuser -u "$DU_USER" -- env \
		XDG_RUNTIME_DIR="$DU_RUNTIME" \
		DBUS_SESSION_BUS_ADDRESS="unix:path=$DU_RUNTIME/bus" \
		WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}" \
		DISPLAY="${DISPLAY:-:0}" \
		"$@"
}

# Pop a question box on the desktop and wait up to $3 seconds.
ask_gui() {
	local title=$1 text=$2 secs=${3:-30} rc
	desktop_ready || return 2
	if command -v kdialog >/dev/null 2>&1; then
		timeout "$secs" runuser -u "$DU_USER" -- env \
			XDG_RUNTIME_DIR="$DU_RUNTIME" \
			DBUS_SESSION_BUS_ADDRESS="unix:path=$DU_RUNTIME/bus" \
			WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}" DISPLAY="${DISPLAY:-:0}" \
			kdialog --title "$title" --warningcontinuecancel "$text" >/dev/null 2>&1
		rc=$?
		case $rc in 0) return 0 ;; 1) return 1 ;; *) return 2 ;; esac
	fi
	if command -v zenity >/dev/null 2>&1; then
		timeout "$secs" runuser -u "$DU_USER" -- env \
			XDG_RUNTIME_DIR="$DU_RUNTIME" \
			DBUS_SESSION_BUS_ADDRESS="unix:path=$DU_RUNTIME/bus" \
			WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}" DISPLAY="${DISPLAY:-:0}" \
			zenity --question --title "$title" --width=480 \
			--ok-label="Continue" --cancel-label="Cancel" --text "$text" >/dev/null 2>&1
		rc=$?
		case $rc in 0) return 0 ;; 1) return 1 ;; *) return 2 ;; esac
	fi
	return 2
}

toast() {
	desktop_ready || return 0
	as_user notify-send -u critical -a gpu-unlock "$1" "$2" 2>/dev/null || true
}
