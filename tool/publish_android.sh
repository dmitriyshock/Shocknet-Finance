#!/usr/bin/env bash
# This step is restricted to release tags. Never run on pull request code.
set -euo pipefail
umask 077
version=$(awk '/^version: /{print $2;exit}' pubspec.yaml)
tag=v${version%+*}
[[ "${GITHUB_REF:?}" == "refs/tags/$tag" && $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo '::error::Release tag and pubspec version must match.'
  exit 1
}
if [[ -z "${ANDROID_KEYSTORE_BASE64:-}" && -z "${ANDROID_KEYSTORE_PASSWORD:-}" ]]; then
  echo '::notice::Signing secrets are not configured. Only a local signed release can be published.'
  echo 'Ключ подписи ещё не подключён. Публикация из Actions пропущена.' >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi
: "${ANDROID_KEYSTORE_BASE64:?Missing signing key}" "${ANDROID_KEYSTORE_PASSWORD:?Missing password}"
keys=$(mktemp -d "${RUNNER_TEMP:?}/sign.XXXXXXXX")
trap 'rm -rf -- "$keys"' EXIT
printf '%s' "$ANDROID_KEYSTORE_BASE64" | base64 --decode > "$keys/release.jks"
unset ANDROID_KEYSTORE_BASE64
name="Shocknet-Finance-${version%+*}.apk"
"$ANDROID_HOME/build-tools/35.0.0/apksigner" sign \
  --ks "$keys/release.jks" --ks-key-alias shocknight \
  --ks-pass env:ANDROID_KEYSTORE_PASSWORD --key-pass env:ANDROID_KEYSTORE_PASSWORD \
  --out "$name" unsigned/app-release.apk
unset ANDROID_KEYSTORE_PASSWORD
tool/check_apk.sh "$name"
sha256sum "$name" > SHA256SUMS.txt
git archive --prefix="Shocknet-Finance-${version%+*}/" --format=zip -o Shocknet-Finance-source.zip HEAD
sha256sum Shocknet-Finance-source.zip >> SHA256SUMS.txt
awk '/^## /{if (started) exit; started=1} started {print}' CHANGELOG.md > notes.md
test -s notes.md
gh release create "$tag" --verify-tag --title "Shocknet Finance ${version%+*}" \
  --notes-file notes.md --generate-notes "$name" SHA256SUMS.txt Shocknet-Finance-source.zip
