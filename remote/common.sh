# shellcheck shell=bash
# Sourced by the scripts that run on the instance.
ROOT="${VAST_SERVE_ROOT:-/workspace/vast-serve}"
RUN="$ROOT/run"
step() { printf '\n[%s] %s\n' "$1" "$2"; }
ok()   { printf '  ok: %s\n' "$1"; }
warn() { printf '  WARNING: %s\n' "$1"; }
die()  { printf '  FAIL: %s\n' "$1"; if [ -n "${2:-}" ] && [ -f "$2" ]; then echo "  --- end of $2"; tail -n 40 "$2"; fi; exit 42; }

# Memory this container may still use, in GiB: the host's MemAvailable or the cgroup limit (v2 or v1)
# minus what is used (reclaimable file cache doesn't count), whichever is lower.
# Prints "<GiB> host" or "<GiB> container".
ram_budget() {
  python3 -I - "${CGROUP_ROOT:-/sys/fs/cgroup}" "${MEMINFO:-/proc/meminfo}" <<'PY'
import os, sys
root, meminfo = sys.argv[1:3]
G = 1 << 30
host = next(int(l.split()[1]) * 1024 for l in open(meminfo) if l.startswith("MemAvailable:"))
def num(path):
    try:
        v = open(os.path.join(root, path)).read().strip()
        return None if v == "max" else int(v)
    except (OSError, ValueError):
        return None
def cache(path, key):
    try:
        return next(int(l.split()[1]) for l in open(os.path.join(root, path)) if l.split()[0] == key)
    except (OSError, StopIteration, ValueError):
        return 0
best, src = host, "host"
for lim, cur, stat, key in (("memory.max", "memory.current", "memory.stat", "inactive_file"),
                            ("memory/memory.limit_in_bytes", "memory/memory.usage_in_bytes",
                             "memory/memory.stat", "total_inactive_file")):
    limit = num(lim)
    if limit is None or limit >= 1 << 60:
        continue
    avail = max(0, limit - max(0, (num(cur) or 0) - cache(stat, key)))
    if avail < best:
        best, src = avail, "container"
print(best // G, src)
PY
}

# CPUs the container may use (CFS quota), empty when there is no limit.
cpu_quota() {
  local q p r="${CGROUP_ROOT:-/sys/fs/cgroup}"
  if [ -r "$r/cpu.max" ]; then read -r q p < "$r/cpu.max"
  elif [ -r "$r/cpu/cpu.cfs_quota_us" ]; then q="$(cat "$r/cpu/cpu.cfs_quota_us")"; p="$(cat "$r/cpu/cpu.cfs_period_us")"
  else return 0; fi
  [[ "$q" =~ ^[0-9]+$ && "$p" =~ ^[1-9][0-9]*$ ]] && echo $((q / p > 0 ? q / p : 1))
  return 0
}

# PIDs of our own servers, matched by what they run rather than by a loose name pattern.
server_pids() {
  local d exe cmd
  for d in /proc/[0-9]*; do
    exe="$(readlink "$d/exe" 2>/dev/null || true)"
    cmd="$({ tr '\0' ' ' < "$d/cmdline"; } 2>/dev/null || true)"
    case "$exe" in "$ROOT"/project-maya/build/*|"$ROOT"/project-maya/build-vision/*|"$ROOT"/llama/*) echo "${d#/proc/}"; continue ;; esac
    case "$cmd" in *python*" $ROOT/project-maya/serve/server.py "*) echo "${d#/proc/}" ;; esac
  done
}

stop_server() {
  local pids
  pids="$(server_pids)"
  [ -n "$pids" ] || return 0
  # shellcheck disable=SC2086
  kill $pids 2>/dev/null || true
  for _ in $(seq 45); do [ -z "$(server_pids)" ] && return 0; sleep 1; done
  pids="$(server_pids)"
  # shellcheck disable=SC2086
  [ -z "$pids" ] || kill -9 $pids 2>/dev/null || true
  sleep 2
  [ -z "$(server_pids)" ]
}

# start_server <command...>: detached, log in run/server.log, PID in SRV_PID.
start_server() {
  stop_server || die "the old server does not exit"
  if curl -s -o /dev/null -m 3 "http://127.0.0.1:$PORT/"; then die "port $PORT on the instance is used by another program"; fi
  setsid nohup "$@" > "$RUN/server.log" 2>&1 < /dev/null &
  SRV_PID=$!
}

# wait_server <seconds>: until the API is up AND a real completion works. /v1/models alone is not proof.
wait_server() {
  local t0=$SECONDS last=0 el body
  while true; do
    kill -0 "$SRV_PID" 2>/dev/null || die "the server exited while loading" "$RUN/server.log"
    # llama-server answers /v1/models while it is still loading; its /health is 503 until it is ready.
    curl -sf -o /dev/null -m 5 "http://127.0.0.1:$PORT/health" &&
      curl -sf -o /dev/null -m 5 "http://127.0.0.1:$PORT/v1/models" && break
    el=$((SECONDS - t0))
    [ "$el" -lt "$1" ] || die "not ready after $1s" "$RUN/server.log"
    if [ $((el / 30)) -gt "$last" ]; then last=$((el / 30)); echo "  still loading... ${el}s"; fi
    sleep 2
  done
  ok "loaded in $((SECONDS - t0))s"
  t0=$SECONDS
  body="$(python3 -I -c 'import json,sys; print(json.dumps({"model": sys.argv[1], "max_tokens": 16,
    "messages": [{"role": "user", "content": "Say hello."}]}))' "$MODEL_NAME")"
  curl -sf -m 300 "http://127.0.0.1:$PORT/v1/chat/completions" -H 'Content-Type: application/json' \
    -d "$body" > "$RUN/smoke.json" || die "the API is up but a test completion failed" "$RUN/server.log"
  python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if (d.get("usage") or {}).get("completion_tokens", 0) > 0 else 1)' \
    "$RUN/smoke.json" || die "the test completion returned no tokens" "$RUN/smoke.json"
  ok "test completion worked ($((SECONDS - t0))s)"
  nvidia-smi --query-gpu=index,name,memory.used,memory.total --format=csv,noheader | sed 's/^/  GPU /'
}

setup_venv() {
  [ -x "$ROOT/venv/bin/pip" ] && "$ROOT/venv/bin/pip" --version >/dev/null 2>&1 || {
    rm -rf "$ROOT/venv"
    python3 -m venv "$ROOT/venv" || {
      apt-get -qq update && apt-get -qq install -y python3-venv
      rm -rf "$ROOT/venv"; python3 -m venv "$ROOT/venv"
    }
  } >> "$RUN/deps.log" 2>&1 || die "could not create a Python venv" "$RUN/deps.log"
  "$ROOT/venv/bin/pip" -q install "$@" >> "$RUN/deps.log" 2>&1 || die "pip install failed" "$RUN/deps.log"
}
