#!/usr/bin/env bash
# follow.sh <first line>: prints the provisioning log from that line on, then "@@RC=<code>" when it ends.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$HERE/common.sh"
tail -n "+$1" -f "$RUN/provision.log" &
t=$!
trap 'kill $t 2>/dev/null' EXIT
while [ ! -f "$RUN/rc" ]; do
  kill -0 "$t" 2>/dev/null && kill -0 "$PPID" 2>/dev/null || exit 1
  if flock -n "$RUN/job.lock" true && sleep 1 && [ ! -f "$RUN/rc" ]; then
    sleep 1; kill "$t"; wait "$t" 2>/dev/null
    echo "  the job ended without a result (instance restarted, or out of memory?)"; echo "@@RC=44"; exit 0
  fi
  sleep 1
done
sleep 2   # let tail print the last lines
kill "$t" 2>/dev/null; wait "$t" 2>/dev/null
echo "@@RC=$(cat "$RUN/rc")"
