#!/usr/bin/env python3
"""Repair and normalize Android fs_config and file_contexts before EXT4/EROFS repacking.

Key fixes over legacy scripts:
1. Checks os.path.islink() BEFORE os.path.isdir() so symlinks pointing to directories
   (such as /system/my_product -> /my_product) are preserved as symlinks, never
   corrupted into directories!
2. Assigns accurate fallback SELinux labels for HAL services, init RC scripts,
   OPlus my_* partitions merged into System-as-Root, and binaries.
3. Escapes all non-ASCII UTF-8 bytes as \\xNN so make_ext4fs / e2fsdroid / mkfs.erofs
   accept OPlus filenames cleanly.
"""

from __future__ import annotations

import os
import re
import sys
from pathlib import Path

PARTITION_FALLBACK_CTX = {
    "system": "u:object_r:system_file:s0",
    "system_ext": "u:object_r:system_file:s0",
    "product": "u:object_r:system_file:s0",
    "mi_ext": "u:object_r:system_file:s0",
    "vendor": "u:object_r:vendor_file:s0",
    "odm": "u:object_r:vendor_file:s0",
    "system_dlkm": "u:object_r:system_dlkm_file:s0",
    "vendor_dlkm": "u:object_r:vendor_dlkm_file:s0",
    "odm_dlkm": "u:object_r:odm_dlkm_file:s0",
}

EXACT_PREFIX_RULES = [
    (re.compile(r"^(/.*)?/lost\+found$"), "u:object_r:rootfs:s0"),
    (re.compile(r"^/system/system/etc/init/"), "u:object_r:system_file:s0"),
    (re.compile(r"^/vendor/etc/init/"), "u:object_r:vendor_configs_file:s0"),
    (re.compile(r"^/odm/etc/init/"), "u:object_r:vendor_configs_file:s0"),
    (re.compile(r"^/vendor/bin/"), "u:object_r:vendor_file:s0"),
    (re.compile(r"^/odm/bin/"), "u:object_r:vendor_file:s0"),
]


def match_hal_exec(android_path: str) -> str:
    if "/bin/hw/" in android_path:
        m_hidl = re.search(r"\.hardware\.([^@]+)@", android_path)
        if m_hidl:
            name = m_hidl.group(1).replace(".", "_")
            return f"u:object_r:hal_{name}_default_exec:s0"
        m_aidl = re.search(r"\.hardware\.([^-]+)-service", android_path)
        if m_aidl:
            name = m_aidl.group(1).replace(".", "_")
            return f"u:object_r:hal_{name}_default_exec:s0"
        if "vendor-oplus-" in android_path or "vendor.oplus." in android_path:
            return "u:object_r:hal_allocator_default_exec:s0"
    return ""


def escape_non_ascii_bytes(data: bytes) -> tuple[bytes, int]:
    out = bytearray()
    count = 0
    for b in data:
        if b < 0x80:
            out.append(b)
        else:
            out.extend(f"\\x{b:02x}".encode("ascii"))
            count += 1
    return bytes(out), count


def load_existing(fs_file: Path, ctx_file: Path) -> tuple[dict[str, list[str]], dict[str, str]]:
    db_fs: dict[str, list[str]] = {}
    db_ctx: dict[str, str] = {}
    if fs_file.is_file():
        for line in fs_file.read_text(encoding="utf-8", errors="ignore").splitlines():
            parts = line.strip().split()
            if len(parts) >= 4:
                db_fs[parts[0]] = parts[1:]
    if ctx_file.is_file():
        for line in ctx_file.read_text(encoding="utf-8", errors="ignore").splitlines():
            s = line.strip()
            if not s or s.startswith("#"):
                continue
            parts = s.split()
            if len(parts) >= 2:
                db_ctx[parts[0].replace(r"\@", "@")] = parts[1]
    return db_fs, db_ctx


def escape_regex_path(path_str: str) -> str:
    return re.escape(path_str).replace("\\-", "-")


def repair_partition(part_dir: Path, fs_file: Path, ctx_file: Path) -> None:
    part = part_dir.name
    fallback = PARTITION_FALLBACK_CTX.get(part, "u:object_r:system_file:s0")
    db_fs, db_ctx = load_existing(fs_file, ctx_file)

    out_fs: dict[str, list[str]] = {}
    out_ctx: dict[str, str] = {}
    added_fs = 0
    added_ctx = 0

    # Essential root entries expected by make_ext4fs / e2fsdroid
    essentials = [
        ("/", True),
        ("/lost+found", True),
        (f"/{part}", True),
        (f"/{part}/", True),
        (f"/{part}/lost+found", True),
    ]

    for virt_path, _ in essentials:
        fs_key = "/" if virt_path == "/" else virt_path.lstrip("/")
        if fs_key in db_fs:
            out_fs[fs_key] = db_fs[fs_key]
        else:
            mode = "0700" if "lost+found" in fs_key else "0755"
            out_fs[fs_key] = ["0", "0", mode]
            added_fs += 1

        ctx_key = escape_regex_path(virt_path)
        if ctx_key in db_ctx:
            out_ctx[ctx_key] = db_ctx[ctx_key]
        else:
            out_ctx[ctx_key] = "u:object_r:rootfs:s0" if "lost+found" in virt_path or virt_path == "/" else fallback
            added_ctx += 1

    for root, dirs, files in os.walk(part_dir, topdown=True, followlinks=False):
        # Also detect symlinks that os.walk classified under `dirs`
        for name in dirs + files:
            full = os.path.join(root, name)
            rel = os.path.relpath(full, part_dir).replace("\\", "/")
            a_path = f"/{part}/{rel}"
            fs_key = a_path.lstrip("/")

            is_link = os.path.islink(full)
            is_dir = (not is_link) and os.path.isdir(full)

            if fs_key in db_fs and not is_link:
                out_fs[fs_key] = db_fs[fs_key]
            elif is_link:
                link_target = os.readlink(full)
                # Preserve UID/GID if known, always keep exact symlink target
                if fs_key in db_fs and len(db_fs[fs_key]) >= 3:
                    out_fs[fs_key] = [db_fs[fs_key][0], db_fs[fs_key][1], "0644", link_target]
                else:
                    out_fs[fs_key] = ["0", "0", "0644", link_target]
                    added_fs += 1
            else:
                segs = fs_key.split("/")
                is_bin = ("bin" in segs) or ("xbin" in segs)
                gid = "2000" if is_bin else "0"
                if is_dir:
                    mode = "0755"
                elif is_bin:
                    mode = "0755"
                elif fs_key.endswith(".sh"):
                    mode = "0750"
                else:
                    mode = "0644"
                out_fs[fs_key] = ["0", gid, mode]
                added_fs += 1

            ctx_key = escape_regex_path(a_path)
            if ctx_key in db_ctx:
                out_ctx[ctx_key] = db_ctx[ctx_key]
            else:
                ctx = match_hal_exec(a_path)
                if not ctx:
                    for rx, label in EXACT_PREFIX_RULES:
                        if rx.search(a_path):
                            ctx = label
                            break
                out_ctx[ctx_key] = ctx or fallback
                added_ctx += 1

    catch_all = f"/{part}(/.*)?"
    if catch_all not in out_ctx:
        out_ctx[catch_all] = fallback
        added_ctx += 1

    fs_file.parent.mkdir(parents=True, exist_ok=True)
    ctx_file.parent.mkdir(parents=True, exist_ok=True)

    with fs_file.open("w", encoding="utf-8", newline="\n") as f:
        for k, v in sorted(out_fs.items()):
            f.write(f"{k} {' '.join(v)}\n")

    ctx_text = "".join(f"{k} {v}\n" for k, v in sorted(out_ctx.items()))
    norm_bytes, escaped = escape_non_ascii_bytes(ctx_text.encode("utf-8"))
    ctx_file.write_bytes(norm_bytes)

    print(f"[SELINUX] {part}: +{added_fs} fs_config, +{added_ctx} file_contexts, {escaped} escaped UTF-8 bytes")


def main() -> None:
    if len(sys.argv) != 4:
        sys.exit(f"Usage: {sys.argv[0]} <partition_dir> <fs_config> <file_contexts>")
    repair_partition(Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]))


if __name__ == "__main__":
    main()
