import SwiftUI

/// Unique navigation wrappers so this screen's pushes never share a value type
/// with destinations registered elsewhere in the same stack (e.g. FriendsView
/// registers UserDTO and WatchPartyDTO). Duplicate same-type registrations
/// corrupt NavigationStack on iOS 26.
nonisolated struct ProfileChatRoute: Hashable, Identifiable {
    let user: UserDTO
    var id: UUID { user.id }
}

nonisolated struct ProfilePartyRoute: Hashable, Identifiable {
    let party: WatchPartyDTO
    var id: UUID { party.id }
}

/// Another user's profile. Profiles themselves are a general feature; the
/// **Message** action is premium and only offered to accepted friends.
struct PublicProfileView: View {
    let userID: UUID
    var preloadedName: String?
    /// Present when opened from the friends list — enables the Watch Party action.
    var friend: FriendDTO?

    @Environment(AuthStore.self) private var auth
    @Environment(SubscriptionStore.self) private var subscriptions
    @Environment(\.dismiss) private var dismiss

    @State private var profile: ProfileDTO?
    @State private var tasteMatch: TasteMatchDTO?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selectedTab: ProfileTab = .saved

    @State private var chatTarget: ProfileChatRoute?
    @State private var showPaywall = false
    @State private var paywallReason = "Messaging friends is a Premium feature."
    /// Pushed when the (premium) shared-list entry is tapped.
    @State private var sharedListTarget: SharedListRoute?
    @State private var requestSent = false
    @State private var showingWatchParty = false
    @State private var activeParty: ProfilePartyRoute?
    @State private var showingBlock = false
    @State private var showingReport = false

    /// Block/report target — works even before the full profile loads.
    private var safetyTarget: UserDTO {
        profile?.user ?? UserDTO(id: userID, email: nil, displayName: preloadedName,
                                 name: nil, bio: nil, isPublic: nil, avatarBase64: nil)
    }
    private var isViewingSelf: Bool { profile?.isSelf == true }

    private let profileService = ProfileService()
    private let friendService = FriendService()

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            ScrollView {
                if let profile {
                    VStack(alignment: .leading, spacing: 20) {
                        header(profile)
                        actionRow(profile)
                        if let tasteMatch, tasteMatch.hasEnoughData, !profile.isSelf {
                            TasteMatchCard(match: tasteMatch, otherName: profile.user.displayLabel)
                        }
                        ProfileStatTiles(
                            saved: profile.savedCount,
                            comments: profile.commentCount,
                            ratings: profile.ratings.count,
                            selectedTab: $selectedTab
                        )
                        ProfileContentTabs(profile: profile, selectedTab: $selectedTab)
                    }
                    .padding()
                } else if isLoading {
                    ProgressView().tint(Theme.accent).padding(.top, 120)
                } else if let errorMessage {
                    VStack(spacing: 10) {
                        Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(Theme.textTertiary)
                        Text(errorMessage)
                            .font(.footnote).foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.center).padding(.horizontal, 40)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 120)
                }
            }
        }
        .navigationTitle(profile?.user.displayLabel ?? preloadedName ?? "Profile")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            if !isViewingSelf {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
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
        }
        .userSafetyActions(user: safetyTarget, showingBlock: $showingBlock,
                           showingReport: $showingReport, onBlocked: { dismiss() })
        // NOTE: no navigationDestination(for: MovieSummary.self) here — every stack
        // that pushes this profile registers it once at the root; a second
        // registration at this depth corrupts navigation on iOS 26.
        .navigationDestination(item: $chatTarget) { route in
            ChatView(otherUser: route.user)
        }
        .navigationDestination(item: $sharedListTarget) { route in
            SharedWatchlistView(friendID: route.friendID, friendName: route.friendName)
        }
        .navigationDestination(item: $activeParty) { route in
            if let uid = auth.user?.id {
                WatchPartyRootView(party: route.party, currentUserID: uid)
            }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(reason: paywallReason)
                .environment(auth)
                .environment(subscriptions)
        }
        .sheet(isPresented: $showingWatchParty) {
            if let friend {
                WatchPartySetupView(friend: friend) { party in activeParty = ProfilePartyRoute(party: party) }
            }
        }
        .task { await load() }
    }

    private func header(_ profile: ProfileDTO) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Their saved posters as the cover — the profile wears its taste.
            ZStack(alignment: .bottomLeading) {
                ProfileCoverBanner(posterURLs: profile.savedMovies.compactMap(\.posterAsURL))
                    .frame(height: 148)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                RingedAvatar(
                    imageData: profile.user.avatarImageData,
                    label: profile.user.displayLabel,
                    size: 84,
                    ringWidth: 3
                )
                .background(Circle().fill(Theme.background))
                .padding(.leading, 12)
                .offset(y: 42)
            }
            .padding(.bottom, 42)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(profile.user.displayLabel)
                        .font(.title2.weight(.black))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if profile.isFriend {
                        Label("Friends", systemImage: "checkmark.seal.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Theme.gold)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Theme.gold.opacity(0.12), in: Capsule())
                    }
                }
                if let realName = profile.user.name, !realName.isEmpty {
                    Text(realName)
                        .font(.subheadline)
                        .foregroundStyle(Theme.textSecondary)
                }
                if let bio = profile.user.bio, !bio.isEmpty {
                    Text(bio)
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.leading)
                }
                InterestChipsRow(interests: profile.user.interests ?? [])
                    .padding(.top, 2)
            }
            .padding(.horizontal, 2)
        }
    }

    @ViewBuilder
    private func actionRow(_ profile: ProfileDTO) -> some View {
        if !profile.isSelf {
            if profile.isFriend {
                VStack(spacing: 10) {
                    Button {
                        if auth.isPremium {
                            chatTarget = ProfileChatRoute(user: profile.user)
                        } else {
                            paywallReason = "Messaging friends is a Premium feature."
                            showPaywall = true
                        }
                    } label: {
                        Label("Message", systemImage: "bubble.left.and.bubble.right.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                LinearGradient(colors: [Theme.gold, Theme.goldSoft],
                                               startPoint: .leading, endPoint: .trailing),
                                in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(Theme.onAccent)
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 10) {
                        if friend != nil {
                            Button {
                                showingWatchParty = true
                            } label: {
                                Label("Watch Party", systemImage: "play.rectangle.on.rectangle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                                    .foregroundStyle(Theme.accent)
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            if auth.isPremium {
                                sharedListTarget = SharedListRoute(
                                    friendID: profile.user.id,
                                    friendName: profile.user.displayLabel
                                )
                            } else {
                                paywallReason = "Shared lists are a Premium feature."
                                showPaywall = true
                            }
                        } label: {
                            Label("Our List", systemImage: "rectangle.stack.badge.person.crop")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if requestSent {
                Text("Friend request sent")
                    .font(.subheadline).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            } else {
                Button {
                    Task { await sendRequest(profile.user) }
                } label: {
                    Label("Add Friend", systemImage: "person.badge.plus")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            profile = try await profileService.profile(userID: userID)
        } catch {
            errorMessage = UserError.friendly(error)
        }
        // Taste match is additive — quietly absent on older servers or thin data.
        if profile?.isSelf != true {
            tasteMatch = try? await profileService.tasteMatch(userID: userID)
        }
    }

    private func sendRequest(_ user: UserDTO) async {
        do {
            _ = try await friendService.sendRequest(userID: user.id)
            requestSent = true
        } catch {
            errorMessage = UserError.friendly(error)
        }
    }
}

// MARK: - Taste match

/// One compact card: how much the viewer's taste overlaps with this profile's.
struct TasteMatchCard: View {
    let match: TasteMatchDTO
    let otherName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                scoreRing
                VStack(alignment: .leading, spacing: 3) {
                    Text("Taste match")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            if !match.bothLoved.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("You both loved")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(match.bothLoved) { title in
                                NavigationLink(value: MovieSummary(
                                    title: title.title, year: nil, imdbID: title.imdbID,
                                    type: nil, poster: title.poster
                                )) {
                                    CachedAsyncImage(url: title.posterURL) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: {
                                        Rectangle().fill(Theme.fill)
                                            .overlay(
                                                Text(title.title)
                                                    .font(.system(size: 8))
                                                    .foregroundStyle(Theme.textTertiary)
                                                    .padding(2)
                                            )
                                    }
                                    .frame(width: 52, height: 76)
                                    .clipShape(RoundedRectangle(cornerRadius: 7))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.gold.opacity(0.3), lineWidth: 1)
        )
    }

    private var scoreRing: some View {
        ZStack {
            Circle()
                .stroke(Theme.fill, lineWidth: 5)
            Circle()
                .trim(from: 0, to: CGFloat(match.score) / 100)
                .stroke(
                    LinearGradient(colors: [Theme.gold, Theme.goldSoft],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    style: StrokeStyle(lineWidth: 5, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            Text("\(match.score)%")
                .font(.caption.weight(.heavy))
                .foregroundStyle(Theme.textPrimary)
        }
        .frame(width: 54, height: 54)
    }

    private var subtitle: String {
        var parts: [String] = []
        if match.sharedTitleCount > 0 {
            parts.append("\(match.sharedTitleCount) shared title\(match.sharedTitleCount == 1 ? "" : "s")")
        }
        if !match.sharedInterests.isEmpty {
            parts.append(match.sharedInterests.prefix(3).joined(separator: ", "))
        }
        if parts.isEmpty {
            parts.append("You and \(otherName) are just getting started")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - User safety (block / report) — shared by chat & profile

enum ReportReason: String, CaseIterable, Identifiable {
    case spam, harassment, inappropriate, impersonation, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .spam: return "Spam"
        case .harassment: return "Harassment or bullying"
        case .inappropriate: return "Inappropriate content"
        case .impersonation: return "Impersonation"
        case .other: return "Something else"
        }
    }
}

/// Adds Block/Report confirmation dialogs for a user. Pair with a toolbar menu
/// that toggles the bindings.
struct UserSafetyActions: ViewModifier {
    let user: UserDTO
    @Binding var showingBlock: Bool
    @Binding var showingReport: Bool
    var onBlocked: () -> Void = {}

    private let service = SafetyService()

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Block \(user.displayLabel)?",
                                isPresented: $showingBlock, titleVisibility: .visible) {
                Button("Block", role: .destructive) {
                    Task { try? await service.block(userID: user.id); onBlocked() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They won't be able to message you, and you won't see each other's profiles.")
            }
            .confirmationDialog("Report \(user.displayLabel)",
                                isPresented: $showingReport, titleVisibility: .visible) {
                ForEach(ReportReason.allCases) { reason in
                    Button(reason.label) {
                        Task { try? await service.reportUser(userID: user.id, reason: reason.label) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Reports are confidential and reviewed by our team.")
            }
    }
}

extension View {
    func userSafetyActions(
        user: UserDTO,
        showingBlock: Binding<Bool>,
        showingReport: Binding<Bool>,
        onBlocked: @escaping () -> Void = {}
    ) -> some View {
        modifier(UserSafetyActions(user: user, showingBlock: showingBlock,
                                   showingReport: showingReport, onBlocked: onBlocked))
    }
}

// MARK: - Blocked users management (Settings → Privacy & Safety)

/// Everyone the signed-in user has blocked, with one-tap unblock.
struct BlockedUsersView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var blocked: [UserDTO] = []
    @State private var isLoading = true
    @State private var unblockingIDs: Set<UUID> = []

    private let service = SafetyService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                if isLoading {
                    ProgressView().tint(Theme.accent)
                } else if blocked.isEmpty {
                    EmptyStateView(
                        icon: "hand.raised.slash",
                        title: "No blocked users",
                        message: "People you block will show up here — you can unblock them any time."
                    )
                } else {
                    List {
                        ForEach(blocked) { user in
                            HStack(spacing: 12) {
                                ProfileAvatar(
                                    imageData: user.avatarImageData,
                                    label: user.displayLabel,
                                    size: 40
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(user.displayLabel)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    if let name = user.name, !name.isEmpty {
                                        Text(name)
                                            .font(.caption)
                                            .foregroundStyle(Theme.textSecondary)
                                    }
                                }
                                Spacer()
                                Button {
                                    Task { await unblock(user) }
                                } label: {
                                    if unblockingIDs.contains(user.id) {
                                        ProgressView().tint(Theme.textSecondary)
                                    } else {
                                        Text("Unblock")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Theme.textPrimary)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(Theme.fill, in: Capsule())
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(unblockingIDs.contains(user.id))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .cardStyle(cornerRadius: 16)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .refreshable { await load() }
                }
            }
            .navigationTitle("Blocked Users")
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
            .task { await load() }
        }
    }

    private func load() async {
        if let loaded = try? await service.blockedUsers() {
            blocked = loaded
        }
        isLoading = false
    }

    private func unblock(_ user: UserDTO) async {
        unblockingIDs.insert(user.id)
        defer { unblockingIDs.remove(user.id) }
        do {
            try await service.unblock(userID: user.id)
            blocked.removeAll { $0.id == user.id }
            Haptics.light()
        } catch {
            Toasts.shared.showError(error)
        }
    }
}
