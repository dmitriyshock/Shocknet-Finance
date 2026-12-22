#!/usr/bin/env bash
# Verify binary assets delivered to users. No signing key is needed.
set -euo pipefail
version=$(awk '/^version: /{print $2;exit}' pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]]
repo=${GITHUB_REPOSITORY:?}
verify_download() {
  local tag=$1 destination=$2
  [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
  local v=${tag#v} source=Shocknet-Finance-source.zip
  local apk="Shocknet-Finance-$v.apk"
  mkdir "$destination"
  gh release download "$tag" --repo "$repo" --dir "$destination" \
    --pattern "$apk" --pattern "$source" --pattern SHA256SUMS.txt
  (cd "$destination"; sha256sum "$apk" "$source" | cmp - SHA256SUMS.txt)
  unzip -tq "$destination/$source"
  local archived
  archived=$(unzip -p "$destination/$source" "Shocknet-Finance-$v/pubspec.yaml" | awk '/^version: /{print $2}')
  [[ $archived =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ && ${archived%+*} = "$v" ]]
  if [[ $destination == previous ]]; then
    (( 10#${archived#*+} < 10#${version#*+} ))
  else
    [[ $archived = "$version" ]]
  fi
  tool/check_apk.sh "$destination/$apk" "$archived"
}
verify_download "v${version%+*}" signed
if [[ -n "${PREVIOUS:-}" ]]; then
  verify_download "$PREVIOUS" previous
fi
