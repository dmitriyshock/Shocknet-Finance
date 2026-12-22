#!/usr/bin/env bash
# Offline alternative when GitHub Actions has no access to the release key.
# Only sign the unsigned.zip artifact of the trusted matching release-tag job.
set -euo pipefail
umask 077
export LC_ALL=C
bundle=${1:?Provide the unsigned artifact ZIP}
digest=${2:?Provide the SHA-256 digest recorded by GitHub for that ZIP}
keystore=${3:?Provide the path to the release JKS}
password_file=${4:?Provide the path to the password file}
out=${5:?Provide an output directory}
sdk=${ANDROID_HOME:?}/build-tools/35.0.0
version=$(awk '/^version: /{print $2;exit}' pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]]
v=${version%+*}
tag="v$v"
apk="Shocknet-Finance-$v.apk"
src=Shocknet-Finance-source.zip
[[ $(git rev-parse HEAD) = "$(git rev-parse "refs/tags/$tag^{commit}")" ]]
git diff --exit-code --quiet HEAD -- .
[[ $digest =~ ^[0-9a-f]{64}$ && $(sha256sum <"$bundle" | cut -d' ' -f1) = "$digest" ]]
[[ $(unzip -Z -1 "$bundle") = app-release.apk ]]
test -r "$password_file"
test -r "$keystore"
mkdir -p "$out"
for name in "$apk" "$src" SHA256SUMS.txt; do
  if [[ -e "$out/$name" || -L "$out/$name" ]]; then
    echo "Output already exists: $name" >&2
    exit 1
  fi
done
work=$(mktemp -d "$out/.release.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
unzip -p "$bundle" app-release.apk > "$work/base.apk"
"$sdk/zipalign" -P 16 -c 4 "$work/base.apk"
unzip -tq "$work/base.apk"
if "$sdk/apksigner" verify "$work/base.apk" >/dev/null 2>&1; then
  echo 'Refusing to sign an already signed APK.' >&2
  exit 1
fi
# apksigner tries the keystore password for the key automatically. Reusing
# file: for --key-pass would consume a second line from the same file.
"$sdk/apksigner" sign --ks "$keystore" --ks-key-alias shocknight \
  --ks-pass "file:$password_file" \
  --out "$work/$apk" "$work/base.apk"
tool/check_apk.sh "$work/$apk"
git archive --prefix="Shocknet-Finance-$v/" --format=zip -o "$work/$src" "$tag"
unzip -tq "$work/$src"
(cd "$work"; sha256sum "$apk" "$src" > SHA256SUMS.txt)
mv -- "$work/$apk" "$work/$src" "$work/SHA256SUMS.txt" "$out/"
(cd "$out"; sha256sum --check SHA256SUMS.txt)
