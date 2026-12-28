#!/usr/bin/env python3
"""The C sources of libxml2 and zlib in this repository are those of the official archives (ADR-0017).

Tools/check-vendored.py                   every file has the sum its VERSION names, and no other file is there; the folder
                                          as a whole, our own files and VERSION too, has the sum of PINNED below
Tools/check-vendored.py --archives DIR    the archives in DIR have the sums of VERSION, every file is the one in them
Tools/check-vendored.py --take DIR        takes the files out of the archives and writes their sums into VERSION

An update: put the new archives into DIR, correct `version`, `source` and `sha256` in both VERSION files, --take DIR,
and the sums it prints into PINNED: a changed library is a change of this script too, in plain sight of a review.
libdeflate (ADR-0002) has no list of files here: only its folder is pinned, after the comparison of docs/licensing.md.
Then `git add -f Sources/CXMLVendored`: .gitignore hides every folder named "private", and libxml2 has one.
Nothing is downloaded and nothing of an archive is run. Runs as `python3 -I`.
"""

import argparse
import hashlib
import pathlib
import re
import sys
import tarfile

SOURCES = pathlib.Path(__file__).resolve().parent.parent / "Sources"

# SHA-256 of `<SHA-256>  <path>` of every file in the folder, in the order of the paths.
PINNED = {
    "CXMLVendored": "c9d8b29210179d3fd6fc4e7e38590d9c116effed76b11781d4269fbe92d85ee7",
    "CZlibVendored": "0d75d1f570baffa74f7c4637b0028aa13852f943a0aa6e267586b4a85d6f5aac",
    "CLibdeflate": "1c80e2444456daa43a7e2c96ad96d484ce8e599f887567b6165df0447278b2c1",
}

# What the vendored libxml2 can do: the value of every @WITH_…@ of include/libxml/xmlversion.h.in.
XML_ON = {"PUSH", "ISO8859X"}
XML_THREADS = "!defined(__wasi__)"
XML_OFF = {
    "C14N", "CATALOG", "DEBUG", "HTML", "HTTP", "ICONV", "ICU", "MODULES", "OUTPUT", "PATTERN", "READER", "REGEXPS",
    "RELAXNG", "SAX1", "SCHEMAS", "SCHEMATRON", "THREAD_ALLOC", "VALID", "WRITER", "XINCLUDE", "XPATH", "XPTR", "ZLIB",
}

XML_C = (
    "SAX2 buf chvalid dict encoding entities error globals hash list parser parserInternals threads tree uri valid "
    "xmlIO xmlmemory xmlstring"
).split()
XML_PRIVATE = "buf cata dict enc entities error globals html io memory parser regexp save string threads tree xpath".split()
# Headers of parts that are switched off are here too when a source includes them whatever the settings.
XML_PUBLIC = (
    "HTMLparser HTMLtree SAX2 chvalid dict encoding entities hash list parser parserInternals threads tree uri valid "
    "xmlIO xmlautomata xmlerror xmlexports xmlmemory xmlregexp xmlsave xmlstring xpath"
).split()
# Included only under a setting that is off. Any other header that is missing would come from the system instead,
# of another version of libxml2, and nothing would say so.
XML_NOT_INCLUDED = {"catalog", "relaxng", "xinclude", "xmlschemastypes"}
ZLIB_C = "adler32 crc32 deflate inffast inflate inftrees trees zutil".split()
ZLIB_H = "crc32 deflate gzguts inffast inffixed inflate inftrees trees zutil".split()


def xml_version_header(template: bytes, version: str) -> bytes:
    """What configure makes of the template: our settings instead of its answers."""
    major, minor, micro = (int(number) for number in version.split("."))
    values = {
        "VERSION": version,
        "LIBXML_VERSION_NUMBER": str(major * 10000 + minor * 100 + micro),
        "LIBXML_VERSION_EXTRA": "",
        "MODULE_EXTENSION": "",
        "WITH_THREADS": XML_THREADS,
    }
    values |= {f"WITH_{name}": "1" for name in XML_ON} | {f"WITH_{name}": "0" for name in XML_OFF}
    # a setting this file does not know, in a new version, stops here with a KeyError
    return re.sub(r"@(\w+)@", lambda found: values[found[1]], template.decode()).encode()


class Library:
    def __init__(self, folder: str, archive: str, files: dict[str, str], own: set[str], made: dict | None = None):
        self.root = SOURCES / folder
        self.archive = archive
        self.files = files  # path here: path in the archive
        self.own = own  # written for this repository
        self.made = made or {}  # path here: (path in the archive, function of its bytes and the version)

    def record(self) -> tuple[dict[str, str], dict[str, str]]:
        """The fields of VERSION and the sums of the files it lists."""
        head, _, listed = (self.root / "VERSION").read_text().partition("\nfiles:\n")
        fields = dict(line.split(": ", 1) for line in head.splitlines() if ": " in line)
        sums = {}
        for line in listed.splitlines():
            total, path = line.split("  ", 1)
            sums[path] = total
        return fields, sums

    def taken(self, folder: pathlib.Path) -> dict[str, bytes]:
        """Every file as the archive has it. The sum of the archive is compared before it is opened."""
        fields, _ = self.record()
        version = fields["version"]
        archive = folder / f"{self.archive}-{version}.tar.xz"
        found = hashlib.sha256(archive.read_bytes()).hexdigest()
        if found != fields["sha256"]:
            sys.exit(f"{archive.name}: SHA-256 {found}, VERSION says {fields['sha256']}")
        with tarfile.open(archive) as tar:
            def read(path: str) -> bytes:
                stream = tar.extractfile(f"{self.archive}-{version}/{path}")
                if stream is None:
                    sys.exit(f"{archive.name}: {path} is not a file")
                return stream.read()

            contents = {here: read(there) for here, there in self.files.items()}
            contents |= {here: make(read(there), version) for here, (there, make) in self.made.items()}
        return contents

    def take(self, folder: pathlib.Path) -> None:
        contents = self.taken(folder)
        for path, data in contents.items():
            target = self.root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        head = (self.root / "VERSION").read_text().partition("\nfiles:\n")[0].rstrip("\n")
        lines = [f"{hashlib.sha256(contents[path]).hexdigest()}  {path}" for path in sorted(contents)]
        (self.root / "VERSION").write_text(head + "\nfiles:\n" + "\n".join(lines) + "\n")

    def problems(self, folder: pathlib.Path | None) -> list[str]:
        _, sums = self.record()
        expected = set(self.files) | set(self.made)
        present = {str(path.relative_to(self.root)) for path in self.root.rglob("*") if path.is_file()}
        found = [f"{path}: not in VERSION" for path in sorted(expected - set(sums))]
        found += [f"{path}: in VERSION, but this script does not know it" for path in sorted(set(sums) - expected)]
        found += [f"{path}: missing" for path in sorted((expected | self.own) - present)]
        found += [f"{path}: neither of the archive nor ours" for path in sorted(present - expected - self.own)]
        contents = self.taken(folder) if folder else None
        for path in sorted(expected & present & set(sums)):
            data = (self.root / path).read_bytes()
            if hashlib.sha256(data).hexdigest() != sums[path]:
                found.append(f"{path}: changed, its sum is not the one in VERSION")
            if contents is not None and contents[path] != data:
                found.append(f"{path}: differs from the archive")
        for path in sorted(present):
            for name in re.findall(r"#\s*include\s*[<\"]libxml/(\w+)\.h", (self.root / path).read_text()):
                if f"include/libxml/{name}.h" not in present and name not in XML_NOT_INCLUDED:
                    found.append(f"{path}: includes libxml/{name}.h, which is not here")
        return [f"{self.root.name}/{problem}" for problem in found]


LIBRARIES = [
    Library(
        "CXMLVendored", "libxml2",
        files={"Copyright": "Copyright", "src/libxml.h": "libxml.h"}
        | {f"src/{name}.c": f"{name}.c" for name in XML_C}
        | {f"src/codegen/{name}.inc": f"codegen/{name}.inc" for name in ("charset", "escape", "ranges")}
        | {f"src/include/private/{name}.h": f"include/private/{name}.h" for name in XML_PRIVATE}
        | {f"include/libxml/{name}.h": f"include/libxml/{name}.h" for name in XML_PUBLIC},
        own={"VERSION", "config/config.h", "include/module.modulemap", "include/shim.h"},
        made={"include/libxml/xmlversion.h": ("include/libxml/xmlversion.h.in", xml_version_header)}),
    Library(
        "CZlibVendored", "zlib",
        files={"LICENSE": "LICENSE", "include/zlib.h": "zlib.h", "include/zconf.h": "zconf.h"}
        | {f"src/{name}.c": f"{name}.c" for name in ZLIB_C}
        | {f"src/{name}.h": f"{name}.h" for name in ZLIB_H},
        own={"VERSION", "include/module.modulemap", "include/shim.h"}),
]


def folder_sum(root: pathlib.Path) -> str:
    files = sorted(str(path.relative_to(root)) for path in root.rglob("*") if path.is_file() or path.is_symlink())
    lines = [f"{hashlib.sha256((root / path).read_bytes()).hexdigest()}  {path}\n" for path in files]
    return hashlib.sha256("".join(lines).encode()).hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--archives", type=pathlib.Path, metavar="DIR")
    action.add_argument("--take", type=pathlib.Path, metavar="DIR")
    options = parser.parse_args()
    if options.take:
        for library in LIBRARIES:
            library.take(options.take)
    folder = options.take or options.archives
    problems = [problem for library in LIBRARIES for problem in library.problems(folder)]
    for name, pinned in PINNED.items():
        found = folder_sum(SOURCES / name)
        if options.take:
            print(f'    "{name}": "{found}",')
        elif found != pinned:
            problems.append(f"{name}: the folder has the sum {found}, not the one of PINNED")
    if problems:
        sys.exit("\n".join(problems))
    for library in LIBRARIES:
        fields, sums = library.record()
        against = "the archive and VERSION" if folder else "VERSION"
        print(f"{library.root.name}: {library.archive} {fields['version']}, {len(sums)} files as in {against}")


if __name__ == "__main__":
    main()
