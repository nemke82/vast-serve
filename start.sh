#!/usr/bin/env bash
# Serve a model on a vast.ai instance you have already rented, tunnelled to http://127.0.0.1:<PORT>
# (OpenAI /v1 + Anthropic /v1/messages + web UI at /).
#
# Usage:
#   ./start.sh <profile> --ssh 'ssh -p 12345 root@1.2.3.4'   first run (paste it from vast.ai)
#   ./start.sh <profile> [--instance ID] [--ctx N] [--port 18300] [--name NAME] [--no-vision] [--bg]
#   ./start.sh --check [--ssh '...' | --instance ID]         hardware check only, changes nothing else
#   ./start.sh --list
#
# This never rents anything. Work on the instance survives a dropped connection: run the same
# command again to re-attach. Set VAST_SSH_KEY=/path/to/key to choose the SSH key.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

LLAMA_TAG="${LLAMA_TAG:-b12816}"
MAYA_COMMIT="${MAYA_COMMIT:-38f1b77fdf4230abe6cffd8d6ea2a4b59ec01dda}"   # v1.1.86
PROFILE="" LOCAL_PORT=18300 MODE=fg CHECK=0 OV_CTX="" OV_SSH="" OV_INSTANCE="" VISION=1

list_profiles() {
  local f
  for f in "$SCRIPT_DIR"/profiles/*.env; do
    ( DESC=""; # shellcheck disable=SC1090
      . "$f"; printf '%-14s %s\n' "$(basename "$f" .env)" "$DESC" )
  done
}

while [ $# -gt 0 ]; do
  case "$1" in
    --list|-l)  list_profiles; exit 0 ;;
    --ssh)      OV_SSH="${2:?}"; shift 2 ;;
    --instance) OV_INSTANCE="${2:?}"; shift 2 ;;
    --ctx)      OV_CTX="${2:?}"; shift 2 ;;
    --port)     LOCAL_PORT="${2:?}"; shift 2 ;;
    --name)     NAME="${2:?}"; shift 2 ;;
    --bg)       MODE=--bg; shift ;;
    --no-vision) VISION=0; shift ;;
    --check)    CHECK=1; shift ;;
    -h|--help)  sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*)         die "unknown option: $1" ;;
    *)          PROFILE="$1"; shift ;;
  esac
done
init_state
[[ "$LOCAL_PORT" =~ ^[0-9]+$ ]] || die "bad --port: $LOCAL_PORT"

DESC="" ENGINE="" HF_REPO="" HF_REV="main" HF_FILE="" MODEL_NAME="" CTX="" MMPROJ_FILE="" EXTRA_ARGS=""
SIZE_GB=0 POOL_GB=0 MIN_VRAM_GB=0
if [ "$CHECK" = 0 ] || [ -n "$PROFILE" ]; then
  [ -n "$PROFILE" ] || { echo "Pick a profile:" >&2; list_profiles >&2; exit 1; }
  [[ "$PROFILE" =~ ^[A-Za-z0-9_-]+$ && -f "$SCRIPT_DIR/profiles/$PROFILE.env" ]] || {
    echo "No such profile: $PROFILE" >&2; list_profiles >&2; exit 1; }
  # shellcheck disable=SC1090
  . "$SCRIPT_DIR/profiles/$PROFILE.env"
  [ -n "$OV_CTX" ] && CTX="$OV_CTX"
  case "$ENGINE" in
    maya)  req="HF_REPO MODEL_NAME CTX" ;;
    llama) req="HF_REPO HF_FILE MODEL_NAME CTX" ;;
    *)     die "profile $PROFILE: ENGINE must be maya or llama" ;;
  esac
  for v in $req; do [ -n "${!v}" ] || die "profile $PROFILE is missing $v"; done
  [[ "$CTX" =~ ^[0-9]+$ ]] || die "bad context length: $CTX"
fi

load_conn
if [ -n "$OV_SSH" ]; then
  # A manual address for a different box must not keep the old box's ID: stop.sh would act on it.
  INSTANCE="$OV_INSTANCE"
  parse_ssh "$OV_SSH" || exit 1
else
  [ -n "$OV_INSTANCE" ] && INSTANCE="$OV_INSTANCE"
  if [ -n "$INSTANCE" ]; then
    [[ "$INSTANCE" =~ ^[0-9]+$ ]] || die "--instance takes a numeric ID"
    if [ -n "$OV_INSTANCE" ]; then
      resolve_instance || exit 1
    elif vast_cli && ! resolve_instance; then
      echo "[start] using the saved address instead: $SSH_USER@$SSH_HOST:$SSH_PORT" >&2
    fi
  fi
fi
[[ -z "$INSTANCE" || "$INSTANCE" =~ ^[0-9]+$ ]] || die "--instance takes a numeric ID"
[ -n "$SSH_HOST" ] || die "which instance? Pass --ssh 'ssh -p PORT root@HOST' (vast.ai > Instances > Connect) or --instance ID"
save_conn
ssh_opts

echo "== vast-serve =="
printf '  %-10s %s\n' Instance "$SSH_USER@$SSH_HOST:$SSH_PORT${INSTANCE:+ (id $INSTANCE)}"
[ -n "$PROFILE" ] && printf '  %-10s %s\n' Profile "$PROFILE ($ENGINE)" Model "$HF_REPO" Alias "$MODEL_NAME" \
  Context "$CTX" Endpoint "127.0.0.1:$LOCAL_PORT"

vssh true || die "SSH failed. Is the instance running, and is your public key on it? Keys added to the vast
  account only reach NEW instances: use the key icon on the instance card, or
  vastai attach ssh <ID> \"\$(cat ~/.ssh/your_key.pub)\". Use VAST_SSH_KEY=/path to pick the private key."

# If provisioning is running, bash is still reading these scripts: unpack to a new dir and swap.
tar -C "$SCRIPT_DIR" -cf - remote | vssh "set -e; mkdir -p $ROOT/run $ROOT/models; d=\$(mktemp -d $ROOT/.up.XXXXXX)
  tar --no-same-owner -xf - -C \$d; rm -rf $ROOT/remote; mv \$d/remote $ROOT/remote; rmdir \$d"

if [ "$CHECK" = 1 ]; then
  vssh "$(printf 'SIZE_GB=%q POOL_GB=%q MIN_VRAM_GB=%q ENGINE=%q ' "$SIZE_GB" "$POOL_GB" "$MIN_VRAM_GB" "$ENGINE") bash $ROOT/remote/check.sh"
  exit $?
fi

job="$(printf '%s=%q ' ENGINE "$ENGINE" HF_REPO "$HF_REPO" HF_REV "$HF_REV" HF_FILE "$HF_FILE" \
  MODEL_NAME "$MODEL_NAME" CTX "$CTX" MMPROJ_FILE "$MMPROJ_FILE" EXTRA_ARGS "$EXTRA_ARGS" \
  SIZE_GB "$SIZE_GB" POOL_GB "$POOL_GB" MIN_VRAM_GB "$MIN_VRAM_GB" \
  LLAMA_TAG "$LLAMA_TAG" MAYA_COMMIT "$MAYA_COMMIT" PORT "$REMOTE_PORT" VISION "$VISION")"
vssh "env $job bash $ROOT/remote/launch.sh" || die "could not start provisioning (see above)"
echo "  Ctrl+C is safe: the work continues on the instance (and so does billing)."

seen=0 rc="" fails=0
while [ -z "$rc" ]; do
  before=$seen
  while IFS= read -r line; do
    case "$line" in
      @@RC=*) rc="${line#@@RC=}" ;;
      *)      seen=$((seen + 1)); printf '%s\n' "$line" ;;
    esac
  done < <(vssh "bash $ROOT/remote/follow.sh $((seen + 1))" < /dev/null || true)
  [ -n "$rc" ] && break
  if [ "$seen" -gt "$before" ]; then fails=0; else fails=$((fails + 1)); fi
  [ "$fails" -lt 20 ] || die "lost contact with the instance. It may still be billing: check vast.ai, then re-run."
  echo "[start] connection dropped, re-attaching in 5s..." >&2
  sleep 5
done
[ "$rc" = 0 ] || die "provisioning failed (rc=$rc). The instance is STILL BILLING. Fix and re-run (downloads are
  kept), or see ./stop.sh --help"

(umask 077; printf 'MODEL_NAME=%q\nMODEL_CTX=%q\nMODEL_PROFILE=%q\n' "$MODEL_NAME" "$CTX" "$PROFILE" > "$STATE_DIR/$NAME.meta")
exec "$SCRIPT_DIR/tunnel.sh" --name "$NAME" --port "$LOCAL_PORT" "$MODE"
