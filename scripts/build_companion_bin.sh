#!/usr/bin/env bash
# Builds the companion's zygote-heap scrubber binary into
#   anykernel/companion/bin/zhs
# with Zig (static AArch64 musl), from the C source carried in
# anykernel/companion-src/zhs (synced from the companion repo by
# scripts/sync_companion.sh). Used by both the "Build Companion ZIP" and the
# kernel workflows, so both ZIPs get the same binary.
#
# Prefers a `zig` on PATH; otherwise uses the pip package `ziglang` (pinned to
# the version the companion repo builds with), installing it if needed.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
src=$ROOT/anykernel/companion-src/zhs/zygote_heap_scrub.c
out=$ROOT/anykernel/companion/bin/zhs
[[ -f "$src" ]] || { echo "missing $src (run scripts/sync_companion.sh first)" >&2; exit 1; }

mkdir -p "$(dirname "$out")"

if command -v zig >/dev/null 2>&1; then
  ZIG=(zig)
else
  python3 -m ziglang version >/dev/null 2>&1 \
    || python3 -m pip install --quiet ziglang==0.14.1 2>/dev/null \
    || python3 -m pip install --quiet --break-system-packages ziglang==0.14.1
  ZIG=(python3 -m ziglang)
fi

"${ZIG[@]}" cc -target aarch64-linux-musl -O2 -Wall -Wextra -static -s "$src" -o "$out"
chmod 0755 "$out"
file "$out" 2>/dev/null || true
echo "built $out"
