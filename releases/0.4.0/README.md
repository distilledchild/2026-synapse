# Synapse 0.4.0 — WhatsApp local alpha

WhatsApp joins Messages and Telegram in the native app and combined inbox. Link
one personal account with a QR code, view synced conversations and photos, search
loaded messages, and send text or one JPG/PNG photo. No developer API key is
required. WhatsApp session data, messages and photos are encrypted in SQLCipher;
the encryption key stays in macOS Keychain.

- [Install DMG](Synapse-0.4.0-arm64.dmg)
- [Source ZIP](Synapse-0.4.0-source.zip)
- [Install and usage guide](Synapse-local-test-guide.md)
- [SHA-256 checksums](Synapse-0.4.0-SHA256.txt)
- [WhatsApp scope and dependencies](../../native/WHATSAPP.md)
- [Version policy](../../doc/versioning.md)

Apple Silicon/macOS 26+, build 19. Ad-hoc signed local alpha, not notarized.
whatsmeow is an unofficial connector; this is not the final 1.0.0 release.

410 checks/tests passed: 239 Messages checks, 110 Telegram checks, 19 private-file
guards, 32 WhatsApp Swift checks and 10 Go tests with race detection. Native UI
checks verified QR rendering, names/photos, Enter/Shift+Enter, combined inbox
selection and loaded-message search. A temporary device received a live WhatsApp
QR challenge without linking an account or reading/sending messages. Actual phone
pairing, history sync and delivery still require user validation.

The release includes pinned dependency licenses and contains no API credentials,
login QR values, sessions, message databases or real private message content.
