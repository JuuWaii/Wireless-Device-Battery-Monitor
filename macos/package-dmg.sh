#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app="dist/无线设备电量监控.app"
plist="$app/Contents/Info.plist"
read_key() {
    /usr/libexec/PlistBuddy -c "Print :$1" "$plist"
}
version=$(read_key CFBundleShortVersionString)
binary=$(read_key CFBundleExecutable)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid app version" >&2; exit 1; }
[[ "$(read_key WDBMSourceRevision)" == "$(git rev-parse HEAD)" ]] || {
    echo "Rebuild the app from the current clean commit before packaging." >&2
    exit 1
}

filename="Wireless-Device-Battery-Monitor-macOS-$version-universal.dmg"
stage=$(mktemp -d "${TMPDIR:-/tmp}/wdbm-dmg.XXXXXXXX")
mounted=0
cleanup() {
    if (( mounted )); then
        hdiutil detach "$stage/mount" || return
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
mkdir "$stage/image" "$stage/mount" "$stage/release"
ditto "$app" "$stage/image/$(basename "$app")"
ln -s /Applications "$stage/image/Applications"
cp LICENSE macos/THIRD-PARTY-NOTICES "$stage/image/"
image="$stage/release/$filename"
hdiutil create -volname "Wireless Battery $version" -srcfolder "$stage/image" -format UDZO "$image"
hdiutil verify "$image"
hdiutil attach "$image" -readonly -nobrowse -mountpoint "$stage/mount"
mounted=1
installed="$stage/mount/$(basename "$app")"
test "$(readlink "$stage/mount/Applications")" = /Applications
codesign --verify --deep --strict "$installed"
architectures=$(lipo -archs "$installed/Contents/MacOS/$binary")
for arch in arm64 x86_64; do
    [[ " $architectures " == *" $arch "* ]] || { echo "Missing $arch slice" >&2; exit 1; }
done
diff -qr "$app" "$installed"
hdiutil detach "$stage/mount"
mounted=0
(
    cd "$stage/release"
    shasum -a 256 "$filename" > SHA256SUMS
    shasum -a 256 -c SHA256SUMS
)
mkdir -p dist/installers
cp "$image" "$stage/release/SHA256SUMS" dist/installers/
echo "Created dist/installers/$filename"
