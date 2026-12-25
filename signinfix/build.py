#!/usr/bin/env python3
"""Add SignInFix.dylib to an official LiveContainer+SideStore IPA.

usage: build.py official.ipa SignInFix.dylib out.ipa

The only change to existing files is one extra load command in SideStore's binary.
"""
import pathlib
import shutil
import struct
import subprocess
import sys
import tempfile

FRAMEWORK = "Payload/LiveContainer.app/Frameworks/SideStoreApp.framework"
LOAD_PATH = b"@loader_path/SignInFix.dylib"
MH_MAGIC_64, LC_SEGMENT_64, LC_LOAD_DYLIB = 0xFEEDFACF, 0x19, 0xC


def add_load_command(data: bytearray) -> None:
    magic, _, _, _, ncmds, size, _, _ = struct.unpack_from("<IiiIIIII", data, 0)
    if magic != MH_MAGIC_64:
        sys.exit("SideStore's binary is not a thin 64-bit Mach-O; upstream changed its layout")
    offset, first_section = 32, len(data)
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, offset)
        if cmd == LC_SEGMENT_64:
            for i in range(struct.unpack_from("<I", data, offset + 64)[0]):
                file_offset = struct.unpack_from("<I", data, offset + 72 + 80 * i + 48)[0]
                if file_offset:
                    first_section = min(first_section, file_offset)
        offset += cmdsize
    name = LOAD_PATH + b"\0" * (8 - len(LOAD_PATH) % 8)
    command = struct.pack("<IIIIII", LC_LOAD_DYLIB, 24 + len(name), 24, 0, 0, 0) + name
    end = 32 + size
    if end + len(command) > first_section or any(data[end : end + len(command)]):
        sys.exit("no room for another load command")
    data[end : end + len(command)] = command
    struct.pack_into("<II", data, 16, ncmds + 1, size + len(command))


def main() -> None:
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    source, dylib, output = (pathlib.Path(a).resolve() for a in sys.argv[1:4])
    with tempfile.TemporaryDirectory() as temp:
        subprocess.run(["unzip", "-q", str(source), "-d", temp], check=True)
        framework = pathlib.Path(temp) / FRAMEWORK
        binary = framework / "SideStore"
        if not binary.is_file():
            sys.exit(f"{FRAMEWORK}/SideStore not found; upstream changed its layout")
        data = bytearray(binary.read_bytes())
        if LOAD_PATH in data:
            sys.exit("this IPA is already patched")
        add_load_command(data)
        binary.write_bytes(data)
        shutil.copy(dylib, framework / "SignInFix.dylib")
        output.unlink(missing_ok=True)
        subprocess.run(["zip", "-qry", str(output), "Payload"], cwd=temp, check=True)
    subprocess.run(["unzip", "-tq", str(output)], check=True)


if __name__ == "__main__":
    main()
