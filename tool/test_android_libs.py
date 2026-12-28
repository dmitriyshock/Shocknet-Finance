"""Small synthetic headers for the APK page-size guard."""

import io
import struct
import unittest
import zipfile

from check_android_libs import ABIS, REQUIRED, check_library, verify


def header(abi="arm64-v8a", *, alignment=16384, address=16384, load=1):
    kind, machine, _ = ABIS[abi]
    wide = kind == 2
    data = bytearray(120)
    data[:7] = b"\x7fELF" + bytes([kind, 1, 1])
    struct.pack_into("<HH", data, 16, 3, machine)
    struct.pack_into("<I", data, 32 if wide else 28, 64)
    struct.pack_into("<HH", data, 54 if wide else 42, 56 if wide else 32, 1)
    struct.pack_into("<I", data, 64, load)
    struct.pack_into("<I", data, 80 if wide else 72, address)
    struct.pack_into("<I", data, 112 if wide else 92, alignment)
    return data


class NativeLibraryChecks(unittest.TestCase):
    def test_alignment_depends_on_abi(self):
        for abi, (_, _, limit) in ABIS.items():
            check_library(header(abi, alignment=limit), abi)
            with self.assertRaisesRegex(ValueError, "PT_LOAD incompatible"):
                check_library(header(abi, alignment=limit // 2), abi)

    def test_header_validation(self):
        for bad in [header()[:90], header("x86_64"), header(load=2), header(address=4096),
                    header(alignment=20000), bytes(120)]:
            with self.assertRaises(ValueError):
                check_library(bad, "arm64-v8a")

    def test_missing_abi(self):
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, "w") as archive:
            for lib in REQUIRED:
                archive.writestr("lib/arm64-v8a/" + lib, header())
        with self.assertRaisesRegex(ValueError, "x86_64: missing"):
            verify(buffer)
