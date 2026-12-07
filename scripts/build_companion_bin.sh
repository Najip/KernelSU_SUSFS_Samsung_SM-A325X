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

# dl.jar HTTPS downloader (best-effort: needs a JDK + Android d8). Without it the
# phone falls back to curl / the root manager's busybox wget; only the CI update
# channel, which needs an auth header, truly depends on dl.jar.
dlsrc=$ROOT/anykernel/companion-src/dl/najip/dl/Main.java
dlout=$ROOT/anykernel/companion/bin/dl.jar
if [[ -f "$dlsrc" ]] && command -v javac >/dev/null 2>&1; then
  D8=""
  for d in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" /usr/local/lib/android/sdk; do
    [[ -n "$d" && -d "$d/build-tools" ]] || continue
    D8=$(ls "$d"/build-tools/*/d8 2>/dev/null | sort -V | tail -n1); [[ -n "$D8" ]] && break
  done
  if [[ -n "$D8" && -x "$D8" ]]; then
    tmp=$(mktemp -d)
    javac --release 8 -nowarn -d "$tmp/classes" "$dlsrc"
    "$D8" --release --min-api 21 --output "$tmp/dl.jar" "$tmp/classes/najip/dl/Main.class"
    cp "$tmp/dl.jar" "$dlout"; rm -rf "$tmp"
    echo "built $dlout"
  else
    echo "note: d8 (Android build-tools) not found; dl.jar not built" >&2
  fi
else
  echo "note: javac or dl source not found; dl.jar not built" >&2
fi
