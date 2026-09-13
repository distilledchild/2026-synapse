import Foundation
import AppKit

private final class RaceSecrets: TelegramSecretStoring {
    var values: [String: Data] = [:]
    func read(_ account: String) throws -> Data? { values[account] }
    func write(_ data: Data, account: String) throws { values[account] = data }
}
@MainActor private final class SendRaceTransport: WhatsAppTransport {
    var onEvent: ((WhatsAppObject) -> Void)?
    let chatID = "15555550125@s.whatsapp.net"
    var messages: [WhatsAppObject] = []
    var submissions = 0
    var pendingSnapshots = 0
    var outcome = "sent"
    init() { messages = [row(1, outgoing: false, status: "sent")] }
    func row(_ number: Int, outgoing: Bool, status: String) -> WhatsAppObject {
        ["id": String(format: "%04d", number), "chat": chatID, "sender": chatID, "senderName": "Fixture",
         "text": "Synthetic message \(number)", "date": Int64(1700000000 + number), "outgoing": outgoing, "kind": "text", "status": status]
    }
    func start() throws { }
    func close() async { }
    func request(_ request: WhatsAppObject) async throws -> WhatsAppObject {
        switch request["action"] as? String {
        case "connect": onEvent?(["event": "state", "state": "connected"]); return [:]
        case "chats": return ["chats": [["id": chatID, "title": "Send race fixture", "preview": "Fixture", "date": Int64(1700000001), "group": false]]]
        case "history":
            if messages.contains(where: { $0["status"] as? String == "unknown" }) { pendingSnapshots += 1 }
            return ["messages": Array(messages.reversed()), "hasMore": false, "remoteState": "complete"]
        case "send":
            submissions += 1
            let index = messages.count, message = row(messages.count + 1, outgoing: true, status: "unknown"), resultStatus = outcome
            messages.append(message)
            onEvent?(["event": "changed"])
            try? await Task.sleep(nanoseconds: 150_000_000)
            messages[index]["status"] = resultStatus
            onEvent?(["event": "changed"])
            return ["messageID": message["id"]!, "status": resultStatus]
        default: return [:]
        }
    }
}
@main struct WhatsAppSendRaceTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("synapse-send-race-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = SendRaceTransport()
        let model = WhatsAppModel(transport: transport, storage: WhatsAppStorage(root: root, secrets: RaceSecrets()))
        let id = transport.chatID
        var checks = 0, failures = 0
        func check(_ value: @autoclosure () -> Bool, _ label: String) {
            checks += 1
            if value() { print("PASS: " + label) } else { failures += 1; print("FAIL: " + label) }
        }
        func settle(_ milliseconds: UInt64 = 220) async { try? await Task.sleep(nanoseconds: milliseconds * 1_000_000) }
        model.selectedID = id; model.connect(); await settle()
        model.loadHistory(id); await settle()
        model.setDraft("First", id: id); model.send(id); await settle(50)
        check(transport.pendingSnapshots > 0, "fixture reproduces a history update before the send acknowledgement")
        check(model.sending.contains(id) && !model.uncertain.contains(id) && model.sendStatus[id] == "Sending…", "in-flight history does not create a delivery-check block")
        await settle()
        check(!model.uncertain.contains(id) && model.sendStatus[id] == "Sent" && model.drafts[id] == "", "successful acknowledgement clears the first draft without a stuck warning")
        transport.messages[1]["status"] = "unknown"; transport.onEvent?(["event": "changed"]); await settle()
        model.setDraft("Second", id: id)
        check(model.canSend(id) && model.histories[id]?.messages.first(where: { $0.id == "0002" })?.status == "sent", "a stale pending snapshot cannot override the acknowledged message")
        transport.outcome = "delivered"; model.send(id); await settle()
        check(transport.submissions == 2 && model.drafts[id] == "" && !model.uncertain.contains(id), "the second message sends without manually acknowledging a warning")
        transport.outcome = "read"; model.setDraft("Third", id: id); model.send(id); await settle()
        check(transport.submissions == 3 && !model.uncertain.contains(id), "subsequent read acknowledgements keep repeated sending available")
        transport.outcome = "unknown"; model.setDraft("Keep this draft", id: id); model.send(id); await settle()
        check(model.uncertain.contains(id) && !model.canSend(id) && model.drafts[id] == "Keep this draft", "a genuinely unknown outcome still preserves the draft and blocks retries")
        model.acknowledgeUnknown(id)
        transport.messages.append(transport.row(9999, outgoing: true, status: "unknown")); transport.onEvent?(["event": "changed"]); await settle()
        check(model.uncertain.contains(id) && model.sendStatus[id] != "Sent", "an acknowledgement never hides a different unresolved cached message")
        transport.messages[transport.messages.count - 1]["status"] = "read"; transport.onEvent?(["event": "changed"]); await settle()
        check(!model.uncertain.contains(id) && model.canSend(id), "a later receipt resolves a cached-only warning")
        await model.disconnect()
        print("\(failures == 0 ? "SUCCESS" : "FAILED"): \(checks) WhatsApp send-race checks; synthetic transport only")
        if failures != 0 { exit(1) }
    }
}
