#!/usr/bin/env bash
# Builds amd_fidelityfx_loader_dx12.dll from dgfg.cpp.
#   SDK=/path/to/FidelityFX-SDK/Kits/FidelityFX ./build.sh      (AMD's SDK 2.x, headers only: github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK)
# Needs a MinGW-w64 C++20 compiler (built and tested with llvm-mingw 20261215, ucrt). CXX overrides the compiler.
set -euo pipefail
cd "$(dirname "$0")"
: "${SDK:?set SDK to the Kits/FidelityFX folder of the FidelityFX SDK}"
"${CXX:-x86_64-w64-mingw32-g++}" -std=c++20 -O2 -Wall -Wno-unknown-pragmas -Wno-pragma-pack -shared -static -s \
    -Wl,--no-insert-timestamp -I"$SDK" -I"$SDK/api/include" -o amd_fidelityfx_loader_dx12.dll dgfg.cpp
sha256sum amd_fidelityfx_loader_dx12.dll
