#!/usr/bin/env bash
# Run from the repository root with the pinned Flutter and Android SDKs on PATH.
set -euo pipefail

case "${1:-debug}" in
  release|debug|worker|recorder|check) mode=${1:-debug} ;;
  *) echo 'Usage: tool/ci_android.sh [debug|release|worker|recorder|check]' >&2; exit 64 ;;
esac
python3 -m unittest discover -s tool -p 'test_*.py'
flutter config --no-analytics
flutter pub get --enforce-lockfile
dart pub get --directory app-marketplaces/play-store --enforce-lockfile
# build_runner also runs slang_build_runner to generate translation resources.
dart run build_runner build

# Generated Dart files and unmodified upstream code use a different formatter baseline.
dart format --output=none --set-exit-if-changed \
  lib/app/shocknight lib/core/database/services/shocknight \
  lib/core/services/shocknight lib/core/models/imports \
  lib/core/database/utils/{finance_indexes,minor_units,money_rows}.dart test/shocknight tool/worker_probe.dart tool/recorder_probe.dart
flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub --concurrency=2 --reporter expanded

# Flutter retries once internally after one second. On a shared runner Maven
# Central can take longer to clear a 429. Do not retry compilation or test errors.
build_apk() {
  local log status=0 delay mirror=""
  log=$(mktemp)
  for delay in 0 45 90; do
    if ((delay)); then
      echo "Waiting $delay seconds before retrying dependency downloads."
      sleep "$delay"
    fi
    if flutter build apk "$@" 2>&1 | tee "$log"; then
      status=0
      break
    else
      status=$?
    fi
    if [[ "${GITHUB_ACTIONS:-}" == true && -z "$mirror" ]] &&
        grep -Eq 'repo.maven.apache.org/.+Received status code (429|50[0234])' "$log"; then
      echo 'Retrying with the Google-hosted Maven Central mirror.'
      dir="${GRADLE_USER_HOME:-$HOME/.gradle}/init.d"
      mkdir -p "$dir"
      mirror=$(mktemp --suffix=.gradle "$dir/temporary-central.XXXXXXXX")
      cp tool/ci_maven.gradle "$mirror"
    fi
    if ! grep -Eq 'Received status code (429|50[0234])|Read timed out|Connection timed out|Temporary failure in name resolution' "$log"; then break; fi
  done
  if [[ -n "$mirror" ]]; then rm -f -- "$mirror"; fi
  rm -f -- "$log"
  return "$status"
}

case "$mode" in
  check) exit 0 ;;
  debug) build_apk --debug --target-platform android-arm64 ;;
  recorder)
    test "${GITHUB_ACTIONS:-}" = true
    build_apk --debug --target-platform android-x64 -t tool/recorder_probe.dart \
      --dart-define=SHOCKNET_RECORDER_PROBE=true
    mode=debug
    ;;
  worker)
    # This separate debug-only entry point is not a distributable artifact.
    test "${GITHUB_ACTIONS:-}" = true
    build_apk --debug --target-platform android-x64 -t tool/worker_probe.dart \
      --dart-define=MONEKIN_DB_NAME=worker-probe.db
    mode=debug
    ;;
  release)
    # This job does not receive signing keys. The tag job signs its artifact.
    test ! -f android/keys/key.properties
    SHOCKNET_UNSIGNED=1 build_apk --release
    python3 tool/check_android_libs.py build/app/outputs/flutter-apk/app-release.apk
    ;;
esac
test -s "build/app/outputs/flutter-apk/app-$mode.apk"
