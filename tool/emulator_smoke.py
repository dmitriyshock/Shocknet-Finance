"""Exercise an installed APK on the isolated GitHub Android emulator, offline."""
from datetime import datetime
import json
from pathlib import Path
import re
import shlex
import subprocess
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


def find(label, wait=30, exact=False):
    end = time.monotonic() + wait
    while time.monotonic() < end:
        try:
            nodes = list(tree().iter("node"))
            # A cold AOSP image can stall its launcher at boot. Only dismiss
            # this exact launcher dialog. An application ANR must fail the run.
            if any(text(n) == "Quickstep isn't responding" and
                   n.get("package") == "android" for n in nodes):
                action = next((n for n in nodes if text(n) == "Close app" and
                               n.get("resource-id") == "android:id/aerr_close"), None)
                if action is not None:
                    print("Dismissing the emulator launcher dialog", flush=True)
                    touch(action)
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


def check():
    if shell("getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("Only a clean Android emulator is supported")
    shell("svc", "wifi", "disable")
    shell("svc", "data", "disable")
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


if __name__ == "__main__":
    try:
        check()
    except Exception:
        screen("failure")
        raise
