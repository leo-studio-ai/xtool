#!/bin/sh
# Rebuilds the golden fixtures from sample/ with the selected Xcode's
# appintentsmetadataprocessor. Usage: DEVELOPER_DIR=/Applications/Xcode-26.6.0.app ./regenerate.sh
set -eu
fixtures="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp -R "$fixtures/sample/." "$work/"
cd "$work"
xcodegen generate --quiet
for scheme in IntentsSample IntentsDirect; do
    xcodebuild -project IntentsSample.xcodeproj -scheme "$scheme" -configuration Debug \
        -derivedDataPath DD -destination platform=macOS build >/dev/null
done

objects=DD/Build/Intermediates.noindex
products=DD/Build/Products/Debug
real_work="$(cd "$work" && pwd -P)"
sanitize() { sed -e "s|$real_work|/src|g" -e "s|$work|/src|g" "$1" > "$2"; }

sanitize "$objects/Kit.build/Debug/IntentKit.build/Objects-normal/arm64/Intents.swiftconstvalues" \
    "$fixtures/package/Intents.swiftconstvalues"
cp "$products/IntentKit.appintents/Metadata.appintents/extract.actionsdata" "$fixtures/package/expected.actionsdata"

sanitize "$objects/IntentsSample.build/Debug/IntentsSample.build/Objects-normal/arm64/App.swiftconstvalues" \
    "$fixtures/app-with-package/App.swiftconstvalues"
cp "$products/IntentsSample.app/Contents/Resources/Metadata.appintents/extract.actionsdata" \
    "$fixtures/app-with-package/expected.actionsdata"

for name in App Extra Intents; do
    sanitize "$objects/IntentsSample.build/Debug/IntentsDirect.build/Objects-normal/arm64/$name.swiftconstvalues" \
        "$fixtures/app-direct/$name.swiftconstvalues"
done
cp "$products/IntentsDirect.app/Contents/Resources/Metadata.appintents/extract.actionsdata" \
    "$fixtures/app-direct/expected.actionsdata"
cp "$products/IntentsDirect.app/Contents/Resources/Metadata.appintents/version.json" \
    "$fixtures/app-direct/expected-version.json"
