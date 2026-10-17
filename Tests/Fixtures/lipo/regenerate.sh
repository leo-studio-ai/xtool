#!/bin/sh
# Rebuilds the thin inputs and Apple lipo's universal outputs (run on macOS).
set -eu
cd "$(dirname "$0")"
xcrun clang -arch arm64 m.c -o a64
xcrun clang -arch x86_64 m.c -o x64
xcrun clang -arch arm64e m.c -o a64e
lipo -create a64 x64 -output universal-arm64-x86_64
lipo -create x64 a64 a64e -output universal-x86_64-arm64-arm64e
