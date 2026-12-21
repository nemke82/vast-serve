#!/usr/bin/env bash
# Offline tests: no GPU, no vast.ai account, no network. Usage: tests/test.sh
# With MAYA_SRC=/path/to/project-maya also checks the config against Maya's own server code.
# shellcheck disable=SC2034,SC1090,SC1091,SC2016,SC2030,SC2031
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0 n=0
is() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }

export VAST_SERVE_STATE="$T/state"
addr() { ( . ./lib.sh; parse_ssh "$1" 2>/dev/null && echo "$SSH_USER@$SSH_HOST:$SSH_PORT" || echo refused ); }
is "vast.ai command"   "$(addr 'ssh -p 12345 root@1.2.3.4 -L 8080:localhost:8080')" root@1.2.3.4:12345
is "port after host"   "$(addr 'ssh root@ssh5.vast.ai -i ~/.ssh/k -p 10882')" root@ssh5.vast.ai:10882
is "ssh url"           "$(addr 'ssh://root@1.2.3.4:40022')" root@1.2.3.4:40022
is "no port"           "$(addr 'root@1.2.3.4')" refused
is "option injection"  "$(addr 'root@-oProxyCommand=x:22')" refused
is "shell injection"   "$(addr 'root@a;id:22')" refused
is "pasted garbage"    "$(addr 'hello')" refused

mkdir -p "$T/v2" "$T/v1/memory" "$T/none" "$T/v1/cpu"
echo "MemAvailable: $((200 * 1048576)) kB" > "$T/meminfo"
G=1073741824
echo $((64 * G)) > "$T/v2/memory.max"; echo $((30 * G)) > "$T/v2/memory.current"; echo "inactive_file $((20 * G))" > "$T/v2/memory.stat"
echo "800000 100000" > "$T/v2/cpu.max"
echo $((96 * G)) > "$T/v1/memory/memory.limit_in_bytes"; echo $((6 * G)) > "$T/v1/memory/memory.usage_in_bytes"; echo "total_inactive_file 0" > "$T/v1/memory/memory.stat"
echo -1 > "$T/v1/cpu/cpu.cfs_quota_us"; echo 100000 > "$T/v1/cpu/cpu.cfs_period_us"
ram() { ( . remote/common.sh; CGROUP_ROOT="$T/$1" MEMINFO="$T/meminfo" ram_budget ); }
cpu() { ( . remote/common.sh; CGROUP_ROOT="$T/$1" cpu_quota ); }
is "RAM cgroup v2"     "$(ram v2)" "54 container"
is "RAM cgroup v1"     "$(ram v1)" "90 container"
is "RAM no limit"      "$(ram none)" "200 host"
is "CPU quota v2"      "$(cpu v2)" 8
is "CPU no quota v1"   "$(cpu v1)" ""

cfg() { env -i PATH="$PATH" ROOT=/r PACK=/p CTX=131072 DFLASH=/d.gguf MODEL_NAME=m GPUS=0,1,2,3 LIB_DIRS=:/c/lib64 \
  PORT=18290 NPROC=64 EXTRA_ARGS="" "$@" python3 -I remote/maya_config.py "$T/c.json" &&
  python3 -I -c 'import json,sys; c=json.load(open(sys.argv[1])); print(c["gpu"], c["env"], "k8v4" in c["args"], c["args"][c["args"].index("--kv")+1])' "$T/c.json"; }
is "config, host RAM"  "$(cfg RAM_GB=200 RAM_SRC=host CPU_QUOTA=)" "[0, 1, 2, 3] {} False int8"
is "config, limits"    "$(cfg RAM_GB=54 RAM_SRC=container CPU_QUOTA=16)" "[0, 1, 2, 3] {'MAYA_GLM_RAM_GB': '38', 'MAYA_GLM_CPU_LANE': '8'} False int8"
is "config fits max_tokens" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["fit_max_tokens"])' "$T/c.json")" True
vis() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])).get("vision"); print(v and (v["exe"], v["mmproj"], v["model"], v["gpu"]))' "$T/c.json"; }
cfg RAM_GB=200 RAM_SRC=host CPU_QUOTA= >/dev/null
is "config, pictures off" "$(vis)" None
cfg RAM_GB=200 RAM_SRC=host CPU_QUOTA= VISION_EXE=/r/v VISION_MMPROJ=/r/m.gguf VISION_VOCAB=/r/t.gguf >/dev/null
is "config, pictures on"  "$(vis)" "('/r/v', '/r/m.gguf', '/r/t.gguf', True)"
if [ -n "${MAYA_SRC:-}" ]; then
  out="$(cd "$MAYA_SRC" && PYTHONPATH="tools:." python3 -c '
import json, sys
from serve import server as s
c = json.load(open(sys.argv[1])); a = s.engine_args(c)
print(a[a.index("--layer-split") + 1], s.child_env(c)["CUDA_VISIBLE_DEVICES"])' "$T/c.json" 2>&1 | tail -n 1)"
  is "Maya splits over 4 GPUs" "$out" "auto 0,1,2,3"
fi

for f in profiles/*.env; do
  r="$(ENGINE="" HF_REPO="" MODEL_NAME="" CTX="" HF_FILE=""; . "$f"
    [ -n "$HF_REPO" ] && [ -n "$MODEL_NAME" ] && [ -n "$CTX" ] && { [ "$ENGINE" = maya ] || [ -n "$HF_FILE" ]; } && echo ok)"
  is "$f" "$r" ok
done

# Detached job: start, attach to it from a second call, and follow it to the end.
export VAST_SERVE_ROOT="$T/root"
mkdir -p "$T/root"; cp -r remote "$T/root/remote"
printf 'echo one; sleep 3; echo two; exit "${WANT_RC:-0}"\n' > "$T/root/remote/provision-fake.sh"
job() { env ENGINE=fake HF_REPO="${REPO:-r}" HF_REV=v HF_FILE="" MODEL_NAME=m CTX=1 MMPROJ_FILE="" EXTRA_ARGS="" \
  LLAMA_TAG=t MAYA_COMMIT=c PORT=1 "$@" bash "$T/root/remote/launch.sh"; }
is "job starts"        "$(job WANT_RC=7 | xargs)" "provisioning started"
is "job re-attaches"   "$(job | xargs)" "already in progress, re-attaching"
is "other job refused" "$(REPO=other job | grep -c 'another job is already running')" 1
is "job followed"      "$(bash "$T/root/remote/follow.sh" 1 | xargs)" "one two @@RC=7"
is "follow resumes"    "$(bash "$T/root/remote/follow.sh" 2 | xargs)" "two @@RC=7"
rm -f "$T/root/run/rc"
is "lost job noticed"  "$(bash "$T/root/remote/follow.sh" 3 | tail -n 1)" "@@RC=44"

# stop.sh: a fake vast CLI that always exits 0, like the real one. MODE sets how it behaves.
mkdir -p "$T/bin" "$VAST_SERVE_STATE"
cat > "$T/bin/vastai" <<'FAKE'
#!/usr/bin/env bash
D="$(dirname "$0")/.."; mode="$(cat "$D/mode")"
case "$1 $2" in
  "show instances")
    case "$mode" in
      loggedout) echo '{"error": true, "status_code": 403, "msg": "This action requires login."}' ;;
      blind) [ -s "$D/vast.calls" ] && echo '{"error": true}' || cat "$D/list" ;;
      *) cat "$D/list" ;;
    esac ;;
  "stop instance")
    echo "stop $3" >> "$D/vast.calls"
    [ "$mode" = ignored ] || echo '[{"id": 7, "actual_status": "running"}, {"id": 42, "actual_status": "exited"}]' > "$D/list" ;;
  "destroy instance")
    read -r a; [ "$a" = y ] || exit 0
    echo "destroy $3" >> "$D/vast.calls"
    other=7; [ "$3" = 7 ] && other=42
    [ "$mode" = ignored ] || echo "[{\"id\": $other, \"actual_status\": \"running\"}]" > "$D/list" ;;
esac
exit 0
FAKE
chmod +x "$T/bin/vastai"
export VASTAI_BIN="$T/bin/vastai" VAST_STOP_TIMEOUT=2 VAST_STOP_POLL=1
BOTH='[{"id": 7, "actual_status": "running"}, {"id": 42, "actual_status": "running"}]'
# stop MODE ANSWER ARGS... prints "<exit code> <calls> <confirmed?> <saved connection kept?>"
stop() {
  local mode="$1" answer="$2" out rc=0; shift 2
  echo "$mode" > "$T/mode"; : > "$T/vast.calls"
  echo "${LIST:-$BOTH}" > "$T/list"
  printf 'SSH_USER=root\nSSH_HOST=192.0.2.1\nSSH_PORT=2222\nINSTANCE=42\n' > "$VAST_SERVE_STATE/st.conn"
  out="$(echo "$answer" | ./stop.sh --name st "$@" 2>&1)" || rc=$?
  echo "$rc $(paste -sd, "$T/vast.calls") $(grep -q 'CONFIRMED: instance' <<<"$out" && echo confirmed || echo no) $([ -f "$VAST_SERVE_STATE/st.conn" ] && echo kept || echo removed)" | tr -s ' '
}
is "stop by default"            "$(stop ok '')"                  "0 stop 42 confirmed kept"
is "--pause is the same"        "$(stop ok '' --pause)"          "0 stop 42 confirmed kept"
is "stop ignored by vast"       "$(stop ignored '')"             "1 stop 42 no kept"
is "stop, list then unreadable" "$(stop blind '')"               "1 stop 42 no kept"
is "stop when logged out"       "$(stop loggedout '')"           "1 no kept"
is "stop an unknown ID"         "$(stop ok '' --instance 99)"    "1 no kept"
is "already stopped"            "$(LIST='[{"id": 42, "actual_status": "exited"}]' stop ok '')" "0 confirmed kept"
is "stop with an empty list"    "$(LIST='[]' stop ok '')"        "1 no kept"
is "destroy not confirmed"      "$(stop ok y --destroy)"         "1 no kept"
is "destroy confirmed"          "$(stop ok 42 --destroy)"        "0 destroy 42 confirmed removed"
is "destroy --yes"              "$(stop ok '' --destroy --yes)"  "0 destroy 42 confirmed removed"
is "destroy ignored by vast"    "$(stop ignored 42 --destroy)"   "1 destroy 42 no kept"
is "destroy, list unreadable"   "$(stop blind 42 --destroy)"     "1 destroy 42 no kept"
is "destroy keeps another box"  "$(stop ok 7 --destroy --instance 7 | cut -d' ' -f2-3,5-)" "destroy 7 kept"
is "--tunnel calls nothing"     "$(stop ok '' --tunnel)"         "0 no kept"
is "conflicting modes refused"  "$(stop ok 42 --tunnel --destroy)" "1 no kept"
is "stop without the CLI"       "$(VASTAI_BIN=/nonexistent stop ok '')" "1 no kept"
rm -f "$VAST_SERVE_STATE/st.conn"

# The CLI is installed but not logged in (it prints an error as text and exits 0).
printf '#!/bin/sh\necho "{\\"error\\": true}"; echo "login required"\n' > "$T/bin/vastai"
printf '#!/bin/sh\necho "$*" >> "%s/ssh.calls"; exit 255\n' "$T" > "$T/bin/ssh"; chmod +x "$T/bin/ssh"
printf 'SSH_USER=root\nSSH_HOST=192.0.2.1\nSSH_PORT=2222\nINSTANCE=42\n' > "$VAST_SERVE_STATE/saved.conn"
PATH="$T/bin:$PATH" ./start.sh glm53-305 --name saved >/dev/null 2>&1
is "failed lookup uses saved address" "$(grep -c -- '-p 2222 .*root@192.0.2.1' "$T/ssh.calls")" 1
: > "$T/ssh.calls"
PATH="$T/bin:$PATH" ./start.sh glm53-305 --name saved --instance 43 >/dev/null 2>&1
is "explicit failed lookup stops" "$(wc -l < "$T/ssh.calls" | tr -d ' ')" 0
printf '#!/bin/sh\necho "{\\"public_ipaddr\\":\\"192.0.2.9\\",\\"ports\\":{\\"22/tcp\\":[{\\"HostPort\\":\\"4444\\"}]}}"\n' > "$T/bin/vastai"
PATH="$T/bin:$PATH" ./start.sh glm53-305 --name saved >/dev/null 2>&1
is "good lookup updates address" "$(grep -c -- '-p 4444 .*root@192.0.2.9' "$T/ssh.calls")" 1

echo; [ "$fail" = 0 ] && echo "all $n passed"
exit "$fail"
