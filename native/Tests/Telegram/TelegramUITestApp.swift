import SwiftUI

private final class PreviewSecrets: TelegramSecretStoring {
    var items: [String: Data] = [:]
    func read(_ account: String) throws -> Data? { items[account] }
    func write(_ data: Data, account: String) throws { items[account] = data }
}

@MainActor private final class PreviewTransport: TelegramTransport {
    var onUpdate: ((TelegramObject) -> Void)?
    var servicePreview = false
    var includeRealMessage = false
    var failNextHistoryRequest = false
    func start() throws {}
    func request(_ object: TelegramObject) async throws -> TelegramObject {
        if object.string("@type") == "requestQrCodeAuthentication" {
            onUpdate?(["@type": "authorizationStateWaitOtherDeviceConfirmation", "link": "tg://login?token=" + String(repeating: "A", count: 43)])
        }
        if object.string("@type") == "getChatHistory" {
            if servicePreview {
                if failNextHistoryRequest { failNextHistoryRequest = false; throw TelegramFailure.timeout }
                var real = message(20)
                real["date"] = registration.number("date") + 60
                real["content"] = ["@type": "messageText", "text": ["text": "Hello from the fixture"]]
                let page = object.number("from_message_id") == 0 ? (includeRealMessage ? [registration, real] : [registration]) : []
                return ["@type": "messages", "messages": page]
            }
            return ["@type": "messages", "messages": (1...6).map { message(Int64($0)) }]
        }
        return ["@type": "ok"]
    }
    func close() async { onUpdate?(["@type": "updateAuthorizationState", "authorization_state": ["@type": "authorizationStateClosed"]]) }
    func message(_ id: Int64) -> TelegramObject {
        ["id": id, "chat_id": 1, "date": 1700000000 + id * 60, "is_outgoing": id % 2 == 0,
         "sender_id": ["@type": "messageSenderUser", "user_id": 7],
         "content": ["@type": "messageText", "text": ["text": ["Hi! The new inbox is ready.", "한글과 emoji도 그대로 보여요 👋", "Great. Let's try searching the conversation."][Int(id % 3)]]]]
    }
    var registration: TelegramObject {
        ["id": Int64(10), "chat_id": Int64(1), "date": 1781485200,
         "sender_id": ["@type": "messageSenderUser", "user_id": Int64(7)],
         "content": ["@type": "messageContactRegistered"]]
    }
}

@main private struct TelegramUITestApp: App {
    @StateObject private var messages = InboxModel(startTimer: false)
    @StateObject private var whatsapp = WhatsAppModel()
    @StateObject private var telegram: TelegramModel
    private let transport: PreviewTransport
    @State private var includeRealMessage = false
    init() {
        let transport = PreviewTransport()
        self.transport = transport
        let storage = TelegramStorage(secrets: PreviewSecrets(), root: FileManager.default.temporaryDirectory.appendingPathComponent("synapse-ui-fixture"))
        let model = TelegramModel(transport: transport, storage: storage)
        _telegram = StateObject(wrappedValue: model)
    }
    var body: some Scene {
        WindowGroup("Synapse · Synthetic UI Preview") {
            if CommandLine.arguments.contains("--service-preview") {
                VStack(spacing: 0) {
                    HStack {
                        Button(includeRealMessage ? "Show registration only" : "Add one real message") {
                            includeRealMessage.toggle()
                            Task {
                                await telegram.disconnect()
                                prepareServicePreview()
                            }
                        }
                        Button("Simulate history error") {
                            includeRealMessage = false
                            Task {
                                await telegram.disconnect()
                                transport.failNextHistoryRequest = true
                                prepareServicePreview()
                            }
                        }
                    }.padding(8)
                    TelegramInboxView(model: telegram)
                }.task { prepareServicePreview() }
            } else if CommandLine.arguments.contains("--auth-preview") {
                TelegramConnectView(model: telegram).task {
                    transport.onUpdate?(["@type": "authorizationStateWaitCode", "code_info": ["type": ["@type": "authenticationCodeTypeTelegramMessage"], "next_type": ["@type": "authenticationCodeTypeSms"], "timeout": 60]])
                }
            } else {
            SynapseHubView(messages: messages, telegram: telegram, whatsapp: whatsapp).task {
                guard telegram.chats.isEmpty else { return }
                transport.onUpdate?(["@type": "updateAuthorizationState", "authorization_state": ["@type": "authorizationStateReady"]])
                transport.onUpdate?(["@type": "updateNewChat", "chat": ["id": 1, "title": "Jamie 캘리포니아", "type": ["@type": "chatTypePrivate"],
                    "permissions": ["can_send_basic_messages": true, "can_send_photos": true], "last_message": transport.message(6),
                    "positions": [["order": "100"]]]])
                transport.onUpdate?(["@type": "updateUser", "user": ["id": 7, "first_name": "Jamie", "last_name": "Kim"]])
                transport.onUpdate?(["@type": "updateConnectionState", "state": ["@type": "connectionStateReady"]])
            }
            }
        }.defaultSize(width: 1120, height: 800)
    }
    private func prepareServicePreview() {
        transport.servicePreview = true
        transport.includeRealMessage = includeRealMessage
        transport.onUpdate?(["@type": "authorizationStateReady"])
        transport.onUpdate?(["@type": "updateNewChat", "chat": ["id": Int64(1), "title": "테스트 연락처", "type": ["@type": "chatTypePrivate"],
            "permissions": ["can_send_basic_messages": true, "can_send_photos": true],
            "last_message": transport.registration, "positions": [["order": "100"]]]])
        telegram.selectedID = 1
        telegram.loadHistory(1)
    }
}
