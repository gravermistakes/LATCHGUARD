#!/bin/sh
# LATCHGUARD D03 — exact rerun procedure, as executed on Ubuntu 24.04 x86_64 (glibc 2.39).
# It uses /tmp for every tool and a copy of the tree, so archive sources stay byte-exact.
# Run from the directory that holds latchguard-v0.1-rust-swipl-handoff.zip.
set -eu

BASE=/tmp/d03
ARCHIVE=latchguard-v0.1-rust-swipl-handoff.zip
rm -rf "$BASE"
mkdir -p "$BASE/run" "$BASE/logs" "$BASE/bin"

# 1. Extract and verify the authoritative baseline.
unzip -q "$ARCHIVE" -d "$BASE/large"
( cd "$BASE/large" && sha256sum -c SHA256SUMS.txt )

# 2. Rust 1.100.0 with clippy and rustfmt (archive trusted version).
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs -o "$BASE/rustup-init.sh"
RUSTUP_HOME="$BASE/rustup" CARGO_HOME="$BASE/cargo" \
  sh "$BASE/rustup-init.sh" -y --profile minimal --default-toolchain 1.100.0 --no-modify-path
RUSTUP_HOME="$BASE/rustup" CARGO_HOME="$BASE/cargo" "$BASE/cargo/bin/rustup" component add clippy rustfmt

# 3. SWI-Prolog 9.2.9 from unpacked Debian bookworm packages.
#    Use the +b1 build: 9.2.9+dfsg-1.2 needs GLIBC_2.43 and will not start on glibc 2.39.
DEB=https://deb.debian.org/debian/pool/main
mkdir -p "$BASE/debs" "$BASE/swipl-root" "$BASE/swipl-lib"
for p in \
  s/swi-prolog/swi-prolog-core_9.2.9+dfsg-1+b1_amd64.deb \
  s/swi-prolog/swi-prolog-core-packages_9.2.9+dfsg-1+b1_amd64.deb \
  s/swi-prolog/swi-prolog-nox_9.2.9+dfsg-1+b1_amd64.deb \
  g/google-perftools/libtcmalloc-minimal4_2.10-1_amd64.deb ; do
  curl -sS -o "$BASE/debs/$(basename "$p")" "$DEB/$p"
done
for d in "$BASE"/debs/*.deb; do dpkg-deb -x "$d" "$BASE/swipl-root"; done

# 4. Claude Code 2.1.332 (drives the host acceptance suites).
npm install --prefix "$BASE/npm" @anthropic-ai/claude-code@2.1.332

# 5. Launcher on PATH: Claude Code gives hooks a reduced environment, so LD_LIBRARY_PATH
#    does not reach swipl and the hook fails with a missing libtcmalloc error.
cat > "$BASE/bin/swipl" <<EOF
#!/bin/sh
export LD_LIBRARY_PATH=$BASE/swipl-root/usr/lib/x86_64-linux-gnu
exec $BASE/swipl-root/usr/bin/swipl "\$@"
EOF
chmod +x "$BASE/bin/swipl"

export RUSTUP_HOME="$BASE/rustup" CARGO_HOME="$BASE/cargo"
export PATH="$BASE/bin:$BASE/npm/node_modules/.bin:$BASE/cargo/bin:$PATH"

# 6. Disposable copies. The Rust tree must sit at ../<rust> from the SWI tree.
cp -a "$BASE/large/latchguard" "$BASE/run/rust"
cp -a "$BASE/large/latchguard-swipl" "$BASE/run/swipl"

# 7. Rust baseline.
cd "$BASE/run/rust"
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace 2>&1 | tee "$BASE/logs/rust-test.log"
cargo build --locked --workspace 2>&1 | tee "$BASE/logs/rust-build.log"
claude plugin validate .
python3 tests/host_acceptance.py 2>&1 | tee "$BASE/logs/rust-host.log"
python3 tests/timeout_cleanup.py

# 8. Shipped binaries, as delivered, over the real host.
cd "$BASE/large/latchguard"
python3 tests/host_acceptance.py 2>&1 | tee "$BASE/logs/rust-shipped-host.log"

# 9. SWI-Prolog implementation.
cd "$BASE/run/swipl"
python3 tests/timeout_cleanup.py
python3 ../rust/tests/timeout_cleanup.py
python3 tests/compare.py ../rust 2>&1 | tee "$BASE/logs/compare.json"
claude plugin validate .
python3 tests/host_acceptance.py 2>&1 | tee "$BASE/logs/swipl-host.log"
