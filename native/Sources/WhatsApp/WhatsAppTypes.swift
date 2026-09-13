import Foundation
import CoreImage
import Security

typealias WhatsAppObject = [String: Any]

enum WhatsAppFailure: String, Error, LocalizedError {
    case unavailable, keychain, storage, closed, timeout, connection, photo, invalid, target, unsupported, outdated, historyTimeout, historyBusy
    var errorDescription: String? {
        switch self {
        case .unavailable: return "The WhatsApp component could not start. Reinstall Synapse."
        case .keychain: return "Allow Synapse to access its WhatsApp encryption key in Keychain."
        case .storage: return "The encrypted WhatsApp cache could not be opened."
        case .closed, .connection: return "WhatsApp is disconnected. Reconnect to continue."
        case .timeout: return "WhatsApp did not respond in time. Check your connection."
        case .photo: return "This photo is unavailable. Choose a JPG or PNG up to 20 MB."
        case .invalid: return "Check the message or photo and try again."
        case .target: return "Select an existing WhatsApp conversation."
        case .unsupported: return "Complete this action in the official WhatsApp app."
        case .historyTimeout: return "No history received yet. Open WhatsApp on your phone, keep it online, then try again."
        case .historyBusy: return "An earlier history request is still running. Try again shortly."
        case .outdated: return "WhatsApp requires a newer connection component. Update Synapse."
        }
    }
}
struct WhatsAppStorage {
    let root: URL
    let secrets: any TelegramSecretStoring
    init(root: URL? = nil, secrets: any TelegramSecretStoring = TelegramKeychain(service: "com.distilledchild.synapse.whatsapp")) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Synapse/WhatsApp")
        self.secrets = secrets
    }
    func prepareKey() throws -> String {
        do {
            // A one-time Keychain approval must suffice for one connection.
            // Reuse this read for both the existing-cache guard and the key.
            let existing = try secrets.read("database-key")
            if existing == nil && FileManager.default.fileExists(atPath: root.appendingPathComponent("whatsapp.db").path) { throw WhatsAppFailure.keychain }
            if let existing, existing.count != 32 { throw WhatsAppFailure.keychain }
            try TelegramStorage(secrets: secrets, root: root).prepare()
            let key: Data
            if let existing { key = existing }
            else {
                var bytes = [UInt8](repeating: 0, count: 32)
                guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw WhatsAppFailure.keychain }
                key = Data(bytes)
                try secrets.write(key, account: "database-key")
            }
            return key.map { String(format: "%02x", $0) }.joined()
        } catch let error as WhatsAppFailure { throw error }
        catch TelegramFailure.keychain { throw WhatsAppFailure.keychain }
        catch { throw WhatsAppFailure.storage }
    }
}
struct WhatsAppChat: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    let preview: String
    let date: Int64
    let group: Bool
}
struct WhatsAppMessage: Identifiable, Codable, Equatable {
    let id: String
    let chat: String
    let sender: String
    let senderName: String
    let text: String
    let date: Int64
    let outgoing: Bool
    let kind: String
    var status: String
    var hasPreview: Bool? = nil
    var timestamp: Date { Date(timeIntervalSince1970: TimeInterval(date)) }
    var statusLabel: String {
        switch status {
        case "sent": return "Sent"
        case "delivered": return "Delivered"
        case "read": return "Read"
        default: return "Check delivery in WhatsApp"
        }
    }
}
enum WhatsAppHistoryPolicy {
    // Matches Telegram's getChatHistory page size. The phone supplies smaller
    // chunks; a user-visible batch can span several local/phone requests.
    static let batchSize = 100
    static let maximumPhonePages = 8
}
struct WhatsAppHistory {
    var messages: [WhatsAppMessage] = []
    var loading = false
    var loaded = false
    var initialFillDone = false
    var hasMore = false
    var error: String?
    var remoteState = ""
    var requestingPhone = false
    var phoneError = false
    var canRequestOlder: Bool { !messages.isEmpty && remoteState != "complete" && remoteState != "unavailable" }
    var historyNote: String? {
        if requestingPhone { return "Getting older messages from your phone…" }
        switch remoteState {
        case "complete": return hasMore ? nil : "All available history loaded"
        case "unavailable": return hasMore ? nil : "Older messages are only available on your phone"
        case "partial": return "More history may be available. Load older messages to continue."
        case "noAdditional": return "No additional messages received. You can try again."
        default: return nil
        }
    }
}
enum WhatsAppQR {
    static func image(_ value: String) -> CGImage? {
        guard (32...2048).contains(value.utf8.count), value.split(separator: ",").count >= 4,
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(value.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}
