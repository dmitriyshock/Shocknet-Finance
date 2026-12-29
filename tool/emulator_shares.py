"""Exercise AOSP Files -> ACTION_SEND_MULTIPLE on a clean emulator."""
from datetime import datetime
import json
from pathlib import Path
import re
from tempfile import TemporaryDirectory
import time

from emulator_files import DEST, fresh_start, wait_for
from emulator_smoke import (
    MAIN, PACKAGE, adb, find, offline, screen, shell, start, tap, text, touch, tree,
)


def receipt(store, number, total):
    return json.dumps({
        "format": "shocknet.import", "version": 1,
        "operations": [{
            "merchant": store, "date": datetime.now().strftime("%Y-%m-%dT08:30:00"),
            "totalMinor": total, "receipt": True, "accountId": "sf-card",
            "fn": "0000000000000020", "fd": str(number), "fp": str(770000 + number),
        }],
    }, separators=(",", ":"), ensure_ascii=False)


def install(name, data):
    with TemporaryDirectory() as temp:
        file = Path(temp, name)
        file.write_text(data, encoding="utf-8")
        adb("push", str(file), DEST + name)
    shell("am", "broadcast", "-a", "android.intent.action.MEDIA_SCANNER_SCAN_FILE",
          "-d", "file://" + DEST + name)


def share_files():
    def title(nodes, name):
        return next((node for node in nodes if node.get("package", "").endswith("documentsui")
                     and name in text(node)), None)

    shell("am", "start", "-W", "-a", "android.intent.action.VIEW", "-t",
          "vnd.android.document/directory", "-d",
          "content://com.android.externalstorage.documents/document/primary%3ADownload")
    first = wait_for(lambda nodes: title(nodes, "basket1"), "first file in Downloads")
    left, top, right, bottom = map(int, re.findall(r"\d+", first.attrib["bounds"]))
    point = [str((left + right) // 2), str((top + bottom) // 2)]
    shell("input", "swipe", *point, *point, "1050")
    time.sleep(1)
    touch(wait_for(lambda nodes: title(nodes, "basket2"), "second file in Downloads"))
    screen("01-selected")
    touch(wait_for(lambda nodes: next((node for node in nodes if text(node) in (
        "Share", "Поделиться", "Отправить") and node.get("package", "").endswith("documentsui")),
        None), "Share action in Files"))
    touch(find("Shocknet"))
    find("Детали чека")


def main():
    offline()
    start()
    find("Задайте начальный баланс")
    install("basket1.txt", receipt("Лента", 701, 35621))
    install("basket2.txt", receipt("Магнит", 702, 15032))
    share_files()
    # While an existing batch is on screen, send a third receipt separately.
    shell("am", "start", "-W", "-a", "android.intent.action.SEND", "-t",
          "text/plain", "--es", "android.intent.extra.TEXT", receipt("Озон", 703, 7218), "-n", MAIN)
    expected = {"Лента": "356,21", "Магнит": "150,32", "Озон": "72,18"}
    order = []
    for i in range(3):
        find("Детали чека")
        labels = [text(node) for node in tree().iter("node") if node.get("package") == PACKAGE]
        stores = [k for k in expected if k in labels]
        assert len(stores) == 1, "Each receipt needs its own proposal"
        store = stores[0]
        assert expected[store] in labels and store not in order, "Wrong or repeated receipt"
        screen(f"0{i+2}-preview")
        order.append(store)
        if store == "Магнит":
            shell("input", "keyevent", "BACK")
            time.sleep(1)
        else:
            tap("Сохранить")
    assert order[-1] == "Озон", "Later delivery displaced an earlier file"
    find("Общий баланс")
    fresh_start()
    find("Общий баланс")
    home = re.sub(r"\s+", "", " ".join(
        text(n) for n in tree().iter("node") if n.get("package") == PACKAGE))
    assert "428,39₽" in home, "Wrong posted total"
    screen("05-total")
    tap("Операции")
    find("Лента")
    find("Озон")
    labels = [text(n) for n in tree().iter("node")]
    assert not any("Магнит" in label for label in labels), "Cancelled receipt persisted"
    posted = [re.sub(r"\s+", "", label) for label in labels if "₽" in label]
    assert len(posted) == 2, "Expected exactly two payments"
    for store in ("Лента", "Озон"):
        assert any(store in label and expected[store] + "₽" in label for label in posted)
    screen("06-accepted")
    print("System multi-share and a later text request required separate reviews. Cancelled purchase absent.", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        screen("failure")
        raise
