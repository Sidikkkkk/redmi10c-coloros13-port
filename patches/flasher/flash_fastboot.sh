#!/usr/bin/env bash
# ==============================================================================
# Fastboot Flasher for Redmi 10C (fog) — OnePlus 8T ColorOS 13 / OxygenOS 13 Port
# Usage: bash flash_fastboot.sh [--wipe]
# ==============================================================================
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMG_DIR="$SCRIPT_DIR/images"
WIPE=false
[[ "${1:-}" == "--wipe" ]] && WIPE=true

command -v fastboot >/dev/null 2>&1 || { echo "[ERROR] fastboot not found in PATH!"; exit 1; }
[[ -f "$IMG_DIR/super.img" ]] || { echo "[ERROR] Missing $IMG_DIR/super.img"; exit 1; }

echo "================================================================"
echo "  Redmi 10C (fog) — OnePlus 8T ColorOS/OxygenOS 13 Fastboot"
echo "================================================================"
echo "Waiting for Redmi 10C in Fastboot mode..."
fastboot getvar product 2>&1 | head -n 5

echo ">>> Setting active slot to A..."
fastboot set_active a

for vb in vbmeta vbmeta_system vbmeta_vendor; do
    if [[ -f "$IMG_DIR/${vb}.img" ]]; then
        echo ">>> Flashing ${vb} (disable-verity & disable-verification)..."
        fastboot --disable-verity --disable-verification flash "${vb}_a" "$IMG_DIR/${vb}.img"
        fastboot --disable-verity --disable-verification flash "${vb}_b" "$IMG_DIR/${vb}.img"
    fi
done

for part in dtbo vendor_boot boot; do
    if [[ -f "$IMG_DIR/${part}.img" ]]; then
        echo ">>> Flashing ${part}_a and ${part}_b..."
        fastboot flash "${part}_a" "$IMG_DIR/${part}.img"
        fastboot flash "${part}_b" "$IMG_DIR/${part}.img"
    fi
done

echo ">>> Flashing super.img (this takes 1-3 minutes)..."
fastboot flash super "$IMG_DIR/super.img"

if [[ "$WIPE" == "true" ]]; then
    echo ">>> Wiping userdata & metadata (--wipe)..."
    fastboot -w
else
    echo "[NOTE] Data was NOT wiped. For first-time install, run: fastboot -w"
fi

echo ">>> Rebooting to system..."
fastboot reboot
echo "Done! First boot takes 3-6 minutes. Keep USB connected to capture adb logcat if needed."
