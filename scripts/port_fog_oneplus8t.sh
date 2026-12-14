#!/usr/bin/env bash
# ==============================================================================
# port_fog_oneplus8t.sh — Core ColorOS 13 / OxygenOS 13 Porting Script
# Donor : OnePlus 8T (KB2000/KB2001/KB2003/KB2005 — SM8250, 1080p 120Hz AMOLED, UDFPS)
# Target: Xiaomi Redmi 10C (fog/rain/wind — SM6225, 720x1650 60Hz IPS LCD, Rear FP)
# ==============================================================================

set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_ROOT/scripts/common.sh"
source "$REPO_ROOT/config/fog_device.env"

BASE_IMAGES="${1:-$REPO_ROOT/build/baserom/images}"
PORT_IMAGES="${2:-$REPO_ROOT/build/portrom/images}"
DEBLOAT_LEVEL="${DEBLOAT_LEVEL:-safe}"
ENABLE_EARLY_ADB="${ENABLE_EARLY_ADB:-true}"

[[ -d "$BASE_IMAGES/vendor" ]] || die "Base Xiaomi vendor directory not found: $BASE_IMAGES/vendor"
[[ -d "$PORT_IMAGES/system" ]] || die "Port OnePlus 8T system directory not found: $PORT_IMAGES/system"

mkdir -p "$BASE_IMAGES/config"

phase "DETECTING REDMI 10C BASE METADATA"
FIRST_API_LEVEL=""
for prop_cand in \
    "$BASE_IMAGES/vendor/build.prop" \
    "$BASE_IMAGES/odm/build.prop" \
    "$BASE_IMAGES/product/etc/build.prop" \
    "$BASE_IMAGES/vendor/odm/etc/build.prop"; do
    if [[ -f "$prop_cand" ]]; then
        FIRST_API_LEVEL=$(get_prop "$prop_cand" ro.product.first_api_level 2>/dev/null || true)
        [[ "$FIRST_API_LEVEL" =~ ^[0-9]+$ ]] && break
    fi
done
FIRST_API_LEVEL="${FIRST_API_LEVEL:-$DEFAULT_FIRST_API_LEVEL}"
log PORT "Target: $DEVICE_MARKET_NAME ($DEVICE_CODENAME / $SOC_MODEL), first_api_level=$FIRST_API_LEVEL"

# Preserve Redmi 10C stock audio_policy_configuration.xml before touching partitions
FOG_AUDIO_POLICY=""
if [[ -f "$BASE_IMAGES/vendor/etc/audio_policy_configuration.xml" ]]; then
    FOG_AUDIO_POLICY="$BASE_IMAGES/vendor/etc/audio_policy_configuration.xml"
    log PORT "Found Redmi 10C stock audio_policy_configuration.xml"
fi

# Capture Xiaomi product VNDK / overlay reference if needed, then replace system/product/system_ext
phase "REPLACING XIAOMI SYSTEM/PRODUCT/SYSTEM_EXT WITH ONEPLUS 8T"
for part in system product system_ext; do
    [[ -d "$PORT_IMAGES/$part" ]] || continue
    log PORT "Importing OnePlus 8T /$part -> $BASE_IMAGES/$part"
    rm -rf "${BASE_IMAGES:?}/$part"
    mv "$PORT_IMAGES/$part" "$BASE_IMAGES/$part"
    for suffix in fs_config file_contexts; do
        if [[ -f "$PORT_IMAGES/config/${part}_${suffix}" ]]; then
            cp -f "$PORT_IMAGES/config/${part}_${suffix}" "$BASE_IMAGES/config/${part}_${suffix}"
        fi
    done
done

phase "MERGING ONEPLUS 8T my_* PARTITIONS INTO SYSTEM-AS-ROOT"
merge_my_metadata() {
    local part="$1"
    local src_fs="$PORT_IMAGES/config/${part}_fs_config"
    local src_ctx="$PORT_IMAGES/config/${part}_file_contexts"
    local dst_fs="$BASE_IMAGES/config/system_fs_config"
    local dst_ctx="$BASE_IMAGES/config/system_file_contexts"

    touch "$dst_fs" "$dst_ctx"

    if [[ -f "$src_fs" ]]; then
        python3 - "$src_fs" "$dst_fs" "$part" <<'PY'
from pathlib import Path
import sys
src, dst, part = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
existing = set(dst.read_text(encoding="utf-8", errors="ignore").splitlines())
added = []
for raw in src.read_text(encoding="utf-8", errors="ignore").splitlines():
    line = raw.strip()
    if not line or line.startswith("/"):
        continue
    tokens = line.split()
    p = tokens[0].lstrip("/")
    if not p.startswith("system/"):
        tokens[0] = f"system/{p}"
    new_line = " ".join(tokens)
    if new_line not in existing:
        existing.add(new_line)
        added.append(new_line)
if added:
    with dst.open("a", encoding="utf-8") as f:
        for l in added:
            f.write(l + "\n")
PY
    fi

    if [[ -f "$src_ctx" ]]; then
        python3 - "$src_ctx" "$dst_ctx" "$part" <<'PY'
from pathlib import Path
import sys
src, dst, part = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
existing = set(dst.read_text(encoding="utf-8", errors="ignore").splitlines())
added = []
for raw in src.read_text(encoding="utf-8", errors="ignore").splitlines():
    line = raw.strip()
    if not line or line.startswith("#"):
        continue
    tokens = line.split()
    if len(tokens) < 2:
        continue
    pat = tokens[0]
    if pat in ("/", "/lost\\+found"):
        continue
    if not pat.startswith("/system/"):
        pat = "/system" + (pat if pat.startswith("/") else "/" + pat)
    new_line = f"{pat} {tokens[1]}"
    if new_line not in existing:
        existing.add(new_line)
        added.append(new_line)
if added:
    with dst.open("a", encoding="utf-8") as f:
        for l in added:
            f.write(l + "\n")
PY
    fi
}

MERGED_MY_PARTS=()
for part in my_product my_engineering my_stock my_carrier my_region my_bigball my_heytap my_manifest my_company my_preload; do
    [[ -d "$PORT_IMAGES/$part" ]] || continue
    log PORT "Merging /$part into $BASE_IMAGES/system/$part"
    rm -rf "$BASE_IMAGES/system/$part"
    mv "$PORT_IMAGES/$part" "$BASE_IMAGES/system/$part"
    # Ensure /system/my_<part> symlink points to /my_<part> (System-as-Root compatibility)
    if [[ -d "$BASE_IMAGES/system/system" ]]; then
        rm -rf "$BASE_IMAGES/system/system/$part"
        ln -s "/$part" "$BASE_IMAGES/system/system/$part"
    fi
    merge_my_metadata "$part"
    MERGED_MY_PARTS+=("$part")
done
log PORT "Merged OPlus partitions (${#MERGED_MY_PARTS[@]}): ${MERGED_MY_PARTS[*]:-none}"

# Install Redmi 10C ColorOS init rc (creates /mnt/vendor/my_* -> /my_* symlinks)
if [[ -d "$BASE_IMAGES/system/system/etc/init" ]]; then
    cp -f "$REPO_ROOT/patches/init/init.fog_coloros.rc" "$BASE_IMAGES/system/system/etc/init/init.fog_coloros.rc"
    chmod 0644 "$BASE_IMAGES/system/system/etc/init/init.fog_coloros.rc"
    log PORT "Installed /system/etc/init/init.fog_coloros.rc"
fi

phase "MERGING VENDOR PASSWD/GROUP & OPLUS ODM COMPATIBILITY LAYER"
merge_etc_accounts() {
    local src="$1"
    local dst="$2"
    [[ -f "$src" && -f "$dst" ]] || return 0
    python3 - "$src" "$dst" <<'PY'
from pathlib import Path
import sys
src, dst = Path(sys.argv[1]), Path(sys.argv[2])
dst_lines = dst.read_text(encoding="utf-8", errors="ignore").splitlines()
seen_names = {l.split(":")[0] for l in dst_lines if ":" in l}
seen_ids = {l.split(":")[2] for l in dst_lines if len(l.split(":")) >= 3}
added = 0
for line in src.read_text(encoding="utf-8", errors="ignore").splitlines():
    if ":" not in line:
        continue
    parts = line.split(":")
    name = parts[0]
    uid = parts[2] if len(parts) >= 3 else ""
    if name not in seen_names and (not uid or uid not in seen_ids):
        dst_lines.append(line)
        seen_names.add(name)
        if uid:
            seen_ids.add(uid)
        added += 1
dst.write_text("\n".join(dst_lines) + "\n", encoding="utf-8")
print(f"Merged {added} OPlus entries into {dst.name}")
PY
}

if [[ -f "$PORT_IMAGES/vendor/etc/passwd" ]]; then
    merge_etc_accounts "$PORT_IMAGES/vendor/etc/passwd" "$BASE_IMAGES/vendor/etc/passwd"
fi
if [[ -f "$PORT_IMAGES/vendor/etc/group" ]]; then
    merge_etc_accounts "$PORT_IMAGES/vendor/etc/group" "$BASE_IMAGES/vendor/etc/group"
fi
rm -rf "$PORT_IMAGES/vendor"

# Locate Xiaomi ODM root (standalone /odm if present in base, else /vendor/odm)
if [[ -d "$BASE_IMAGES/odm" ]]; then
    ODM_ROOT="$BASE_IMAGES/odm"
    ODM_PROP_PREFIX="/odm"
else
    mkdir -p "$BASE_IMAGES/vendor/odm"
    ODM_ROOT="$BASE_IMAGES/vendor/odm"
    ODM_PROP_PREFIX="/vendor/odm"
fi
log PORT "Xiaomi ODM root: $ODM_ROOT (runtime prefix: $ODM_PROP_PREFIX)"

copy_matching_from_port_odm() {
    local src="$PORT_IMAGES/odm"
    local dst="$ODM_ROOT"
    [[ -d "$src" ]] || return 0
    shift 0
    local patterns=(
        'etc/custom_power.cfg'
        'etc/default.cfg'
        'etc/Diag.cfg'
        'etc/devices_config/*'
        'etc/init/*oplus*'
        'etc/init/*orms*'
        'etc/normalize/*'
        'etc/orms/*'
        'etc/permissions/com.oplus.*'
        'etc/permissions/vendor-oplus-*'
        'etc/power_profile/power_monitor_config.xml'
        'etc/vintf/manifest/*oplus*'
        'etc/vintf/manifest/*performance*'
        'etc/vintf/manifest/*powermonitor*'
        'etc/vintf/manifest/*orms*'
        'etc/vintf/manifest/*urcc*'
        'bin/hw/vendor-oplus-*'
        'bin/hw/vendor.oplus.*'
        'lib*/liboplus-*'
        'lib*/liborms*'
        'lib*/libosense*'
        'lib*/libuah*'
        'lib64/liburcccore.so'
        'lib*/vendor.oplus.*'
    )
    local copied=0
    for pat in "${patterns[@]}"; do
        while IFS= read -r -d '' file; do
            local rel="${file#"$src/"}"
            # Never overwrite an existing Xiaomi hardware HAL/config in fog ODM
            if [[ ! -e "$dst/$rel" ]]; then
                mkdir -p "$dst/$(dirname "$rel")"
                cp -af "$file" "$dst/$rel"
                copied=$((copied + 1))
            fi
        done < <(find "$src" -type f -path "$src/$pat" -print0 2>/dev/null)
    done
    log PORT "Imported $copied OPlus ODM compatibility files into $ODM_ROOT"
}

copy_matching_from_port_odm

# Configure ODM property imports so Android init loads merged /my_*/build.prop
ODM_PROP="$ODM_ROOT/build.prop"
[[ -f "$ODM_PROP" ]] || touch "$ODM_PROP"
ODM_ETC_PROP="$ODM_ROOT/etc/build.prop"
mkdir -p "$(dirname "$ODM_ETC_PROP")"
{
    echo "# Auto-generated by Redmi 10C (fog) ColorOS 13 port pipeline"
    for part in "${MERGED_MY_PARTS[@]}"; do
        if [[ -f "$BASE_IMAGES/system/$part/build.prop" ]]; then
            printf 'import /%s/build.prop\n' "$part"
        fi
    done
    printf 'import %s/build.prop\n' "$ODM_PROP_PREFIX"
} > "$ODM_ETC_PROP"
rm -rf "$PORT_IMAGES/odm"

phase "ADAPTING ONEPLUS 8T (SM8250 AMOLED UDFPS) -> REDMI 10C (SM6225 LCD REAR-FP)"

# 1. Device identity, SoC, camera, and screen props in ODM
set_prop "$ODM_PROP" ro.build.device_family "OP${SOC_MODEL}"
set_prop "$ODM_PROP" ro.product.oplus.cpuinfo "$SOC_DISPLAY_NAME"
set_prop "$ODM_PROP" ro.vendor.oplus.market.name "$DEVICE_MARKET_NAME"
set_prop "$ODM_PROP" ro.vendor.oplus.camera.frontCamSize "$FRONT_CAMERA_MP"
set_prop "$ODM_PROP" ro.vendor.oplus.camera.backCamSize "$BACK_CAMERA_MP"
set_prop "$ODM_PROP" ro.oplus.display.screenSizeInches.primary "$SCREEN_SIZE_INCHES"
set_prop "$ODM_PROP" ro.sf.lcd_density "$DISPLAY_DENSITY"
set_prop "$ODM_PROP" ro.product.brand "OPPO"
set_prop "$ODM_PROP" ro.product.manufacturer "OPPO"
set_prop "$ODM_PROP" ro.product.odm.brand "OPPO"
set_prop "$ODM_PROP" ro.product.odm.manufacturer "OPPO"
set_prop "$ODM_PROP" ro.product.model "$DEVICE_MARKET_NAME"
set_prop "$ODM_PROP" ro.vendor.audio.policy.engine.odm "true"

# Keep ro.product.first_api_level aligned with Redmi 10C (API 30) across all build.prop
while IFS= read -r -d '' prop; do
    set_prop "$prop" ro.product.first_api_level "$FIRST_API_LEVEL"
done < <(find "$BASE_IMAGES" -type f -name 'build.prop' -print0)

# Update my_manifest market name
MANIFEST_PROP="$BASE_IMAGES/system/my_manifest/build.prop"
if [[ -f "$MANIFEST_PROP" ]]; then
    set_prop "$MANIFEST_PROP" ro.vendor.oplus.market.name "$DEVICE_MARKET_NAME"
    set_prop "$MANIFEST_PROP" ro.vendor.oplus.market.enname "$DEVICE_MARKET_NAME"
fi

# 2. Strip OnePlus 8T 1080p / 120Hz / punch-hole / UDFPS props from my_product/build.prop
MY_PRODUCT_PROP="$BASE_IMAGES/system/my_product/build.prop"
if [[ -f "$MY_PRODUCT_PROP" ]]; then
    for key in \
        ro.density.screenzoom.fdh ro.density.screenzoom.qdh \
        ro.oplus.density.fhd_default ro.oplus.density.qhd_default \
        ro.oplus.resolution.low ro.oplus.resolution.high \
        ro.oplus.display.rc.size ro.oplus.display.screenhole.positon \
        ro.oplus.display.screenhole.position ro.display.rc.size \
        persist.vendor.fingerprint.optical ro.vendor.fingerprint.optical \
        ro.oplus.display.vrr ro.oplus.display.vrr.adfr \
        ro.surface_flinger.set_idle_timer_ms ro.surface_flinger.set_touch_timer_ms; do
        del_prop "$MY_PRODUCT_PROP" "$key"
    done
    sed -i '/^[^#]*screenhole[^=]*=/Id' "$MY_PRODUCT_PROP"
    sed -i '/^[^#]*120hz[^=]*=/Id' "$MY_PRODUCT_PROP"
    set_prop "$MY_PRODUCT_PROP" ro.sf.lcd_density "$DISPLAY_DENSITY"
    set_prop "$MY_PRODUCT_PROP" ro.oplus.display.screenSizeInches.primary "$SCREEN_SIZE_INCHES"
    log PORT "Patched my_product/build.prop for Redmi 10C 720x1650 @ 320dpi 60Hz"
fi

# 3. Strip OnePlus 8T AMOLED / 120Hz / Optical UDFPS / Linear Vibrator / Alert Slider features
log PORT "Removing OnePlus 8T hardware-only feature XML entries (UDFPS, AMOLED AOD/HDR, 120Hz, Richtap, Alert Slider)..."
python3 - "$BASE_IMAGES/system" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
drop_keywords = (
    "fingerprint.optical",
    "fingerprint_optical",
    "fingeprint_optical",
    "udfps",
    "under_display",
    "screen_fingerprint",
    "oplus.software.display.aod",
    "aod_support",
    "display.dynamic_fps",
    "display.multi_device_decrease_refresh_rate",
    "display.screen_heteromorphism",
    "display.dcbacklight",
    "display.hdr",
    "osie",
    "iris",
    "lmvibrator",
    "richctap",
    "richtap",
    "vibrator.linear",
    "tri_state_key",
    "alert_slider",
    "alertslider",
    "oneplus.hardware.alert_slider",
)

xml_dirs = [
    root / "my_product/etc/permissions",
    root / "my_product/etc/extension",
    root / "my_stock/etc/permissions",
    root / "my_stock/etc/extension",
    root / "my_heytap/etc/permissions",
    root / "my_region/etc/permissions",
]

patched_files = 0
removed_lines = 0
for d in xml_dirs:
    if not d.is_dir():
        continue
    for xml in d.rglob("*.xml"):
        try:
            text = xml.read_text(encoding="utf-8", errors="ignore")
        except Exception:
            continue
        lines = text.splitlines()
        new_lines = []
        changed = False
        for line in lines:
            low = line.lower()
            if any(k in low for k in drop_keywords) and ("<feature" in low or "<app_feature" in low or "<available-feature" in low):
                changed = True
                removed_lines += 1
                continue
            new_lines.append(line)
        if changed:
            xml.write_text("\n".join(new_lines) + "\n", encoding="utf-8")
            patched_files += 1

print(f"Stripped {removed_lines} incompatible OnePlus 8T feature lines across {patched_files} XML files")
PY

# Remove OnePlus 8T HDR / color calibration / camera optimize configs that crash SM6225
find "$BASE_IMAGES/system/my_product/etc" -maxdepth 3 -iname "*hdr*" -type f -delete 2>/dev/null || true
rm -f "$BASE_IMAGES/system_ext/etc/sys_camera_optimize_config.xml" \
      "$BASE_IMAGES/system/my_product/etc/sys_camera_optimize_config.xml" 2>/dev/null || true

# 4. Keep Redmi 10C audio policy (remove conflicting OPlus SM8250 override)
if [[ -f "$BASE_IMAGES/system/my_product/etc/audio_policy_configuration.xml" ]]; then
    rm -f "$BASE_IMAGES/system/my_product/etc/audio_policy_configuration.xml"
    if [[ -n "$FOG_AUDIO_POLICY" ]]; then
        cp -f "$FOG_AUDIO_POLICY" "$BASE_IMAGES/system/my_product/etc/audio_policy_configuration.xml"
    fi
    log PORT "Aligned audio_policy_configuration.xml with Redmi 10C vendor"
fi

# 5. Update battery capacity in power_profile XMLs to 5000mAh
while IFS= read -r -d '' pp_xml; do
    python3 - "$pp_xml" "$BATTERY_CAPACITY_MAH" <<'PY'
from pathlib import Path
import re, sys
p, cap = Path(sys.argv[1]), sys.argv[2]
s = p.read_text(encoding="utf-8", errors="surrogateescape")
ns = re.sub(r'(<item\s+name="battery\.capacity"\s*>)[^<]*(</item>)', rf'\g<1>{cap}\g<2>', s)
if ns != s:
    p.write_text(ns, encoding="utf-8", errors="surrogateescape")
PY
done < <(find "$ODM_ROOT" "$BASE_IMAGES/system/my_product" -type f -name '*power_profile*.xml' -print0 2>/dev/null)

# 6. Patch SELinux property_contexts in system_ext
SYS_EXT_PROP_CTX=$(find "$BASE_IMAGES/system_ext/etc/selinux" -type f -name 'system_ext_property_contexts' -print -quit 2>/dev/null || true)
if [[ -n "$SYS_EXT_PROP_CTX" && -f "$REPO_ROOT/config/property_contexts_oplus.txt" ]]; then
    while read -r prop ctx; do
        [[ -z "$prop" || "$prop" == \#* ]] && continue
        grep -Fq "$prop " "$SYS_EXT_PROP_CTX" || printf '%s %s\n' "$prop" "$ctx" >> "$SYS_EXT_PROP_CTX"
    done < "$REPO_ROOT/config/property_contexts_oplus.txt"
    log PORT "Updated $SYS_EXT_PROP_CTX with OPlus property contexts"
fi

# 7. Early ADB debug bring-up toggle (crucial for capturing bootloop logcat on PC!)
if bool_is_true "$ENABLE_EARLY_ADB"; then
    log PORT "Enabling early insecure ADB debug properties for initial bring-up testing..."
    for target_prop in "$BASE_IMAGES/system/system/build.prop" "$BASE_IMAGES/vendor/build.prop"; do
        [[ -f "$target_prop" ]] || continue
        set_prop "$target_prop" ro.adb.secure "0"
        set_prop "$target_prop" ro.secure "0"
        set_prop "$target_prop" ro.debuggable "1"
        set_prop "$target_prop" persist.service.adb.enable "1"
        set_prop "$target_prop" persist.service.debuggable "1"
        set_prop "$target_prop" persist.sys.usb.config "mtp,adb"
    done
fi

# 8. Debloat (safe by default; auto-escalate to aggressive if total tree nears 8.5 GiB super limit)
apply_debloat() {
    local mode="$1"
    local list_file="$REPO_ROOT/config/debloat_oneplus8t.txt"
    [[ -f "$list_file" ]] || return 0
    local removed=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        local tag rel
        tag=$(awk '{print $1}' <<< "$line")
        rel=$(awk '{print $2}' <<< "$line")
        [[ -z "$rel" ]] && continue
        if [[ "$tag" == "[AGGRESSIVE]" && "$mode" != "aggressive" ]]; then
            continue
        fi
        if [[ -e "$BASE_IMAGES/$rel" ]]; then
            rm -rf -- "$BASE_IMAGES/$rel"
            removed=$((removed + 1))
        fi
    done < "$list_file"
    log PORT "Debloat ($mode): removed $removed bloat paths"
}

phase "DEBLOATING FOR REDMI 10C 8.5 GiB SUPER CAPACITY"
apply_debloat "$DEBLOAT_LEVEL"

# Estimate total unpacked bytes across all dynamic partitions we will pack
calc_unpacked_total() {
    local total=0
    for part in system system_ext product vendor odm mi_ext; do
        if [[ -d "$BASE_IMAGES/$part" ]]; then
            local b
            b=$(du -sb "$BASE_IMAGES/$part" | awk '{print $1}')
            total=$((total + b))
        fi
    done
    echo "$total"
}

TOTAL_BYTES=$(calc_unpacked_total)
# EXT4 metadata + headroom adds roughly 6-8% overhead; trigger auto-shrink above 8.0 GiB raw
AUTO_SHRINK_THRESHOLD=$((8350000000))
log PORT "Estimated unpacked dynamic payload: $(human_bytes "$TOTAL_BYTES") (super limit: $(human_bytes "$SUPER_GROUP_SIZE"))"

if (( TOTAL_BYTES > AUTO_SHRINK_THRESHOLD )) && [[ "$DEBLOAT_LEVEL" != "aggressive" ]]; then
    log WARN "Payload size ($(human_bytes "$TOTAL_BYTES")) is close to Redmi 10C 8.5 GiB super limit! Auto-applying aggressive debloat..."
    apply_debloat "aggressive"
    TOTAL_BYTES=$(calc_unpacked_total)
    log PORT "Payload size after auto-shrink: $(human_bytes "$TOTAL_BYTES")"
fi

# Clean stray desktop metadata
find "$BASE_IMAGES" -type f \( -name '.DS_Store' -o -name 'Thumbs.db' \) -delete 2>/dev/null || true

log PORT "Core OnePlus 8T -> Redmi 10C (fog) port composition completed!"
disk_report "$BASE_IMAGES"
