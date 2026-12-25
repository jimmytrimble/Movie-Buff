import SwiftUI

// MARK: - Socket

/// Owns the WebSocket for one community's chat: connect, receive loop, reconnect
/// with backoff, and sending. All state hops back to the main actor for SwiftUI.
@MainActor
@Observable
final class CommunityChatSocket {
    enum Status { case connecting, connected, disconnected }

    private(set) var status: Status = .connecting
    private(set) var messages: [CommunityMessageDTO] = []
    var hasLoadedHistory = false

    private let communityID: UUID
    /// nil = the community's built-in Lobby room.
    private let channelID: UUID?
    private var task: URLSessionWebSocketTask?
    private var isClosing = false
    private var reconnectAttempts = 0
    private let service = CommunityService()

    init(communityID: UUID, channelID: UUID? = nil) {
        self.communityID = communityID
        self.channelID = channelID
    }

    // MARK: Lifecycle

    func start() async {
        // History first so the room isn't empty while the socket dials.
        if !hasLoadedHistory {
            messages = (try? await service.messages(communityID, channel: channelID)) ?? []
            hasLoadedHistory = true
        }
        await connect()
    }

    func stop() {
        isClosing = true
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    private func connect() async {
        guard !isClosing else { return }
        status = .connecting
        guard var url = APIClient.webSocketURL(path: "/communities/\(communityID.uuidString)/chat"),
              let token = await APIClient.shared.currentAuthToken() else {
            status = .disconnected
            return
        }
        if let channelID {
            url.append(queryItems: [URLQueryItem(name: "channel", value: channelID.uuidString)])
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let task = URLSession.shared.webSocketTask(with: request)
        self.task = task
        task.resume()
        status = .connected
        reconnectAttempts = 0
        await receiveLoop(task)
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while !isClosing {
            do {
                let frame = try await task.receive()
                if case .string(let text) = frame {
                    handle(text)
                }
            } catch {
                break
            }
        }
        guard !isClosing else { return }
        status = .disconnected
        await scheduleReconnect()
    }

    private func scheduleReconnect() async {
        reconnectAttempts += 1
        let delay = min(10, pow(2, Double(reconnectAttempts)))   // 2s, 4s, 8s, 10s…
        try? await Task.sleep(for: .seconds(delay))
        guard !isClosing else { return }
        await connect()
    }

    // MARK: Frames

    private struct ServerFrame: Decodable {
        let type: String
        let message: CommunityMessageDTO?
        let messageID: UUID?
        let reason: String?
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let frame = try? JSONDecoder().decode(ServerFrame.self, from: data) else { return }
        switch frame.type {
        case "message":
            if let message = frame.message, !messages.contains(where: { $0.id == message.id }) {
                messages.append(message)
            }
        case "deleted":
            if let id = frame.messageID {
                messages.removeAll { $0.id == id }
            }
        case "error":
            if let reason = frame.reason {
                Toasts.shared.show(reason, icon: "exclamationmark.bubble")
            }
        default:
            break
        }
    }

    // MARK: Actions

    private struct SendFrame: Encodable {
        let type = "send"
        let content: String
    }

    /// Attempts to send. Returns false when the socket isn't connected yet;
    /// if the write fails later, `onFailure` runs on the main actor so the
    /// caller can restore the user's draft instead of losing the message.
    @discardableResult
    func send(_ content: String, onFailure: @escaping @MainActor () -> Void = {}) -> Bool {
        guard let task,
              let data = try? JSONEncoder().encode(SendFrame(content: content)),
              let text = String(data: data, encoding: .utf8) else { return false }
        task.send(.string(text)) { error in
            if error != nil {
                Task { @MainActor in
                    Toasts.shared.show("Couldn't send — reconnecting…", icon: "wifi.slash")
                    onFailure()
                }
            }
        }
        return true
    }

    func loadOlder() async {
        guard let oldest = messages.first else { return }
        let older = (try? await service.messages(communityID, before: oldest.id, channel: channelID)) ?? []
        guard !older.isEmpty else { return }
        messages.insert(contentsOf: older.filter { m in !messages.contains(where: { $0.id == m.id }) }, at: 0)
    }

    func remove(_ message: CommunityMessageDTO) async {
        do {
            try await service.deleteMessage(communityID, messageID: message.id)
            messages.removeAll { $0.id == message.id }
        } catch {
            Toasts.shared.showError(error)
        }
    }
}

// MARK: - Chat screen

struct CommunityChatView: View {
    let community: CommunityDTO
    /// The chat room being viewed; nil = the community's single/default Lobby.
    let channel: CommunityChannelDTO?

    @Environment(AuthStore.self) private var auth
    @State private var socket: CommunityChatSocket
    @State private var draft = ""
    @State private var reportingMessage: CommunityMessageDTO?
    /// True while the on-device content filter is checking an outgoing message.
    @State private var isScreening = false
    @FocusState private var isInputFocused: Bool

    private let service = CommunityService()

    init(community: CommunityDTO, channel: CommunityChannelDTO? = nil) {
        self.community = community
        self.channel = channel
        _socket = State(initialValue: CommunityChatSocket(communityID: community.id,
                                                          channelID: channel?.id))
    }

    /// What this room is called in the title bar and input prompt.
    private var roomTitle: String {
        if let channel { return "\(channel.emoji) \(channel.name)" }
        return community.name
    }

    private var myID: UUID? { auth.user?.id }
    private var canModerate: Bool {
        community.myRole == "owner" || community.myRole == "moderator"
    }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            VStack(spacing: 0) {
                messageList
                inputBar
            }
        }
        .navigationTitle(roomTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(roomTitle).font(.headline).foregroundStyle(Theme.textPrimary)
                    statusLine
                }
            }
        }
        .task { await socket.start() }
        .onDisappear { socket.stop() }
        .sheet(item: $reportingMessage) { message in
            CommunityReportSheet(communityName: community.name) { reason in
                await reportMessage(message, reason: reason)
            }
        }
    }

    private var statusLine: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(socket.status == .connected ? Color.green : Theme.textTertiary)
                .frame(width: 6, height: 6)
            Text(socket.status == .connected ? "Live"
                 : socket.status == .connecting ? "Connecting…" : "Reconnecting…")
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    // MARK: Messages

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if !socket.hasLoadedHistory {
                        ChatSkeleton()
                    }
                    if socket.hasLoadedHistory && socket.messages.isEmpty {
                        emptyState.padding(.top, 60)
                    }
                    ForEach(socket.messages) { message in
                        bubble(message)
                            .id(message.id)
                            .task {
                                if message.id == socket.messages.first?.id {
                                    await socket.loadOlder()
                                }
                            }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .onChange(of: socket.messages.last?.id) { _, newID in
                if let newID {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(newID, anchor: .bottom) }
                }
            }
            .onAppear {
                if let last = socket.messages.last?.id { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            icon: "bubble.left.and.bubble.right",
            title: "It's quiet in here",
            message: "Say something about last night's watch — the whole community can join in."
        )
    }

    private func isMine(_ message: CommunityMessageDTO) -> Bool {
        message.isMine || message.authorID == myID
    }

    private var myName: String? {
        let name = auth.user?.displayName ?? auth.user?.name
        return (name?.isEmpty == false) ? name : nil
    }

    /// Someone @-mentioned me in this message — give the bubble a gold edge.
    private func mentionsMe(_ message: CommunityMessageDTO) -> Bool {
        guard !isMine(message), let myName else { return false }
        return message.content.lowercased().contains("@" + myName.lowercased())
    }

    private func bubble(_ message: CommunityMessageDTO) -> some View {
        let mine = isMine(message)
        return HStack(alignment: .bottom, spacing: 8) {
            if mine { Spacer(minLength: 48) }
            if !mine {
                // No avatar data on chat messages — initials bubble keeps the
                // room feeling peopled without extra fetches.
                InitialAvatar(label: message.authorName, size: 26, singleInitial: true)
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if !mine {
                    Text(message.authorName)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.gold)
                }
                Text(message.content)
                    .font(.subheadline)
                    .foregroundStyle(mine ? Theme.onAccent : Theme.textPrimary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(
                        mine ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.surface),
                        in: RoundedRectangle(cornerRadius: 16)
                    )
                    .overlay {
                        if mentionsMe(message) {
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Theme.gold.opacity(0.65), lineWidth: 1.2)
                        }
                    }
                if let date = message.createdAt {
                    Text(date.formatted(.dateTime.hour().minute()))
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            if !mine { Spacer(minLength: 48) }
        }
        .contextMenu {
            if !mine {
                Button {
                    let mention = "@\(message.authorName) "
                    if !draft.hasPrefix(mention) { draft = mention + draft }
                    isInputFocused = true
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }
            }
            if mine || canModerate {
                Button(role: .destructive) {
                    Task { await socket.remove(message) }
                } label: {
                    Label("Delete message", systemImage: "trash")
                }
            }
            if !mine {
                Button(role: .destructive) {
                    reportingMessage = message
                } label: {
                    Label("Report", systemImage: "flag")
                }
            }
        }
    }

    // MARK: Input

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("", text: $draft,
                      prompt: Text("Message \(roomTitle)…").foregroundColor(.gray),
                      axis: .vertical)
                .lineLimit(1...4)
                #if os(iOS)
                .textInputAutocapitalization(.sentences)
                #endif
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 20))
                .foregroundStyle(Theme.textPrimary)
                .focused($isInputFocused)

            Button {
                let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !isScreening else { return }
                Task { await screenAndSend(text) }
            } label: {
                Group {
                    if isScreening {
                        ProgressView().tint(Theme.onAccent).scaleEffect(0.7)
                    } else {
                        Image(systemName: "paperplane.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(draft.trimmingCharacters(in: .whitespaces).isEmpty
                                             ? Theme.textTertiary : Theme.onAccent)
                    }
                }
                .frame(width: 36, height: 36)
                .background(draft.trimmingCharacters(in: .whitespaces).isEmpty && !isScreening
                            ? AnyShapeStyle(Theme.fill) : AnyShapeStyle(Theme.accentGradient),
                            in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || isScreening)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.background.opacity(0.95))
    }

    /// Runs the on-device content filter, then sends. The draft is kept when a
    /// message is blocked so it can be softened rather than retyped.
    private func screenAndSend(_ text: String) async {
        isScreening = true
        defer { isScreening = false }
        if await ContentScreen.shouldBlock(text) {
            Toasts.shared.show("Let's keep it friendly — that message can't be sent.", icon: "hand.raised")
            return
        }
        // Clear the draft only once the message is actually queued; if the write
        // later fails, put the text back so nothing the user typed is lost.
        let queued = socket.send(text) {
            if draft.isEmpty { draft = text }
        }
        guard queued else {
            Toasts.shared.show("Reconnecting to chat — try again in a second.", icon: "wifi.slash")
            return
        }
        draft = ""
        Haptics.light()
    }

    private func reportMessage(_ message: CommunityMessageDTO, reason: String) async {
        do {
            try await service.report(
                community.id,
                reason: "Chat message \"\(message.content.prefix(120))\": \(reason)",
                targetType: "message",
                targetUserID: message.authorID
            )
            Toasts.shared.show("Thanks — our team will review this message.", icon: "flag")
        } catch {
            Toasts.shared.showError(error)
        }
    }
}
