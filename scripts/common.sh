#!/usr/bin/env bash
# Shared logging, property editing, and image inspection utilities

set -Eeuo pipefail

log() {
    local level="${1:-INFO}"
    shift
    printf '[%s] [%s] %s\n' "$(date '+%H:%M:%S')" "$level" "$*"
}

phase() {
    printf '\n====================================================================\n'
    printf '>>> %s\n' "$*"
    printf '====================================================================\n'
}

die() {
    log ERROR "$*" >&2
    exit 1
}

bool_is_true() {
    case "${1:-false}" in
        1|true|TRUE|yes|YES|on|ON) return 0 ;;
        *) return 1 ;;
    esac
}

human_bytes() {
    python3 - "$1" <<'PY'
import sys
n = float(sys.argv[1])
for u in ("B", "KiB", "MiB", "GiB", "TiB"):
    if n < 1024.0 or u == "TiB":
        print(f"{n:.2f} {u}")
        break
    n /= 1024.0
PY
}

detect_img_type() {
    local img="$1"
    python3 - "$img" <<'PY'
import sys
p = sys.argv[1]
with open(p, "rb") as f:
    head = f.read(2048)
if len(head) >= 4 and head[0:4] == b"\x3a\xff\x26\xed":
    print("sparse")
elif len(head) >= 1028 and head[1024:1028] == b"\xe2\xe1\xf5\xe0":
    print("erofs")
elif len(head) >= 1082 and head[1080:1082] == b"\x53\xef":
    print("ext4")
elif len(head) >= 4 and head[0:4] == b"AVB0":
    print("avb")
elif len(head) >= 8 and head[0:8] == b"ANDROID!":
    print("boot")
elif len(head) >= 8 and head[0:8] == b"VNDRBOOT":
    print("vendor_boot")
else:
    print("unknown")
PY
}

set_prop() {
    local prop_file="$1"
    local key="$2"
    local value="$3"
    mkdir -p "$(dirname "$prop_file")"
    touch "$prop_file"
    python3 - "$prop_file" "$key" "$value" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
key = sys.argv[2]
val = sys.argv[3]
lines = path.read_text(encoding="utf-8", errors="surrogateescape").splitlines()
out = []
replaced = False
prefix = f"{key}="
for line in lines:
    if line.startswith(prefix):
        if not replaced:
            out.append(f"{key}={val}")
            replaced = True
    else:
        out.append(line)
if not replaced:
    out.append(f"{key}={val}")
path.write_text("\n".join(out) + "\n", encoding="utf-8", errors="surrogateescape")
PY
}

del_prop() {
    local prop_file="$1"
    local key="$2"
    [[ -f "$prop_file" ]] || return 0
    python3 - "$prop_file" "$key" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
key = sys.argv[2]
prefix = f"{key}="
lines = path.read_text(encoding="utf-8", errors="surrogateescape").splitlines()
out = [line for line in lines if not line.startswith(prefix)]
path.write_text("\n".join(out) + "\n", encoding="utf-8", errors="surrogateescape")
PY
}

get_prop() {
    local prop_file="$1"
    local key="$2"
    [[ -f "$prop_file" ]] || return 1
    python3 - "$prop_file" "$key" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
prefix = f"{sys.argv[2]}="
for line in path.read_text(encoding="utf-8", errors="surrogateescape").splitlines():
    if line.startswith(prefix):
        print(line[len(prefix):].strip())
        sys.exit(0)
sys.exit(1)
PY
}

disk_report() {
    log DISK "$(df -h "${1:-.}" | tail -n 1)"
}
