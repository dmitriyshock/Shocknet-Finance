"""Run real Android WorkManager jobs on a fresh, isolated AOSP runner."""

import subprocess
import time
import xml.etree.ElementTree as ET

from emulator_smoke import dismiss_launcher_dialog, screen, shell, tree, text

PACKAGE = "com.shocknight.finance.debug"
COMPONENT = PACKAGE + "/com.shocknight.finance.MainActivity"


def wait_for_marker(expected, seconds):
    deadline = time.monotonic() + seconds
    previous = None
    while time.monotonic() < deadline:
        try:
            nodes = list(tree().iter("node"))
            if dismiss_launcher_dialog(nodes):
                continue
            markers = {text(n) for n in nodes
                       if n.get("package") == PACKAGE and text(n).startswith("PROBE_")}
        except (ET.ParseError, subprocess.SubprocessError):
            markers = set()
        if previous != markers:
            print("Probe status:", sorted(markers), flush=True)
            previous = markers
        if expected in markers:
            return
        if any(m.endswith(("_ERROR", "_FAILED", "_TIMEOUT")) for m in markers):
            raise RuntimeError("Scheduled checks failed")
        time.sleep(4)
    raise RuntimeError("Did not observe " + expected)


def main():
    if shell("getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("Only a disposable Android emulator is supported")
    shell("svc", "power", "stayon", "true")
    shell("am", "start", "-W", "-n", COMPONENT)
    wait_for_marker("PROBE_SCHEDULED", 120)
    screen("01-scheduled")
    print("Gmail and Drive schedules created. A third schedule was cancelled.", flush=True)
    # A force-stop would suppress Android jobs. Dismiss the activity and let
    # ActivityManager remove the cached application process instead.
    shell("input", "keyevent", "KEYCODE_HOME")
    time.sleep(8)
    shell("am", "kill", "--user", "0", PACKAGE)
    time.sleep(4)
    if PACKAGE in shell("ps", "-A").split():
        raise RuntimeError("The original debug application process is still alive")
    print("Application process ended. Waiting for the real 15/17 minute intervals.", flush=True)
    # Leave the selected network constraint intact. No Google account, OAuth
    # tokens, API key or real payment is present, and no mail API is invoked.
    for minute in range(1, 20):
        time.sleep(60)
        if minute % 5 == 0:
            print("Elapsed minutes:", minute, flush=True)
    shell("am", "start", "-W", "-n", COMPONENT)
    wait_for_marker("PROBE_CONFIRMED", 570)
    screen("02-confirmed")
    print("Both headless engines persisted reauthorization, left data untouched and "
          "released the lease. The cancelled job did not run.", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        screen("failure")
        raise
