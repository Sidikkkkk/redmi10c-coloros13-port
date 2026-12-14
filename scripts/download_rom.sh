#!/usr/bin/env bash
# ==============================================================================
# download_rom.sh — Reliable multi-connection ROM downloader (Xiaomi & OPlus CDN)
# Usage: download_rom.sh <url> <output_file> [label] [alt_url]
# ==============================================================================

set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_ROOT/scripts/common.sh"

URL="${1:-}"
OUT_FILE="${2:-}"
LABEL="${3:-ROM}"
ALT_URL="${4:-}"

[[ -n "$URL" && -n "$OUT_FILE" ]] || die "Usage: download_rom.sh <url> <output_file> [label] [alt_url]"
mkdir -p "$(dirname "$OUT_FILE")"

is_oplus_cdn() {
    [[ "$1" =~ (allawnofs|allawnfs|allawntech|oppomobile|heytapdownload|oplus|oneplus) ]]
}

try_download() {
    local target_url="$1"
    local out="$2"
    local out_dir out_name
    out_dir="$(dirname "$out")"
    out_name="$(basename "$out")"

    local aria_headers=()
    local curl_headers=()
    if is_oplus_cdn "$target_url"; then
        aria_headers+=(--header="userId: oplus-ota|16002018" --header="User-Agent: okhttp/3.12.12")
        curl_headers+=(-H "userId: oplus-ota|16002018" -H "User-Agent: okhttp/3.12.12")
    else
        aria_headers+=(--header="User-Agent: Mozilla/5.0 (X11; Linux x86_64) Chrome/126.0.0.0")
        curl_headers+=(-H "User-Agent: Mozilla/5.0 (X11; Linux x86_64) Chrome/126.0.0.0")
    fi

    rm -f "$out" "$out.aria2"

    if command -v aria2c >/dev/null 2>&1; then
        log DOWNLOAD "Downloading $LABEL via aria2c..."
        if aria2c -x 16 -s 16 -k 1M --file-allocation=none --allow-overwrite=true \
            --auto-file-renaming=false --retry-wait=5 --max-tries=5 \
            --console-log-level=warn --summary-interval=15 \
            "${aria_headers[@]}" -d "$out_dir" -o "$out_name" "$target_url"; then
            return 0
        fi
        log WARN "aria2c failed for $LABEL, retrying with curl..."
        rm -f "$out" "$out.aria2"
    fi

    log DOWNLOAD "Downloading $LABEL via curl..."
    curl -fSL --retry 5 --retry-delay 5 --connect-timeout 30 \
        "${curl_headers[@]}" -o "$out" "$target_url"
}

validate_download() {
    local f="$1"
    [[ -f "$f" ]] || return 1
    local sz
    sz=$(stat -c%s "$f")
    # Any real Android ROM archive must be at least 100 MiB
    if (( sz < 104857600 )); then
        log WARN "Downloaded file $f is too small ($sz bytes) — likely an HTML error or expired link."
        return 1
    fi
    local head_hex
    head_hex=$(od -An -tx1 -N4 "$f" | tr -d ' \n')
    # Check ZIP (504b0304), GZIP/TGZ (1f8b), TAR/ZSTD/7z — reject HTML ('3c21' or '3c68')
    if [[ "$head_hex" == 3c21* || "$head_hex" == 3c68* || "$head_hex" == 3c48* || "$head_hex" == 7b22* ]]; then
        log WARN "Downloaded file appears to be HTML/JSON instead of a ROM archive (magic=$head_hex)."
        return 1
    fi
    log DOWNLOAD "Verified $LABEL: $(human_bytes "$sz") -> $f"
    return 0
}

if try_download "$URL" "$OUT_FILE" && validate_download "$OUT_FILE"; then
    exit 0
fi

if [[ -n "$ALT_URL" && "$ALT_URL" != "$URL" ]]; then
    log WARN "Primary URL failed for $LABEL; trying alternate CDN URL..."
    if try_download "$ALT_URL" "$OUT_FILE" && validate_download "$OUT_FILE"; then
        exit 0
    fi
fi

die "Failed to download valid $LABEL archive from $URL"
