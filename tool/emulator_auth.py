"""Exercise Android's own biometric prompt on a disposable, offline AOSP AVD."""

import os
import time

from emulator_files import wait_for
from emulator_smoke import (
    MAIN, PACKAGE, adb, dismiss_launcher_dialog, find, offline, screen, shell,
    start, tap, tap_scrolled, text, touch, tree,
)

# Synthetic fixtures. This is never the PIN of a phone, account or app.
SCREEN_LOCK = "827361"
FINGER = "7"
SETTINGS = "com.android.settings"


def emulator_only():
    if (os.getenv("GITHUB_ACTIONS") != "true" or
            os.getenv("RUNNER_ENVIRONMENT") != "github-hosted" or
            shell("getprop", "ro.kernel.qemu") != "1" or
            shell("getprop", "ro.build.version.sdk") != "35" or
            shell("getprop", "ro.product.cpu.abi") != "x86_64" or
            adb("emu", "avd", "name").splitlines()[0] != "phone"):
        raise RuntimeError("Only a new GitHub-hosted AOSP API 35 test AVD is supported")
    if "feature:android.hardware.fingerprint" not in shell("pm", "list", "features"):
        raise RuntimeError("Emulated fingerprint hardware unavailable")


def scan(finger):
    assert adb("emu", "finger", "touch", finger).endswith("OK")
    time.sleep(0.65)
    assert adb("emu", "finger", "remove").endswith("OK")
    time.sleep(0.85)


def enroll():
    # The runner has just created this empty AVD with snapshots disabled.
    # Do not accept an existing credential, use a physical device or restore
    # a snapshot. All local lock data is discarded with the isolated AVD.
    result = shell("locksettings", "set-pin", SCREEN_LOCK)
    if "pin set" not in result.lower():
        raise RuntimeError("Could not initialise an empty AVD screen lock")
    shell("am", "start", "-W", "-a", "android.settings.FINGERPRINT_ENROLL")
    entered = False
    scans = 0
    for _ in range(24):
        nodes = list(tree().iter("node"))
        if dismiss_launcher_dialog(nodes):
            continue
        visible = [n for n in nodes if n.get("package") == SETTINGS]
        labels = {text(n).lower() for n in visible if text(n)}
        words = " ".join(labels)
        if "pin" in words and ("confirm" in words or "enter" in words) and not entered:
            entered = True
            shell("input", "text", SCREEN_LOCK)
            shell("input", "keyevent", "ENTER")
            time.sleep(2)
            continue
        # This is the local AOSP sensor onboarding screen on our empty,
        # offline emulator. Only the emulator console creates finger events.
        # Do not handle any account, network or service consent dialog.
        if (entered and "how it works" in labels and
                "fingerprint unlock creates a unique model" in words and
                "never leaves the phone" in words and
                "all processing occurs securely on your phone" in words and
                "not now" in labels and "i agree" in labels):
            next_step = next(n for n in visible if text(n).lower() == "i agree"
                             and n.get("clickable") == "true")
            touch(next_step)
            print("Local fingerprint setup on the synthetic test AVD", flush=True)
            continue
        if scans and ("fingerprint added" in words or "fingerprint set up" in words):
            done = next((n for n in visible if text(n).lower() == "done"), None)
            if done is not None:
                touch(done)
                print("Android Settings enrolled a simulated fingerprint", flush=True)
                return
        if any(s in words for s in ("touch the sensor", "lift", "touch the fingerprint",
                                    "place your finger", "touch and lift", "locate the sensor",
                                    "touch sensor", "locate your fingerprint sensor", "find the sensor")):
            scan(FINGER)
            scans += 1
            continue
        if "fingerprint" in words:
            button = next((n for n in visible if n.get("enabled") == "true"
                           and text(n).lower() in {"next", "more", "start"}), None)
            if button is not None:
                touch(button)
                continue
        time.sleep(1)
    raise RuntimeError("Android Settings did not complete fingerprint enrollment")


def wait_prompt():
    def system_auth(nodes):
        return next((n for n in nodes if n.get("package") == "com.android.systemui" and
                     ("fingerprint" in text(n).lower()
                      or "Разблокируйте Shocknet Finance" in text(n)
                      or "Подтвердите изменение защиты" in text(n))), None)
    wait_for(system_auth, "Android biometric prompt", 45)


def main():
    emulator_only()
    offline()
    shell("svc", "power", "stayon", "true")
    enroll()
    start()
    find("Задайте начальный баланс")
    tap("Настройки")
    find("Счета")
    tap_scrolled("Безопасность")
    tap("Вход через Android", exact=False)
    wait_prompt()
    scan(FINGER)
    find("Заблокировать сейчас")
    print("Device authentication enabled only after Android confirmed enrollment", flush=True)
    tap("Заблокировать сейчас")
    wait_prompt()
    shell("input", "keyevent", "BACK")
    find("Shocknet Finance заблокирован")
    assert not any(n.get("package") == PACKAGE and "Задать PIN-код" in text(n)
                   for n in tree().iter("node")), "Cancelled authentication exposed settings"
    tap("Разблокировать")
    wait_prompt()
    scan(FINGER)
    find("Заблокировать сейчас")
    print("Cancelling left the lock closed. Enrolled test fingerprint restored the session.", flush=True)
    shell("am", "force-stop", PACKAGE)
    shell("am", "start", "-W", "-n", MAIN)
    wait_prompt()
    scan(FINGER)
    find("Задайте начальный баланс")
    print("Android fingerprint unlocked the signed app after a cold start", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        screen("failure")
        raise
