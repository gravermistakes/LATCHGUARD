#!/bin/bash
# Build the minimal Rust + embedded Trealla control (R3) with the pinned toolchain.
# Usage: research/treehalla/controls/rust-trealla/build.sh
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../../../.." && pwd)"
. "$repo/.tooling/env.sh"
mkdir -p "$here/bin"
cd "$here"
rustc --edition=2021 -C opt-level=3 src/hook.rs -o bin/latchguard-hook
rustc --edition=2021 -C opt-level=3 src/service.rs -o bin/latchguard-mcp \
    -L native="$TREEHALLA_TOOLING/lib" -l static=trealla -l m
