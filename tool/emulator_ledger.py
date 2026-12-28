"""Enter daily operations by hand and reconcile them in a clean, offline AOSP app."""

import re
import time

from emulator_files import fresh_start, wait_for
from emulator_smoke import (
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


def main():
    if shell("getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("Only a clean Android emulator is supported")
    shell("svc", "wifi", "disable")
    shell("svc", "data", "disable")
    start()
    find("Задайте начальный баланс")
    add("Доход", "48000", "Salary")
    add("Расход", "475.27", "Coffee")
    check_balance("47524,73", "475,27")
    add("Перевод", "2500", "Wallet")
    check_balance("47524,73", "475,27")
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
    check_balance("47644,86", "355,14")
    screen("03-final")
    tap("Операции")
    find("Salary")
    find("Wallet")
    amounts = re.sub(r"\s+", "", " ".join(text(n) for n in tree().iter("node")))
    for amount in ("475,27₽", "120,13₽", "2500₽", "48000₽"):
        assert amount in amounts, "An original posting is missing"
    screen("04-postings")
    print("The partial refund reduced expenses and preserved both postings after restart", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        screen("failure")
        raise
