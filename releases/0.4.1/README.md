# Synapse 0.4.1 — WhatsApp photos and older history

This update adds profile photos to the WhatsApp list, conversation header and
All inbox, refreshes verified business names and correctly labels the official
WhatsApp conversation. Business templates, interactive message bodies and nested
photos are displayed, along with video captions and embedded thumbnails.
Previously cached unsupported messages are reinterpreted on startup.

**Load older messages** reads cached history first, then requests the preceding
50 messages from the linked phone. Keep WhatsApp open and online on the phone.
Timeouts preserve the conversation and allow retry. Explicit completion removes
the button; phone-only history is identified separately.

- [Install DMG](Synapse-0.4.1-arm64.dmg)
- [Source ZIP](Synapse-0.4.1-source.zip)
- [Install and usage guide](Synapse-local-test-guide.md)
- [SHA-256 checksums](Synapse-0.4.1-SHA256.txt)
- [WhatsApp scope and dependencies](../../native/WHATSAPP.md)

Apple Silicon/macOS 26+, version 0.4.1 build 20. Ad-hoc signed local alpha,
not notarized. Quit Synapse before replacing it in Applications. The encrypted
linked-device session is retained; reconnect in the WhatsApp tab after upgrading.
Video playback and business-button actions remain in the official WhatsApp app.

423 automated checks/tests passed: 239 Messages, 110 Telegram, 19 private-file
guards, 40 WhatsApp Swift checks and 15 Go tests with race detection. Synthetic
native UI verification covered profile photos in all three locations, message
photos, older-history prepend, completion and navigation with retained history.
The user confirmed pairing in 0.4.0; actual account photos and the phone-history
response require validation after installing this update. No real messages were
sent or account credentials read while developing or testing this fix.

The release includes pinned dependency licenses and contains no API credentials,
login QR values, sessions, message databases or real private message content.
