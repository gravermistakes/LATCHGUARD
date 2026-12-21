#!/bin/bash
# Build X2 (Odin enforcement + embedded XSB 5.1.0, C interoperability shim).
# Usage: bash research/treehalla/configs/X2/build.sh
# Requires the pinned toolchains under .tooling/ (see dependencies.lock).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../../.." && pwd)"
. "$ROOT/.tooling/env.sh"

XSB_DIR="$TREEHALLA_TOOLING/xsb"
XSB_LIB="$XSB_DIR/config/x86_64-pc-linux-gnu/bin"
OUT="$HERE/bin"
mkdir -p "$OUT"

clang -O2 -fPIC -Wall -Wextra \
    -I"$XSB_DIR/emu" -I"$XSB_DIR/config/x86_64-pc-linux-gnu" \
    -DX2_XSB_HOME="\"$XSB_DIR\"" \
    -c "$ROOT/research/treehalla/odin/engines/x2/x2_engine.c" \
    -o "$OUT/x2_engine.o"
rm -f "$OUT/libx2engine.a"
ar rcs "$OUT/libx2engine.a" "$OUT/x2_engine.o"
rm -f "$OUT/x2_engine.o"

cd "$ROOT/research/treehalla/odin"
odin build hook -out:"$OUT/latchguard-hook" -o:speed
odin build engines/x2 -out:"$OUT/latchguard-mcp" -o:speed \
    -extra-linker-flags:"-L$OUT -L$XSB_LIB -Wl,-rpath,$XSB_LIB -lxsb -lm -ldl -lpthread"
