# Synapse 0.4.3 — Messages, Telegram and WhatsApp

For Apple Silicon Macs running macOS 26 or later. The bundled Telegram runtime requires macOS 26.

## WhatsApp

Choose **WhatsApp → Link with QR code**. No developer API key is required. On your
phone, open WhatsApp → Settings → Linked devices → Link a device and scan the QR.
Allow Synapse's encryption key in macOS Keychain if requested.

The native inbox supports existing conversations, names, synced history, text and
one JPG/PNG photo up to 20 MB. Text alongside a photo becomes its caption. Use
**All** to search across connected services. History is limited to what WhatsApp
syncs to the linked device. Unknown send results keep your draft; check WhatsApp
before sending again.

This is an experimental connection through the unofficial whatsmeow library.
Session data and cached photos are encrypted in the private WhatsApp database on
this Mac. Disconnect retains the encrypted session; revoke it in WhatsApp's
Linked devices settings. Pairing was confirmed by the user in 0.4.0; this update's
conversation-refresh fix still needs validation with the user's account.
See `native/WHATSAPP.md` in the source ZIP for limits and dependency details.

## Live updates and the 0.4.3 fix

WhatsApp and Telegram receive updates as events. WhatsApp groups rapid UI change
notifications over 150 ms; it does not fetch new messages on a minutes-long batch
schedule. Apple Messages checks this Mac's local database every five seconds.

Version 0.4.3 fixes an outdated conversation body after switching chats. Incoming
messages and messages sent on the phone could update the sidebar while the body
kept an older in-memory copy when reopened. Opening a chat now rereads the current
cache and retains the older history and draft you already loaded or wrote.

The orange history-timeout notice concerns a request for older messages from the
phone. It does not mean live updates use that request. An active history request
can delay the body refresh until it finishes or times out. Reopening after an old
timeout reads the latest cached messages without retrying that phone request.

## Telegram

Select **Telegram** in the top platform selector. Enter your API ID and API hash,
then choose **Log in with QR code**. On your phone, open Telegram → Settings →
Devices → Link Desktop Device and scan the QR. Complete two-step verification if
requested. Phone/code login remains available. API credentials and the database
key stay in macOS Keychain; codes/passwords are not saved by Synapse. The encrypted
session database and downloaded media are outside the repository in
`~/Library/Application Support/Synapse/Telegram`. Downloaded media files are not
separately encrypted. Logs do not contain Telegram requests or responses.

Use **All** for a combined inbox and search of loaded messages. Telegram supports
main-list cloud chats, names/profile photos, history, live updates, text and one
JPG/PNG photo up to 20 MB. Your text remains after sending a photo. Read/typing
states are forwarded. Secret chats, archived folders, calls, multiple accounts,
and outgoing edits/reactions/deletions are not implemented. Disconnect retains
the encrypted login session; revoke sessions in the official Telegram app when
needed. This is an independent Telegram client.

## Telegram contact registration notices

A contact joining Telegram is displayed as a centered, dated notice, not an
incoming message bubble. It is excluded from the loaded-message count. An inbox
preview says **Joined Telegram**. History pagination still includes the notice
so older real messages remain accessible. Unsupported real messages retain their
readable fallback.

Conversations without real messages hide the history toolbar and zero-message
count. A registration-only page is checked automatically for older real messages;
if any are found, the normal history controls appear. A failed check offers
**Retry history** instead of treating the conversation as empty.

## Link previews

Link thumbnails load automatically from Telegram’s local cache. When Telegram
requires confirmation, selecting a preview shows the exact address first.
Choose **Open link** to continue or **Cancel** to stay in Synapse.

## WhatsApp photos, business messages and older history

Profile photos appear automatically for visible conversations when WhatsApp makes
those photos available. Saved and verified business names are retained. Business
message bodies and their photos/video thumbnails now appear in the conversation;
existing cached messages are updated when you reconnect after installing 0.4.3.
Video playback and business-button actions still open in the official app.

Opening a WhatsApp conversation automatically loads up to **100 messages**, the
same default batch size as Telegram. If only one message is cached, Synapse asks
your phone for the rest. **Load older messages** adds up to **100 more** per click.
Keep WhatsApp open and online on the phone. A short conversation shows only its
available messages. Partial batches stay visible if the phone stops responding;
use Retry history to continue. New messages and deleted messages do not discard
the older history you already loaded. If WhatsApp explicitly reports completion,
the button hides. Some history may remain accessible only in the phone app.

## WhatsApp repeated Enter sends

Version 0.4.2 fixes a race where the temporary pending message reached the inbox
before its successful send response. The screen could show **Sent** alongside
**I checked WhatsApp**, blocking the next Enter send. The successful response now
resolves that exact message, including stale history snapshots, so subsequent
messages send normally. A genuinely unknown result still preserves the draft and
requires checking WhatsApp before another send.

## Why Keychain asks again

The prompt grants access to the key encrypting your WhatsApp cache. Use your Mac
login keychain password. **Allow** is for one access; **Always Allow** remembers
the current app. Version 0.4.2 removes a duplicate key read during connection.
These local alpha builds use ad-hoc signing, which changes the app's recognized
identity on rebuild, so a newer version may ask again even after Always Allow.
This is not a request for your WhatsApp verification code. The key remains in
Keychain and is not copied into the source or installer.

See [Apple's prompt explanation](https://support.apple.com/en-ie/guide/keychain-access/kyca1243/mac)
and [code-signing identity documentation](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).

## Install and connect Apple Messages

1. Open `Synapse-0.4.3-arm64.dmg` and drag Synapse into Applications. Quit the existing app before replacing it.
2. Open Synapse and choose **Connect Messages**.
3. If requested, enable Synapse in **System Settings → Privacy & Security → Full Disk Access**, then quit and reopen the app.
4. Allow Messages Automation access to read participant names and send messages. Contacts access provides a fallback for names.

This is an ad-hoc signed, unnotarized test build. Replacing it may require re-enabling the same app's existing access permissions.

## Conversation history and search

- The inbox starts with the latest 2,000 messages across conversations.
- Opening a conversation loads its latest 1,000 messages. Any additional messages already in the inbox remain visible.
- Choose **Load older messages** to add the preceding 1,000 messages. Continue until **All local history loaded** appears. There is no fixed 2,000-message cap on the conversation.
- **Latest** returns to the newest message. Loading older messages shows the boundary with the previously loaded history so you can continue scrolling backward.
- Search filters the conversation list and highlights matching messages, while keeping the entire loaded conversation visible. **Next match** moves between text matches.
- Search covers loaded messages, including the history you have loaded. It does not search unloaded history or download missing messages from iCloud.
- Five-second inbox refreshes retain older loaded history. Messages and history remain in memory and are cleared on disconnect or app exit.

Only messages present in this Mac's Messages database are available. Reaction and system-event rows are not counted as ordinary message bubbles. Images appear when their local attachments are available.

## Names and language

The interface, help, permission descriptions, errors, sample conversations, and accessibility labels are in English. Actual message text and saved contact names keep their original language.

Names come from Apple Messages, with authorized Contacts access as a fallback. Unsaved numbers remain numbers. Synapse does not provide custom names or modify Contacts. Changing a displayed name never changes the conversation's send target.

## Compose and send

- **Enter** sends; **Shift+Enter** inserts a new line. Enter confirms active input-method composition before sending.
- The composer starts at one line and grows as you type.
- Use **+** to select one JPG, PNG, HEIC, GIF, or WebP photo, up to 20 MB. Check the preview and choose **Send photo**. Typed text remains available to send separately.
- **Sent to Messages** means Messages accepted the request. Check delivery in Apple Messages.
- If a result is unknown, check Messages before manually retrying. Synapse does not retry automatically.
- Drafts exist only in memory and are cleared on disconnect or exit. Imported databases and sample mode never send real messages.

Existing iMessage, SMS, and RCS conversations are supported. New conversations, video and general file sending, reactions, editing, deletion, and a persistent outbox are not implemented. SMS/RCS depend on Messages and the iPhone's forwarding and connection settings.

## Validation

457 automated checks/tests passed: 55 WhatsApp Swift checks, 9 WhatsApp send-race checks, 9 WhatsApp live-update checks, 16 Go tests with the race detector, 110 Telegram checks, 19 credential-file guard checks, plus 44 database/body checks, 54 text-send checks, 31 Contacts checks, 29 Messages-name checks, 21 history checks, 21 composer/image checks, 24 photo-send checks, and 15 status-bar layout checks.

The 0.4.3 live-update fixture reproduces the stale-body bug against the 0.4.2 model.
Native UI verification confirms that phone-sent and incoming synthetic messages
appear when reopening the chat, the previous 200 messages and unsent draft remain,
and subsequent events update the open body. No real account traffic was generated.

The send-race fixture reproduced the second-send failure against the released
0.4.1 model and passes with 0.4.2. Native synthetic UI verification confirmed
three consecutive Enter sends without refocusing the composer, Shift+Enter
followed by sending the multiline draft, and automatic 100-message loading with
manual pages reaching 200 and then the final 250. No real messages were sent.

Packaging verifies both the DMG checksum and the signature of the app mounted
from the image. Direct filesystem-image creation avoids Finder metadata that the
previous hybrid-image path added to signed libraries.

History checks cover scoped queries, duplicate/shared joins, exclusive cursors, equal timestamps, concurrent new messages, attachment pages, retries, stale results after disconnect, draft preservation, and retaining older pages during refresh. Original Korean and emoji text remain unchanged.

The installed production app was checked with real local history: conversation loading, repeated older pages through the earliest available messages, full conversation context during search, link thumbnails, English UI, and unchanged contact names/numbers. No real messages or photos were sent during validation.

Synthetic UI checks also verified thumbnail rendering, replacement with an
uncached image, restored images, link confirmation/cancellation, and direct open
requests. The UI fixture captures open requests without launching a browser.

Empty-conversation UI checks confirmed that the history toolbar and zero-message
count disappear, return when a real message is added, and disappear again when
only the registration notice remains. History errors keep a working retry action.

Telegram tests and UI checks use synthetic data, including QR decoding, token rotation, resend deadlines, two-step verification, and actual bundled TDLib startup/close. Real Telegram login and end-to-end delivery remain unverified. Other macOS versions, every attachment format, and every permission revocation path are also outside these checks.

## Build from source

Unzip `Synapse-0.4.3-source.zip` and run from its root:

```sh
bash native/scripts/test.sh
bash native/scripts/build.sh
bash native/scripts/package.sh
```

Go 1.26+ is required to build WhatsApp. See `native/WHATSAPP.md` and `native/TELEGRAM.md` for pinned dependencies. Build output is in `native/build/`. The source archive excludes local databases, attachments, diagnostic probes, and application backups.

## 0.2.10: Stable composer position during refresh

A refresh spinner previously changed the status bar from 37 pt to 40 pt and back, moving the composer above it by 3 pt. Its 16 × 16 pt slot is now reserved while idle as well as while loading. Status text stays on one line. The bar measures 40 pt in both states across 540, 800, and 1,100 pt widths. Auto-refresh, message history, and composing behavior are unchanged.
