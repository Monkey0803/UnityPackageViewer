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

identifier=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
base="PackLens-$version-$build-arm64-adhoc"
stage=$(mktemp -d .build/package.XXXXXX)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/image" "$stage/dist"
ditto -c -k --keepParent "$app" "$stage/dist/$base.zip"

# Keep the Applications shortcut outside the installer payload.
ditto "$app" "$stage/image/PackLens.app"
ln -s /Applications "$stage/image/Applications"
hdiutil create -volname PackLens -srcfolder "$stage/image" -fs HFS+ \
    -format UDZO "$stage/dist/$base.dmg"
hdiutil verify "$stage/dist/$base.dmg"

pkgbuild --component "$app" --install-location /Applications \
    --identifier "$identifier.installer" --version "$version.$build" "$stage/dist/$base.pkg"
pkgutil --expand-full "$stage/dist/$base.pkg" "$stage/expanded"
codesign --verify --deep --strict "$stage/expanded/Payload/PackLens.app"

(
    cd "$stage/dist"
    for file in "$base".{zip,dmg,pkg}; do
        shasum -a 256 "$file" > "$file.sha256"
        shasum -a 256 -c "$file.sha256"
    done
)
mkdir -p .build/dist
mv "$stage/dist/"* .build/dist/
