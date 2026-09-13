# Synapse 0.3.5 — Empty conversation controls

Telegram conversations without real messages hide the history toolbar and
zero-message count, leaving the dated registration notice. Synapse checks past
registration-only pages automatically so older real messages remain accessible.
Normal conversations keep their history controls. Failed checks offer a retry.

- [Install DMG](Synapse-0.3.5-arm64.dmg)
- [Source ZIP](Synapse-0.3.5-source.zip)
- [Install and usage guide](Synapse-local-test-guide.md)
- [SHA-256 checksums](Synapse-0.3.5-SHA256.txt)

Apple Silicon, macOS 26+. Build 18, ad-hoc signed, not notarized. Runtime
dependencies and licenses are bundled. No API credentials, session data, message
databases, real messages, or authentication screenshots are included.

365 automated checks passed: 239 existing, 110 Telegram, 16 sensitive-file checks.
Synthetic UI validation covered notice-only history, mixed real messages, history
completion, switching back to notices, and a failed load with successful retry.
