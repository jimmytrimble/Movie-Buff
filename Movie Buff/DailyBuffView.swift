import SwiftUI

// MARK: - The Daily Buff
// One global Wordle-style movie puzzle per day: 6 guesses, each miss reveals
// the next clue. Lives as a hero card in Browse; the game itself is a
// full-screen, always-dark surface (like Reels).

// MARK: Store

/// Caches today's puzzle state so Browse doesn't refetch the card on every
/// appearance. The game view pushes fresh state back here after each guess.
@Observable
@MainActor
final class DailyBuffStore {
    static let shared = DailyBuffStore()

    private(set) var today: GameStateDTO?
    private(set) var isLoading = false
    private var loaded = false

    private let service = GameService()

    func loadTodayIfNeeded() async {
        guard !loaded, !isLoading else { return }
        await refresh()
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            today = try await service.today()
            loaded = true
        } catch {
            // The Browse card stays quiet on failure (including the 503
            // "puzzle still cooking" case) — the game view handles errors
            // with proper states when opened.
        }
    }

    /// Called by the game view whenever today's state changes.
    func update(today state: GameStateDTO) {
        today = state
        loaded = true
    }
}

// MARK: - Browse hero card

struct DailyBuffCard: View {
    @Environment(AuthStore.self) private var auth
    @Environment(SubscriptionStore.self) private var subscriptions

    private let store = DailyBuffStore.shared
    @State private var showingGame = false

    var body: some View {
        Button {
            Haptics.light()
            showingGame = true
        } label: {
            label
        }
        .buttonStyle(.plain)
        .task { await store.loadTodayIfNeeded() }
        .fullScreenCover(isPresented: $showingGame) {
            DailyBuffGameView()
                .environment(auth)
                .environment(subscriptions)
        }
    }

    private var label: some View {
        HStack(spacing: 14) {
            Image(systemName: "ticket.fill")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.onAccent)
                .frame(width: 46, height: 46)
                .background(Theme.accentGradient, in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text("The Daily Buff")
                    .font(.headline.weight(.black))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 5) {
                stateChip
                if let streak = store.today?.streak, streak > 0 {
                    Text("🔥 \(streak)")
                        .font(.caption.weight(.heavy))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack(alignment: .trailing) {
                LinearGradient(
                    colors: [
                        Color(red: 0.14, green: 0.11, blue: 0.04),
                        Color(red: 0.05, green: 0.04, blue: 0.03)
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                Image(systemName: "film")
                    .font(.system(size: 74, weight: .light))
                    .foregroundStyle(Theme.gold.opacity(0.10))
                    .rotationEffect(.degrees(-14))
                    .offset(x: 14, y: 6)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.card, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.card, style: .continuous)
                .stroke(Theme.gold.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
    }

    private var subtitle: String {
        if let state = store.today {
            return "#\(state.number) · Guess the movie in 6"
        }
        return "Guess the movie in 6"
    }

    @ViewBuilder
    private var stateChip: some View {
        let state = store.today
        if let state, state.isFinished {
            Text(state.won ? "Played ✓ (\(state.attemptsUsed)/6)" : "Played")
                .font(.caption2.weight(.heavy))
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.white.opacity(0.12), in: Capsule())
        } else {
            Text(state == nil ? "Play" : (state!.attemptsUsed > 0 ? "Resume" : "Play"))
                .font(.caption.weight(.heavy))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Theme.accentGradient, in: Capsule())
        }
    }
}

// MARK: - Game view

struct DailyBuffGameView: View {
    /// "yyyy-MM-dd" for an archive puzzle; nil plays today's.
    var date: String? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AuthStore.self) private var auth
    @Environment(SubscriptionStore.self) private var subscriptions

    @State private var game: GameStateDTO?
    @State private var isLoading = false
    @State private var loadErrorMessage: String?
    @State private var puzzleNotReady = false
    @State private var premiumLocked = false
    @State private var showingPaywall = false
    @State private var paywallReason = "The archive is a Premium perk."
    @State private var showingArchive = false

    @State private var query = ""
    @State private var results: [MovieSummary] = []
    @State private var isSearching = false
    @State private var isSubmitting = false

    @State private var showConfetti = false
    @State private var friends: [GameFriendResultDTO] = []
    #if canImport(UIKit)
    @State private var shareImage: UIImage?
    #endif

    private let service = GameService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                content
            }
            .navigationTitle(game.map { "#\($0.number) · The Daily Buff" } ?? "The Daily Buff")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                if date == nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Haptics.selection()
                            if auth.isPremium {
                                showingArchive = true
                            } else {
                                paywallReason = "The archive is a Premium perk."
                                showingPaywall = true
                            }
                        } label: {
                            Image(systemName: "calendar.badge.clock")
                                .foregroundStyle(Theme.gold)
                        }
                        .accessibilityLabel("Past puzzles")
                    }
                }
            }
            // This cover is its own stack, so registering MovieSummary here
            // doesn't collide with Browse's registration.
            .navigationDestination(for: MovieSummary.self) { movie in
                MovieDetailView(imdbID: movie.imdbID)
            }
        }
        // Immersive always-dark surface, like Reels.
        .environment(\.colorScheme, .dark)
        .overlay {
            if showConfetti {
                ConfettiBurst().allowsHitTesting(false)
            }
        }
        .task { await load() }
        .sheet(isPresented: $showingPaywall) {
            PaywallView(reason: paywallReason)
                .environment(auth)
                .environment(subscriptions)
        }
        .sheet(isPresented: $showingArchive) {
            DailyBuffArchiveView()
                .environment(auth)
                .environment(subscriptions)
        }
    }

    // MARK: Content states

    @ViewBuilder
    private var content: some View {
        if let game {
            gameContent(game)
        } else if puzzleNotReady {
            notReadyState
        } else if premiumLocked {
            lockedState
        } else if let loadErrorMessage {
            RetryErrorView(message: loadErrorMessage) { Task { await load(force: true) } }
        } else {
            ProgressView().tint(Theme.gold)
        }
    }

    /// Friendly 503 state — the day's puzzle isn't generated yet.
    private var notReadyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "hourglass")
                .font(.system(size: 40))
                .foregroundStyle(Theme.gold)
            Text("The projector is warming up")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text("Today's puzzle is almost ready. Give it a moment and try again.")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            Button {
                Haptics.light()
                Task { await load(force: true) }
            } label: {
                Text("Try again").goldCapsule()
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(32)
    }

    /// 402 on a past-date puzzle (free or lapsed subscriber).
    private var lockedState: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 36))
                .foregroundStyle(Theme.gold)
            Text("A Premium perk")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text("Replaying past puzzles is part of Movie Buff Premium.")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            Button {
                Haptics.light()
                showingPaywall = true
            } label: {
                Text("See Premium").goldCapsule()
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(32)
    }

    // MARK: Game content

    private func gameContent(_ game: GameStateDTO) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                guessSlots(game)
                if !game.isFinished {
                    wrongGuesses(game)
                }
                cluesList(game)
                if game.isFinished {
                    resultsSection(game)
                }
            }
            .padding(.horizontal)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            if !game.isFinished {
                guessInput
            }
        }
    }

    /// Six squares — gray fill for misses, gold for the winning guess.
    private func guessSlots(_ game: GameStateDTO) -> some View {
        HStack(spacing: 10) {
            ForEach(0..<6, id: \.self) { index in
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(slotFill(at: index, game: game))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(Theme.divider, lineWidth: 1)
                    )
                    .frame(width: 24, height: 24)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(game.attemptsUsed) of 6 guesses used")
    }

    private func slotFill(at index: Int, game: GameStateDTO) -> AnyShapeStyle {
        guard index < game.guesses.count else { return AnyShapeStyle(Color.clear) }
        return game.guesses[index].correct
            ? AnyShapeStyle(Theme.accentGradient)
            : AnyShapeStyle(Theme.fill)
    }

    @ViewBuilder
    private func wrongGuesses(_ game: GameStateDTO) -> some View {
        let misses = game.guesses.filter { !$0.correct }
        if !misses.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(misses, id: \.imdbID) { guess in
                    HStack(spacing: 6) {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                        Text(guess.title)
                            .font(.footnote.weight(.medium))
                            .strikethrough()
                            .lineLimit(1)
                    }
                    .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Revealed clues, newest first, with a slide-in for each new one.
    private func cluesList(_ game: GameStateDTO) -> some View {
        VStack(spacing: 12) {
            ForEach(Array(game.clues.reversed()), id: \.type) { clue in
                clueCard(clue, finished: game.isFinished)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96)),
                                removal: .opacity
                            )
                    )
            }
        }
    }

    private func clueCard(_ clue: GameClueDTO, finished: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(clue.label.uppercased())
                .font(.caption2.weight(.heavy))
                .kerning(1.2)
                .foregroundStyle(Theme.gold)

            if clue.type == "poster", let url = clue.imageURLValue {
                CachedAsyncImage(url: url) { image in
                    image.resizable().aspectRatio(2/3, contentMode: .fill)
                } placeholder: {
                    Rectangle().fill(Theme.fill)
                        .overlay(ProgressView().tint(Theme.textSecondary))
                }
                .frame(width: 170, height: 255)
                // Always the 6th clue: heavy blur while guessing, full
                // reveal once the game is over.
                .blur(radius: finished ? 0 : 18)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .frame(maxWidth: .infinity)
            } else if let text = clue.text {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .cardStyle()
    }

    // MARK: Guess input (pinned bottom bar + results overlay)

    private var guessInput: some View {
        VStack(spacing: 8) {
            if !results.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results) { movie in
                            Button {
                                submit(movie)
                            } label: {
                                resultRow(movie)
                            }
                            .buttonStyle(.plain)
                            .disabled(isSubmitting)
                            Divider().overlay(Theme.divider)
                        }
                    }
                }
                .frame(maxHeight: 264)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Theme.divider, lineWidth: 1)
                )
            }

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Theme.textSecondary)
                TextField("Guess the movie…", text: $query)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .foregroundStyle(Theme.textPrimary)
                if isSearching || isSubmitting {
                    ProgressView().tint(Theme.textSecondary)
                } else if !query.isEmpty {
                    Button {
                        query = ""
                        results = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Theme.surfaceElevated, in: Capsule())
            .overlay(Capsule().stroke(Theme.divider, lineWidth: 1))
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(.ultraThinMaterial)
        .task(id: query) { await search() }
    }

    private func resultRow(_ movie: MovieSummary) -> some View {
        HStack(spacing: 10) {
            CachedAsyncImage(url: movie.posterURL) { image in
                image.resizable().aspectRatio(2/3, contentMode: .fill)
            } placeholder: {
                PosterPlaceholder(title: movie.title)
            }
            .frame(width: 34, height: 51)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            Text(movie.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            if let year = movie.year {
                Text(year)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2 else {
            results = []
            return
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let response = try await MovieService().search(query: term)
            guard !Task.isCancelled else { return }
            results = response.movies
        } catch {
            results = []
        }
    }

    // MARK: Results

    private func resultsSection(_ game: GameStateDTO) -> some View {
        VStack(spacing: 16) {
            outcomeCard(game)
            statsBlock(game)
            friendsRow
            shareButton(game)
        }
        #if canImport(UIKit)
        // Render the share card once per finished state, never per tick.
        .onAppear {
            if shareImage == nil {
                shareImage = renderShareImage(for: game)
            }
        }
        #endif
    }

    private func outcomeCard(_ game: GameStateDTO) -> some View {
        VStack(spacing: 14) {
            Text(game.won ? "Got it in \(game.attemptsUsed)!" : "It was \(game.answer?.title ?? "a mystery")")
                .font(.title2.weight(.black))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)

            if let answer = game.answer {
                CachedAsyncImage(url: answer.posterURL) { image in
                    image.resizable().aspectRatio(2/3, contentMode: .fill)
                } placeholder: {
                    PosterPlaceholder(title: answer.title)
                }
                .frame(width: 150, height: 225)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 10, y: 6)

                if game.won {
                    Text(answer.title + (answer.year.map { " (\($0))" } ?? ""))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    NavigationLink(value: answer.summary) {
                        Label("See details", systemImage: "info.circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.gold)
                    }
                    .buttonStyle(.plain)
                }
            }

            if game.streak > 0 {
                Text("🔥 \(game.streak) day streak")
                    .font(.subheadline.weight(.heavy))
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .cardStyle()
    }

    private func statsBlock(_ game: GameStateDTO) -> some View {
        let stats = game.stats
        let winPercent = stats.played > 0
            ? Int((Double(stats.won) / Double(stats.played) * 100).rounded())
            : 0
        return VStack(spacing: 16) {
            HStack(spacing: 8) {
                statTile(value: "\(stats.played)", label: "Played")
                statTile(value: "\(winPercent)%", label: "Win rate")
                statTile(value: "\(game.streak)", label: "Streak")
                statTile(value: "\(stats.maxStreak)", label: "Max streak")
            }
            distributionChart(game)
        }
        .padding(16)
        .cardStyle()
    }

    private func statTile(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.title3.weight(.black))
                .foregroundStyle(Theme.textPrimary)
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func distributionChart(_ game: GameStateDTO) -> some View {
        let distribution = Array(game.stats.distribution.prefix(6))
        let maxCount = max(distribution.max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 6) {
            Text("GUESS DISTRIBUTION")
                .font(.caption2.weight(.heavy))
                .kerning(1)
                .foregroundStyle(Theme.textSecondary)
            ForEach(Array(distribution.enumerated()), id: \.offset) { index, count in
                let highlighted = game.won && game.attemptsUsed == index + 1
                HStack(spacing: 8) {
                    Text("\(index + 1)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 14, alignment: .trailing)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(highlighted ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.fill))
                            .frame(width: max(26, geo.size.width * CGFloat(count) / CGFloat(maxCount)))
                            .overlay(alignment: .trailing) {
                                Text("\(count)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(highlighted ? Theme.onAccent : Theme.textSecondary)
                                    .padding(.trailing, 6)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 20)
                }
            }
        }
    }

    @ViewBuilder
    private var friendsRow: some View {
        if !friends.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(date == nil ? "Friends today" : "Friends on this one")
                    .font(.subheadline.weight(.heavy))
                    .foregroundStyle(Theme.textPrimary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(friends) { entry in
                            HStack(spacing: 6) {
                                ProfileAvatar(
                                    imageData: entry.user.avatarImageData,
                                    label: entry.user.displayLabel,
                                    size: 24
                                )
                                Text(friendChipLabel(entry))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Theme.textPrimary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Theme.fill, in: Capsule())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .cardStyle()
        }
    }

    private func friendChipLabel(_ entry: GameFriendResultDTO) -> String {
        let name = entry.user.displayLabel
            .components(separatedBy: " ").first ?? entry.user.displayLabel
        return entry.won ? "\(name) · \(entry.attempts)/6 ✓" : "\(name) · ✗"
    }

    // MARK: Share

    private func squares(_ game: GameStateDTO) -> String {
        if game.won {
            return String(repeating: "⬛", count: max(0, game.attemptsUsed - 1)) + "🟩"
        }
        return String(repeating: "⬛", count: 6) + "❌"
    }

    private func shareText(_ game: GameStateDTO) -> String {
        "The Daily Buff #\(game.number) 🎬\n\(squares(game))\nCan you beat me? movie buff"
    }

    private func shareLabel() -> some View {
        Label("Share your result", systemImage: "square.and.arrow.up")
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundStyle(Theme.onAccent)
    }

    @ViewBuilder
    private func shareButton(_ game: GameStateDTO) -> some View {
        #if canImport(UIKit)
        if let image = shareImage {
            ShareLink(
                item: Image(uiImage: image),
                message: Text(shareText(game)),
                preview: SharePreview("The Daily Buff #\(game.number)", image: Image(uiImage: image))
            ) {
                shareLabel()
            }
        } else {
            ShareLink(item: shareText(game)) { shareLabel() }
        }
        #else
        ShareLink(item: shareText(game)) { shareLabel() }
        #endif
    }

    #if canImport(UIKit)
    @MainActor
    private func renderShareImage(for game: GameStateDTO) -> UIImage? {
        let renderer = ImageRenderer(
            content: DailyBuffShareCard(
                number: game.number,
                squares: squares(game),
                streak: game.streak
            )
        )
        renderer.scale = 3
        return renderer.uiImage
    }
    #endif

    // MARK: Data

    private func load(force: Bool = false) async {
        guard force || game == nil else { return }
        isLoading = true
        defer { isLoading = false }
        loadErrorMessage = nil
        puzzleNotReady = false
        premiumLocked = false
        do {
            let state = try await service.today(date: date)
            apply(state, animated: false)
        } catch let error as APIError {
            if case .server(let status, _) = error {
                if status == 503 {
                    // Today's puzzle is still being generated — friendly
                    // retry state, not an error.
                    puzzleNotReady = true
                    return
                }
                if status == 402 {
                    premiumLocked = true
                    paywallReason = "Past puzzles are a Premium perk."
                    showingPaywall = true
                    return
                }
            }
            loadErrorMessage = UserError.friendly(error)
        } catch {
            loadErrorMessage = UserError.friendly(error)
        }
    }

    private func apply(_ updated: GameStateDTO, animated: Bool = true) {
        let previous = game
        let justFinished = (previous?.isFinished == false) && updated.isFinished
        if animated && !reduceMotion {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) {
                game = updated
            }
        } else {
            game = updated
        }

        if date == nil {
            DailyBuffStore.shared.update(today: updated)
        }

        if justFinished {
            if updated.won {
                Haptics.success()
                showConfetti = true
            } else {
                Haptics.warning()
            }
        } else if let previous, updated.guesses.count > previous.guesses.count, !updated.isFinished {
            Haptics.warning()
        }

        if updated.isFinished {
            Task { await loadFriends() }
        }
    }

    private func submit(_ movie: MovieSummary) {
        guard !isSubmitting, let current = game, !current.isFinished else { return }
        Haptics.light()
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                let updated = try await service.guess(
                    imdbID: movie.imdbID, title: movie.title, date: date
                )
                query = ""
                results = []
                apply(updated)
            } catch let error as APIError {
                if case .server(let status, _) = error {
                    switch status {
                    case 409:
                        // Finished elsewhere (another device) — refresh.
                        await load(force: true)
                    case 402:
                        paywallReason = "Past puzzles are a Premium perk."
                        showingPaywall = true
                    default:
                        // Includes the friendly 400 for a duplicate guess —
                        // the server's message comes through as-is.
                        Toasts.shared.showError(error)
                    }
                } else {
                    Toasts.shared.showError(error)
                }
            } catch {
                Toasts.shared.showError(error)
            }
        }
    }

    private func loadFriends() async {
        do {
            friends = try await service.friends(date: date)
        } catch {
            // The friends row simply stays hidden on failure.
            friends = []
        }
    }
}

// MARK: - Share card (spoiler-free, rendered once with ImageRenderer)

private struct DailyBuffShareCard: View {
    let number: Int
    let squares: String
    let streak: Int

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "ticket.fill")
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(Theme.gold)
            Text("THE DAILY BUFF")
                .font(.system(size: 22, weight: .black, design: .rounded))
                .kerning(2)
                .foregroundStyle(Theme.gold)
            Text("#\(number)")
                .font(.system(size: 40, weight: .black, design: .rounded))
                .foregroundStyle(.white)
            Text(squares)
                .font(.system(size: 26))
            if streak > 0 {
                Text("🔥 \(streak) day streak")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.85))
            }
            Text("movie buff")
                .font(.caption.weight(.heavy))
                .foregroundStyle(Theme.gold.opacity(0.8))
        }
        .frame(width: 340)
        .padding(.vertical, 36)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.10, green: 0.08, blue: 0.03),
                    Color(red: 0.03, green: 0.02, blue: 0.01)
                ],
                startPoint: .top, endPoint: .bottom
            )
        )
    }
}

// MARK: - Archive (premium)

struct DailyBuffArchiveView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthStore.self) private var auth
    @Environment(SubscriptionStore.self) private var subscriptions

    @State private var entries: [GameArchiveEntryDTO] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showingPaywall = false
    @State private var selected: GameArchiveEntryDTO?

    private let service = GameService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                content
            }
            .navigationTitle("Past puzzles")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .task { await load() }
        .sheet(isPresented: $showingPaywall) {
            PaywallView(reason: "The archive is a Premium perk.")
                .environment(auth)
                .environment(subscriptions)
        } 
        .fullScreenCover(item: $selected) { entry in
            DailyBuffGameView(date: entry.date)
                .environment(auth)
                .environment(subscriptions)
                .onDisappear {
                    // Statuses may have changed after a replay.
                    Task { await load(force: true) }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if entries.isEmpty {
            if isLoading {
                ProgressView().tint(Theme.gold)
            } else if let errorMessage {
                RetryErrorView(message: errorMessage) { Task { await load(force: true) } }
            } else {
                EmptyStateView(
                    icon: "calendar",
                    title: "No past puzzles yet",
                    message: "Come back tomorrow — the archive grows every day."
                )
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(entries) { entry in
                        row(entry)
                    }
                }
                .padding()
            }
        }
    }

    private func row(_ entry: GameArchiveEntryDTO) -> some View {
        Button {
            Haptics.selection()
            selected = entry
        } label: {
            HStack(spacing: 10) {
                Text("#\(entry.number)")
                    .font(.subheadline.weight(.black))
                    .foregroundStyle(Theme.gold)
                Text(Self.displayDate(entry.date))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 8)
                statusLabel(entry)
            }
            .padding(14)
            .cardStyle()
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func statusLabel(_ entry: GameArchiveEntryDTO) -> some View {
        switch entry.status {
        case "won":
            Text("Won \(entry.attempts ?? 0)/6 ✓")
                .font(.caption.weight(.heavy))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Theme.accentGradient, in: Capsule())
        case "lost":
            Text("Lost")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Theme.fill, in: Capsule())
        default:
            Text("Unplayed")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .overlay(Capsule().stroke(Theme.divider, lineWidth: 1))
        }
    }

    private func load(force: Bool = false) async {
        guard force || entries.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        do {
            entries = try await service.archive()
        } catch let error as APIError {
            if case .server(let status, _) = error, status == 402 {
                // Lapsed or free — the archive is premium.
                showingPaywall = true
                return
            }
            errorMessage = UserError.friendly(error)
        } catch {
            errorMessage = UserError.friendly(error)
        }
    }

    // MARK: Date display

    private static let dayParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func displayDate(_ raw: String) -> String {
        guard let date = dayParser.date(from: raw) else { return raw }
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let components = calendar.dateComponents([.month, .day], from: date)
        guard let month = components.month, let day = components.day else { return raw }
        let monthName = dayParser.shortMonthSymbols[month - 1]
        return "\(monthName) \(day)"
    }
}
