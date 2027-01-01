"""Enter daily operations by hand and reconcile them in a clean, offline AOSP app."""

import re
import time

from emulator_files import fresh_start, wait_for
from emulator_smoke import (
    offline,
    PACKAGE, find, screen, shell, start, tap, tap_scrolled, text, touch, tree,
)


def dismiss_keyboard():
    time.sleep(0.6)
    if "mInputShown=true" in shell("dumpsys", "input_method"):
        shell("input", "keyevent", "BACK")
        time.sleep(0.8)


def fields():
    def editors(nodes):
        inputs = [n for n in nodes if n.get("class") == "android.widget.EditText"
                  and n.get("package") == PACKAGE]
        return inputs if len(inputs) >= 2 else None

    return wait_for(editors, "amount and description inputs")


def enter(field, value, replace=False):
    touch(field)
    if replace:
        # Some Android numeric keyboards ignore Ctrl+A. Clear both sides of
        # the cursor and read the actual field back before attempting to post.
        digits = len(field.get("text", ""))
        assert 0 < digits <= 20, "Expected a prefilled amount"
        shell("input", "keyevent", *(["KEYCODE_DEL"] * digits),
              *(["KEYCODE_FORWARD_DEL"] * digits))
    shell("input", "text", value)
    dismiss_keyboard()


def add(kind, amount, description):
    tap("Расход")
    find("Новая операция")
    dismiss_keyboard()
    if kind != "Расход":
        tap(kind)
    enter(fields()[0], amount)
    enter(fields()[1], description)
    if kind == "Перевод":
        source = text(find("Откуда"))
        target = "Карта" if "Наличные" in source else "Наличные"
        tap("Куда", exact=False)
        tap(target, exact=False)
    screen("entry-" + description)
    tap("Сохранить")
    find("Общий баланс")
    fresh_start()
    print("Manual entry persisted:", description, flush=True)


def check_balance(balance, expenses):
    find("Общий баланс")
    labels = re.sub(r"\s+", "", " ".join(
        text(n) for n in tree().iter("node") if n.get("package") == PACKAGE))
    for value in (balance, "48000", expenses):
        assert value + "₽" in labels, "Missing total " + value


def confirm(label):
    # The modal heading repeats the action label. Only press the button.
    choices = lambda nodes: next((node for node in nodes
        if node.get("package") == PACKAGE and node.get("clickable") == "true"
        and node.get("enabled") == "true" and text(node) == label), None)
    touch(wait_for(choices, label))


def link_existing_credit(after_refund):
    touch(find("120,13"))
    find("Детали операции")
    tap_scrolled("Отвязать возврат")
    find("Возврат останется отдельной операцией")
    confirm("Отвязать возврат")
    find("Связать с покупкой")
    fresh_start()
    check_balance(after_refund, "355,14")
    tap("Операции")
    touch(find("120,13"))
    tap_scrolled("Связать с покупкой")
    find("Исходная покупка")
    touch(find("475,27"))
    find("В отчётах возврат уменьшит расходы")
    tap("Отмена")
    # Cancelling must not consume the credit or dismiss the selection.
    find("Исходная покупка")
    touch(find("475,27"))
    find("В отчётах возврат уменьшит расходы")
    confirm("Связать с покупкой")
    find("Отвязать возврат")
    tap_scrolled("Исходная покупка")
    find("Связанные возвраты")
    screen("05-relinked")
    fresh_start()
    check_balance(after_refund, "355,14")
    tap("Операции")
    touch(find("120,13"))
    find("Отвязать возврат")
    print("Unlink, cancel, relink and restart preserved the original two amounts and balance", flush=True)


def set_openings():
    tap("Задайте начальный баланс", exact=False)
    find("Начальный баланс")
    dismiss_keyboard()
    enter(fields()[0], "1234,56")
    enter(fields()[1], "50.45")
    actual = [f.get("text", "").replace(",", ".") for f in fields()[:2]]
    assert actual == ["1234.56", "50.45"], "Opening amounts did not round-trip"
    screen("00-openings")
    tap("Сохранить")
    find("Общий баланс")
    wait_for(lambda nodes: next((n for n in nodes
        if n.get("package") == PACKAGE and "1285,01₽" in re.sub(r"\s+", "", text(n))), None),
        "opening balance")
    fresh_start()
    find("Общий баланс")
    labels = re.sub(r"\s+", "", " ".join(
        text(n) for n in tree().iter("node") if n.get("package") == PACKAGE))
    assert "1285,01₽" in labels, "Opening balances missing after restart"
    assert "Задайтеначальныйбаланс" not in labels
    print("Both decimal separators and two opening balances survived restart", flush=True)


def main():
    offline()
    start()
    find("Задайте начальный баланс")
    package = shell("dumpsys", "package", PACKAGE)
    code = re.search(r"versionCode=(\d+)", package)
    assert code, "Installed version code missing"
    with_openings = int(code.group(1)) >= 5
    if with_openings:
        set_openings()
    after_debit = "48809,74" if with_openings else "47524,73"
    after_refund = "48929,87" if with_openings else "47644,86"
    add("Доход", "48000", "Salary")
    add("Расход", "475.27", "Coffee")
    check_balance(after_debit, "475,27")
    add("Перевод", "2500", "Wallet")
    check_balance(after_debit, "475,27")
    screen("01-transfer")
    print("A transfer between two accounts changed neither spending nor total balance", flush=True)
    tap("Операции")
    find("Salary")
    find("Wallet")
    tap("Coffee", exact=False)
    find("Детали операции")
    tap_scrolled("Возврат")
    find("Максимальная сумма возврата")
    refund = fields()[0]
    assert refund.get("text") == "475,27", "Refund did not start at the full amount"
    enter(refund, "120.13", replace=True)
    assert fields()[0].get("text", "").replace(",", ".") == "120.13", "Refund amount was not replaced"
    screen("02-refund")
    tap("Сохранить")
    find("Детали операции")
    fresh_start()
    check_balance(after_refund, "355,14")
    screen("03-final")
    tap("Операции")
    find("Salary")
    find("Wallet")
    amounts = re.sub(r"\s+", "", " ".join(text(n) for n in tree().iter("node")))
    for amount in ("475,27₽", "120,13₽", "2500₽", "48000₽"):
        assert amount in amounts, "An original posting is missing"
    screen("04-postings")
    print("The partial refund reduced expenses and preserved both postings after restart", flush=True)
    if int(code.group(1)) >= 4:
        link_existing_credit(after_refund)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        screen("failure")
        raise
