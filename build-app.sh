#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

disk_root=".build/lockit-disk-image"
app="$disk_root/LockIt.app"
binary="$app/Contents/MacOS/LockIt"
resources="$app/Contents/Resources"
frameworks="$app/Contents/Frameworks"
# A stable identity keeps Bluetooth permission, Keychain access, and Sparkle's signature check across updates.
identity="${LOCKIT_SIGN_IDENTITY:-LockIt Self-Signed}"
if ! /usr/bin/security find-identity -p codesigning | grep -q "\"$identity\""; then
    printf 'Signing identity "%s" not found. Set LOCKIT_SIGN_IDENTITY, or "-" for ad-hoc.\n' "$identity" >&2
    [[ "$identity" == "-" ]] || exit 1
fi
rm -rf "$app"
mkdir -p dist "$app/Contents/MacOS" "$resources" "$frameworks"
cp Info.plist "$app/Contents/Info.plist"
cp Assets/AppIcon.icns "$resources/AppIcon.icns"
cp Assets/AppLimitsExample.png "$resources/AppLimitsExample.png"

architectures=(arm64 x86_64)
for option in "$@"; do
    case "$option" in
        --native) architectures=("$(uname -m)") ;;
        *) printf 'Usage: %s [--native]\n' "$0" >&2; exit 1 ;;
    esac
done

products=()
for architecture in "${architectures[@]}"; do
    options=(--disable-sandbox --build-system native --configuration release --scratch-path ".build/native-$architecture"
             --triple "$architecture-apple-macosx15.0" -Xswiftc -Osize)
    swift build "${options[@]}" --product LockIt
    bin_dir="$(swift build "${options[@]}" --show-bin-path)"
    products+=("$bin_dir/LockIt")
done

if [[ "${#products[@]}" == 1 ]]; then
    cp "${products[0]}" "$binary"
else
    /usr/bin/lipo -create "${products[@]}" -output "$binary"
fi

/usr/bin/strip -x "$binary"

sparkle=".build/native-${architectures[0]}/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
/usr/bin/ditto "$sparkle" "$frameworks/Sparkle.framework"
cp ".build/native-${architectures[0]}/artifacts/sparkle/Sparkle/LICENSE" "$resources/SparkleLicense.txt"

# Sign inside-out. No hardened runtime: library validation would reject a self-signed framework.
sign() { /usr/bin/codesign --force --sign "$identity" "$@"; }
versions="$frameworks/Sparkle.framework/Versions/B"
sign "$versions/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$versions/XPCServices/Downloader.xpc"
sign "$versions/Autoupdate"
sign "$versions/Updater.app"
sign "$frameworks/Sparkle.framework"
sign "$app"
/usr/bin/codesign --verify --deep --strict "$app"
/bin/ln -sfn /Applications "$disk_root/Applications"
/usr/bin/hdiutil create -volname LockIt -srcfolder "$disk_root" -format UDZO -ov dist/LockIt.dmg
