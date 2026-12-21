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
img='system-images;android-35;default;x86_64'
sdkmanager 'emulator' 'platform-tools' 'build-tools;35.0.0' "$img"
echo no | avdmanager create avd --name phone --package "$img" --device pixel_6 --force
# This temporary key exists only on the emulator runner. Never release its APK.
work=$(mktemp -d "$RUNNER_TEMP/emulator.XXXXXX")
trap 'adb -e emu kill || true; rm -rf -- "$work"' EXIT
if [[ "${1:-}" = signed ]]; then
  apk=$(find signed -name '*.apk' -print -quit)
  tool/check_apk.sh "$apk"
else
  keytool -genkeypair -keystore "$work/test.jks" -alias local -storepass android \
    -keypass android -keyalg RSA -keysize 2048 -validity 2 -dname 'CN=Local Emulator'
  apk="$work/device.apk"
  "$sdk/build-tools/35.0.0/apksigner" sign --ks "$work/test.jks" --ks-pass pass:android --out "$apk" unsigned/app-release.apk
fi
adb start-server
emulator -avd phone -no-window -no-snapshot -no-boot-anim -no-audio -gpu swiftshader_indirect \
  -no-metrics -memory 3072 -cores 2 -camera-back none -camera-front none > "$work/emulator.log" 2>&1 &
emu=$!
for attempt in {1..100}; do
  if ! kill -0 "$emu"; then tail -30 "$work/emulator.log"; exit 1; fi
  if [[ "$(adb -e shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]]; then break; fi
  sleep 3
done
test "$(adb -e shell getprop sys.boot_completed | tr -d '\r')" = 1
adb -e shell input keyevent 82
adb -e shell wm size 1080x2340
adb -e shell wm density 420
adb -e install "$apk"
adb -e logcat -c
if ! python3 tool/emulator_smoke.py; then
  adb -e logcat -d -v brief AndroidRuntime:E flutter:E linker:E '*:S' | tail -70
  exit 1
fi
