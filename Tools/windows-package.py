#!/usr/bin/env python3
"""Puts a program of Windows into a folder together with every DLL it asks for and Windows itself does not have.

    python -I Tools/windows-package.py <program.exe> <new folder>

What a program needs is read from its import tables, and from those of the DLLs it brings. DLLs are looked for in PATH,
where the runtime of Swift is, and in the redistributable folder of Visual Studio. FILES.txt tells the sizes.
"""
import os
import pathlib
import shutil
import struct
import sys

# Visual C++: a clean Windows does not have it, a machine that builds does, in System32
VISUAL_C = ("msvcp", "vcruntime", "concrt", "vccorlib")


def imports(path):
    """The DLLs in the import table and in the table of delayed imports."""
    data = path.read_bytes()
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[pe:pe + 4] != b"PE\0\0":
        raise SystemExit(f"{path}: no PE file")
    count, optional_size = struct.unpack_from("<H", data, pe + 6)[0], struct.unpack_from("<H", data, pe + 20)[0]
    optional = pe + 24
    if struct.unpack_from("<H", data, optional)[0] != 0x20B:
        raise SystemExit(f"{path}: not 64-bit")
    sections = []
    for index in range(count):
        size, address, raw_size, raw = struct.unpack_from("<IIII", data, optional + optional_size + index * 40 + 8)
        sections.append((address, max(size, raw_size), raw))

    def offset(address):
        for start, size, raw in sections:
            if start <= address < start + size:
                return address - start + raw
        raise SystemExit(f"{path}: a table outside of every section")

    found = []
    for directory, step, name_at in ((1, 20, 12), (13, 32, 4)):
        table = struct.unpack_from("<I", data, optional + 112 + directory * 8)[0]
        while table:
            name = struct.unpack_from("<I", data, offset(table) + name_at)[0]
            if not name:
                break
            start = offset(name)
            found.append(data[start:data.index(b"\0", start)].decode("ascii"))
            table += step
    return found


def main():
    program, folder = map(pathlib.Path, sys.argv[1:])
    system = pathlib.Path(os.environ["SystemRoot"]) / "System32"
    places = [pathlib.Path(one) for one in os.environ["PATH"].split(os.pathsep) if one]
    places = [one for one in places if system not in (one, *one.parents)]
    studio = [one / "Microsoft Visual Studio" for one in map(pathlib.Path, (os.environ["ProgramFiles"], os.environ["ProgramFiles(x86)"]))]
    redistributable = sorted(
        one for root in studio for one in root.glob("*/*/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT") if one.is_dir())
    folder.mkdir(parents=True)
    shutil.copy2(program, folder)
    waiting, seen, of_windows = [program], set(), set()
    while waiting:
        for name in imports(waiting.pop()):
            if name.lower() in seen:
                continue
            seen.add(name.lower())
            visual_c = name.lower().startswith(VISUAL_C)
            # Windows 10 has its own first: a folder in PATH may hold copies of them, meant for older systems
            of_system = name.lower().startswith(("api-ms-", "ext-ms-")) or (system / name).is_file()
            if of_system and not visual_c:
                of_windows.add(name)
                continue
            found = next((one / name for one in (redistributable[::-1] if visual_c else places) if (one / name).is_file()), None)
            if found:
                shutil.copy2(found, folder / name)
                waiting.append(found)
            else:
                raise SystemExit(f"{name}: not found")
    files = sorted(folder.iterdir(), key=lambda one: -one.stat().st_size)
    lines = [f"{one.stat().st_size:>12,}  {one.name}" for one in files]
    lines.append(f"{sum(one.stat().st_size for one in files):>12,}  in all")
    lines.append("of Windows itself: " + ", ".join(sorted(of_windows, key=str.lower)))
    (folder / "FILES.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
