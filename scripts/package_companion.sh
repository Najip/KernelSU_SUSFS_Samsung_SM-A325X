#!/usr/bin/env bash
# Makes the companion module ZIP for the root manager from anykernel/companion.
# Used by the kernel build (scripts/package_zip.sh) and by the workflow
# "Build Companion ZIP", so both give the same file.
#
#   package_companion.sh <output folder>
# Prints the path of the ZIP (A325X-Aigis-Najip-Companion-<version>.zip);
# everything else goes to stderr.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
out=${1:?output folder}
src=$ROOT/anykernel/companion
ver=$(sed -n 's/^version=//p' "$src/module.prop")
[[ -n "$ver" ]] || { echo "anykernel/companion/module.prop has no version" >&2; exit 1; }
grep -q '^id=a325x_aigis_najip_companion$' "$src/module.prop" \
  || { echo "anykernel/companion is not the companion module" >&2; exit 1; }
# A typing mistake in a script would only show up on the phone otherwise.
for f in companion.sh heat_check.sh app_ctl.sh kernel_update.sh service.sh uninstall.sh customize.sh action.sh; do
  sh -n "$src/$f" >&2 || { echo "syntax error in anykernel/companion/$f" >&2; exit 1; }
done
for f in webroot/index.html META-INF/com/google/android/update-binary META-INF/com/google/android/updater-script; do
  [[ -s "$src/$f" ]] || { echo "anykernel/companion has no $f" >&2; exit 1; }
done
mkdir -p "$out"
zip=$out/A325X-Aigis-Najip-Companion-$ver.zip
rm -f "$zip"
# SOURCE only says where this copy came from; it is not part of the module.
(cd "$src" && zip -qr9X "$zip" . -x SOURCE '*~') >&2
unzip -tq "$zip" >&2
# Not "grep -q": see the note at the APK check in package_zip.sh.
unzip -l "$zip" | grep 'META-INF/com/google/android/update-binary' >/dev/null
echo "$zip"
