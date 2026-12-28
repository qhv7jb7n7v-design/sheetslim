#!/usr/bin/env bash
# The core of the pane in Excel as a WebAssembly module (design 9.1, section 2; ADR-0016, ADR-0017):
#
#     Tools/build-wasm.sh OUT.wasm              the module xlcore, checked
#     Tools/build-wasm.sh OUT.wasm wasmtext     the check of its texts against Foundation (Tests/WasmText)
#
# Swift and its SDK for WebAssembly must be of the version below; SWIFT and SWIFT_SDK name others. The module of a
# release comes from Linux only: on a Mac swift-crypto takes in the whole Foundation, and the module is three times as large.
# WASM_SCRATCH: the build folder, `.build` by default. VENDOR_ARCHIVES: the folder with the official archives of libxml2
# and zlib, for a release: every file is compared with the one in them.
set -euo pipefail
out=${1:?usage: Tools/build-wasm.sh OUT.wasm [product]}
product=${2:-xlcore}
[[ "$out" == /* ]] || out="$PWD/$out"
cd "$(dirname "$0")/.."

swift=${SWIFT:-swift}
sdk=${SWIFT_SDK:-swift-6.4.4-RELEASE_wasm}
scratch=${WASM_SCRATCH:-.build}
limit=$((10 << 20)) # of the module under gzip
stack=$((8 << 20))   # as much as the main thread of a program has on macOS
memory=$((1 << 30))  # five times what the check of a sheet of 100 MB takes
mkdir -p "$scratch"
scratch=$(cd "$scratch" && pwd)
root=$PWD
export XLOPT_VENDORED_LIBS=1

# there is no libxml2 and no zlib in the SDK: what goes into the module is what lies here
python3 -I Tools/check-vendored.py ${VENDOR_ARCHIVES:+--archives "$VENDOR_ARCHIVES"}

# No name of a folder of this machine goes into the module: the longer one first, one may lie in the other.
# `--strip-all`: the names of functions and the debug information are most of the file and hold paths too.
maps=()
for pair in "$scratch=/build" "$root=/sheetslim"; do
    maps+=(-Xcc "-ffile-prefix-map=$pair" -Xcxx "-ffile-prefix-map=$pair" -Xswiftc -file-prefix-map -Xswiftc "$pair")
done
arguments=(
    build --swift-sdk "$sdk" --disable-automatic-resolution -c release --scratch-path "$scratch" "${maps[@]}"
    -Xlinker --strip-all
    # the stack first in the memory: a call too deep is an error at once
    -Xlinker --stack-first -Xlinker -z -Xlinker "stack-size=$stack" -Xlinker "--global-base=$stack"
    -Xlinker "--max-memory=$memory"
    --product "$product"
)
"$swift" "${arguments[@]}"
mkdir -p "$(dirname "$out")"
cp "$("$swift" "${arguments[@]}" --show-bin-path)/$product.wasm" "$out"
[[ "$product" == xlcore ]] || exit 0

python3 -I - "$out" "$limit" "$stack" "$memory" "$scratch" "$root" "$HOME" <<'PY'
import gzip, pathlib, sys

module = pathlib.Path(sys.argv[1]).read_bytes()
limit = int(sys.argv[2])
failed = []
packed = len(gzip.compress(module, 9))
print(f"xlcore.wasm: {len(module):,} bytes, {packed:,} under gzip, {limit:,} allowed")
if packed > limit:
    failed.append("the module is too large")


def number(at):
    value = shift = 0
    while True:
        byte = module[at]
        value |= (byte & 127) << shift
        at, shift = at + 1, shift + 7
        if byte < 128:
            return value, at


# the sections: memory (5), globals (6), of which the first is the top of the stack, and data (11)
sections, at = {}, 8
while at < len(module):
    kind, (size, start) = module[at], number(at + 1)
    sections[kind] = start
    at = start + size
stack, memory = int(sys.argv[3]), int(sys.argv[4])
_, at = number(sections[5])
has_limit, at = number(at)
_, at = number(at)
if not has_limit & 1 or number(at)[0] != memory >> 16:
    failed.append("the memory has not the limit it was given")
_, at = number(sections[6])
if module[at:at + 3] != b"\x7f\x01\x41" or number(at + 3)[0] != stack:
    failed.append("the stack is not the first thing in the memory, or not of the size it was given")
_, at = number(sections[11])
if module[at:at + 2] != b"\x00\x41" or number(at + 2)[0] < stack:
    failed.append("there is data below the top of the stack")
for folder in sys.argv[5:]:
    if len(folder) > 1 and folder.encode() in module:
        failed.append(f"the module names a folder of this machine: {folder}")
print("\n".join(failed) or "no folder of this machine in it")
sys.exit(1 if failed else 0)
PY
