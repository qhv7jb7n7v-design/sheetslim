#!/usr/bin/env bash
# Builds the release files (task 1.10, P-02): the app in a zip, xlopt in a zip, the panel for Excel in a zip for Mac and
# in one for Windows, SHA256SUMS.
# Ad-hoc signature with Hardened Runtime, no notarization (distribution without Apple signing, see CLAUDE.md).
#
# Usage: Tools/package-release.sh [--release] [--module <xlcore.wasm>] [--out <dir>]
#   --release   the release itself: clean working tree and the same version, without a suffix, in xlopt and the app;
#               HEAD is in main on GitHub and its CI is green (needs the network and `gh`, signed in);
#               needs --module, which must be the one that very run of the CI has built
#   --module    the module of the panel, from the artifact xlcore-wasm of the CI:
#               gh run download <run> -n xlcore-wasm -D <dir>. Without it there are no archives of the panel. Needs node
#   --out       output folder (default: .build/dist/<version>), a full path or one from the root of the
#               repository; it is emptied first
# Without --release (CI): a dirty tree and an xlopt version like 0.2.0-dev are allowed.
set -euo pipefail
cd "$(dirname "$0")/.."

release=0
out=""
module=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --release) release=1 ;;
        --out)
            out=${2:?--out needs a folder}
            shift
            ;;
        --module)
            module=${2:?--module needs a file}
            shift
            ;;
        *)
            echo "package-release: unknown argument $1" >&2
            exit 64
            ;;
    esac
    shift
done

die() {
    echo "package-release: $1" >&2
    exit 1
}

if [[ $release -eq 1 && -z "$module" ]]; then
    echo "package-release: --release needs --module, the xlcore.wasm of the CI" >&2
    exit 64
fi
[[ -z "$module" || -f "$module" ]] || die "no such module: $module"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

# What is released has been pushed to main, and the CI of that very commit is green.
check_published() {
    local head run status conclusion url id
    head=$(git rev-parse HEAD)
    command -v gh >/dev/null || die "--release needs GitHub CLI (gh) to look at the CI"
    GIT_TERMINAL_PROMPT=0 git fetch --quiet origin main \
        || die "cannot reach origin (GitHub): without the network a release cannot be checked"
    git merge-base --is-ancestor "$head" FETCH_HEAD || die "commit ${head:0:12} is not in main of origin: push it first"
    # the last run for this commit; a re-run keeps its place and replaces its result
    run=$(gh api "repos/{owner}/{repo}/actions/workflows/ci.yml/runs?head_sha=$head&branch=main&event=push&per_page=1" \
        --jq '.workflow_runs[0] // empty | [.status, .conclusion // "none", .html_url, .id] | @tsv') \
        || die "cannot ask GitHub about the CI: check the network and gh auth status"
    [[ -n "$run" ]] || die "no CI run in main for commit ${head:0:12}: only the last commit of a push has one"
    IFS=$'\t' read -r status conclusion url id <<<"$run"
    [[ "$status" == completed ]] || die "the CI of commit ${head:0:12} has not finished ($status): $url"
    [[ "$conclusion" == success ]] || die "the CI of commit ${head:0:12} is not green ($conclusion): $url"
    echo "package-release: commit ${head:0:12} is in main, its CI is green: $url"
    # not the word of whoever brings the file: the run is asked for its own
    gh run download "$id" --name xlcore-wasm --dir "$stage/ci" \
        || die "cannot get xlcore-wasm of that run (it is kept for 7 days; run the CI of the commit again): $url"
    [[ -f "$stage/ci/xlcore.wasm" ]] || die "no xlcore.wasm in the artifact of that run: $url"
    cmp -s "$module" "$stage/ci/xlcore.wasm" || die "$module is not the module that run has built: $url"
    echo "package-release: the module is the one of that run"
}

# One version for the CLI and the app: Sources/XLReport/Version.swift and MARKETING_VERSION of the project.
cli_version=$(sed -nE 's/^public let xloptVersion = "([^"]+)"$/\1/p' Sources/XLReport/Version.swift)
[[ -n "$cli_version" ]] || die "no xloptVersion in Sources/XLReport/Version.swift"
app_versions=$(sed -nE 's/^[[:space:]]*MARKETING_VERSION = ([^;]+);$/\1/p' App/SheetSlim.xcodeproj/project.pbxproj | sort -u)
[[ $(wc -l <<<"$app_versions") -eq 1 && -n "$app_versions" ]] || die "MARKETING_VERSION differs between configurations"
version=$app_versions
if [[ $release -eq 1 ]]; then
    [[ "$cli_version" == "$version" ]] || die "xlopt $cli_version, app $version: they must be equal for a release"
    [[ -z "$(git status --porcelain)" ]] || die "the working tree is not clean"
    check_published
else
    [[ "$cli_version" == "$version" || "$cli_version" == "$version-"* ]] || die "xlopt $cli_version, app $version"
fi
commit=$(git rev-parse --short=12 HEAD)
out=${out:-.build/dist/$version}
[[ "$out" == /* ]] || out="$PWD/$out"
app_zip="SheetSlim-$version-macos-arm64.zip"
cli_zip="xlopt-$version-macos-arm64.zip"

echo "package-release: version $version (xlopt $cli_version), commit $commit"

# 0. The panel for Excel and its two kits: quick, so what is wrong shows before the long builds.
panel_zips=()
if [[ -n "$module" ]]; then
    panel_version=$(sed -nE 's/^export const VERSION = "([0-9]+\.[0-9]+\.[0-9]+)\.0";$/\1/p' Addin/tools/make-manifests.mjs)
    if [[ "$panel_version" != "$version" ]]; then
        [[ $release -eq 0 ]] || die "the panel is ${panel_version:-of an unknown version}, the app $version: they must be equal for a release"
        echo "package-release: the panel is ${panel_version:-of an unknown version}, the app $version: not for a release" >&2
    fi
    node Addin/build.mjs --module "$module" --out "$stage/panel"
    for system in mac windows; do
        node "Addin/tools/kit-$system.mjs" --panel "$stage/panel" --out "$stage/kits"
    done
    panel_zips=("SheetSlim-Panel-$version-macos.zip" "SheetSlim-Panel-$version-windows.zip")
fi

# 1. xlopt, release, arm64 only, ad hoc with Hardened Runtime.
swift build -c release --arch arm64 --product xlopt
xlopt=$(swift build -c release --arch arm64 --show-bin-path)/xlopt
[[ "$(lipo -archs "$xlopt")" == "arm64" ]] || die "xlopt is not arm64 only"

# 2. The app (Tools/build-app.sh: Release, ad hoc, Sandbox, Hardened Runtime) and its checks.
Tools/build-app.sh
app=.build/xcode/Build/Products/Release/SheetSlim.app
Tools/check-app.sh "$app"
built_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
[[ "$built_version" == "$version" ]] || die "the built app says $built_version"
built_date=$(/usr/libexec/PlistBuddy -c 'Print :XLSourceDate' "$app/Contents/Info.plist")
[[ "$built_date" == "$(git log -1 --format=%ct)" ]] || die "the date in the app is not that of the commit: $built_date"

# 3. The files. ditto keeps the bundle as it is (symlinks, modes, signature); --norsrc: no AppleDouble files.
rm -rf "$out"
mkdir -p "$out"

ditto --norsrc -c -k --keepParent "$app" "$out/$app_zip"

mkdir "$stage/cli"
cp "$xlopt" "$stage/cli/xlopt"
codesign --force --sign - --options runtime --identifier io.github.sheetslim.xlopt "$stage/cli/xlopt"
cp LICENSE NOTICE "$stage/cli/"
(cd "$stage/cli" && ditto --norsrc -c -k . "$out/$cli_zip")

if [[ -n "$module" ]]; then
    mv "$stage/kits/SheetSlim-Mac.zip" "$out/${panel_zips[0]}"
    mv "$stage/kits/SheetSlim-Windows.zip" "$out/${panel_zips[1]}"
fi

# bash 3.2 of macOS takes an empty array for an unset one
(cd "$out" && shasum -a 256 "$app_zip" "$cli_zip" ${panel_zips[@]+"${panel_zips[@]}"} >SHA256SUMS)

# 4. Unpack what was written and check it again, as a user gets it.
mkdir "$stage/check"
(cd "$out" && shasum -a 256 -c SHA256SUMS)
ditto -x -k "$out/$app_zip" "$stage/check"
ditto -x -k "$out/$cli_zip" "$stage/check/cli"
Tools/check-app.sh "$stage/check/SheetSlim.app"
codesign --verify --strict "$stage/check/cli/xlopt" || die "the signature of xlopt does not verify"
# Not a pipe: grep -q stops reading at the match, codesign then dies of SIGPIPE and pipefail fails the check.
details=$(codesign -dv "$stage/check/cli/xlopt" 2>&1) || die "xlopt is not signed"
grep -q 'flags=0x[0-9a-f]*(.*runtime' <<<"$details" || die "xlopt has no Hardened Runtime"
reported=$("$stage/check/cli/xlopt" --version)
[[ "$reported" == "xlopt $cli_version" ]] || die "xlopt --version says: $reported"

if [[ -n "$module" ]]; then
    for i in 0 1; do
        ditto -x -k "$out/${panel_zips[$i]}" "$stage/check/panel"
        kit="$stage/check/panel/$([[ $i -eq 0 ]] && echo SheetSlim-Mac || echo SheetSlim-Windows)"
        for name in LICENSE NOTICE README.txt page/manifest.xml; do
            [[ -s "$kit/$name" ]] || die "no $name in ${panel_zips[$i]}"
        done
        cmp "$module" "$kit/page/$panel_version/xlcore.wasm" || die "another module in ${panel_zips[$i]}"
    done
fi

echo "package-release: $out"
(cd "$out" && cat SHA256SUMS)
