import SwiftUI
import UniformTypeIdentifiers

@MainActor final class WhatsAppModel: ObservableObject {
    @Published private(set) var state = "disconnected"
    @Published private(set) var error: String?
    @Published private(set) var qr: String?
    @Published private(set) var avatars: [String: CGImage] = [:]
    @Published private(set) var chats: [WhatsAppChat] = []
    @Published private(set) var histories: [String: WhatsAppHistory] = [:]
    @Published private(set) var drafts: [String: String] = [:]
    @Published private(set) var photos: [String: PhotoAttachment] = [:]
    @Published private(set) var sending = Set<String>()
    @Published private(set) var uncertain = Set<String>()
    @Published private(set) var sendStatus: [String: String] = [:]
    @Published var selectedID: String?
    @Published var search = ""
    let storage: WhatsAppStorage
    private let transport: any WhatsAppTransport
    private var epoch = 0
    private var refreshing = false
    private var refreshAgain = false
    private var qrExpiry: Task<Void, Never>?
    private var refreshRevisions: [String: Int] = [:]
    private var acceptsEvents = false
    private var profileQueue: [String] = []
    private var requestedProfiles = Set<String>()
    private var activeProfiles = 0
    private var checkedUnknown: [String: Set<String>] = [:]
    private var ambiguousSends = Set<String>()
    private var confirmedStatuses: [String: [String: String]] = [:]
    private let unknownDeliveryText = "Delivery is unknown. Check WhatsApp before sending again."
    init(transport: (any WhatsAppTransport)? = nil, storage: WhatsAppStorage = WhatsAppStorage()) {
        self.transport = transport ?? WhatsAppClient(); self.storage = storage
        self.transport.onEvent = { [weak self] in self?.receive($0) }
    }
    var connected: Bool { state == "connected" }
    var busy: Bool { ["connecting", "syncing", "closing"].contains(state) }
    var statusLabel: String {
        switch state {
        case "connected": return "Connected"
        case "connecting": return "Connecting…"
        case "syncing": return "Syncing…"
        case "qr": return "Scan QR code"
        case "pairingExpired": return "QR code expired"
        case "loggedOut": return "Link device again"
        case "closing": return "Disconnecting…"
        default: return "Disconnected"
        }
    }
    var sortedChats: [WhatsAppChat] {
        chats.filter { chat in
            search.isEmpty || chat.title.localizedCaseInsensitiveContains(search) || chat.preview.localizedCaseInsensitiveContains(search) ||
            histories[chat.id]?.messages.contains(where: { $0.text.localizedCaseInsensitiveContains(search) }) == true
        }.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }
    func connect() {
        guard !busy && state != "qr" && !connected else { return }
        state = "connecting"; error = nil; epoch += 1
        requestedProfiles = []; profileQueue = []; activeProfiles = 0
        for id in histories.keys { histories[id]?.loading = false; histories[id]?.requestingPhone = false }
        let token = epoch
        Task {
            acceptsEvents = false
            await transport.close()
            guard token == epoch else { return }
            state = "connecting"
            do {
                let key = try storage.prepareKey()
                acceptsEvents = true
                try transport.start()
                _ = try await transport.request(["action": "initialize", "root": storage.root.path, "key": key])
                guard token == epoch else { return }
                _ = try await transport.request(["action": "connect"])
                guard token == epoch else { return }
                if connected { refresh() }
            } catch {
                guard token == epoch else { return }
                self.error = (error as? WhatsAppFailure ?? .connection).localizedDescription
                state = "disconnected"; qr = nil
            }
        }
    }
    func disconnect() async {
        epoch += 1; acceptsEvents = false; state = "closing"; qrExpiry?.cancel(); qr = nil
        await transport.close()
        chats = []; histories = [:]; drafts = [:]; photos = [:]; sending = []; uncertain = []; sendStatus = [:]
        avatars = [:]; profileQueue = []; requestedProfiles = []; activeProfiles = 0
        selectedID = nil; refreshing = false; refreshAgain = false; refreshRevisions = [:]; checkedUnknown = [:]; ambiguousSends = []; confirmedStatuses = [:]
        state = "disconnected"; error = nil
    }
    func receive(_ event: WhatsAppObject) {
        guard acceptsEvents, state != "closing" else { return }
        switch event["event"] as? String {
        case "qr":
            guard let code = event["code"] as? String, WhatsAppQR.image(code) != nil else { error = WhatsAppFailure.unsupported.localizedDescription; return }
            qr = code; state = "qr"; error = nil; qrExpiry?.cancel()
            let token = epoch, seconds = max(1, min(120, event["seconds"] as? Int ?? 20))
            qrExpiry = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
                guard !Task.isCancelled, let self, token == self.epoch, self.qr == code else { return }
                self.qr = nil; self.state = "pairingExpired"
            }
        case "state":
            guard let value = event["state"] as? String else { return }
            state = value; qr = nil; qrExpiry?.cancel()
            if value == "connected" { error = nil; refresh() }
            if value == "loggedOut" { epoch += 1; sending = []; uncertain = []; sendStatus = [:]; ambiguousSends = []; confirmedStatuses = [:]; checkedUnknown = [:]; avatars = [:]; profileQueue = []; requestedProfiles = []; activeProfiles = 0; chats = []; histories = [:]; drafts = [:]; photos = [:]; selectedID = nil }
        case "profileChanged":
            if let id = event["chat"] as? String { avatars[id] = nil; requestedProfiles.remove(id); loadAvatar(id) }
        case "changed": refresh()
        case "error": error = (WhatsAppFailure(rawValue: event["error"] as? String ?? "") ?? .connection).localizedDescription
        default: break
        }
    }
    private func decode<T: Decodable>(_ type: T.Type, value: Any?) throws -> T {
        guard let value, JSONSerialization.isValidJSONObject(value) else { throw WhatsAppFailure.storage }
        do { return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value)) }
        catch { throw WhatsAppFailure.storage }
    }
    func refresh() {
        guard connected else { return }
        if refreshing { refreshAgain = true; return }
        refreshing = true; let token = epoch
        Task {
            do {
                let result = try await transport.request(["action": "chats"])
                guard token == epoch else { return }
                chats = try decode([WhatsAppChat].self, value: result["chats"])
                if let id = selectedID, chats.contains(where: { $0.id == id }) { loadHistory(id, refresh: true) }
            } catch { if token == epoch { self.error = (error as? WhatsAppFailure ?? .storage).localizedDescription } }
            guard token == epoch else { return }
            refreshing = false
            if refreshAgain { refreshAgain = false; refresh() }
        }
    }
    func loadHistory(_ id: String, older: Bool = false, refresh requestedRefresh: Bool = false) {
        guard connected, chats.contains(where: { $0.id == id }) else { return }
        var history = histories[id] ?? WhatsAppHistory()
        // Events update the selected conversation only. Reopening an already
        // loaded chat must reread its cache, retaining the older loaded boundary.
        let refresh = requestedRefresh || (!older && history.loaded)
        if history.loading {
            if refresh { refreshRevisions[id, default: 0] += 1 }
            return
        }
        guard refresh || !history.loaded || !history.initialFillDone || older && (history.hasMore || history.canRequestOlder) else { return }
        let previous = history.messages
        let initialFill = !history.initialFillDone
        let allowPhone = older || initialFill
        let refreshBoundary = refresh && !initialFill ? previous.first : nil
        let targetCount = older ? previous.count + WhatsAppHistoryPolicy.batchSize : max(WhatsAppHistoryPolicy.batchSize, previous.count)
        let preservePhoneError = refresh && history.phoneError
        history.loading = true
        history.requestingPhone = older && !history.hasMore && history.canRequestOlder
        if !preservePhoneError { history.error = nil; history.phoneError = false }
        histories[id] = history
        let token = epoch, revision = refreshRevisions[id, default: 0]
        Task {
            var byID = Dictionary((older ? previous : []).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
            var cursor = older ? previous.first : nil
            var more = older ? history.hasMore : true
            var remoteState = history.remoteState
            var phonePages = 0
            var requestingPhone = false
            @MainActor func publish(finished: Bool) {
                var updated = histories[id] ?? WhatsAppHistory()
                updated.messages = byID.values.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
                if finished && (byID.count >= WhatsAppHistoryPolicy.batchSize || phonePages > 0 || remoteState == "complete" || remoteState == "unavailable") { updated.initialFillDone = true }
                updated.loaded = true; updated.loading = !finished; updated.hasMore = more
                updated.remoteState = remoteState; updated.requestingPhone = !finished && requestingPhone
                histories[id] = updated
                reconcileDelivery(id)
            }
            do {
                while byID.count < targetCount || refreshBoundary.map({ boundary in
                    guard let cursor else { return true }
                    return cursor.date > boundary.date || cursor.date == boundary.date && cursor.id > boundary.id
                }) == true {
                    requestingPhone = !more
                    if requestingPhone {
                        guard allowPhone, let _ = cursor, remoteState != "complete", remoteState != "unavailable" else { break }
                        // Stop automatic work for a conversation the user has left.
                        if !older && selectedID != nil && selectedID != id { break }
                        if phonePages >= WhatsAppHistoryPolicy.maximumPhonePages { remoteState = "partial"; break }
                        phonePages += 1
                    }
                    histories[id]?.requestingPhone = requestingPhone
                    var request: WhatsAppObject = ["action": requestingPhone ? "older" : "history", "chat": id,
                        "limit": refreshBoundary == nil ? min(WhatsAppHistoryPolicy.batchSize, targetCount - byID.count) : WhatsAppHistoryPolicy.batchSize]
                    if let cursor { request["before"] = cursor.date; request["beforeID"] = cursor.id }
                    let result = try await transport.request(request)
                    guard token == epoch else { return }
                    let incoming = try decode([WhatsAppMessage].self, value: result["messages"])
                    guard incoming.allSatisfy({ $0.chat == id }) else { throw WhatsAppFailure.storage }
                    more = result["hasMore"] as? Bool ?? false
                    if let value = result["remoteState"] as? String {
                        let keepNote = refresh && value.isEmpty && (preservePhoneError || ["noAdditional", "partial"].contains(remoteState))
                        if !keepNote { remoteState = value }
                    }
                    let countBefore = byID.count
                    let valid = incoming.filter { message in
                        guard let cursor else { return true }
                        return message.date < cursor.date || message.date == cursor.date && message.id < cursor.id
                    }
                    let crossedBoundary = refreshBoundary.map { boundary in
                        valid.contains { $0.date < boundary.date || $0.date == boundary.date && $0.id <= boundary.id }
                    } ?? false
                    if let boundary = refreshBoundary {
                        for message in valid {
                            if message.date > boundary.date || message.date == boundary.date && message.id >= boundary.id { byID[message.id] = message }
                            else { more = true }
                        }
                    } else {
                        for message in valid.prefix(targetCount - byID.count) { byID[message.id] = message }
                    }
                    cursor = byID.values.min { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
                    let progressed = byID.count > countBefore
                    if !progressed && !crossedBoundary {
                        more = false
                        if requestingPhone && remoteState != "complete" && remoteState != "unavailable" { remoteState = "noAdditional" }
                    }
                    // Show the cached messages immediately while fetching the rest.
                    // Routine refresh replaces the view only after all pages arrive.
                    if !refresh || initialFill { publish(finished: false) }
                    if crossedBoundary { break }
                    if !progressed && (requestingPhone || incoming.count > 0 || cursor == nil) { break }
                }
                publish(finished: true)
            } catch {
                guard token == epoch else { return }
                histories[id]?.loading = false; histories[id]?.requestingPhone = false
                histories[id]?.phoneError = requestingPhone
                if phonePages > 0 { histories[id]?.initialFillDone = true }
                histories[id]?.error = (error as? WhatsAppFailure ?? .storage).localizedDescription
            }
            if token == epoch && refreshRevisions[id, default: 0] != revision { loadHistory(id, refresh: true) }
        }
    }
    func loadAvatar(_ id: String) {
        guard connected, chats.contains(where: { $0.id == id }), !requestedProfiles.contains(id) else { return }
        requestedProfiles.insert(id); profileQueue.append(id); fetchNextProfile()
    }
    private func fetchNextProfile() {
        guard connected else { return }
        while activeProfiles < 2 && !profileQueue.isEmpty {
            let id = profileQueue.removeFirst(), token = epoch
            activeProfiles += 1
            Task {
                if let result = try? await transport.request(["action": "profile", "chat": id]),
                   let value = result["data"] as? String, value.count <= 3_000_000,
                   let data = Data(base64Encoded: value), !data.isEmpty {
                    let image = await Task.detached { PhotoFile.thumbnail(data) }.value
                    if token == epoch { avatars[id] = image }
                }
                guard token == epoch else { return }
                activeProfiles -= 1; fetchNextProfile()
            }
        }
    }
    func setDraft(_ text: String, id: String) { drafts[id] = text }
    func choosePhoto(_ id: String) {
        guard connected, !sending.contains(id) else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.jpeg, .png]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectPhoto(url, id: id)
    }
    func selectPhoto(_ url: URL, id: String) {
        guard connected, !sending.contains(id) else { return }
        do { photos[id] = try PhotoFile.select(url); sendStatus[id] = nil }
        catch { sendStatus[id] = WhatsAppFailure.photo.localizedDescription }
    }
    func removePhoto(_ id: String) { guard !sending.contains(id) else { return }; photos[id] = nil }
    func canSend(_ id: String) -> Bool {
        connected && histories[id]?.loaded == true && chats.contains(where: { $0.id == id }) && !sending.contains(id) && !uncertain.contains(id) &&
        (!(drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || photos[id] != nil)
    }
    func send(_ id: String) {
        guard canSend(id) else { return }
        let text = drafts[id] ?? "", photo = photos[id], token = epoch
        sending.insert(id); sendStatus[id] = "Sending…"
        Task {
            var submitted = false
            do {
                var request: WhatsAppObject = ["action": "send", "chat": id, "text": text, "token": UUID().uuidString]
                if let photo {
                    let data = try await Task.detached { try PhotoFile.verifiedData(photo) }.value
                    guard token == epoch else { return }
                    request["photo"] = data.base64EncodedString()
                }
                submitted = true
                let result = try await transport.request(request)
                guard token == epoch else { return }
                if ["sent", "delivered", "read"].contains(result["status"] as? String ?? "") {
                    if drafts[id] == text { drafts[id] = "" }
                    if photos[id] == photo { photos[id] = nil }
                    if let messageID = result["messageID"] as? String, !messageID.isEmpty {
                        confirmedStatuses[id, default: [:]][messageID] = result["status"] as? String ?? "sent"
                    }
                    ambiguousSends.remove(id)
                    sendStatus[id] = "Sent"; refresh()
                } else { ambiguousSends.insert(id) }
            } catch {
                guard token == epoch else { return }
                if submitted && ![WhatsAppFailure.invalid, .photo, .target].contains(error as? WhatsAppFailure ?? .timeout) {
                    ambiguousSends.insert(id)
                } else { sendStatus[id] = (error as? WhatsAppFailure ?? .photo).localizedDescription }
            }
            if token == epoch { sending.remove(id); reconcileDelivery(id) }
        }
    }
    private func reconcileDelivery(_ id: String) {
        // The helper durably records an in-flight send as unknown before network
        // submission. History can expose that row before the successful reply.
        // An explicit acknowledgement remains authoritative over stale snapshots.
        if let messages = histories[id]?.messages {
            let reconciled = messages.map { message -> WhatsAppMessage in
                var result = message
                if message.outgoing && message.status == "unknown", let status = confirmedStatuses[id]?[message.id] { result.status = status }
                return result
            }
            if reconciled != messages { histories[id]?.messages = reconciled }
        }
        guard !sending.contains(id) else { return }
        let cachedUnknown = histories[id]?.messages.contains {
            $0.outgoing && $0.status == "unknown" && !(checkedUnknown[id]?.contains($0.id) ?? false)
        } ?? false
        if ambiguousSends.contains(id) || cachedUnknown {
            uncertain.insert(id); sendStatus[id] = unknownDeliveryText
        } else {
            uncertain.remove(id)
            if sendStatus[id] == unknownDeliveryText { sendStatus[id] = nil }
        }
    }
    func acknowledgeUnknown(_ id: String) {
        checkedUnknown[id, default: []].formUnion(histories[id]?.messages.filter { $0.outgoing && $0.status == "unknown" }.map(\.id) ?? [])
        ambiguousSends.remove(id); uncertain.remove(id); sendStatus[id] = nil
    }
    func imageData(_ message: WhatsAppMessage) async throws -> Data {
        let token = epoch
        let response = try await transport.request(["action": "photo", "chat": message.chat, "messageID": message.id])
        guard token == epoch, let encoded = response["data"] as? String, let data = Data(base64Encoded: encoded), data.count <= PhotoFile.maximumBytes else { throw WhatsAppFailure.photo }
        return data
    }
}
