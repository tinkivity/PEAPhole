#!/bin/bash
# Runs the tests that need a router, each group on a virtual machine of its own, at the same time.
#   tests/run.sh [GROUP]...    default: all groups
# JOBS (default: 4) limits how many machines run at once.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

# The slowest first
GROUPS_ALL=(package.Package wifi.Wifi connections.Connections access_points.AccessPoints backend.Guests guest_server.GuestServer backend.Service ui backend.Failures roles.Roles)
WANTED=("$@")
[ $# -gt 0 ] || WANTED=("${GROUPS_ALL[@]}")
LOGS=build/test-logs
mkdir -p "$LOGS"

run_group() { # GROUP PORT
	export VM_NAME=$1 VM_PORT=$2
	local start=$SECONDS status=1
	{
		tests/vm.sh stop
		if [ "$1" = package.Package ]; then
			tests/vm.sh start-clean
		else
			tests/vm.sh start && tests/deploy.sh tests/vm.sh ssh
		fi &&
			if [ "$1" = ui ]; then
				PYTHONPATH=tests python3 tests/prepare_ui.py && npm run -s test:ui
			else
				PYTHONPATH=tests python3 -m unittest --durations 5 "test_$1"
			fi
	} > "$LOGS/$1.log" 2>&1 && status=0
	tests/vm.sh stop >> "$LOGS/$1.log" 2>&1
	if [ $status = 0 ]; then
		echo "passed: $1 ($((SECONDS - start)) s, $(sed -nE 's/^Ran ([0-9]+ tests?).*/\1/p; s/^ *([0-9]+) passed.*/\1 tests/p' "$LOGS/$1.log"))"
	else
		echo "FAILED: $1 ($((SECONDS - start)) s), see $LOGS/$1.log"
	fi
	return $status
}

# The disk images, once, before several machines need them
VM_NAME=prepare VM_PORT=20900 tests/vm.sh prepare || exit 1

port=22000
failed=0
running=0
for group in "${WANTED[@]}"; do
	if [ $running -ge "${JOBS:-4}" ]; then
		wait -n || failed=1
		running=$((running - 1))
	fi
	run_group "$group" $port &
	running=$((running + 1))
	port=$((port + 10))
done
while [ $running -gt 0 ]; do
	wait -n || failed=1
	running=$((running - 1))
done
exit $failed
