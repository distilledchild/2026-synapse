# Synapse 0.4.2 — WhatsApp repeated sends and history loading

Fixes WhatsApp blocking the second Enter send after the first succeeded. A pending
history row could leave **I checked WhatsApp** active alongside **Sent**. A successful
response now resolves the matching message even if a stale history snapshot arrives
later. Genuinely unknown results still preserve the draft and require a user check.

Opening a conversation automatically loads up to **100 messages**, matching Telegram.
**Load older messages** adds up to **100 more** per click, combining cached pages
with 50-message chunks from the linked phone. Keep WhatsApp open and online on the
phone. Partial progress stays visible; a timeout offers retry. The button disappears
when all available history has been loaded and WhatsApp reports completion.

The encryption key is now read once per connection, removing a duplicate Keychain
request. Ad-hoc signed updates can still prompt again because each build has a
different app identity. See the installation guide for Allow/Always Allow details.

- [Install DMG](Synapse-0.4.2-arm64.dmg)
- [Source ZIP](Synapse-0.4.2-source.zip)
- [Install and usage guide](Synapse-local-test-guide.md)
- [SHA-256 checksums](Synapse-0.4.2-SHA256.txt)
- [WhatsApp scope and dependencies](../../native/WHATSAPP.md)

Apple Silicon/macOS 26+, version 0.4.2 build 21. Ad-hoc signed local alpha,
not notarized. Quit Synapse before replacing it in Applications. The encrypted
linked-device session is retained; reconnect in WhatsApp after upgrading.

448 automated checks/tests passed: 239 Messages, 110 Telegram, 19 private-file
guards, 55 WhatsApp Swift checks, 9 send-race checks and 16 Go tests with race
detection. The send-race fixture fails against the released 0.4.1 model and passes
against 0.4.2. Native synthetic UI checks confirmed three consecutive Enter sends
without refocusing, Shift+Enter and a multiline send, automatic 100-message loading,
manual 200/250-message totals and the final completion state.

The DMG is also mounted read-only to verify the packaged app's signature and
contents. Image creation now preserves the signed libraries without adding
Finder metadata that invalidated the previous hybrid-image payload.

The user confirmed pairing in 0.4.0. This update's actual account history and
delivery still require user validation. No real message was sent or account secret
read while developing and testing this fix. The release includes pinned dependency
licenses and excludes API credentials, login QR values, sessions, message databases
and real private message content.
