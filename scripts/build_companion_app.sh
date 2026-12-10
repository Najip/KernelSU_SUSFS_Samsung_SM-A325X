#!/usr/bin/env bash
# Builds the companion app (companion-app/) and checks the APK.
#
#   build_companion_app.sh <output folder>
# Prints the path of the APK: <output folder>/A325X-Companion-App-v<version>.apk
# and writes what it is (version, checksum, permissions, signing key) to
# <output folder>/app-info.txt.
#
# Needs a JDK (17 or newer), Gradle 8.9 or newer on the PATH (or GRADLE=<its
# path>; the repo has no Gradle wrapper, so no program file is checked in)
# and the Android SDK (ANDROID_HOME).
#
# Signing key (CI secrets). Without it the APK is signed with the debug key
# of the machine that builds it and is named ...-testkey.apk: good to try
# out, but Android will not install it over a build signed with another key.
#   APP_KEYSTORE_B64       the keystore file, base64
#   APP_KEYSTORE_PASSWORD  its password
#   APP_KEY_ALIAS          the key's name in it
#   APP_KEY_PASSWORD       the key's password (default: the keystore's)
#
# Checked after the build (the build fails otherwise):
#  - the unit tests and lint pass;
#  - the app's package name is the one the kernel accepts (CTL_APP_ID in
#    patches/kernel/0006-a325x-app-control.patch);
#  - the only permission is RECEIVE_BOOT_COMPLETED;
#  - the APK's signature is valid.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
out=${1:?give the output folder}
mkdir -p "$out"
out=$(cd -- "$out" && pwd)
: "${ANDROID_HOME:?ANDROID_HOME (the Android SDK folder) is not set}"
gradle=${GRADLE:-gradle}
command -v "$gradle" >/dev/null || { echo "Gradle not found (install Gradle 8.9+ or set GRADLE)" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
suffix=-testkey
if [[ -n "${APP_KEYSTORE_B64:-}" ]]; then
  : "${APP_KEYSTORE_PASSWORD:?APP_KEYSTORE_PASSWORD is not set}" "${APP_KEY_ALIAS:?APP_KEY_ALIAS is not set}"
  printf '%s' "$APP_KEYSTORE_B64" | base64 -d > "$work/release.jks"
  export APP_KEYSTORE="$work/release.jks"
  suffix=
else
  unset APP_KEYSTORE
fi

app=$ROOT/companion-app
(cd "$app" && "$gradle" --no-daemon -q :app:testDebugUnitTest :app:lintRelease :app:assembleRelease) >&2
apk=$app/app/build/outputs/apk/release/app-release.apk
[[ -s "$apk" ]] || { echo "No APK at $apk" >&2; exit 1; }

tools=$(ls -d "$ANDROID_HOME"/build-tools/*/ | sort -V | tail -n1)
badging=$("${tools}aapt2" dump badging "$apk")
package=$(sed -n "s/^package: name='\([^']*\)'.*/\1/p" <<<"$badging")
version=$(sed -n "s/^package: .* versionName='\([^']*\)'.*/\1/p" <<<"$badging")
[[ -n "$package" && -n "$version" ]] || { echo "Could not read the APK's package name and version" >&2; exit 1; }

# The kernel answers only the app with this package name.
want=$(sed -n 's/^+#define CTL_APP_ID[[:space:]]*"\(.*\)"$/\1/p' "$ROOT/patches/kernel/0006-a325x-app-control.patch")
[[ -n "$want" ]] || { echo "CTL_APP_ID not found in the kernel patch" >&2; exit 1; }
[[ "$package" == "$want" ]] || { echo "The app is $package, but the kernel accepts $want" >&2; exit 1; }

perms=$(sed -n "s/^uses-permission: name='\([^']*\)'.*/\1/p" <<<"$badging" | LC_ALL=C sort | tr '\n' ' ')
[[ "$perms" == "android.permission.RECEIVE_BOOT_COMPLETED " ]] || {
  echo "The APK's permissions changed: $perms(expected only RECEIVE_BOOT_COMPLETED)" >&2; exit 1; }

"${tools}apksigner" verify "$apk" >&2 || { echo "The APK's signature is not valid" >&2; exit 1; }
# What stands before "certificate SHA-256 digest: <hex>" differs between
# build tools ("Signer #1" up to 36, "V2 Signer:" from 37, and another form
# for a rotated key): take the first such line, whatever it starts with.
signer=$("${tools}apksigner" verify --print-certs "$apk" 2>/dev/null \
  | awk -F'certificate SHA-256 digest: ' 'NF>1&&!seen{print $2; seen=1}')
[[ "$signer" =~ ^[0-9a-f]{64}$ ]] || { echo "Could not read the APK's signing certificate (apksigner prints it another way?)" >&2; exit 1; }

name=A325X-Companion-App-v${version}${suffix}.apk
rm -f "$out"/A325X-Companion-App-*.apk
cp "$apk" "$out/$name"
{
  echo "Companion app $version ($package)"
  echo "File: $name ($(stat -c %s "$out/$name") bytes), sha256 $(sha256sum "$out/$name" | cut -d' ' -f1)"
  echo "Permissions: $perms"
  if [[ -n "$suffix" ]]; then
    echo "Signed with: this machine's debug key (a test build), certificate sha256 $signer"
  else
    echo "Signed with: the release key, certificate sha256 $signer"
  fi
} | tee "$out/app-info.txt" >&2
echo "$out/$name"
