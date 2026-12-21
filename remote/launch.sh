#!/usr/bin/env bash
# Starts provisioning detached, so a dropped SSH connection doesn't stop it. If the same job is
# already running, does nothing (start.sh then just follows its log).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$HERE/common.sh"
mkdir -p "$RUN" "$ROOT/models"
command -v flock >/dev/null || { apt-get -qq update && apt-get -qq install -y util-linux; } >/dev/null 2>&1
want="$ENGINE $HF_REPO@$HF_REV $HF_FILE $MODEL_NAME ctx=$CTX mmproj=$MMPROJ_FILE args=$EXTRA_ARGS llama=$LLAMA_TAG maya=$MAYA_COMMIT port=$PORT vision=${VISION:-1}"
exec 8> "$RUN/launch.lock"; flock 8
if ! flock -n "$RUN/job.lock" true; then
  [ "$(cat "$RUN/job" 2>/dev/null)" = "$want" ] || die "another job is already running: $(cat "$RUN/job"). Wait for it to finish."
  echo "  already in progress, re-attaching"
  exit 0
fi
if [ "$(cat "$RUN/rc" 2>/dev/null)" = 0 ] && [ "$(cat "$RUN/job" 2>/dev/null)" = "$want" ] &&
   [ -n "$(server_pids)" ] && curl -sf -o /dev/null -m 5 "http://127.0.0.1:$PORT/health"; then
  echo "  already serving this model, nothing to do (last log follows)"
  exit 0
fi
rm -f "$RUN/rc"
echo "$want" > "$RUN/job"
: > "$RUN/provision.log"
# -w, not -n: the check below briefly takes the same lock.
# -o: the lock is not inherited by the model server, which outlives this job.
# shellcheck disable=SC2016
setsid nohup flock -w 10 -o "$RUN/job.lock" bash -c \
  'rc=0; bash "$1" || rc=$?; echo "$rc" > "$2.tmp"; mv "$2.tmp" "$2"' _ "$HERE/provision-$ENGINE.sh" "$RUN/rc" \
  > "$RUN/provision.log" 2>&1 < /dev/null 8>&- &
for _ in $(seq 50); do   # wait until it holds the lock (or has already finished)
  { [ -f "$RUN/rc" ] || ! flock -n "$RUN/job.lock" true; } && { echo "  provisioning started"; exit 0; }
  sleep 0.1
done
die "provisioning did not start" "$RUN/provision.log"
