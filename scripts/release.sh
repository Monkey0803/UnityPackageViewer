#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -scheme PackLens -derivedDataPath .build -destination 'platform=macOS,arch=arm64' -configuration Release build
app=.build/Build/Products/Release/PackLens.app
extension="$app/Contents/PlugIns/PackLensQuickLook.appex"
codesign --verify --deep --strict "$app"
for key in CFBundleShortVersionString CFBundleVersion; do
    value=$(plutil -extract "$key" raw "$app/Contents/Info.plist")
    [[ "$value" == "$(plutil -extract "$key" raw "$extension/Contents/Info.plist")" ]]
    if [[ "$key" == CFBundleShortVersionString ]]; then version="$value"; else build="$value"; fi
done
mkdir -p .build/dist
cd .build/dist
zip="PackLens-$version-$build-arm64-adhoc.zip"
ditto -c -k --keepParent "../Build/Products/Release/PackLens.app" "$zip"
shasum -a 256 "$zip" > "$zip.sha256"
shasum -a 256 -c "$zip.sha256"
