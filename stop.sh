#!/usr/bin/env bash
# Stop the rented instance, then check with vast.ai that it really stopped.
# Usage: ./stop.sh [--name NAME] [--instance ID] [MODE]
#   (no mode)   STOP the instance (same as --pause). GPU billing ends, DISK BILLING CONTINUES.
#               Files are kept, but someone else can rent the GPUs while it is stopped.
#   --destroy   DELETE the instance and all its files. All its billing ends. Next time you rent
#               a new one and start fresh. Asks for the instance ID first (--yes skips this).
#   --unload    only unload the model and close the tunnel. The instance KEEPS BILLING in full.
#   --tunnel    only close the tunnel. The model stays loaded, the instance KEEPS BILLING in full.
# Stopping and destroying need the vast CLI, logged in (vastai set api-key), and the instance ID.
# Exits 0 only if it worked. For stop and destroy, that means vast.ai's instance list confirms it.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"
ACTION=stop YES=0 OV_INSTANCE="" CHOSEN=""
choose() { [ -z "$CHOSEN" ] || [ "$CHOSEN" = "$1" ] || die "pick one of --pause, --destroy, --unload and --tunnel"; CHOSEN="$1"; ACTION="$1"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --name)     NAME="${2:?}"; shift 2 ;;
    --instance) OV_INSTANCE="${2:?}"; shift 2 ;;
    --pause)    choose stop; shift ;;
    --destroy)  choose destroy; shift ;;
    --unload)   choose unload; shift ;;
    --tunnel)   choose tunnel; shift ;;
    --yes)      YES=1; shift ;;
    -h|--help)  sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)          die "unknown option: $1" ;;
  esac
done
init_state
load_conn
SAVED_ID="$INSTANCE"
[ -n "$OV_INSTANCE" ] && INSTANCE="$OV_INSTANCE"
VAST="${VASTAI_BIN:-vastai}"
CONSOLE="https://console.vast.ai/instances/"

close_tunnel() {
  local f="$STATE_DIR/$NAME.tunnel.pid" pid
  pid="$(cat "$f" 2>/dev/null || true)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && ps -o args= -p "$pid" | grep -q 'tunnel\.sh'; then
    kill "$pid" && echo "[stop] tunnel closed (PID $pid)"
  fi
  rm -f "$f"
}

# Prints "gone" or the instance's actual_status. Fails if vast.ai's answer isn't a proper list: the CLI
# exits 0 on errors such as "requires login", and an error must never look like "gone".
vast_state() {
  "$VAST" show instances --raw 2>/dev/null < /dev/null | python3 -I -c '
import json, sys
try:
    rows = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
if not isinstance(rows, list) or not all(isinstance(r, dict) and "id" in r for r in rows):
    sys.exit(1)
hit = [r for r in rows if str(r["id"]) == sys.argv[1]]
print((hit[0].get("actual_status") or "unknown") if hit else "gone")' "$INSTANCE"
}

still_billing() { # message
  { echo
    echo "!!! NOT CONFIRMED: INSTANCE ${INSTANCE:-(ID unknown)} MAY STILL BE BILLING !!!"
    echo "    $1"
    echo "    Check it, and stop or destroy it, at $CONSOLE"
    echo "    API key setup: README.md, step 3"; } >&2
  exit 1
}

case "$ACTION" in
  tunnel)
    close_tunnel
    echo "[stop] the model is still loaded. THE INSTANCE IS STILL BILLING."
    exit 0 ;;
  unload)
    need_conn; ssh_opts
    close_tunnel
    vssh "bash $ROOT/remote/server-stop.sh" || die "could not unload the model. THE INSTANCE IS STILL BILLING."
    echo "[stop] model unloaded. THE INSTANCE IS STILL BILLING. ./stop.sh ends GPU billing, ./stop.sh --destroy ends all of it."
    exit 0 ;;
esac

# Check everything first. Until the request is sent, a failure leaves the model and tunnel running.
[[ "$INSTANCE" =~ ^[0-9]+$ ]] || still_billing "Nothing was changed: no instance ID is saved. Add --instance ID."
vast_cli || still_billing "Nothing was changed: the vast CLI isn't installed (uv tool install vastai && vastai set api-key)."
state="$(vast_state)" || still_billing "Nothing was changed: can't read your instance list. Not logged in? Run: vastai set api-key"
[ "$state" != gone ] || still_billing "Nothing was changed: this vast.ai account has no instance $INSTANCE. Wrong ID or account, or already destroyed?"
echo "[stop] instance $INSTANCE is '$state'"

if [ "$ACTION" = destroy ] && [ "$YES" = 0 ]; then
  printf 'Permanently delete instance %s and ALL its files, including downloaded models? Type the ID to confirm: ' "$INSTANCE"
  read -r answer || answer=""
  [ "$answer" = "$INSTANCE" ] || die "not confirmed. Nothing was changed, so billing continues."
fi

is_done() {
  if [ "$ACTION" = destroy ]; then [ "$1" = gone ]
  else [ "$1" = exited ] || [ "$1" = stopped ]; fi
}
if ! is_done "$state"; then
  # The exit code proves nothing, so it is ignored. "y" answers destroy's prompt, confirmed above.
  "$VAST" "$ACTION" instance "$INSTANCE" <<<y || true
  echo
fi
# Only this instance's tunnel: --instance can name a different one than the saved connection.
if [ -z "$SAVED_ID" ] || [ "$SAVED_ID" = "$INSTANCE" ]; then close_tunnel; fi

limit="${VAST_STOP_TIMEOUT:-180}" poll="${VAST_STOP_POLL:-5}" t0=$SECONDS
until is_done "$state"; do
  [ $((SECONDS - t0)) -lt "$limit" ] || still_billing "After ${limit}s, vast.ai still reports: $state"
  echo "[stop] waiting for vast.ai to confirm ($state)..."
  sleep "$poll"
  state="$(vast_state)" || state="no readable answer"
done

if [ "$ACTION" = destroy ]; then
  if [ "$SAVED_ID" = "$INSTANCE" ]; then rm -f "$CONN" "$KNOWN" "$STATE_DIR/$NAME.meta"; fi
  echo "[stop] CONFIRMED: instance $INSTANCE is gone, and so is its billing. (Separately rented volumes bill on their own.)"
  echo "[stop] Next time: rent a new instance, then ./start.sh <profile> --instance NEW_ID --ssh 'ssh -p PORT root@HOST'"
else
  echo "[stop] CONFIRMED: instance $INSTANCE is stopped ($state). GPU billing has ended."
  echo "[stop] DISK BILLING CONTINUES until you run ./stop.sh --destroy."
  echo "[stop] To resume, if the GPUs are still free: vastai start instance $INSTANCE, wait until it is running,"
  echo "[stop] then ./start.sh <profile> (its SSH port may change, the vast CLI finds the new one)."
fi
