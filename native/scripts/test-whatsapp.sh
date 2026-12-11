#!/bin/bash
set -euo pipefail
source_root="$(cd "$(dirname "$0")/.." && pwd)"
build_root="${1:-$source_root/build}"
cd "$source_root/WhatsAppBridge"
go test -race ./...
go build -mod=readonly -o "$build_root/whatsapp-helper-tests" .
swiftc -module-cache-path "$build_root/module-cache" -target arm64-apple-macosx13.0 -parse-as-library \
 "$source_root/Sources/SendTypes.swift" "$source_root/Sources/PhotoFile.swift" "$source_root/Sources/Telegram/TelegramSecurity.swift" \
 "$source_root/Sources/WhatsApp/WhatsAppTypes.swift" "$source_root/Sources/WhatsApp/WhatsAppClient.swift" "$source_root/Sources/WhatsApp/WhatsAppModel.swift" \
 "$source_root/Tests/WhatsApp/WhatsAppTests.swift" -o "$build_root/whatsapp-tests" -framework SwiftUI -framework AppKit -framework Security
"$build_root/whatsapp-tests" "$build_root/whatsapp-helper-tests"

swiftc -module-cache-path "$build_root/module-cache" -target arm64-apple-macosx13.0 -parse-as-library \
 "$source_root/Sources/SendTypes.swift" "$source_root/Sources/PhotoFile.swift" "$source_root/Sources/Telegram/TelegramSecurity.swift" \
 "$source_root/Sources/WhatsApp/WhatsAppTypes.swift" "$source_root/Sources/WhatsApp/WhatsAppClient.swift" "$source_root/Sources/WhatsApp/WhatsAppModel.swift" \
 "$source_root/Tests/WhatsApp/WhatsAppSendRaceTests.swift" -o "$build_root/whatsapp-send-race-tests" -framework SwiftUI -framework AppKit -framework Security
"$build_root/whatsapp-send-race-tests"

swiftc -module-cache-path "$build_root/module-cache" -target arm64-apple-macosx13.0 -parse-as-library \
 "$source_root/Sources/SendTypes.swift" "$source_root/Sources/PhotoFile.swift" "$source_root/Sources/Telegram/TelegramSecurity.swift" \
 "$source_root/Sources/WhatsApp/WhatsAppTypes.swift" "$source_root/Sources/WhatsApp/WhatsAppClient.swift" "$source_root/Sources/WhatsApp/WhatsAppModel.swift" \
 "$source_root/Tests/WhatsApp/WhatsAppLiveUpdateTests.swift" -o "$build_root/whatsapp-live-update-tests" -framework SwiftUI -framework AppKit -framework Security
"$build_root/whatsapp-live-update-tests"
