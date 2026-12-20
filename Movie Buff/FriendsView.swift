import SwiftUI

@Observable
@MainActor
final class NotificationsStore {
    var shares: [SharedMovieDTO] = []
    var friends: [FriendDTO] = []
    var watchParties: [WatchPartyDTO] = []
    /// Persistent server notifications: moderation alerts + proposal decisions.
    var appNotifications: [UserNotificationDTO] = []
    var isLoadingShares = false
    private var storedUnreadCount: Int?
    private let partyService = WatchPartyService()
    private let notificationService = NotificationService()

    func refreshWatchParties() async {
        if let loaded = try? await partyService.listPending() { watchParties = loaded }
    }

    var unreadCount: Int {
        storedUnreadCount ?? shares.filter { !$0.isRead }.count
    }
    var acceptedFriends: [FriendDTO] { friends.filter { $0.status == .accepted } }

    // MARK: Notification buckets (drive tab badges + the unified inbox)

    /// Pending friend requests others have sent you.
    var incomingRequests: [FriendDTO] {
        friends.filter { $0.status == .pending && $0.direction == .incoming }
    }
    var incomingRequestCount: Int { incomingRequests.count }

    /// Watch party invites awaiting your response (you're invited, not yet ready).
    var watchPartyInvites: [WatchPartyDTO] {
        watchParties.filter { $0.statusEnum == .lobby && $0.myStatusEnum == .invited }
    }
    var watchPartyInviteCount: Int { watchPartyInvites.count }

    /// Unread moderation / decision notifications.
    var appUnreadCount: Int { appNotifications.filter { !$0.isRead }.count }

    /// Total count shown on the bell: friend requests + party invites + unread
    /// shares + unread app notifications.
    var totalNotificationCount: Int {
        incomingRequestCount + watchPartyInviteCount + unreadCount + appUnreadCount
    }

    private let service = FriendService()

    /// Lightweight: fetches friends list + unread badge count + open watch parties.
    /// Full inbox is only pulled when the user opens the shares sheet.
    func refresh() async {
        async let friendsTask: [FriendDTO]? = { try? await service.list() }()
        async let countTask: Int? = { try? await service.unreadCount() }()
        async let partiesTask: [WatchPartyDTO]? = { try? await partyService.listPending() }()
        async let appTask: [UserNotificationDTO]? = { [notificationService] in
            try? await notificationService.notifications()
        }()
        let (loadedFriends, count, loadedParties, loadedApp) =
            await (friendsTask, countTask, partiesTask, appTask)
        if let loadedFriends { friends = loadedFriends }
        if let count { storedUnreadCount = count }
        if let loadedParties { watchParties = loadedParties }
        if let loadedApp { appNotifications = loadedApp }
    }

    func markAppNotificationRead(_ id: UUID) async {
        guard let idx = appNotifications.firstIndex(where: { $0.id == id }),
              !appNotifications[idx].isRead else { return }
        try? await notificationService.markRead(id)
        let old = appNotifications[idx]
        appNotifications[idx] = UserNotificationDTO(
            id: old.id, type: old.type, title: old.title, body: old.body,
            communityID: old.communityID, isRead: true, createdAt: old.createdAt
        )
    }

    func removeAppNotification(_ id: UUID) {
        appNotifications.removeAll { $0.id == id }
    }

    func refreshShares() async {
        isLoadingShares = true
        defer { isLoadingShares = false }
        if let loaded = try? await service.inbox() {
            shares = loaded
            storedUnreadCount = nil  // now derived from shares
        }
    }

    func refreshFriends() async {
        if let loaded = try? await service.list() { friends = loaded }
    }

    func refreshUnreadCount() async {
        if let count = try? await service.unreadCount() {
            storedUnreadCount = count
        }
    }

    func markRead(_ shareID: UUID) async {
        try? await service.markShareRead(shareID: shareID)
        if let idx = shares.firstIndex(where: { $0.id == shareID }) {
            let old = shares[idx]
            guard !old.isRead else { return }
            shares[idx] = SharedMovieDTO(
                id: old.id,
                fromUser: old.fromUser,
                imdbID: old.imdbID,
                title: old.title,
                year: old.year,
                posterURL: old.posterURL,
                message: old.message,
                isRead: true
            )
        }
        if let stored = storedUnreadCount {
            storedUnreadCount = max(0, stored - 1)
        }
    }
}

struct FriendsView: View {
    @Environment(NotificationsStore.self) private var notifications
    @Environment(AuthStore.self) private var auth
    @Environment(SubscriptionStore.self) private var subscriptions
    #if os(iOS)
    @Environment(PushCoordinator.self) private var push
    #endif

    @State private var searchQuery = ""
    @State private var searchResults: [UserDTO] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @State private var showingInbox = false
    @State private var showingMessages = false
    @State private var messagesUnread = 0
    @State private var activeParty: WatchPartyDTO?

    private let service = FriendService()
    private let messageService = MessageService()

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var incoming: [FriendDTO] {
        notifications.friends.filter { $0.status == .pending && $0.direction == .incoming }
    }
    private var accepted: [FriendDTO] {
        notifications.friends.filter { $0.status == .accepted }
    }
    private var outgoing: [FriendDTO] {
        notifications.friends.filter { $0.status == .pending && $0.direction == .outgoing }
    }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()

            if !auth.isPremium {
                ScrollView {
                    PremiumUpsell(
                        title: auth.isGuest ? "Sign in to add friends" : "Premium unlocks Friends",
                        message: "Share movies, get recommendations, and start watch parties with friends."
                    )
                }
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    #if os(iOS)
                    notificationPermissionBanner
                    #endif

                    searchSection

                    if let infoMessage {
                        banner(text: infoMessage, color: .green)
                    }
                    if let errorMessage {
                        banner(text: errorMessage, color: .orange)
                    }

                    if !notifications.watchParties.isEmpty, let uid = auth.user?.id {
                        section(title: "Watch Parties", count: notifications.watchParties.count) {
                            VStack(spacing: 0) {
                                ForEach(notifications.watchParties) { party in
                                    watchPartyRow(party, uid: uid)
                                }
                            }
                        }
                    }

                    if !incoming.isEmpty {
                        section(title: "Requests", count: incoming.count) {
                            VStack(spacing: 0) {
                                ForEach(incoming) { friend in
                                    IncomingRequestRow(
                                        friend: friend,
                                        onAccept: { await accept(friend) },
                                        onDecline: { await removeOrDecline(friend) }
                                    )
                                }
                            }
                        }
                    }

                    if !accepted.isEmpty {
                        section(title: "Friends", count: accepted.count) {
                            VStack(spacing: 0) {
                                ForEach(accepted) { friend in
                                    SwipeActionContainer(
                                        actionLabel: "Remove",
                                        actionIcon: "person.badge.minus",
                                        actionColor: .red,
                                        perform: { Task { await removeOrDecline(friend) } }
                                    ) {
                                        NavigationLink(value: friend) {
                                            FriendRow(friend: friend)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    if !outgoing.isEmpty {
                        section(title: "Sent", count: outgoing.count) {
                            VStack(spacing: 0) {
                                ForEach(outgoing) { friend in
                                    SentRequestRow(
                                        friend: friend,
                                        onCancel: { await removeOrDecline(friend) }
                                    )
                                }
                            }
                        }
                    }

                    if notifications.friends.isEmpty {
                        emptyState
                    }
                }
                .padding()
            }
            .refreshable { await notifications.refresh() }
            }
        }
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Image("MovieBuffIcon")
                        .resizable()
                        .scaledToFit()
                        .frame(height: 22)
                    Text("Friends")
                        .font(.sectionTitle)
                        .foregroundStyle(Theme.textPrimary)
                }
            }
            if auth.isPremium {
                ToolbarItem(placement: .automatic) {
                    Button {
                        showingMessages = true
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "bubble.left.and.bubble.right.fill")
                                .font(.title3)
                                .foregroundStyle(Theme.accent)
                                .padding(.top, 5)
                                .padding(.trailing, 5)
                            if messagesUnread > 0 {
                                Text("\(messagesUnread)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Theme.textPrimary)
                                    .contentTransition(.numericText())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.red, in: Capsule())
                                    .offset(x: 3, y: -3)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                    }
                }
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    showingInbox = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "bell.fill")
                            .font(.title3)
                            .foregroundStyle(Theme.accent)
                            .padding(.top, 5)
                            .padding(.trailing, 5)
                        if notifications.totalNotificationCount > 0 {
                            Text("\(notifications.totalNotificationCount)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Theme.textPrimary)
                                .contentTransition(.numericText())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.red, in: Capsule())
                                .offset(x: 3, y: -3)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                }
            }
        }
        .animation(.snappy, value: notifications.totalNotificationCount)
        .animation(.snappy, value: messagesUnread)
        .sheet(isPresented: $showingInbox) {
            NotificationsInboxView()
                .environment(notifications)
                .environment(auth)
        }
        .sheet(isPresented: $showingMessages) {
            MessagesView()
                .environment(auth)
                .environment(subscriptions)
        }
        .navigationDestination(for: FriendDTO.self) { friend in
            PublicProfileView(userID: friend.user.id, preloadedName: friend.displayLabel, friend: friend)
        }
        .navigationDestination(for: UserDTO.self) { user in
            PublicProfileView(userID: user.id, preloadedName: user.displayName)
        }
        .navigationDestination(item: $activeParty) { party in
            if let uid = auth.user?.id {
                WatchPartyRootView(party: party, currentUserID: uid)
            }
        }
        .task {
            if auth.isPremium {
                await notifications.refresh()
                messagesUnread = (try? await messageService.unreadCount()) ?? 0
            }
        }
        .task(id: trimmedQuery) {
            if auth.isPremium { await runSearch() }
        }
        #if os(iOS)
        .task { await push.refreshAuthorizationStatus() }
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private var notificationPermissionBanner: some View {
        switch push.authorizationStatus {
        case .notDetermined:
            permissionBanner(
                title: "Get notified when friends share",
                subtitle: "Enable push notifications to see new shares right away.",
                actionLabel: "Enable",
                action: { Task { await push.requestPermission() } }
            )
        case .denied:
            permissionBanner(
                title: "Notifications are off",
                subtitle: "Turn on notifications in Settings to be alerted when a friend shares a movie.",
                actionLabel: "Open Settings",
                action: { push.openSystemSettings() }
            )
        default:
            EmptyView()
        }
    }

    private func permissionBanner(
        title: String,
        subtitle: String,
        actionLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bell.badge.fill")
                .font(.title3)
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button(actionLabel, action: action)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.accent, in: Capsule())
                .buttonStyle(.plain)
        }
        .padding(12)
        .cardStyle()
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Theme.accent.opacity(0.35), lineWidth: 1)
        )
    }
    #endif

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Find Friends")
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Theme.textSecondary)
                TextField("", text: $searchQuery,
                          prompt: Text("Search by name").foregroundColor(.gray))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .foregroundStyle(Theme.textPrimary)
                if isSearching {
                    ProgressView().tint(Theme.textSecondary).scaleEffect(0.7)
                } else if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                        searchResults = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))

            if trimmedQuery.count == 1 {
                Text("Type at least 2 characters to search.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.leading, 4)
            } else if !trimmedQuery.isEmpty && searchResults.isEmpty && !isSearching {
                Text("No users found.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.leading, 4)
            }

            if !searchResults.isEmpty {
                VStack(spacing: 0) {
                    ForEach(searchResults) { user in
                        UserSearchRow(user: user) {
                            await addFriend(user)
                        }
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image("MovieBuffIcon")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 88, height: 88)
                .opacity(0.85)
            Text("No friends yet")
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)
            Text("Send a request by email to get started.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    @ViewBuilder
    private func section<Content: View>(
        title: String,
        count: Int,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title, count: count)
            content()
        }
    }

    private func banner(text: String, color: Color) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func runSearch() async {
        let query = trimmedQuery
        errorMessage = nil
        guard query.count >= 2 else {
            searchResults = []
            isSearching = false
            return
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let results = try await service.searchUsers(query: query)
            guard !Task.isCancelled else { return }
            searchResults = results
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func addFriend(_ user: UserDTO) async {
        errorMessage = nil
        infoMessage = nil
        do {
            _ = try await service.sendRequest(email: user.email)
            Haptics.success()
            infoMessage = "Request sent to \(user.displayName ?? user.email)."
            searchResults.removeAll { $0.id == user.id }
            await notifications.refreshFriends()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func accept(_ friend: FriendDTO) async {
        errorMessage = nil
        do {
            _ = try await service.accept(friendshipID: friend.friendshipID)
            Haptics.success()
            await notifications.refreshFriends()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeOrDecline(_ friend: FriendDTO) async {
        errorMessage = nil
        do {
            try await service.removeOrDecline(friendshipID: friend.friendshipID)
            await notifications.refreshFriends()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Watch party rows

    @ViewBuilder
    private func watchPartyRow(_ party: WatchPartyDTO, uid: UUID) -> some View {
        WatchPartySwipeRow(
            party: party,
            currentUserID: uid,
            onOpen: { activeParty = party },
            onDismissed: { await notifications.refreshWatchParties() }
        )
    }
}

private struct UserSearchRow: View {
    let user: UserDTO
    let onAdd: () async -> Void
    @State private var isAdding = false

    private var displayLabel: String {
        if let name = user.displayName, !name.isEmpty { return name }
        return user.email
    }

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink(value: user) {
                HStack(spacing: 12) {
                    AvatarView(label: displayLabel)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                        if let realName = user.name, !realName.isEmpty {
                            Text(realName)
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                Task {
                    isAdding = true
                    await onAdd()
                    isAdding = false
                }
            } label: {
                if isAdding {
                    ProgressView().tint(.black)
                        .frame(width: 44, height: 20)
                } else {
                    Label("Add", systemImage: "person.badge.plus")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
            }
            .background(Theme.accent, in: Capsule())
            .buttonStyle(.plain)
            .disabled(isAdding)
        }
        .flatListRow()
    }
}

private struct IncomingRequestRow: View {
    let friend: FriendDTO
    let onAccept: () async -> Void
    let onDecline: () async -> Void

    @State private var isBusy = false

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(label: friend.displayLabel)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.displayLabel).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                if let realName = friend.user.name, !realName.isEmpty {
                    Text(realName).font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            if isBusy {
                ProgressView().tint(Theme.textSecondary)
            } else {
                Button {
                    Task { isBusy = true; await onDecline(); isBusy = false }
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(Theme.textPrimary)
                        .padding(8)
                        .background(Theme.fill, in: Circle())
                }
                .buttonStyle(.plain)
                Button {
                    Task { isBusy = true; await onAccept(); isBusy = false }
                } label: {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Theme.onAccent)
                        .padding(8)
                        .background(Theme.accent, in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .flatListRow()
    }
}

private struct FriendRow: View {
    let friend: FriendDTO

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(label: friend.displayLabel)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.displayLabel).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                if let realName = friend.user.name, !realName.isEmpty {
                    Text(realName).font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .flatListRow()
    }
}

private struct SentRequestRow: View {
    let friend: FriendDTO
    let onCancel: () async -> Void

    @State private var isBusy = false

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(label: friend.displayLabel)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.displayLabel).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                Text("Pending").font(.caption).foregroundStyle(.yellow.opacity(0.8))
            }
            Spacer()
            if isBusy {
                ProgressView().tint(Theme.textSecondary)
            } else {
                Button {
                    Task { isBusy = true; await onCancel(); isBusy = false }
                } label: {
                    Text("Cancel")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Theme.fill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .flatListRow()
    }
}

private struct AvatarView: View {
    let label: String
    var body: some View { InitialAvatar(label: label, size: 40) }
}

struct FriendMoviesView: View {
    let friend: FriendDTO

    @Environment(AuthStore.self) private var auth
    @State private var movies: [SavedMovie] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showingSetup = false
    @State private var activeParty: WatchPartyDTO?

    private let service = FriendService()
    private let columns = [GridItem(.flexible(), spacing: 14),
                           GridItem(.flexible(), spacing: 14)]

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()

            ScrollView {
                if isLoading && movies.isEmpty {
                    PosterGridSkeleton()
                } else if movies.isEmpty {
                    EmptyStateView(
                        icon: "bookmark.slash",
                        title: "Nothing saved yet",
                        message: "\(friend.displayLabel) hasn't saved any movies yet."
                    )
                } else {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(movies) { saved in
                            NavigationLink(value: saved.summary) {
                                MoviePosterCard(movie: saved.summary)
                            }
                            .buttonStyle(.plain)
                            .posterAppear()
                        }
                    }
                    .padding()
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(Theme.textSecondary).padding()
                }
            }
        }
        .navigationTitle("\(friend.displayLabel)'s List")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    showingSetup = true
                } label: {
                    Label("Watch Party", systemImage: "play.rectangle.on.rectangle.fill")
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .sheet(isPresented: $showingSetup) {
            WatchPartySetupView(friend: friend) { party in
                activeParty = party
            }
        }
        .navigationDestination(for: MovieSummary.self) { movie in
            MovieDetailView(imdbID: movie.imdbID)
        }
        .navigationDestination(item: $activeParty) { party in
            if let uid = auth.user?.id {
                WatchPartyRootView(party: party, currentUserID: uid)
            }
        }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            movies = try await service.friendMovies(userID: friend.user.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Unified notifications panel (the top-right bell): friend requests, watch party
/// invites, and shared movies — each as its own section with inline actions.
struct NotificationsInboxView: View {
    @Environment(NotificationsStore.self) private var notifications
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss
    @State private var navImdbID: String?
    @State private var activeParty: WatchPartyDTO?
    @State private var errorMessage: String?
    @State private var reviewTarget: ProposalReviewTarget?

    private let friendService = FriendService()

    private var isEmpty: Bool {
        notifications.incomingRequests.isEmpty
            && notifications.watchParties.isEmpty
            && notifications.shares.isEmpty
            && notifications.appNotifications.isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()

                if isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            if let errorMessage {
                                Text(errorMessage).font(.footnote).foregroundStyle(Theme.textSecondary)
                            }
                            if !notifications.appNotifications.isEmpty { appNotificationsSection }
                            if !notifications.incomingRequests.isEmpty { requestsSection }
                            if !notifications.watchParties.isEmpty { partiesSection }
                            if !notifications.shares.isEmpty { sharesSection }
                        }
                        .padding()
                    }
                    .refreshable {
                        await notifications.refresh()
                        await notifications.refreshShares()
                    }
                }
            }
            .navigationTitle("Notifications")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
            }
            .navigationDestination(item: $navImdbID) { imdbID in
                MovieDetailView(imdbID: imdbID)
            }
            .navigationDestination(item: $activeParty) { party in
                if let uid = auth.user?.id {
                    WatchPartyRootView(party: party, currentUserID: uid)
                }
            }
            .sheet(item: $reviewTarget) { target in
                ProposalReviewSheet(target: target) { notificationID in
                    await notifications.markAppNotificationRead(notificationID)
                }
                .presentationDetents([.medium])
            }
            .task {
                await notifications.refresh()
                await notifications.refreshShares()
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "bell.slash")
                .font(.system(size: 60))
                .foregroundStyle(Theme.textTertiary)
            Text("You're all caught up")
                .foregroundStyle(Theme.textSecondary)
            Text("Friend requests, watch party invites, and movies shared with you will show up here.")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 100)
    }

    @ViewBuilder
    private func sectionHeader(_ title: String, count: Int) -> some View {
        SectionHeader(title, count: count)
    }

    private var appNotificationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("Updates", count: notifications.appUnreadCount > 0 ? notifications.appUnreadCount : nil)
            ForEach(notifications.appNotifications) { notification in
                AppNotificationRow(
                    notification: notification,
                    showReviewActions: auth.user?.isAdmin == true
                        && notification.type == "proposal_review"
                        && notification.communityID != nil,
                    onTap: {
                        Task { await notifications.markAppNotificationRead(notification.id) }
                    },
                    onReview: { approve in
                        reviewTarget = ProposalReviewTarget(notification: notification, approve: approve)
                    }
                )
            }
        }
    }

    private var requestsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Friend Requests", count: notifications.incomingRequests.count)
            ForEach(notifications.incomingRequests) { friend in
                IncomingRequestRow(
                    friend: friend,
                    onAccept: { await respond(friend, accept: true) },
                    onDecline: { await respond(friend, accept: false) }
                )
            }
        }
    }

    private var partiesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Watch Parties", count: notifications.watchParties.count)
            if let uid = auth.user?.id {
                ForEach(notifications.watchParties) { party in
                    WatchPartySwipeRow(
                        party: party,
                        currentUserID: uid,
                        onOpen: { activeParty = party },
                        onDismissed: { await notifications.refreshWatchParties() }
                    )
                }
            }
        }
    }

    private var sharesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Shared Movies", count: notifications.shares.count)
            ForEach(notifications.shares) { share in
                Button {
                    Task {
                        await notifications.markRead(share.id)
                        navImdbID = share.imdbID
                    }
                } label: {
                    ShareRow(share: share)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func respond(_ friend: FriendDTO, accept: Bool) async {
        errorMessage = nil
        do {
            if accept {
                _ = try await friendService.accept(friendshipID: friend.friendshipID)
                Haptics.success()
            } else {
                try await friendService.removeOrDecline(friendshipID: friend.friendshipID)
            }
            await notifications.refreshFriends()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Moderation / app notifications

struct ProposalReviewTarget: Identifiable {
    let notification: UserNotificationDTO
    let approve: Bool
    var id: UUID { notification.id }
}

private struct AppNotificationRow: View {
    let notification: UserNotificationDTO
    let showReviewActions: Bool
    let onTap: () -> Void
    let onReview: (Bool) -> Void

    private var icon: String {
        switch notification.type {
        case "community_report": return "flag.fill"
        case "proposal_review":  return "doc.text.magnifyingglass"
        case "proposal_decision": return "checkmark.seal.fill"
        default: return "bell.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onTap) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 36, height: 36)
                        .background(Theme.surface, in: Circle())

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            if !notification.isRead {
                                Circle().fill(Theme.accent).frame(width: 7, height: 7)
                            }
                            Text(notification.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .multilineTextAlignment(.leading)
                        }
                        Text(notification.body)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                        if let date = notification.createdAt {
                            Text(date.formatted(.relative(presentation: .named)))
                                .font(.caption2)
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)

            if showReviewActions {
                HStack(spacing: 10) {
                    Button { onReview(true) } label: {
                        Label("Approve", systemImage: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)

                    Button(role: .destructive) { onReview(false) } label: {
                        Label("Deny", systemImage: "xmark")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.leading, 48)
            }
        }
        .padding(12)
        .cardStyle()
    }
}

/// Admin sheet to approve/deny a community proposal with a reason that's
/// relayed to the creator's notifications.
private struct ProposalReviewSheet: View {
    let target: ProposalReviewTarget
    let onDone: (UUID) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var isSubmitting = false

    private let communityService = CommunityService()

    private var trimmedReason: String {
        reason.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var canSubmit: Bool {
        (3...500).contains(trimmedReason.count) && !isSubmitting
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 16) {
                    Text(target.notification.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(target.approve
                         ? "Your note goes to the creator with the approval."
                         : "Denying removes the proposal. The creator sees your reason, so keep it clear and kind.")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)

                    TextField("Reason for the creator…", text: $reason, axis: .vertical)
                        .lineLimit(4...8)
                        .padding(12)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(Theme.textPrimary)

                    Button {
                        Task { await submit() }
                    } label: {
                        if isSubmitting {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Text(target.approve ? "Approve Proposal" : "Deny Proposal")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(target.approve ? Theme.accent : .red)
                    .disabled(!canSubmit)

                    Spacer()
                }
                .padding()
            }
            .navigationTitle(target.approve ? "Approve" : "Deny")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
            }
        }
    }

    private func submit() async {
        guard let communityID = target.notification.communityID else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await communityService.reviewProposal(
                communityID, approve: target.approve, reason: trimmedReason
            )
            Haptics.success()
            Toasts.shared.show(
                target.approve
                    ? "Approved — it goes live once the votes are in."
                    : "Proposal denied. The creator has been told why.",
                icon: target.approve ? "checkmark.seal" : "hand.raised"
            )
            await onDone(target.notification.id)
            dismiss()
        } catch {
            Toasts.shared.showError(error)
        }
    }
}

private struct ShareRow: View {
    let share: SharedMovieDTO

    private var fromLabel: String {
        if let name = share.fromUser.displayName, !name.isEmpty { return name }
        return share.fromUser.email
    }

    var body: some View {
        HStack(spacing: 12) {
            CachedAsyncImage(url: share.posterURL.flatMap { URL(string: $0) }) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(2/3, contentMode: .fill)
                default:
                    ZStack {
                        Theme.surface
                        Image(systemName: "film").foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            .frame(width: 44, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if !share.isRead {
                        Circle().fill(Theme.accent).frame(width: 7, height: 7)
                    }
                    Text("\(fromLabel) shared").font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Text(share.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let message = share.message, !message.isEmpty {
                    Text("\u{201C}\(message)\u{201D}")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(12)
        .cardStyle(highlighted: !share.isRead)
    }
}

struct ShareMovieSheet: View {
    let movieID: String
    let title: String
    let year: String?
    let posterURL: String?

    @Environment(\.dismiss) private var dismiss
    @State private var friends: [FriendDTO] = []
    @State private var selectedFriend: FriendDTO?
    @State private var message = ""
    @State private var isSending = false
    @State private var errorMessage: String?
    @State private var successMessage: String?

    private let service = FriendService()

    private var acceptedFriends: [FriendDTO] {
        friends.filter { $0.status == .accepted }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Send \u{201C}\(title)\u{201D} to a friend:")
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal)

                        if acceptedFriends.isEmpty {
                            EmptyStateView(
                                icon: "person.2.slash",
                                title: "No friends yet",
                                message: "Add a friend from the Friends tab to share movies."
                            )
                        } else {
                            VStack(spacing: 8) {
                                ForEach(acceptedFriends) { friend in
                                    Button {
                                        selectedFriend = friend
                                    } label: {
                                        HStack {
                                            Text(friend.displayLabel)
                                                .foregroundStyle(Theme.textPrimary)
                                            Spacer()
                                            if selectedFriend == friend {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(Theme.accent)
                                            } else {
                                                Image(systemName: "circle")
                                                    .foregroundStyle(Theme.textTertiary)
                                            }
                                        }
                                        .padding(12)
                                        .background(
                                            (selectedFriend == friend ? Theme.accent.opacity(0.15) : Theme.surface),
                                            in: RoundedRectangle(cornerRadius: 10)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)

                            VStack(alignment: .leading, spacing: 6) {
                                Text("Message (optional)")
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                                TextField("", text: $message,
                                          prompt: Text("You should watch this!").foregroundColor(.gray),
                                          axis: .vertical)
                                    .lineLimit(3, reservesSpace: true)
                                    .padding(12)
                                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                                    .foregroundStyle(Theme.textPrimary)
                            }
                            .padding(.horizontal)
                        }

                        if let successMessage {
                            Text(successMessage).foregroundStyle(.green).padding(.horizontal)
                        }
                        if let errorMessage {
                            Text(errorMessage).foregroundStyle(Theme.textSecondary).padding(.horizontal)
                        }
                    }
                    .padding(.vertical)
                }
            }
            .navigationTitle("Share")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Theme.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await send() }
                    } label: {
                        if isSending { ProgressView().tint(Theme.accent) }
                        else { Text("Send").foregroundStyle(Theme.accent) }
                    }
                    .disabled(selectedFriend == nil || isSending)
                }
            }
            .task { await loadFriends() }
        }
    }

    private func loadFriends() async {
        do {
            friends = try await service.list()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func send() async {
        guard let selectedFriend else { return }
        isSending = true
        defer { isSending = false }
        errorMessage = nil
        successMessage = nil
        do {
            let request = ShareMovieRequest(
                imdbID: movieID,
                title: title,
                year: year,
                posterURL: posterURL,
                message: message.trimmingCharacters(in: .whitespaces).isEmpty ? nil : message
            )
            _ = try await service.shareMovie(userID: selectedFriend.user.id, request: request)
            Haptics.success()
            successMessage = "Sent to \(selectedFriend.displayLabel)!"
            try? await Task.sleep(nanoseconds: 900_000_000)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
