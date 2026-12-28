#!/bin/bash
# llama.cpp b5050 GPU build for Jetson Nano (kreier recipe, scripted).
# Resumable across resets: source + build tree persist in /opt/build.
exec >>/var/log/llamacpp-build.log 2>&1
set -u
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/local/cuda/bin:/usr/local/gcc-8.5/bin:$PATH
export CC=/usr/local/gcc-8.5/bin/gcc
export CXX=/usr/local/gcc-8.5/bin/g++

SRC=/opt/build/llama5050gpu.cpp
REVISION=23106f9
BIN="$SRC/build/bin/llama-cli"
LOGDIR=/var/log

echo "==== $(date -Is) llama.cpp b5050 GPU build start ===="

# already done?
if [ -x "$BIN" ]; then
    "$BIN" --version 2>/dev/null | head -1
    echo "LLAMA_DONE (already built)"
    touch /var/lib/llamacpp-build.done
    exit 0
fi

# ---- toolchain sanity ----
"$CXX" --version | head -1
nvcc --version | tail -1

# ---- prerequisites ----
apt-get -y -o Dpkg::Options::=--force-confold install libcurl4-openssl-dev curl git >/dev/null 2>&1 \
    || { echo "prereq install failed"; exit 1; }

# ---- source ----
if [ ! -d "$SRC/.git" ]; then
    git clone --recursive https://github.com/ggml-org/llama.cpp "$SRC" \
        || { echo "clone failed"; exit 1; }
fi
cd "$SRC" || exit 1

# checkout exactly once
if ! git rev-parse --verify HEAD 2>/dev/null | grep -q "$REVISION"; then
    git fetch --all >/dev/null 2>&1
    git checkout -f "$REVISION" || { echo "checkout failed"; exit 1; }
    git checkout -B llamaJetsonNanoCUDA 2>/dev/null
fi
echo "checked out: $(git describe --tags 2>/dev/null || git rev-parse --short HEAD)"

# ---- patches below are applied idempotently ----
patched() { grep -q "$1" "$2" 2>/dev/null; }

# 1) stdc++fs + copy-dt-needed in ggml/CMakeLists.txt (gcc-8 static link fixes)
if ! patched "copy-dt-needed-entries" ggml/CMakeLists.txt; then
    sed -i '/set_target_properties(ggml PROPERTIES PUBLIC_HEADER/a \
target_link_libraries(ggml PRIVATE stdc++fs)\
add_link_options(-Wl,--copy-dt-needed-entries)' ggml/CMakeLists.txt
    echo "patched ggml/CMakeLists.txt"
fi

# 2) CUDA 10.2 rejects a constexpr __device__ int8_t table, so drop constexpr
#    on that ONE symbol only.
#    Do NOT strip constexpr globally from common.cuh: kernels such as mmvq.cu
#    do `constexpr int nwarps = calc_nwarps(...)`, which requires the helper
#    functions (calc_nwarps, get_device_table_id, ggml_cuda_get_physical_warp_size)
#    to STAY constexpr. A blanket `s/constexpr __device__/__device__/g` breaks
#    them and yields "function call must have a constant value in a constant
#    expression". Restore the file first so an old blanket patch can't stick.
CF=ggml/src/ggml-cuda/common.cuh
if [ -f "$CF" ]; then
    git checkout -- "$CF" 2>/dev/null || true
    if grep -q 'static constexpr __device__ int8_t kvalues_iq4nl' "$CF"; then
        sed -i 's/static constexpr __device__ int8_t kvalues_iq4nl/static __device__ int8_t kvalues_iq4nl/' "$CF"
        echo "patched: kvalues_iq4nl constexpr removed (targeted)"
    else
        echo "patched: kvalues_iq4nl not present (already targeted / moved)"
    fi
fi

# 3) comment builtin-assume lines (CUDA 10.2 has no __builtin_assume)
for f in ggml/src/ggml-cuda/fattn-common.cuh ggml/src/ggml-cuda/fattn-vec-f32.cuh ggml/src/ggml-cuda/fattn-vec-f16.cuh; do
    [ -f "$f" ] || { echo "missing $f"; exit 1; }
    python3 - "$f" <<'PY'
import sys
p = sys.argv[1]
src = open(p).read().splitlines(True)
out, changed = [], False
for line in src:
    s = line.lstrip()
    if s.startswith("__builtin_assume") and not line.lstrip().startswith("//"):
        # keep indentation, comment out exactly once
        lead = line[:len(line) - len(s)]
        out.append(lead + "// " + s)
        changed = True
    else:
        out.append(line)
open(p, "w").writelines(out)
print(f"{p}: {'patched' if changed else 'already clean'}")
PY
done

# 4) stub cuda_bf16 (nvcc 10.2 has no bf16; map it to fp16 per kreier Option A)
if [ ! -f /usr/local/cuda/include/cuda_bf16.h ]; then
    cat > /usr/local/cuda/include/cuda_bf16.h <<'EOF'
#ifndef CUDA_BF16_H
#define CUDA_BF16_H
#include <cuda_fp16.h>
typedef half nv_bfloat16;
#endif
EOF
    cat > /usr/local/cuda/include/cuda_bf16.hpp <<'EOF'
#ifndef CUDA_BF16_HPP
#define CUDA_BF16_HPP
#include "cuda_bf16.h"
namespace cuda { class BFloat16 { public:
    nv_bfloat16 value;
    __host__ __device__ BFloat16() : value(0) {}
    __host__ __device__ BFloat16(float f) { value = __float2half(f); }
    __host__ __device__ operator float() const { return __half2float(value); }
}; }
#endif
EOF
    echo "created cuda_bf16 stubs"
fi

# 5) drop the Volta-only WMMA FlashAttention TU.
# CUDA 10.2 for Maxwell (cc 5.0) cannot compile it:
#   fattn-wmma-f16.cu(22): error: function call must have a constant value
#   in a constant expression
# Runtime-safe to omit: fp16_mma_available(cc=5.3) is false on Maxwell, so the
# dispatch branch that calls it can never execute here.
if [ -f ggml/src/ggml-cuda/fattn-wmma-f16.cu ]; then
    mv ggml/src/ggml-cuda/fattn-wmma-f16.cu ggml/src/ggml-cuda/fattn-wmma-f16.cu.disabled
    echo "patched: disabled fattn-wmma-f16.cu (Volta-only WMMA)"
fi
if [ -f ggml/src/ggml-cuda/fattn.cu ] && \
   grep -q "ggml_cuda_flash_attn_ext_wmma_f16(ctx, dst)" ggml/src/ggml-cuda/fattn.cu; then
    python3 - <<'PY'
import re
p = "ggml/src/ggml-cuda/fattn.cu"
s = open(p).read()
s2 = re.sub(r"^(\s*)ggml_cuda_flash_attn_ext_wmma_f16\(ctx, dst\);",
            r"\1/* wmma TU disabled: Volta-only, not built for cc 5.0 */",
            s, flags=re.M)
if s2 != s:
    open(p, "w").write(s2)
    print("patched: fattn.cu wmma call site neutralised")
else:
    print("wmma call site already neutralised")
PY
fi

# ---- configure (always: a renamed/disabled source file must re-run the GLOB) ----
cd "$SRC"
echo "configuring cmake"
cmake -B build -DGGML_CUDA=ON -DLLAMA_CURL=ON \
    -DCMAKE_CUDA_STANDARD=14 -DCMAKE_CUDA_STANDARD_REQUIRED=ON \
    -DCMAKE_CUDA_ARCHITECTURES=50 \
    -DGGML_CPU_ARM_ARCH=armv8-a -DGGML_NATIVE=OFF \
    -DCMAKE_CUDA_HOST_COMPILER=/usr/local/gcc-8.5/bin/g++ \
    || { echo "cmake failed"; exit 1; }

# ---- build (85-120 min; resumable) ----
echo "build start $(date -Is)"
nice -n 15 cmake --build build --config Release -j4
rc=$?
echo "build rc=$rc at $(date -Is)"
[ $rc -eq 0 ] || { echo "make failed; state kept"; exit 1; }

# ---- verify ----
"$BIN" --version 2>/dev/null | head -1 || { echo "SANITY FAILED"; exit 1; }
echo "LLAMA_DONE"
touch /var/lib/llamacpp-build.done
exit 0