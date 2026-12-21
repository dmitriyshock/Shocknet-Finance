#!/usr/bin/env bash
# Run from the repository root with the pinned Flutter and Android SDKs on PATH.
set -euo pipefail

case "${1:-debug}" in
  release|debug|check) mode=${1:-debug} ;;
  *) echo 'Usage: tool/ci_android.sh [debug|release|check]' >&2; exit 64 ;;
esac
flutter config --no-analytics
flutter pub get --enforce-lockfile
dart pub get --directory app-marketplaces/play-store --enforce-lockfile
# build_runner also runs slang_build_runner to generate translation resources.
dart run build_runner build

# Generated Dart files and unmodified upstream code use a different formatter baseline.
dart format --output=none --set-exit-if-changed \
  lib/app/shocknight lib/core/database/services/shocknight \
  lib/core/services/shocknight lib/core/models/imports \
  lib/core/database/utils/{minor_units,money_rows}.dart test/shocknight
flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub --concurrency=2 --reporter expanded

case "$mode" in
  check) exit 0 ;;
  debug) flutter build apk --debug --target-platform android-arm64 ;;
  release)
    # This job does not receive signing keys. The tag job signs its artifact.
    test ! -f android/keys/key.properties
    SHOCKNET_UNSIGNED=1 flutter build apk --release
    ;;
esac
test -s "build/app/outputs/flutter-apk/app-$mode.apk"
