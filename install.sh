#!/bin/bash
# Installs the latest BetterSwitch into /Applications and opens it.
#   curl -fsSL https://raw.githubusercontent.com/sombolian/BetterSwitch/main/install.sh | bash
# It downloads one zip from this repository's latest release and copies the app in it.
# Nothing else is changed. The app is not notarized by Apple.
set -euo pipefail

app="BetterSwitch"
id="com.sombolian.betterswitch"
url="https://github.com/sombolian/$app/releases/latest/download/$app.zip"
target="/Applications/$app.app"

stop() { echo "$1" >&2; exit 1; }

# In a function, so that half a download of this script does nothing.
main() {
    [[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]] || stop "$app needs a Mac with Apple silicon."
    [[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ]] || stop "$app needs macOS 14 or later."
    [[ -w /Applications ]] || stop "You need an administrator account to install into Applications."
    if pgrep -xq "$app"; then stop "$app is open. Quit it with the power button in its settings, then run this again."; fi

    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    echo "Downloading $app"
    curl -fsSL "$url" -o "$tmp/$app.zip"
    ditto -x -k "$tmp/$app.zip" "$tmp/new"

    # Complete, undamaged and the right app?
    codesign --verify --strict "$tmp/new/$app.app" || stop "The download is damaged. Nothing was installed."
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$tmp/new/$app.app/Contents/Info.plist")" = "$id" ]] \
        || stop "The download is not $app. Nothing was installed."

    if [[ -e "$target" ]]; then mv "$target" "$tmp/old.app"; fi
    if ! ditto "$tmp/new/$app.app" "$target"; then
        rm -rf "$target"
        if [[ -e "$tmp/old.app" ]]; then mv "$tmp/old.app" "$target"; fi
        stop "Could not copy $app to Applications."
    fi
    echo "Installed $target"
    open "$target"
}
main
