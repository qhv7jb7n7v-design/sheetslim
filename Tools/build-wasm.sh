#!/usr/bin/env bash
# The core of the pane in Excel as a WebAssembly module (design 9.1, section 2; ADR-0016, ADR-0017):
#
#     Tools/build-wasm.sh OUT.wasm              the module xlcore, checked
#     Tools/build-wasm.sh OUT.wasm wasmtext     the check of its texts against Foundation (Tests/WasmText)
#
# Swift and its SDK for WebAssembly must be of the version below; SWIFT and SWIFT_SDK name others. The module of a
# release comes from Linux only: on a Mac swift-crypto takes in the whole Foundation, and the module is three times as large.
# WASM_SCRATCH: the build folder, `.build` by default.
set -euo pipefail
out=${1:?usage: Tools/build-wasm.sh OUT.wasm [product]}
product=${2:-xlcore}
[[ "$out" == /* ]] || out="$PWD/$out"
cd "$(dirname "$0")/.."

swift=${SWIFT:-swift}
sdk=${SWIFT_SDK:-swift-6.4.4-RELEASE_wasm}
scratch=${WASM_SCRATCH:-.build}
limit=$((10 << 20)) # of the module under gzip
mkdir -p "$scratch"
scratch=$(cd "$scratch" && pwd)
root=$PWD
export XLOPT_VENDORED_LIBS=1

# No name of a folder of this machine goes into the module: the longer one first, one may lie in the other.
# `--strip-all`: the names of functions and the debug information are most of the file and hold paths too.
maps=()
for pair in "$scratch=/build" "$root=/sheetslim"; do
    maps+=(-Xcc "-ffile-prefix-map=$pair" -Xcxx "-ffile-prefix-map=$pair" -Xswiftc -file-prefix-map -Xswiftc "$pair")
done
arguments=(
    build --swift-sdk "$sdk" --disable-automatic-resolution -c release --scratch-path "$scratch" "${maps[@]}"
    -Xlinker --strip-all --product "$product"
)
"$swift" "${arguments[@]}"
mkdir -p "$(dirname "$out")"
cp "$("$swift" "${arguments[@]}" --show-bin-path)/$product.wasm" "$out"
[[ "$product" == xlcore ]] || exit 0

# there is no libxml2 and no zlib in the SDK: what is in the module is what lies here, of the versions in VERSION
python3 -I Tools/check-vendored.py

python3 -I - "$out" "$limit" "$scratch" "$root" "$HOME" <<'PY'
import gzip, pathlib, sys

module = pathlib.Path(sys.argv[1]).read_bytes()
limit = int(sys.argv[2])
failed = []
packed = len(gzip.compress(module, 9))
print(f"xlcore.wasm: {len(module):,} bytes, {packed:,} under gzip, {limit:,} allowed")
if packed > limit:
    failed.append("the module is too large")
for folder in sys.argv[3:]:
    if len(folder) > 1 and folder.encode() in module:
        failed.append(f"the module names a folder of this machine: {folder}")
print("\n".join(failed) or "no folder of this machine in it")
sys.exit(1 if failed else 0)
PY
