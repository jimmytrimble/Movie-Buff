import SwiftUI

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
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selectedTab: ProfileTab = .saved

    @State private var chatTarget: UserDTO?
    @State private var showPaywall = false
    @State private var requestSent = false
    @State private var showingWatchParty = false
    @State private var activeParty: WatchPartyDTO?
    @State private var showingBlock = false
    @State private var showingReport = false

    /// Block/report target — works even before the full profile loads.
    private var safetyTarget: UserDTO {
        profile?.user ?? UserDTO(id: userID, email: "", displayName: preloadedName,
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
                        statsBar(profile)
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
        .navigationDestination(for: MovieSummary.self) { movie in
            MovieDetailView(imdbID: movie.imdbID)
        }
        .navigationDestination(item: $chatTarget) { user in
            ChatView(otherUser: user)
        }
        .navigationDestination(item: $activeParty) { party in
            if let uid = auth.user?.id {
                WatchPartyRootView(party: party, currentUserID: uid)
            }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(reason: "Messaging friends is a Premium feature.")
                .environment(auth)
                .environment(subscriptions)
        }
        .sheet(isPresented: $showingWatchParty) {
            if let friend {
                WatchPartySetupView(friend: friend) { party in activeParty = party }
            }
        }
        .task { await load() }
    }

    private func header(_ profile: ProfileDTO) -> some View {
        VStack(spacing: 12) {
            ProfileAvatar(imageData: profile.user.avatarImageData,
                          label: profile.user.displayLabel, size: 96)
                .shadow(color: Theme.gold.opacity(0.35), radius: 12, y: 4)
            Text(profile.user.displayLabel)
                .font(.sectionTitle).foregroundStyle(Theme.textPrimary)
            if let bio = profile.user.bio, !bio.isEmpty {
                Text(bio)
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    @ViewBuilder
    private func actionRow(_ profile: ProfileDTO) -> some View {
        if !profile.isSelf {
            if profile.isFriend {
                VStack(spacing: 10) {
                    Button {
                        if auth.isPremium { chatTarget = profile.user }
                        else { showPaywall = true }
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

                    if friend != nil {
                        Button {
                            showingWatchParty = true
                        } label: {
                            Label("Watch Party", systemImage: "play.rectangle.on.rectangle.fill")
                                .font(.headline)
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

    private func statsBar(_ profile: ProfileDTO) -> some View {
        HStack(spacing: 0) {
            stat(profile.savedCount, "Saved")
            divider
            stat(profile.commentCount, "Comments")
            divider
            stat(profile.ratings.count, "Ratings")
        }
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.divider).frame(height: 0.5) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 0.5) }
    }

    private func stat(_ count: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text("\(count)").font(.title3.weight(.black)).foregroundStyle(Theme.textPrimary)
            Text(label).font(.caption2).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var divider: some View {
        Rectangle().fill(Theme.fill).frame(width: 1, height: 28)
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            profile = try await profileService.profile(userID: userID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func sendRequest(_ user: UserDTO) async {
        do {
            _ = try await friendService.sendRequest(email: user.email)
            requestSent = true
        } catch {
            errorMessage = error.localizedDescription
        }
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
