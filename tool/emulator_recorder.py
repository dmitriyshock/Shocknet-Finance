"""Exercise the actual MediaRecorder on a silent AOSP emulator. No audio leaves it."""
import re
import time

from emulator_files import wait_for
from emulator_smoke import find, offline, screen, shell, touch
from emulator_worker import COMPONENT, PACKAGE, wait_for_marker


def launch():
    shell("am", "start", "-W", "-n", COMPONENT)
    wait_for_marker("PROBE_READY", 50)


def advance(current, expected):
    touch(find(current, exact=True))
    wait_for_marker(expected, 45)


def cache_count(wanted):
    # Only the list of temporary filenames is inspected on the disposable
    # debug package. No audio is read, uploaded, copied or printed by adb.
    for _ in range(10):
        entries = shell("run-as", PACKAGE, "ls", "-1", "cache").splitlines()
        count = sum(bool(re.fullmatch(r"voice-.+\.m4a", name)) for name in entries)
        if count == wanted:
            return
        time.sleep(0.5)
    raise RuntimeError("Unexpected temporary recording count")


def main():
    offline()
    launch()
    touch(find("PROBE_READY", exact=True))
    deny = wait_for(lambda nodes: next((n for n in nodes
        if n.get("package", "").endswith("permissioncontroller")
        and n.get("resource-id", "").endswith("/permission_deny_button")), None),
        "system microphone consent")
    touch(deny)
    wait_for_marker("PROBE_DENIED", 40)
    cache_count(0)
    print("System permission denial created no audio file", flush=True)
    shell("am", "force-stop", PACKAGE)
    shell("pm", "grant", PACKAGE, "android.permission.RECORD_AUDIO")
    launch()
    advance("PROBE_READY", "PROBE_RECORDING")
    cache_count(1)
    time.sleep(3)
    advance("PROBE_RECORDING", "PROBE_VALID_M4A")
    cache_count(0)
    screen("01-encoded")
    print("Android produced an AAC/M4A recording and deleted the file after stop", flush=True)
    advance("PROBE_VALID_M4A", "PROBE_DISCARD")
    cache_count(1)
    advance("PROBE_DISCARD", "PROBE_CANCELLED")
    cache_count(0)
    print("Explicit cancellation deleted the file", flush=True)
    advance("PROBE_CANCELLED", "PROBE_BACKGROUND")
    cache_count(1)
    shell("input", "keyevent", "KEYCODE_HOME")
    cache_count(0)
    print("Activity.onStop deleted an in-progress recording", flush=True)
    shell("am", "force-stop", PACKAGE)
    launch()
    advance("PROBE_READY", "PROBE_RECORDING")
    cache_count(1)
    shell("am", "force-stop", PACKAGE)
    launch()
    cache_count(0)
    print("Cold restart after process death left no cached audio", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        screen("failure")
        raise
