#!/usr/bin/env bash
# Runs on the instance: prebuilt llama.cpp (CUDA 12.8) and one GGUF model, split by layer over all GPUs.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$HERE/common.sh"
MODEL="$ROOT/models/${HF_REPO//\//--}"
BIN="$ROOT/llama/$LLAMA_TAG"

stop_server || die "the old server does not exit"   # first: it holds the RAM that check.sh measures
MODEL_PATH="$MODEL" ENGINE=llama bash "$HERE/check.sh" || exit $?

step 1/3 "llama.cpp $LLAMA_TAG (prebuilt)"
if [ ! -f "$BIN/.ok" ]; then
  rm -rf "$BIN"; mkdir -p "$BIN"
  base="https://github.com/ggml-org/llama.cpp/releases/download/$LLAMA_TAG"
  # The CUDA runtime bundle too: without its libraries llama-server silently falls back to the CPU.
  for f in "llama-$LLAMA_TAG-bin-ubuntu-cuda-12.8-x64" "cudart-llama-$LLAMA_TAG-bin-ubuntu-cuda-12.8-x64"; do
    curl -fsSL --retry 5 -o "$BIN/dl.tgz" "$base/$f.tar.gz" || die "download of $f failed"
    tar --no-same-owner -xzf "$BIN/dl.tgz" -C "$BIN" --strip-components=1 || die "could not unpack $f"
  done
  rm -f "$BIN/dl.tgz"; touch "$BIN/.ok"
fi
SERVER="$(find "$BIN" -name llama-server -type f | head -n1)"
[ -n "$SERVER" ] || die "llama-server not found in the release"
LD_LIBRARY_PATH="$(dirname "$SERVER"):$BIN:${LD_LIBRARY_PATH:-}"
export LD_LIBRARY_PATH
"$SERVER" --list-devices > "$RUN/devices.log" 2>&1 || true
n="$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l)"
seen="$(grep -cE '^ *CUDA[0-9]+:' "$RUN/devices.log" || true)"
[ "$seen" = "$n" ] || die "llama.cpp sees $seen of $n GPUs" "$RUN/devices.log"
ok "llama.cpp sees all $n GPUs"

step 2/3 "Model $HF_REPO / $HF_FILE (about $SIZE_GB GiB)"
setup_venv huggingface_hub hf_xet
patterns=("$HF_FILE")
[[ "$HF_FILE" =~ ^(.*)-00001-of-([0-9]{5})\.gguf$ ]] && patterns=("${BASH_REMATCH[1]}-*-of-${BASH_REMATCH[2]}.gguf")
[ -n "$MMPROJ_FILE" ] && patterns+=("$MMPROJ_FILE")
t0=$SECONDS
"$ROOT/venv/bin/python" -I "$HERE/download.py" "$HF_REPO" "$HF_REV" "$MODEL" "${patterns[@]}" > "$RUN/download.log" 2>&1 ||
  die "the model download failed. Run again to resume" "$RUN/download.log"
[ -f "$MODEL/$HF_FILE" ] || die "$HF_FILE is missing after the download" "$RUN/download.log"
ok "ready in $((SECONDS - t0))s"

step 3/3 "Starting llama-server"
args=(-m "$MODEL/$HF_FILE" --alias "$MODEL_NAME" --host 127.0.0.1 --port "$PORT" -c "$CTX"
      -ngl 999 --split-mode layer -np 1 --jinja --cache-type-k q8_0 --cache-type-v q8_0 --metrics)
[ -n "$MMPROJ_FILE" ] && args+=(--mmproj "$MODEL/$MMPROJ_FILE")
# shellcheck disable=SC2206
[ -n "$EXTRA_ARGS" ] && args+=($EXTRA_ARGS)
start_server "$SERVER" "${args[@]}"
wait_server 1800
