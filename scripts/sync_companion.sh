#!/usr/bin/env bash
# Copies the companion module from a clone of its own repo
# (Najip/A325X-Aigis-Najip-Companion, folder module/) into anykernel/companion,
# the copy that the kernel ZIP carries. Run it after the module changed:
#
#   bash scripts/sync_companion.sh /path/to/A325X-Aigis-Najip-Companion
#
# anykernel/companion/SOURCE records which commit the copy is from.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
src=${1:?path to a clone of the companion repo}
[[ -f "$src/module/module.prop" ]] || { echo "$src has no module/module.prop" >&2; exit 1; }
grep -q '^id=a325x_aigis_najip_companion$' "$src/module/module.prop" || { echo "not the companion module" >&2; exit 1; }
dest=$ROOT/anykernel/companion
rm -rf "$dest"
mkdir -p "$dest"
cp -r "$src/module/." "$dest/"
# The scrubber binary is built by CI (scripts/build_companion_bin.sh), so it is
# never carried from the clone.
rm -rf "$dest/bin"
# The scrubber C source and the dl.jar downloader source travel separately (CI
# compiles them into bin/zhs and bin/dl.jar).
srcdest=$ROOT/anykernel/companion-src
rm -rf "$srcdest"
if [[ -f "$src/src/zhs/zygote_heap_scrub.c" ]]; then
  mkdir -p "$srcdest/zhs"
  cp "$src/src/zhs/zygote_heap_scrub.c" "$src/src/zhs/LICENSE" "$srcdest/zhs/"
fi
if [[ -f "$src/tools/dl/najip/dl/Main.java" ]]; then
  mkdir -p "$srcdest/dl/najip/dl"
  cp "$src/tools/dl/najip/dl/Main.java" "$srcdest/dl/najip/dl/"
fi
{
  echo "Copied from https://github.com/Najip/A325X-Aigis-Najip-Companion (folder module/)."
  echo "Commit: $(git -C "$src" rev-parse HEAD)"
  [[ -z "$(git -C "$src" status --porcelain -- module)" ]] || echo "With local changes that are not committed there."
  echo "Do not edit the files here: change the module in its own repo, then run scripts/sync_companion.sh."
} > "$dest/SOURCE"
echo "anykernel/companion is now $(sed -n 's/^version=//p' "$dest/module.prop") ($(sed -n 2p "$dest/SOURCE"))"
