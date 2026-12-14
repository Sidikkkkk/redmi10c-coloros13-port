#!/usr/bin/env bash
# ==============================================================================
# repack_rom.sh — Repack Redmi 10C (fog) EXT4 logical partitions -> Virtual A/B
# super.img -> Recovery Flashable ZIP (chunked raw super) &/or Fastboot Package
# ==============================================================================

set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_ROOT/scripts/common.sh"
source "$REPO_ROOT/config/fog_device.env"

TOOLS_DIR="${TOOLS_DIR:-$REPO_ROOT/tools}"
BIN_DIR="$TOOLS_DIR/bin"
export PATH="$BIN_DIR:$PATH"

BASE_IMAGES="${1:-$REPO_ROOT/build/baserom/images}"
OUT_DIR="${2:-$REPO_ROOT/out}"
BUILD_TAG="${3:-ColorOS13_OP8T_Redmi10C_fog}"
OUTPUT_FORMAT="${OUTPUT_FORMAT:-both}"   # recovery_zip | fastboot_zip | both

CONFIG_DIR="$BASE_IMAGES/config"
mkdir -p "$OUT_DIR" "$CONFIG_DIR"

phase "BUILDING EXT4 LOGICAL PARTITIONS FOR REDMI 10C (KERNEL 4.19)"

PACKED_PARTS=()
for part in system system_ext product vendor odm mi_ext; do
    dir="$BASE_IMAGES/$part"
    img="$BASE_IMAGES/$part.img"
    if [[ -d "$dir" ]]; then
        log REPACK "Repairing fs_config & file_contexts for /$part..."
        python3 "$REPO_ROOT/scripts/fix_selinux_metadata.py" \
            "$dir" "$CONFIG_DIR/${part}_fs_config" "$CONFIG_DIR/${part}_file_contexts"

        raw_bytes=$(du -sb "$dir" | awk '{print $1}')
        # Calculate EXT4 size: raw + 7% overhead + 48 MiB, 4 KiB aligned
        extra=$(( raw_bytes / 14 + 50331648 ))
        img_size=$(( ((raw_bytes + extra + 4095) / 4096) * 4096 ))
        log REPACK "Packing $part.img (EXT4): dir=$(human_bytes "$raw_bytes"), alloc=$(human_bytes "$img_size")"

        rm -f "$img"
        built=false
        for attempt in 1 2 3; do
            if make_ext4fs -J -T 1700000000 \
                -S "$CONFIG_DIR/${part}_file_contexts" \
                -l "$img_size" \
                -C "$CONFIG_DIR/${part}_fs_config" \
                -L "$part" -a "$part" \
                "$img" "$dir"; then
                built=true
                break
            fi
            log WARN "make_ext4fs attempt $attempt failed for $part (likely tight size); increasing size by +64 MiB..."
            rm -f "$img"
            img_size=$(( img_size + 67108864 ))
        done

        [[ "$built" == "true" && -s "$img" ]] || die "Failed to build EXT4 image for $part"

        # Shrink EXT4 image tightly with e2fsck + resize2fs -M (saves hundreds of MiB inside 8.5 GiB super!)
        e2fsck -fy "$img" >/dev/null 2>&1 || true
        if resize2fs -M "$img" >/dev/null 2>&1; then
            # Add small 8 MiB safety buffer after minimum shrink & 4 KiB align
            cur_sz=$(stat -c%s "$img")
            padded=$(( ((cur_sz + 8388608 + 4095) / 4096) * 4096 ))
            resize2fs "$img" "$((padded / 4096))" >/dev/null 2>&1 || true
            truncate -s "$padded" "$img" || true
        fi

        log REPACK "Built $part.img -> $(human_bytes "$(stat -c%s "$img")")"
        rm -rf "$dir"
        PACKED_PARTS+=("$part")
    elif [[ -f "$img" ]]; then
        # Ensure pre-existing image is unsparse for lpmake
        if [[ "$(detect_img_type "$img")" == "sparse" ]]; then
            simg2img "$img" "$img.raw"
            mv -f "$img.raw" "$img"
        fi
        PACKED_PARTS+=("$part")
    fi
done

[[ ${#PACKED_PARTS[@]} -gt 0 ]] || die "No dynamic partitions available to pack into super.img"

phase "CHECKING REDMI 10C SUPER PARTITION CAPACITY (8.5 GiB)"
TOTAL_IMG_BYTES=0
for part in "${PACKED_PARTS[@]}"; do
    sz=$(stat -c%s "$BASE_IMAGES/$part.img")
    TOTAL_IMG_BYTES=$((TOTAL_IMG_BYTES + sz))
    printf '  - %-12s : %12d bytes (%s)\n' "$part.img" "$sz" "$(human_bytes "$sz")"
done
printf '  -----------------------------------------------------\n'
printf '  - %-12s : %12d bytes (%s)\n' "TOTAL" "$TOTAL_IMG_BYTES" "$(human_bytes "$TOTAL_IMG_BYTES")"
printf '  - %-12s : %12d bytes (%s)\n' "LIMIT" "$SUPER_GROUP_SIZE" "$(human_bytes "$SUPER_GROUP_SIZE")"

if (( TOTAL_IMG_BYTES > SUPER_GROUP_SIZE )); then
    die "Total dynamic partition size ($TOTAL_IMG_BYTES B) exceeds Redmi 10C super limit ($SUPER_GROUP_SIZE B)! Re-run with debloat_level=aggressive."
fi

build_super_img() {
    local out_super="$1"
    local mode="$2"   # raw | sparse
    local lp_args=(
        -F
        --output "$out_super"
        --metadata-size "$SUPER_METADATA_SIZE"
        --super-name super
        --block-size "$SUPER_BLOCK_SIZE"
        --device "super:$SUPER_PARTITION_SIZE"
        --virtual-ab
        --metadata-slots 3
        --group "${SUPER_GROUP_NAME}_a:$SUPER_GROUP_SIZE"
        --group "${SUPER_GROUP_NAME}_b:$SUPER_GROUP_SIZE"
    )
    if [[ "$mode" == "sparse" ]]; then
        lp_args+=(--sparse)
    fi
    for part in "${PACKED_PARTS[@]}"; do
        local sz
        sz=$(stat -c%s "$BASE_IMAGES/$part.img")
        lp_args+=(
            --partition "${part}_a:readonly:${sz}:${SUPER_GROUP_NAME}_a"
            --image "${part}_a=$BASE_IMAGES/$part.img"
            --partition "${part}_b:readonly:0:${SUPER_GROUP_NAME}_b"
        )
    done
    log REPACK "Running lpmake ($mode) -> $out_super"
    lpmake "${lp_args[@]}"
    [[ -s "$out_super" ]] || die "lpmake failed to generate $out_super"
    log REPACK "Created $out_super ($(human_bytes "$(stat -c%s "$out_super")"))"
}

# Collect hardware images to ship alongside super.img (only safe flashable partitions)
SHIP_IMAGES=()
for hw_img in boot.img vendor_boot.img dtbo.img vbmeta.img vbmeta_system.img vbmeta_vendor.img; do
    if [[ -f "$BASE_IMAGES/$hw_img" ]]; then
        SHIP_IMAGES+=("$hw_img")
    fi
done
log REPACK "Hardware images bundled with ROM: ${SHIP_IMAGES[*]:-none}"

# 1. Build Recovery Flashable ZIP (chunked RAW super.img <= 1.5 GiB per chunk -> safe on all TWRP/OrangeFox!)
if [[ "$OUTPUT_FORMAT" == "recovery_zip" || "$OUTPUT_FORMAT" == "both" ]]; then
    phase "PACKAGING RECOVERY FLASHABLE ZIP (ORANGEFOX / TWRP)"
    REC_STAGE="$OUT_DIR/${BUILD_TAG}_recovery_stage"
    rm -rf "$REC_STAGE"
    mkdir -p "$REC_STAGE/images" "$REC_STAGE/super"
    cp -a "$REPO_ROOT/patches/flasher/META-INF" "$REC_STAGE/"
    chmod 0755 "$REC_STAGE/META-INF/com/google/android/update-binary"

    for hw_img in "${SHIP_IMAGES[@]}"; do
        cp -f "$BASE_IMAGES/$hw_img" "$REC_STAGE/images/$hw_img"
    done

    build_super_img "$BASE_IMAGES/super_raw.img" "raw"
    log REPACK "Splitting raw super.img into 1500 MiB chunks (prevents BusyBox 4 GiB ZIP64 errors in Recovery)..."
    split -b 1500M -d -a 2 "$BASE_IMAGES/super_raw.img" "$REC_STAGE/super/super.img."
    rm -f "$BASE_IMAGES/super_raw.img"

    REC_ZIP="$OUT_DIR/${BUILD_TAG}_RECOVERY.zip"
    rm -f "$REC_ZIP"
    (
        cd "$REC_STAGE"
        zip -r -1 "$REC_ZIP" META-INF images super >/dev/null
    )
    rm -rf "$REC_STAGE"
    log REPACK "Recovery ZIP ready: $REC_ZIP ($(human_bytes "$(stat -c%s "$REC_ZIP")"))"
fi

# 2. Build Fastboot Package ZIP (sparse super.img + flash_fastboot.bat / .sh)
if [[ "$OUTPUT_FORMAT" == "fastboot_zip" || "$OUTPUT_FORMAT" == "both" ]]; then
    phase "PACKAGING FASTBOOT FLASH PACKAGE (WINDOWS & LINUX)"
    FB_STAGE="$OUT_DIR/${BUILD_TAG}_fastboot_stage"
    rm -rf "$FB_STAGE"
    mkdir -p "$FB_STAGE/images"
    cp -f "$REPO_ROOT/patches/flasher/flash_fastboot.sh" "$FB_STAGE/"
    cp -f "$REPO_ROOT/patches/flasher/flash_fastboot.bat" "$FB_STAGE/"
    chmod +x "$FB_STAGE/flash_fastboot.sh"

    for hw_img in "${SHIP_IMAGES[@]}"; do
        cp -f "$BASE_IMAGES/$hw_img" "$FB_STAGE/images/$hw_img"
    done

    build_super_img "$FB_STAGE/images/super.img" "sparse"

    FB_ZIP="$OUT_DIR/${BUILD_TAG}_FASTBOOT.zip"
    rm -f "$FB_ZIP"
    (
        cd "$FB_STAGE"
        zip -r -1 "$FB_ZIP" images flash_fastboot.sh flash_fastboot.bat >/dev/null
    )
    rm -rf "$FB_STAGE"
    log REPACK "Fastboot ZIP ready: $FB_ZIP ($(human_bytes "$(stat -c%s "$FB_ZIP")"))"
fi

# Remove intermediate dynamic partition .img files
for part in "${PACKED_PARTS[@]}"; do
    rm -f "$BASE_IMAGES/$part.img"
done

# Generate SHA256SUMS for all final archives
(
    cd "$OUT_DIR"
    sha256sum *.zip > SHA256SUMS.txt 2>/dev/null || true
)

phase "REPACK COMPLETE"
ls -lh "$OUT_DIR"
