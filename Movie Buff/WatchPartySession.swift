import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Watch party session
//
// The live party flow once a party exists: router, lobby, invite-more sheet,
// and the swipe deck. Split out of WatchPartyView.swift (tab + builder).

// MARK: - Router (lobby vs swipe)

/// Value-route for the matched movie's detail screen. A closure-based
/// NavigationLink would mix with the value-based stacks that host party
/// sessions, which corrupts navigation on iOS 26 — so the push goes through
/// this unique type, registered once below on the session's root.
struct PartyMovieRoute: Hashable {
    let imdbID: String
}

/// Decides whether to show the readiness lobby or the swipe deck for a party.
struct WatchPartyRootView: View {
    let party: WatchPartyDTO
    let currentUserID: UUID

    var body: some View {
        Group {
            if party.statusEnum == .lobby {
                WatchPartyLobbyView(party: party, currentUserID: currentUserID)
            } else {
                WatchPartySwipeView(party: party, currentUserID: currentUserID)
            }
        }
        .navigationDestination(for: PartyMovieRoute.self) { route in
            MovieDetailView(imdbID: route.imdbID)
        }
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
            errorMessage = UserError.friendly(error)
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
                    ProfileAvatar(imageData: p.user.avatarImageData, label: p.displayLabel, size: 40)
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
        catch { errorMessage = UserError.friendly(error) }
    }

    private func hostStart() async {
        isBusy = true; errorMessage = nil
        defer { isBusy = false }
        do { party = try await service.hostStart(party.id) }
        catch { errorMessage = UserError.friendly(error) }
    }

    private func leave() async {
        isBusy = true; errorMessage = nil
        defer { isBusy = false }
        do {
            try await service.decline(party.id)
            await notifications.refreshWatchParties()
            dismiss()
        } catch {
            errorMessage = UserError.friendly(error)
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
    @State private var showMatchConfetti = false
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
            CachedAsyncImage(url: movie.posterURL) { phase in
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
                guard !isVoting else { return }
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
            CachedAsyncImage(url: movie.posterURL) { phase in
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

            NavigationLink(value: PartyMovieRoute(imdbID: movie.imdbID)) {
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
        .overlay {
            if showMatchConfetti {
                ConfettiBurst()
            }
        }
        .onAppear {
            guard !reduceMotion else { matchAppeared = true; return }
            withAnimation(.spring(response: 0.5, dampingFraction: 0.6)) { matchAppeared = true }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { matchPulse = true }
            showMatchConfetti = true
        }
        .onDisappear { matchAppeared = false; matchPulse = false; showMatchConfetti = false }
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
        // One vote at a time: a second swipe before the round-trip returns would
        // double-vote this card (falsely triggering a "match") and then advance
        // the index twice, silently skipping the next movie.
        guard !isVoting, currentIndex < party.deck.count else { return }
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
                // Advance only once the vote landed, so a failed request never
                // drops this movie's vote.
                currentIndex += 1
                dragOffset = .zero
            } catch {
                errorMessage = UserError.friendly(error)
                withAnimation(.spring) { dragOffset = .zero }
            }
            isFlipped = false
            backDetail = nil
        }
    }

    private func continueSwiping() async {
        do {
            party = try await service.continueSwiping(party.id)
        } catch {
            errorMessage = UserError.friendly(error)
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
