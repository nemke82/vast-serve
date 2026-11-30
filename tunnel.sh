#!/usr/bin/env bash
# Self-healing SSH tunnel 127.0.0.1:<PORT> -> the model server on the instance.
# Usage: ./tunnel.sh [--name NAME] [--port 18300] [--bg]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"
LOCAL_PORT=18300 MODE=fg
while [ $# -gt 0 ]; do
  case "$1" in
    --name) NAME="${2:?}"; shift 2 ;;
    --port) LOCAL_PORT="${2:?}"; shift 2 ;;
    --bg)   MODE=--bg; shift ;;
    fg)     shift ;;
    -h|--help) sed -n '2,3p' "$0" | sed 's/^# //'; exit 0 ;;
    *)      die "unknown option: $1" ;;
  esac
done
init_state; need_conn; ssh_opts
PIDFILE="$STATE_DIR/$NAME.tunnel.pid" LOG="$STATE_DIR/$NAME.tunnel.log"
MODEL_NAME="?" MODEL_CTX="?" MODEL_PROFILE="?"
# shellcheck disable=SC1090
[ -f "$STATE_DIR/$NAME.meta" ] && . "$STATE_DIR/$NAME.meta"

probe() { curl -sf -m 5 "http://127.0.0.1:${LOCAL_PORT}/v1/models" >/dev/null 2>&1; }
is_tunnel() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null && ps -o args= -p "$1" 2>/dev/null | grep -q 'tunnel\.sh'; }

wait_ready() { # pid seconds
  local t0=$SECONDS
  while [ $((SECONDS - t0)) -lt "$2" ]; do
    kill -0 "$1" 2>/dev/null || return 2
    probe && { sleep 1; kill -0 "$1" 2>/dev/null || return 2; return 0; }
    sleep 1
  done
  return 1
}

summary() {
  cat <<TXT

== READY: $MODEL_NAME ($MODEL_PROFILE, ctx $MODEL_CTX), $1 ==
  OpenAI     http://127.0.0.1:${LOCAL_PORT}/v1   (key: any string, e.g. sk-local)
  Anthropic  http://127.0.0.1:${LOCAL_PORT}      (/v1/messages)
  Web UI     http://127.0.0.1:${LOCAL_PORT}/

  CLAUDE_CONFIG_DIR=~/.claude-vast ANTHROPIC_API_KEY= ANTHROPIC_BASE_URL=http://127.0.0.1:${LOCAL_PORT} ANTHROPIC_AUTH_TOKEN=sk-local \\
  ANTHROPIC_MODEL=$MODEL_NAME ANTHROPIC_DEFAULT_HAIKU_MODEL=$MODEL_NAME \\
  CLAUDE_CODE_MAX_CONTEXT_TOKENS=$MODEL_CTX claude --permission-mode manual

  Codex, OpenCode, Aider and all Claude Code settings: see README.md

  The instance BILLS until you stop or destroy it:
    $SCRIPT_DIR/stop.sh             stop it: files kept, DISK STILL BILLS
    $SCRIPT_DIR/stop.sh --destroy   delete it and all its files, all its billing ends
TXT
}

if [ "$MODE" = --bg ]; then
  old="$(cat "$PIDFILE" 2>/dev/null || true)"
  if is_tunnel "$old"; then   # replace it: the address or port may have changed
    kill "$old"; for _ in 1 2 3 4 5; do kill -0 "$old" 2>/dev/null || break; sleep 1; done
  fi
  probe && die "something else already answers on 127.0.0.1:$LOCAL_PORT (use --port)"
  TUNNEL_QUIET=1 nohup "$SCRIPT_DIR/tunnel.sh" --name "$NAME" --port "$LOCAL_PORT" > "$LOG" 2>&1 < /dev/null &
  pid=$!
  echo "$pid" > "$PIDFILE"
  rc=0; wait_ready "$pid" 60 || rc=$?
  case "$rc" in
    0) summary "background PID $pid" ;;
    2) cat "$LOG" >&2; rm -f "$PIDFILE"; die "the tunnel died" ;;
    *) echo "[tunnel] running (PID $pid) but no answer yet. Log: $LOG, server: $SCRIPT_DIR/status.sh"; exit 1 ;;
  esac
  exit 0
fi

SSH_PID="" first=1
trap '[ -n "$SSH_PID" ] && kill "$SSH_PID" 2>/dev/null; echo "[tunnel] closed (the instance is still running and billing)"; exit 0' INT TERM
while true; do
  ssh "${SSH_OPTS[@]}" -N -o ExitOnForwardFailure=yes \
    -L "127.0.0.1:${LOCAL_PORT}:127.0.0.1:${REMOTE_PORT}" "$SSH_USER@$SSH_HOST" < /dev/null &
  SSH_PID=$!
  if wait_ready "$SSH_PID" 60; then
    if [ "$first" = 1 ]; then
      [ "${TUNNEL_QUIET:-0}" = 1 ] || summary "foreground, Ctrl+C closes only the tunnel"
    else
      echo "[tunnel] reconnected $(date +%T)"
    fi
    first=0
  fi
  wait "$SSH_PID" || true
  SSH_PID=""
  echo "[tunnel] disconnected $(date +%T), retrying in 3s"
  sleep 3 & wait $! || true
done
