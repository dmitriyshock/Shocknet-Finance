"""Exercise an installed APK on the isolated GitHub Android emulator, offline."""
from datetime import datetime
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

PACKAGE = "com.shocknight.finance"
MAIN = PACKAGE + "/.MainActivity"
RESULT = Path("device-result")
RESULT.mkdir(exist_ok=True)


def adb(*args, binary=False, timeout=40):
    data = subprocess.check_output(["adb", "-e", *args], timeout=timeout)
    return data if binary else data.decode("utf-8").strip()


def shell(*args):
    return adb("shell", shlex.join(args))


def offline():
    if shell("getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("Only a clean Android emulator is supported")
    if int(shell("getprop", "ro.build.version.sdk")) >= 26:
        shell("svc", "wifi", "disable")
        shell("svc", "data", "disable")
        return
    # The Nougat image exposes both a virtual modem and a Wi-Fi connection.
    # Its svc wifi command can terminate with a Binder error. Use the Android
    # settings screen on this fresh emulator and check real connectivity.
    shell("am", "start", "-W", "-a", "android.settings.AIRPLANE_MODE_SETTINGS")
    entry = find("Airplane mode", exact=True)
    if shell("settings", "get", "global", "airplane_mode_on") != "1":
        touch(entry)
    screen("00-airplane")
    shell("input", "keyevent", "BACK")
    # Android can remember that Wi-Fi was turned back on in airplane mode.
    shell("am", "start", "-W", "-a", "android.settings.WIFI_SETTINGS")
    for _ in range(10):
        wifi = next((node for node in tree().iter("node")
                     if node.get("package") == "com.android.settings"
                     and node.get("class") == "android.widget.Switch"), None)
        if wifi is not None:
            if wifi.get("checked") == "true":
                touch(wifi)
            break
        time.sleep(1)
    screen("00-wifi")
    shell("input", "keyevent", "BACK")
    state = ""
    for _ in range(20):
        status = shell("dumpsys", "connectivity")
        state = next((line.strip() for line in status.splitlines()
                      if "active default network:" in line.lower()), "")
        if state.lower().split(":")[-1].strip() in {"none", "null", "-1"}:
            print("Offline emulator confirmed:", state, flush=True)
            return
        time.sleep(1)
    print("Airplane mode:", shell("settings", "get", "global", "airplane_mode_on"))
    print("Wi-Fi enabled:", shell("settings", "get", "global", "wifi_on"))
    for line in status.splitlines():
        if "NetworkAgentInfo [" in line:
            print("Emulator transport:", line.strip().split("]")[0][:100])
    raise RuntimeError("Could not verify offline mode: " + state)


def install_update(apk):
    legacy = int(shell("getprop", "ro.build.version.sdk")) < 30
    flags = ["--no-streaming"] if legacy else []
    return adb("install", *flags, "-r", apk, timeout=240)


def screen(name):
    (RESULT / (name + ".png")).write_bytes(adb("exec-out", "screencap", "-p", binary=True))


def tree():
    # Flutter publishes the accessibility tree when UiAutomator attaches.
    shell("uiautomator", "dump", "/sdcard/shocknet-ui.xml")
    data = adb("exec-out", "cat", "/sdcard/shocknet-ui.xml")
    (RESULT / "screen.xml").write_text(data, encoding="utf-8")
    return ET.fromstring(data)


def text(node):
    return (node.get("text", "") + " " + node.get("content-desc", "")).strip()


def dismiss_launcher_dialog(nodes):
    # A cold AOSP image can stall its launcher at boot. Only dismiss
    # this exact launcher dialog. An application ANR must fail the run.
    if any(text(n) == "Quickstep isn't responding" and
           n.get("package") == "android" for n in nodes):
        action = next((n for n in nodes if text(n) == "Close app" and
                       n.get("resource-id") == "android:id/aerr_close"), None)
        if action is not None:
            print("Dismissing the emulator launcher dialog", flush=True)
            touch(action)
            return True
    return False


def find(label, wait=30, exact=False):
    end = time.monotonic() + wait
    while time.monotonic() < end:
        try:
            nodes = list(tree().iter("node"))
            if dismiss_launcher_dialog(nodes):
                continue
            for node in nodes:
                value = text(node)
                if value == label or (not exact and label in value):
                    return node
        except (ET.ParseError, subprocess.SubprocessError):
            pass
        time.sleep(0.7)
    raise RuntimeError(f"Screen did not contain {label!r}")


def tap(label, exact=True):
    touch(find(label, exact=exact))


def touch(node):
    left, top, right, bottom = map(int, re.findall(r"\d+", node.attrib["bounds"]))
    assert right > left and bottom > top
    shell("input", "tap", str((left + right) // 2), str((top + bottom) // 2))
    time.sleep(1)


def start():
    shell("am", "start", "-W", "-n", MAIN)
    find("Главная", wait=60)


def share(payload):
    shell("am", "start", "-W", "-a", "android.intent.action.SEND", "-t",
          "text/plain", "--es", "android.intent.extra.TEXT", payload, "-n", MAIN)
    find("Детали чека")
    tap("Сохранить")



def tap_scrolled(label):
    for _ in range(5):
        for node in tree().iter("node"):
            if text(node) != label:
                continue
            left, top, right, bottom = map(int, re.findall(r"\d+", node.attrib["bounds"]))
            if bottom - top >= 46 and 190 < top < 1930 and right > left:
                touch(node)
                return
        shell("input", "swipe", "420", "1700", "420", "700", "450")
    raise AssertionError(f"Cannot reach {label!r}")


def check_local_chat():
    tap("Куда уходят деньги?")
    tap("Отправить")
    find("Бытовая химия")
    answer = re.sub(r"\s", "", " ".join(text(node) for node in tree().iter("node")))
    for expected in ("2500₽", "2000₽", "500₽"):
        assert expected in answer, "Unexpected offline amount " + expected
    screen("07-local-report")
    print("Local answer reconciles to the itemized basket", flush=True)


def enter_synthetic_pin(code):
    # A disposable test value is used only on this newly created AOSP image.
    find("0 / 6")
    keys = {text(n): n for n in tree().iter("node")
            if text(n).isdigit() and len(text(n)) == 1}
    assert len(keys) == 10, "PIN pad must be accessible"
    for digit in code:
        touch(keys[digit])


def check_lock():
    tap("Главная")
    tap("Настройки")
    find("Счета")
    tap_scrolled("Безопасность")
    tap("Задать PIN-код", exact=False)
    enter_synthetic_pin("594036")
    find("Повторите PIN-код")
    enter_synthetic_pin("594036")
    find("Изменить PIN-код", wait=60)
    print("PIN saved on Android", flush=True)
    shell("am", "force-stop", PACKAGE)
    shell("am", "start", "-W", "-n", MAIN)
    find("Введите PIN-код", wait=60)
    assert not any("Лента" in text(n) or "Главная" in text(n) for n in tree().iter("node"))
    enter_synthetic_pin("123456")
    find("Неверный PIN-код", wait=60)
    enter_synthetic_pin("594036")
    find("Бытовая химия", wait=60)
    print("Android Keystore PIN survived process death, rejected incorrect input and unlocked", flush=True)


def check_update(apk):
    # Package Manager must preserve both the encrypted credential and the DB.
    result = install_update(apk)
    assert "Success" in result, "The package manager refused an in-place install"
    shell("am", "start", "-W", "-n", MAIN)
    find("Введите PIN-код", wait=60)
    enter_synthetic_pin("594036")
    find("Бытовая химия", wait=60)
    tap("Операции")
    find("Лента")
    labels = [text(node) for node in tree().iter("node")]
    assert sum("Лента" in label for label in labels) == 1, "Original payment is missing or duplicated"
    assert "2500₽" in re.sub(r"\s", "", " ".join(labels)), "Original purchase amount changed"
    print("In-place installation kept the PIN, amount and one operation", flush=True)


def check():
    offline()
    start()
    find("Задайте начальный баланс")
    screen("01-first-run")
    print("Russian first launch with zero data passed", flush=True)

    receipt = json.dumps({
        "format": "shocknet.import", "version": 1,
        "operations": [{
            "merchant": "Лента", "date": datetime.now().strftime("%Y-%m-%dT00:00:00"),
            "totalMinor": 250000, "receipt": True, "accountId": "sf-card",
            "fn": "0000000000000001", "fd": "100", "fp": "100001",
            "items": [
                {"name": "Креветки", "priceMinor": 200000, "totalMinor": 200000},
                {"name": "Мыло", "priceMinor": 50000, "totalMinor": 50000, "categoryId": "6_6"},
            ]
        }]
    }, separators=(",", ":"), ensure_ascii=False)
    share(receipt)
    find("Бытовая химия")
    screen("02-categories")
    print("Android share, editor, save and split by product verified", flush=True)
    share(receipt)
    find("Бытовая химия")
    shell("am", "force-stop", PACKAGE)
    start()
    find("Бытовая химия")
    tap("Операции")
    find("Лента")
    matches = [node for node in tree().iter("node") if "Лента" in text(node)]
    assert len(matches) == 1, "The same fiscal receipt must remain a single payment"
    screen("03-after-restart")
    print("Second import and persistence after process restart verified", flush=True)
    tap("Чеки")
    find("Лента")
    screen("04-receipts")
    tap("Аналитика")
    find("Структура расходов")
    screen("05-analysis")
    tap("ИИ-ассистент")
    find("Что проверим?")
    screen("06-assistant")
    print("Five destinations opened offline", flush=True)
    check_local_chat()
    check_lock()
    if len(sys.argv) > 1:
        check_update(sys.argv[1])


if __name__ == "__main__":
    try:
        check()
    except Exception:
        screen("failure")
        raise
