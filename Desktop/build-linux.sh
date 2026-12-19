#!/bin/sh
set -eu
out=${1:-./OnePublic}
src=$(dirname "$0")
# Both libraries are part of the X Window System. Use the host versions.
flags=$(pkg-config --cflags --libs x11 xft)
# shellcheck disable=SC2086
"${CXX:-c++}" -std=c++17 -Wall -Wextra -O2 "$src/Linux.cpp" "$src/One.cpp" $flags -o "$out"
