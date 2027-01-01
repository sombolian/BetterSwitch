#!/bin/bash
# Compiles and runs every file in Tests/ against the app's sources.
# A test file has its own @main; App.swift holds the app's and is left out.
set -euo pipefail
cd "$1"; shift
mkdir -p build/tests
sources=()
while IFS= read -r file; do sources+=("$file"); done < <(find Kit Sources -name '*.swift' ! -name App.swift | sort)
for suite in Tests/*.swift; do
    program="build/tests/$(basename "$suite" .swift)"
    if [[ $# -gt 0 && "$(basename "$suite" .swift)" != "$1" ]]; then continue; fi
    xcrun swiftc -swift-version 5 -D DEBUG -parse-as-library -target "$(uname -m)-apple-macos14.0" \
        "${sources[@]}" "$suite" -o "$program"
    "$program"
done
