#!/usr/bin/env python3
"""Query official OnePlus/OPlus OTA servers for OnePlus 8T ColorOS 13 / OxygenOS 13 full OTA packages.

Uses the open-source `oplus-ota` protocol implementation (Apache-2.0) to query
CN (KB2000 -> ColorOS 13.1), GLO (KB2005 -> OxygenOS 13.1), EU (KB2003), or IN (KB2001).
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from oplus_ota.protocol import DOWNLOAD_HEADERS, OtaError, query


def resolve_oneplus8t_ota(config_path: Path, variant_key: str, allow_android14: bool = False) -> dict:
    data = json.loads(config_path.read_text(encoding="utf-8"))
    variants = data.get("variants", {})
    if variant_key not in variants:
        raise SystemExit(f"Unknown OnePlus 8T variant '{variant_key}'. Valid: {', '.join(variants)}")

    spec = variants[variant_key]
    model = spec["model"]
    server = spec["server"]
    android_target = int(spec.get("android", 13))
    nvs = spec.get("fallback_nvs") or [spec.get("nv", "")]
    candidates = spec.get("ota_candidates", [])

    errors: list[str] = []
    fallback_pkg = None

    for ota_ver in candidates:
        for nv in nvs:
            for req_mode in ("manual", "taste"):
                try:
                    pkg = query(
                        model=model,
                        ota_version=ota_ver,
                        server=server,
                        nv=nv,
                        android=android_target,
                        req_mode=req_mode,
                        beta=False,
                    )
                    url = pkg.url
                    # Prefer opexcostmanual CDN endpoint when available for reliable downloads
                    alt_url = url.replace("componentotacostmanual", "opexcostmanual")
                    result = {
                        "variant": variant_key,
                        "label": spec["label"],
                        "model": model,
                        "server": server,
                        "nv": nv,
                        "version": pkg.version,
                        "ota_version": pkg.ota_version,
                        "android": pkg.android,
                        "security_patch": pkg.security_patch,
                        "size": pkg.size,
                        "md5": pkg.md5,
                        "url": url,
                        "alt_url": alt_url,
                        "headers": DOWNLOAD_HEADERS,
                    }
                    # Prefer an exact Android 13 match
                    is_a13 = ("13" in str(pkg.android)) or ("_11.F." in str(pkg.ota_version))
                    if is_a13:
                        return result
                    if fallback_pkg is None:
                        fallback_pkg = result
                except Exception as exc:  # noqa: BLE001
                    errors.append(f"{ota_ver} [nv={nv or 'default'}, mode={req_mode}]: {exc}")

    if fallback_pkg is not None:
        if allow_android14:
            return fallback_pkg
        print(
            f"[WARN] OnePlus OTA server returned non-Android-13 build "
            f"({fallback_pkg['version']} / Android {fallback_pkg['android']}). "
            f"Returning it as fallback, or provide a direct ColorOS/OxygenOS 13.1 OTA URL in `port_rom_url`.",
            file=sys.stderr,
        )
        return fallback_pkg

    summary = "\n  - ".join(errors[:12])
    raise OtaError(
        f"Could not fetch live OnePlus 8T OTA for {variant_key} from server {server}.\n"
        f"Recent attempts:\n  - {summary}\n"
        f"Tip: Supply a direct OnePlus 8T full OTA ZIP URL via `port_rom_url` (e.g. from Oxygen Updater or XDA)."
    )


def main() -> None:
    parser = argparse.ArgumentParser(description="Fetch live OnePlus 8T ColorOS 13 / OxygenOS 13 OTA URL")
    parser.add_argument("--config", type=Path, default=Path("config/oneplus8t_donors.json"))
    parser.add_argument("--variant", required=True, help="Key in oneplus8t_donors.json (e.g. KB2000_CN_ColorOS13)")
    parser.add_argument("--output-json", type=Path, required=True)
    parser.add_argument("--allow-android14", action="store_true")
    args = parser.parse_args()

    try:
        res = resolve_oneplus8t_ota(args.config, args.variant, allow_android14=args.allow_android14)
    except OtaError as err:
        print(f"[ERROR] {err}", file=sys.stderr)
        sys.exit(2)

    args.output_json.parent.mkdir(parents=True, exist_ok=True)
    args.output_json.write_text(json.dumps(res, indent=2) + "\n", encoding="utf-8")
    print(f"[OK] Found OnePlus 8T OTA: {res['version']} ({res['ota_version']}) | Android: {res['android']} | Size: {res['size']} bytes")
    print(f"[OK] URL: {res['url']}")


if __name__ == "__main__":
    main()
