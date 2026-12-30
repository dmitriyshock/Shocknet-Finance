"""Verify Android exports and bank import using a disposable AOSP emulator."""

import csv
from datetime import datetime
import io
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile

from emulator_files import DEST, choose_file, fresh_start, install_fixture, wait_for
from emulator_smoke import (
    offline,
    PACKAGE, adb, find, screen, share, shell, start, tap, tap_scrolled, text, touch, tree,
)


def settings(title):
    tap("Настройки")
    find("Счета")
    tap_scrolled(title)


def synthetic_receipt():
    share(json.dumps({"format": "shocknet.import", "version": 1, "operations": [{
        "merchant": "Лента", "totalMinor": 250055, "receipt": True, "accountId": "sf-card",
        "date": datetime.now().strftime("%Y-%m-%dT08:30:00"),
        "fn": "0000000000000001", "fd": "15", "fp": "100201",
        "items": [
            {"name": "Креветки", "priceMinor": 200025, "totalMinor": 200025},
            {"name": "Мыло", "priceMinor": 50030, "totalMinor": 50030, "categoryId": "6_6"},
        ],
    }]}, separators=(",", ":"), ensure_ascii=False))
    find("Бытовая химия")


def save_report(extension):
    tap(extension.upper())
    find("Сохранить файл")
    tap("Сохранить файл")
    save = wait_for(lambda nodes: next((n for n in nodes
        if n.get("package", "").endswith("documentsui")
        and text(n).upper() in ("SAVE", "СОХРАНИТЬ")), None), "write report", timeout=90)
    touch(save)
    find("Финансовый отчёт", wait=60)
    pattern = r"Shocknet-\d{4}-\d\d-\d\d_\d{4}-\d\d-\d\d\." + extension
    matches = [filename for filename in shell("ls", "-1", DEST).splitlines()
               if re.fullmatch(pattern, filename)]
    assert len(matches) == 1, "Expected one new report in Downloads"
    return adb("exec-out", "cat", DEST + matches[0], binary=True)


def validate_report(extension, data):
    if extension == "csv":
        assert data.startswith(b"\xef\xbb\xbf")
        rows = list(csv.DictReader(io.StringIO(data.decode("utf-8-sig")), delimiter=";"))
        assert len(rows) == 1 and rows[0]["Описание"] == "Лента"
        assert rows[0]["Сумма (RUB)"] == "-2500,55"
        assert "Креветки" in rows[0]["Товары"] and "Мыло" in rows[0]["Товары"]
    elif extension == "xlsx":
        with zipfile.ZipFile(io.BytesIO(data)) as book:
            assert book.testzip() is None
            tabs = ET.fromstring(book.read("xl/workbook.xml")).find("{*}sheets")
            names = [e.get("name") for e in tabs]
            assert {"Операции", "Чеки", "Товары", "Сводка", "Счета", "Категории"} <= set(names)

            def sheet(name):
                idx = names.index(name) + 1
                return ET.fromstring(book.read(f"xl/worksheets/sheet{idx}.xml"))
            ledger = sheet("Операции")
            assert "Лента" in "".join(ledger.itertext())
            assert any(n.text == "-2500.55" for n in ledger.findall(".//{*}v"))
            lines = "".join(sheet("Товары").itertext())
            assert "Мыло" in lines and "Креветки" in lines
    elif extension == "pdf":
        assert data.startswith(b"%PDF-") and data.rstrip().endswith(b"%%EOF")
        raw = subprocess.check_output(["pdftotext", "-layout", "-", "-"], input=data)
        pdf = re.sub(r"\s+", "", raw.decode("utf-8"))
        for fact in ("Лента", "Креветки", "Мыло", "2500,55", "2000,25", "500,30"):
            assert fact in pdf, "Missing Cyrillic text or incorrect PDF total"
    else:
        assert extension == "json"
        report = json.loads(data)
        assert report["format"] == "shocknet.import" and report["version"] == 1
        assert len(report["operations"]) == 1
        payment = report["operations"][0]
        assert payment["merchant"] == "Лента" and payment["totalMinor"] == 250055
        assert payment["kind"] == "expense" and payment["accountId"] == "sf-card"
        assert {it["name"]: it["totalMinor"] for it in payment["items"]} == {
            "Креветки": 200025, "Мыло": 50030}
        assert "notes" not in payment and "gmailAccount" not in payment
    print(extension.upper() + " report verified, including Cyrillic and exact amounts", flush=True)


def check_export():
    synthetic_receipt()
    settings("Экспорт")
    find("Финансовый отчёт")
    screen("01-export")
    for ext in ("csv", "xlsx", "json", "pdf"):
        validate_report(ext, save_report(ext))
    screen("02-export-complete")


def within_app(nodes, label):
    return next((n for n in nodes if n.get("package") == PACKAGE and
                 n.get("clickable") == "true" and text(n) == label), None)


def import_csv():
    settings("Загрузить выписку")
    tap("Выбрать выписку")
    choose_file("statement.csv")
    find("Т-Банк")
    find("Карта")
    screen("01-mapping")
    tap("Предпросмотр")
    find("Выбрано 2")
    find("Зарплата")
    find("LENTA")
    screen("02-preview")
    tap("Добавить выбранные")
    find("Счета")
    fresh_start()
    tap("Операции")
    find("Зарплата")
    find("Лента")
    labels = [text(n) for n in tree().iter("node")]
    assert len([n for n in labels if "Зарплата" in n]) == 1, "Salary appears twice"
    assert len([n for n in labels if "Лента" in n or "LENTA" in n]) == 1, "Receipt doubled"
    joined = re.sub(r"\s+", "", " ".join(labels))
    assert "2500,55₽" in joined and "45000₽" in joined
    screen("03-after-import")


def check_bank_pdf():
    install_fixture("statement.pdf")
    for attempt in (1, 2):
        settings("Загрузить выписку")
        tap("Выбрать выписку")
        choose_file("statement.pdf")
        find("Т-Банк")
        find("Карта")
        tap("Предпросмотр")
        find("Выбрано 0")
        find("Пропущенные строки · 1")
        find("Лента")
        find("Возврат покупки")
        screen("pdf-review-" + str(attempt))
        assert not any("Конвертация" in text(n) for n in tree().iter("node"))
        tap("Выбрать все")
        find("Выбрано 2")
        tap("Добавить выбранные")
        find("Проверка операций")
        confirmation = re.sub(r"\s+", "", text(find("С предупреждениями 2")))
        for amount in ("Расход·1234,56₽", "Возврат·1200,01₽"):
            assert amount in confirmation, "Incorrect amount on the confirmation dialog"
        screen("pdf-confirm-" + str(attempt))
        if attempt == 1:
            tap("Отмена")
            find("Выбрано 2")
            tap("Добавить выбранные")
            find("Проверка операций")
        tap("Продолжить")
        find("Счета")
        fresh_start()
        tap("Операции")
        find("Лента")
        find("Возврат покупки")
        labels = [text(n) for n in tree().iter("node") if n.get("package") == PACKAGE]
        for seller, amount in (("Лента", "1234,56₽"), ("Возврат покупки", "1200,01₽")):
            visible = [re.sub(r"\s+", "", row) for row in labels if seller in row]
            assert len(visible) == 1 and amount in visible[0], "Statement row missing or duplicated"
        screen("pdf-history-" + str(attempt))
        tap("Главная")
    print("Confirmed PDF preview on Android, equal debit columns, refund, foreign row exclusion and idempotent re-import", flush=True)


def check_statement():
    today = datetime.now().strftime("%d.%m.%Y")
    header = ["Дата операции", "Дата платежа", "Номер карты", "Статус", "Сумма операции",
              "Валюта операции", "Сумма платежа", "Валюта платежа", "Кэшбэк", "Категория",
              "MCC", "Описание", "Номер операции"]
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "statement.csv"
        with path.open("w", encoding="utf-8-sig", newline="") as stream:
            out = csv.writer(stream, delimiter=";", quoting=csv.QUOTE_ALL)
            out.writerow(header)
            for clock, total, desc, identifier in [
                ("08:31:00", "-2500,55", "LENTA 003 MOSKVA", "Test01"),
                ("10:15:00", "45000,00", "Зарплата", "Test02"),
            ]:
                out.writerow([today + " " + clock, today, "*1245", "OK", total, "RUB",
                              total, "RUB", "", "", "", desc, identifier])
        target = DEST + path.name
        adb("push", str(path), target)
        shell("am", "broadcast", "-a", "android.intent.action.MEDIA_SCANNER_SCAN_FILE",
              "-d", "file://" + target)
    synthetic_receipt()
    import_csv()
    print("A T-Bank CSV added salary and matched the receipt without a second debit", flush=True)
    tap("Главная")
    import_csv()
    print("Re-import of the same statement did not duplicate either transaction", flush=True)
    tap("Чеки")
    tap("История импорта", exact=False)
    # Choose the original import row, not the later duplicate.
    entry = wait_for(lambda nodes: next((n for n in nodes
        if "Зарплата" in text(n) and "Учтено" in text(n)), None), "posted salary")
    touch(entry)
    tap("Отменить импорт выписки")
    find("Можно отменить только")
    touch(wait_for(lambda nodes: within_app(nodes, "Отменить импорт выписки"), "confirm undo"))
    find("Импорт отменён")
    fresh_start()
    tap("Операции")
    find("Лента")
    labels = [text(n) for n in tree().iter("node")]
    assert not any("Зарплата" in n for n in labels), "Undo should remove salary"
    assert len([n for n in labels if "Лента" in n]) == 1
    screen("04-after-undo")
    print("Undo removed the statement and retained the pre-existing itemized receipt", flush=True)


def check_transcript():
    # The emulator has no microphone or API key. Verify the consent boundary,
    # editable transcript and confirmation, without claiming Whisper coverage.
    tap("Голос")
    find("Голосовой ввод")
    # Some Flutter versions group the microphone and the panel description
    # into a single accessibility node. Match a whole line on the button.
    record = wait_for(lambda nodes: next((n for n in nodes
        if n.get("package") == PACKAGE and n.get("clickable") == "true"
        and n.get("class") == "android.widget.Button"
        and "Записать" in text(n).splitlines()), None), "record microphone button")
    touch(record)
    find("Выберите действующий ключ Groq")
    tap("Отмена")
    entry = wait_for(lambda nodes: next((n for n in nodes if n.get("package") == PACKAGE
        and n.get("class") == "android.widget.EditText"), None), "editable transcript")
    touch(entry)
    shell("input", "text", "Lenta%s1500,%sOzon%s2300,%sTaxi%s550")
    if "mInputShown=true" in shell("dumpsys", "input_method"):
        shell("input", "keyevent", "BACK")
    find("Проверить операции")
    tap("Проверить операции")
    find("Выбрано 3")
    find("Карта")
    screen("01-recognized")
    tap("Добавить выбранные")
    find("Сверьте суммы и счета")
    total = re.sub(r"\s", "", " ".join(text(n) for n in tree().iter("node")))
    assert "4350₽" in total
    screen("02-review")
    tap("Отмена")
    fresh_start()
    find("Задайте начальный баланс")
    print("Voice entry did not record without a key, cancellation left an empty ledger", flush=True)


def check_analytics():
    # Two distinct fiscal receipts. Only the shrimp line of the larger one is
    # attributable to this product. The detail link must return to the correct
    # receipt and show its whole amount, including the unrelated line.
    synthetic_receipt()
    share(json.dumps({"format": "shocknet.import", "version": 1, "operations": [{
        "merchant": "Магнит", "totalMinor": 221086, "receipt": True, "accountId": "sf-card",
        "date": datetime.now().strftime("%Y-%m-%dT09:30:00"),
        "fn": "0000000000000002", "fd": "18", "fp": "100202",
        "items": [
            {"name": "Креветки", "priceMinor": 221086, "totalMinor": 221086},
        ],
    }]}, separators=(",", ":"), ensure_ascii=False))
    find("Магнит")
    fresh_start()
    tap("Аналитика")
    find("Структура расходов")
    tap("Товары")
    product = find("Креветки")
    assert "4211,11₽" in re.sub(r"\s", "", text(product)), "Unrelated goods counted in product"
    screen("01-product")
    touch(product)
    find("Динамика цены")
    find("Изменение за период")
    labels = re.sub(r"\s", "", " ".join(text(n) for n in tree().iter("node")))
    for amount in ("2000,25₽", "2210,86₽", "+210,61₽"):
        assert amount in labels, "Price or difference is incorrect: " + amount
    screen("02-change")
    tap("Минимум")
    first = find("Открыть покупку")
    assert "Лента" in text(first), "Minimum must point to Lenta"
    assert "2000,25₽" in re.sub(r"\s", "", text(first))
    tap("Следующая цена")
    assert "Магнит" in text(find("Открыть покупку")), "Next price is for a different receipt"
    tap("Предыдущая цена")
    screen("03-selection")
    touch(find("Открыть покупку"))
    find("Детали чека")
    find("Лента")
    labels = re.sub(r"\s", "", " ".join(text(n) for n in tree().iter("node")))
    assert "2500,55₽" in labels, "Linked receipt must show its full amount"
    screen("04-receipt")
    print("Product totals, price difference, selection and linked whole receipt verified", flush=True)


def main():
    offline()
    start()
    find("Задайте начальный баланс")
    {"bank-pdf": check_bank_pdf, "statement": check_statement, "export": check_export, "voice": check_transcript,
     "analytics": check_analytics}[sys.argv[1]]()


if __name__ == "__main__":
    try:
        main()
    except Exception:
        screen("failure")
        raise
