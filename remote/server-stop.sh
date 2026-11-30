#!/usr/bin/env bash
# Stops the model server (and only ours), freeing VRAM and RAM.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$HERE/common.sh"
if [ -d "$RUN" ] && ! flock -n "$RUN/job.lock" true; then
  die "provisioning is still running, so a server would start again. Try again when it has finished"
fi
stop_server || die "the server does not exit"
nvidia-smi --query-gpu=index,memory.used --format=csv,noheader | sed 's/^/  GPU /'
