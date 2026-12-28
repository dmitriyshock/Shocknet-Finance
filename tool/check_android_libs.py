"""Check the release ABIs and ELF load alignment without executing any library.

zipalign checks *where a file starts in the APK*. The loader also requires each
64-bit shared object to support 16 KiB pages within the file.
"""

import struct
import sys
import zipfile


# ELF class, e_machine, minimum page size
ABIS = {"arm64-v8a": (2, 183, 16384), "x86_64": (2, 62, 16384), "armeabi-v7a": (1, 40, 4096)}
REQUIRED = {"libapp.so", "libflutter.so", "libsqlite3.so", "libtesseract.so"}


def check_library(header, abi):
    kind, machine, page = ABIS[abi]
    wide = kind == 2
    word = "<Q" if wide else "<I"
    if (len(header) < 64 or header[:7] != b"\x7fELF" + bytes([kind, 1, 1])
            or struct.unpack_from("<HH", header, 16) != (3, machine)):
        raise ValueError("Unexpected shared object type or architecture")
    offset, = struct.unpack_from(word, header, 32 if wide else 28)
    stride, count = struct.unpack_from("<HH", header, 54 if wide else 42)
    if stride != (56 if wide else 32) or offset + stride * count > len(header):
        raise ValueError("Missing or incomplete program headers")
    loads = 0
    for pos in range(offset, offset + stride * count, stride):
        if struct.unpack_from("<I", header, pos)[0] != 1:  # PT_LOAD
            continue
        loads += 1
        file_offset, address = struct.unpack_from("<QQ" if wide else "<II", header, pos + (8 if wide else 4))
        alignment, = struct.unpack_from(word, header, pos + (48 if wide else 28))
        if alignment < page or alignment & (alignment - 1) or (file_offset - address) % page:
            raise ValueError(f"PT_LOAD incompatible with {page}-byte pages")
    if not loads:
        raise ValueError("Missing PT_LOAD segments")


def verify(apk):
    included = {abi: set() for abi in ABIS}
    with zipfile.ZipFile(apk) as package:
        for record in package.infolist():
            name = record.filename
            if not name.startswith("lib/") or not name.endswith(".so"):
                continue
            _, abi, lib = name.split("/")
            if abi not in ABIS or lib in included[abi]:
                raise ValueError("Unexpected or duplicate Android library")
            with package.open(record) as source:
                try:
                    check_library(source.read(65536), abi)
                except ValueError as error:
                    raise ValueError(f"{name}: {error}") from error
            included[abi].add(lib)
    for abi, libraries in included.items():
        if not REQUIRED.issubset(libraries):
            raise ValueError(f"{abi}: missing {sorted(REQUIRED - libraries)}")
        print(f"{abi}: {len(libraries)} libraries verified for {ABIS[abi][2]}-byte pages")


if __name__ == "__main__":
    verify(sys.argv[1])
