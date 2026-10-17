#!/bin/sh
# Cross-compiles Linux/darwin-sdk/smoke in an image from build.sh:
#   docker run --rm -v "$PWD:/xtool:ro" xtool-darwin-sdk /xtool/Linux/darwin-sdk/smoke-test.sh
set -eu

work=/tmp/smoke
cp -R "$(dirname "$0")/smoke" "$work"
cd "$work"

is_macho() { [ "$(od -An -tx1 -N4 "$1" | tr -d ' ')" = cffaedfe ]; }

# Deployment targets come from the package's platforms. SwiftPM only matches an
# SDK by unversioned triple, and Swift 6.4's default SwiftBuild backend has no
# macOS platform on Linux, so use the native backend. Its debug builds would
# otherwise codesign, which Linux lacks.
build() { swift build --build-system native --disable-get-task-allow-entitlement --swift-sdk "$@"; }

for sdk in arm64-apple-macosx arm64-apple-ios-simulator; do
    build "$sdk" --product Hello
    is_macho "$(build "$sdk" --show-bin-path)/Hello"
    echo "linked Hello for $sdk"
done

# #Preview expands through OpenAppleMacros, which the SDK installs as the
# platform's swift-plugin-server.
build_preview() { build arm64-apple-macosx --target PreviewSample; }
build_preview
echo "compiled #Preview, @Entry and @Observable for macOS"

plugins=/root/.swiftpm/swift-sdks/darwin.artifactbundle/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins
mv "$plugins" "$plugins.off"
trap 'mv "$plugins.off" "$plugins"' EXIT
rm -rf .build
if build_preview 2>&1 | grep -q "external macro implementation type 'PreviewsMacros"; then
    echo "without OpenAppleMacros, #Preview fails as expected"
else
    echo "#Preview unexpectedly compiled without OpenAppleMacros" >&2
    exit 1
fi
