import SwiftUI

/// Polling-based store for the conversation list + unread badge. Messaging is a
/// premium feature; calls are premium-gated server-side.
@Observable
@MainActor
final class MessagesStore {
    var conversations: [ConversationDTO] = []
    var unreadCount = 0

    private let service = MessageService()

    func refresh() async {
        async let convosTask: [ConversationDTO]? = { try? await service.conversations() }()
        async let countTask: Int? = { try? await service.unreadCount() }()
        let (convos, count) = await (convosTask, countTask)
        if let convos { conversations = convos }
        if let count { unreadCount = count }
    }

    func refreshUnread() async {
        if let count = try? await service.unreadCount() { unreadCount = count }
    }
}

// MARK: - Conversation list

enum MessageFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unread = "Unread"
    var id: String { rawValue }
}

/// The messages bubble icon with an unread-count badge, for toolbar buttons.
struct MessagesIconLabel: View {
    let unread: Int
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.title3)
                .foregroundStyle(Theme.accent)
            if unread > 0 {
                Text("\(min(unread, 99))")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.red, in: Capsule())
                    .offset(x: 9, y: -7)
            }
        }
    }
}

struct MessagesView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss

    @State private var store = MessagesStore()
    @State private var showingNew = false
    @State private var searchText = ""
    @State private var filter: MessageFilter = .all
    @State private var friends: [FriendDTO] = []

    private let friendService = FriendService()

    private var acceptedFriends: [FriendDTO] { friends.filter { $0.status == .accepted } }
    private var conversationUserIDs: Set<UUID> { Set(store.conversations.map { $0.user.id }) }

    private var searchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    private func matches(_ user: UserDTO) -> Bool {
        guard !searchQuery.isEmpty else { return true }
        return user.displayLabel.lowercased().contains(searchQuery)
            || (user.name?.lowercased().contains(searchQuery) ?? false)
    }
    private var filteredConversations: [ConversationDTO] {
        store.conversations.filter { matches($0.user) && (filter == .all || $0.unreadCount > 0) }
    }
    /// Accepted friends you don't yet have a conversation with — the "Suggested" list.
    /// Only shown on the "All" filter (there's nothing "unread" about a suggestion).
    private var suggestions: [FriendDTO] {
        guard filter == .all else { return [] }
        return acceptedFriends.filter { !conversationUserIDs.contains($0.user.id) && matches($0.user) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()

                if !auth.isPremium {
                    ScrollView {
                        PremiumUpsell(
                            title: auth.isGuest ? "Sign in to message friends" : "Premium unlocks Messages",
                            message: "Chat with friends and send each other movies you love."
                        )
                    }
                } else if store.conversations.isEmpty && acceptedFriends.isEmpty {
                    emptyState
                } else {
                    messagesContent
                }
            }
            .navigationTitle("Messages")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.foregroundStyle(Theme.accent)
                }
                if auth.isPremium {
                    ToolbarItem(placement: .primaryAction) {
                        Button { showingNew = true } label: {
                            Image(systemName: "square.and.pencil").foregroundStyle(Theme.accent)
                        }
                    }
                }
            }
            .navigationDestination(for: UserDTO.self) { user in
                ChatView(otherUser: user)
            }
            // Single MovieSummary registration for this stack, so shared-movie
            // bubbles inside a chat (and posters on pushed profiles) navigate.
            .navigationDestination(for: MovieSummary.self) { movie in
                MovieDetailView(imdbID: movie.imdbID)
            }
            .sheet(isPresented: $showingNew) {
                NewMessageSheet()
            }
            .task {
                if auth.isPremium {
                    await store.refresh()
                    await loadFriends()
                }
            }
        }
    }

    private var messagesContent: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                searchBar
                filterChips.padding(.bottom, 2)

                ForEach(filteredConversations) { convo in
                    NavigationLink(value: convo.user) {
                        ConversationRow(conversation: convo)
                    }
                    .buttonStyle(.plain)
                }

                if !suggestions.isEmpty {
                    SectionHeader("Suggested")
                        .padding(.top, 12)
                    ForEach(suggestions) { friend in
                        NavigationLink(value: friend.user) {
                            suggestionRow(friend)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if filteredConversations.isEmpty && suggestions.isEmpty {
                    EmptyStateView(
                        icon: "magnifyingglass",
                        title: "No matches",
                        message: searchQuery.isEmpty
                            ? "Nothing here yet — start a new conversation."
                            : "Nobody matches “\(searchText)”."
                    )
                    .padding(.top, 24)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .refreshable { await store.refresh(); await loadFriends() }
    }

    private var filterChips: some View {
        HStack(spacing: 8) {
            ForEach(MessageFilter.allCases) { f in
                let unreadBadge = f == .unread && store.unreadCount > 0
                Button {
                    withAnimation(.snappy(duration: 0.2)) { filter = f }
                } label: {
                    HStack(spacing: 5) {
                        Text(f.rawValue)
                        if unreadBadge { Text("\(store.unreadCount)").opacity(0.9) }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(filter == f ? Theme.onAccent : Theme.textPrimary)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(filter == f ? Theme.accent : Theme.fill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.textTertiary)
            TextField("", text: $searchText, prompt: Text("Search").foregroundColor(.gray))
                .foregroundStyle(Theme.textPrimary)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(Theme.fill, in: Capsule())
    }

    private func suggestionRow(_ friend: FriendDTO) -> some View {
        HStack(spacing: 12) {
            RingedAvatar(imageData: friend.user.avatarImageData, label: friend.displayLabel, size: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.displayLabel)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                Text((friend.user.name?.isEmpty == false) ? friend.user.name! : "Tap to message")
                    .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer()
            Text("Message").goldCapsule(horizontal: 14, vertical: 7)
        }
        .padding(12)
        .cardStyle(cornerRadius: 16)
    }

    private func loadFriends() async {
        if let loaded = try? await friendService.list() { friends = loaded }
    }

    private var emptyState: some View {
        EmptyStateView(
            icon: "bubble.left.and.bubble.right",
            title: "No messages yet",
            message: "Add friends to start a conversation.",
            actionTitle: "New message",
            action: { showingNew = true }
        )
    }
}

private struct ConversationRow: View {
    let conversation: ConversationDTO

    private var preview: String {
        if let body = conversation.lastMessage.body, !body.isEmpty { return body }
        if let movie = conversation.lastMessage.movie { return "🎬 \(movie.title)" }
        return "Sent a movie"
    }

    var body: some View {
        HStack(spacing: 12) {
            RingedAvatar(imageData: conversation.user.avatarImageData,
                         label: conversation.user.displayLabel, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.user.displayLabel)
                    .font(.subheadline.weight(conversation.unreadCount > 0 ? .bold : .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(preview)
                    .font(.caption)
                    .foregroundStyle(conversation.unreadCount > 0 ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            if conversation.unreadCount > 0 {
                Text("\(conversation.unreadCount)")
                    .font(.caption2.weight(.bold)).foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Theme.accentGradient, in: Capsule())
            } else {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(12)
        .cardStyle(cornerRadius: 16)
    }
}

/// Pick a friend to start/continue a conversation with. The chat opens inside
/// this sheet's own stack (via `navUser`); dismissing the sheet returns to the
/// conversation list, which refreshes on its own.
private struct NewMessageSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var friends: [FriendDTO] = []
    @State private var navUser: UserDTO?
    private let service = FriendService()

    private var accepted: [FriendDTO] { friends.filter { $0.status == .accepted } }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                if accepted.isEmpty {
                    EmptyStateView(
                        icon: "person.2.slash",
                        title: "No friends yet",
                        message: "Add friends from the Friends tab to start messaging."
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(accepted) { friend in
                                // Push via the item-based destination below — this
                                // sheet's stack has no `for: UserDTO` registration,
                                // so a value link here would silently do nothing.
                                Button {
                                    navUser = friend.user
                                } label: {
                                    HStack(spacing: 12) {
                                        RingedAvatar(imageData: friend.user.avatarImageData,
                                                     label: friend.displayLabel, size: 42)
                                        Text(friend.displayLabel)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Theme.textPrimary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    .padding(12)
                                    .cardStyle(cornerRadius: 16)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("New Message")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
            }
            .navigationDestination(item: $navUser) { user in
                ChatView(otherUser: user)
            }
            // Shared-movie bubbles in the chat pushed above link by MovieSummary.
            .navigationDestination(for: MovieSummary.self) { movie in
                MovieDetailView(imdbID: movie.imdbID)
            }
            .task { friends = (try? await service.list()) ?? [] }
        }
    }
}

// MARK: - Chat thread

struct ChatView: View {
    let otherUser: UserDTO

    @Environment(\.dismiss) private var dismiss

    @State private var messages: [MessageDTO] = []
    @State private var draft = ""
    @State private var isSending = false
    @State private var hasLoaded = false
    @State private var showingMoviePicker = false
    @State private var showingBlock = false
    @State private var showingReport = false

    private let service = MessageService()

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            if hasLoaded && messages.isEmpty {
                                threadEmptyState
                            }
                            ForEach(messages) { message in
                                MessageBubble(message: message).id(message.id)
                            }
                        }
                        .padding()
                    }
                    .refreshable { await load() }
                    .onChange(of: messages.count) { _, _ in
                        if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                    }
                }
                inputBar
            }
        }
        .navigationTitle(otherUser.displayLabel)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    ProfileAvatar(imageData: otherUser.avatarImageData,
                                  label: otherUser.displayLabel, size: 28)
                    Text(otherUser.displayLabel)
                        .font(.headline)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    NavigationLink {
                        PublicProfileView(userID: otherUser.id, preloadedName: otherUser.displayLabel)
                    } label: {
                        Label("View Profile", systemImage: "person.crop.circle")
                    }
                    Divider()
                    Button(role: .destructive) { showingBlock = true } label: {
                        Label("Block", systemImage: "hand.raised.fill")
                    }
                    Button(role: .destructive) { showingReport = true } label: {
                        Label("Report", systemImage: "flag.fill")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").foregroundStyle(Theme.accent)
                }
            }
        }
        .userSafetyActions(user: otherUser, showingBlock: $showingBlock,
                           showingReport: $showingReport, onBlocked: { dismiss() })
        .sheet(isPresented: $showingMoviePicker) {
            MoviePickerSheet { movie in
                showingMoviePicker = false
                Task { await send(body: nil, movie: movie) }
            }
        }
        .task { await load() }
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            Button { showingMoviePicker = true } label: {
                Image(systemName: "film").font(.title3).foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .disabled(isSending)

            TextField("", text: $draft,
                      prompt: Text("Message").foregroundColor(.gray), axis: .vertical)
                .lineLimit(1...4)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 18))
                .foregroundStyle(Theme.textPrimary)

            Button {
                let text = draft
                draft = ""
                Task { await send(body: text, movie: nil) }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(canSend ? Theme.onAccent : Theme.textTertiary)
                    .frame(width: 34, height: 34)
                    .background(
                        canSend ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.fill),
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canSend || isSending)
            .animation(.snappy(duration: 0.15), value: canSend)
        }
        .padding(12)
        .background(Theme.background)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var threadEmptyState: some View {
        VStack(spacing: 10) {
            RingedAvatar(imageData: otherUser.avatarImageData,
                         label: otherUser.displayLabel, size: 72, ringWidth: 3)
            Text(otherUser.displayLabel)
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text("Say hi, or send a movie you think they'd love.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private func load() async {
        do {
            messages = try await service.thread(userID: otherUser.id)
            hasLoaded = true
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func send(body: String?, movie: MessageMovieDTO?) async {
        let trimmed = body?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed?.isEmpty == false) || movie != nil else { return }
        isSending = true
        defer { isSending = false }
        do {
            let message = try await service.send(userID: otherUser.id, body: trimmed, movie: movie)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                messages.append(message)
            }
            Haptics.light()
        } catch {
            Toasts.shared.showError(error)
            if let trimmed, movie == nil { draft = trimmed }  // restore on failure
        }
    }
}

private struct MessageBubble: View {
    let message: MessageDTO

    var body: some View {
        HStack {
            if message.isMine { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 6) {
                if let movie = message.movie {
                    NavigationLink(value: MovieSummary(title: movie.title, year: movie.year,
                                                       imdbID: movie.imdbID, type: nil,
                                                       poster: movie.posterURL)) {
                        movieCard(movie)
                    }
                    .buttonStyle(.plain)
                }
                if let body = message.body, !body.isEmpty {
                    Text(body)
                        .font(.subheadline)
                        .foregroundStyle(message.isMine ? Theme.onAccent : Theme.textPrimary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                message.isMine ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.surface),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            if !message.isMine { Spacer(minLength: 40) }
        }
    }

    private func movieCard(_ movie: MessageMovieDTO) -> some View {
        HStack(spacing: 10) {
            CachedAsyncImage(url: movie.posterAsURL) { phase in
                switch phase {
                case .success(let image): image.resizable().aspectRatio(2/3, contentMode: .fill)
                default: ZStack { Color.black.opacity(0.2); Image(systemName: "film").foregroundStyle(Theme.textTertiary) }
                }
            }
            .frame(width: 40, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(message.isMine ? Theme.onAccent : Theme.textPrimary)
                    .lineLimit(2)
                if let year = movie.year, year != "N/A" {
                    Text(year)
                        .font(.caption2)
                        .foregroundStyle((message.isMine ? Theme.onAccent : Theme.textPrimary).opacity(0.7))
                }
            }
            .frame(maxWidth: 160, alignment: .leading)
        }
    }
}

/// Lightweight movie search used to attach a movie to a message.
private struct MoviePickerSheet: View {
    let onPick: (MessageMovieDTO) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MovieSummary] = []
    @State private var isSearching = false

    private let service = MovieService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(results) { movie in
                            Button {
                                onPick(MessageMovieDTO(
                                    imdbID: movie.imdbID,
                                    title: movie.title,
                                    year: movie.year,
                                    posterURL: movie.poster
                                ))
                            } label: {
                                HStack(spacing: 12) {
                                    ProfilePoster(posterURL: movie.posterURL, title: movie.title)
                                        .frame(width: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(movie.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                                        if let year = movie.year {
                                            Text(year).font(.caption).foregroundStyle(Theme.textSecondary)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "paperplane.fill")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.gold)
                                }
                                .padding(10)
                                .cardStyle(cornerRadius: 14)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Send a Movie")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
            }
            .searchable(text: $query, prompt: "Search movies & shows")
            .task(id: query) { await runSearch() }
        }
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { results = []; return }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        if let response = try? await service.search(query: trimmed) {
            results = response.movies
        }
    }
}
