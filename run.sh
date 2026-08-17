#!/usr/bin/env bash
# Boot the suspect kernel in a qemu microVM with the serial console captured to
# a file. Watches for oops markers; exits 0 on repro, 1 on timeout, 2 if qemu
# dies early (boot failure — the log tail is printed).
#
# Usage: ./run.sh [scenario]   (default scenario: none)
# Env knobs: KERNEL INITRD MEM CPUS TIMEOUT SERIAL_LOG PANIC_SECS SCENARIO
set -euo pipefail
cd "$(dirname "$0")"

SCENARIO=${1:-${SCENARIO:-none}}
KERNEL=${KERNEL:-kernel/vmlinuz}
INITRD=${INITRD:-initramfs.cpio.gz}
MEM=${MEM:-2G}
CPUS=${CPUS:-2}
TIMEOUT=${TIMEOUT:-1800} # seconds to wait for an oops
SERIAL_LOG=${SERIAL_LOG:-oops.log}
PANIC_SECS=${PANIC_SECS:-10} # guest auto-reboot after panic; 0 = stay dead
OOPS_RE='Oops:|BUG:[ :]|Kernel panic - not syncing|general protection fault|unable to handle kernel'

[ -f "$KERNEL" ] || { echo "missing $KERNEL (run ./fetch-kernel.sh)"; exit 2; }
[ -f "$INITRD" ] || { echo "missing $INITRD (run ./mkinitramfs.sh)"; exit 2; }
command -v qemu-system-x86_64 >/dev/null || { echo "qemu-system-x86_64 not found in PATH"; exit 2; }

set --
if [ -w /dev/kvm ]; then
	set -- -enable-kvm
else
	echo "note: no KVM, using TCG (slow)"
fi

# panic_on_oops=1 turns the oops into a panic so the full report is printed;
# panic=N reboots the guest afterwards, which restarts the payload for free —
# unattended looping until it finally oopses.
: > "$SERIAL_LOG"
qemu-system-x86_64 \
	"$@" -machine pc -smp "$CPUS" -m "$MEM" \
	-kernel "$KERNEL" -initrd "$INITRD" \
	-append "console=ttyS0 panic_on_oops=1 panic=$PANIC_SECS scenario=$SCENARIO" \
	-display none -serial "file:$SERIAL_LOG" &
qpid=$!

echo "scenario=$SCENARIO kernel=$KERNEL mem=$MEM cpus=$CPUS timeout=${TIMEOUT}s log=$SERIAL_LOG"
echo "qemu pid $qpid; Ctrl-C to abort"

end=$((SECONDS + TIMEOUT))
last_report=0
while [ "$SECONDS" -lt "$end" ]; do
	if grep -qE "$OOPS_RE" "$SERIAL_LOG"; then
		echo "REPRO CAPTURED: oops marker in $SERIAL_LOG"
		grep -nE "$OOPS_RE" "$SERIAL_LOG" | head -5
		kill "$qpid" 2>/dev/null || true
		wait "$qpid" 2>/dev/null || true
		exit 0
	fi
	if ! kill -0 "$qpid" 2>/dev/null; then
		echo "qemu exited before timeout (boot failure?); last log lines:"
		tail -20 "$SERIAL_LOG" || true
		exit 2
	fi
	if [ $((SECONDS - last_report)) -ge 60 ]; then
		last_report=$SECONDS
		echo "t+$((SECONDS))s: no oops yet, $(wc -c < "$SERIAL_LOG") bytes captured"
	fi
	sleep 1
done

echo "timeout after ${TIMEOUT}s: no oops"
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true
exit 1
