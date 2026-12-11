# WhatsApp integration — 0.4.3 local alpha

Synapse adds personal WhatsApp conversations to the native inbox using
[whatsmeow](https://github.com/tulir/whatsmeow), an unofficial implementation of
WhatsApp's linked-device protocol. It is not the WhatsApp Business Cloud API and
needs no developer API key. This experimental connector can require updates or
re-pairing when WhatsApp changes its protocol; official-client compatibility and
account acceptance are not guaranteed.

## Connect

1. Install Synapse 0.4.3 and choose **WhatsApp**.
2. Choose **Link with QR code**. Allow Synapse to store/access its local encryption
   key in macOS Keychain if prompted.
3. On your phone, open WhatsApp → Settings → Linked devices → Link a device and
   scan the QR shown in Synapse. Never send the QR or session credentials in chat.
4. Conversations appear as WhatsApp syncs history. The QR rotates automatically;
   an expired QR has an explicit retry action.

**Disconnect** closes the local connection and clears in-memory drafts while
retaining the encrypted linked-device session for reconnecting. To revoke the
session, remove the device in the official WhatsApp app's Linked devices screen.
A logout invalidates the old account's cached conversation data before re-pairing.

## Live updates and reopening conversations

WhatsApp uses incoming connection events rather than a periodic polling job.
The helper writes received messages and receipts to the encrypted cache, then
coalesces UI change notifications over 150 ms. The native app refreshes the inbox
and the selected conversation from that cache. Telegram also receives events;
Apple Messages checks the local Messages database every five seconds.

In 0.4.2, messages received while another chat was selected updated the sidebar,
but reopening an already loaded conversation reused its stale in-memory body.
Version 0.4.3 rereads that conversation's current cache when it opens, preserving
the older loaded boundary and drafts. Phone-sent messages, incoming replies,
edits and deletions received while away are then reflected in the body.

Older-history retrieval is a separate request to the primary phone. A body refresh
can wait behind an active older-history request until it completes or times out;
that does not mean live messages are fetched periodically. The history timeout
notice refers to older history. A previous timeout does not prevent reopening
from reading new messages already in the cache or trigger an automatic phone retry.

## Implemented scope

- One personal account; existing private and group conversations.
- Native WhatsApp tab and **All** inbox with search across loaded message text.
- Names from WhatsApp contact/profile/history data. Phone/LID aliases merge into
  one conversation when WhatsApp provides the mapping. Unknown phone numbers stay
  numbers; no custom naming or contact edits are introduced.
- Profile photos appear in the WhatsApp list, conversation header and All inbox.
  Visible rows fetch at most two profiles at a time. Avatars are encrypted cache
  blobs, with initials used for missing or privacy-restricted photos. Verified
  business names are refreshed; the official service conversation is WhatsApp.
- Initial linked-device history sync, 100-message local pages, and live updates.
  Opening a conversation automatically fills up to **100 messages**, matching
  Telegram's default page size, even when initial sync cached only one message.
  **Load older messages** adds up to **100 more** per click. Local pages and the
  phone's recommended 50-message chunks are combined until the target is reached.
  Excess downloaded messages stay cached for the next batch. Same-time cursors,
  duplicates, new messages and deletion at the loaded boundary preserve ordering.
  Requests go to the user's own phone and do not send a chat message to anyone.
  Keep WhatsApp open and online on the phone. Partial progress is shown immediately.
  Empty initial sync waits for an anchor; late history starts the automatic fill.
  Repeated cursors, no progress, timeouts or a bounded number of phone requests
  stop the batch with a manual continuation/retry. Background refresh never
  retries a failed phone request. Only explicit completion marks history finished;
  WhatsApp may keep older history accessible only on the phone.
- Incoming text, ordinary photos, hydrated business templates, interactive cards,
  button/list message bodies, and video captions/thumbnails. Buttons are displayed
  as text; actions and video playback use the official app. Old unsupported cache
  entries are reinterpreted on startup, retaining edits/deletions and receipts.
- Photos are loaded on demand, with retry. Nested template photos use the same
  encrypted media cache; an embedded preview can be used if an older full-size
  photo has expired. Unavailable previews offer retry and Open in WhatsApp.
- Text or one JPG/PNG photo up to 20 MB, with typed text used as its caption.
  **Enter** sends; **Shift+Enter** adds a line; active IME composition is preserved.
- Acknowledged, delivered and read status where WhatsApp reports them. An unknown
  send outcome keeps the draft and requires checking WhatsApp before another send.
  Submission IDs are persisted before sending; there is no automatic resend.
  Successful replies reconcile their exact message ID with pending history rows,
  so a temporary unknown row cannot block the second or subsequent Enter send.
  An acknowledgement never clears a different unresolved cached message.
- Incoming deletion and text/caption edits, including changes received before
  historical messages. Deleted messages do not reappear on a history reload.
- View-once and disappearing content is represented by a notice; its body/media
  is not retained. Empty protocol messages and reactions do not become fake text.

Not implemented: calls, outgoing edits/deletions/reactions,
multiple accounts, statuses/channels/broadcasts, general file or video sending,
read/typing updates sent from Synapse, arbitrary unhydrated localization templates,
or full video playback. Those actions remain in the official WhatsApp app.

## Private data and process boundaries

- The 256-bit database key is stored in macOS Keychain under the dedicated
  WhatsApp service, without iCloud synchronization. There is no embedded API key.
- Session credentials, message records, media and operation IDs are encrypted
  using SQLCipher in `~/Library/Application Support/Synapse/WhatsApp/whatsapp.db`.
  The directory is owner-only and excluded from backups. Downloaded photos are
  encrypted database blobs; Synapse does not write them as plaintext files.
- QR values live in memory, expire, and are cleared when pairing finishes or the
  connection closes. No external QR rendering service is used.
- The app starts one bundled Go helper. Requests, keys, and responses use anonymous
  stdin/stdout pipes, never command-line arguments or network listening ports.
  Bounded concurrent requests keep photo download latency out of history reads.
- Server errors are mapped to fixed user-facing messages. Library logging is
  disabled and helper stderr is discarded; no private payload is written to logs.
- The app verifies its signature and the helper's signed SHA-256 manifest before
  starting the helper. Shutdown is bounded even during network failures.
- Git guards reject session/cache folders, databases and QR credential literals,
  including source ZIP members. Build and diagnostic output remains ignored.

## Keychain prompts in local alpha builds

WhatsAppStorage reads the encryption key exactly once per connection, reusing that
result to check an existing cache. Missing or malformed keys never trigger silent
replacement. This removes the duplicate read that could show two one-time access
prompts in 0.4.1. Encryption and Keychain access controls remain unchanged.

**Allow** authorizes a single access; **Always Allow** permits subsequent accesses
by that recognized app. The current ad-hoc signature uses a designated requirement
bound to the executable's hash. Each rebuilt alpha can therefore require approval
again, even after Always Allow on an earlier version. Stable distribution signing
is needed for a consistent app identity across releases. The prompt requests the
Mac login keychain password, not a WhatsApp verification code.

Sources: [Apple Keychain access prompts](https://support.apple.com/en-ie/guide/keychain-access/kyca1243/mac),
[Apple code-signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).

## Dependencies and reproduction

- Go **1.26.0** or later is required to build the helper; users do not install Go.
- whatsmeow **v0.0.0-20260909164725-b25a56d63729**, revision
  [`b25a56d63729`](https://github.com/tulir/whatsmeow/tree/b25a56d63729), MPL-2.0.
- go-sqlcipher/v4 **v4.4.2**, with SQLCipher and crypto code statically included.
- Every dependency version and checksum is pinned in `WhatsAppBridge/go.mod` and
  `go.sum`. Dependencies are unmodified. Their license notices and version list
  are bundled in the app's `Contents/Resources/WhatsAppLicenses` and
  `WhatsAppDependencies.txt`. The exact source is obtainable via `go mod download`
  from the included source directory and the upstream repositories.

```sh
bash native/scripts/test.sh
bash native/scripts/package.sh
```

The existing bundled Telegram runtime makes this release Apple Silicon/macOS 26+.
The package is ad-hoc signed and is a local alpha, not the final 1.0.0 release.

## Validation

Synthetic tests cover encrypted database reopening, wrong-key rejection, private
permissions, real SQLCipher/whatsmeow initialization, QR decoding/rotation/expiry,
native helper IPC, history cursors and refresh, edits/deletions, alias merging,
receipt ordering, duplicate/uncertain sends and stale events after disconnect.
Additional regressions cover business content, existing-cache upgrades, video
previews, profile URL limits, phone history requests and completion, timeouts and
avatar request deduplication. Nine send-race checks reproduce an in-flight history
update before the acknowledgement, stale pending snapshots, repeated sends,
genuinely unknown outcomes and unrelated unresolved messages. The released 0.4.1
model fails the second-send regression; the updated model passes. The Go suite
runs with the race detector. UI checks cover QR, names, photos, Enter/Shift+Enter,
combined inbox selection and text search. The 0.4.2 native fixture also confirmed
three consecutive Enter sends without refocusing, a multiline send, automatic
100-message loading, manual 200/250-message totals and completion hiding the button.

Nine additional 0.4.3 checks cover offscreen updates, reopening, phone-sent and
incoming messages, retained older pages/drafts, edits/deletions and reopening after
a phone-history timeout. Four assertions fail against the released 0.4.2 model
and all nine pass with the fix. Native UI verification loads 200 messages, switches
to another chat, receives synthetic phone messages, then reopens with 202 messages
and the original draft. Two more events update the open body to 204 messages.

A temporary unpaired device completed a live WhatsApp connection and received the
expected QR challenge. The challenge was not logged or saved, and no account was
linked. The user subsequently confirmed successful pairing in 0.4.0. History,
send and reopening paths are covered with synthetic tests; actual account results
for 0.4.3 still require user validation. No real messages were sent
or account secrets read while developing this fix.
