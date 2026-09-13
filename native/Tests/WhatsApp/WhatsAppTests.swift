import Foundation
import AppKit
import Vision

final class WhatsAppTestSecrets: TelegramSecretStoring {
    var values: [String: Data] = [:]
    var reads = 0
    func read(_ account: String) throws -> Data? { reads += 1; return values[account] }
    func write(_ data: Data, account: String) throws { values[account] = data }
}
@MainActor final class WhatsAppFixtureTransport: WhatsAppTransport {
    var onEvent: ((WhatsAppObject) -> Void)?
    var requests: [WhatsAppObject] = []
    var handler: ((WhatsAppObject) async throws -> WhatsAppObject)?
    func start() throws { }
    func request(_ object: WhatsAppObject) async throws -> WhatsAppObject {
        requests.append(object)
        if object["action"] as? String == "connect" { onEvent?(["event": "state", "state": "connected"]) }
        return try await handler?(object) ?? [:]
    }
    func close() async { }
}
@MainActor final class WhatsAppBatchFixture: WhatsAppTransport {
    var onEvent: ((WhatsAppObject) -> Void)?
    let chatID = "15555550124@s.whatsapp.net"
    var total = 250
    var earliestCached = 250
    var empty = false
    var deleted = Set<Int>()
    var phoneCalls = 0
    var localCalls = 0
    var failOnPhoneCall: Int?
    var duplicatePhonePage = false
    var remoteOverride: String?
    var delay: UInt64 = 5_000_000
    var limits: [Int] = []
    func start() throws { }
    func close() async { }
    func row(_ value: Int) -> WhatsAppObject {
        ["id": String(format: "%04d", value), "chat": chatID, "sender": chatID, "senderName": "Fixture",
         "text": "History \(value)", "date": Int64(1700000000), "outgoing": false, "kind": "text", "status": "sent"]
    }
    func request(_ request: WhatsAppObject) async throws -> WhatsAppObject {
        let action = request["action"] as? String
        if action == "connect" { onEvent?(["event": "state", "state": "connected"]); return [:] }
        if action == "chats" { return ["chats": [["id": chatID, "title": "History fixture", "preview": "Latest", "date": Int64(1700000000), "group": false]]] }
        guard action == "history" || action == "older" else { return [:] }
        let limit = request["limit"] as? Int ?? 100; limits.append(limit)
        if action == "older" {
            phoneCalls += 1
            try? await Task.sleep(nanoseconds: delay)
            if phoneCalls == failOnPhoneCall { throw WhatsAppFailure.historyTimeout }
            if duplicatePhonePage { return ["messages": [row(earliestCached)], "hasMore": true, "remoteState": ""] }
            earliestCached = max(1, earliestCached - 50)
            onEvent?(["event": "changed"])
        } else { localCalls += 1 }
        let before = Int(request["beforeID"] as? String ?? "") ?? (total + 1)
        let values = empty ? [] : Array(earliestCached...total).reversed().filter { $0 < before && !deleted.contains($0) }
        return ["messages": values.prefix(limit).map(row), "hasMore": values.count > limit,
                "remoteState": remoteOverride ?? (earliestCached == 1 ? "complete" : "")]
    }
}
@main struct WhatsAppTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ label: String) {
            guard value() else { fatalError("FAIL: " + label) }; count += 1; print("PASS: " + label)
        }
        func settle() async { try? await Task.sleep(nanoseconds: 100_000_000) }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("synapse-whatsapp-tests-" + UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: temp) }
        let secrets = WhatsAppTestSecrets(), storage = WhatsAppStorage(root: temp, secrets: secrets)
        let key = try storage.prepareKey(), repeated = try storage.prepareKey()
        check(key.count == 64 && key == repeated, "WhatsApp database key is random and stable in the injected secret store")
        check(secrets.values.keys.sorted() == ["database-key"], "WhatsApp requires no developer API credentials")
        check((try? FileManager.default.attributesOfItem(atPath: temp.path)[.posixPermissions] as? Int) == 0o700, "WhatsApp private folder permits only its owner")
        let qr = Array(repeating: String(repeating: "A", count: 43), count: 4).joined(separator: ",")
        let image = WhatsAppQR.image(qr)!
        let barcode = VNDetectBarcodesRequest(); barcode.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([barcode])
        check(barcode.results?.first?.payloadStringValue == qr, "WhatsApp QR renders locally and decodes without modifying the payload")
        check(WhatsAppQR.image("https://example.com") == nil && WhatsAppQR.image(String(repeating: "A", count: 3000)) == nil, "malformed or oversized QR data is rejected")
        let transport = WhatsAppFixtureTransport(), model = WhatsAppModel(transport: transport, storage: storage)
        let chatID = "15555550123@s.whatsapp.net"
        func row(_ id: Int) -> WhatsAppObject {
            ["id": String(format: "%04d", id), "chat": chatID, "sender": chatID, "senderName": "Jamie 한글", "text": "Message \(id) 👋", "date": Int64(1700000000 + id), "outgoing": false, "kind": "text", "status": "sent"]
        }
        var items = (1...150).map(row)
        var sendResponse = "sent"
        var historyFailure = false
        var phoneFailure = false
        var phoneComplete = false
        var remoteState = "complete"
        transport.handler = { request in
            switch request["action"] as? String {
            case "chats": return ["chats": [["id": chatID, "title": "Jamie 한글", "preview": "Hello 👋", "date": Int64(1700000150), "group": false]]]
            case "history":
                if historyFailure { throw WhatsAppFailure.timeout }
                let before = request["before"] as? Int64 ?? Int64.max
                let matches = items.filter { ($0["date"] as! Int64) < before }.reversed()
                let limit = request["limit"] as? Int ?? 100
                return ["messages": Array(matches.prefix(limit)), "hasMore": matches.count > limit, "remoteState": remoteState]
            case "older":
                try? await Task.sleep(nanoseconds: 20_000_000)
                if phoneFailure { throw WhatsAppFailure.historyTimeout }
                if phoneComplete { return ["messages": [], "hasMore": false, "remoteState": "complete"] }
                if !items.contains(where: { $0["id"] as? String == "0000" }) { items.insert(row(0), at: 0) }
                return ["messages": (request["beforeID"] as? String == "0000") ? [] : [row(0)], "hasMore": false, "remoteState": ""]
            case "profile":
                try? await Task.sleep(nanoseconds: 20_000_000)
                return ["data": ""]
            case "send":
                if sendResponse == "closed" { throw WhatsAppFailure.closed }
                return ["status": sendResponse]
            default: return [:]
            }
        }
        model.connect(); await settle()
        check(model.connected && model.chats.first?.title == "Jamie 한글", "connected account preserves WhatsApp names and original language")
        check(transport.requests.filter { $0["action"] as? String == "initialize" }.count == 1, "one connection initializes one encrypted helper session")
        check(!model.canSend(chatID), "empty composer cannot send")
        model.selectedID = chatID; model.loadHistory(chatID); await settle()
        check(model.histories[chatID]?.messages.count == 100 && model.histories[chatID]?.hasMore == true, "first page loads the latest 100 messages")
        model.loadHistory(chatID, older: true); await settle()
        check(model.histories[chatID]?.messages.count == 150 && model.histories[chatID]?.hasMore == false, "older pages merge without losing current history")
        items.removeFirst(); items.append(row(151)); model.refresh(); await settle()
        check(model.histories[chatID]?.messages.count == 150 && model.histories[chatID]?.messages.first?.id == "0002" && model.histories[chatID]?.messages.last?.id == "0151", "live refresh preserves older pages while applying deletions and new messages")
        model.search = "Message 2"; check(model.sortedChats.count == 1, "search matches loaded message content")
        model.search = "absent"; check(model.sortedChats.isEmpty, "search hides nonmatching conversations"); model.search = ""
        historyFailure = true; model.loadHistory(chatID, refresh: true); await settle()
        check(model.histories[chatID]?.error != nil && model.histories[chatID]?.messages.count == 150, "failed refresh preserves history and exposes retry")
        historyFailure = false; model.loadHistory(chatID, refresh: true); await settle()
        check(model.histories[chatID]?.error == nil, "retry clears the history error")
        remoteState = ""; model.loadHistory(chatID, refresh: true); await settle()
        check(model.histories[chatID]?.canRequestOlder == true, "exhausting local pages still allows a phone history request")
        model.loadHistory(chatID, older: true); model.loadHistory(chatID, older: true)
        check(model.histories[chatID]?.requestingPhone == true, "phone history request shows a waiting state")
        await settle()
        check(transport.requests.filter { $0["action"] as? String == "older" }.count == 2 && model.histories[chatID]?.messages.first?.id == "0000", "older history is prepended and a repeated empty page stops the batch")
        check(model.histories[chatID]?.messages.last?.id == "0151", "phone history preserves newer messages")
        phoneFailure = true; model.loadHistory(chatID, older: true); await settle()
        check(model.histories[chatID]?.phoneError == true && model.histories[chatID]?.requestingPhone == false && model.histories[chatID]?.messages.first?.id == "0000", "phone timeout preserves history and offers retry without claiming completion")
        phoneFailure = false; phoneComplete = true; model.loadHistory(chatID, older: true); await settle()
        check(model.histories[chatID]?.canRequestOlder == false && model.histories[chatID]?.historyNote == "All available history loaded", "explicit phone completion hides unnecessary older-message requests")
        model.loadAvatar(chatID); model.loadAvatar(chatID); await settle()
        check(transport.requests.filter { $0["action"] as? String == "profile" }.count == 1, "sidebar and header deduplicate profile requests")
        transport.onEvent?(["event": "profileChanged", "chat": chatID]); await settle()
        check(transport.requests.filter { $0["action"] as? String == "profile" }.count == 2, "profile change refreshes the cached avatar")
        model.setDraft("Hello", id: chatID); model.send(chatID); model.send(chatID); await settle()
        check(transport.requests.filter { $0["action"] as? String == "send" }.count == 1, "repeated send click submits only once")
        check(model.drafts[chatID] == "" && model.sendStatus[chatID] == "Sent", "acknowledged sends clear only the submitted draft")
        sendResponse = "unknown"; model.setDraft("Keep me", id: chatID); model.send(chatID); await settle()
        check(model.drafts[chatID] == "Keep me" && model.uncertain.contains(chatID) && !model.canSend(chatID), "unknown delivery preserves the draft and blocks duplicate sending")
        let sentCount = transport.requests.count; model.send(chatID); await settle()
        check(transport.requests.count == sentCount, "uncertain delivery never retries automatically")
        model.acknowledgeUnknown(chatID); check(model.canSend(chatID), "user can resume only after checking WhatsApp")
        sendResponse = "closed"; model.send(chatID); await settle()
        check(model.uncertain.contains(chatID), "helper disconnection after submission is treated as uncertain delivery")
        model.acknowledgeUnknown(chatID)
        items[0]["outgoing"] = true; items[0]["status"] = "unknown"
        model.loadHistory(chatID, refresh: true); await settle()
        check(model.uncertain.contains(chatID), "cached unknown sends restore the delivery check requirement")
        model.acknowledgeUnknown(chatID); model.loadHistory(chatID, refresh: true); await settle()
        check(!model.uncertain.contains(chatID), "acknowledged unknown messages do not block every refresh")
        transport.onEvent?(["event": "qr", "code": qr, "seconds": 1])
        check(model.qr == qr && !model.connected, "pairing state renders the current QR and disables sending")
        let rotated = qr.replacingOccurrences(of: "A", with: "B")
        transport.onEvent?(["event": "qr", "code": rotated, "seconds": 1])
        check(model.qr == rotated, "QR rotation replaces the previous code")
        try? await Task.sleep(nanoseconds: 1_100_000_000)
        check(model.qr == nil && model.state == "pairingExpired", "expired QR data is removed from memory and UI")
        await model.disconnect()
        check(model.chats.isEmpty && model.histories.isEmpty && model.drafts.isEmpty && model.qr == nil, "disconnect clears in-memory messages, drafts, and QR data")
        transport.onEvent?(["event": "state", "state": "connected"])
        check(!model.connected && model.chats.isEmpty, "late events cannot restore a disconnected account")
        let batch = WhatsAppBatchFixture()
        let batchModel = WhatsAppModel(transport: batch, storage: WhatsAppStorage(root: temp.appendingPathComponent("batch"), secrets: WhatsAppTestSecrets()))
        batchModel.selectedID = batch.chatID; batchModel.connect(); await settle()
        batchModel.loadHistory(batch.chatID); await settle()
        check(batchModel.histories[batch.chatID]?.messages.count == 100 && batch.phoneCalls == 2, "one cached message automatically fills to exactly 100 through two phone chunks")
        check(batchModel.histories[batch.chatID]?.messages.first?.id == "0151" && batchModel.histories[batch.chatID]?.messages.last?.id == "0250", "equal-timestamp phone chunks preserve chronological ID ordering")
        let callsAfterInitial = batch.phoneCalls
        batchModel.loadHistory(batch.chatID); batchModel.refresh(); await settle()
        check(batch.phoneCalls == callsAfterInitial && batchModel.histories[batch.chatID]?.messages.count == 100, "reopening and refreshing do not repeat the automatic phone fill")
        batchModel.loadHistory(batch.chatID, older: true); batchModel.loadHistory(batch.chatID, older: true); await settle()
        check(batchModel.histories[batch.chatID]?.messages.count == 200 && batch.phoneCalls == 4, "one older click adds exactly 100 across cached and phone chunks without duplicate requests")
        batch.total = 251; batchModel.refresh(); await settle()
        check(batchModel.histories[batch.chatID]?.messages.count == 201 && batchModel.histories[batch.chatID]?.messages.first?.id == "0051", "refresh retains the previously loaded boundary when a new message arrives")
        batch.deleted.insert(51); batchModel.refresh(); await settle()
        check(batchModel.histories[batch.chatID]?.messages.count == 200 && batchModel.histories[batch.chatID]?.hasMore == true, "deleting the loaded boundary preserves access to older cached messages")
        batchModel.loadHistory(batch.chatID, older: true); await settle()
        check(batchModel.histories[batch.chatID]?.messages.count == 250 && batchModel.histories[batch.chatID]?.canRequestOlder == false, "final short batch stops at the phone's explicit end of history")
        check(batch.limits.allSatisfy { (1...100).contains($0) } && batch.limits.contains(49), "partial chunks request only the remaining messages and retain overflow in the cache")
        await batchModel.disconnect()
        let delayed = WhatsAppBatchFixture(); delayed.empty = true
        let delayedModel = WhatsAppModel(transport: delayed, storage: WhatsAppStorage(root: temp.appendingPathComponent("delayed"), secrets: WhatsAppTestSecrets()))
        delayedModel.selectedID = delayed.chatID; delayedModel.connect(); await settle()
        delayedModel.loadHistory(delayed.chatID); await settle()
        check(delayed.phoneCalls == 0 && delayedModel.histories[delayed.chatID]?.initialFillDone == false, "empty initial sync waits for a real history anchor without sending phone requests")
        delayed.empty = false; delayed.failOnPhoneCall = 2; delayed.onEvent?(["event": "changed"]); await settle()
        check(delayedModel.histories[delayed.chatID]?.messages.count == 51 && delayedModel.histories[delayed.chatID]?.phoneError == true, "late initial sync fills automatically and preserves a successful chunk before a timeout")
        let failedCalls = delayed.phoneCalls; delayedModel.refresh(); await settle()
        check(delayed.phoneCalls == failedCalls && delayedModel.histories[delayed.chatID]?.error != nil, "background refresh preserves the timeout explanation without automatically retrying the phone")
        delayed.failOnPhoneCall = nil; delayedModel.loadHistory(delayed.chatID, older: true); await settle()
        check(delayedModel.histories[delayed.chatID]?.messages.count == 151 && delayedModel.histories[delayed.chatID]?.error == nil, "manual retry adds the next 100 after a partial automatic batch")
        await delayedModel.disconnect()
        let repeatedPage = WhatsAppBatchFixture(); repeatedPage.duplicatePhonePage = true
        let repeatedModel = WhatsAppModel(transport: repeatedPage, storage: WhatsAppStorage(root: temp.appendingPathComponent("repeat"), secrets: WhatsAppTestSecrets()))
        repeatedModel.selectedID = repeatedPage.chatID; repeatedModel.connect(); await settle()
        repeatedModel.loadHistory(repeatedPage.chatID); await settle()
        check(repeatedPage.phoneCalls == 1 && repeatedModel.histories[repeatedPage.chatID]?.messages.count == 1 && repeatedModel.histories[repeatedPage.chatID]?.remoteState == "noAdditional", "a repeated phone cursor stops automatic loading without fabricated messages")
        await repeatedModel.disconnect()
        if CommandLine.arguments.count > 1 {
            let client = WhatsAppClient(executable: URL(fileURLWithPath: CommandLine.arguments[1]))
            try client.start()
            let response = try await client.request(["action": "initialize", "root": temp.path, "key": key])
            check(response["ready"] as? Bool == true, "real Go helper initializes SQLCipher and whatsmeow without connecting an account")
            let empty = try await client.request(["action": "chats"])
            check((empty["chats"] as? [WhatsAppObject])?.isEmpty == true, "real helper returns an empty encrypted cache without fabricated conversations")
            await client.close()
            do { _ = try await client.request(["action": "chats"]); check(false, "closed helper accepted a request") }
            catch { check(error as? WhatsAppFailure == .closed, "closed helper rejects further requests") }
            let priorReads = secrets.reads
            let restored = try storage.prepareKey()
            check(restored == key && secrets.reads == priorReads + 1, "an existing encrypted cache reads Keychain exactly once per connection")
            let invalidSecrets = WhatsAppTestSecrets(); invalidSecrets.values["database-key"] = Data([1])
            do { _ = try WhatsAppStorage(root: temp, secrets: invalidSecrets).prepareKey(); check(false, "malformed key accepted") }
            catch { check(error as? WhatsAppFailure == .keychain && invalidSecrets.values["database-key"] == Data([1]), "a malformed existing key is rejected without replacing it") }
            let lostKey = WhatsAppStorage(root: temp, secrets: WhatsAppTestSecrets())
            do { _ = try lostKey.prepareKey(); check(false, "existing database key was regenerated") }
            catch { check(error as? WhatsAppFailure == .keychain, "missing key for an existing database is not silently regenerated") }
        }
        print("SUCCESS: \(count) WhatsApp Swift checks; synthetic data only, no account linked or messages sent")
    }
}
