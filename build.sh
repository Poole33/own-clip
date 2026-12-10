#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
output_dir="$project_dir/dist"
architecture="${OWNCLIP_ARCH:-$(uname -m)}"
source "$project_dir/Tools/signing-common.sh"
source "$project_dir/Tools/source-files.sh"
ownclip_collect_sources "$project_dir/Sources"
signing_identity="${OWNCLIP_SIGN_IDENTITY-$ownclip_local_signing_name}"
notary_profile="${OWNCLIP_NOTARY_PROFILE:-}"
update_key="${OWNCLIP_UPDATE_KEY_FILE:-$HOME/Library/Application Support/OwnClip Release/update.key}"
update_signer="$project_dir/Tools/update-signing.swift"
update_public_key=
maximum_package_size=1000000
check_package_size() {
    local bytes
    bytes="$(/usr/bin/stat -f %z "$1")"
    if [[ "$bytes" -gt "$maximum_package_size" ]]; then
        printf 'Package exceeds %s bytes (%s): %s\n' "$maximum_package_size" "$bytes" "$1" >&2
        return 1
    fi
}

case "$architecture" in
    arm64|x86_64) ;;
    *) printf 'Unsupported macOS architecture: %s\n' "$architecture" >&2; exit 1 ;;
esac
case "${1:-}" in
    ''|--app-only) ;;
    *) printf 'Usage: %s [--app-only]\n' "$0" >&2; exit 1 ;;
esac
if [[ $# -gt 1 ]]; then
    printf 'Usage: %s [--app-only]\n' "$0" >&2
    exit 1
fi
ownclip_resolve_signing_identity "$signing_identity"
developer_id=false
signing_options=(--force --sign "$signing_hash")
if [[ "$signing_name" == 'Developer ID Application:'* ]]; then
    developer_id=true
    signing_options+=(--options runtime --timestamp)
else
    signing_options+=(--timestamp=none)
fi
if [[ -n "$notary_profile" ]] && { [[ "${1:-}" == --app-only ]] || [[ "$developer_id" == false ]]; }; then
    printf 'Notarization requires a full DMG build and a Developer ID Application signing identity.\n' >&2
    exit 1
fi
printf 'Signing OwnClip with %s (%s)\n' "$signing_name" "$signing_hash"
work_dir="$(mktemp -d "$project_dir/.build.XXXXXXXX")"
trap 'rm -rf -- "$work_dir"' EXIT

export CLANG_MODULE_CACHE_PATH="$project_dir/.build/module-cache"
app="$work_dir/OwnClip.app"
executable="$app/Contents/MacOS/OwnClip"
mkdir -p -- "$app/Contents/MacOS" "$app/Contents/Resources" "$output_dir"
if [[ -n "${OWNCLIP_UPDATE_KEY_FILE:-}" && ! -f "$update_key" ]]; then
    printf 'Update signing key file does not exist.\n' >&2
    exit 1
fi
if [[ -f "$update_key" ]]; then
    update_key="$(cd -- "$(dirname -- "$update_key")" && pwd -P)/$(basename -- "$update_key")"
    update_public_key="$(/usr/bin/xcrun swift "$update_signer" public-key "$update_key")"
fi
# Keep compiler side products inside the temporary build directory as well.
cd -- "$work_dir"
/usr/bin/xcrun swiftc -target "$architecture-apple-macosx14.0" -swift-version 5 -O -whole-module-optimization -g \
    -module-name OwnClip -lsqlite3 "${ownclip_sources[@]}" -o "$executable"
symbols="$executable.dSYM"
test -f "$symbols/Contents/Resources/DWARF/OwnClip"
/bin/mv -- "$symbols" "$work_dir/OwnClip.app.dSYM"
/usr/bin/strip -x "$executable"
/usr/bin/install -m 644 "$project_dir/Resources/Info.plist" "$app/Contents/Info.plist"
if [[ -n "${update_public_key:-}" ]]; then
    /usr/bin/plutil -insert OwnClipUpdatePublicKey -string "$update_public_key" "$app/Contents/Info.plist"
fi
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/xcrun swiftc -swift-version 5 "$project_dir/Sources/UI/OwnClipIcon.swift" \
    "$project_dir/Tools/make-icon.swift" -o "$work_dir/make-icon"
iconset="$work_dir/OwnClip.iconset"
mkdir -- "$iconset"
for icon_size in 16 32 128 256 512; do
    "$work_dir/make-icon" "$iconset/icon_${icon_size}x${icon_size}.png" "$icon_size"
    "$work_dir/make-icon" "$iconset/icon_${icon_size}x${icon_size}@2x.png" "$((icon_size * 2))"
done
/usr/bin/iconutil -c icns "$iconset" -o "$app/Contents/Resources/OwnClip.icns"
/usr/bin/codesign "${signing_options[@]}" "$app"
/usr/bin/codesign --verify --strict "$app"

if [[ "${1:-}" != --app-only ]]; then
    version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw -expect string -o - "$app/Contents/Info.plist")"
    if [[ ! "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
        printf 'Invalid CFBundleShortVersionString for DMG filename: %s\n' "$version" >&2
        exit 1
    fi
    dmg_name="OwnClip-$version-$architecture.dmg"
    staging="$work_dir/disk"
    mkdir -- "$staging"
    /usr/bin/ditto "$app" "$staging/OwnClip.app"
    /bin/ln -s /Applications "$staging/Applications"
    dmg="$work_dir/$dmg_name"
    /usr/bin/hdiutil create -quiet -ov -srcfolder "$staging" -volname OwnClip -format UDZO "$dmg"
    if [[ "$developer_id" == true ]]; then
        /usr/bin/codesign --sign "$signing_hash" --timestamp "$dmg"
    fi
    if [[ -n "$notary_profile" ]]; then
        result="$work_dir/notarization.plist"
        /usr/bin/xcrun notarytool submit "$dmg" --keychain-profile "$notary_profile" --wait --output-format plist > "$result"
        /usr/bin/plutil -p "$result"
        test "$(/usr/bin/plutil -extract status raw -o - "$result")" = Accepted
        /usr/bin/xcrun stapler staple "$dmg"
        /usr/bin/xcrun stapler validate "$dmg"
    fi
    /usr/bin/hdiutil verify -quiet "$dmg"
    check_package_size "$dmg"
    if [[ -n "${update_public_key:-}" ]]; then
        if [[ -n "$notary_profile" ]]; then
            /usr/bin/xcrun stapler staple "$app"
            /usr/bin/xcrun stapler validate "$app"
        fi
        zip_name="OwnClip-$version-$architecture.zip"
        zip="$work_dir/$zip_name"
        /usr/bin/ditto -c -k --keepParent "$app" "$zip"
        check_package_size "$zip"
        /usr/bin/xcrun swift "$update_signer" sign "$update_key" "$zip" "$zip.sig"
        /bin/mv -f -- "$zip" "$zip.sig" "$output_dir/"
        printf 'Update package: %s\n' "$output_dir/$zip_name"
    fi
    /bin/mv -f -- "$dmg" "$output_dir/$dmg_name"
    printf 'DMG: %s\n' "$output_dir/$dmg_name"
fi

/bin/rm -rf -- "$output_dir/OwnClip.app" "$output_dir/OwnClip.app.dSYM"
/bin/mv -- "$app" "$output_dir/OwnClip.app"
/bin/mv -- "$work_dir/OwnClip.app.dSYM" "$output_dir/OwnClip.app.dSYM"
printf 'OwnClip built in %s\n' "$output_dir"
