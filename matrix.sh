#!/usr/bin/env bash
# Run the repro matrix: each scenario for TIMEOUT seconds, report which oopsed.
# Controls first (no OBI), then the OBI scenarios in order of suspicion:
# fork churn is the primary candidate, attach/detach churn second.
#
# Usage: ./matrix.sh [scenario ...]   (default: full matrix)
set -uo pipefail
cd "$(dirname "$0")" || exit

if [ $# -gt 0 ]; then
	SCENARIOS="$*"
else
	SCENARIOS="none tls tcp fork obi-fork obi-tcp obi-churn obi-tls obi-signal"
fi

for s in $SCENARIOS; do
	echo "================ scenario: $s ================"
	if SCENARIO="$s" SERIAL_LOG="oops-$s.log" ./run.sh "$s"; then
		echo "RESULT: $s REPRODUCED -> oops-$s.log"
	else
		rc=$?
		if [ "$rc" -eq 2 ]; then
			echo "RESULT: $s qemu died early (see oops-$s.log)"
		else
			echo "RESULT: $s no repro in ${TIMEOUT:-1800}s"
		fi
	fi
done
