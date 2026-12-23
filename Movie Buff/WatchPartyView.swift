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
            List {
                hero
                    .partyListRow(bottom: 6)

                if !notifications.watchParties.isEmpty, let uid = auth.user?.id {
                    partiesHeader(count: notifications.watchParties.count)
                        .partyListRow(bottom: 4)
                    ForEach(notifications.watchParties) { party in
                        Button { activeParty = party } label: {
                            WatchPartyInviteRow(party: party, currentUserID: uid)
                        }
                        .buttonStyle(.plain)
                        .partyListRow(bottom: 10)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                Task { await dismissParty(party) }
                            } label: {
                                Label(dismissLabel(for: party).label,
                                      systemImage: dismissLabel(for: party).icon)
                            }
                        }
                    }
                } else {
                    emptyState
                        .partyListRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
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
        // Single MovieSummary registration for the Party tab's stack — deeper
        // screens (movie detail → person filmography) link by value.
        .navigationDestination(for: MovieSummary.self) { movie in
            MovieDetailView(imdbID: movie.imdbID)
        }
        .task { await notifications.refreshWatchParties() }
    }

    private func partiesHeader(count: Int) -> some View {
        SectionHeader("Your Parties", count: count)
    }

    private func dismissLabel(for party: WatchPartyDTO) -> (label: String, icon: String) {
        if party.isHost { return ("Cancel", "trash.fill") }
        if party.statusEnum == .lobby { return ("Decline", "xmark") }
        return ("Leave", "rectangle.portrait.and.arrow.right")
    }

    private func dismissParty(_ party: WatchPartyDTO) async {
        if party.isHost {
            try? await WatchPartyService().end(party.id)
        } else if party.statusEnum == .lobby {
            try? await WatchPartyService().decline(party.id)
        } else {
            try? await WatchPartyService().end(party.id)
        }
        await notifications.refreshWatchParties()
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

/// Transparent, separator-free list rows for the Party tab's `List`.
private extension View {
    func partyListRow(top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        self
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: top, leading: 16, bottom: bottom, trailing: 16))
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
                        CachedAsyncImage(url: url) { image in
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle(cornerRadius: 14)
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
                                .foregroundStyle(canStart ? Theme.accent : Theme.textTertiary)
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
            .background(
                source == value ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.surface),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .foregroundStyle(source == value ? Theme.onAccent : Theme.textPrimary)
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
        .cardStyle(cornerRadius: 14)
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
                                .background(
                                    selectedGenre == g ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.fill),
                                    in: Capsule()
                                )
                                .foregroundStyle(selectedGenre == g ? Theme.onAccent : Theme.textPrimary)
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
            errorMessage = UserError.friendly(error)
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
                ProfileAvatar(imageData: user.avatarImageData, label: label(for: user), size: 40)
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

    private func label(for user: UserDTO) -> String { user.displayLabel }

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
        .padding(12)
        .cardStyle(cornerRadius: 16)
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
                    CachedAsyncImage(url: entry.posterURL) { image in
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

    /// Overlapping member avatars (photos when they have one), with a
    /// people-count badge once the group reaches three.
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
                        ProfileAvatar(imageData: participant.user.avatarImageData,
                                      label: participant.displayLabel, size: 40)
                            .overlay(Circle().stroke(Theme.surface, lineWidth: 2))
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

// MARK: - Setup (from a friend's profile)

/// Launched from a friend's profile — a builder pre-seeded with that one friend.
struct WatchPartySetupView: View {
    let friend: FriendDTO
    let onStarted: (WatchPartyDTO) -> Void

    var body: some View {
        WatchPartyBuilderView(presetFriend: friend.user, onCreated: onStarted)
    }
}
