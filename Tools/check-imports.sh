#!/usr/bin/env bash
# ADR-0004: import allow-list of everything that builds on Linux (XLPackage, XLCore, XLModules, XLReport, xlopt) and
# target dependencies of XLPackage and XLCore. Design 1.7 §1: an allow-list for the view models of the app, without UI
# frameworks. Runs on macOS and Linux.
set -euo pipefail
cd "$(dirname "$0")/.."

allowed="Foundation FoundationEssentials Synchronization Dispatch Crypto CXML CZlib CLibdeflate"
platform="Darwin Glibc Musl" # only in Sources/<target>/Platform/ and xlopt, each under an `#if canImport` of its own
images="ImageIO CoreGraphics" # only in XLModules, under `#if canImport(ImageIO)`: the pictures the anonymizer draws
failed=0

# "<file> <line> <module> <yes|no>" for every import below a folder, with any attributes, access level or kind:
# `@preconcurrency public import struct A.B`. yes: an `#if canImport(<module>)` around it; `#else` promises nothing.
imports() {
    find "$1" -name '*.swift' -exec awk '
        # `canImport(A)` alone: a condition with "!", "||" or anything else promises nothing
        function named(line) {
            sub(/^[[:space:]]*#(if|elseif)[[:space:]]+/, "", line)
            sub(/[[:space:]]*(\/\/.*)?$/, "", line)
            if (line !~ /^canImport\([[:alnum:]_]+\)$/) return ""
            sub(/^canImport\(/, "", line)
            sub(/\)$/, "", line)
            return line
        }
        function covered(module, i) {
            if (module == "CoreGraphics") module = "ImageIO"
            for (i = 1; i <= depth; i++) if (guard[i] == module) return "yes"
            return "no"
        }
        FNR == 1 { depth = 0 }
        /^[[:space:]]*#if[[:space:]]/ { guard[++depth] = named($0); next }
        /^[[:space:]]*#elseif[[:space:]]/ { guard[depth] = named($0); next }
        /^[[:space:]]*#else/ { guard[depth] = ""; next }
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
        if [[ " $allowed $extra " == *" $module "* ]]; then continue; fi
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
