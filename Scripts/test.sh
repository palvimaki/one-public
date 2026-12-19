#!/bin/bash
# Synthetic data only. Extra tests are opt-in so a routine run never touches the display.
set -euo pipefail
cd "$(dirname "$0")/.."
cache="${ONE_PUBLIC_CACHE:-${TMPDIR:-/tmp}/one-public-build-$UID}"
mkdir -p "$cache"
scratch=$(CDPATH="" cd -P -- "$cache" && mktemp -d "$PWD/tests.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
compile() {
    local name="$1"
    shift
    xcrun swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx15.0" \
        -module-cache-path "$cache/modules" -j 2 "$@" "Tests/${name}Tests.swift" -o "$scratch/$name"
}
case "${1:-core}" in
    core)
        compile Library Apple/Shared/{Library,Intelligence}.swift
        "$scratch/Library"
        compile Meaning Apple/Shared/Intelligence.swift
        "$scratch/Meaning"
        compile Import Apple/Shared/Import.swift
        "$scratch/Import"
        compile Agents Apple/Mac/{Workshop,Agents}.swift
        "$scratch/Agents"
        compile Workshop Apple/Mac/Workshop.swift
        "$scratch/Workshop"
        xcrun clang++ -std=c++17 -Wall -Wextra Desktop/One.cpp Tests/Portable.cpp -o "$scratch/portable-test"
        "$scratch/portable-test" "$scratch"
        compile Exchange Apple/Shared/{Library,Intelligence}.swift
        xcrun clang++ -std=c++17 -Wall -Wextra Desktop/One.cpp Tests/Exchange.cpp -o "$scratch/exchange-cpp"
        for phase in start verify; do
            "$scratch/Exchange" "$scratch" "$phase"
            "$scratch/exchange-cpp" "$scratch" "$phase"
        done
        ;;
    app)
        compile Workshop Apple/Mac/Workshop.swift
        "$scratch/Workshop" "${2:?Give a built One Public.app to copy and test}"
        ;;
    visual)
        compile Import Apple/Shared/Import.swift
        "$scratch/Import" --scan
        compile Editor Apple/Mac/Editor.swift
        "$scratch/Editor"
        compile Share Apple/Mac/Share.swift
        "$scratch/Share"
        mkdir -p "${3:?Give an empty output directory}"
        "${2:?Give a built One Public.app}/Contents/MacOS/OnePublic" --visual-test "$3"
        ;;
    *) echo "Use core, app or visual" >&2; exit 1 ;;
esac
