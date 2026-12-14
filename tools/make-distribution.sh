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

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM

# Write the tar first and check the status of `git archive` itself.
# A pipeline into gzip would report only the status of gzip, so an archive
# failure would stay invisible and the script would publish a short file.
tarball="$work/$name.tar"
if ! git archive --format=tar --prefix="$name/" HEAD -- . \
    ':(exclude)LATCHGUARD-FREEBUFF-HANDOFF.zip' \
    ':(exclude)latchguard-v0.1-rust-swipl-handoff.zip' \
    > "$tarball"
then
    echo "make-distribution: git archive failed; no distribution written" >&2
    exit 1
fi
if [ ! -s "$tarball" ]; then
    echo "make-distribution: git archive wrote no data; no distribution written" >&2
    exit 1
fi
if ! tar -tf "$tarball" > /dev/null
then
    echo "make-distribution: git archive wrote an unreadable tar; no distribution written" >&2
    exit 1
fi

if ! gzip -9n -c "$tarball" > "$archive.part"
then
    echo "make-distribution: gzip failed; no distribution written" >&2
    rm -f "$archive.part"
    exit 1
fi
if ! gzip -t "$archive.part"
then
    echo "make-distribution: compressed archive is damaged; no distribution written" >&2
    rm -f "$archive.part"
    exit 1
fi
mv "$archive.part" "$archive"

(cd "$out" && sha256sum "$name.tar.gz" > "$name.tar.gz.sha256")

# One checksum per file, in archive order, for a distributor to compare.
tar -xzf "$archive" -C "$work"
(cd "$work" && find "$name" -type f -print0 | sort -z | xargs -0 sha256sum) \
    > "$out/$name.files.sha256"

cat "$out/$name.tar.gz.sha256"
