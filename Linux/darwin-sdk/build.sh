#!/bin/sh
# Builds a Docker image with Swift and xtool's Darwin SDK made from a local Xcode.
# Runs on macOS, which has the Xcode.app the SDK is extracted from.
#
#   Linux/darwin-sdk/build.sh /Applications/Xcode.app [image-tag]
#
# SWIFT_VERSION picks the swift image (default: the Dockerfile's), e.g.
# SWIFT_VERSION=6.3.3 to compile with the Swift that an Xcode release ships.
# TARGET=dev adds xtool's own build dependencies (libimobiledevice) on top.
set -eu

xcode="$1"
tag="${2:-xtool-darwin-sdk}"
repo="$(cd "$(dirname "$0")/../.." && pwd)"
out="$repo/.build/darwin-sdk"

case "$(docker info --format '{{.Architecture}}')" in
    aarch64|arm64) arch=arm64 ;;
    x86_64) arch=x86_64 ;;
    *) echo "Unsupported Docker architecture" >&2; exit 1 ;;
esac

rm -rf "$out/darwin.xtoolsdk"
mkdir -p "$out"
(cd "$repo" && swift run xtool sdk build "$xcode" "$out" --arch "$arch")
docker build -f "$repo/Linux/darwin-sdk/Dockerfile" \
    ${SWIFT_VERSION:+--build-arg SWIFT_VERSION="$SWIFT_VERSION"} \
    --target "${TARGET:-sdk}" -t "$tag" "$out"
