#!/usr/bin/env bash
# ADR-0004: import allow-list of everything that builds on Linux (XLPackage, XLCore, XLModules, XLReport, xlopt) and
# target dependencies of XLPackage and XLCore. Design 1.7 §1: an allow-list for the view models of the app, without UI
# frameworks. Runs on macOS and Linux.
set -euo pipefail
cd "$(dirname "$0")/.."

allowed="Foundation Synchronization Dispatch Crypto CXML CZlib CLibdeflate"
platform="Darwin Glibc Musl WASILibc WinSDK" # only in Sources/<target>/Platform/ and xlopt, each under an `#if canImport` of its own
images="ImageIO CoreGraphics" # only in XLModules, under `#if canImport(ImageIO)`: the pictures the anonymizer draws
wasm="XLPackage XLCore XLModules XLReport PaneCore" # what is compiled for WebAssembly, without the whole Foundation
text=Sources/XLPackage/Platform/WASIText.swift # what these take from Foundation beside FoundationEssentials
# Where else the code of WebAssembly may differ; nothing in Sources/ but these and the choice of Foundation asks for it
differ="$text
Sources/XLPackage/Platform/FileProtection.swift
Sources/XLPackage/Platform/OutputFile.swift
Sources/XLPackage/Platform/POSIX.swift
Sources/XLPackage/Platform/ReadOnlyFile.swift
Sources/XLPackage/CFB/VBAReader.swift
Sources/XLCore/Content/RepairFolder.swift
Sources/XLCore/Names/NameBody.swift
Sources/XLCore/Optimize/PartTransformer.swift
Sources/XLCore/Optimize/Rewrite.swift
Sources/XLCore/Optimize/WritePipeline.swift
Sources/XLCore/Validation/L2/L2StyleSheet.swift
Sources/XLModules/Common/PartReads.swift"
failed=0

# "<file> <line> <module> <yes|no>" for every import below a folder, with any attributes, access level or kind:
# `@preconcurrency public import struct A.B`. yes: an `#if canImport(<module>)` around it; `#else` promises nothing.
imports() {
    find "$1" -name '*.swift' -exec awk '
        # `os(WASI)` promises FoundationEssentials, WASILibc and what the standard library keeps to itself
        # `canImport(A)` alone: a condition with "!", "||" or anything else promises nothing
        function named(line) {
            sub(/^[[:space:]]*#(if|elseif)[[:space:]]+/, "", line)
            sub(/[[:space:]]*(\/\/.*)?$/, "", line)
            if (line == "os(WASI)") return "WASI"
            if (line !~ /^canImport\([[:alnum:]_]+\)$/) return ""
            sub(/^canImport\(/, "", line)
            sub(/\)$/, "", line)
            return line
        }
        function covered(module, i) {
            if (module == "CoreGraphics") module = "ImageIO"
            for (i = 1; i <= depth; i++) {
                if (guard[i] == module) return "yes"
                if (guard[i] == "WASI" && module ~ /^(FoundationEssentials|WASILibc|Swift)$/) return "wasi"
                if (guard[i] == "else WASI" && module == "Foundation") return "yes"
            }
            return "no"
        }
        FNR == 1 { depth = 0 }
        /^[[:space:]]*#if[[:space:]]/ { guard[++depth] = named($0); next }
        /^[[:space:]]*#elseif[[:space:]]/ { guard[depth] = named($0); next }
        /^[[:space:]]*#else/ { guard[depth] = guard[depth] == "WASI" ? "else WASI" : ""; next }
        /^[[:space:]]*#endif/ { depth--; next }
        /^[[:space:]]*((@[[:alnum:]_]+(\([^)]*\))?|public|package|internal|fileprivate|private)[[:space:]]+)*import[[:space:]]/ {
            module = $0
            sub(/\/\/.*$/, "", module)
            sub(/^.*import[[:space:]]+/, "", module)
            sub(/^(typealias|struct|class|enum|protocol|let|var|func)[[:space:]]+/, "", module)
            sub(/[^[:alnum:]_].*$/, "", module)
            print FILENAME, FNR, module, covered(module)
        }' {} +
}

check_target() {
    local target=$1 extra=$2 file line module guarded
    while read -r file line module guarded; do
        if [[ "$module" == Foundation && "$guarded" == no && " $wasm " == *" $target "* ]]; then
            echo "$file:$line: import Foundation belongs in the #else of an #if os(WASI) (design 9.1, section 2)"
            failed=1
            continue
        fi
        if [[ " $allowed $extra " == *" $module "* ]]; then continue; fi
        if [[ "$guarded" == wasi && " $wasm " == *" $target "* ]]; then
            [[ "$module" == FoundationEssentials || "$file" == "$text" ]] && continue
        fi
        if [[ " $platform " == *" $module "* && ("$file" == "Sources/$target/Platform/"* || "$target" == xlopt) ]] ||
            [[ " $images " == *" $module "* && "$target" == XLModules ]]; then
            [[ "$guarded" == yes ]] && continue
            echo "$file:$line: import $module needs an #if canImport of its own (ADR-0004)"
        else
            echo "$file:$line: import $module is not allowed in $target (ADR-0004)"
        fi
        failed=1
    done < <(imports "Sources/$target")
}

check_target XLPackage ""
check_target XLCore "XLPackage"
check_target XLModules "XLPackage XLCore"
check_target XLReport "XLPackage XLCore XLModules"
check_target xlopt "XLPackage XLCore XLModules XLReport"
check_target PaneCore "XLPackage XLCore XLModules XLReport"

# Design 9.1, section 2: the module of the pane is the same core. A place that differs is a place of the list above, and
# what is not supported there is an error, not the end of the program.
while IFS=: read -r file line _; do
    [[ $'\n'"$differ"$'\n' == *$'\n'"$file"$'\n'* ]] && continue
    echo "$file:$line: os(WASI) is not allowed here (design 9.1, section 2)"
    failed=1
done < <(find Sources App/Sources -name '*.swift' -exec awk '
    FNR == 1 { held = 0 }
    held == 3 && !/^#endif/ { print FILENAME ":" start ":" }
    held == 2 { held = /^    import Foundation$/ ? 3 : 0; if (!held) print FILENAME ":" start ":"; next }
    held == 1 && /^    import FoundationEssentials$/ { held = 4; next }
    held == 1 { print FILENAME ":" start ":"; held = 0 }
    held == 4 { held = /^#else$/ ? 2 : 0; if (!held) print FILENAME ":" start ":"; next }
    held == 3 { held = 0 }
    /^#if os\(WASI\)$/ { held = 1; start = FNR; next }
    /WASI\)|arch\(wasm|canImport\(WASILibc/ { print FILENAME ":" FNR ":" }' {} + | sort -u)
while IFS= read -r hit; do
    echo "$hit: an error, not the end of the program (design 9.1, section 2)"
    failed=1
done < <(grep -rnE '(^|[^[:alnum:]_])fatalError([^[:alnum:]_]|$)' Sources --include='*.swift' || true)

view_models="Foundation Observation XLPackage XLCore XLModules XLReport"

dir=Sources/XLApp/Models
if [[ ! -d "$dir" ]]; then
    echo "$dir: no such directory, the import check of design 1.7 needs it"
    failed=1
else
    while read -r file line module _; do
        [[ " $view_models " == *" $module "* ]] && continue
        echo "$file:$line: import $module is not allowed in $dir (design 1.7 §1)"
        failed=1
    done < <(imports "$dir")
fi

# Design 2.6, section 7: the data never leaves the Mac. No network API anywhere in Sources/ and App/Sources/: the anonymizer's promise
# is kept by the code, not by a setting. (The import is checked above; these are the names of the APIs.)
# `Data(contentsOf:)` and its like load any URL, http too: files are read through `ReadOnlyFile`.
network='URLSession|NWConnection|NWListener|NWPathMonitor|CFNetwork|NSURLConnection|CFSocket|CFStream|NSStream|URLSessionWebSocketTask|WKWebView|AsyncImage|getaddrinfo'
loaders='([A-Z][[:alnum:]_]*(\.init)?|\.init)\([[:space:]]*contentsOf:'
while IFS= read -r hit; do
    echo "$hit: a network API is not allowed (design 2.6, section 7)"
    failed=1
done < <(grep -rnE "(^|[^[:alnum:]_])($network)([^[:alnum:]_]|$)|$loaders|^[[:space:]]*(@[[:alnum:]_]+[[:space:]]+)*((public|package|internal)[[:space:]]+)?import[[:space:]]+((struct|class|enum|protocol|func)[[:space:]]+)?(Network|CFNetwork|WebKit)([[:space:].]|$)" Sources App/Sources --include='*.swift' || true)

swift package dump-package | python3 -I -c '
import json, sys

allowed = {"XLPackage": {"CXML", "CZlib", "CLibdeflate", "Crypto"}}
allowed["XLCore"] = allowed["XLPackage"] | {"XLPackage"}
targets = {t["name"]: t for t in json.load(sys.stdin)["targets"]}
failed = False
for name, permitted in allowed.items():
    for dependency in targets[name]["dependencies"]:
        kind, value = next(iter(dependency.items()))
        if value[0] not in permitted:
            print(f"Package.swift: {name} must not depend on {value[0]} (ADR-0004)")
            failed = True
sys.exit(1 if failed else 0)
' || failed=1

if [[ $failed -ne 0 ]]; then exit 1; fi
echo "Imports of XLPackage, XLCore, XLModules, XLReport and xlopt are within ADR-0004."
echo "No network API in Sources and App/Sources (design 2.6)."
echo "No UI imports in the view models (design 1.7)."
