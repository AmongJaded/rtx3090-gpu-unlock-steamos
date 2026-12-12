#!/usr/bin/env bash
# Build gpu_unlock.ko for the running kernel without touching the host.
#
# Needs either /usr/lib/modules/$(uname -r)/build (kernel headers) or a
# container engine with network access (podman is what this was tested with).
# The SteamOS headers package is fetched from Valve's public mirror.
set -euo pipefail

SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
KREL=$(uname -r)
ENGINE=${ENGINE:-$(command -v podman || command -v docker || true)}
MIRROR=${MIRROR:-https://steamdeck-packages.steamos.cloud/archlinux-mirror/jupiter-main/os/x86_64}
WORK=${WORK:-/var/tmp/gpu-unlock-build}

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

headers() {
	local build=/usr/lib/modules/$KREL/build
	if [ -d "$build" ] && [ -e "$build/Makefile" ]; then
		say "using installed headers at $build"
		printf '%s\n' "$build"
		return
	fi
	local n ver pkg
	n=$(sed -n 's/.*neptune-\([0-9]*\).*/\1/p' <<<"$KREL")
	ver=$(sed -n 's/^\([0-9.]*\)-\(valve[0-9]*\)-\([0-9]*\)-neptune-[0-9]*.*/\1.\2-\3/p' <<<"$KREL")
	[ -n "$n" ] && [ -n "$ver" ] || die "cannot derive the SteamOS headers package from kernel $KREL"
	pkg=linux-neptune-$n-headers-$ver-x86_64.pkg.tar.zst
	mkdir -p "$WORK"
	if [ ! -f "$WORK/$pkg" ]; then
		say "fetching $pkg from Valve's mirror"
		curl -fsSL -o "$WORK/$pkg" "$MIRROR/$pkg" || die "headers package not found: $MIRROR/$pkg"
	fi
	rm -rf "$WORK/headers"
	mkdir -p "$WORK/headers"
	tar -xf "$WORK/$pkg" -C "$WORK/headers" || die "cannot unpack $pkg (needs zstd)"
	local out
	out=$(find "$WORK/headers/usr/lib/modules" -maxdepth 2 -name build -type d | head -1)
	[ -n "$out" ] || die "no build tree inside $pkg"
	say "extracted headers to $out"
	printf '%s\n' "$out"
}

main() {
	[ "$(id -u)" -eq 0 ] || die "run with sudo (the build writes under $WORK)"
	[ -n "$ENGINE" ] || die "needs podman or docker to build out of tree"
	local build ko src
	build=$(headers)
	src="$SRC/gpu_unlock"
	if [ ! -d "$src" ]; then
		say "no kernel source in this checkout, cloning upstream gpu-unlock"
		git clone --depth 1 https://github.com/Zagitta/gpu-unlock "$WORK/upstream" >/dev/null 2>&1 \
			|| die "could not clone upstream"
		src="$WORK/upstream/kernel/gpu_unlock"
	fi
	mkdir -p "$SRC/prebuilt"
	say "building with $ENGINE (a container, nothing installed on the host)"
	"$ENGINE" run --rm -v "$src":/src -v "$build":/headers:ro archlinux:latest bash -c '
		pacman -Sy --noconfirm >/dev/null && pacman -S --noconfirm --needed gcc make bc pahole xxhash libelf >/dev/null
		make -C /headers M=/src modules -j"$(nproc)"' || die "build failed"
	ko=$(find "$src" -name 'gpu_unlock.ko' -print -quit)
	[ -n "$ko" ] || die "build produced no gpu_unlock.ko"
	install -m 0644 "$ko" "$SRC/prebuilt/gpu_unlock-$KREL.ko"
	say "built $SRC/prebuilt/gpu_unlock-$KREL.ko"
}

main "$@"
