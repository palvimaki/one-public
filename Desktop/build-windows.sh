#!/bin/sh
# Cross-build with LLVM MinGW. Keep the executable independent of compiler DLLs.
set -eu
src=$(dirname "$0")
compiler=${CXX:-x86_64-w64-mingw32-clang++}
target=OnePublic
main="$src/Windows.cpp"
subsystem=-mwindows
if [ "${1:-}" = --test ]; then
    shift
    target=WindowsTests
    main="$src/../Tests/Windows.cpp"
    subsystem=-mconsole
fi
obj=$(mktemp "${TMPDIR:-/tmp}/one-public-resource.XXXXXXXX")
trap 'rm -f "$obj"' EXIT
"${WINDRES:-${compiler%clang++}windres}" -I "$src" "$src/Windows.rc" -O coff -o "$obj"
"$compiler" -std=c++17 -Wall -Wextra -O2 -municode "$subsystem" -static -s -Wl,--no-insert-timestamp \
    "$main" "$src/One.cpp" "$obj" -o "${1:-$target.exe}" \
    -lcomctl32 -lcomdlg32 -lole32 -loleaut32 -luuid -lshell32 -lgdi32
