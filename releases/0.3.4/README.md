# Synapse 0.3.4 — Contact registration notices

A contact joining Telegram no longer appears as an unsupported incoming message.
Synapse shows a centered notice with the existing contact name and date, uses
Joined Telegram in the inbox, and excludes the event from the loaded-message
count. Pagination and updates preserve the event without hiding older messages.

- [Install DMG](Synapse-0.3.4-arm64.dmg)
- [Source ZIP](Synapse-0.3.4-source.zip)
- [Install and usage guide](Synapse-local-test-guide.md)
- [SHA-256 checksums](Synapse-0.3.4-SHA256.txt)

Apple Silicon, macOS 26+. Build 17, ad-hoc signed, not notarized. Runtime
dependencies and licenses are bundled. No API credentials, session data, message
databases, real messages, or authentication screenshots are included.

356 automated checks passed: 239 existing, 101 Telegram, 16 sensitive-file checks.
Regression tests cover registration-only history, mixed real messages, pagination,
live updates, content replacement, deletion, and preservation of unsupported
real messages. UI validation uses a synthetic contact and synthetic content.
