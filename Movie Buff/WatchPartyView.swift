import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Tab root

/// The dedicated Watch Party tab: start a new party with up to 8 people, and see
/// the parties you're currently in. Premium-gated at the `HomeView` tab level.
struct WatchPartyTabView: View {
    @Environment(NotificationsStore.self) private var notifications
    @Environment(AuthStore.self) private var auth

    @State private var showingBuilder = false
    @State private var activeParty: WatchPartyDTO?

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    hero

                    if !notifications.watchParties.isEmpty, let uid = auth.user?.id {
                        VStack(alignment: .leading, spacing: 0) {
                            partiesHeader(count: notifications.watchParties.count)
                                .padding(.bottom, 4)
                            ForEach(notifications.watchParties) { party in
                                WatchPartySwipeRow(
                                    party: party,
                                    currentUserID: uid,
                                    onOpen: { activeParty = party },
                                    onDismissed: { await notifications.refreshWatchParties() }
                                )
                            }
                        }
                    } else {
                        emptyState
                    }
                }
                .padding()
            }
            .refreshable { await notifications.refreshWatchParties() }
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
                    Image(systemName: "popcorn.fill").foregroundStyle(Theme.accent)
                    Text("Watch Party").font(.sectionTitle).foregroundStyle(Theme.textPrimary)
                }
            }
        }
        .sheet(isPresented: $showingBuilder) {
            WatchPartyBuilderView { party in activeParty = party }
                .environment(notifications)
                .environment(auth)
        }
        .navigationDestination(item: $activeParty) { party in
            if let uid = auth.user?.id {
                WatchPartyRootView(party: party, currentUserID: uid)
            }
        }
        .task { await notifications.refreshWatchParties() }
    }

    private func partiesHeader(count: Int) -> some View {
        SectionHeader("Your Parties", count: count)
    }

    /// Posters pulled from the user's current party decks — gives the marquee real
    /// artwork instead of stock iconography.
    private var marqueePosters: [URL] {
        var seen = Set<String>()
        var urls: [URL] = []
        for party in notifications.watchParties {
            for entry in party.deck where seen.insert(entry.imdbID).inserted {
                if let url = entry.posterURL { urls.append(url) }
                if urls.count >= 5 { return urls }
            }
        }
        return urls
    }

    private var hero: some View {
        PartyMarqueeCard(posterURLs: marqueePosters) { showingBuilder = true }
    }

    private var emptyState: some View {
        PartyHowItWorks()
            .padding(.top, 12)
    }
}

// MARK: - Marquee hero

/// The tab's cinematic header: drifting posters (or a sparkle marquee when there
/// are none yet) behind the headline, with the start CTA built in.
private struct PartyMarqueeCard: View {
    let posterURLs: [URL]
    let onStart: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false
    @State private var glow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ZStack(alignment: .bottomLeading) {
                backdrop
                    .frame(height: 148)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                LinearGradient(colors: [.clear, .black.opacity(0.72)],
                               startPoint: .top, endPoint: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                VStack(alignment: .leading, spacing: 3) {
                    Text("TONIGHT'S PICK, TOGETHER")
                        .font(.caption2.weight(.heavy)).tracking(2)
                        .foregroundStyle(Theme.gold)
                    Text("Swipe. Match. Watch.")
                        .font(.system(.title2, design: .rounded).weight(.black))
                        .foregroundStyle(.white)
                }
                .padding(14)
            }

            Text("Invite up to 8 friends and swipe until you all land on the same movie — even filtered to what everyone can stream.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)

            Button(action: onStart) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles.tv.fill")
                        .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                    Text("Start a Watch Party")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundStyle(Theme.onAccent)
                .shadow(color: Theme.gold.opacity(glow ? 0.45 : 0.15), radius: glow ? 16 : 6, y: 4)
            }
            .buttonStyle(PressableButtonStyle())
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { glow = true }
            withAnimation(.easeInOut(duration: 5).repeatForever(autoreverses: true)) { drift = true }
        }
    }

    @ViewBuilder
    private var backdrop: some View {
        if posterURLs.isEmpty {
            // No decks yet — a dark stage with floating gold accents.
            ZStack {
                LinearGradient(colors: [Color(red: 0.14, green: 0.10, blue: 0.02),
                                        Color(red: 0.05, green: 0.04, blue: 0.01)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                ForEach(0..<5, id: \.self) { i in
                    Image(systemName: i.isMultiple(of: 2) ? "popcorn.fill" : "sparkles")
                        .font(.system(size: [34, 22, 28, 18, 24][i]))
                        .foregroundStyle(Theme.gold.opacity(0.22))
                        .offset(x: [-120, -40, 30, 95, 140][i],
                                y: [-28, 34, -42, 20, -10][i] + (drift ? [6, -8, 5, -6, 8][i] : 0))
                }
            }
        } else {
            // Tilted poster marquee from the user's own party decks.
            GeometryReader { geo in
                HStack(spacing: 10) {
                    ForEach(Array(posterURLs.enumerated()), id: \.offset) { i, url in
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Rectangle().fill(Theme.fill)
                        }
                        .frame(width: 86, height: 128)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .rotationEffect(.degrees(i.isMultiple(of: 2) ? -4 : 4))
                        .offset(y: (i.isMultiple(of: 2) ? 8 : -6) + (drift ? (i.isMultiple(of: 2) ? -4 : 4) : 0))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .background(Color.black)
            }
        }
    }
}

// MARK: - Empty state ("how it works")

/// Replaces the flat "no parties" text with a three-beat explainer that sells the flow.
private struct PartyHowItWorks: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    private let steps: [(icon: String, title: String, detail: String)] = [
        ("person.2.badge.plus", "Rally the group", "Pick friends and a deck — your saved lists, a genre, or only what you all can stream."),
        ("hand.draw.fill", "Everyone swipes", "Right on what sounds good tonight, left on what doesn't."),
        ("party.popper.fill", "First unanimous pick wins", "The moment you all agree, it's movie time — with SharePlay one tap away."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How it works")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Theme.textPrimary)
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: step.icon)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.gold)
                        .frame(width: 38, height: 38)
                        .background(Theme.gold.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(step.detail)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 16)
                .animation(
                    reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.8).delay(Double(i) * 0.12),
                    value: shown
                )
            }
        }
        .onAppear { shown = true }
    }
}

// MARK: - Router (lobby vs swipe)

/// Decides whether to show the readiness lobby or the swipe deck for a party.
struct WatchPartyRootView: View {
    let party: WatchPartyDTO
    let currentUserID: UUID

    var body: some View {
        if party.statusEnum == .lobby {
            WatchPartyLobbyView(party: party, currentUserID: currentUserID)
        } else {
            WatchPartySwipeView(party: party, currentUserID: currentUserID)
        }
    }
}

// MARK: - Builder

struct WatchPartyBuilderView: View {
    /// Optional pre-selected friend (e.g. launched from a friend's profile).
    var presetFriend: UserDTO?
    let onCreated: (WatchPartyDTO) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AuthStore.self) private var auth

    @State private var source: WatchPartySource = .shuffle
    @State private var selectedGenre: String?
    @State private var categories: [String] = []
    @State private var selected: [UUID: UserDTO] = [:]
    @State private var onlyShared = false
    @State private var isStarting = false
    @State private var errorMessage: String?

    private let service = WatchPartyService()
    private let movies = MovieService()

    private var currentUserID: UUID? { auth.user?.id }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        sourcePicker
                        if source == .genre { genrePicker }
                        if source != .shuffle { sharedServicesToggle }

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Invite (\(selected.count)/7)")
                                    .font(.headline).foregroundStyle(Theme.textPrimary)
                                Spacer()
                            }
                            FriendMultiPicker(
                                selected: $selected,
                                excludedIDs: Set([currentUserID].compactMap { $0 }),
                                maxSelectable: 7
                            )
                        }

                        if let errorMessage {
                            Text(errorMessage).font(.footnote).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("New Watch Party")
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
                        Task { await start() }
                    } label: {
                        if isStarting {
                            ProgressView().tint(Theme.accent)
                        } else {
                            Text("Create").fontWeight(.semibold)
                                .foregroundStyle(canStart ? Theme.accent : .white.opacity(0.35))
                        }
                    }
                    .disabled(!canStart || isStarting)
                }
            }
            .task { await loadCategories() }
            .onAppear {
                if let presetFriend, selected.isEmpty {
                    selected[presetFriend.id] = presetFriend
                }
            }
        }
    }

    private var canStart: Bool {
        !selected.isEmpty && (source != .genre || (selectedGenre?.isEmpty == false))
    }

    private var sourcePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pick from")
                .font(.headline).foregroundStyle(Theme.textPrimary)
            HStack(spacing: 8) {
                sourceChip("Shuffle Our Lists", value: .shuffle, icon: "shuffle")
                sourceChip("A Genre", value: .genre, icon: "theatermasks")
                sourceChip("All Movies", value: .all, icon: "sparkles")
            }
        }
    }

    private func sourceChip(_ label: String, value: WatchPartySource, icon: String) -> some View {
        Button { source = value } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3)
                Text(label).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 76)
            .padding(8)
            .background(source == value ? Theme.accent : Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(source == value ? Color.black : Color.white)
        }
        .buttonStyle(.plain)
    }

    /// "Tonight" mode: only deal titles streamable on services everyone has.
    private var sharedServicesToggle: some View {
        Toggle(isOn: $onlyShared) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Only what we can all stream")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("Builds the deck from services everyone in the party has (set yours in Profile → Edit).")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .tint(Theme.accent)
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private var genrePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Genre").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
            if categories.isEmpty {
                ProgressView().tint(Theme.textSecondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                    ForEach(categories, id: \.self) { g in
                        Button { selectedGenre = g } label: {
                            Text(g)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity)
                                .background(selectedGenre == g ? Theme.accent : Color.white.opacity(0.08),
                                            in: Capsule())
                                .foregroundStyle(selectedGenre == g ? .black : .white)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func loadCategories() async {
        if categories.isEmpty {
            categories = (try? await movies.categories()) ?? []
        }
    }

    private func start() async {
        isStarting = true
        errorMessage = nil
        defer { isStarting = false }
        do {
            let party = try await service.create(
                inviteeIDs: Array(selected.keys),
                source: source,
                genre: source == .genre ? selectedGenre : nil,
                onlyShared: onlyShared && source != .shuffle
            )
            onCreated(party)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Friend multi-picker (shared by builder + invite sheet)

struct FriendMultiPicker: View {
    @Binding var selected: [UUID: UserDTO]
    let excludedIDs: Set<UUID>
    let maxSelectable: Int

    @Environment(NotificationsStore.self) private var notifications
    @State private var query = ""
    @State private var searchResults: [UserDTO] = []
    @State private var isSearching = false
    @State private var pendingNonFriend: UserDTO?

    private let service = FriendService()

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var friendIDs: Set<UUID> {
        Set(notifications.acceptedFriends.map { $0.user.id })
    }
    private var acceptedFriends: [UserDTO] {
        notifications.acceptedFriends.map { $0.user }.filter { !excludedIDs.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            searchField

            if !trimmed.isEmpty {
                if isSearching {
                    ProgressView().tint(Theme.textSecondary).frame(maxWidth: .infinity)
                } else if searchResults.isEmpty {
                    Text("No users found.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                } else {
                    ForEach(searchResults) { user in pickerRow(user, isFriend: friendIDs.contains(user.id)) }
                }
            } else if acceptedFriends.isEmpty {
                Text("You have no friends yet — search by name or email to invite anyone.")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
            } else {
                ForEach(acceptedFriends) { user in pickerRow(user, isFriend: true) }
            }
        }
        .task(id: trimmed) { await runSearch() }
        .alert("Not in your friends list", isPresented: Binding(
            get: { pendingNonFriend != nil },
            set: { if !$0 { pendingNonFriend = nil } }
        )) {
            Button("Invite anyway") {
                if let user = pendingNonFriend { add(user) }
                pendingNonFriend = nil
            }
            Button("Cancel", role: .cancel) { pendingNonFriend = nil }
        } message: {
            if let user = pendingNonFriend {
                Text("\(label(for: user)) isn't in your friends list. Invite them to this watch party anyway?")
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.textSecondary)
            TextField("", text: $query,
                      prompt: Text("Search people by name or email").foregroundColor(.gray))
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .foregroundStyle(Theme.textPrimary)
            if !query.isEmpty {
                Button { query = ""; searchResults = [] } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
    }

    private func pickerRow(_ user: UserDTO, isFriend: Bool) -> some View {
        let isSelected = selected[user.id] != nil
        return Button { toggle(user, isFriend: isFriend) } label: {
            HStack(spacing: 12) {
                PartyAvatarView(label: label(for: user))
                VStack(alignment: .leading, spacing: 2) {
                    Text(label(for: user))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                    if !isFriend {
                        Text("Not a friend")
                            .font(.caption2).foregroundStyle(.orange.opacity(0.9))
                    }
                }
                Spacer()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Theme.accent : Theme.textTertiary)
            }
            .padding(10)
            .background(
                isSelected ? Theme.accent.opacity(0.15) : Theme.surface,
                in: RoundedRectangle(cornerRadius: 12)
            )
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ user: UserDTO, isFriend: Bool) {
        if selected[user.id] != nil {
            selected[user.id] = nil
        } else if selected.count < maxSelectable {
            if isFriend {
                add(user)
            } else {
                pendingNonFriend = user   // confirm before inviting a non-friend
            }
        }
    }

    private func add(_ user: UserDTO) {
        guard selected.count < maxSelectable else { return }
        selected[user.id] = user
    }

    private func label(for user: UserDTO) -> String {
        if let name = user.displayName, !name.isEmpty { return name }
        return user.email
    }

    private func runSearch() async {
        guard trimmed.count >= 2 else { searchResults = []; isSearching = false; return }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        let results = (try? await service.searchUsers(query: trimmed)) ?? []
        guard !Task.isCancelled else { return }
        searchResults = results.filter { !excludedIDs.contains($0.id) }
    }
}

// MARK: - Invite-more sheet (host, during lobby)

struct WatchPartyInvitePeopleSheet: View {
    let party: WatchPartyDTO
    let onUpdated: (WatchPartyDTO) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(NotificationsStore.self) private var notifications
    @State private var selected: [UUID: UserDTO] = [:]
    @State private var isSending = false
    @State private var errorMessage: String?

    private let service = WatchPartyService()

    private var remaining: Int { max(0, 8 - party.inPlayParticipants.count) }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Add up to \(remaining) more")
                            .font(.headline).foregroundStyle(Theme.textPrimary)
                        FriendMultiPicker(
                            selected: $selected,
                            excludedIDs: Set(party.participants.map { $0.user.id }),
                            maxSelectable: remaining
                        )
                        .environment(notifications)
                        if let errorMessage {
                            Text(errorMessage).font(.footnote).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Add People")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await sendInvites() }
                    } label: {
                        if isSending { ProgressView().tint(Theme.accent) }
                        else { Text("Invite").foregroundStyle(Theme.accent) }
                    }
                    .disabled(selected.isEmpty || isSending)
                }
            }
        }
    }

    private func sendInvites() async {
        isSending = true
        errorMessage = nil
        defer { isSending = false }
        do {
            let updated = try await service.invite(party.id, inviteeIDs: Array(selected.keys))
            onUpdated(updated)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Lobby

struct WatchPartyLobbyView: View {
    @State private var party: WatchPartyDTO
    let currentUserID: UUID

    @Environment(\.dismiss) private var dismiss
    @Environment(NotificationsStore.self) private var notifications

    @State private var isBusy = false
    @State private var showStartConfirm = false
    @State private var showingInvite = false
    @State private var errorMessage: String?
    @State private var pollTask: Task<Void, Never>?

    private let service = WatchPartyService()

    init(party: WatchPartyDTO, currentUserID: UUID) {
        _party = State(initialValue: party)
        self.currentUserID = currentUserID
    }

    var body: some View {
        Group {
            if party.statusEnum == .lobby {
                lobbyContent
            } else {
                WatchPartySwipeView(party: party, currentUserID: currentUserID)
            }
        }
        .onAppear { startPolling() }
        .onDisappear { pollTask?.cancel() }
    }

    private var lobbyContent: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    participantList
                    if let errorMessage {
                        Text(errorMessage).font(.footnote).foregroundStyle(Theme.textSecondary)
                    }
                    actions
                }
                .padding()
            }
        }
        .navigationTitle("Lobby")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .alert("Not everyone's ready", isPresented: $showStartConfirm) {
            Button("Start anyway", role: .destructive) { Task { await hostStart() } }
            Button("Keep waiting", role: .cancel) {}
        } message: {
            Text("Only people who are ready will join. You won't be able to add the others back to this party once it starts.")
        }
        .sheet(isPresented: $showingInvite) {
            WatchPartyInvitePeopleSheet(party: party) { updated in party = updated }
                .environment(notifications)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(party.allReady ? "Everyone's ready!" : "Getting ready…")
                .font(.title2.bold()).foregroundStyle(Theme.textPrimary)
            Text(sourceLine)
                .font(.footnote).foregroundStyle(Theme.textSecondary)
        }
    }

    private var sourceLine: String {
        switch party.sourceEnum {
        case .shuffle: return "From everyone's saved lists · \(party.deck.count) movies"
        case .genre:   return "\(party.genre ?? "Genre") · \(party.deck.count) movies"
        case .all:     return "All movies · \(party.deck.count) movies"
        }
    }

    private var participantList: some View {
        VStack(spacing: 10) {
            ForEach(party.inPlayParticipants) { p in
                HStack(spacing: 12) {
                    PartyAvatarView(label: p.displayLabel)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(p.displayLabel)
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                            if p.isHost {
                                Text("HOST")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Theme.onAccent)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Theme.accent, in: Capsule())
                            }
                        }
                        Text(p.isReady ? "Ready" : "Invited")
                            .font(.caption)
                            .foregroundStyle(p.isReady ? .green : .white.opacity(0.5))
                    }
                    Spacer()
                    Image(systemName: p.isReady ? "checkmark.circle.fill" : "hourglass")
                        .foregroundStyle(p.isReady ? .green : .white.opacity(0.4))
                }
                .padding(12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if party.isHost {
            Button { startTapped() } label: {
                primaryLabel(party.allReady ? "Start Watch Party" : "Start Now")
            }
            .disabled(isBusy)

            if party.inPlayParticipants.count < 8 {
                Button { showingInvite = true } label: {
                    secondaryLabel("Add People", icon: "person.badge.plus")
                }
            }
            Text("Starts automatically once everyone's ready.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .center)

            destructiveButton("Cancel Party") { await leave() }
        } else {
            if party.myStatusEnum == .ready {
                primaryLabel("You're ready — waiting on host").opacity(0.5)
            } else {
                Button { Task { await markReady() } } label: {
                    primaryLabel("I'm Ready")
                }
                .disabled(isBusy)
            }
            destructiveButton("Decline") { await leave() }
        }
    }

    private func primaryLabel(_ text: String) -> some View {
        HStack {
            if isBusy { ProgressView().tint(.black) }
            Text(text).font(.headline)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
        .foregroundStyle(Theme.onAccent)
    }

    private func secondaryLabel(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(Theme.textPrimary)
    }

    private func destructiveButton(_ text: String, action: @escaping () async -> Void) -> some View {
        Button(role: .destructive) { Task { await action() } } label: {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
        }
        .foregroundStyle(Theme.textSecondary)
        .disabled(isBusy)
    }

    private func startTapped() {
        if party.allReady {
            Task { await hostStart() }
        } else {
            showStartConfirm = true
        }
    }

    // MARK: Actions

    private func markReady() async {
        isBusy = true; errorMessage = nil
        defer { isBusy = false }
        do { party = try await service.markReady(party.id) }
        catch { errorMessage = error.localizedDescription }
    }

    private func hostStart() async {
        isBusy = true; errorMessage = nil
        defer { isBusy = false }
        do { party = try await service.hostStart(party.id) }
        catch { errorMessage = error.localizedDescription }
    }

    private func leave() async {
        isBusy = true; errorMessage = nil
        defer { isBusy = false }
        do {
            try await service.decline(party.id)
            await notifications.refreshWatchParties()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { return }
                guard party.statusEnum == .lobby else { return }   // hand off to swipe view
                if let refreshed = try? await service.get(party.id) {
                    await MainActor.run { self.party = refreshed }
                }
            }
        }
    }
}

// MARK: - Swipe

struct WatchPartySwipeView: View {
    @State private var party: WatchPartyDTO
    let currentUserID: UUID

    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int = 0
    @State private var dragOffset: CGSize = .zero
    @State private var isFlipped: Bool = false
    @State private var isVoting: Bool = false
    @State private var errorMessage: String?
    @State private var pollTask: Task<Void, Never>?
    @State private var matchAppeared = false
    @State private var matchPulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let service = WatchPartyService()

    init(party: WatchPartyDTO, currentUserID: UUID) {
        _party = State(initialValue: party)
        self.currentUserID = currentUserID
    }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            VStack(spacing: 16) {
                header
                if party.statusEnum == .matched, let matchedID = party.matchedImdbID,
                   let matchedMovie = party.deck.first(where: { $0.imdbID == matchedID }) {
                    matchedView(matchedMovie)
                } else if currentIndex < party.deck.count {
                    cardStack
                    controls
                } else {
                    exhaustedView
                }
                if let errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(Theme.textSecondary).padding()
                }
            }
            .padding()
        }
        .navigationTitle("Watch Party")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    Task {
                        try? await service.end(party.id)
                        dismiss()
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .onAppear { startPolling() }
        .onDisappear { pollTask?.cancel() }
    }

    // MARK: Header

    private var otherNames: String {
        let names = party.others(excluding: currentUserID)
            .filter { $0.isReady }
            .map { $0.displayLabel }
        if names.isEmpty { return "your party" }
        if names.count <= 2 { return names.joined(separator: " & ") }
        return "\(names[0]), \(names[1]) +\(names.count - 2)"
    }

    private var header: some View {
        VStack(spacing: 4) {
            Text("Watching with \(otherNames)")
                .font(.subheadline).foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            Text("\(currentIndex + 1) / \(party.deck.count)")
                .font(.caption).foregroundStyle(Theme.textTertiary)
            if party.onlyShared == true {
                Label("Everything here streams on services you all have", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.gold)
            }
        }
    }

    // MARK: Card stack

    private var cardStack: some View {
        ZStack {
            if currentIndex + 1 < party.deck.count {
                cardView(party.deck[currentIndex + 1], showBack: false)
                    .scaleEffect(0.94)
                    .opacity(0.6)
                    .offset(y: 12)
            }
            cardView(party.deck[currentIndex], showBack: isFlipped)
                .offset(x: dragOffset.width, y: dragOffset.height)
                .rotationEffect(.degrees(Double(dragOffset.width / 20)))
                .overlay(alignment: .topLeading) { likeStamp }
                .overlay(alignment: .topTrailing) { nopeStamp }
                .gesture(dragGesture)
                .onTapGesture(count: 2) {
                    withAnimation(.spring) { isFlipped.toggle() }
                }
        }
        .frame(maxHeight: .infinity)
    }

    private func cardView(_ movie: WatchPartyDeckEntry, showBack: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20)
                .fill(Theme.surface)
                .shadow(color: .black.opacity(0.6), radius: 12, y: 8)

            if showBack {
                cardBack(movie)
            } else {
                cardFront(movie)
            }
        }
        .aspectRatio(2/3, contentMode: .fit)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Theme.divider, lineWidth: 1)
        )
    }

    private func cardFront(_ movie: WatchPartyDeckEntry) -> some View {
        ZStack(alignment: .bottomLeading) {
            AsyncImage(url: movie.posterURL) { phase in
                switch phase {
                case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                default: Theme.surface
                }
            }
            LinearGradient(
                colors: [.clear, .black.opacity(0.85)],
                startPoint: .center, endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 4) {
                Text(movie.title)
                    .font(.title3.bold()).foregroundStyle(Theme.textPrimary).lineLimit(2)
                if let year = movie.year, !year.isEmpty {
                    Text(year).font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Text("Double-tap for details")
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
            }
            .padding()
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    @State private var backDetail: MovieDetail?

    private func cardBack(_ movie: WatchPartyDeckEntry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(movie.title).font(.title3.bold()).foregroundStyle(Theme.textPrimary)
                if let detail = backDetail, detail.imdbID == movie.imdbID {
                    if let rating = detail.imdbRating, rating != "N/A" {
                        Label(rating, systemImage: "star.fill").foregroundStyle(.yellow).font(.caption)
                    }
                    if let genre = detail.genre { Text(genre).font(.footnote).foregroundStyle(Theme.textSecondary) }
                    if let plot = detail.plot { Text(plot).font(.footnote).foregroundStyle(Theme.textPrimary) }
                    if let actors = detail.actors, actors != "N/A" {
                        Text("Cast: \(actors)").font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    HStack { ProgressView().tint(Theme.textSecondary); Text("Loading…").foregroundStyle(Theme.textSecondary) }
                        .task { backDetail = try? await MovieService().detail(imdbID: movie.imdbID) }
                }
                Text("Double-tap to flip back").font(.caption2).foregroundStyle(Theme.textTertiary)
            }
            .padding()
        }
    }

    private var likeStamp: some View {
        Text("YES")
            .font(.system(size: 44, weight: .heavy))
            .foregroundStyle(.green)
            .padding(8)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.green, lineWidth: 3))
            .rotationEffect(.degrees(-14))
            .opacity(Double(max(0, min(1, dragOffset.width / 120))))
            .padding()
    }

    private var nopeStamp: some View {
        Text("NOPE")
            .font(.system(size: 44, weight: .heavy))
            .foregroundStyle(.red)
            .padding(8)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.red, lineWidth: 3))
            .rotationEffect(.degrees(14))
            .opacity(Double(max(0, min(1, -dragOffset.width / 120))))
            .padding()
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                if !isVoting { dragOffset = value.translation }
            }
            .onEnded { value in
                let threshold: CGFloat = 100
                if value.translation.width > threshold {
                    swipeAway(right: true)
                } else if value.translation.width < -threshold {
                    swipeAway(right: false)
                } else {
                    withAnimation(.spring) { dragOffset = .zero }
                }
            }
    }

    private var controls: some View {
        HStack(spacing: 40) {
            circleButton(icon: "xmark", color: .red) { swipeAway(right: false) }
            circleButton(icon: "heart.fill", color: .green) { swipeAway(right: true) }
        }
        .disabled(isVoting)
        .padding(.bottom, 12)
    }

    private func circleButton(icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title2.bold())
                .foregroundStyle(color)
                .frame(width: 56, height: 56)
                .background(Theme.surface, in: Circle())
                .overlay(Circle().stroke(color.opacity(0.5), lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    // MARK: Match / exhausted

    private func matchedView(_ movie: WatchPartyDeckEntry) -> some View {
        VStack(spacing: 16) {
            Text("Everyone's in! 🍿").font(.title.bold()).foregroundStyle(Theme.accent)
            AsyncImage(url: movie.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(2/3, contentMode: .fit)
                default:
                    Theme.surface.aspectRatio(2/3, contentMode: .fit)
                }
            }
            .frame(maxWidth: 220)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: Theme.gold.opacity(matchPulse ? 0.75 : 0.25),
                    radius: matchPulse ? 30 : 12)
            .scaleEffect(matchAppeared ? 1 : 0.7)
            .opacity(matchAppeared ? 1 : 0)

            Text(movie.title).font(.title3.bold()).foregroundStyle(Theme.textPrimary).multilineTextAlignment(.center)

            NavigationLink {
                MovieDetailView(imdbID: movie.imdbID)
            } label: {
                Text("Watch This")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(Theme.onAccent)
            }

            Button {
                Task { await continueSwiping() }
            } label: {
                Text(continueButtonLabel)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        .padding(.horizontal)
        .onAppear {
            guard !reduceMotion else { matchAppeared = true; return }
            withAnimation(.spring(response: 0.5, dampingFraction: 0.6)) { matchAppeared = true }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { matchPulse = true }
        }
        .onDisappear { matchAppeared = false; matchPulse = false }
    }

    private var continueButtonLabel: String {
        let waiting = party.readyParticipants.filter { !$0.wantsContinue }.count
        if party.iWantContinue, waiting > 0 {
            return "Waiting on \(waiting) more…"
        }
        return "Continue Shuffling"
    }

    private var exhaustedView: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack").font(.system(size: 60)).foregroundStyle(Theme.textTertiary)
            Text("You've seen every movie in the deck.")
                .foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            Button("End Party") {
                Task { try? await service.end(party.id); dismiss() }
            }
            .foregroundStyle(Theme.accent)
        }
        .padding()
    }

    // MARK: Actions

    private func swipeAway(right: Bool) {
        guard currentIndex < party.deck.count else { return }
        isVoting = true
        let movie = party.deck[currentIndex]
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
        withAnimation(.easeOut(duration: 0.25)) {
            dragOffset.width = right ? 800 : -800
        }
        Task {
            defer { isVoting = false }
            do {
                let result = try await service.vote(party.id, imdbID: movie.imdbID, vote: right)
                party = result.party
                #if os(iOS)
                if result.matchTriggered {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
                #endif
            } catch {
                errorMessage = error.localizedDescription
            }
            currentIndex += 1
            isFlipped = false
            backDetail = nil
            dragOffset = .zero
        }
    }

    private func continueSwiping() async {
        do {
            party = try await service.continueSwiping(party.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { return }
                if let refreshed = try? await service.get(party.id) {
                    await MainActor.run { self.party = refreshed }
                }
            }
        }
    }
}

// MARK: - Invite row (Friends tab + Party tab)

struct WatchPartyInviteRow: View {
    let party: WatchPartyDTO
    let currentUserID: UUID

    /// Everyone in the party besides me — fills the avatar cluster + title. Prefers
    /// still-active members, but falls back to anyone who was in the party (e.g. a
    /// partner who left after a match) so the row always shows who it's with.
    private var others: [WatchPartyParticipantDTO] {
        let inPlay = party.inPlayParticipants.filter { $0.user.id != currentUserID }
        if !inPlay.isEmpty { return inPlay }
        return party.participants.filter { $0.user.id != currentUserID }
    }

    /// Total people in the party (the shown members plus me).
    private var groupSize: Int { others.count + 1 }

    private var title: String {
        let names = others.map(\.displayLabel)
        switch names.count {
        case 0:  return party.isHost ? "Your watch party" : party.hostLabel
        case 1:  return names[0]
        case 2:  return "\(names[0]) & \(names[1])"
        default: return "\(names[0]), \(names[1]) +\(names.count - 2)"
        }
    }

    private var subtitle: String {
        switch party.statusEnum {
        case .lobby:
            if party.isHost {
                let waiting = party.inPlayParticipants.filter { !$0.isReady }.count
                return waiting == 0 ? "Everyone's ready — tap to start" : "Waiting for \(waiting)…"
            } else if party.myStatusEnum == .ready {
                return "You're ready — waiting to start"
            } else {
                return "Invited you — tap to join"
            }
        case .active:  return "Swiping now"
        case .matched: return "It's a match!"
        case .ended:   return "Ended"
        }
    }

    private var callToAction: String {
        if party.statusEnum == .lobby, !party.isHost, party.myStatusEnum != .ready { return "Join" }
        return "Open"
    }

    var body: some View {
        HStack(spacing: 12) {
            avatarCluster

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            deckFan

            Text(callToAction).goldCapsule(horizontal: 14, vertical: 7)
        }
        .flatListRow()
    }

    /// A tiny fan of the deck's posters — the match's poster alone once matched.
    @ViewBuilder
    private var deckFan: some View {
        let entries: [WatchPartyDeckEntry] = {
            if let matchedID = party.matchedImdbID,
               let match = party.deck.first(where: { $0.imdbID == matchedID }) {
                return [match]
            }
            return Array(party.deck.prefix(3))
        }()
        if !entries.isEmpty {
            HStack(spacing: -10) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { i, entry in
                    AsyncImage(url: entry.posterURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Rectangle().fill(Theme.fill)
                    }
                    .frame(width: 26, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(party.statusEnum == .matched ? Theme.gold : Theme.surface, lineWidth: 1.5)
                    )
                    .rotationEffect(.degrees(entries.count > 1 ? Double(i - 1) * 6 : 0))
                    .zIndex(Double(i))
                }
            }
            .padding(.trailing, 2)
        }
    }

    /// Overlapping initial bubbles for the other members, with a people-count
    /// badge once the group reaches three.
    private var avatarCluster: some View {
        let shown = Array(others.prefix(2))
        return ZStack(alignment: .topTrailing) {
            HStack(spacing: -12) {
                if shown.isEmpty {
                    Image(systemName: "film.stack")
                        .foregroundStyle(Theme.accent)
                        .font(.title3)
                        .frame(width: 40, height: 40)
                        .background(Theme.accent.opacity(0.15), in: Circle())
                } else {
                    ForEach(shown) { participant in
                        InitialAvatar(label: participant.displayLabel, size: 40,
                                      singleInitial: true, ring: true)
                    }
                }
            }
            if groupSize >= 3 {
                Text("\(groupSize)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(minWidth: 14)
                    .padding(.vertical, 2).padding(.horizontal, 5)
                    .background(Theme.accent, in: Capsule())
                    .overlay(Capsule().stroke(Theme.surface, lineWidth: 1.5))
                    .offset(x: 8, y: -6)
            }
        }
    }
}

/// Watch-party row wrapped in swipe-to-dismiss. Host → "Cancel" the party; invitee
/// in the lobby → "Decline" (notifies the host); otherwise → "Leave".
struct WatchPartySwipeRow: View {
    let party: WatchPartyDTO
    let currentUserID: UUID
    let onOpen: () -> Void
    let onDismissed: () async -> Void

    private let service = WatchPartyService()

    private var appearance: (label: String, icon: String) {
        if party.isHost { return ("Cancel", "trash.fill") }
        if party.statusEnum == .lobby { return ("Decline", "xmark") }
        return ("Leave", "rectangle.portrait.and.arrow.right")
    }

    var body: some View {
        SwipeActionContainer(
            actionLabel: appearance.label,
            actionIcon: appearance.icon,
            actionColor: .red,
            perform: { Task { await dismiss() } }
        ) {
            Button(action: onOpen) {
                WatchPartyInviteRow(party: party, currentUserID: currentUserID)
            }
            .buttonStyle(.plain)
        }
    }

    private func dismiss() async {
        if party.isHost {
            try? await service.end(party.id)
        } else if party.statusEnum == .lobby {
            try? await service.decline(party.id)
        } else {
            try? await service.end(party.id)
        }
        await onDismissed()
    }
}

// MARK: - Swipe-to-reveal container

/// A lightweight swipe-left-to-reveal trailing action, for use inside a
/// ScrollView/VStack where `List`'s `.swipeActions` isn't available.
struct SwipeActionContainer<Content: View>: View {
    let actionLabel: String
    let actionIcon: String
    let actionColor: Color
    let perform: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var offset: CGFloat = 0
    @GestureState private var dragWidth: CGFloat = 0
    private let revealWidth: CGFloat = 96
    private let radius: CGFloat = 12

    /// Committed offset plus the live drag, clamped to the reveal range.
    private var currentOffset: CGFloat {
        min(0, max(-revealWidth, offset + dragWidth))
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            // Trailing action, revealed as the row slides left.
            Button {
                Haptics.light()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { offset = 0 }
                perform()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: actionIcon).font(.subheadline.weight(.bold))
                    Text(actionLabel).font(.caption2.weight(.semibold))
                }
                .foregroundStyle(Theme.textPrimary)
                .frame(width: revealWidth)
                .frame(maxHeight: .infinity)
                .background(actionColor)
            }
            .buttonStyle(.plain)
            .opacity(currentOffset < -2 ? 1 : 0)   // not tappable while closed

            content()
                .offset(x: currentOffset)
        }
        .clipShape(RoundedRectangle(cornerRadius: radius))
        // Low-priority so taps still reach the row; only near-horizontal drags swipe.
        .gesture(
            DragGesture(minimumDistance: 20)
                .updating($dragWidth) { value, state, _ in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    state = value.translation.width
                }
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    let projected = offset + value.translation.width
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        offset = projected < -revealWidth / 2 ? -revealWidth : 0
                    }
                }
        )
    }
}

// MARK: - Setup (from a friend's profile)

/// Launched from a friend's profile — a builder pre-seeded with that one friend.
struct WatchPartySetupView: View {
    let friend: FriendDTO
    let onStarted: (WatchPartyDTO) -> Void

    var body: some View {
        WatchPartyBuilderView(presetFriend: friend.user, onCreated: onStarted)
    }
}

// MARK: - Shared avatar

struct PartyAvatarView: View {
    let label: String

    private var initials: String {
        let words = label.split(separator: " ")
        if let first = words.first, let firstChar = first.first {
            if words.count > 1, let secondChar = words[1].first {
                return String([firstChar, secondChar]).uppercased()
            }
            return String(firstChar).uppercased()
        }
        return "?"
    }

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Theme.gold, Theme.goldSoft],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 40, height: 40)
            .overlay(Text(initials).font(.subheadline.weight(.black)).foregroundStyle(Theme.onAccent))
    }
}
