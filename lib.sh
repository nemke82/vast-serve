# shellcheck shell=bash
# Shared by start.sh, tunnel.sh, status.sh and stop.sh. Source it, don't run it.
# Connection details live in $STATE_DIR (mode 0700), never in the repo.
STATE_DIR="${VAST_SERVE_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/vast-serve}"
# shellcheck disable=SC2034  # used by the scripts that source this file
ROOT=/workspace/vast-serve     # on the instance
# shellcheck disable=SC2034
REMOTE_PORT=18290              # on the instance, 127.0.0.1 only
NAME="${NAME:-default}"
SSH_USER="" SSH_HOST="" SSH_PORT="" INSTANCE=""

die() { echo "[vast-serve] $*" >&2; exit 1; }

init_state() {
  [[ "$NAME" =~ ^[A-Za-z0-9_-]+$ ]] || die "bad --name '$NAME' (letters, digits, - and _ only)"
  mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"
  CONN="$STATE_DIR/$NAME.conn"
  KNOWN="$STATE_DIR/$NAME.known_hosts"
}

# Accepts what vast.ai shows ("ssh -p 12345 root@1.2.3.4 -L 8080:localhost:8080"),
# "ssh://root@host:port" or "root@host:port". Sets SSH_USER / SSH_HOST / SSH_PORT.
parse_ssh() {
  local s="$1" target="" port="" i
  local -a w
  read -r -a w <<<"$s"
  if [ "${w[0]:-}" = ssh ]; then
    for ((i = 1; i < ${#w[@]}; i++)); do
      case "${w[i]}" in
        -p)      i=$((i + 1)); port="${w[i]:-}" ;;
        -p[0-9]*) port="${w[i]#-p}" ;;
        -L|-i|-o) i=$((i + 1)) ;;
        -*)      ;;
        *@*)     target="${w[i]}" ;;
      esac
    done
  else
    s="${s#ssh://}"; target="${s%:*}"; port="${s##*:}"
  fi
  SSH_USER="${target%@*}"; SSH_HOST="${target##*@}"; SSH_PORT="$port"
  [[ "$target" == *@* && "$SSH_USER" =~ ^[a-z_][a-z0-9_-]*$ && "$SSH_HOST" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ &&
     "$SSH_PORT" =~ ^[0-9]{1,5}$ ]] || { echo "[vast-serve] can't read an SSH address from: $1" >&2; return 1; }
}

vast_cli() { command -v "${VASTAI_BIN:-vastai}" >/dev/null 2>&1; }

# SSH address of an instance, always fresh: `vastai ssh-url` caches direct ports, which change on restart.
# Returns non-zero (after saying why) and leaves the current address alone when the lookup fails.
resolve_instance() {
  local url
  url="$(lookup_instance)" || return 1
  parse_ssh "$url"
}

lookup_instance() (   # a subshell: die only ends the lookup
  vast_cli || die "--instance needs the vast CLI: uv tool install vastai && vastai set api-key"
  json="$("${VASTAI_BIN:-vastai}" show instance "$INSTANCE" --raw)" || die "vastai show instance $INSTANCE failed (logged in? vastai set api-key)"
  url="$(python3 -I -c '
import json, sys
d = json.load(sys.stdin)
d = d.get("instances", d) or sys.exit("instance not found")
p = (d.get("ports") or {}).get("22/tcp")
if p and d.get("public_ipaddr"):
    print("root@%s:%s" % (d["public_ipaddr"].strip(), p[0]["HostPort"]))
elif d.get("ssh_host") and d.get("ssh_port"):
    print("root@%s:%d" % (d["ssh_host"], int(d["ssh_port"]) + ("jupyter" in (d.get("image_runtype") or ""))))
else:
    sys.exit("no SSH address yet (status: %s)" % d.get("actual_status"))
' <<<"$json" 2>/dev/null)" || die "could not get an SSH address for instance $INSTANCE (logged in? vastai set api-key)"
  echo "$url"
)

load_conn() {
  # shellcheck disable=SC1090
  [ -f "$CONN" ] && . "$CONN"
  return 0
}

save_conn() {
  local old=""
  # shellcheck disable=SC1090
  [ -f "$CONN" ] && old="$(. "$CONN" 2>/dev/null; echo "$SSH_HOST:$SSH_PORT")"
  # vast reuses host:port pairs for different containers. A new target starts with no known key.
  [ "$old" = "$SSH_HOST:$SSH_PORT" ] || rm -f "$KNOWN"
  (umask 077; printf 'SSH_USER=%q\nSSH_HOST=%q\nSSH_PORT=%q\nINSTANCE=%q\n' \
    "$SSH_USER" "$SSH_HOST" "$SSH_PORT" "$INSTANCE" > "$CONN")
}

need_conn() {
  load_conn
  [ -n "$SSH_HOST" ] || die "no instance saved as '$NAME'. Run ./start.sh <profile> --ssh 'ssh -p PORT root@HOST' first."
}

# Fills SSH_OPTS. VAST_SSH_KEY is optional: without it ssh uses your agent and default keys.
ssh_opts() {
  SSH_OPTS=(-p "$SSH_PORT" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$KNOWN"
            -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=20
            -o ServerAliveInterval=20 -o ServerAliveCountMax=3)
  [ -n "${VAST_SSH_KEY:-}" ] && SSH_OPTS+=(-i "$VAST_SSH_KEY" -o IdentitiesOnly=yes)
  return 0
}

vssh() { ssh "${SSH_OPTS[@]}" "$SSH_USER@$SSH_HOST" "$@"; }
