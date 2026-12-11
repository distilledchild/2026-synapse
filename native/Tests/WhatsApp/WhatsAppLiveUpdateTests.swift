import Foundation
import AppKit

private final class LiveSecrets: TelegramSecretStoring {
    var values: [String: Data] = [:]
    func read(_ account: String) throws -> Data? { values[account] }
    func write(_ data: Data, account: String) throws { values[account] = data }
}
@MainActor private final class LiveTransport: WhatsAppTransport {
    var onEvent: ((WhatsAppObject) -> Void)?
    let chatID = "15555550126@s.whatsapp.net"
    var messages: [WhatsAppObject] = []
    var remoteState = "complete"
    var phoneCalls = 0
    var sends = 0
    func row(_ number: Int, outgoing: Bool = false) -> WhatsAppObject {
        ["id": String(format: "%04d", number), "chat": chatID, "sender": chatID,
         "senderName": "Fixture", "text": "Synthetic update \(number)",
         "date": Int64(1700000000 + number), "outgoing": outgoing, "kind": "text", "status": "read"]
    }
    func start() throws { }
    func close() async { }
    func request(_ request: WhatsAppObject) async throws -> WhatsAppObject {
        switch request["action"] as? String {
        case "connect": onEvent?(["event": "state", "state": "connected"]); return [:]
        case "chats":
            return ["chats": [["id": chatID, "title": "Live update fixture", "preview": messages.last?["text"] ?? "",
                              "date": messages.last?["date"] ?? Int64(0), "group": false]]]
        case "history":
            let before = request["before"] as? Int64 ?? Int64.max
            let beforeID = request["beforeID"] as? String ?? ""
            let limit = request["limit"] as? Int ?? 100
            let page = messages.reversed().filter {
                let date = $0["date"] as! Int64
                return date < before || date == before && ($0["id"] as! String) < beforeID
            }
            return ["messages": Array(page.prefix(limit)), "hasMore": page.count > limit, "remoteState": remoteState]
        case "older": phoneCalls += 1; throw WhatsAppFailure.historyTimeout
        case "send": sends += 1; throw WhatsAppFailure.invalid
        default: return [:]
        }
    }
}
@main struct WhatsAppLiveUpdateTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("synapse-live-update-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var checks = 0, failures = 0
        func check(_ value: @autoclosure () -> Bool, _ label: String) {
            checks += 1
            if value() { print("PASS: " + label) } else { failures += 1; print("FAIL: " + label) }
        }
        func settle() async { try? await Task.sleep(nanoseconds: 100_000_000) }
        let transport = LiveTransport()
        transport.messages = (1...250).map { transport.row($0) }
        let model = WhatsAppModel(transport: transport, storage: WhatsAppStorage(root: root.appendingPathComponent("full"), secrets: LiveSecrets()))
        let id = transport.chatID
        model.selectedID = id; model.connect(); await settle()
        model.loadHistory(id, older: true); await settle()
        check(model.histories[id]?.messages.count == 200, "fixture opens a conversation and loads an older page")
        model.setDraft("Unsent draft", id: id)
        model.selectedID = nil
        transport.messages.append(transport.row(251))
        transport.messages.append(transport.row(252, outgoing: true))
        transport.messages.append(transport.row(253))
        transport.onEvent?(["event": "changed"]); await settle()
        check(model.chats.first?.preview == "Synthetic update 253" && model.histories[id]?.messages.last?.id == "0250",
              "updates received offscreen reproduce a current sidebar with a stale cached conversation")
        model.selectedID = id; model.loadHistory(id); await settle()
        check(model.histories[id]?.messages.count == 203 && model.histories[id]?.messages.last?.id == "0253",
              "reopening immediately displays incoming messages and messages sent from the phone")
        check(model.histories[id]?.messages.first?.id == "0051" && model.histories[id]?.messages.first(where: { $0.id == "0252" })?.outgoing == true,
              "reopening retains the loaded older boundary and original message direction")
        check(model.drafts[id] == "Unsent draft" && transport.sends == 0 && transport.phoneCalls == 0,
              "reopening preserves drafts without sending or requesting phone history")
        model.selectedID = nil
        transport.messages.removeAll { $0["id"] as? String == "0252" }
        transport.messages[transport.messages.count - 1]["text"] = "Edited on phone"
        transport.onEvent?(["event": "changed"]); await settle()
        model.selectedID = id; model.loadHistory(id); await settle()
        check(model.histories[id]?.messages.last?.text == "Edited on phone" && model.histories[id]?.messages.contains(where: { $0.id == "0252" }) == false,
              "reopening applies edits and deletions received while another conversation was selected")
        transport.messages.append(transport.row(254)); transport.onEvent?(["event": "changed"]); await settle()
        check(model.histories[id]?.messages.last?.id == "0254", "an open conversation still updates directly from received events")
        await model.disconnect()

        let partial = LiveTransport(); partial.messages = (1...6).map { partial.row($0) }; partial.remoteState = ""
        let partialModel = WhatsAppModel(transport: partial, storage: WhatsAppStorage(root: root.appendingPathComponent("partial"), secrets: LiveSecrets()))
        partialModel.selectedID = id; partialModel.connect(); await settle()
        check(partialModel.histories[id]?.phoneError == true && partial.phoneCalls == 1, "fixture preserves a short conversation after a phone-history timeout")
        partialModel.selectedID = nil
        partial.messages.append(partial.row(7, outgoing: true)); partial.onEvent?(["event": "changed"]); await settle()
        partialModel.selectedID = id; partialModel.loadHistory(id); await settle()
        check(partialModel.histories[id]?.messages.last?.id == "0007" && partialModel.histories[id]?.phoneError == true && partial.phoneCalls == 1,
              "a previous older-history timeout does not prevent current messages appearing on reopen")
        await partialModel.disconnect()
        print("\(failures == 0 ? "SUCCESS" : "FAILED"): \(checks) WhatsApp live-update checks; synthetic transport only")
        if failures != 0 { exit(1) }
    }
}
