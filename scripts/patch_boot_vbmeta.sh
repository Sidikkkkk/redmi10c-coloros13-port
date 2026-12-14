#!/usr/bin/env bash
# ==============================================================================
# patch_boot_vbmeta.sh — Disable AVB/dm-verity in fstab, vbmeta, and optionally
# patch vendor_boot/boot cmdline (e.g., selinux=permissive for first-boot bring-up)
# ==============================================================================

set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_ROOT/scripts/common.sh"

TOOLS_DIR="${TOOLS_DIR:-$REPO_ROOT/tools}"
BIN_DIR="$TOOLS_DIR/bin"
export PATH="$BIN_DIR:$PATH"

BASE_IMAGES="${1:-$REPO_ROOT/build/baserom/images}"
DISABLE_AVB="${DISABLE_AVB:-true}"
SELINUX_PERMISSIVE="${SELINUX_PERMISSIVE:-true}"

phase "PATCHING FSTAB, VBMETA & BOOT PARAMETERS (REDMI 10C)"

patch_fstab_file() {
    local f="$1"
    log AVB "Cleaning AVB/verify flags in $f"
    sed -i -E \
        -e 's/,avb_keys=[^,[:space:]]+//g' \
        -e 's/,avb=[^,[:space:]]+//g' \
        -e 's/,avb([,[:space:]]|$)/\1/g' \
        -e 's/,verify=[^,[:space:]]+//g' \
        -e 's/,verify([,[:space:]]|$)/\1/g' \
        -e 's/,forceencrypt=[^,[:space:]]+//g' \
        -e 's/,forcefdeorfbe=[^,[:space:]]+//g' \
        "$f"
}

if bool_is_true "$DISABLE_AVB"; then
    # 1. Clean fstab files inside extracted vendor / odm / system
    while IFS= read -r -d '' fstab; do
        patch_fstab_file "$fstab"
    done < <(find "$BASE_IMAGES" -maxdepth 4 -type f -name 'fstab*' -print0 2>/dev/null)

    # 2. Patch all vbmeta*.img headers (set byte offset 123 = 0x03: disable-verity + disable-verification)
    python3 - "$BASE_IMAGES" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
patched = 0
for img in sorted(root.glob("vbmeta*.img")):
    data = bytearray(img.read_bytes())
    if len(data) < 124 or data[0:4] != b"AVB0":
        print(f"[SKIP] {img.name} is not an AVB0 image")
        continue
    data[123] = 0x03
    img.write_bytes(bytes(data))
    print(f"[OK] Disabled verity & verification in {img.name} (offset 123 -> 0x03)")
    patched += 1
if patched == 0:
    print("[INFO] No standalone vbmeta*.img found in base images (will still disable AVB via fastboot flags)")
PY
fi

# 3. Optionally patch vendor_boot.img (first-stage fstab AVB removal & selinux=permissive cmdline)
if [[ -f "$BASE_IMAGES/vendor_boot.img" ]] && command -v magiskboot >/dev/null 2>&1; then
    if bool_is_true "$DISABLE_AVB" || bool_is_true "$SELINUX_PERMISSIVE"; then
        VB_WORK="$BASE_IMAGES/_vb_work"
        rm -rf "$VB_WORK"
        mkdir -p "$VB_WORK"
        cp -f "$BASE_IMAGES/vendor_boot.img" "$VB_WORK/vendor_boot.img"
        (
            cd "$VB_WORK"
            if magiskboot unpack -h vendor_boot.img >/dev/null 2>&1; then
                changed=false
                # Patch first-stage ramdisk fstab.qcom if present
                if [[ -f ramdisk.cpio ]] && bool_is_true "$DISABLE_AVB"; then
                    mkdir -p rd
                    (cd rd && cpio -idm --quiet < ../ramdisk.cpio 2>/dev/null || true)
                    while IFS= read -r -d '' r_fstab; do
                        patch_fstab_file "$r_fstab"
                        changed=true
                    done < <(find rd -type f -name 'fstab*' -print0 2>/dev/null)
                    if [[ "$changed" == "true" ]]; then
                        (cd rd && find . | cpio -o -H newc --quiet > ../ramdisk.cpio)
                    fi
                    rm -rf rd
                fi
                # Patch cmdline in vendor_boot header if SELINUX_PERMISSIVE=true
                if [[ -f header ]] && bool_is_true "$SELINUX_PERMISSIVE"; then
                    if grep -q '^cmdline=' header; then
                        if ! grep -q 'androidboot\.selinux=permissive' header; then
                            sed -i 's/^cmdline=\(.*\)/cmdline=\1 androidboot.selinux=permissive/' header
                            changed=true
                            log BOOT "Added androidboot.selinux=permissive to vendor_boot.img cmdline"
                        fi
                    fi
                fi
                if [[ "$changed" == "true" ]]; then
                    if magiskboot repack vendor_boot.img new_vendor_boot.img >/dev/null 2>&1 && [[ -s new_vendor_boot.img ]]; then
                        cp -f new_vendor_boot.img "$BASE_IMAGES/vendor_boot.img"
                        log BOOT "Successfully repacked patched vendor_boot.img"
                    else
                        log WARN "magiskboot repack failed for vendor_boot.img; keeping stock vendor_boot.img"
                    fi
                fi
            else
                log WARN "Could not unpack vendor_boot.img with magiskboot; keeping stock vendor_boot.img"
            fi
        )
        rm -rf "$VB_WORK"
    fi
fi

# 4. Also patch boot.img cmdline if SELINUX_PERMISSIVE=true and boot.img carries cmdline
if [[ -f "$BASE_IMAGES/boot.img" ]] && bool_is_true "$SELINUX_PERMISSIVE" && command -v magiskboot >/dev/null 2>&1; then
    B_WORK="$BASE_IMAGES/_boot_work"
    rm -rf "$B_WORK"
    mkdir -p "$B_WORK"
    cp -f "$BASE_IMAGES/boot.img" "$B_WORK/boot.img"
    (
        cd "$B_WORK"
        if magiskboot unpack -h boot.img >/dev/null 2>&1 && [[ -f header ]]; then
            if grep -q '^cmdline=' header && ! grep -q 'androidboot\.selinux=permissive' header; then
                sed -i 's/^cmdline=\(.*\)/cmdline=\1 androidboot.selinux=permissive/' header
                if magiskboot repack boot.img new_boot.img >/dev/null 2>&1 && [[ -s new_boot.img ]]; then
                    cp -f new_boot.img "$BASE_IMAGES/boot.img"
                    log BOOT "Added androidboot.selinux=permissive to boot.img cmdline"
                else
                    log WARN "magiskboot repack failed for boot.img; keeping stock boot.img"
                fi
            fi
        fi
    )
    rm -rf "$B_WORK"
fi

log AVB "Boot/VBMeta/fstab patching step complete."
