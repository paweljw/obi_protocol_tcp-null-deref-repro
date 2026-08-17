#!/usr/bin/env bash
# Build a KASAN-enabled v7.0 kernel for the repro VM.
#
# The stock Ubuntu kernel (7.0.0-22) oopses under OBI load, but the stack trace
# is hard to read. A KASAN build turns the same crash into a clear "first bad
# access" report with source-level symbols.
#
# Usage: ./build-kasan-kernel.sh
# Env knobs: KVER KERNEL_SRC KERNEL_CONFIG OUTDIR
set -euo pipefail
cd "$(dirname "$0")"

KVER=${KVER:-v7.0}
KERNEL_SRC=${KERNEL_SRC:-kernel/src}
KERNEL_CONFIG=${KERNEL_CONFIG:-kernel/config}
OUTDIR=${OUTDIR:-kernel}

command -v git >/dev/null || { echo "git not found in PATH"; exit 2; }

if [ ! -d "$KERNEL_SRC/.git" ]; then
	echo "cloning linux $KVER into $KERNEL_SRC"
	mkdir -p "$KERNEL_SRC"
	git clone --depth 1 --branch "$KVER" \
		https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git "$KERNEL_SRC"
else
	echo "using existing kernel tree: $KERNEL_SRC"
fi

cd "$KERNEL_SRC"

# start from the Ubuntu kernel config that fetch-kernel.sh extracted
if [ -f "../../$KERNEL_CONFIG" ]; then
	cp "../../$KERNEL_CONFIG" .config
else
	echo "warning: no $KERNEL_CONFIG found; using defconfig"
	make defconfig
fi

# KASAN inline instrumentation gives the most readable reports
scripts/config --enable CONFIG_KASAN
scripts/config --enable CONFIG_KASAN_INLINE
scripts/config --disable CONFIG_KASAN_OUTLINE

# drop Ubuntu signing so the build doesn't need their private keys
scripts/config --disable CONFIG_SYSTEM_TRUSTED_KEYS
scripts/config --disable CONFIG_SYSTEM_REVOCATION_KEYS

make olddefconfig
make -j"$(nproc)" bzImage

mkdir -p "../../$OUTDIR"
cp arch/x86/boot/bzImage "../../$OUTDIR/kasan-vmlinuz"

echo "wrote kernel/kasan-vmlinuz"
