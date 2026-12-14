#!/usr/bin/env bash
# ==============================================================================
# split_for_release.sh — Split output archives > 1800 MiB for GitHub Releases
# (GitHub Releases enforces a hard 2 GiB per-file asset limit)
# Usage: split_for_release.sh <input_dir> <release_dir>
# ==============================================================================

set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_ROOT/scripts/common.sh"

IN_DIR="${1:-$REPO_ROOT/out}"
REL_DIR="${2:-$REPO_ROOT/out/release_assets}"
MAX_BYTES=$((1887436800)) # 1800 MiB

mkdir -p "$REL_DIR"

for f in "$IN_DIR"/*.zip; do
    [[ -f "$f" ]] || continue
    base=$(basename "$f")
    sz=$(stat -c%s "$f")
    if (( sz <= MAX_BYTES )); then
        cp -f "$f" "$REL_DIR/$base"
        log RELEASE "Kept single asset: $base ($(human_bytes "$sz"))"
    else
        log RELEASE "Splitting $base ($(human_bytes "$sz")) into 1800 MiB parts for GitHub Release..."
        split -b 1800M -d -a 3 "$f" "$REL_DIR/${base}.part"
    fi
done

[[ -f "$IN_DIR/SHA256SUMS.txt" ]] && cp -f "$IN_DIR/SHA256SUMS.txt" "$REL_DIR/SHA256SUMS.txt"

(
    cd "$REL_DIR"
    sha256sum * > RELEASE_ASSETS_SHA256.txt 2>/dev/null || true
)
ls -lh "$REL_DIR"
