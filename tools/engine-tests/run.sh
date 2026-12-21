#!/bin/bash
# Tests the direct reading of experts (patches/0002, LLAMA_MOE_CACHE_DIRECT) on the engine's own library, without a model.
# Needs third_party/llama.cpp as scripts/build_engine.sh leaves it. Usage: tools/engine-tests/run.sh [MB per run]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
L="$ROOT/third_party/llama.cpp"
T="$(mktemp -d)"
trap 'rm -f "$T/direct_read" "$T/experts.bin"; rmdir "$T"' EXIT
clang++ -std=c++17 -O2 -I"$L/include" -I"$L/src" -I"$L/ggml/include" "$ROOT/tools/engine-tests/direct_read.cpp" -o "$T/direct_read" \
  "$L/build/src/libllama.a" $(find "$L/build/ggml/src" -name 'libggml*.a') \
  -Wl,-weak-lrdma -framework Accelerate -framework Metal -framework MetalKit -framework Foundation
for i in 1 2; do
  "$T/direct_read" "$T" "${1:-1024}" 2>/dev/null
  LLAMA_MOE_CACHE_DIRECT=1 "$T/direct_read" "$T" "${1:-1024}" 2>/dev/null
done
