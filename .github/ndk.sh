#!/usr/bin/env bash
# Installs the Android NDK that our Flutter asks for, before anything is built. Gradle would fetch it in the middle of a build, and
# a download that arrives broken would end that build. Here a broken one is thrown away and fetched again.
set -uo pipefail
version=$(sed -n 's/.*ndkVersion.*"\([0-9.]*\)".*/\1/p' "$(dirname "$(readlink -f "$(command -v flutter)")")/../packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "::error::Flutter doesn't say which NDK it wants"; exit 1; }
sdk=${ANDROID_HOME:?}
ndk=$sdk/ndk/$version
whole() { grep -qsx "Pkg.Revision = $version" "$ndk/source.properties" && "$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/clang" --version >/dev/null 2>&1; }
for wait in ${WAITS:-10 30 90 180 0}; do
  whole && { echo "NDK $version is ready"; exit 0; }
  rm -rf "$ndk" "${sdk:?}/.temp"
  "${SDKMANAGER:-$sdk/cmdline-tools/latest/bin/sdkmanager}" --install "ndk;$version" </dev/null 2>&1 | tr '\r' '\n' | grep -v '^\[.*%\|^$'
  whole && continue
  [ "$wait" = 0 ] && break
  echo "::warning::The NDK did not arrive whole. Fetching it again in $wait seconds."
  sleep "$wait"
done
whole && { echo "NDK $version is ready"; exit 0; }
rm -rf "$ndk"
echo "::error::The NDK $version could not be installed"
exit 1
