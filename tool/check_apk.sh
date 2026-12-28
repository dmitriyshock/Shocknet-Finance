#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
apk=${1:?Provide the APK file}
build=${ANDROID_HOME:?}/build-tools/35.0.0
version=$(awk '/^version: /{print $2;exit}' pubspec.yaml)
version=${2:-$version}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]]
expected=1cfb98f45161e9753c67c719b01c50c38ed2ee5763363ac5f6869dd0fee89567
info=$("$build/aapt" dump badging "$apk")
manifest="${info%%$'\n'*}"
echo "$manifest"
grep -Fq "name='com.shocknight.finance' versionCode='${version#*+}' versionName='${version%+*}'" <<< "$manifest"
grep -Fxq "application-label:'Shocknet Finance'" <<< "$info"
if grep -Fq 'application-debuggable' <<< "$info"; then
  echo 'Release APK is debuggable.' >&2
  exit 1
fi
"$build/zipalign" -P 16 -c 4 "$apk"
unzip -tq "$apk"
cert=$("$build/apksigner" verify --verbose --print-certs "$apk")
echo "$cert"
grep -Fxq "Signer #1 certificate SHA-256 digest: $expected" <<< "$cert"
grep -Fxq 'Number of signers: 1' <<< "$cert"
python3 tool/check_android_libs.py "$apk"
sha256sum "$apk"
