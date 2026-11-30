#!/usr/bin/env bash
# GPU, RAM and disk use, server state and the end of the server log.
# Usage: ./status.sh [--name NAME] [--lines 30]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"
LINES_N=30
while [ $# -gt 0 ]; do
  case "$1" in
    --name)  NAME="${2:?}"; shift 2 ;;
    --lines) LINES_N="${2:?}"; shift 2 ;;
    -h|--help) sed -n '2,3p' "$0" | sed 's/^# //'; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done
[[ "$LINES_N" =~ ^[0-9]+$ ]] || die "bad --lines"
init_state; need_conn; ssh_opts
vssh "nvidia-smi --query-gpu=index,name,memory.used,memory.total,utilization.gpu,temperature.gpu,power.draw --format=csv
  echo; free -g | head -n 2; df -h /workspace | tail -n 1; echo
  if curl -sf -m 5 http://127.0.0.1:$REMOTE_PORT/v1/models >/dev/null; then echo 'server: UP'; else echo 'server: not answering'; fi
  echo '--- server log'; tail -n $LINES_N $ROOT/run/server.log 2>/dev/null || true"
