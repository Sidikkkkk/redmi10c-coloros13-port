#!/usr/bin/env bash
# ==============================================================================
# unpack_rom.sh — Universal ROM extractor (payload.bin, fastboot super.img, dat.br)
# Usage: unpack_rom.sh <rom_archive> <work_dir> <role: base|port> [partition_csv]
# ==============================================================================

set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_ROOT/scripts/common.sh"

TOOLS_DIR="${TOOLS_DIR:-$REPO_ROOT/tools}"
BIN_DIR="$TOOLS_DIR/bin"
export PATH="$BIN_DIR:$PATH"

ARCHIVE="${1:-}"
OUT_DIR="${2:-}"
ROLE="${3:-base}"
PARTITIONS_CSV="${4:-}"

[[ -f "$ARCHIVE" && -n "$OUT_DIR" ]] || die "Usage: unpack_rom.sh <rom_archive> <work_dir> <role: base|port> [partition_csv]"

IMAGES_DIR="$OUT_DIR/images"
CONFIG_DIR="$IMAGES_DIR/config"
mkdir -p "$IMAGES_DIR" "$CONFIG_DIR"

phase "UNPACKING ${ROLE^^} ROM ARCHIVE: $(basename "$ARCHIVE")"
disk_report "$OUT_DIR"

extract_super_img() {
    local super_path="$1"
    local img_type
    img_type=$(detect_img_type "$super_path")
    if [[ "$img_type" == "sparse" ]]; then
        log UNPACK "Converting sparse super.img to raw..."
        simg2img "$super_path" "$super_path.raw"
        mv -f "$super_path.raw" "$super_path"
    fi
    log UNPACK "Unpacking dynamic partitions from super.img via lpunpack..."
    lpunpack "$super_path" "$IMAGES_DIR"
    rm -f "$super_path"
    # Normalize _a suffix if lpunpack emitted *_a.img
    for f in "$IMAGES_DIR"/*_a.img; do
        [[ -f "$f" ]] || continue
        local base="${f%_a.img}.img"
        [[ ! -f "$base" ]] && mv -f "$f" "$base"
    done
    # Remove empty _b slot placeholders
    rm -f "$IMAGES_DIR"/*_b.img
}

# Detect archive type and unpack partition .img files
if [[ "$ARCHIVE" == *.tgz || "$ARCHIVE" == *.tar.gz ]]; then
    log UNPACK "Detected Fastboot .tgz archive"
    mkdir -p "$OUT_DIR/raw_tgz"
    tar -xzf "$ARCHIVE" -C "$OUT_DIR/raw_tgz"
    find "$OUT_DIR/raw_tgz" -type f -name '*.img' -exec mv -f {} "$IMAGES_DIR/" \;
    rm -rf "$OUT_DIR/raw_tgz"
    if [[ -f "$IMAGES_DIR/super.img" ]]; then
        extract_super_img "$IMAGES_DIR/super.img"
    fi
else
    # Inspect ZIP listing without full extraction
    zip_list=$(unzip -Z1 "$ARCHIVE" 2>/dev/null || 7z l -slt "$ARCHIVE" | awk -F' = ' '/^Path = /{print $2}')

    if grep -qx 'payload.bin' <<< "$zip_list"; then
        log UNPACK "Detected A/B OTA ZIP with payload.bin"
        PDG_ARGS=(-o "$IMAGES_DIR" -c "$(nproc)")
        if [[ -n "$PARTITIONS_CSV" ]]; then
            # Intersect requested partitions with partitions actually present in payload.bin
            # (payload-dumper-go v2 exits with error if any requested partition is absent)
            AVAIL_RAW=$(payload-dumper-go -l "$ARCHIVE" 2>&1 || true)
            FILTERED_CSV=$(python3 - "$PARTITIONS_CSV" "$AVAIL_RAW" <<'PY'
import re, sys
req = [p.strip() for p in sys.argv[1].split(",") if p.strip()]
avail_text = sys.argv[2]
avail = set(re.findall(r'\b([a-zA-Z0-9_]+)\s*\(', avail_text))
if avail:
    kept = [p for p in req if p in avail]
    print(",".join(kept))
else:
    print(sys.argv[1])
PY
)
            if [[ -n "$FILTERED_CSV" ]]; then
                PDG_ARGS+=(-p "$FILTERED_CSV")
                log UNPACK "Selective payload extraction (matched): $FILTERED_CSV"
            fi
        fi
        # payload-dumper-go v2+ can read payload.bin directly from ZIP (saves GBs of disk!)
        if ! payload-dumper-go "${PDG_ARGS[@]}" "$ARCHIVE"; then
            log WARN "Direct ZIP payload extraction failed; extracting payload.bin to disk first..."
            unzip -oj "$ARCHIVE" payload.bin -d "$OUT_DIR"
            payload-dumper-go "${PDG_ARGS[@]}" "$OUT_DIR/payload.bin"
            rm -f "$OUT_DIR/payload.bin"
        fi
    elif grep -qE '(^|/)super\.img$' <<< "$zip_list"; then
        log UNPACK "Detected ZIP containing super.img"
        unzip -oj "$ARCHIVE" '*.img' -d "$IMAGES_DIR"
        extract_super_img "$IMAGES_DIR/super.img"
    elif grep -qE '\.new\.dat(\.br)?$' <<< "$zip_list"; then
        log UNPACK "Detected legacy sdat/brotli ROM ZIP"
        mkdir -p "$OUT_DIR/sdat"
        unzip -qo "$ARCHIVE" -d "$OUT_DIR/sdat"
        for br in "$OUT_DIR/sdat"/*.new.dat.br; do
            [[ -f "$br" ]] || continue
            local part
            part=$(basename "$br" .new.dat.br)
            log UNPACK "Decompressing $part.new.dat.br..."
            brotli -d "$br" -o "$OUT_DIR/sdat/$part.new.dat"
            rm -f "$br"
        done
        for dat in "$OUT_DIR/sdat"/*.new.dat; do
            [[ -f "$dat" ]] || continue
            local part
            part=$(basename "$dat" .new.dat)
            local tl="$OUT_DIR/sdat/$part.transfer.list"
            if [[ -f "$tl" ]]; then
                log UNPACK "Converting $part.new.dat -> $part.img..."
                python3 "$BIN_DIR/sdat2img.py" "$tl" "$dat" "$IMAGES_DIR/$part.img"
            fi
        done
        find "$OUT_DIR/sdat" -maxdepth 2 -type f -name '*.img' -exec mv -f {} "$IMAGES_DIR/" \;
        rm -rf "$OUT_DIR/sdat"
    else
        die "Unrecognized ROM archive layout in $ARCHIVE (no payload.bin, super.img, or .new.dat.br found)"
    fi
fi

# Delete archive immediately if requested to conserve runner disk space
if bool_is_true "${DELETE_ARCHIVE_AFTER_UNPACK:-true}"; then
    log UNPACK "Removing source archive to reclaim disk space: $(basename "$ARCHIVE")"
    rm -f "$ARCHIVE"
fi

# Helper to extract a single partition .img into $IMAGES_DIR/<part> + config/*
extract_partition_image() {
    local img="$1"
    local part
    part=$(basename "$img" .img)
    local fs_type
    fs_type=$(detect_img_type "$img")

    if [[ "$fs_type" == "sparse" ]]; then
        log UNPACK "Unsparsing $part.img..."
        simg2img "$img" "$img.raw"
        mv -f "$img.raw" "$img"
        fs_type=$(detect_img_type "$img")
    fi

    log UNPACK "Extracting $part.img (fs=$fs_type, size=$(human_bytes "$(stat -c%s "$img")"))"
    case "$fs_type" in
        erofs)
            extract.erofs -x -i "$img" -o "$IMAGES_DIR" -f >/dev/null
            ;;
        ext4)
            if [[ -f "$TOOLS_DIR/imgextractor/imgextractor.py" ]]; then
                if ! python3 "$TOOLS_DIR/imgextractor/imgextractor.py" "$img" "$IMAGES_DIR" >/dev/null; then
                    log WARN "imgextractor.py failed for $part.img; falling back to loop-mount extraction..."
                    extract_ext4_loop "$img" "$part"
                fi
            else
                extract_ext4_loop "$img" "$part"
            fi
            ;;
        *)
            die "Unsupported filesystem '$fs_type' for logical partition $part.img"
            ;;
    esac

    [[ -d "$IMAGES_DIR/$part" ]] || die "Expected extracted directory $IMAGES_DIR/$part not found!"
    rm -f "$img"
}

extract_ext4_loop() {
    local img="$1"
    local part="$2"
    local mnt="$OUT_DIR/mnt_$part"
    mkdir -p "$mnt" "$IMAGES_DIR/$part"
    sudo mount -o ro,loop "$img" "$mnt"
    # Dump SELinux contexts & ownership while mounted
    python3 - "$mnt" "$part" "$CONFIG_DIR/${part}_fs_config" "$CONFIG_DIR/${part}_file_contexts" <<'PY'
import os, re, stat, subprocess, sys
mnt, part, fs_out, ctx_out = sys.argv[1:5]
fs_lines, ctx_lines = [], []
for root, dirs, files in os.walk(mnt):
    entries = [(d, True) for d in dirs] + [(f, False) for f in files]
    for name, _ in entries:
        full = os.path.join(root, name)
        rel = os.path.relpath(full, mnt).replace("\\", "/")
        st = os.lstat(full)
        mode = oct(stat.S_IMODE(st.st_mode))[2:].zfill(4)
        fs_path = f"{part}/{rel}"
        if stat.S_ISLNK(st.st_mode):
            target = os.readlink(full)
            fs_lines.append(f"{fs_path} {st.st_uid} {st.st_gid} {mode} {target}\n")
        else:
            fs_lines.append(f"{fs_path} {st.st_uid} {st.st_gid} {mode}\n")
        try:
            res = subprocess.run(
                ["getfattr", "--only-values", "-h", "-n", "security.selinux", full],
                capture_output=True, check=False
            )
            ctx = res.stdout.rstrip(b"\x00").decode("utf-8", errors="ignore").strip()
        except Exception:
            ctx = ""
        if ctx:
            esc = re.escape(f"/{part}/{rel}").replace("\\-", "-")
            ctx_lines.append(f"{esc} {ctx}\n")
with open(fs_out, "w", encoding="utf-8") as f:
    f.writelines(sorted(set(fs_lines)))
with open(ctx_out, "w", encoding="utf-8") as f:
    f.writelines(sorted(set(ctx_lines)))
PY
    sudo cp -a "$mnt/." "$IMAGES_DIR/$part/"
    sudo chown -R "$(id -u):$(id -g)" "$IMAGES_DIR/$part"
    sudo umount "$mnt"
    rmdir "$mnt"
}

if [[ "$ROLE" == "base" ]]; then
    # Sanity check: ensure user did not swap Base (Xiaomi) and Port (OPlus) URLs
    if compgen -G "$IMAGES_DIR/my_*.img" >/dev/null; then
        die "Base ROM contains OPlus my_*.img partitions! You swapped Base ROM (Redmi 10C) and Port ROM (OnePlus 8T)."
    fi
    # Unpack Redmi 10C hardware partitions we keep/patch; drop Xiaomi system/system_ext
    for part in vendor odm product mi_ext; do
        if [[ -f "$IMAGES_DIR/$part.img" ]]; then
            extract_partition_image "$IMAGES_DIR/$part.img"
        fi
    done
    # Record base first_api_level & metadata before dropping Xiaomi system/system_ext
    rm -f "$IMAGES_DIR/system.img" "$IMAGES_DIR/system_ext.img"
elif [[ "$ROLE" == "port" ]]; then
    # Verify required OPlus partitions exist
    for req in system product system_ext; do
        [[ -f "$IMAGES_DIR/$req.img" ]] || die "OnePlus 8T Port ROM is missing required partition: $req.img"
    done
    for part in system product system_ext vendor odm \
                my_product my_stock my_heytap my_bigball \
                my_carrier my_region my_engineering my_manifest \
                my_company my_preload; do
        if [[ -f "$IMAGES_DIR/$part.img" ]]; then
            extract_partition_image "$IMAGES_DIR/$part.img"
        fi
    done
else
    die "Unknown role '$ROLE' (expected 'base' or 'port')"
fi

log UNPACK "Finished unpacking ${ROLE^^} ROM into $IMAGES_DIR"
disk_report "$OUT_DIR"
