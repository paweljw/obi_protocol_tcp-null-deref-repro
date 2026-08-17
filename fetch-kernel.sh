#!/usr/bin/env bash
# Fetch the suspect kernel from the Ubuntu pool and extract vmlinuz (+ modules).
#
# Default: linux-image-unsigned-7.0.0-22-generic 7.0.0-22.22 (resolute amd64),
# the kernel that oopses in the field. The unsigned variant is what qemu wants:
# no signature verification, and resolute's pool only publishes the unsigned
# generic image anyway.
#
# A .deb is an ar archive (debian-binary, control.tar.*, data.tar.*), so this
# needs only curl + ar + tar — no dpkg-deb.
set -euo pipefail
cd "$(dirname "$0")"

KVER=${KVER:-7.0.0-22}
UPSTREAM=${UPSTREAM:-7.0.0-22.22}
FLAVOR=${FLAVOR:-generic}
ARCH=${ARCH:-amd64}
POOL=${POOL:-http://archive.ubuntu.com/ubuntu/pool/main/l/linux}
OUTDIR=${OUTDIR:-kernel}
WITH_MODULES=${WITH_MODULES:-1}

IMG_DEB="linux-image-unsigned-${KVER}-${FLAVOR}_${UPSTREAM}_${ARCH}.deb"
MOD_DEB="linux-modules-${KVER}-${FLAVOR}_${UPSTREAM}_${ARCH}.deb"

mkdir -p "$OUTDIR"

fetch() { # $1=dest  $2=url
	if [ -f "$1" ]; then
		echo "exists: $1"
		return
	fi
	curl -fL --retry 3 --progress-bar -o "$1.part" "$2"
	mv "$1.part" "$1"
}

extract_deb() { # $1=deb  $2=dest-root
	local tmp data deb
	# ar runs from a temp dir; make the path absolute first (portable, no readlink -f)
	deb=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
	tmp=$(mktemp -d)
	(cd "$tmp" && ar x "$deb")
	data=$(ls "$tmp"/data.tar*)
	mkdir -p "$2"
	tar xf "$data" -C "$2"
	rm -rf "$tmp"
}
fetch "$OUTDIR/$IMG_DEB" "$POOL/$IMG_DEB"

extract_deb "$OUTDIR/$IMG_DEB" "$OUTDIR/.img-root"
cp "$OUTDIR"/.img-root/boot/vmlinuz-* "$OUTDIR/vmlinuz"
if ls "$OUTDIR"/.img-root/boot/config-* >/dev/null 2>&1; then
	cp "$OUTDIR"/.img-root/boot/config-* "$OUTDIR/config"
fi
rm -rf "$OUTDIR/.img-root"

if [ "$WITH_MODULES" = 1 ]; then
	fetch "$OUTDIR/$MOD_DEB" "$POOL/$MOD_DEB"
	extract_deb "$OUTDIR/$MOD_DEB" "$OUTDIR/.mod-root"
	mkdir -p "$OUTDIR/modules"
	# merged-usr kernels ship modules under usr/lib/modules; older ones under lib/modules
	if [ -d "$OUTDIR/.mod-root/usr/lib/modules" ]; then
		mv "$OUTDIR"/.mod-root/usr/lib/modules/* "$OUTDIR/modules/"
	else
		mv "$OUTDIR"/.mod-root/lib/modules/* "$OUTDIR/modules/"
	fi
	# the unsigned image deb ships no config; the modules deb does
	if [ ! -f "$OUTDIR/config" ] && ls "$OUTDIR"/.mod-root/boot/config-* >/dev/null 2>&1; then
		cp "$OUTDIR"/.mod-root/boot/config-* "$OUTDIR/config"
	fi
	rm -rf "$OUTDIR/.mod-root"
fi

echo "kernel ready:"
ls -la "$OUTDIR"/vmlinuz
if [ -f "$OUTDIR/config" ]; then echo "config: $OUTDIR/config"; fi
if [ -d "$OUTDIR/modules" ]; then echo "modules: $OUTDIR/modules/$(ls "$OUTDIR/modules")"; fi
