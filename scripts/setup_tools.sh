#!/usr/bin/env bash
# ==============================================================================
# setup_tools.sh — Install system dependencies and verified Android x86_64 tools
# Designed for Ubuntu 24.04 (GitHub Actions runner or local Linux/WSL x86_64)
# ==============================================================================

set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_ROOT/scripts/common.sh"

TOOLS_DIR="${TOOLS_DIR:-$REPO_ROOT/tools}"
BIN_DIR="$TOOLS_DIR/bin"
IMGEXT_DIR="$TOOLS_DIR/imgextractor"

mkdir -p "$BIN_DIR" "$IMGEXT_DIR"

phase "INSTALLING SYSTEM PACKAGES"
if [[ "${SKIP_APT:-false}" != "true" ]] && command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    sudo apt-get update -y
    sudo apt-get install -y --no-install-recommends \
        android-sdk-libsparse-utils \
        aria2 \
        attr \
        bc \
        brotli \
        ca-certificates \
        curl \
        e2fsprogs \
        erofs-utils \
        git \
        jq \
        p7zip-full \
        python3 \
        python3-pip \
        unzip \
        zip \
        zstd
fi

phase "INSTALLING PYTHON OPLUS-OTA CLIENT"
python3 -m pip install --quiet --disable-pip-version-check --break-system-packages \
    "git+https://github.com/fishing-agents/oplus-ota.git" \
    || python3 -m pip install --quiet --disable-pip-version-check \
        "git+https://github.com/fishing-agents/oplus-ota.git"

download_elf() {
    local name="$1"
    shift
    local dest="$BIN_DIR/$name"
    for url in "$@"; do
        log TOOLS "Downloading $name from $url"
        if curl -fsSL --retry 3 --connect-timeout 20 -o "$dest.tmp" "$url"; then
            local magic
            magic=$(od -An -tx1 -N4 "$dest.tmp" | tr -d ' \n')
            if [[ "$magic" == "7f454c46" ]]; then
                mv -f "$dest.tmp" "$dest"
                chmod +x "$dest"
                log TOOLS "Verified ELF binary: $name ($(stat -c%s "$dest") bytes)"
                return 0
            else
                log WARN "$name from $url is not a valid ELF binary (magic=$magic), trying fallback..."
                rm -f "$dest.tmp"
            fi
        fi
    done
    die "Failed to download valid ELF binary for $name"
}

phase "FETCHING PAYLOAD-DUMPER-GO (x86_64)"
PDG_URL="https://github.com/ssut/payload-dumper-go/releases/download/2.1.0/payload-dumper-go_2.1.0_linux_amd64.tar.gz"
curl -fsSL --retry 3 -o "$TOOLS_DIR/pdg.tar.gz" "$PDG_URL"
tar -xzf "$TOOLS_DIR/pdg.tar.gz" -C "$BIN_DIR" payload-dumper-go
chmod +x "$BIN_DIR/payload-dumper-go"
rm -f "$TOOLS_DIR/pdg.tar.gz"
log TOOLS "Installed payload-dumper-go ($(stat -c%s "$BIN_DIR/payload-dumper-go") bytes)"

phase "FETCHING EROFS-TOOLS (extract.erofs / mkfs.erofs)"
GH_CURL_ARGS=()
[[ -n "${GH_TOKEN:-}" ]] && GH_CURL_ARGS=(-H "Authorization: Bearer $GH_TOKEN")
EROFS_API="https://api.github.com/repos/sekaiacg/erofs-tools/releases/latest"
EROFS_URL=$(curl -fsSL "${GH_CURL_ARGS[@]}" "$EROFS_API" 2>/dev/null | jq -r '.assets[] | select(.name | test("Linux_x86_64.*\\.zip$")) | .browser_download_url' | head -n 1 || true)
if [[ -n "$EROFS_URL" && "$EROFS_URL" != "null" ]]; then
    log TOOLS "Downloading erofs-tools from $EROFS_URL"
    curl -fsSL --retry 3 -o "$TOOLS_DIR/erofs-tools.zip" "$EROFS_URL"
    unzip -qo "$TOOLS_DIR/erofs-tools.zip" -d "$TOOLS_DIR/erofs-tmp"
    find "$TOOLS_DIR/erofs-tmp" -type f \( -name 'extract.erofs' -o -name 'mkfs.erofs' -o -name 'dump.erofs' -o -name 'fsck.erofs' \) -exec cp -f {} "$BIN_DIR/" \;
    chmod +x "$BIN_DIR"/*.erofs 2>/dev/null || true
    rm -rf "$TOOLS_DIR/erofs-tmp" "$TOOLS_DIR/erofs-tools.zip"
fi

TORAIDL_BASE="https://raw.githubusercontent.com/toraidl/coloros_port/COS16/OOS16/bin/Linux/x86_64"
NOTHINGSVN_BASE="https://raw.githubusercontent.com/ncd03-nb/nothingsvn_xiaomi-oplus-toolbuild/main/bin/Linux/x86_64"

if [[ ! -x "$BIN_DIR/extract.erofs" ]]; then
    download_elf extract.erofs "$TORAIDL_BASE/extract.erofs" "$NOTHINGSVN_BASE/extract.erofs"
fi
if [[ ! -x "$BIN_DIR/mkfs.erofs" ]]; then
    download_elf mkfs.erofs "$TORAIDL_BASE/mkfs.erofs" "$NOTHINGSVN_BASE/mkfs.erofs"
fi

phase "FETCHING ANDROID PARTITION & BOOT BINARIES (x86_64)"
for tool in lpmake lpunpack make_ext4fs e2fsdroid mke2fs magiskboot simg2img img2simg; do
    download_elf "$tool" "$TORAIDL_BASE/$tool" "$NOTHINGSVN_BASE/$tool"
done

phase "FETCHING EXT4 IMGEXTRACTOR & SDAT2IMG SCRIPTS"
curl -fsSL --retry 3 -o "$BIN_DIR/sdat2img.py" \
    "$TORAIDL_BASE/sdat2img.py" \
    || curl -fsSL --retry 3 -o "$BIN_DIR/sdat2img.py" "$NOTHINGSVN_BASE/sdat2img.py"
chmod +x "$BIN_DIR/sdat2img.py"

IMGEXT_RAW_BASE="https://raw.githubusercontent.com/ncd03-nb/nothingsvn_xiaomi-oplus-toolbuild/main/bin/imgextractor"
IMGEXT_RAW_ALT="https://raw.githubusercontent.com/toraidl/coloros_port/COS16/OOS16/bin/imgextractor"
for fname in imgextractor.py ext4.py; do
    curl -fsSL --retry 3 -o "$IMGEXT_DIR/$fname" "$IMGEXT_RAW_BASE/$fname" \
        || curl -fsSL --retry 3 -o "$IMGEXT_DIR/$fname" "$IMGEXT_RAW_ALT/$fname" \
        || log WARN "Could not fetch $fname; EXT4 unpack will fall back to loop mount"
done
chmod +x "$IMGEXT_DIR"/*.py 2>/dev/null || true
[[ -f "$IMGEXT_DIR/imgextractor.py" && -f "$IMGEXT_DIR/ext4.py" ]] && log TOOLS "Installed imgextractor into $IMGEXT_DIR" || true

phase "VERIFYING INSTALLED TOOLCHAIN"
for req in payload-dumper-go extract.erofs mkfs.erofs lpmake lpunpack make_ext4fs e2fsdroid magiskboot simg2img; do
    [[ -x "$BIN_DIR/$req" ]] || die "Missing executable in $BIN_DIR: $req"
done
log INFO "All required Android ROM porting tools are installed in $BIN_DIR"
