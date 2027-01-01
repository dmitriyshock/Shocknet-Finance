"""Exercise SAF, local OCR and password-protected recovery on a fresh AOSP image."""

from datetime import datetime
import json
from pathlib import Path
import re
import subprocess
import sys
import time

from emulator_smoke import (
    offline,
    PACKAGE, adb, find, install_update, screen, share, shell, start, tap, tap_scrolled, text, touch, tree,
)

ROOT = Path("test/fixtures/android")
DEST = "/sdcard/Download/"
# Visible only to a disposable test device and never used for a real archive.
DEMO = "ExampleBackup0001"


def fresh_start():
    shell("am", "force-stop", PACKAGE)
    start()


def wait_for(predicate, purpose, timeout=30):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        try:
            nodes = list(tree().iter("node"))
            found = predicate(nodes)
            # ElementTree leaves have no children and evaluate to False.
            # Visible Android buttons and file titles are frequently leaves.
            if found is not None:
                return found
        except subprocess.SubprocessError:
            pass
        time.sleep(0.7)
    raise RuntimeError(f"Cannot find {purpose}")


def install_fixture(name):
    target = DEST + name
    adb("push", str(ROOT / name), target)
    shell("am", "broadcast", "-a", "android.intent.action.MEDIA_SCANNER_SCAN_FILE",
          "-d", "file://" + target)


def choose_file(name):
    def item(nodes):
        return next((n for n in nodes if name in text(n) and
                     n.get("resource-id", "").endswith("/title") and
                     n.get("package", "").endswith("documentsui")), None)

    def root_or_file(nodes):
        target = item(nodes)
        if target is not None:
            return target
        return next((n for n in nodes if text(n) in ("Show roots", "Показать корневые папки")
                     and n.get("package", "").endswith("documentsui")), None)

    node = wait_for(root_or_file, "system file manager")
    if name not in text(node):
        touch(node)
        touch(wait_for(lambda nodes: next((n for n in nodes
              if text(n) in ("Downloads", "Загрузки") and n.get("clickable") == "false"
              and n.get("resource-id", "").endswith("title")), None), "Downloads"))
        node = wait_for(item, "downloaded file")
    touch(node)


def check_import(name, amount, merchant):
    tap("Чек")
    tap("Файл", exact=False)
    choose_file(name)
    state = wait_for(lambda nodes: next((n for n in nodes if text(n) in (
        "Детали чека", "Не удалось уверенно распознать чек")), None), "receipt preview", timeout=90)
    assert text(state) == "Детали чека", f"Could not recognize {name} offline"
    labels = " ".join(text(node) for node in tree().iter("node"))
    assert amount in labels, "Receipt amount is missing or different"
    assert merchant in labels, "Receipt seller is missing or incorrect"
    screen("preview-" + Path(name).stem)
    # The drag handle also exposes a close action for accessibility. A
    # pointer tap on its centre does nothing. Use the actual toolbar button.
    panel = find("Детали чека", exact=True)
    button = next(n for n in panel.iter("node") if text(n) == "Закрыть"
                  and n.get("clickable") == "true")
    touch(button)
    find("Задайте начальный баланс")
    print(f"{name} opened in the editor with the expected seller and exact amount", flush=True)


def check_position_warning():
    # The receipt balances exactly, but the stated line price, quantity and
    # discount yield 190.10 instead of the printed 123.45.
    payload = json.dumps({"format": "shocknet.import", "version": 1, "operations": [{
        "merchant": "Маркет", "totalMinor": 12345, "receipt": True, "accountId": "sf-card",
        "date": datetime.now().strftime("%Y-%m-%dT00:00:00"),
        "items": [{"name": "Кофе", "priceMinor": 10010, "quantityMicros": 2000000,
                   "discountMinor": 1010, "totalMinor": 12345}],
    }]}, ensure_ascii=False, separators=(",", ":"))
    for action in ("Отмена", "Подтвердить"):
        share(payload)
        find("Цена, количество и скидка не совпадают")
        screen("conflicting-line")
        tap(action)
        find("Общий баланс")
        if action == "Отмена":
            find("Задайте начальный баланс")
        else:
            find("Маркет")
        fresh_start()
        if action == "Отмена":
            find("Задайте начальный баланс")
        else:
            find("Маркет")
            labels = re.sub(r"\s+", "", " ".join(
                text(n) for n in tree().iter("node") if n.get("package") == PACKAGE))
            assert "123,45₽" in labels, "Printed total missing after manual approval"
            assert "190,10₽" not in labels and "246,90₽" not in labels
    print("Inconsistent line warning allowed cancellation and saved only the confirmed printed total", flush=True)


def check_documents():
    for name in ("paper.png", "matrix.png", "ticket.pdf"):
        install_fixture(name)
    check_import("ticket.pdf", "202,24", "Лента")
    check_import("paper.png", "348,10", "Пятёрочка")
    check_import("matrix.png", "705,30", "Кассовый чек")
    fresh_start()
    find("Задайте начальный баланс")
    print("Android PDF extraction, Russian OCR and QR preview worked offline without saving", flush=True)
    code = re.search(r"versionCode=(\d+)", shell("dumpsys", "package", PACKAGE))
    assert code, "Installed version code missing"
    if int(code.group(1)) >= 5:
        check_position_warning()


def send_example(name, amount):
    data = {"format": "shocknet.import", "version": 1, "operations": [{
        "merchant": name, "totalMinor": amount, "receipt": True, "accountId": "sf-card",
        "date": datetime.now().strftime("%Y-%m-%dT00:00:00"),
    }]}
    share(json.dumps(data, ensure_ascii=False, separators=(",", ":")))
    find(name)


def open_backups():
    tap("Настройки")
    find("Счета")
    tap_scrolled("Резервная копия")
    find("Создать зашифрованную копию")


def fill_password(count, password):
    find("Пароль резервной копии")

    def fields(nodes):
        entries = [n for n in nodes if n.get("class") == "android.widget.EditText"
                   and n.get("package") == PACKAGE]
        return entries if len(entries) == count else None

    for idx in range(count):
        touch(wait_for(fields, "password entry")[idx])
        shell("input", "text", password)
        time.sleep(1)
        if "mInputShown=true" in shell("dumpsys", "input_method"):
            shell("input", "keyevent", "BACK")
            time.sleep(1)
    tap("Продолжить")


def save_copy():
    tap("Создать зашифрованную копию", exact=False)
    fill_password(2, DEMO)
    button = wait_for(lambda nodes: next((n for n in nodes
                       if text(n).upper() in ("SAVE", "СОХРАНИТЬ")
                       and n.get("package", "").endswith("documentsui")), None),
                      "create file", timeout=90)
    touch(button)
    find("Восстановить из файла")
    files = [x for x in shell("ls", "-1", DEST).splitlines()
             if re.fullmatch(r"Shocknet-[0-9T-]+\.snb", x)]
    assert len(files) == 1, "Expected a new encrypted file in Downloads"
    data = adb("exec-out", "cat", DEST + files[0], binary=True)
    assert data.startswith(b"SNFINBK1") and len(data) > 1024
    for secret in (b"sf-card", b"shocknet.history", DEMO.encode(), "Магнит".encode()):
        assert secret not in data, "Cleartext in the protected document"
    print("Verified a protected archive written through Android's document picker", flush=True)
    return files[0]


def check_backup(upgrade=None):
    send_example("Магнит", 42050)
    open_backups()
    name = save_copy()
    fresh_start()
    send_example("Лента", 17500)
    open_backups()
    tap("Восстановить из файла", exact=False)
    choose_file(name)
    fill_password(1, DEMO)
    find("Заменить текущую историю?", wait=90)
    screen("comparison")
    tap("Восстановить историю")
    find("До последнего восстановления", wait=90)
    fresh_start()
    tap("Операции")
    find("Магнит")
    labels = re.sub(r"\s", "", " ".join(text(n) for n in tree().iter("node")))
    assert "Лента" not in labels and "420,50₽" in labels, "Recovery did not replace history"
    screen("restored")
    print("Recovery restored the original payment and removed only the later addition", flush=True)
    if upgrade is not None:
        # Keep the original encrypted undo file and its Android Keystore key.
        # The newer build must be able to read a snapshot created before the
        # introduction of the two-slot recovery scheme.
        result = install_update(upgrade)
        assert "Success" in result, "The package manager refused an in-place install"
        print("Installed new APK over the recovered previous release", flush=True)
    fresh_start()
    open_backups()
    tap("До последнего восстановления", exact=False)
    find("Заменить текущую историю?", wait=90)
    tap("Восстановить историю")
    find("До последнего восстановления", wait=90)
    fresh_start()
    tap("Операции")
    find("Магнит")
    find("Лента")
    labels = re.sub(r"\s", "", " ".join(text(n) for n in tree().iter("node")))
    assert "420,50₽" in labels and "175₽" in labels, "Undo changed original amounts"
    screen("undo")
    print("The encrypted pre-restore safety copy survived restart and restored both payments", flush=True)


def main():
    offline()
    start()
    find("Задайте начальный баланс")
    if sys.argv[1] == "backup":
        check_backup(sys.argv[2] if len(sys.argv) > 2 else None)
    elif sys.argv[1] == "documents":
        check_documents()
    else:
        raise ValueError("Unsupported test suite")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        screen("failure")
        raise
