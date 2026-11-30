#!/usr/bin/env bash
# Close the tunnel and, depending on the option, stop what runs (and bills) on vast.ai.
# Usage: ./stop.sh [--name NAME] [--instance ID] [MODE]
#   (no mode)     close the tunnel and unload the model. The instance KEEPS BILLING in full.
#   --tunnel      close the tunnel only. The model stays loaded.
#   --pause       stop the instance. GPU billing ends, DISK BILLING CONTINUES, files are kept.
#                 The GPUs can be rented by someone else, so you may not get them back.
#   --destroy     delete the instance and everything on it. All billing ends. Asks first (--yes skips).
# --pause and --destroy need the vast CLI and the instance ID. You can also use vast.ai > Instances.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"
ACTION=server YES=0 OV_INSTANCE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --name)     NAME="${2:?}"; shift 2 ;;
    --instance) OV_INSTANCE="${2:?}"; shift 2 ;;
    --tunnel)   ACTION=tunnel; shift ;;
    --pause)    ACTION=pause; shift ;;
    --destroy)  ACTION=destroy; shift ;;
    --yes)      YES=1; shift ;;
    -h|--help)  sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)          die "unknown option: $1" ;;
  esac
done
init_state
load_conn
[ -n "$OV_INSTANCE" ] && INSTANCE="$OV_INSTANCE"
VAST="${VASTAI_BIN:-vastai}"

# Check everything before touching anything, so a refused --destroy leaves the model running.
if [ "$ACTION" = pause ] || [ "$ACTION" = destroy ]; then
  [[ "$INSTANCE" =~ ^[0-9]+$ ]] || die "--$ACTION needs --instance ID (vast.ai > Instances). NOTHING was changed, billing continues."
  vast_cli || die "--$ACTION needs the vast CLI (uv tool install vastai && vastai set api-key <KEY>). NOTHING was changed, billing continues."
  "$VAST" show instance "$INSTANCE" || die "can't look up instance $INSTANCE. NOTHING was changed."
fi
if [ "$ACTION" = destroy ] && [ "$YES" = 0 ]; then
  printf 'Permanently delete instance %s and all its files? Type the ID to confirm: ' "$INSTANCE"
  read -r answer || answer=""
  [ "$answer" = "$INSTANCE" ] || die "not confirmed. NOTHING was changed, billing continues."
fi

PIDFILE="$STATE_DIR/$NAME.tunnel.pid"
pid="$(cat "$PIDFILE" 2>/dev/null || true)"
if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && ps -o args= -p "$pid" | grep -q 'tunnel\.sh'; then
  kill "$pid" && echo "[stop] tunnel closed (PID $pid)"
fi
rm -f "$PIDFILE"

case "$ACTION" in
  tunnel)
    echo "[stop] the model is still loaded. THE INSTANCE IS STILL BILLING." ;;
  server)
    need_conn; ssh_opts
    vssh "bash $ROOT/remote/server-stop.sh" || die "could not stop the server. THE INSTANCE IS STILL BILLING."
    echo "[stop] model unloaded. THE INSTANCE IS STILL BILLING: use --pause or --destroy to end GPU billing." ;;
  pause|destroy)
    verb=stop; [ "$ACTION" = destroy ] && verb=destroy
    if [ "$verb" = destroy ]; then "$VAST" destroy instance "$INSTANCE" <<<y   # (answers a prompt, in CLI versions that have one)
    else "$VAST" stop instance "$INSTANCE"; fi
    sleep 5
    echo; echo "[stop] what vast.ai reports now (the CLI can exit 0 on failure, so read this):"
    "$VAST" show instances || echo "[stop] could not list instances: check vast.ai yourself"
    if [ "$verb" = stop ]; then
      echo "[stop] disk storage still bills while the instance exists. --destroy ends all billing."
    else
      echo "[stop] instance $INSTANCE must be gone from the list above. If it is still there, it is STILL BILLING."
    fi ;;
esac
