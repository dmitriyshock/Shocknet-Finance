#!/usr/bin/env bash
# Owner's local computer only. Stage a previously signed APK without giving
# GitHub any signing credentials. No private file is consumed by this script.
set -euo pipefail
export LC_ALL=C
umask 077
bundle=${1:?Provide unsigned.zip from a successful Android tag build}
expected=${2:?Provide the artifact ZIP SHA-256 from the workflow}
apk=${3:?Provide the signed release APK}
build=${4:?Provide the matching Android run ID}
draft=${5:?Provide the numeric draft release ID}
repo=dmitriyshock/Shocknet-Finance
[[ $expected =~ ^[0-9a-f]{64}$ && $build =~ ^[0-9]+$ && $draft =~ ^[0-9]+$ ]]
[[ $(sha256sum <"$bundle" | cut -d' ' -f1) = "$expected" ]]
[[ $(unzip -Z -1 "$bundle") = app-release.apk ]]
version=$(awk '/^version: /{print $2;exit}' pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]]
tag=v${version%+*}
commit=$(git rev-parse "refs/tags/$tag^{commit}")
[[ $(git rev-parse HEAD) == "$commit" ]]
git diff --exit-code --quiet HEAD -- .
tool/check_apk.sh "$apk"
gh api "repos/$repo/releases/$draft" | jq -e --arg tag "$tag" '
  .draft==true and .tag_name==$tag and (.assets | length)==0' >/dev/null
gh api "repos/$repo/actions/runs/$build" |
  jq -e --arg tag "$tag" --arg commit "$commit" '
    .event=="push" and .path==".github/workflows/android.yml" and .head_branch==$tag and
    .head_sha==$commit and .conclusion=="success"' >/dev/null
gh api "repos/$repo/actions/runs/$build/jobs" |
  jq -e --arg tag "$tag" -f tool/release_jobs.jq >/dev/null
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
base="$work/unsigned.apk"
patch="$work/delivery.zst"
unzip -p "$bundle" app-release.apk > "$base"
zstd -q --patch-from="$base" "$apk" -o "$patch"
(( $(wc -c <"$patch") < 4194304 ))
zstd -qd --long=28 --patch-from="$base" -c "$patch" | cmp - "$apk"
hash=$(sha256sum <"$apk" | cut -d' ' -f1)
blob=$(base64 <"$patch" | tr -d '\n' |
  jq -Rs '{encoding:"base64",content:.}' |
  gh api "repos/$repo/git/blobs" --method POST --input - --jq .sha)
[[ $blob == "$(git hash-object "$patch")" ]]
gh workflow run stage-android.yml --ref main --repo "$repo" \
  -f build="$build" -f draft="$draft" -f delta="$blob" -f sha256="$hash"
echo "Staging $tag as draft $draft. Compare all asset digests before publishing."
