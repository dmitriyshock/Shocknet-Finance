"""Use ACTION_IMAGE_CAPTURE on an offline AVD. Its only camera input is a fixture."""
import os
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

from emulator_files import fresh_start, wait_for
from emulator_smoke import (
    PACKAGE, dismiss_launcher_dialog, find, offline, screen, shell, start, tap,
    text, touch, tree,
)


def button(nodes, ids, labels):
    return next((n for n in nodes if n.get("enabled") == "true"
                 and (n.get("resource-id", "").split("/")[-1] in ids
                      or text(n).lower() in labels)), None)


def system_camera():
    component = shell("cmd", "package", "resolve-activity", "--brief",
                      "-a", "android.media.action.IMAGE_CAPTURE").splitlines()[-1]
    app = component.split("/")[0]
    if app not in {"com.android.camera2", "com.android.camera", "com.android.cameraextensions"}:
        raise RuntimeError("The AOSP system camera is not available on this image")
    return app


def prepare(camera):
    for _ in range(14):
        try:
            nodes = list(tree().iter("node"))
        except (ET.ParseError, subprocess.SubprocessError):
            time.sleep(1)
            continue
        if dismiss_launcher_dialog(nodes):
            continue
        dialog = [n for n in nodes if n.get("package", "").endswith("permissioncontroller")]
        if dialog:
            words = " ".join(text(n).lower() for n in dialog)
            allow = "take pictures" in words and "camera" in words
            name = "permission_allow_foreground_only_button" if allow else "permission_deny_button"
            option = button(dialog, {name}, set())
            if option is None:
                raise RuntimeError("Unknown camera permission prompt")
            touch(option)
            continue
        visible = [n for n in nodes if n.get("package") == camera]
        words = " ".join(text(n).lower() for n in visible)
        if "location" in words:
            checkbox = next((n for n in visible if n.get("checkable") == "true" and
                             n.get("checked") == "true"), None)
            if checkbox is not None:
                touch(checkbox)
                continue
            next_step = button(visible, set(), {"next", "no thanks", "skip"})
            if next_step is not None:
                touch(next_step)
                continue
        shutter = button(visible, {"shutter_button", "shutter_button_background"},
                         {"shutter", "shutter button", "take photo", "take picture"})
        if shutter is not None:
            return shutter
        time.sleep(1)
    raise RuntimeError("System camera shutter not found")


def check(suite):
    if (os.getenv("GITHUB_ACTIONS") != "true" or
            os.getenv("RUNNER_ENVIRONMENT") != "github-hosted" or
            shell("getprop", "ro.kernel.qemu") != "1" or suite not in {"camera", "camera-qr", "camera-crop"}):
        raise RuntimeError("Only a new GitHub-hosted AOSP emulator with synthetic input is supported")
    offline()
    camera = system_camera()
    qr = suite != "camera"
    label = "Сканировать QR чека" if qr else "Сфотографировать чек"
    start()
    find("Задайте начальный баланс")
    tap("Чек")
    tap(label, exact=False)
    prepare(camera)
    shell("input", "keyevent", "BACK")
    find("Задайте начальный баланс")
    print("Cancelling the capture returned without a posting", flush=True)
    tap("Чек")
    tap(label, exact=False)
    capture = prepare(camera)
    screen("01-camera")
    touch(capture)
    done = wait_for(lambda nodes: button([n for n in nodes if n.get("package") == camera],
                    {"done_button", "review_done", "done"}, {"done", "ok", "confirm"}),
                    "confirm picture in stock Camera", 30)
    screen("02-captured")
    touch(done)
    state = wait_for(lambda nodes: next((n for n in nodes if n.get("package") == PACKAGE
                     and text(n) in ("Детали чека", "Не удалось уверенно распознать чек")),
                    None), "camera receipt preview", 90)
    if suite == "camera-crop":
        assert text(state) == "Не удалось уверенно распознать чек", "Cropped code was accepted"
        screen("03-needs-review")
        tap("Отмена")
        find("Задайте начальный баланс")
        fresh_start()
        find("Задайте начальный баланс")
        print("Incomplete QR prompted review and posted nothing", flush=True)
        return
    assert text(state) == "Детали чека", "Offline camera recognition failed"
    labels = " ".join(text(node) for node in tree().iter("node"))
    assert ("705,30" if qr else "348,10") in labels, "The camera amount differs from the fixture"
    assert ("Кассовый чек" if qr else "Пятёрочка") in labels, "Unexpected receipt seller"
    screen("03-preview")
    shell("input", "keyevent", "BACK")
    find("Задайте начальный баланс")
    fresh_start()
    find("Задайте начальный баланс")
    print("AOSP image capture, file provider and offline recognition passed for " + suite, flush=True)


if __name__ == "__main__":
    try:
        check(sys.argv[1])
    except Exception:
        screen("failure")
        raise
