#!/usr/bin/env bash
# Build the repro initramfs: busybox + static load payloads + OBI + /init.
# No root disk — the kernel boots straight into /init from this cpio archive,
# virtme-ng style. Everything the VM runs lives in here.
set -euo pipefail
cd "$(dirname "$0")"

REPO_ROOT=$(cd .. && pwd)
OUT=${OUT:-initramfs.cpio.gz}
# the pack subshell cd's into $STAGE; resolve OUT to an absolute path first
case "$OUT" in /*) ;; *) OUT="$(pwd)/$OUT" ;; esac
BUSYBOX_URL=${BUSYBOX_URL:-https://busybox.net/downloads/binaries/1.35.0-x86_64-linux-musl/busybox}

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE"/bin "$STAGE"/load "$STAGE"/obi "$STAGE"/etc "$STAGE"/proc "$STAGE"/sys "$STAGE"/dev "$STAGE"/tmp

# --- busybox (static x86_64) + the applets /init and the payloads use.
# The list is explicit on purpose: busybox --list would need to execute the
# x86_64 binary, which a non-x86 build host cannot do.
if [ -n "${BUSYBOX:-}" ]; then
	cp "$BUSYBOX" "$STAGE/bin/busybox"
else
	curl -fL --retry 3 -o "$STAGE/bin/busybox" "$BUSYBOX_URL"
fi
chmod +x "$STAGE/bin/busybox"
for a in ash cat echo ip kill mknod mount sed sleep tr uname usleep; do
	ln -sf busybox "$STAGE/bin/$a"
done

# --- load payloads (static linux/amd64, stdlib only)
( cd load && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -o "$STAGE/load/tlshammer" ./tlshammer )
( cd load && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -o "$STAGE/load/forkhammer" ./forkhammer )
( cd load && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -o "$STAGE/load/tcphammer" ./tcphammer )

# --- OBI: the suspect. Real eBPF programs from this checkout, no app around it.
# Needs generated BPF bindings (make generate / make docker-generate at repo root).
if [ "${REBUILD_OBI:-1}" = 0 ] && [ -f "$REPO_ROOT/bin/obi" ]; then
	cp "$REPO_ROOT/bin/obi" "$STAGE/obi/obi"
else
	( cd "$REPO_ROOT" && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -o bin/obi ./cmd/obi )
	cp "$REPO_ROOT/bin/obi" "$STAGE/obi/obi"
fi

# --- OBI config + /init
cp init/obi.yaml "$STAGE/etc/repro-obi.yaml"
cp init/obi-tcp.yaml "$STAGE/etc/repro-obi-tcp.yaml"
install -m 755 init/init "$STAGE/init"

# --- pack: newc cpio + gzip, the format qemu -initrd expects
( cd "$STAGE" && find . | LC_ALL=C sort | cpio -o -H newc 2>/dev/null | gzip -9 > "$OUT" )

echo "wrote $OUT ($(du -h "$OUT" | cut -f1))"
