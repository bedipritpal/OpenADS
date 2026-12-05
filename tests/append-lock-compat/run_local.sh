#!/usr/bin/env bash
# run_local.sh — local driver for the append-lock compat tests.
# Starts openads_serverd (default config), runs the matrix, stops the server.
# Usage: OADS_CASES=C1,C5 OADS_NMAIN=800 OADS_NLOOP=900 ./run_local.sh
set -u
ROOT="$HOME/openads-test"
WORK="$ROOT/work"
BUILD="$ROOT/fork/build/local"
export LD_LIBRARY_PATH="$BUILD/src"

mkdir -p "$WORK/data" "$WORK/local"

"$BUILD/tools/serverd/openads_serverd" --port "${OADS_PORT:-6262}" --data "$WORK/data" > "$WORK/server.log" 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null; wait $SRV 2>/dev/null' EXIT

for i in $(seq 1 60); do
  if (exec 3<>"/dev/tcp/127.0.0.1/${OADS_PORT:-6262}") 2>/dev/null; then break; fi
  sleep 0.25
done

OADS_WORK="$WORK/local" \
OADS_URI="tcp://127.0.0.1:${OADS_PORT:-6262}//$WORK/data" \
OADS_DATADIR="$WORK/data" \
OADS_WATCHER="$ROOT/tests/lock_watch" \
"$ROOT/tests/append_lock_tests"
RC=$?
echo "TEST-RC=$RC"
exit $RC
