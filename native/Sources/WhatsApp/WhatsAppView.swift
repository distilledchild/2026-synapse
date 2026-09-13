import SwiftUI

struct WhatsAppInboxView: View {
    @ObservedObject var model: WhatsAppModel
    var detailOnly = false
    var body: some View {
        Group {
            if model.chats.isEmpty && !model.connected { connectionView }
            else if detailOnly { detail }
            else {
                NavigationSplitView {
                    VStack(spacing: 0) {
                        HStack { Label("WhatsApp", systemImage: "phone.bubble.fill").font(.headline); Spacer(); Text(model.statusLabel).font(.caption2).foregroundStyle(.secondary) }.padding(20)
                        TextField("Search conversations and messages", text: $model.search).textFieldStyle(.roundedBorder).padding(.horizontal, 16).padding(.bottom, 12)
                        List(selection: $model.selectedID) {
                            ForEach(model.sortedChats) { chat in
                                HStack(alignment: .top, spacing: 11) {
                                    WhatsAppAvatar(model: model, chat: chat)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(chat.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                        Text(chat.preview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }.padding(.vertical, 7).tag(chat.id)
                            }
                        }.listStyle(.sidebar)
                        HStack {
                            Button(model.connected ? "Refresh" : "Reconnect") { if model.connected { model.refresh() } else { model.connect() } }.disabled(model.busy)
                            Spacer()
                            Button("Disconnect") { Task { await model.disconnect() } }.disabled(model.busy)
                        }.font(.caption).padding(16)
                        Text("Encrypted on this Mac").font(.caption2).foregroundStyle(.secondary).padding(.bottom, 14)
                    }.navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 380)
                } detail: { detail }
            }
        }.frame(minWidth: detailOnly ? 540 : 900, minHeight: 620)
    }
    private var connectionView: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "phone.bubble.fill").font(.system(size: 44)).foregroundStyle(.green)
            Text("Connect WhatsApp").font(.title.bold())
            Text("On your phone, open WhatsApp → Settings → Linked devices → Link a device.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let code = model.qr, let image = WhatsAppQR.image(code) {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                    .padding(14).frame(width: 260, height: 260).background(.white, in: RoundedRectangle(cornerRadius: 12)).accessibilityLabel("WhatsApp device-link QR code")
            }
            if model.busy { ProgressView(model.statusLabel) }
            else if model.qr == nil {
                Button(model.state == "pairingExpired" ? "Generate a new QR code" : "Link with QR code") { model.connect() }.buttonStyle(.borderedProminent).tint(.green)
            }
            if let error = model.error { Text(error).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            Text("No API key needed. Your linked-device session and message cache are encrypted on this Mac.").font(.caption).foregroundStyle(.secondary)
            Text("Experimental connection using whatsmeow. Synapse is not an official WhatsApp client.").font(.caption).foregroundStyle(.secondary)
            if model.qr != nil || model.busy { Button("Cancel connection") { Task { await model.disconnect() } } }
        }.frame(width: 420, alignment: .leading).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    @ViewBuilder private var detail: some View {
        if let id = model.selectedID, let chat = model.chats.first(where: { $0.id == id }) {
            WhatsAppConversationView(model: model, chat: chat).id(id)
        } else {
            VStack(spacing: 14) {
                Image(systemName: "phone.bubble.fill").font(.system(size: 42)).foregroundStyle(.green)
                Text(model.chats.isEmpty ? "Waiting for your WhatsApp conversations…" : "Choose a conversation").font(.title2)
                Text("History appears as WhatsApp syncs it from your linked devices.").font(.callout).foregroundStyle(.secondary)
                if let error = model.error { Text(error).foregroundStyle(.orange) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
struct WhatsAppAvatar: View {
    @ObservedObject var model: WhatsAppModel
    let chat: WhatsAppChat
    var body: some View {
        Group {
            if let image = model.avatars[chat.id] {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Text(NamePresentation.initials(for: chat.title) ?? "W").font(.system(size: 13, weight: .semibold)).foregroundStyle(.green)
            }
        }.frame(width: 36, height: 36).background(.green.opacity(0.12)).clipShape(Circle())
            .task(id: "\(chat.id)-\(model.connected)") { model.loadAvatar(chat.id) }
    }
}
struct WhatsAppConversationView: View {
    @ObservedObject var model: WhatsAppModel
    let chat: WhatsAppChat
    @State private var composerHeight: CGFloat = 32
    @State private var followingLatest = true
    @State private var anchor: String?
    @State private var matchIndex = 0
    private var history: WhatsAppHistory { model.histories[chat.id] ?? WhatsAppHistory() }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                WhatsAppAvatar(model: model, chat: chat)
                VStack(alignment: .leading, spacing: 4) {
                    Text(chat.title).font(.title2.bold()).textSelection(.enabled)
                    Text(history.messages.isEmpty ? "WhatsApp" : "WhatsApp · \(history.messages.count) \(history.messages.count == 1 ? "message" : "messages") loaded").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Link(destination: URL(string: "https://web.whatsapp.com/")!) { Image(systemName: "arrow.up.right.square") }.help("Open WhatsApp")
            }.padding(22)
            Divider()
            ScrollViewReader { proxy in
                if !history.messages.isEmpty || history.error != nil {
                    HStack {
                        if history.hasMore || history.canRequestOlder || history.error != nil {
                            Button(history.error == nil ? "Load older messages" : "Retry history") {
                                followingLatest = false; anchor = history.messages.first?.id
                                let retryRefresh = history.error != nil && !history.phoneError
                                model.loadHistory(chat.id, older: !retryRefresh, refresh: retryRefresh)
                            }.disabled(history.loading || !model.connected).help("Load up to 100 older messages")
                        }
                        ZStack { if history.loading { ProgressView().controlSize(.small) } }.frame(width: 16, height: 16)
                        if let error = history.error { Text(error).foregroundStyle(.orange).lineLimit(2) }
                        else if let note = history.historyNote { Text(note).foregroundStyle(.secondary).lineLimit(2) }
                        Spacer()
                        if !model.search.isEmpty {
                            Button("Next match") {
                                let matches = history.messages.filter { $0.text.localizedCaseInsensitiveContains(model.search) }
                                guard !matches.isEmpty else { return }
                                followingLatest = false; proxy.scrollTo(matches[matchIndex % matches.count].id, anchor: .center); matchIndex += 1
                            }
                        }
                        Button("Latest") { followingLatest = true; if let id = history.messages.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
                    }.font(.caption).padding(.horizontal, 22).padding(.vertical, 8)
                }
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(history.messages) { message in row(message).id(message.id) }
                    }.padding(22)
                }
                .onChange(of: history.loading) { loading in
                    if !loading {
                        if let anchor { proxy.scrollTo(anchor, anchor: .bottom); self.anchor = nil }
                        else if followingLatest, let last = history.messages.last?.id { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
                .onChange(of: model.search) { _ in matchIndex = 0 }
                .task {
                    await Task.yield()
                    if let last = history.messages.last?.id { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            composer
            Divider()
            HStack {
                Circle().fill(model.connected ? .green : .orange).frame(width: 6, height: 6)
                Text(model.statusLabel)
                if !model.connected { Button("Reconnect") { model.connect() }.disabled(model.busy) }
                if let error = model.error { Text(error).lineLimit(1).foregroundStyle(.orange) }
                Spacer(); Text("WhatsApp · Encrypted cache")
            }.font(.caption).foregroundStyle(.secondary).frame(height: 16).padding(12)
        }.task { model.loadHistory(chat.id) }
    }
    @ViewBuilder private func row(_ message: WhatsAppMessage) -> some View {
        if message.kind == "notice" {
            Text(message.text).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        } else {
            HStack {
                if message.outgoing { Spacer(minLength: 70) }
                VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 5) {
                    if chat.group && !message.outgoing { Text(message.senderName.isEmpty ? "WhatsApp participant" : message.senderName).font(.caption2).foregroundStyle(.secondary) }
                    VStack(alignment: .leading, spacing: 8) {
                        if message.kind == "photo" || message.hasPreview == true { WhatsAppPhotoView(model: model, message: message) }
                        if ["video", "document", "audio", "sticker", "contact"].contains(message.kind) {
                            Label(message.kind.capitalized, systemImage: message.kind == "video" ? "play.rectangle" : "paperclip").font(.caption).foregroundStyle(.secondary)
                            Link("Open in WhatsApp", destination: URL(string: "https://web.whatsapp.com/")!).font(.caption)
                        }
                        if !message.text.isEmpty { Text(message.text).font(.system(size: 14)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    }.padding(.horizontal, 16).padding(.vertical, 12)
                        .background(message.outgoing ? Color.green.opacity(0.25) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 17))
                        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(!model.search.isEmpty && message.text.localizedCaseInsensitiveContains(model.search) ? .orange : .clear, lineWidth: 2))
                    HStack(spacing: 5) {
                        Text(message.timestamp.formatted(date: .abbreviated, time: .shortened))
                        if message.outgoing { Text(message.statusLabel) }
                    }.font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth: 540, alignment: message.outgoing ? .trailing : .leading)
                if !message.outgoing { Spacer(minLength: 70) }
            }
        }
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            if let photo = model.photos[chat.id] { OutgoingPhotoPreview(photo: photo, disabled: model.sending.contains(chat.id)) { model.removePhoto(chat.id) } }
            HStack(alignment: .top, spacing: 10) {
                Button { model.choosePhoto(chat.id) } label: { Image(systemName: "plus.circle").font(.system(size: 24)) }.buttonStyle(.plain).help("Attach a JPG or PNG").disabled(!model.connected || model.sending.contains(chat.id))
                ZStack(alignment: .topLeading) {
                    if (model.drafts[chat.id] ?? "").isEmpty { Text("Message…").foregroundStyle(.tertiary).padding(.horizontal, 10).padding(.vertical, 7).allowsHitTesting(false) }
                    MessageComposer(text: Binding(get: { model.drafts[chat.id] ?? "" }, set: { model.setDraft($0, id: chat.id) }), isEditable: !model.sending.contains(chat.id), onSubmit: { model.send(chat.id) }, onHeightChange: { composerHeight = $0 }).frame(height: composerHeight)
                }.background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.secondary.opacity(0.3)))
            }
            HStack {
                Text(model.sendStatus[chat.id] ?? "Enter to send · Shift+Enter for a new line").font(.caption).foregroundStyle(.secondary)
                if model.uncertain.contains(chat.id) { Button("I checked WhatsApp") { model.acknowledgeUnknown(chat.id) }.font(.caption) }
                Spacer()
                Button(model.photos[chat.id] == nil ? "Send" : "Send photo") { model.send(chat.id) }.buttonStyle(.borderedProminent).tint(.green).disabled(!model.canSend(chat.id))
            }
        }.padding(16)
    }
}
struct WhatsAppPhotoView: View {
    @ObservedObject var model: WhatsAppModel
    let message: WhatsAppMessage
    @State private var image: CGImage?
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
        ZStack {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else if failed {
                VStack(spacing: 8) {
                    Text("Preview unavailable").font(.caption).foregroundStyle(.secondary)
                    Button("Retry preview") { attempt += 1 }
                    Link("Open in WhatsApp", destination: URL(string: "https://web.whatsapp.com/")!).font(.caption)
                }
            }
            else { ProgressView() }
        }.frame(width: 300, height: image == nil ? 160 : min(360, 300 * CGFloat(image!.height) / CGFloat(image!.width)))
            .task(id: "\(message.chat)-\(message.id)-\(attempt)") {
                image = nil; failed = false
                do {
                    let data = try await model.imageData(message)
                    let thumbnail = await Task.detached { PhotoFile.thumbnail(data) }.value
                    if !Task.isCancelled { image = thumbnail; failed = thumbnail == nil }
                } catch { if !Task.isCancelled { failed = true } }
            }
    }
}
