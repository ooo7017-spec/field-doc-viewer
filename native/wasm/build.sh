#!/usr/bin/env bash
# 웹용 도면 읽기 부품 빌드 (emscripten의 emcmake/emmake 가 PATH에 있어야 함)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../../web/dwg"
build="${BUILD_DIR:-$here/build}"
emcmake cmake -S "$here" -B "$build" -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build "$build" --target dwgview -j "${JOBS:-2}"
mkdir -p "$out"
cp "$build/dwgview.js" "$build/dwgview.wasm" "$out/"
ls -la "$out"
