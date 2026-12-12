#!/usr/bin/env bash
# 도면 읽기 부품을 웹용(WebAssembly)으로 만든다 → web/dwgview/dwgview.js, dwgview.wasm
# 필요: emscripten (emsdk). 깃허브 배포 워크플로가 자동으로 부른다.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../web/dwgview"
build="${DWGVIEW_WEB_BUILD:-$here/../build/dwgview-web}"
emcmake cmake -S "$here" -B "$build" -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build "$build" --target dwgview
mkdir -p "$out"
cp "$build/dwgview.js" "$build/dwgview.wasm" "$out/"
ls -la "$out"
