#!/usr/bin/env bash
# Runs on the instance: builds Project Maya for its GPUs, downloads and packs an EXL3 GLM-5.3-Flash plus
# the DFlash2 drafter and (unless VISION=0) the picture reader, and serves it on 127.0.0.1:$PORT.
# Finished steps are skipped when run again.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$HERE/common.sh"
MAYA="$ROOT/project-maya"
MODEL="$ROOT/models/${HF_REPO//\//--}"
PACK="$MODEL/pack"
PACK_ID="$HF_REPO@$HF_REV maya=$MAYA_COMMIT"
DFLASH="$ROOT/models/GLM-5.3-Flash-DFlash2-Q4_K_M.gguf"
DFLASH_SHA=f4158ffb805b26c4fe439669c2009908a80ea89e1576ecea4d03eaded18f017c
DFLASH_URL=https://huggingface.co/Anbeeld/GLM-5.3-Flash-DFlash2-GGUF/resolve/f3569acb7f9cee95e66d24442d75536eb00ab842/GLM-5.3-Flash-DFlash2-Q4_K_M.gguf
# Pictures: Maya's maya-vision (llama.cpp mtmd with its GLM-5.3-Flash patch) reads them with these two files, the
# same for every GLM-5.3-Flash quant. Same files and checksums as Maya's own setup (maya.py, "vision").
VISION="${VISION:-1}"
VBUILD="$MAYA/build-vision"
VDIR="$ROOT/models/GLM-5.3-Flash-vision"
VISION_URL=https://huggingface.co/peasantsmith/GLM-5.3-Flash-Maya-GGUF/resolve/6f6c6a8394c32f556c09bea0a06dce0b76a3dc37/vision
VISION_FILES="mmproj-GLM-5.3-Flash-F16.gguf:3627575df16bd152db0f3fd7e488d270b33f3a9e6c7fa3b1b8ac381faafde882
GLM-5.3-Flash-vocab.gguf:8f53cb1bd2e631c14ef413e3284735d9e53f3c508d07a6f609e705b487105912"

stop_server || die "the old server does not exit"   # first: it holds the RAM that check.sh measures
MODEL_PATH="$MODEL" ENGINE=maya bash "$HERE/check.sh" || exit $?

step 1/7 "Build tools and CUDA toolkit"
if ! command -v g++ >/dev/null || ! command -v git >/dev/null || ! command -v curl >/dev/null; then
  { apt-get -qq update && apt-get -qq install -y build-essential git curl ca-certificates; } > "$RUN/deps.log" 2>&1 ||
    die "apt-get failed" "$RUN/deps.log"
fi
driver="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -n1 | cut -d. -f1)"
has_header() { [ -e "$1/include/$2" ] || [ -e "$1/targets/x86_64-linux/include/$2" ]; }
# A complete toolkit: nvcc 12.x (13.x needs driver 580+) and the headers Maya includes. Images often
# ship only nvcc or only the runtime.
find_toolkit() {
  local n root v best="" bestv=0
  for n in "$(command -v nvcc || true)" /usr/local/cuda*/bin/nvcc /opt/cuda*/bin/nvcc; do
    [ -x "$n" ] || continue
    n="$(readlink -f "$n")"; root="$(dirname "$(dirname "$n")")"
    v="$("$n" --version 2>/dev/null | sed -n 's/.*release \([0-9]*\)\.\([0-9]*\).*/\1 \2/p' | awk '{print $1 * 100 + $2}')"
    [ -n "$v" ] && [ "$v" -ge 1200 ] || continue
    [ "$v" -lt 1300 ] || [ "$driver" -ge 580 ] || continue
    has_header "$root" cuda_runtime.h && has_header "$root" cublas_v2.h &&
      has_header "$root" cuda_profiler_api.h && has_header "$root" nvtx3/nvToolsExt.h || continue
    [ "$v" -gt "$bestv" ] && { best="$n"; bestv="$v"; }
  done
  echo "$best"
}
NVCC="$(find_toolkit)"
if [ -z "$NVCC" ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-}-${VERSION_ID:-}" in ubuntu-22.04|ubuntu-24.04) ;; *) die "no complete CUDA 12 toolkit, and automatic install only supports Ubuntu 22.04 and 24.04" ;; esac
  echo "  no complete CUDA 12 toolkit here, installing NVIDIA's cuda-toolkit-12-8 (several GB)..."
  install_toolkit() {
    local deb="$RUN/cuda-keyring.deb"
    curl -fsSL -o "$deb" "https://developer.download.nvidia.com/compute/cuda/repos/ubuntu${VERSION_ID/./}/x86_64/cuda-keyring_1.1-1_all.deb" &&
      dpkg -i "$deb" && apt-get -qq update && DEBIAN_FRONTEND=noninteractive apt-get -qq install -y --no-install-recommends cuda-toolkit-12-8
  }
  install_toolkit > "$RUN/cuda.log" 2>&1 || die "CUDA toolkit install failed" "$RUN/cuda.log"
  NVCC="$(find_toolkit)"
  [ -n "$NVCC" ] || die "installed cuda-toolkit-12-8 but it is still incomplete" "$RUN/cuda.log"
fi
CUDA_ROOT="$(dirname "$(dirname "$NVCC")")"
LIB_DIRS=""
for d in "$CUDA_ROOT/lib64" "$CUDA_ROOT/targets/x86_64-linux/lib"; do [ -d "$d" ] && LIB_DIRS="$LIB_DIRS:$d"; done
python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 10))' || die "needs Python 3.10 or newer"
setup_venv numpy jinja2 regex pyyaml tqdm requests "cmake>=3.24,<4" ninja pillow psutil 'jsonschema>=4.18,<5' huggingface_hub hf_xet
PY="$ROOT/venv/bin/python"
export PATH="$ROOT/venv/bin:$PATH"
ok "$NVCC ($("$NVCC" --version | sed -n 's/.*release \([0-9.]*\).*/CUDA \1/p')), $(g++ -dumpfullversion | sed 's/^/g++ /')"

# nvcc uses 2-4 GB per job on the large kernels
build_jobs() {
  local ram_gb cpus quota jobs
  read -r ram_gb _ <<<"$(ram_budget)"
  cpus="$(nproc)"; quota="$(cpu_quota)"
  if [ -n "$quota" ] && [ "$quota" -lt "$cpus" ]; then cpus="$quota"; fi
  jobs=$((cpus < ram_gb / 4 ? cpus : ram_gb / 4)); [ "$jobs" -ge 2 ] || jobs=2
  echo "$jobs"
}

step 2/7 "Project Maya ${MAYA_COMMIT:0:7}"
archs="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader | tr -d '. ' | sort -un | paste -sd';' -)"
[[ "$archs" =~ ^[0-9]+(\;[0-9]+)*$ ]] || die "could not read the GPUs' compute capability: $archs"
build_id="$MAYA_COMMIT $archs $NVCC $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2-)"
if [ -x "$MAYA/build/maya" ] && [ "$(cat "$MAYA/build/.vast-serve" 2>/dev/null)" = "$build_id" ]; then
  ok "already built"
else
  t0=$SECONDS
  fetch() {
    mkdir -p "$MAYA" && cd "$MAYA" && { [ -d .git ] || git init -q; } &&
      git fetch -q --depth 1 https://github.com/mw00/project-maya.git "$MAYA_COMMIT" && git checkout -q -f FETCH_HEAD
  }
  ( fetch ) > "$RUN/build.log" 2>&1 || die "could not fetch Maya" "$RUN/build.log"
  jobs="$(build_jobs)"
  echo "  compiling for sm_${archs//;/, sm_} with $jobs jobs (log: $RUN/build.log)..."
  build() {
    cd "$MAYA" && rm -rf build && "$PY" -c 'import setup; setup.get_llama_cpp()' &&
      cmake -G Ninja -S . -B build -DCMAKE_BUILD_TYPE=Release -DMAYA_ENABLE_CUDA=ON \
        "-DCMAKE_CUDA_ARCHITECTURES=$archs" -DMAYA_NATIVE_EXPERTS=ON -DMAYA_BUILD_TESTS=OFF \
        "-DCMAKE_CUDA_COMPILER=$NVCC" "-DCUDAToolkit_ROOT=$CUDA_ROOT" \
        "-DMAYA_GGML_DIR=$MAYA/third_party/llama.cpp" &&
      cmake --build build --target maya -j "$jobs"
  }
  ( build ) >> "$RUN/build.log" 2>&1 || die "the Maya build failed" "$RUN/build.log"
  echo "$build_id" > "$MAYA/build/.vast-serve"
  ok "built in $((SECONDS - t0))s"
fi

step 3/7 "DFlash2 drafter (0.7 GB, CC BY-NC-ND 4.0: non-commercial use only)"
if [ -f "$DFLASH" ]; then
  ok "already downloaded"
else
  curl -fsSL --retry 5 -C - -o "$DFLASH.part" "$DFLASH_URL" || die "download failed"
  echo "$DFLASH_SHA  $DFLASH.part" | sha256sum -c --quiet || { rm -f "$DFLASH.part"; die "checksum mismatch on the drafter"; }
  mv "$DFLASH.part" "$DFLASH"
  ok "downloaded and verified"
fi

step 4/7 "Picture reader (maya-vision, 1.1 GB of files)"
VISION_EXE="" VISION_MMPROJ="" VISION_VOCAB=""
if [ "$VISION" = 0 ]; then
  ok "skipped (--no-vision): the model reads text only"
else
  mkdir -p "$VDIR"
  while IFS=: read -r f sum; do
    [ -f "$VDIR/$f" ] && continue
    curl -fsSL --retry 5 -C - -o "$VDIR/$f.part" "$VISION_URL/$f" || die "download of $f failed"
    echo "$sum  $VDIR/$f.part" | sha256sum -c --quiet || { rm -f "$VDIR/$f.part"; die "checksum mismatch on $f"; }
    mv "$VDIR/$f.part" "$VDIR/$f"
  done <<<"$VISION_FILES"
  vbuild_id="$build_id"
  if [ -x "$VBUILD/bin/maya-vision" ] && [ "$(cat "$VBUILD/.vast-serve" 2>/dev/null)" = "$vbuild_id" ]; then
    ok "already built"
  else
    t0=$SECONDS
    jobs="$(build_jobs)"
    echo "  compiling for sm_${archs//;/, sm_} with $jobs jobs (log: $RUN/build-vision.log)..."
    build_vision() {
      local llama="$MAYA/third_party/llama.cpp"
      cd "$MAYA" && rm -rf "$VBUILD" &&
        "$PY" tools/vision/glm5next_patch.py "$llama" && "$PY" tools/vision/inkling2v_patch.py "$llama" &&
        cmake -G Ninja -S tools/vision -B "$VBUILD" -DCMAKE_BUILD_TYPE=Release "-DLLAMA_DIR=$llama" \
          -DMAYA_VISION_CUDA=ON -DMAYA_VISION_HIP=OFF "-DCMAKE_CUDA_ARCHITECTURES=$archs" \
          "-DCMAKE_CUDA_COMPILER=$NVCC" "-DCUDAToolkit_ROOT=$CUDA_ROOT" "$@" &&
        cmake --build "$VBUILD" --target maya-vision -j "$jobs"
    }
    # Maya compiles only the parts its pictures use; if that fails it builds all of llama.cpp's image library.
    if ! ( build_vision ) > "$RUN/build-vision.log" 2>&1; then
      echo "  (once more, with all of llama.cpp's image library)"
      ( build_vision -DMAYA_VISION_FULL=ON ) >> "$RUN/build-vision.log" 2>&1 ||
        die "the picture reader did not build. ./start.sh <profile> --no-vision serves text only" "$RUN/build-vision.log"
    fi
    echo "$vbuild_id" > "$VBUILD/.vast-serve"
    ok "built in $((SECONDS - t0))s"
  fi
  VISION_EXE="$VBUILD/bin/maya-vision"
  VISION_MMPROJ="$VDIR/mmproj-GLM-5.3-Flash-F16.gguf"
  VISION_VOCAB="$VDIR/GLM-5.3-Flash-vocab.gguf"
  ok "pictures on: maya-vision starts when a picture arrives, in GPU 0 memory the model lends it"
fi

step 5/7 "Model $HF_REPO (about $SIZE_GB GiB)"
if [ "$(cat "$PACK/.vast-serve" 2>/dev/null)" = "$PACK_ID" ]; then
  ok "already downloaded and packed"
else
  t0=$SECONDS
  "$PY" -I "$HERE/download.py" "$HF_REPO" "$HF_REV" "$MODEL" > "$RUN/download.log" 2>&1 &
  dl=$!
  while kill -0 "$dl" 2>/dev/null; do
    for _ in $(seq 30); do kill -0 "$dl" 2>/dev/null || break; sleep 1; done
    echo "  $(du -sh "$MODEL" 2>/dev/null | cut -f1) on disk, $((SECONDS - t0))s"
  done
  wait "$dl" || die "the model download failed. Run again to resume" "$RUN/download.log"
  ok "downloaded in $((SECONDS - t0))s"

  step 6/7 "Packing (an index, the weights are not copied)"
  rm -rf "$PACK"
  ( cd "$MAYA" && "$PY" tools/exl3_pack.py --model "$MODEL" ) > "$RUN/pack.log" 2>&1 || die "packing failed" "$RUN/pack.log"
  echo "$PACK_ID" > "$PACK/.vast-serve"
  ok "packed"
fi

step 7/7 "Starting Maya on all GPUs"
ulimit -l unlimited 2>/dev/null || true
[ "$(ulimit -l)" = unlimited ] || warn "the memlock limit is $(ulimit -l) KiB. If the server can't pin memory, this host won't work well with Maya."
read -r RAM_GB RAM_SRC <<<"$(ram_budget)"
GPUS="$(nvidia-smi --query-gpu=index --format=csv,noheader | paste -sd, -)"
CPU_QUOTA="$(cpu_quota)"
NPROC="$(nproc)"
export ROOT PACK CTX DFLASH EXTRA_ARGS RAM_GB RAM_SRC CPU_QUOTA NPROC MODEL_NAME GPUS LIB_DIRS PORT
export VISION_EXE VISION_MMPROJ VISION_VOCAB
"$PY" -I "$HERE/maya_config.py" "$RUN/maya.json"
python3 -I -c 'import json,sys; c=json.load(open(sys.argv[1])); print("  GPUs", c["gpu"], "| env", c["env"] or "(Maya defaults)", "| pictures", "on" if c.get("vision") else "off")' "$RUN/maya.json"
cd "$MAYA"
start_server "$PY" "$MAYA/serve/server.py" --engine maya --config "$RUN/maya.json" --host 127.0.0.1 --port "$PORT"
wait_server 1800
