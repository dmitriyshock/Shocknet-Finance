#!/usr/bin/env bash
# Upload only public release files. The private key never reaches this runner.
set -euo pipefail
export LC_ALL=C
repo=${GITHUB_REPOSITORY:?}
[[ $repo == dmitriyshock/Shocknet-Finance && $GITHUB_REF == refs/heads/main ]]
[[ $BUILD_ID =~ ^[0-9]+$ && $DRAFT_ID =~ ^[0-9]+$ ]]
[[ $DELTA_OID =~ ^[0-9a-f]{40}$ && $EXPECTED_SHA256 =~ ^[0-9a-f]{64}$ ]]
draft_info() {
  gh api "repos/$repo/releases/$DRAFT_ID"
}
draft=$(draft_info)
jq -e '.draft == true and (.assets | length) == 0' <<< "$draft" >/dev/null
tag=$(jq -r '.tag_name' <<< "$draft")
[[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
v=${tag#v}
commit=$(git rev-parse "refs/tags/$tag^{commit}")
git merge-base --is-ancestor "$commit" HEAD
gh api "repos/$repo/actions/runs/$BUILD_ID" | jq -e --arg tag "$tag" --arg commit "$commit" '
  .event=="push" and .path==".github/workflows/android.yml" and .head_branch==$tag and
  .head_sha==$commit and .conclusion=="success"' >/dev/null
gh api "repos/$repo/actions/runs/$BUILD_ID/jobs" | jq -e '
  [.jobs[] | select(.conclusion=="success") | .name] as $jobs |
  ($jobs | index("verify") != null) and ($jobs | index("device") != null)' >/dev/null
version=$(git show "$commit:pubspec.yaml" | awk '/^version: /{print $2}')
[[ $version == "$v+"* && ${version#*+} =~ ^[0-9]+$ ]]
apk="Shocknet-Finance-$v.apk"
src=Shocknet-Finance-source.zip
gh api "repos/$repo/git/blobs/$DELTA_OID" --jq .content | base64 --decode > delivery.zst
[[ $(git hash-object delivery.zst) == "$DELTA_OID" ]]
(( $(wc -c <delivery.zst) < 4194304 ))
# Bound decompression on this transient runner. The resulting signed archive
# must match both the owner's local digest and the pinned Android certificate.
(ulimit -f 262144; zstd -dq --long=28 --patch-from=unsigned/app-release.apk delivery.zst -o "$apk")
echo "$EXPECTED_SHA256  $apk" | sha256sum --check -
tool/check_apk.sh "$apk" "$version"
git archive --prefix="Shocknet-Finance-$v/" --format=zip -o "$src" "$commit"
unzip -tq "$src"
sha256sum "$apk" "$src" | tee SHA256SUMS.txt
test "$(draft_info | jq -r '.draft')" = true
gh release upload "$tag" --repo "$repo" "$apk" "$src" SHA256SUMS.txt
draft_info | jq -e --arg file "$apk" --arg digest "sha256:$EXPECTED_SHA256" '
  .draft == true and (.assets | length) == 3 and
  any(.assets[]; .name==$file and .digest==$digest and .state=="uploaded")' >/dev/null
echo "Verified $tag in draft $DRAFT_ID. Review checksums before publishing."
