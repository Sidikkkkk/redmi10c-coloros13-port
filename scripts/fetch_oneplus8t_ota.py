#!/usr/bin/env python3
"""Resolve verified official OnePlus 8T ColorOS 13.1 / OxygenOS 13.1 full OTA packages.

Strategy:
1. Check verified official direct CDN URLs in config/oneplus8t_donors.json via HTTP HEAD
   (ensuring HTTP 200 and Content-Length > 1 GB).
2. Fall back to live `oplus-ota` protocol queries if no direct mirror responds.
"""

from __future__ import annotations

import argparse
import json
import sys
import urllib.request
from pathlib import Path

OPLUS_HEADERS = {"userId": "oplus-ota|16002018", "User-Agent": "okhttp/3.12.12"}


def probe_direct_url(url: str) -> int:
    req = urllib.request.Request(url, method="HEAD", headers=OPLUS_HEADERS)
    try:
        with urllib.request.urlopen(req, timeout=12) as resp:
            if resp.status == 200:
                cl = int(resp.headers.get("Content-Length", "0") or 0)
                if cl > 1_000_000_000:
                    return cl
    except Exception:
        pass
    return 0


def resolve_oneplus8t_ota(config_path: Path, variant_key: str, allow_android14: bool = False) -> dict:
    data = json.loads(config_path.read_text(encoding="utf-8"))
    variants = data.get("variants", {})
    if variant_key not in variants:
        raise SystemExit(f"Unknown OnePlus 8T variant '{variant_key}'. Valid: {', '.join(variants)}")

    spec = variants[variant_key]
    direct_urls = spec.get("direct_urls") or []

    # Step 1: Verify live official direct CDN URLs first
    live_urls: list[tuple[str, int]] = []
    for u in direct_urls:
        size = probe_direct_url(u)
        if size > 0:
            live_urls.append((u, size))
            print(f"[OK] Verified live direct CDN mirror ({size / 1e9:.2f} GB): {u}")
            if len(live_urls) >= 2:
                break

    if live_urls:
        primary_url, size = live_urls[0]
        alt_url = live_urls[1][0] if len(live_urls) > 1 else primary_url.replace("componentotacostmanual", "opexcostmanual")
        return {
            "variant": variant_key,
            "label": spec["label"],
            "model": spec["model"],
            "server": spec["server"],
            "nv": spec.get("nv", ""),
            "version": spec.get("version", variant_key),
            "ota_version": spec.get("version", variant_key),
            "android": "13",
            "security_patch": "",
            "size": size,
            "md5": "",
            "url": primary_url,
            "alt_url": alt_url,
            "headers": OPLUS_HEADERS,
            "source": "verified_direct_cdn",
        }

    # Step 2: Dynamic oplus-ota query fallback
    from oplus_ota.protocol import OtaError, query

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
                        "headers": OPLUS_HEADERS,
                        "source": "oplus_ota_api",
                    }
                    is_a13 = ("13" in str(pkg.android)) or ("_11.F." in str(pkg.ota_version))
                    if is_a13:
                        return result
                    if fallback_pkg is None:
                        fallback_pkg = result
                except Exception as exc:  # noqa: BLE001
                    errors.append(f"{ota_ver} [nv={nv or 'default'}, mode={req_mode}]: {exc}")

    if fallback_pkg is not None:
        if not allow_android14:
            print(
                f"[WARN] Server returned non-Android-13 build ({fallback_pkg['version']}).",
                file=sys.stderr,
            )
        return fallback_pkg

    summary = "\n  - ".join(errors[:10])
    raise RuntimeError(
        f"No live direct mirror or OTA API response found for {variant_key}.\n"
        f"Recent API errors:\n  - {summary}\n"
        f"Tip: Supply a direct OnePlus 8T full OTA ZIP URL via `port_rom_custom_url`."
    )


def main() -> None:
    parser = argparse.ArgumentParser(description="Resolve OnePlus 8T ColorOS 13 / OxygenOS 13 full OTA URL")
    parser.add_argument("--config", type=Path, default=Path("config/oneplus8t_donors.json"))
    parser.add_argument("--variant", required=True)
    parser.add_argument("--output-json", type=Path, required=True)
    parser.add_argument("--allow-android14", action="store_true")
    args = parser.parse_args()

    try:
        res = resolve_oneplus8t_ota(args.config, args.variant, allow_android14=args.allow_android14)
    except Exception as err:  # noqa: BLE001
        print(f"[ERROR] {err}", file=sys.stderr)
        sys.exit(2)

    args.output_json.parent.mkdir(parents=True, exist_ok=True)
    args.output_json.write_text(json.dumps(res, indent=2) + "\n", encoding="utf-8")
    print(f"[OK] Selected OnePlus 8T OTA: {res['version']} | Android: {res['android']} | Size: {res['size']/1e9:.2f} GB")
    print(f"[OK] URL: {res['url']}")


if __name__ == "__main__":
    main()
