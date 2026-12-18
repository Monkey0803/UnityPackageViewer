#!/bin/bash
set -euo pipefail
# Generate a synthetic four-resource Unity package in a clean checkout.
output="$PWD/mn_test1210.unitypackage"
if [[ -e "$output" || -L "$output" ]]; then exit 0; fi
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
iconutil -c iconset Viewer/Resources/AppIcon.icns -o "$root/app.iconset"
mkdir "$root/assets"
index=0
for path in Assets/Plugins/Android/assets/google-services.json Assets/Plugins/Android/icon.png Assets/SDK/Info.plist Assets/SDK/settings.json; do
    index=$((index+1))
    id=$(printf '%032x' "$index")
    dir="$root/assets/$id"
    mkdir "$dir"
    printf '%s' "$path" > "$dir/pathname"
    printf 'guid: %s\n' "$id" > "$dir/asset.meta"
    case "$path" in
        *.json) printf '{"sample":true,"version":1}\n' > "$dir/asset" ;;
        *.plist) plutil -create xml1 "$dir/asset"
                 plutil -insert CFBundleName -string Demo "$dir/asset" ;;
        *.png) sips -z 96 96 "$root/app.iconset/icon_128x128.png" --out "$dir/asset.png" >/dev/null
               mv "$dir/asset.png" "$dir/asset" ;;
    esac
done
(cd "$root/assets" && COPYFILE_DISABLE=1 tar --format ustar --uid 0 --gid 0 -czf "$output" *)
tar -tzf "$output" | grep "/pathname$" > "$root/paths"
[[ $(wc -l < "$root/paths") -eq 4 ]]
