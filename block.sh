#!/usr/bin/env bash
# Put the driver block in place. Called by the installer and by every boot so
# the block cannot go missing without the unlock also being attempted.
set -u
printf 'blacklist nvidia\nblacklist nvidia_drm\nblacklist nvidia_modeset\nblacklist nvidia_uvm\ninstall nvidia /bin/false\ninstall nvidia_uvm /bin/false\n' \
	>/etc/modprobe.d/99-gpu-unlock.conf
