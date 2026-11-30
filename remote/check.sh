#!/usr/bin/env bash
# Hardware check. Only reads. Env: SIZE_GB POOL_GB MIN_VRAM_GB ENGINE (0 or empty: just report).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$HERE/common.sh"
SIZE_GB="${SIZE_GB:-0}" POOL_GB="${POOL_GB:-0}" MIN_VRAM_GB="${MIN_VRAM_GB:-0}" ENGINE="${ENGINE:-}"

step check "Hardware"
[ "$(uname -m)" = x86_64 ] || die "needs x86_64, this is $(uname -m)"
nvidia-smi --query-gpu=index,name,memory.total,memory.used,driver_version,pcie.link.gen.max,pcie.link.width.current \
  --format=csv,noheader | sed 's/^/  GPU /' || die "nvidia-smi failed"
vram=$(( $(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | paste -sd+ -) ))
vram_gb=$((vram / 1024))
read -r ram_gb ram_src <<<"$(ram_budget)"
quota="$(cpu_quota)"
disk_gb=$(( $(df -Pk "$ROOT" 2>/dev/null | awk 'NR==2{print $4}') / 1048576 ))
echo "  VRAM ${vram_gb} GiB in total | RAM ${ram_gb} GiB usable (${ram_src} limit) | CPUs $(nproc)${quota:+, quota $quota} | disk ${disk_gb} GiB free"
echo "  memlock limit: $(ulimit -l)"

[ "$vram_gb" -ge "$MIN_VRAM_GB" ] || die "this profile needs at least $MIN_VRAM_GB GiB of VRAM"
if [ "$ENGINE" = maya ]; then
  grep -qw avx2 /proc/cpuinfo || die "Maya's EXL3 kernels need a CPU with AVX2"
fi
if [ "$POOL_GB" -gt 0 ]; then
  if [ $((vram_gb + ram_gb)) -lt "$POOL_GB" ]; then
    warn "VRAM + RAM is $((vram_gb + ram_gb)) GiB, this profile wants about $POOL_GB. The rest is read from disk, which is MUCH slower. Use a smaller profile or a host with more RAM."
  else
    ok "VRAM + RAM is enough ($((vram_gb + ram_gb)) of about $POOL_GB GiB)"
  fi
fi
if [ "$SIZE_GB" -gt 0 ]; then
  have=0
  if [ -n "${MODEL_PATH:-}" ] && [ -d "$MODEL_PATH" ]; then have=$(( $(du -sk "$MODEL_PATH" | cut -f1) / 1048576 )); fi
  need=$((SIZE_GB - have + 15))   # 15: build, toolkit and pack
  [ "$have" -lt "$SIZE_GB" ] || need=2
  [ "$disk_gb" -ge "$need" ] || die "needs about $need GiB of free disk, only $disk_gb free. Models already downloaded: $(du -sh "$ROOT"/models/* 2>/dev/null | tr '\n' ' ')"
  ok "enough disk"
fi
