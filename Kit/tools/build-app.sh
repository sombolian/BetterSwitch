#!/bin/bash
# Builds one app. Each repo's build.sh calls this with its own folder.
#   ./build.sh             release build in build/
#   ./build.sh --dev       "<Name> Dev.app": own bundle ID, settings and lock,
#                          so it runs next to the installed app. DEBUG is set.
#   ./build.sh --install   release build, then replace the copy in /Applications
#   ./build.sh --zip       release build, zipped for a GitHub release
set -euo pipefail
root="$1"; shift
mode="${1:-}"
case "$mode" in ""|--dev|--install|--zip) ;; *) echo "Usage: ./build.sh [--dev | --install | --zip]" >&2; exit 2;; esac
cd "$root"
name=$(plutil -extract CFBundleExecutable raw -o - Assets/Info.plist)
id=$(plutil -extract CFBundleIdentifier raw -o - Assets/Info.plist)
title="$name"
flags=(-O -whole-module-optimization)
if [[ "$mode" = --dev && "$name" = BetterDock && ! -f Sources/AppleDock/DockTakeover.swift ]]; then
    # Older copies bring Apple's Dock back when they quit, under the installed BetterDock.
    echo "This copy is too old to run next to the installed BetterDock. Run BetterKit/tools/part-sync.sh first." >&2; exit 1
fi
if [[ "$mode" = --dev ]]; then
    title="$name Dev"; id="$id.dev"; flags=(-Onone -D DEBUG)
fi

mkdir -p build
stage=$(mktemp -d "$PWD/build/stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="$stage/$title.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Assets/Info.plist "$bundle/Contents/"
plutil -replace CFBundleIdentifier -string "$id" "$bundle/Contents/Info.plist"
plutil -replace CFBundleName -string "$title" "$bundle/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "$title" "$bundle/Contents/Info.plist"

# The icon only changes when its source does.
if [[ ! -f build/AppIcon.icns || Assets/AppIcon.png -nt build/AppIcon.icns ]]; then
    set="$stage/AppIcon.iconset"; mkdir -p "$set"
    for n in 16 32 128 256 512; do
        sips -z "$n" "$n" Assets/AppIcon.png --out "$set/icon_${n}x${n}.png" >/dev/null
        sips -z "$((2*n))" "$((2*n))" Assets/AppIcon.png --out "$set/icon_${n}x${n}@2x.png" >/dev/null
    done
    iconutil -c icns "$set" -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$bundle/Contents/Resources/"
# Anything else the app ships goes in Assets/Resources, copied as it is.
if [[ -d Assets/Resources ]]; then ditto Assets/Resources "$bundle/Contents/Resources"; fi
# Things for the user's own copy only. They aren't in git and never in a download.
if [[ -d Assets/Personal && "$mode" != --zip ]]; then ditto Assets/Personal "$bundle/Contents/Resources/Personal"; fi

sources=()
while IFS= read -r file; do sources+=("$file"); done < <(find Kit Sources -name '*.swift' | sort)
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library \
    "${flags[@]}" "${sources[@]}" -o "$bundle/Contents/MacOS/$name"

# Local symbols are more than half of a release build, and nothing reads them.
[[ "$mode" == "--dev" ]] || strip -x "$bundle/Contents/MacOS/$name"

# Small programs that ship inside the app. Helpers/<Name>.txt lists the sources of each.
for list in Helpers/*.txt; do
    [[ -f "$list" ]] || continue
    helper=$(basename "$list" .txt)
    parts=()
    while IFS= read -r file || [[ -n "$file" ]]; do [[ -n "$file" ]] && parts+=("$file"); done < "$list"
    [[ ${#parts[@]} -gt 0 ]] || { echo "$list lists no sources." >&2; exit 1; }
    mkdir -p "$bundle/Contents/Helpers"
    xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library \
        "${flags[@]}" "${parts[@]}" -o "$bundle/Contents/Helpers/$helper"
    [[ "$mode" == "--dev" ]] || strip -x "$bundle/Contents/Helpers/$helper"
    codesign --force --sign "${SIGN_IDENTITY:--}" --identifier "$id.$helper" "$bundle/Contents/Helpers/$helper"
done

# macOS ties a permission to the app's "designated requirement". An app without a
# certificate gets one that names its exact hash: safe, but every new build has to
# be allowed again. Naming only the bundle ID keeps the permissions, and lets any
# program on this Mac that claims the same ID use them too. So that is for your own
# builds alone (KEEP_PERMISSIONS=1), and never for a download.
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$SIGN_IDENTITY" "$bundle"
elif [[ "$mode" != --zip && ( -n "${KEEP_PERMISSIONS:-}" || -d "$root/../BetterKit" ) ]]; then
    codesign --force --sign - --identifier "$id" --requirements "=designated => identifier \"$id\"" "$bundle"
else
    codesign --force --sign - --identifier "$id" "$bundle"
fi
codesign --verify --strict "$bundle"
rm -rf "build/$title.app"
mv "$bundle" "build/$title.app"
echo "Built $PWD/build/$title.app"

if [[ "$mode" = --install ]]; then
    destination="/Applications/$name.app"
    if [[ -e "$destination" ]]; then
        installed=$(plutil -extract CFBundleIdentifier raw -o - "$destination/Contents/Info.plist")
        [[ "$installed" = "$id" ]] || { echo "A different app is already at $destination." >&2; exit 1; }
        if pgrep -xq "$name"; then echo "Quit $name first, then run this again." >&2; exit 1; fi
        mv "$destination" "$stage/previous.app"
    fi
    if ! ditto "build/$title.app" "$destination"; then
        rm -rf "$destination"
        [[ -d "$stage/previous.app" ]] && ditto "$stage/previous.app" "$destination"
        exit 1
    fi
    echo "Installed $destination"
elif [[ "$mode" = --zip ]]; then
    ditto -c -k --keepParent --norsrc "build/$title.app" "build/$name.zip"
    echo "Zipped $PWD/build/$name.zip"
fi
