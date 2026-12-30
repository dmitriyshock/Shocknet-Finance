#!/usr/bin/env bash
# Install and test the previously built package on a disposable Linux runner.
set -euo pipefail
test "${GITHUB_ACTIONS:-}" = true
test "${RUNNER_ENVIRONMENT:-}" = github-hosted
test -c /dev/kvm
if [[ ! -w /dev/kvm ]]; then
  sudo setfacl -m "u:$(id -un):rw" /dev/kvm
fi
sdk=${ANDROID_HOME:?}
export PATH="$sdk/emulator:$sdk/platform-tools:$sdk/cmdline-tools/latest/bin:$PATH"
# Use explicit paths because avdmanager and the emulator may have different
# defaults for the Android user home on recent Linux SDK combinations.
export ANDROID_USER_HOME="$HOME/.android"
export ANDROID_EMULATOR_HOME="$ANDROID_USER_HOME"
export ANDROID_AVD_HOME="$ANDROID_USER_HOME/avd"
mkdir -p "$ANDROID_AVD_HOME"
api=${EMULATOR_API:-35}
case "$api" in
  24|28|33|35|36) ;;
  *) echo "Unsupported Android API level" >&2; exit 64 ;;
esac
img="system-images;android-$api;default;x86_64"
sdkmanager 'emulator' 'platform-tools' 'build-tools;35.0.0' "$img"
avdmanager create avd --name phone --package "$img" --device pixel_6 --force \
  --path "$ANDROID_AVD_HOME/phone.avd" <<< no
test -s "$ANDROID_AVD_HOME/phone.avd/config.ini"
if [[ "${TEST_SUITE:-}" = auth ]]; then
  test "$api" = 35
  sed -i '/^hw.fingerprint[[:space:]]*=/d' "$ANDROID_AVD_HOME/phone.avd/config.ini"
  echo 'hw.fingerprint = yes' >> "$ANDROID_AVD_HOME/phone.avd/config.ini"
fi
# The .ini is the emulator's index record. Some avdmanager versions create it
# outside ANDROID_AVD_HOME even when --path is explicit.
printf 'avd.ini.encoding=UTF-8\npath=%s\ntarget=android-%s\n' \
  "$ANDROID_AVD_HOME/phone.avd" "$api" > "$ANDROID_AVD_HOME/phone.ini"
emulator -list-avds | grep -Fx phone
# This temporary key exists only on the emulator runner. Never release its APK.
work=$(mktemp -d "$RUNNER_TEMP/emulator.XXXXXX")
trap 'adb -e emu kill || true; rm -rf -- "$work"' EXIT
if [[ "${1:-}" = worker || "${1:-}" = recorder ]]; then
  apk=build/app/outputs/flutter-apk/app-debug.apk
  info=$("$sdk/build-tools/35.0.0/aapt" dump badging "$apk")
  grep -Fq "name='com.shocknight.finance.debug'" <<< "$info"
  grep -Fq 'application-debuggable' <<< "$info"
elif [[ "${1:-}" = signed ]]; then
  apk=$(find signed -name '*.apk' -print -quit)
  read -r verified_version < signed/verified-version
  tool/check_apk.sh "$apk" "$verified_version"
else
  keytool -genkeypair -keystore "$work/test.jks" -alias local -storepass android \
    -keypass android -keyalg RSA -keysize 2048 -validity 2 -dname 'CN=Local Emulator'
  apk="$work/device.apk"
  "$sdk/build-tools/35.0.0/apksigner" sign --ks "$work/test.jks" --ks-pass pass:android --out "$apk" unsigned/app-release.apk
fi
adb start-server
options=()
if (( api < 30 )); then options+=(-partition-size 4096); fi
# These two suites only ever use a checked-in, synthetic image. The
# default AVD has no camera. No webcam, live feed or external files.
back=none
case "${TEST_SUITE:-}" in
  camera) back="imagefile:$PWD/test/fixtures/android/paper.png" ;;
  camera-qr) back="imagefile:$PWD/test/fixtures/android/camera-qr.png" ;;
  camera-crop) back="imagefile:$PWD/test/fixtures/android/matrix.png" ;;
esac
emulator -avd phone "${options[@]}" -no-window -no-snapshot -no-boot-anim -no-audio -gpu swiftshader \
  -no-metrics -memory 3072 -cores 2 -camera-back "$back" -camera-front none > "$work/emulator.log" 2>&1 &
emu=$!
for attempt in {1..100}; do
  if ! kill -0 "$emu"; then tail -30 "$work/emulator.log"; exit 1; fi
  if [[ "$(adb -e shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]]; then break; fi
  sleep 3
done
test "$(adb -e shell getprop sys.boot_completed | tr -d '\r')" = 1
actual=$(adb -e shell getprop ro.build.version.sdk | tr -d '\r')
test "$actual" = "$api"
echo "Verified Android API $actual, ABI $(adb -e shell getprop ro.product.cpu.abi | tr -d '\r')"
adb -e shell input keyevent 82
adb -e shell wm size 900x2160
adb -e shell wm density 350
for animation in window_animation_scale transition_animation_scale animator_duration_scale; do
  adb -e shell settings put global "$animation" 0
done
# Wait for the default home activity to finish its cold boot.
adb -e shell am start -W -a android.intent.action.MAIN -c android.intent.category.HOME
first="$apk"
if [[ "${1:-}" = signed && -d previous ]]; then
  first=$(find previous -name '*.apk' -print -quit)
fi
install_args=()
if (( api < 30 )); then
  # The streamed installation protocol can hang on older system images.
  install_args+=(--no-streaming)
  adb -e shell df /data
fi
echo "Installing first APK on Android API $api"
if ! timeout 240 adb -e install "${install_args[@]}" "$first"; then
  timeout 12 adb -e shell df /data || true
  timeout 12 adb -e logcat -d -v brief PackageManager:I PackageInstaller:I installd:I '*:S' | tail -28 || true
  exit 1
fi
adb -e logcat -c
if [[ "${1:-}" = worker ]]; then
  python3 tool/emulator_worker.py
  exit 0
elif [[ "${1:-}" = recorder ]]; then
  python3 tool/emulator_recorder.py
  exit 0
fi
case "${TEST_SUITE:-smoke}" in
  camera|camera-qr|camera-crop) suite=(tool/emulator_camera.py "$TEST_SUITE") ;;
  auth) suite=(tool/emulator_auth.py) ;;
  ledger) suite=(tool/emulator_ledger.py) ;;
  shares) suite=(tool/emulator_shares.py) ;;
  smoke) suite=(tool/emulator_smoke.py "$apk") ;;
  documents|backup)
    suite=(tool/emulator_files.py "$TEST_SUITE")
    if [[ "$TEST_SUITE" = backup && "$first" != "$apk" ]]; then
      suite+=("$apk")
    fi
    ;;
  export|statement|bank-pdf|voice|analytics) suite=(tool/emulator_reports.py "$TEST_SUITE") ;;
  *) exit 64 ;;
esac
if ! python3 "${suite[@]}"; then
  adb -e logcat -d -v brief AndroidRuntime:E flutter:E linker:E '*:S' | tail -70
  exit 1
fi
