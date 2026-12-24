import SwiftUI
#if os(iOS)
import WebKit
import UIKit
#endif

/// Push target for a reel's "See details" — registered once at the stack level
/// (never inside the lazy pager rows, per the iOS 26 navigation rules).
struct ReelDetailRoute: Identifiable, Hashable {
    let imdbID: String
    var id: String { imdbID }
}

struct ReelsView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(SubscriptionStore.self) private var subscriptions

    @State private var reels: [ReelEntry] = []
    @State private var page: Int = 1
    @State private var hasMore: Bool = true
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?
    @State private var activeID: String?
    @State private var isMuted: Bool = true
    /// Server says the free daily cap (10/day) is spent. Premium never sees this.
    @State private var dailyLimitReached = false
    @State private var showingPaywall = false
    /// Movie pushed from a card's "See details" button.
    @State private var detailRoute: ReelDetailRoute?
    /// Feed-level saved/watched/rating state, fetched once and shared by every card.
    @State private var engagement = ReelEngagementStore()

    private let service = ReelsService()

    /// Free users who hit the cap get one last full-height card: the upsell.
    private var showsLimitCard: Bool { dailyLimitReached && !auth.isPremium }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if reels.isEmpty {
                if isLoading {
                    ProgressView().tint(Theme.textSecondary)
                } else if showsLimitCard {
                    // Cap already spent before anything loaded — straight to the upsell.
                    ReelsLimitUpsellCard { showingPaywall = true }
                } else if let errorMessage {
                    RetryErrorView(message: errorMessage) { Task { await loadFirstPage() } }
                } else {
                    emptyState
                }
            } else {
                pager
            }
        }
        .sheet(isPresented: $showingPaywall) {
            PaywallView(reason: "Premium is unlimited — keep the trailers coming.")
                .environment(auth)
                .environment(subscriptions)
        }
        .ignoresSafeArea(.container, edges: .top)
        .navigationBarHidden(true)
        // Registered once here at the stack root — a destination inside the
        // pager's LazyVStack rows would be torn down with offscreen cards.
        .navigationDestination(item: $detailRoute) { route in
            MovieDetailView(imdbID: route.imdbID)
        }
        // Single MovieSummary registration for this stack: deeper screens
        // (PersonView filmography, pushed from a movie's detail) link by value.
        .navigationDestination(for: MovieSummary.self) { movie in
            MovieDetailView(imdbID: movie.imdbID)
        }
        // Reels is an immersive, always-dark surface (like IG/TikTok), so pin the
        // subtree to dark regardless of the app's light/dark setting.
        .environment(\.colorScheme, .dark)
        .task {
            if reels.isEmpty { await loadFirstPage() }
        }
    }

    private var pager: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(reels) { reel in
                    TrailerCard(
                        reel: reel,
                        isActive: activeID == reel.imdbID,
                        isMuted: isMuted,
                        engagement: engagement,
                        onToggleMute: { isMuted.toggle() },
                        onShowDetails: { detailRoute = ReelDetailRoute(imdbID: reel.imdbID) }
                    )
                    .containerRelativeFrame(.vertical)
                    // Subtle settle-in as each card pages into place.
                    .scrollTransition(axis: .vertical) { content, phase in
                        content
                            .opacity(phase.isIdentity ? 1 : 0.65)
                            .scaleEffect(phase.isIdentity ? 1 : 0.94)
                    }
                    .id(reel.imdbID)
                    .task {
                        if reel.imdbID == reels.last?.imdbID, hasMore, !isLoadingMore {
                            await loadMore()
                        }
                    }
                }
                if showsLimitCard {
                    // One final full-height page after the last reel: the upsell.
                    ReelsLimitUpsellCard { showingPaywall = true }
                        .containerRelativeFrame(.vertical)
                        .scrollTransition(axis: .vertical) { content, phase in
                            content
                                .opacity(phase.isIdentity ? 1 : 0.65)
                                .scaleEffect(phase.isIdentity ? 1 : 0.94)
                        }
                        .id(ReelsLimitUpsellCard.pagerID)
                }
                if isLoadingMore {
                    ProgressView().tint(Theme.textSecondary).padding(24)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $activeID)
        .background(Color.black)
        .onChange(of: activeID) { old, new in
            if old != nil, new != nil, old != new { Haptics.light() }
        }
        .onAppear {
            if activeID == nil { activeID = reels.first?.imdbID }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image("MovieBuffIcon")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 96, height: 96)
                .opacity(0.85)
            Text("No trailers right now")
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)
            Button("Try again") {
                Task { await loadFirstPage() }
            }
            .foregroundStyle(Theme.accent)
        }
    }


    private func loadFirstPage() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let response = try await service.feed(page: 1)
            reels = response.reels.filter { $0.youtubeID != nil }
            page = 1
            dailyLimitReached = response.dailyLimitReached
            hasMore = !response.reels.isEmpty && !response.dailyLimitReached
            activeID = reels.first?.imdbID
        } catch {
            errorMessage = UserError.friendly(error)
        }
    }

    private func loadMore() async {
        guard !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let response = try await service.feed(page: page + 1)
            let filtered = response.reels.filter { $0.youtubeID != nil }
            let existing = Set(reels.map(\.imdbID))
            let deduped = filtered.filter { !existing.contains($0.imdbID) }
            reels.append(contentsOf: deduped)
            page += 1
            dailyLimitReached = response.dailyLimitReached
            // The feed ends on a genuinely empty server page or the daily cap;
            // a page that was entirely filtered/deduped just tries again later.
            if response.reels.isEmpty || response.dailyLimitReached { hasMore = false }
        } catch {
            // Transient failure: keep hasMore so a later scroll retries.
        }
    }
}

// MARK: - Daily-cap upsell card

/// The last "page" of a capped free feed: today's free Reels are spent — go unlimited.
private struct ReelsLimitUpsellCard: View {
    /// Stable pager identity so `scrollPosition(id:)` can land on the card.
    static let pagerID = "mb-reels-limit-card"

    let onGoUnlimited: () -> Void

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(Theme.accentGradient)
                        .frame(width: 92, height: 92)
                        .shadow(color: Theme.gold.opacity(0.45), radius: 18, y: 5)
                    Image(systemName: "sparkles.tv.fill")
                        .font(.system(size: 38, weight: .bold))
                        .foregroundStyle(Theme.onAccent)
                }
                Text("That's today's free Reels")
                    .font(.title3.weight(.black))
                    .foregroundStyle(Theme.textPrimary)
                    .multilineTextAlignment(.center)
                Text("Premium is unlimited — keep the trailers coming.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 44)
                Button(action: onGoUnlimited) {
                    Text("Go Unlimited")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Theme.accentGradient,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(Theme.onAccent)
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.horizontal, 44)
                .padding(.top, 4)
                Text("Fresh picks land every day at midnight.")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }
}

// MARK: - Feed-level engagement state

/// One-shot fetch of the user's saved/watched/rating lists, shared by every
/// trailer card. Replaces the old per-card refetch of all three full lists.
@Observable
@MainActor
final class ReelEngagementStore {
    var savedIDs: Set<String> = []
    var watchedIDs: Set<String> = []
    var ratings: [String: ReelRatingValue] = [:]

    private var loadTask: Task<Void, Never>?
    private let movieService = MovieService()
    private let reelsService = ReelsService()

    /// Safe to await from every card — the network work runs once.
    func loadIfNeeded() async {
        if let loadTask {
            await loadTask.value
            return
        }
        let task = Task { await load() }
        loadTask = task
        await task.value
    }

    private func load() async {
        // Each fetch fails silently; guests/free users just get empty state,
        // matching the old per-card behavior.
        async let savedResult: [SavedMovie]? = try? movieService.savedMovies()
        async let watchedResult: [SavedMovie]? = try? movieService.watchedMovies()
        async let ratedResult: [ReelRatingEntry]? = try? reelsService.ratings()
        savedIDs = Set((await savedResult ?? []).map(\.imdbID))
        watchedIDs = Set((await watchedResult ?? []).map(\.imdbID))
        ratings = (await ratedResult ?? []).reduce(into: [:]) { out, entry in
            if let value = entry.value { out[entry.imdbID] = value }
        }
    }
}

/// Local memory of genres the user has thumbs-upped, powering the
/// "Because you liked X" chip (the server uses the same signal for the feed).
nonisolated enum LikedGenres {
    static let defaultsKey = "likedReelGenres"

    static func record(_ genres: [String]) {
        var counts = all()
        for genre in genres where !genre.isEmpty { counts[genre, default: 0] += 1 }
        if let data = try? JSONEncoder().encode(counts) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    static func all() -> [String: Int] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let counts = try? JSONDecoder().decode([String: Int].self, from: data) else {
            return [:]
        }
        return counts
    }

    /// Of the given genres, the one the user has liked most — nil if none.
    static func match(_ genres: [String]) -> String? {
        let counts = all()
        return genres
            .filter { counts[$0, default: 0] > 0 }
            .max { counts[$0, default: 0] < counts[$1, default: 0] }
    }
}

// MARK: - Trailer card

private struct TrailerCard: View {
    let reel: ReelEntry
    let isActive: Bool
    let isMuted: Bool
    let engagement: ReelEngagementStore
    let onToggleMute: () -> Void
    /// Asks the feed to push this reel's detail screen (the destination is
    /// registered once at the stack level, not inside this lazy row).
    let onShowDetails: () -> Void

    @Environment(AuthStore.self) private var auth
    @Environment(\.openURL) private var openURL
    @State private var isSaved = false
    @State private var isSaving = false
    @State private var playbackFailed = false
    @State private var showingComments = false
    @State private var rating: ReelRatingValue?
    @State private var isWatched = false
    @State private var isMarkingWatched = false
    @State private var isPaused = false
    /// Tap-toggled visibility of the info overlay + action rail.
    @State private var showControls = false
    #if os(iOS)
    /// Pending relative seek for the embedded player (±10s transport buttons).
    @State private var seek: YouTubePlayerView.SeekCommand?
    #endif
    @State private var showHeartBurst = false
    /// True once the embedded player reports it's actually rendering frames —
    /// until then the thumbnail stays up so there's never a black gap.
    @State private var hasStartedPlaying = false
    /// 0…1 playback progress from the player's time polling.
    @State private var progress: Double = 0
    /// Drives the slow Ken Burns drift on the warm-up thumbnail.
    @State private var thumbDrift = false
    @State private var showingShare = false
    @State private var likedGenre: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let movieService = MovieService()
    private let reelsService = ReelsService()

    /// The video only plays when it's the active card AND the user hasn't paused it.
    private var isPlaying: Bool { isActive && !isPaused }

    /// Controls stay off the video while it plays. A single tap toggles them
    /// (playback keeps going); when the video can't play at all there's nothing
    /// to block, so they're always up and the movie stays identifiable.
    private var overlayVisible: Bool {
        showControls || playbackFailed || reel.youtubeID == nil
    }

    var body: some View {
        ZStack {
            Color.black
            #if os(iOS)
            // The web player is mounted ONLY while this card is the active page:
            // a pager full of live WKWebViews (each with a JS polling timer)
            // accumulates memory/CPU, and prefetched neighbors would autoplay
            // before the first pause command could reach them.
            if let id = reel.youtubeID, !playbackFailed, isActive {
                YouTubePlayerView(
                    videoID: id,
                    isActive: isPlaying,
                    isMuted: isMuted,
                    seek: seek,
                    onError: { playbackFailed = true },
                    onStateChange: { state in
                        // 1 == playing: frames are on screen, fade the warm-up out.
                        if state == 1, !hasStartedPlaying {
                            withAnimation(.easeOut(duration: 0.4)) { hasStartedPlaying = true }
                        }
                    },
                    onProgress: { current, duration in
                        progress = duration > 0 ? min(max(current / duration, 0), 1) : 0
                    }
                )
                .allowsHitTesting(false)

                // Warm-up: the thumbnail (with a slow drift) covers the player
                // until it actually starts, so paging never shows a black void.
                if !hasStartedPlaying {
                    thumbnailFallback
                        .scaleEffect(thumbDrift ? 1.08 : 1.0)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .onAppear {
                            guard !reduceMotion else { return }
                            withAnimation(.easeInOut(duration: 7).repeatForever(autoreverses: true)) {
                                thumbDrift = true
                            }
                        }
                }
            } else {
                thumbnailFallback
                if playbackFailed {
                    playbackFailedOverlay
                }
            }
            #else
            thumbnailFallback
            #endif

            // Thin gold playback progress line, just above the overlay's bottom content.
            if hasStartedPlaying, !playbackFailed {
                VStack {
                    Spacer()
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.fill)
                            Capsule()
                                .fill(Theme.accentGradient)
                                .frame(width: max(0, geo.size.width * progress))
                        }
                    }
                    .frame(height: 3)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 76)
                }
                .allowsHitTesting(false)
                .animation(.linear(duration: 0.25), value: progress)
            }

            // Play hint while paused with controls tucked away, so the frozen
            // frame doesn't read as a broken video.
            if isPaused, !overlayVisible, reel.youtubeID != nil, !playbackFailed {
                Image(systemName: "play.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(Theme.textPrimary)
                    .shadow(color: .black.opacity(0.6), radius: 8)
                    .transition(.opacity.combined(with: .scale))
                    .allowsHitTesting(false)
            }

            if overlayVisible { overlay }

            // Transport cluster (skip back · pause/play · skip ahead), layered on
            // the video itself — the card's center is the 16:9 video's center.
            // Comes up with the rest of the controls on tap; sits above the info
            // overlay so its gradient can't steal the button taps.
            #if os(iOS)
            if overlayVisible, reel.youtubeID != nil, !playbackFailed {
                transportControls
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            #endif

            // Double-tap "like" burst (Instagram-style).
            if showHeartBurst {
                Image(systemName: "heart.fill")
                    .font(.system(size: 120))
                    .foregroundStyle(Theme.textPrimary)
                    .shadow(color: .black.opacity(0.35), radius: 14)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        // Card-wide tap handling. Gestures live on the whole card so the info
        // overlay's gradient can't swallow them; the action buttons are real
        // controls, so they still take priority over these taps.
        // Single tap → show/hide controls (video keeps playing; pause is a
        // button in the rail), double tap → like.
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            likeFromDoubleTap()
        }
        .onTapGesture {
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            withAnimation(.easeInOut(duration: 0.2)) {
                showControls.toggle()
            }
        }
        // Reset playback state when this card scrolls off-screen: the player is
        // unmounted (see above), so when it comes back it starts clean — warm-up
        // thumbnail up, no stale seek, progress from zero.
        .onChange(of: isActive) { _, active in
            if !active {
                isPaused = false
                showControls = false
                hasStartedPlaying = false
                progress = 0
                thumbDrift = false
                #if os(iOS)
                seek = nil
                #endif
            }
        }
        .task {
            likedGenre = LikedGenres.match(reel.genres)
            // One shared fetch for the whole feed; cards just read their slice.
            await engagement.loadIfNeeded()
            isSaved = engagement.savedIDs.contains(reel.imdbID)
            isWatched = engagement.watchedIDs.contains(reel.imdbID)
            rating = engagement.ratings[reel.imdbID]
        }
        .sheet(isPresented: $showingComments) {
            CommentsView(imdbID: reel.imdbID, movieTitle: reel.title)
                #if os(iOS)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                #endif
        }
        .sheet(isPresented: $showingShare) {
            ShareMovieSheet(
                movieID: reel.imdbID,
                title: reel.title,
                year: reel.year,
                posterURL: (reel.poster == "N/A" || reel.poster == nil) ? nil : reel.poster
            )
        }
    }

    private var thumbnailFallback: some View {
        // The image lives in an overlay so its native size can't inflate the
        // card's layout — a full-bleed `.fill` image would otherwise push the
        // bottom-anchored info overlay outside the clipped card.
        Color.black
            .overlay(
                CachedAsyncImage(url: reel.thumbnailURL) { phase in
                    switch phase {
                    case .success(let img): img.resizable().aspectRatio(contentMode: .fill)
                    default: Color.black
                    }
                }
            )
            .overlay(Color.black.opacity(0.35))
            .clipped()
    }

    #if os(iOS)
    /// Centered pause/play + ±10s skip buttons, YouTube-chrome style.
    private var transportControls: some View {
        HStack(spacing: 36) {
            transportButton(icon: "gobackward.10", size: 48, iconFont: .title3) {
                seek = .by(-10)
            }
            transportButton(
                icon: isPaused ? "play.fill" : "pause.fill",
                size: 68,
                iconFont: .system(size: 28, weight: .semibold)
            ) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isPaused.toggle()
                }
            }
            transportButton(icon: "goforward.10", size: 48, iconFont: .title3) {
                seek = .by(10)
            }
        }
    }

    private func transportButton(icon: String, size: CGFloat, iconFont: Font, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: size, height: size)
                    .overlay(Circle().stroke(Theme.divider, lineWidth: 1))
                Image(systemName: icon)
                    .font(iconFont)
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        .buttonStyle(.plain)
    }
    #endif

    private var playbackFailedOverlay: some View {
        VStack(spacing: 14) {
            Image(systemName: "play.slash.fill")
                .font(.system(size: 44))
                .foregroundStyle(Theme.textSecondary)
            Text("Trailer can't play here")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text("The uploader has embed disabled for this video.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            if let url = URL(string: reel.trailer) {
                Button {
                    openURL(url)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square.fill")
                        Text("Watch on YouTube")
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Theme.accent, in: Capsule())
                    .foregroundStyle(Theme.onAccent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 60)
        .padding(.vertical, 16)
        // Sit in the upper portion of the card: the title block + action rail
        // stay visible on failed cards, so the message keeps clear of them.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 110)
    }

    private var overlay: some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    if let likedGenre {
                        Text("Because you liked \(likedGenre)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Theme.gold)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Theme.gold.opacity(0.45), lineWidth: 1))
                    }
                    Text(reel.title)
                        .font(.title2.bold())
                        .foregroundStyle(Theme.textPrimary)
                        .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
                    HStack(spacing: 8) {
                        if let year = reel.year, !year.isEmpty {
                            Text(year)
                                .font(.footnote)
                                .foregroundStyle(Theme.textPrimary)
                        }
                        ForEach(reel.genres.prefix(2), id: \.self) { g in
                            Text(g)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Theme.fill, in: Capsule())
                                .foregroundStyle(Theme.textPrimary)
                        }
                    }
                    Button {
                        onShowDetails()
                    } label: {
                        HStack(spacing: 4) {
                            Text("See details")
                            Image(systemName: "chevron.right")
                        }
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Theme.accentGradient, in: Capsule())
                        .foregroundStyle(Theme.onAccent)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                VStack(spacing: 18) {
                    actionButton(
                        icon: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        tint: .white,
                        loading: false,
                        action: onToggleMute
                    )
                    actionButton(
                        icon: rating == .up ? "hand.thumbsup.fill" : "hand.thumbsup",
                        tint: rating == .up ? .green : .white,
                        loading: false
                    ) {
                        Task { await setRating(.up) }
                    }
                    .scaleEffect(rating == .up ? 1.15 : 1)
                    actionButton(
                        icon: rating == .down ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                        tint: rating == .down ? .red : .white,
                        loading: false
                    ) {
                        Task { await setRating(.down) }
                    }
                    .scaleEffect(rating == .down ? 1.15 : 1)
                    actionButton(
                        icon: isWatched ? "eye.fill" : "eye",
                        tint: isWatched ? Theme.accent : .white,
                        loading: isMarkingWatched
                    ) {
                        Task { await toggleWatched() }
                    }
                    actionButton(
                        icon: "bubble.left.and.bubble.right.fill",
                        tint: .white,
                        loading: false
                    ) {
                        showingComments = true
                    }
                    actionButton(
                        icon: isSaved ? "bookmark.fill" : "bookmark",
                        tint: isSaved ? Theme.accent : .white,
                        loading: isSaving
                    ) {
                        Task { await toggleSave() }
                    }
                    actionButton(
                        icon: "paperplane",
                        tint: .white,
                        loading: false
                    ) {
                        showingShare = true
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 90) // clear the tab bar
        }
        .background(
            // The gradient must not hit-test: it spans the whole card and would
            // swallow taps meant for views layered beneath the overlay (the
            // failed-playback card's "Watch on YouTube" button).
            LinearGradient(
                colors: [.clear, .clear, .black.opacity(0.75)],
                startPoint: .top, endPoint: .bottom
            )
            .allowsHitTesting(false)
        )
        .transition(.opacity)
    }

    private func actionButton(icon: String, tint: Color, loading: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 48, height: 48)
                    .overlay(Circle().stroke(Theme.divider, lineWidth: 1))
                if loading {
                    ProgressView().tint(tint)
                } else {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(tint)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(loading)
    }

    private func toggleSave() async {
        isSaving = true
        defer { isSaving = false }
        do {
            if isSaved {
                try await movieService.unsave(imdbID: reel.imdbID)
                isSaved = false
                engagement.savedIDs.remove(reel.imdbID)
            } else {
                let request = SaveMovieRequest(
                    imdbID: reel.imdbID,
                    title: reel.title,
                    year: reel.year,
                    posterURL: (reel.poster == "N/A" || reel.poster == nil) ? nil : reel.poster
                )
                try await movieService.save(request)
                isSaved = true
                engagement.savedIDs.insert(reel.imdbID)
            }
        } catch {
            // silent — the button will just stay in its previous state
        }
    }

    /// Double-tapping the trailer "likes" it (thumbs-up) with a heart burst.
    /// If it's already liked, we keep the like and just replay the flourish.
    private func likeFromDoubleTap() {
        if rating != .up {
            Task { await setRating(.up) }
        } else {
            #if os(iOS)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            #endif
        }
        guard !reduceMotion else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { showHeartBurst = true }
        Task {
            try? await Task.sleep(nanoseconds: 650_000_000)
            withAnimation(.easeOut(duration: 0.25)) { showHeartBurst = false }
        }
    }

    /// Tapping the already-selected thumb clears the rating; otherwise it sets it.
    /// The feed reacts on its next load — more of the up-rated style, less of the down-rated.
    private func setRating(_ value: ReelRatingValue) async {
        // Distinct haptic so the user can feel which thumb registered:
        // a "success" tap for thumbs-up, a "warning" tap for thumbs-down.
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(value == .up ? .success : .warning)
        #endif

        // Update the UI immediately (tapping the active thumb clears it), then sync
        // with the server. Revert the visual only if the request fails.
        let previous = rating
        let newValue: ReelRatingValue? = (rating == value) ? nil : value
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
            rating = newValue
        }

        do {
            if newValue == nil {
                try await reelsService.clearRating(imdbID: reel.imdbID)
                engagement.ratings.removeValue(forKey: reel.imdbID)
            } else {
                try await reelsService.rate(imdbID: reel.imdbID, rating: value, genres: reel.genres)
                engagement.ratings[reel.imdbID] = value
                if value == .up { LikedGenres.record(reel.genres) }
            }
        } catch {
            withAnimation(.easeInOut(duration: 0.2)) {
                rating = previous
            }
        }
    }

    private func toggleWatched() async {
        isMarkingWatched = true
        defer { isMarkingWatched = false }
        do {
            if isWatched {
                try await movieService.unmarkWatched(imdbID: reel.imdbID)
                isWatched = false
                engagement.watchedIDs.remove(reel.imdbID)
            } else {
                let request = SaveMovieRequest(
                    imdbID: reel.imdbID,
                    title: reel.title,
                    year: reel.year,
                    posterURL: (reel.poster == "N/A" || reel.poster == nil) ? nil : reel.poster
                )
                try await movieService.markWatched(request)
                isWatched = true
                engagement.watchedIDs.insert(reel.imdbID)
            }
        } catch {
            // silent — the button will just stay in its previous state
        }
    }
}

// MARK: - YouTube player (WKWebView bridge)

#if os(iOS)
private struct YouTubePlayerView: UIViewRepresentable {
    /// A one-shot relative seek; a fresh `id` makes the same offset re-apply.
    struct SeekCommand: Equatable {
        let id: UUID
        let offset: Double

        static func by(_ offset: Double) -> SeekCommand {
            SeekCommand(id: UUID(), offset: offset)
        }
    }

    let videoID: String
    let isActive: Bool
    let isMuted: Bool
    var seek: SeekCommand?
    let onError: () -> Void
    /// YouTube player state codes (1 == playing).
    let onStateChange: (Int) -> Void
    /// (currentTime, duration) in seconds, ~4×/second while playing.
    let onProgress: (Double, Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onError: onError, onStateChange: onStateChange, onProgress: onProgress)
    }

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "playerEvent")

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        // Some embeds refuse to play unless the User-Agent looks like a real Safari.
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        // Serve the embed under the youtube-nocookie.com origin — designed for iframe embedding.
        webView.loadHTMLString(embedHTML(videoID: videoID), baseURL: URL(string: "https://www.youtube-nocookie.com"))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let playPause = isActive
            ? "if (window.mbPlayer && window.mbPlayer.playVideo) window.mbPlayer.playVideo();"
            : "if (window.mbPlayer && window.mbPlayer.pauseVideo) window.mbPlayer.pauseVideo();"
        let audio = isMuted
            ? "if (window.mbPlayer && window.mbPlayer.mute) window.mbPlayer.mute();"
            : "if (window.mbPlayer && window.mbPlayer.unMute) window.mbPlayer.unMute();"
        var script = playPause + audio
        if let seek, seek.id != context.coordinator.lastSeekID {
            context.coordinator.lastSeekID = seek.id
            script += """
            if (window.mbPlayer && window.mbPlayer.seekTo && window.mbPlayer.getCurrentTime) {
              window.mbPlayer.seekTo(Math.max(0, window.mbPlayer.getCurrentTime() + (\(seek.offset))), true);
            }
            """
        }
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "playerEvent")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let onError: () -> Void
        let onStateChange: (Int) -> Void
        let onProgress: (Double, Double) -> Void
        private var hasReportedError = false
        /// Last seek command already sent to the player, so updateUIView
        /// re-runs don't repeat it.
        var lastSeekID: UUID?

        init(onError: @escaping () -> Void,
             onStateChange: @escaping (Int) -> Void,
             onProgress: @escaping (Double, Double) -> Void) {
            self.onError = onError
            self.onStateChange = onStateChange
            self.onProgress = onProgress
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "playerEvent",
                  let dict = message.body as? [String: Any] else { return }
            switch dict["event"] as? String {
            case "onError":
                if !hasReportedError {
                    hasReportedError = true
                    Task { @MainActor in self.onError() }
                }
            case "state":
                if let state = (dict["data"] as? NSNumber)?.intValue {
                    Task { @MainActor in self.onStateChange(state) }
                }
            case "time":
                if let current = (dict["current"] as? NSNumber)?.doubleValue,
                   let duration = (dict["duration"] as? NSNumber)?.doubleValue {
                    Task { @MainActor in self.onProgress(current, duration) }
                }
            default:
                break
            }
        }
    }

    private func embedHTML(videoID: String) -> String {
        // Uses youtube-nocookie.com + IFrame Player API so we can catch onError from the player.
        """
        <!DOCTYPE html>
        <html>
          <head>
            <meta name="viewport" content="width=device-width, initial-scale=1.0">
            <style>
              html, body { margin: 0; padding: 0; background: #000; height: 100%; overflow: hidden; }
              /* Size the player to the video's own 16:9 box, centered vertically, so
                 YouTube's title/channel chrome sits at the top edge of the video —
                 not in the black bar at the top of the screen. */
              .wrap { position: absolute; top: 50%; left: 0; transform: translateY(-50%);
                      width: 100vw; height: 56.25vw; }
              #player { width: 100%; height: 100%; border: 0; }
            </style>
          </head>
          <body>
            <div class="wrap"><div id="player"></div></div>
            <script src="https://www.youtube.com/iframe_api"></script>
            <script>
              function onYouTubeIframeAPIReady() {
                window.mbPlayer = new YT.Player('player', {
                  height: '100%',
                  width: '100%',
                  videoId: '\(videoID)',
                  host: 'https://www.youtube-nocookie.com',
                  playerVars: {
                    autoplay: 1, mute: 1, playsinline: 1, controls: 0,
                    modestbranding: 1, rel: 0, loop: 1, playlist: '\(videoID)',
                    enablejsapi: 1, iv_load_policy: 3, fs: 0, disablekb: 1
                  },
                  events: {
                    onError: function(e) {
                      try {
                        window.webkit.messageHandlers.playerEvent.postMessage({event: 'onError', code: e.data});
                      } catch (err) {}
                    },
                    onStateChange: function(e) {
                      try {
                        window.webkit.messageHandlers.playerEvent.postMessage({event: 'state', data: e.data});
                      } catch (err) {}
                    }
                  }
                });
                // Poll playback time while playing so the app can draw a progress line.
                setInterval(function() {
                  try {
                    var p = window.mbPlayer;
                    if (p && p.getPlayerState && p.getPlayerState() === 1) {
                      window.webkit.messageHandlers.playerEvent.postMessage({
                        event: 'time',
                        current: p.getCurrentTime(),
                        duration: p.getDuration()
                      });
                    }
                  } catch (err) {}
                }, 250);
              }
            </script>
          </body>
        </html>
        """
    }
}
#endif
