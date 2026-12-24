#!/usr/bin/env bash
# build.sh: build the example app for docs/advanced-walkthrough.md.
#
#   ANDROID_HOME=<sdk> ANDROID_NDK=<ndk> examples/walkthrough/build.sh
#
# Needs an Android SDK with build-tools 35 or newer and one platform, an NDK, a JDK
# (for keytool and apksigner) and zip. Writes build/walkthrough.apk and
# build/lib/arm64-v8a/libnotes.so next to this script.
set -euo pipefail

: "${ANDROID_HOME:?set ANDROID_HOME to the Android SDK directory}"
: "${ANDROID_NDK:?set ANDROID_NDK to an NDK directory}"
newest() { printf '%s\n' "$@" | sort -V | tail -n 1; }
TOOLS="$(newest "${ANDROID_HOME}"/build-tools/*)"
PLATFORM="$(newest "${ANDROID_HOME}"/platforms/android-*)/android.jar"
CC="$(echo "${ANDROID_NDK}"/toolchains/llvm/prebuilt/*/bin/aarch64-linux-android29-clang)"
for f in "${TOOLS}/aapt2" "${PLATFORM}" "${CC}"; do
  [ -e "${f}" ] || { echo "[FAIL] ${f} not found" >&2; exit 1; }
done
for c in keytool zip; do
  command -v "${c}" >/dev/null || { echo "[FAIL] ${c} not found" >&2; exit 1; }
done

cd "$(dirname "${BASH_SOURCE[0]}")"
mkdir -p build/lib/arm64-v8a
# -s removes the names of internal functions, as release builds do.
"${CC}" -shared -fPIC -O2 -s -fvisibility=hidden -Wall -Wextra -Wl,-z,max-page-size=16384 \
  -Wl,--build-id=sha1 -o build/lib/arm64-v8a/libnotes.so notes.c -llog -landroid
"${TOOLS}/aapt2" link -o build/unsigned.apk -I "${PLATFORM}" --manifest AndroidManifest.xml
(cd build && zip -q -0 unsigned.apk lib/arm64-v8a/libnotes.so)
"${TOOLS}/zipalign" -f -P 16 4 build/unsigned.apk build/walkthrough.apk
# A throwaway key, kept so that a rebuilt app installs over the old one.
[ -f build/test.jks ] || keytool -genkeypair -keystore build/test.jks -storepass android \
  -alias test -dname CN=walkthrough -keyalg RSA -validity 10000 2>/dev/null
"${TOOLS}/apksigner" sign --ks build/test.jks --ks-pass pass:android build/walkthrough.apk
rm -f build/unsigned.apk build/walkthrough.apk.idsig
echo "[ok] ${PWD}/build/walkthrough.apk"
