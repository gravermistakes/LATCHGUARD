#!/bin/sh
# Build the lightweight source distribution from the current commit.
#
# The archive leaves out the two historical zip files. They stay in the
# repository as provenance; see README.md, "Source distribution".
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

name=latchguard-0.2.0
out=${1:-dist}
mkdir -p "$out"
archive="$out/$name.tar.gz"

git archive --format=tar --prefix="$name/" HEAD -- . \
    ':(exclude)LATCHGUARD-FREEBUFF-HANDOFF.zip' \
    ':(exclude)latchguard-v0.1-rust-swipl-handoff.zip' \
    | gzip -9n > "$archive.part"
mv "$archive.part" "$archive"

(cd "$out" && sha256sum "$name.tar.gz" > "$name.tar.gz.sha256")

# One checksum per file, in archive order, for a distributor to compare.
tmp=$(mktemp -d)
tar -xzf "$archive" -C "$tmp"
(cd "$tmp" && find "$name" -type f -print0 | sort -z | xargs -0 sha256sum) \
    > "$out/$name.files.sha256"
rm -rf "$tmp"

cat "$out/$name.tar.gz.sha256"
