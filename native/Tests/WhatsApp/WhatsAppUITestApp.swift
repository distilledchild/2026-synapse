import SwiftUI

private final class PreviewWASecrets: TelegramSecretStoring {
    private var values: [String: Data] = [:]
    func read(_ account: String) throws -> Data? { values[account] }
    func write(_ data: Data, account: String) throws { values[account] = data }
}
@MainActor private final class PreviewWATransport: WhatsAppTransport {
    var onEvent: ((WhatsAppObject) -> Void)?
    private let chatID = "15555550123@s.whatsapp.net"
    var sent: [WhatsAppObject] = []
    var earliestCached = 250
    var phoneUnavailable = false
    var qr = Array(repeating: String(repeating: "A", count: 43), count: 4).joined(separator: ",")
    func start() throws {}
    func close() async {}
    func simulatePhoneUpdates() {
        for (text, outgoing) in [("Synthetic message from phone", true), ("Synthetic incoming reply", false)] {
            let number = sent.count + 251
            sent.append(["id": String(format: "%04d", number), "chat": chatID, "sender": chatID, "senderName": "Jamie",
                         "text": text, "date": Int64(1700000000 + number), "outgoing": outgoing, "kind": "text", "status": "read"])
        }
        onEvent?(["event": "changed"])
    }
    func request(_ object: WhatsAppObject) async throws -> WhatsAppObject {
        switch object["action"] as? String {
        case "connect": onEvent?(["event": "qr", "code": qr, "seconds": 120]); return [:]
        case "chats": return ["chats": [
            ["id": chatID, "title": "Jamie 한글", "preview": sent.last?["text"] ?? "Hello from WhatsApp 👋", "date": sent.last?["date"] ?? Int64(1700000250), "group": false],
            ["id": "15555550127@s.whatsapp.net", "title": "Other fixture conversation", "preview": "No messages", "date": Int64(1700000001), "group": false]
        ]]
        case "history", "older":
            if object["chat"] as? String != chatID { return ["messages": [], "hasMore": false, "remoteState": "complete"] }
            if object["action"] as? String == "older" {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if phoneUnavailable { throw WhatsAppFailure.historyTimeout }
                earliestCached = max(1, earliestCached - 50)
            }
            let before = Int(object["beforeID"] as? String ?? "") ?? 10000
            let limit = object["limit"] as? Int ?? 100
            let messages: [WhatsAppObject] = (earliestCached...250).map { index -> WhatsAppObject in
                let caption = index == 249 ? "A synthetic photo" : "History message \(index) 👋"
                let kind = index == 249 ? "photo" : "text"
                return ["id": String(format: "%04d", index), "chat": chatID, "sender": chatID, "senderName": "Jamie",
                 "text": caption, "date": Int64(1700000000 + index),
                 "outgoing": false, "kind": kind, "status": "sent"]
            }
            let page = (messages + sent).reversed().filter { (Int($0["id"] as? String ?? "") ?? 0) < before }
            return ["messages": Array(page.prefix(limit)), "hasMore": page.count > limit, "remoteState": earliestCached == 1 ? "complete" : ""]
        case "send":
            let index = sent.count, messageID = String(format: "%04d", sent.count + 251)
            sent.append(["id": messageID, "chat": chatID, "sender": "", "senderName": "", "text": object["text"] as? String ?? "", "date": Int64(1700000251 + index), "outgoing": true, "kind": "text", "status": "unknown"])
            onEvent?(["event": "changed"])
            try? await Task.sleep(nanoseconds: 300_000_000)
            sent[index]["status"] = "sent"; onEvent?(["event": "changed"])
            return ["messageID": messageID, "status": "sent"]
        case "photo", "profile":
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 120, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSColor.systemGreen.setFill(); NSBezierPath(rect: NSRect(x: 0, y: 0, width: 200, height: 120)).fill()
            NSColor.white.setFill(); NSBezierPath(ovalIn: NSRect(x: 65, y: 25, width: 70, height: 70)).fill()
            NSGraphicsContext.restoreGraphicsState()
            return ["data": bitmap.representation(using: .png, properties: [:])!.base64EncodedString()]
        default: return [:]
        }
    }
}
@main private struct WhatsAppUITestApp: App {
    @StateObject private var apple = InboxModel(startTimer: false)
    @StateObject private var telegram = TelegramModel()
    @StateObject private var whatsapp: WhatsAppModel
    private let transport: PreviewWATransport
    init() {
        let transport = PreviewWATransport(); self.transport = transport
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("synapse-whatsapp-ui-fixture")
        _whatsapp = StateObject(wrappedValue: WhatsAppModel(transport: transport, storage: WhatsAppStorage(root: root, secrets: PreviewWASecrets())))
    }
    var body: some Scene {
        WindowGroup("Synapse · WhatsApp Synthetic Preview") {
            VStack(spacing: 0) {
                HStack {
                    Button("Simulate linked device") { transport.onEvent?(["event": "state", "state": "connected"]); whatsapp.selectedID = "15555550123@s.whatsapp.net" }
                    Button("Toggle phone timeout") { transport.phoneUnavailable.toggle() }
                    Button("Simulate phone messages") { transport.simulatePhoneUpdates() }
                    Button("Rotate test QR") { transport.qr = transport.qr.replacingOccurrences(of: "A", with: "B"); transport.onEvent?(["event": "qr", "code": transport.qr, "seconds": 120]) }
                }.padding(8)
                SynapseHubView(messages: apple, telegram: telegram, whatsapp: whatsapp)
            }
        }.defaultSize(width: 1120, height: 800)
    }
}
