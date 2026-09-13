#!/bin/bash
set -euo pipefail
source_root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$source_root/build/Synapse.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/WhatsAppLicenses"
cd "$source_root/WhatsAppBridge"
CGO_ENABLED=1 GOOS=darwin GOARCH=arm64 go build -mod=readonly -trimpath -ldflags='-s -w' -o "$app/Contents/MacOS/SynapseWhatsApp" .
codesign --force --sign - --timestamp=none --options runtime "$app/Contents/MacOS/SynapseWhatsApp"
python3 "$source_root/scripts/bundle-whatsapp.py" "$app"
