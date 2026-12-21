#!/bin/bash
# Install the pinned Treehalla toolchains into this directory (.tooling/).
# No root is needed. Usage: .tooling/setup.sh [stage...]
# Stages: rust ghc odin clang swipl trealla xsb souffle wrappers (default: all).
# Sources, versions and checksums are recorded in
# research/treehalla/dependencies.lock and toolchains.lock.
set -euo pipefail

TC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DL="$TC/dl"
mkdir -p "$TC/bin" "$TC/lib" "$TC/src"

have() { [ -e "$TC/$1" ]; }

fetch() { # url dest
    mkdir -p "$(dirname "$2")"
    if [ ! -f "$2" ]; then
        curl -sS -f -L -m 280 -o "$2.part" "$1"
        mv "$2.part" "$2"
    fi
}

stage_rust() {
    mkdir -p "$TC/rust"
    fetch https://sh.rustup.rs "$DL/rustup-init"
    echo "ebecdaf415e016c8f33721c5f8fddcd6bfb50e35a571113ff581baa9de4283a1  $DL/rustup-init" | sha256sum -c -
    chmod +x "$DL/rustup-init"
    RUSTUP_HOME="$TC/rust/rustup" CARGO_HOME="$TC/rust/cargo" \
        "$DL/rustup-init" -y --no-modify-path --profile minimal --default-toolchain 1.100.0
    rm -f "$DL/rustup-init"
}

stage_ghc() {
    local tar="$DL/ghc.tar.xz"
    fetch https://downloads.haskell.org/~ghc/9.12.5/ghc-9.12.5-x86_64-deb12-linux.tar.xz "$tar"
    echo "27c5c60230e7328a569d5af72692a2563fd9a7e5b9073cb1c0e4e4cc339140ac  $tar" | sha256sum -c -
    rm -rf "$TC/ghc-build" "$TC/ghc"
    mkdir -p "$TC/ghc-build"
    tar -xJf "$tar" -C "$TC/ghc-build" --strip-components=1
    (cd "$TC/ghc-build" && ./configure --prefix="$TC/ghc" >/dev/null && make install >/dev/null)
    rm -rf "$TC/ghc-build" "$TC/ghc/share/doc"
    # Drop profiling libraries (not used by H0) to keep .tooling small.
    find "$TC/ghc" -type f \( -name '*_p.a' -o -name '*.p_hi' -o -name '*_p.so' -o -name '*_p-ghc*.so' \) -delete
    rm -f "$tar"
}

stage_odin() {
    local tar="$DL/odin.tar.gz"
    fetch https://github.com/odin-lang/Odin/releases/download/dev-2026-12/odin-linux-amd64-dev-2026-12.tar.gz "$tar"
    echo "ba6a84b22abf05827792352b859a573ddca5c25c7fd1743ca9194609b11fec01  $tar" | sha256sum -c -
    rm -rf "$TC/odin"
    mkdir -p "$TC/odin"
    tar -xzf "$tar" -C "$TC/odin" --strip-components=1
    rm -f "$tar"
}

stage_clang() {
    local dir="$TC/dl/clang" deb
    mkdir -p "$dir"
    for fn in \
        pool/universe/l/llvm-toolchain-18/clang-18_18.1.3-1_amd64.deb \
        pool/main/l/llvm-toolchain-18/libclang-cpp18_18.1.3-1_amd64.deb \
        pool/main/l/llvm-toolchain-18/libllvm18_18.1.3-1_amd64.deb \
        pool/universe/l/llvm-toolchain-18/libclang-common-18-dev_18.1.3-1_amd64.deb \
        pool/main/l/llvm-toolchain-18/libclang1-18_18.1.3-1_amd64.deb \
        pool/universe/l/llvm-toolchain-18/llvm-18-linker-tools_18.1.3-1_amd64.deb \
        pool/universe/l/llvm-toolchain-18/lld-18_18.1.3-1_amd64.deb \
        pool/main/libz/libzstd/libzstd1_1.5.5+dfsg2-2build1_amd64.deb \
        pool/main/libx/libxml2/libxml2_2.9.14+dfsg-1.3ubuntu3_amd64.deb \
        pool/main/i/icu/libicu74_74.2-1ubuntu3_amd64.deb ; do
        deb="$dir/$(basename "$fn")"
        fetch "http://archive.ubuntu.com/ubuntu/$fn" "$deb"
    done
    rm -rf "$TC/clang"
    for deb in "$dir"/*.deb; do dpkg-deb -x "$deb" "$TC/clang"; done
    rm -rf "$dir"
}

stage_swipl() {
    local dir="$TC/dl/swi" deb
    mkdir -p "$dir"
    for fn in \
        universe/s/swi-prolog/swi-prolog-core_9.2.9+dfsg-1_amd64.deb \
        universe/s/swi-prolog/swi-prolog-core-packages_9.2.9+dfsg-1_amd64.deb \
        universe/s/swi-prolog/swi-prolog-nox_9.2.9+dfsg-1_amd64.deb \
        main/p/python3.13/libpython3.13_3.13.7-1_amd64.deb \
        main/p/python3.13/libpython3.13-minimal_3.13.7-1_amd64.deb ; do
        deb="$dir/$(basename "$fn")"
        fetch "http://archive.ubuntu.com/ubuntu/pool/$fn" "$deb"
    done
    rm -rf "$TC/swipl"
    for deb in "$dir"/*.deb; do dpkg-deb -x "$deb" "$TC/swipl"; done
    rm -rf "$dir"
}

stage_trealla() {
    rm -rf "$TC/src/trealla"
    git clone -q --depth 1 --branch v4.1.9 \
        https://github.com/trealla-prolog/trealla.git "$TC/src/trealla"
    (cd "$TC/src/trealla" && make -j2 NOFFI=1 NOSSL=1 NOTTY=1 NOTHREADS=1)
    # Keep only the built interpreter, static library and repository metadata.
    rm -rf "$TC/src/trealla/.git"
}

stage_xsb() {
    local zip="$DL/XSB-5.1.0-source.zip"
    fetch 'https://sourceforge.net/projects/xsb/files/xsb/5.1%20Green%20Tea/XSB-5.1.0-source.zip/download' "$zip"
    echo "44e15ab2f564753958f018eda74c447e4338241abbd60678a9bfdbc2d5f1f086  $zip" | sha256sum -c -
    rm -rf "$TC/xsb" "$TC/src/xsb-build"
    mkdir -p "$TC/src/xsb-build"
    unzip -q "$zip" -d "$TC/src/xsb-build"
    (cd "$TC/src/xsb-build/XSB-5.1.0/XSB/build" && ./configure >/dev/null && ./makexsb fast >/dev/null)
    mv "$TC/src/xsb-build/XSB-5.1.0/XSB" "$TC/xsb"
    rm -rf "$TC/src/xsb-build" "$zip"
}

stage_souffle() {
    local dir="$TC/dl/souffle"
    mkdir -p "$dir"
    local deb="$dir/souffle-2.5-ubuntu2404.deb"
    fetch 'https://github.com/souffle-lang/souffle/releases/download/2.5/x86_64-ubuntu-2404-souffle-2.5-Linux.deb' "$deb"
    echo "c7e9dd1349506bbb23c4dcf89e87396198006235f79b1cc516c0a2b67ac067bc  $deb" | sha256sum -c -
    local nc="$dir/libncurses6_6.4+20240113-1ubuntu2_amd64.deb"
    fetch 'https://archive.ubuntu.com/ubuntu/pool/main/n/ncurses/libncurses6_6.4+20240113-1ubuntu2_amd64.deb' "$nc"
    echo "f2b8efe3a3e2f622c5266d5a1301048306441885d2bbebc02685cb8c2d097537  $nc" | sha256sum -c -
    rm -rf "$TC/souffle"
    dpkg-deb -x "$deb" "$TC/souffle"
    dpkg-deb -x "$nc" "$TC/souffle"
    rm -rf "$dir"
}

stage_wrappers() {
    ln -sfn /usr/lib/x86_64-linux-gnu/libgmp.so.10 "$TC/lib/libgmp.so"
    ln -sfn ../src/trealla/libtrealla.a "$TC/lib/libtrealla.a"

    cat > "$TC/env.sh" <<'EOF'
# Source this file to use the toolchains installed under this directory.
if [ -n "${BASH_SOURCE:-}" ]; then
    TC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
else
    TC_DIR="$(cd "$(dirname "$0")" && pwd)"
fi
export TREEHALLA_TOOLING="$TC_DIR"
export RUSTUP_HOME="$TC_DIR/rust/rustup"
export CARGO_HOME="$TC_DIR/rust/cargo"
export LIBRARY_PATH="$TC_DIR/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
export PATH="$TC_DIR/rust/cargo/bin:$TC_DIR/ghc/bin:$TC_DIR/odin:$TC_DIR/swipl/bin:$TC_DIR/bin:$PATH"
EOF

    for tool in rustc cargo; do
        cat > "$TC/bin/$tool" <<'EOF'
#!/bin/bash
. "$(dirname "$(readlink -f "$0")")/../env.sh"
exec "$TREEHALLA_TOOLING/rust/cargo/bin/TOOL" "$@"
EOF
        sed -i "s/TOOL/$tool/g" "$TC/bin/$tool"
    done
    for tool in ghc runghc; do
        cat > "$TC/bin/$tool" <<'EOF'
#!/bin/bash
. "$(dirname "$(readlink -f "$0")")/../env.sh"
exec "$TREEHALLA_TOOLING/ghc/bin/TOOL" "$@"
EOF
        sed -i "s/TOOL/$tool/g" "$TC/bin/$tool"
    done
    cat > "$TC/bin/odin" <<'EOF'
#!/bin/sh
TC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
exec "$TC/odin/odin" "$@"
EOF
    cat > "$TC/bin/clang" <<'EOF'
#!/bin/sh
TC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
export LD_LIBRARY_PATH="$TC/clang/usr/lib/x86_64-linux-gnu:$TC/clang/usr/lib/llvm-18/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$TC/clang/usr/lib/llvm-18/bin/clang" "$@"
EOF
    cat > "$TC/bin/swipl" <<'EOF'
#!/bin/sh
TC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
export LD_LIBRARY_PATH="$TC/swipl/usr/lib/x86_64-linux-gnu:$TC/swipl/usr/lib/swi-prolog/lib/x86_64-linux${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$TC/swipl/usr/bin/swipl" "$@"
EOF
    cat > "$TC/bin/tpl" <<'EOF'
#!/bin/sh
TC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
exec "$TC/src/trealla/tpl" "$@"
EOF
    cat > "$TC/bin/xsb" <<'EOF'
#!/bin/sh
TC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
exec "$TC/xsb/bin/xsb" "$@"
EOF
    cat > "$TC/bin/souffle" <<'EOF'
#!/bin/sh
TC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
export LD_LIBRARY_PATH="$TC/souffle/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$TC/souffle/usr/bin/souffle" "$@"
EOF
    chmod +x "$TC/bin/rustc" "$TC/bin/cargo" "$TC/bin/ghc" "$TC/bin/runghc" \
        "$TC/bin/odin" "$TC/bin/clang" "$TC/bin/swipl" "$TC/bin/tpl" \
        "$TC/bin/xsb" "$TC/bin/souffle" "$TC/env.sh"

    mkdir -p "$HOME/.local/bin"
    for tool in rustc cargo ghc runghc odin clang swipl tpl xsb souffle; do
        ln -sfn "$TC/bin/$tool" "$HOME/.local/bin/$tool"
    done
}

if [ "$#" -eq 0 ]; then set -- rust ghc odin clang swipl trealla xsb souffle wrappers; fi
for stage in "$@"; do "stage_$stage"; done
rmdir "$DL" 2>/dev/null || true
