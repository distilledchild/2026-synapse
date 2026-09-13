#!/bin/bash
set -euo pipefail
source_root="$(cd "$(dirname "$0")/.." && pwd)"
build_root="${1:-$source_root/build}"
bash "$source_root/scripts/build.sh" "$build_root"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$source_root/Resources/Info.plist")
stage="$(mktemp -d "$build_root/package.XXXXXX")"
cp -R "$build_root/Synapse.app" "$stage/Synapse.app"
cp "$source_root/INSTALL.md" "$stage/READ-ME.md"
ln -s /Applications "$stage/Applications"
# makehybrid adds FinderInfo to bundled dylibs, invalidating their signatures.
# Create a filesystem image directly, then verify the actual mounted payload.
dmg="$build_root/Synapse-$version-arm64.dmg"
hdiutil create -volname "Synapse $version" -fs HFS+ -srcfolder "$stage" -format UDZO -ov "$dmg"
hdiutil verify "$dmg"
verification_mount="$(mktemp -d "$build_root/verify.XXXXXX")"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$verification_mount" "$dmg"
trap 'hdiutil detach "$verification_mount" >/dev/null 2>&1 || true' EXIT
codesign --verify --deep --strict "$verification_mount/Synapse.app"
cmp "$build_root/Synapse.app/Contents/Info.plist" "$verification_mount/Synapse.app/Contents/Info.plist"
cmp "$source_root/INSTALL.md" "$verification_mount/READ-ME.md"
hdiutil detach "$verification_mount"
trap - EXIT
rmdir "$verification_mount"
