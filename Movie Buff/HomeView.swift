import SwiftUI

extension Color {
    /// A color that resolves differently in light vs. dark mode. Lets `Theme`
    /// expose one semantic token that adapts automatically with `colorScheme`.
    static func dynamic(light: Color, dark: Color) -> Color {
        #if canImport(UIKit)
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
        #else
        return dark
        #endif
    }
}

/// Semantic, theme-adaptive design tokens. Dark values match the original look, so
/// dark mode is unchanged; light values are tuned for the new light appearance.
/// Prefer these over raw `.white`/`.black` so screens render correctly in both themes.
enum Theme {
    // MARK: Brand accent (gold in both themes)
    static let gold = Color(red: 0.94, green: 0.72, blue: 0.10)
    static let goldSoft = Color(red: 0.78, green: 0.58, blue: 0.08)
    static let accent = gold
    /// Foreground for content sitting on top of the accent (always dark).
    static let onAccent = Color.black
    static let accentGradient = LinearGradient(
        colors: [gold, goldSoft], startPoint: .topLeading, endPoint: .bottomTrailing
    )

    // MARK: Surfaces
    static let background = Color.dynamic(
        light: Color(red: 0.98, green: 0.98, blue: 0.99),
        dark:  Color(red: 0.03, green: 0.03, blue: 0.03)
    )
    static let surface = Color.dynamic(
        light: Color.white,
        dark:  Color(red: 0.11, green: 0.10, blue: 0.10)
    )
    static let surfaceElevated = Color.dynamic(
        light: Color(red: 0.95, green: 0.95, blue: 0.96),
        dark:  Color(red: 0.16, green: 0.15, blue: 0.15)
    )

    // MARK: Text
    static let textPrimary = Color.dynamic(
        light: Color(red: 0.07, green: 0.07, blue: 0.08),
        dark:  Color.white
    )
    static let textSecondary = Color.dynamic(
        light: Color.black.opacity(0.55),
        dark:  Color.white.opacity(0.60)
    )
    static let textTertiary = Color.dynamic(
        light: Color.black.opacity(0.40),
        dark:  Color.white.opacity(0.40)
    )

    // MARK: Lines & fills
    /// Hairline for dividers and subtle card borders.
    static let divider = Color.dynamic(
        light: Color.black.opacity(0.10),
        dark:  Color.white.opacity(0.08)
    )
    static let hairline = divider
    /// Neutral fill for chips, pills, and inset controls (the old `.white.opacity(0.08)`).
    static let fill = Color.dynamic(
        light: Color.black.opacity(0.05),
        dark:  Color.white.opacity(0.08)
    )

    static let backgroundGradient = LinearGradient(
        colors: [
            Color.dynamic(light: Color(red: 1, green: 1, blue: 1),
                          dark: Color(red: 0.06, green: 0.05, blue: 0.05)),
            Color.dynamic(light: Color(red: 0.96, green: 0.96, blue: 0.97),
                          dark: Color(red: 0.02, green: 0.02, blue: 0.02))
        ],
        startPoint: .top, endPoint: .bottom
    )
}

extension View {
    /// A searchable field that stays pinned at the top while scrolling (iOS uses the
    /// always-visible navigation-bar drawer; other platforms fall back to default).
    func pinnedSearchable(text: Binding<String>, prompt: String) -> some View {
        #if os(iOS)
        return searchable(text: text,
                          placement: .navigationBarDrawer(displayMode: .always),
                          prompt: prompt)
        #else
        return searchable(text: text, prompt: prompt)
        #endif
    }
}

extension Font {
    /// Section-header title (e.g. "Popular Movies", "Saved", "Friends").
    static var sectionTitle: Font { .system(.title3, design: .default).weight(.black) }
    /// Small marquee-style all-caps label above headlines.
    static var marqueeLabel: Font { .caption2.weight(.heavy) }
}

/// Top-level tabs, used for push-driven tab switching (e.g. the "tonight" push).
nonisolated enum MainTab: Hashable {
    case browse, theaters, reels, party, find
}

struct HomeView: View {
    @Environment(AuthStore.self) private var auth
    #if os(iOS)
    @Environment(PushCoordinator.self) private var push
    #endif
    @State private var notifications = NotificationsStore()
    @State private var browseFeed = BrowseFeedStore()
    @State private var selectedTab: MainTab = .browse

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack { BrowseView() }
                .tabItem { Label("Browse", systemImage: "play.house") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .tag(MainTab.browse)
            NavigationStack { TheatersView() }
                .tabItem { Label("Theaters", systemImage: "theatermasks.fill") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .tag(MainTab.theaters)
            NavigationStack {
                if auth.isSignedIn {
                    // Reels is free for members — the server caps free users at
                    // 10/day and the feed shows an upsell card when capped.
                    ReelsView()
                } else {
                    ZStack {
                        Theme.backgroundGradient.ignoresSafeArea()
                        ScrollView {
                            PremiumUpsell(
                                title: "Sign in to watch Reels",
                                message: "Swipe through trailers picked for your taste."
                            )
                        }
                    }
                }
            }
                .tabItem { Label("Reels", systemImage: "film.circle") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .tag(MainTab.reels)
            NavigationStack {
                if auth.isPremium {
                    WatchPartyTabView()
                } else {
                    ZStack {
                        Theme.backgroundGradient.ignoresSafeArea()
                        ScrollView {
                            PremiumUpsell(
                                title: auth.isGuest ? "Sign in to host Watch Parties" : "Premium unlocks Watch Parties",
                                message: "Pick a movie together — up to 8 people swipe until you all agree."
                            )
                        }
                    }
                }
            }
                .tabItem { Label("Party", systemImage: "popcorn.fill") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .badge(notifications.watchPartyInviteCount)
                .tag(MainTab.party)
            NavigationStack { DiscoverView() }
                .tabItem { Label("Find", systemImage: "sparkles") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .tag(MainTab.find)
        }
        .tint(Theme.accent)
        .environment(notifications)
        .environment(browseFeed)
        .task {
            if auth.isSignedIn { await notifications.refresh() }
        }
        #if os(iOS)
        // "Tonight" push → land on the Party tab (where Tonight picks live).
        .onChange(of: push.pendingPartyTab) { _, pending in
            if pending {
                selectedTab = .party
                push.pendingPartyTab = false
            }
        }
        .onAppear {
            if push.pendingPartyTab {
                selectedTab = .party
                push.pendingPartyTab = false
            }
        }
        #endif
    }
}

/// Session-scoped cache for the Browse tab so "Movie Recs" (and per-category feeds)
/// only fetch once per app launch. Held at `HomeView` scope so it survives tab
/// switching and detail-view navigation, but is torn down on sign out.
@Observable
@MainActor
final class BrowseFeedStore {
    struct Feed {
        var movies: [MovieSummary]
        var currentPage: Int
        var hasMore: Bool
    }

    var categories: [String] = []
    var errorMessage: String?
    var isLoadingBrowse = false
    var isLoadingMore = false

    // Personalized Browse feed (shown when no category filter is selected).
    var sections: [FeedSection] = []
    var isLoadingFeed = false
    private var feedLoaded = false

    private var feeds: [String: Feed] = [:]
    private let service = MovieService()

    func loadFeedIfNeeded() async {
        guard !feedLoaded else { return }
        await reloadFeed()
    }

    func reloadFeed() async {
        isLoadingFeed = true
        defer { isLoadingFeed = false }
        do {
            sections = try await service.feed().sections
            feedLoaded = true
            errorMessage = nil
        } catch {
            errorMessage = UserError.friendly(error)
        }
    }

    private func key(for category: String?) -> String {
        category ?? "__all__"
    }

    func movies(for category: String?) -> [MovieSummary] {
        feeds[key(for: category)]?.movies ?? []
    }

    func hasFeed(for category: String?) -> Bool {
        feeds[key(for: category)] != nil
    }

    func hasMore(for category: String?) -> Bool {
        feeds[key(for: category)]?.hasMore ?? true
    }

    func loadIfNeeded(category: String?) async {
        guard !hasFeed(for: category) else { return }
        await reload(category: category)
    }

    func reload(category: String?) async {
        errorMessage = nil
        isLoadingBrowse = true
        defer { isLoadingBrowse = false }
        do {
            let response = try await service.browse(category: category, page: 1)
            guard !Task.isCancelled else { return }
            feeds[key(for: category)] = Feed(
                movies: response.movies,
                currentPage: 1,
                hasMore: !response.movies.isEmpty
            )
        } catch is CancellationError {
            return
        } catch {
            errorMessage = UserError.friendly(error)
            feeds[key(for: category)] = Feed(movies: [], currentPage: 1, hasMore: false)
        }
    }

    func loadMore(category: String?) async {
        guard var feed = feeds[key(for: category)], feed.hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let nextPage = feed.currentPage + 1
        do {
            let response = try await service.browse(category: category, page: nextPage)
            let newMovies = response.movies
            if newMovies.isEmpty {
                feed.hasMore = false
            } else {
                let existingIDs = Set(feed.movies.map(\.id))
                let deduped = newMovies.filter { !existingIDs.contains($0.id) }
                feed.movies.append(contentsOf: deduped)
                feed.currentPage = nextPage
                if deduped.isEmpty { feed.hasMore = false }
            }
            feeds[key(for: category)] = feed
        } catch {
            // Silent — user can pull to refresh to retry.
        }
    }

    /// Genres that don't yield good browse results (empty/irrelevant) — hidden from the
    /// filter bar even if the server still returns them. Defensive: the server now returns
    /// a curated list, but this keeps the UI clean before a redeploy.
    private static let hiddenCategories: Set<String> = [
        "adult", "news", "talk show", "game show", "reality", "reality tv", "short"
    ]

    func loadCategoriesIfNeeded() async {
        guard categories.isEmpty else { return }
        do {
            let loaded = try await service.categories()
            categories = loaded.filter { !Self.hiddenCategories.contains($0.lowercased()) }
        } catch {
            // Categories are optional — fall back to just "All".
        }
    }
}

struct BrowseView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(BrowseFeedStore.self) private var browseFeed
    @Environment(SubscriptionStore.self) private var subscriptions
    /// Poster → detail zoom transition namespace for this stack.
    @Namespace private var posterZoom

    enum SearchScope: String, CaseIterable, Identifiable {
        case movies
        case people
        var id: String { rawValue }
        var label: String { self == .movies ? "Movies" : "People" }
    }

    @State private var searchResults: [MovieSummary] = []
    @State private var showingMessages = false
    @State private var messagesUnread = 0
    @State private var peopleResults: [PersonSummary] = []
    @State private var selectedCategory: String? = nil
    @State private var searchQuery = ""
    @State private var searchScope: SearchScope = .movies

    @State private var isSearching = false
    @State private var searchError: String?
    /// Recent search terms, newest first, persisted across launches (newline-separated).
    @AppStorage("recentMovieSearches") private var recentSearchesRaw = ""
    /// Recently opened titles (JSON), kept in sync by `RecentlyViewed.record`.
    @AppStorage(RecentlyViewed.defaultsKey) private var recentlyViewedRaw = ""

    private let service = MovieService()
    private let peopleService = PeopleService()
    private let messageService = MessageService()
    private let columns = [GridItem(.flexible(), spacing: 14),
                           GridItem(.flexible(), spacing: 14)]

    private func refreshMessagesUnread() async {
        if auth.isPremium { messagesUnread = (try? await messageService.unreadCount()) ?? 0 }
    }

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var recentSearches: [String] {
        recentSearchesRaw.split(separator: "\n").map(String.init)
    }
    private func rememberSearch(_ raw: String) {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2 else { return }
        var list = recentSearches.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        list.insert(term, at: 0)
        recentSearchesRaw = list.prefix(8).joined(separator: "\n")
    }
    private var isSearchingMode: Bool { !trimmedQuery.isEmpty }
    /// The personalized feed shows on the default Browse view (no search, no category filter).
    private var showFeed: Bool { !isSearchingMode && selectedCategory == nil }
    private var browseMovies: [MovieSummary] {
        browseFeed.movies(for: selectedCategory)
    }
    private var displayedMovies: [MovieSummary] {
        isSearchingMode ? searchResults : browseMovies
    }
    private var categories: [String] { browseFeed.categories }
    private var isLoadingBrowse: Bool { browseFeed.isLoadingBrowse }
    private var isLoadingMore: Bool { browseFeed.isLoadingMore }
    private var errorMessage: String? { searchError ?? browseFeed.errorMessage }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !isSearchingMode {
                        if !categories.isEmpty {
                            categoryFilter
                        }
                    } else {
                        searchScopePicker
                    }
                    if showFeed {
                        feedContent
                    } else {
                        sectionHeader
                        content
                        if isLoadingMore, isSearchingMode == false || searchScope == .movies {
                            ProgressView().tint(Theme.accent).padding(.vertical, 12)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(.bottom, 32)
            }
            .refreshable {
                if showFeed { await browseFeed.reloadFeed() }
                else { await browseFeed.reload(category: selectedCategory) }
            }
        }
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .pinnedSearchable(text: $searchQuery, prompt: "Search movies or people")
        .searchSuggestions {
            if trimmedQuery.isEmpty, !recentSearches.isEmpty {
                Section("Recent") {
                    ForEach(recentSearches, id: \.self) { term in
                        Label(term, systemImage: "clock.arrow.circlepath")
                            .searchCompletion(term)
                    }
                }
            }
        }
        .task { await browseFeed.loadCategoriesIfNeeded() }
        .task(id: SearchTaskKey(query: trimmedQuery, scope: searchScope)) { await runSearch() }
        .task(id: selectedCategory) { await browseFeed.loadIfNeeded(category: selectedCategory) }
        .task { await browseFeed.loadFeedIfNeeded() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showingMessages = true } label: {
                    MessagesIconLabel(unread: messagesUnread)
                }
            }
            ToolbarItem(placement: .principal) {
                Image("MovieBuffClear")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 100)
            }
            ToolbarItem(placement: .topBarTrailing) {
                ProfileToolbarButton()
            }
        }
        .sheet(isPresented: $showingMessages, onDismiss: { Task { await refreshMessagesUnread() } }) {
            MessagesView()
                .environment(auth)
                .environment(subscriptions)
        }
        .task { await refreshMessagesUnread() }
        .environment(\.posterZoomNamespace, posterZoom)
        .navigationDestination(for: MovieSummary.self) { movie in
            MovieDetailView(imdbID: movie.imdbID)
                .posterZoomDestination(id: movie.imdbID)
        }
        .navigationDestination(for: PersonSummary.self) { person in
            PersonView(person: person)
        }
    }

    private var searchScopePicker: some View {
        Picker("Scope", selection: $searchScope) {
            ForEach(SearchScope.allCases) { scope in
                Text(scope.label).tag(scope)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal)
    }

    private var categoryFilter: some View {
        HStack(spacing: 0) {
            categoryMenu
                .padding(.leading, 16)
                .padding(.trailing, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    CategoryChip(label: "All", isSelected: selectedCategory == nil) {
                        if selectedCategory != nil { selectedCategory = nil }
                    }
                    ForEach(categories, id: \.self) { category in
                        CategoryChip(label: category, isSelected: selectedCategory == category) {
                            if selectedCategory != category { selectedCategory = category }
                        }
                    }
                }
                .padding(.trailing, 16)
            }
        }
    }

    private var categoryMenu: some View {
        Menu {
            Button {
                if selectedCategory != nil { selectedCategory = nil }
            } label: {
                if selectedCategory == nil {
                    Label("All", systemImage: "checkmark")
                } else {
                    Text("All")
                }
            }
            Divider()
            ForEach(categories, id: \.self) { category in
                Button {
                    if selectedCategory != category { selectedCategory = category }
                } label: {
                    if selectedCategory == category {
                        Label(category, systemImage: "checkmark")
                    } else {
                        Text(category)
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .padding(8)
                .background(Theme.fill, in: Circle())
        }
    }

    private var sectionHeader: some View {
        HStack {
            Text(sectionTitle)
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)
            if isSearching || (isLoadingBrowse && browseMovies.isEmpty) {
                ProgressView().tint(Theme.textSecondary).scaleEffect(0.8)
            }
            Spacer()
            let count = isSearchingMode && searchScope == .people ? peopleResults.count : displayedMovies.count
            if count > 0 {
                Text("\(count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Theme.fill, in: Capsule())
            }
        }
        .padding(.horizontal)
    }

    private var sectionTitle: String {
        if isSearchingMode { return searchScope == .people ? "People" : "Results" }
        if let category = selectedCategory { return category }
        return "Movie Recs"
    }

    @ViewBuilder
    private var content: some View {
        if isSearchingMode && searchScope == .people {
            peopleContent
        } else {
            moviesContent
        }
    }

    @ViewBuilder
    private var feedContent: some View {
        if browseFeed.sections.isEmpty {
            if browseFeed.isLoadingFeed {
                feedLoadingSkeleton
            } else if let errorMessage {
                RetryErrorView(message: errorMessage) { Task { await browseFeed.reloadFeed() } }
            } else {
                emptyResults(message: "Nothing to show yet. Save a few movies to personalize your feed.")
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 24) {
                let heroItems = Array(browseFeed.sections.first?.items.prefix(5) ?? [])
                if !heroItems.isEmpty {
                    FeaturedHeroCarousel(items: heroItems)
                        .posterAppear()
                }
                // The Daily Buff — one puzzle a day, signed-in members only.
                if auth.isSignedIn {
                    DailyBuffCard()
                        .padding(.horizontal)
                }
                ForEach(browseFeed.sections) { section in
                    FeedCarousel(section: section, onSeeAll: seeAllAction(for: section))
                }
                if let recents = recentlyViewedSection {
                    FeedCarousel(section: recents)
                }
            }
        }
    }

    /// "See all" only appears when a section maps cleanly onto a category grid.
    private func seeAllAction(for section: FeedSection) -> (() -> Void)? {
        let prefix = "Because you like "
        guard section.title.hasPrefix(prefix) else { return nil }
        let genre = String(section.title.dropFirst(prefix.count))
        guard let match = categories.first(where: { $0.caseInsensitiveCompare(genre) == .orderedSame }) else {
            return nil
        }
        return { selectedCategory = match }
    }

    /// Titles the user opened recently, rendered as one more feed rail.
    private var recentlyViewedSection: FeedSection? {
        let items = RecentlyViewed.decode(recentlyViewedRaw).map {
            FeedItem(imdbID: $0.imdbID, title: $0.title, year: $0.year, poster: $0.poster,
                     friendsSaved: nil, friendsWatched: nil, friendFaces: nil)
        }
        guard !items.isEmpty else { return nil }
        return FeedSection(id: "recently-viewed", title: "Recently viewed", kind: "carousel", items: items)
    }

    @ViewBuilder
    private var moviesContent: some View {
        if let errorMessage {
            RetryErrorView(message: errorMessage) {
                Task {
                    if isSearchingMode { await runSearch() }
                    else { await browseFeed.reload(category: selectedCategory) }
                }
            }
        } else if displayedMovies.isEmpty {
            if isSearchingMode && !isSearching {
                emptyResults(message: "No movies found for \u{201C}\(trimmedQuery)\u{201D}")
            } else if !isSearchingMode && !isLoadingBrowse {
                emptyResults(message: "No movies to show in this category.")
            } else {
                PosterGridSkeleton()
            }
        } else {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(displayedMovies) { movie in
                    NavigationLink(value: movie) {
                        MoviePosterCard(movie: movie)
                    }
                    .buttonStyle(.plain)
                    .posterZoomSource(id: movie.imdbID)
                    .movieQuickActions(movie)
                    .posterAppear()
                    .task {
                        if !isSearchingMode,
                           browseFeed.hasMore(for: selectedCategory),
                           !isLoadingMore,
                           movie.id == browseMovies.last?.id {
                            await browseFeed.loadMore(category: selectedCategory)
                        }
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    @ViewBuilder
    private var peopleContent: some View {
        if let errorMessage {
            RetryErrorView(message: errorMessage) { Task { await runSearch() } }
        } else if peopleResults.isEmpty {
            if isSearching {
                loadingState
            } else {
                emptyResults(message: "No people found for \u{201C}\(trimmedQuery)\u{201D}")
            }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(peopleResults) { person in
                    NavigationLink(value: person) {
                        PersonRow(person: person)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }

    private var loadingState: some View {
        // Shimmer placeholders instead of a spinner — reads as "content incoming."
        PosterGridSkeleton(count: 6)
    }

    private var feedLoadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(0..<3, id: \.self) { _ in
                PosterCarouselSkeleton()
            }
        }
    }

    private func emptyResults(message: String) -> some View {
        EmptyStateView(
            icon: "list.and.film",
            title: "Nothing here yet",
            message: message
        )
        .padding(.top, 24)
    }

    private func runSearch() async {
        let query = trimmedQuery
        searchError = nil
        guard !query.isEmpty else {
            searchResults = []
            peopleResults = []
            isSearching = false
            return
        }
        // Short debounce so results update ~live as the user types.
        try? await Task.sleep(nanoseconds: 200_000_000)
        guard !Task.isCancelled else { return }

        isSearching = true
        defer { isSearching = false }
        do {
            switch searchScope {
            case .movies:
                let response = try await service.search(query: query)
                guard !Task.isCancelled else { return }
                searchResults = response.movies
                if !response.movies.isEmpty { rememberSearch(query) }
            case .people:
                let people = try await peopleService.search(query: query)
                guard !Task.isCancelled else { return }
                peopleResults = people
                if !people.isEmpty { rememberSearch(query) }
            }
        } catch is CancellationError {
            return
        } catch let error as APIError {
            // A partial title mid-typing makes OMDB return 404 ("Movie not found" /
            // "Too many results"). That's not a real error — show no results, not a banner.
            if case .server(let status, _) = error, status == 404 {
                if searchScope == .movies { searchResults = [] } else { peopleResults = [] }
            } else {
                searchError = UserError.friendly(error)
            }
        } catch {
            searchError = UserError.friendly(error)
        }
    }
}

/// Composite key so `.task(id:)` re-fires when either the query text or the
/// selected scope changes.
private struct SearchTaskKey: Hashable {
    let query: String
    let scope: BrowseView.SearchScope
}

private struct CategoryChip: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Capsule().fill(isSelected ? AnyShapeStyle(Theme.accentGradient)
                                              : AnyShapeStyle(Theme.fill))
                )
                .foregroundStyle(isSelected ? Theme.onAccent : Theme.textPrimary)
                .overlay(
                    Capsule().stroke(
                        isSelected ? Color.clear : Theme.divider,
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(.plain)
    }
}

/// One horizontal row in the Browse feed: a section title + a scroll of poster cards.
private struct FeedCarousel: View {
    let section: FeedSection
    var onSeeAll: (() -> Void)? = nil

    /// "Popular now" gets chart-style rank numerals on its posters.
    private var isRanked: Bool { section.id == "popular" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(section.title)
                    .font(.sectionTitle)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let onSeeAll {
                    Button(action: onSeeAll) {
                        HStack(spacing: 3) {
                            Text("See all")
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.gold)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                        NavigationLink(value: item.summary) {
                            FeedCard(item: item, rank: isRanked ? index + 1 : nil)
                        }
                        .posterZoomSource(id: item.summary.imdbID)
                        .buttonStyle(.plain)
                        .movieQuickActions(item.summary)
                        .posterAppear()
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

/// A single poster in a feed carousel, with social friend-activity attribution.
private struct FeedCard: View {
    let item: FeedItem
    var rank: Int? = nil
    private let width: CGFloat = 128

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            MoviePosterCard(movie: item.summary)
                .overlay(alignment: .topLeading) {
                    if let rank {
                        Text("\(rank)")
                            .font(.system(size: 44, weight: .black, design: .serif))
                            .foregroundStyle(Theme.accentGradient)
                            .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                            .padding(.leading, 6)
                            .allowsHitTesting(false)
                    }
                }
            FriendActivityBadge(saved: item.friendsSaved ?? 0,
                                watched: item.friendsWatched ?? 0,
                                faces: item.friendFaceData)
        }
        .frame(width: width)
    }
}

/// Social attribution: an overlapping friend-avatar cluster plus "N saved · N watched".
/// Renders nothing when no friends have engaged with the title.
private struct FriendActivityBadge: View {
    let saved: Int
    let watched: Int
    /// Avatars of friends who opted in to appearing here (max 2). Empty → generic dots.
    var faces: [Data] = []

    private var text: String? {
        var parts: [String] = []
        if saved > 0 { parts.append("\(saved) saved") }
        if watched > 0 { parts.append("\(watched) watched") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    private var dots: Int { min(max(saved, watched), 3) }

    var body: some View {
        if let text {
            HStack(spacing: 6) {
                if faces.isEmpty {
                    HStack(spacing: -5) {
                        ForEach(0..<dots, id: \.self) { _ in
                            genericDot
                        }
                    }
                } else {
                    HStack(spacing: -6) {
                        ForEach(Array(faces.prefix(2).enumerated()), id: \.offset) { _, data in
                            faceView(data)
                                .frame(width: 18, height: 18)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Theme.gold, lineWidth: 1))
                                .background(Circle().stroke(Theme.background, lineWidth: 3))
                        }
                    }
                }
                Text(text)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.gold)
                    .lineLimit(1)
            }
        }
    }

    private var genericDot: some View {
        Circle()
            .fill(Theme.accentGradient)
            .frame(width: 15, height: 15)
            .overlay(
                Image(systemName: "person.fill")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(Theme.onAccent)
            )
            .overlay(Circle().stroke(Theme.background, lineWidth: 1.5))
    }

    @ViewBuilder
    private func faceView(_ data: Data) -> some View {
        #if canImport(UIKit)
        if let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            genericDot
        }
        #else
        genericDot
        #endif
    }
}

/// Edge-to-edge cinematic "hero" for the top of the Browse feed: a blurred poster
/// backdrop with the sharp poster, title, and friend activity overlaid. No card chrome.
private struct FeaturedSpotlight: View {
    let item: FeedItem
    private let height: CGFloat = 230

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CachedAsyncImage(url: item.summary.posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Theme.surface
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipped()
            .blur(radius: 26)
            .clipped()   // clip the blur's bleed so it doesn't overlap neighbors' hit areas
            .overlay(
                LinearGradient(
                    colors: [.black.opacity(0.15), .black.opacity(0.55), .black.opacity(0.9)],
                    startPoint: .top, endPoint: .bottom
                )
            )

            HStack(alignment: .bottom, spacing: 14) {
                CachedAsyncImage(url: item.summary.posterURL) { image in
                    image.resizable().aspectRatio(2/3, contentMode: .fill)
                } placeholder: {
                    PosterPlaceholder(title: item.summary.title)
                }
                .frame(width: 92, height: 138)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 8, y: 4)

                VStack(alignment: .leading, spacing: 5) {
                    Text("FEATURED")
                        .font(.caption2.weight(.heavy))
                        .tracking(2)
                        .foregroundStyle(Theme.gold)
                    Text(item.summary.title)
                        .font(.title3.weight(.black))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    if let year = item.summary.year, !year.isEmpty {
                        Text(year).font(.caption).foregroundStyle(.white.opacity(0.8))
                    }
                    FriendActivityBadge(saved: item.friendsSaved ?? 0,
                                        watched: item.friendsWatched ?? 0,
                                        faces: item.friendFaceData)
                        .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        // Constrain hit testing to exactly the card so blur bleed can't steal taps
        // meant for the category chips above it.
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal)
    }
}

/// Auto-advancing pager of featured titles at the top of the Browse feed.
/// Pauses (never auto-advances) when Reduce Motion is on.
private struct FeaturedHeroCarousel: View {
    let items: [FeedItem]

    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let height: CGFloat = 230

    var body: some View {
        VStack(spacing: 10) {
            TabView(selection: $page) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    NavigationLink(value: item.summary) {
                        FeaturedSpotlight(item: item)
                    }
                    .buttonStyle(.plain)
                    .movieQuickActions(item.summary)
                    .tag(index)
                }
            }
            #if os(iOS)
            .tabViewStyle(.page(indexDisplayMode: .never))
            #endif
            .frame(height: height)

            if items.count > 1 {
                HStack(spacing: 6) {
                    ForEach(items.indices, id: \.self) { index in
                        Capsule()
                            .fill(index == page ? Theme.gold : Theme.fill)
                            .frame(width: index == page ? 18 : 6, height: 6)
                    }
                }
                .frame(maxWidth: .infinity)
                .animation(.snappy(duration: 0.25), value: page)
            }
        }
        .task(id: items.count) {
            guard !reduceMotion, items.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.45)) {
                    page = (page + 1) % items.count
                }
            }
        }
    }
}

/// Long-press quick actions for any poster: save, mark watched, share with a friend.
/// Available to every signed-in user — guests just get the plain poster.
private struct MovieQuickActions: ViewModifier {
    let movie: MovieSummary

    @Environment(AuthStore.self) private var auth
    @State private var showingShare = false
    private let service = MovieService()

    func body(content: Content) -> some View {
        if auth.isSignedIn {
            content
                .contextMenu {
                    Button {
                        Task { await save() }
                    } label: {
                        Label("Save to Watchlist", systemImage: "bookmark")
                    }
                    Button {
                        Task { await markWatched() }
                    } label: {
                        Label("Mark as Watched", systemImage: "eye")
                    }
                    Button {
                        showingShare = true
                    } label: {
                        Label("Share with a Friend", systemImage: "paperplane")
                    }
                }
                .sheet(isPresented: $showingShare) {
                    ShareMovieSheet(
                        movieID: movie.imdbID,
                        title: movie.title,
                        year: movie.year,
                        posterURL: movie.poster.flatMap { $0 == "N/A" ? nil : $0 }
                    )
                }
        } else {
            content
        }
    }

    private var request: SaveMovieRequest {
        SaveMovieRequest(
            imdbID: movie.imdbID,
            title: movie.title,
            year: movie.year,
            posterURL: movie.poster.flatMap { $0 == "N/A" ? nil : $0 }
        )
    }

    private func save() async {
        do {
            try await service.save(request)
            Haptics.success()
            Toasts.shared.show("Added to your watchlist", icon: "bookmark.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func markWatched() async {
        do {
            try await service.markWatched(request)
            Haptics.success()
            Toasts.shared.show("Marked as watched", icon: "eye.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }
}

extension View {
    /// Attach poster long-press quick actions (save / watched / share).
    func movieQuickActions(_ movie: MovieSummary) -> some View {
        modifier(MovieQuickActions(movie: movie))
    }
}

/// Client-side "Recently viewed" titles, persisted in UserDefaults as a JSON array
/// of `MovieSummary` (newest first). Mirrors the `recentMovieSearches` pattern.
nonisolated enum RecentlyViewed {
    static let defaultsKey = "recentlyViewedMovies"
    static let limit = 10

    static func decode(_ raw: String) -> [MovieSummary] {
        guard let data = raw.data(using: .utf8),
              let list = try? JSONDecoder().decode([MovieSummary].self, from: data) else {
            return []
        }
        return list
    }

    static func record(_ movie: MovieSummary) {
        var list = decode(UserDefaults.standard.string(forKey: defaultsKey) ?? "")
        list.removeAll { $0.imdbID == movie.imdbID }
        list.insert(movie, at: 0)
        list = Array(list.prefix(limit))
        if let data = try? JSONEncoder().encode(list),
           let raw = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(raw, forKey: defaultsKey)
        }
    }
}

struct SavedView: View {
    /// Poster → detail zoom transition namespace for this stack.
    @Namespace private var posterZoom

    private enum SavedTab: String, CaseIterable {
        case saved = "Watchlist"
        case watched = "Watched"
    }

    private enum SavedSort: String, CaseIterable {
        case recent = "Recently Added"
        case titleAZ = "Title A–Z"
        case yearNewest = "Year ↓"
        case yearOldest = "Year ↑"
    }

    /// Below this count the list is easy to eyeball, so the sort/filter bar stays hidden.
    private static let sortBarThreshold = 6

    @Environment(AuthStore.self) private var auth
    @State private var selectedTab: SavedTab = .saved
    @State private var movies: [SavedMovie] = []
    @State private var watched: [SavedMovie] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var sort: SavedSort = .recent
    @State private var hideWatched = false

    private let service = MovieService()
    private let columns = [GridItem(.flexible(), spacing: 14),
                           GridItem(.flexible(), spacing: 14)]

    /// imdbIDs already in the watched list — used to show the right context-menu action.
    private var watchedIDs: Set<String> { Set(watched.map(\.imdbID)) }

    private var currentMovies: [SavedMovie] {
        selectedTab == .saved ? movies : watched
    }

    private func yearValue(_ movie: SavedMovie) -> Int {
        Int((movie.year ?? "").prefix(4)) ?? 0
    }

    /// `currentMovies` with the active filter + sort applied (what the grid renders).
    private var displayedMovies: [SavedMovie] {
        var list = currentMovies
        if selectedTab == .saved, hideWatched {
            list = list.filter { !watchedIDs.contains($0.imdbID) }
        }
        switch sort {
        case .recent:     break   // server order is newest-first
        case .titleAZ:    list.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .yearNewest: list.sort { yearValue($0) > yearValue($1) }
        case .yearOldest: list.sort { yearValue($0) < yearValue($1) }
        }
        return list
    }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()

            ScrollView {
                if !auth.isSignedIn {
                    PremiumUpsell(
                        title: "Sign in to save movies",
                        message: "Your saved list stays with your account so it's there whenever you sign in."
                    )
                } else {
                    Picker("List", selection: $selectedTab) {
                        ForEach(SavedTab.allCases, id: \.self) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.top, 12)

                    if currentMovies.count > Self.sortBarThreshold {
                        sortBar
                    }

                    if isLoading && currentMovies.isEmpty {
                        PosterGridSkeleton()
                    } else if currentMovies.isEmpty {
                        emptyState
                    } else if displayedMovies.isEmpty {
                        EmptyStateView(
                            icon: "eye.slash",
                            title: "Nothing to show",
                            message: "Every saved movie is already watched. Turn off the filter to see them all."
                        )
                    } else {
                        LazyVGrid(columns: columns, spacing: 18) {
                            ForEach(displayedMovies) { saved in
                                NavigationLink(value: saved.summary) {
                                    MoviePosterCard(movie: saved.summary)
                                }
                                .buttonStyle(.plain)
                                .posterZoomSource(id: saved.summary.imdbID)
                                .posterAppear()
                                .contextMenu { contextMenu(for: saved) }
                            }
                        }
                        .padding()
                    }
                }
                if let error = errorMessage {
                    HStack(spacing: 10) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.gold)
                            .frame(width: 36, height: 36)
                            .background(Theme.gold.opacity(0.12), in: Circle())
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cardStyle(cornerRadius: 14)
                    .padding()
                }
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
                    Text("Saved")
                        .font(.sectionTitle)
                        .foregroundStyle(Theme.textPrimary)
                }
            }
        }
        .refreshable {
            if auth.isSignedIn { await load() }
        }
        .environment(\.posterZoomNamespace, posterZoom)
        .navigationDestination(for: MovieSummary.self) { movie in
            MovieDetailView(imdbID: movie.imdbID)
                .posterZoomDestination(id: movie.imdbID)
        }
        .task {
            if auth.isSignedIn { await load() }
        }
    }

    private var sortBar: some View {
        HStack {
            Menu {
                Picker("Sort", selection: $sort) {
                    ForEach(SavedSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } label: {
                Label(sort.rawValue, systemImage: "arrow.up.arrow.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Theme.fill, in: Capsule())
            }
            Spacer()
            if selectedTab == .saved {
                Button {
                    withAnimation(.snappy) { hideWatched.toggle() }
                } label: {
                    Label(hideWatched ? "Unwatched" : "All", systemImage: hideWatched ? "eye.slash.fill" : "eye")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(hideWatched ? Theme.onAccent : Theme.textSecondary)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(hideWatched ? Theme.accent : Theme.fill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal)
        .padding(.top, 10)
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 14) {
            Image("MovieBuffIcon")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 96, height: 96)
                .opacity(0.85)
            Text(selectedTab == .saved ? "Your list is empty" : "Nothing watched yet")
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)
            Text(selectedTab == .saved
                 ? "Tap the bookmark on a movie to save it here."
                 : "Mark a movie as watched to track what you've seen.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 100)
    }

    @ViewBuilder
    private func contextMenu(for saved: SavedMovie) -> some View {
        if selectedTab == .saved {
            if watchedIDs.contains(saved.imdbID) {
                Button {
                    Task { await unmarkWatched(saved) }
                } label: {
                    Label("Remove from Watched", systemImage: "eye.slash")
                }
            } else {
                Button {
                    Task { await markWatched(saved) }
                } label: {
                    Label("Mark as Watched", systemImage: "eye")
                }
            }
            Button(role: .destructive) {
                Task { await removeFromSaved(saved) }
            } label: {
                Label("Remove from Watchlist", systemImage: "bookmark.slash")
            }
        } else {
            Button(role: .destructive) {
                Task { await unmarkWatched(saved) }
            } label: {
                Label("Remove from Watched", systemImage: "eye.slash")
            }
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        // Load each list independently so a failure in one doesn't blank the other
        // or leave a stuck error banner.
        async let savedResult = service.savedMovies()
        async let watchedResult = service.watchedMovies()

        var failures: [String] = []
        do {
            movies = try await savedResult
            SpotlightIndexer.update(with: movies)
        } catch { failures.append("watchlist") }
        do { watched = try await watchedResult } catch { failures.append("watched list") }

        errorMessage = failures.isEmpty
            ? nil
            : "Couldn't load your \(failures.joined(separator: " and ")). Pull to refresh."
    }

    private func markWatched(_ movie: SavedMovie) async {
        do {
            try await service.markWatched(
                SaveMovieRequest(
                    imdbID: movie.imdbID,
                    title: movie.title,
                    year: movie.year,
                    posterURL: movie.posterURL
                )
            )
            if !watched.contains(where: { $0.imdbID == movie.imdbID }) {
                watched.insert(movie, at: 0)
            }
        } catch {
            errorMessage = UserError.friendly(error)
        }
    }

    private func unmarkWatched(_ movie: SavedMovie) async {
        do {
            try await service.unmarkWatched(imdbID: movie.imdbID)
            watched.removeAll { $0.imdbID == movie.imdbID }
        } catch {
            errorMessage = UserError.friendly(error)
        }
    }

    private func removeFromSaved(_ movie: SavedMovie) async {
        do {
            try await service.unsave(imdbID: movie.imdbID)
            movies.removeAll { $0.imdbID == movie.imdbID }
        } catch {
            errorMessage = UserError.friendly(error)
        }
    }
}

/// Full-screen prompt shown when a feature is unavailable. Handles both cases:
/// - Guest → prompts sign-in (routes to `AuthView`).
/// - Signed-in free → presents the paywall.
struct PremiumUpsell: View {
    @Environment(AuthStore.self) private var auth
    @Environment(SubscriptionStore.self) private var subscriptions
    @State private var showingPaywall = false

    let title: String
    let message: String

    private var isGuest: Bool { auth.isGuest }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: isGuest ? "lock.fill" : "star.fill")
                .font(.system(size: 34))
                .foregroundStyle(Theme.accentGradient)
                .frame(width: 84, height: 84)
                .background(Theme.accent.opacity(0.12), in: Circle())
                .overlay(Circle().stroke(Theme.accent.opacity(0.3), lineWidth: 1))
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                if isGuest {
                    auth.exitGuestMode()
                } else {
                    showingPaywall = true
                }
            } label: {
                Text(isGuest ? "Sign In or Create Account" : "Start Premium")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        Theme.accentGradient,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .foregroundStyle(Theme.onAccent)
            }
            .buttonStyle(PressableButtonStyle())
            .padding(.horizontal, 32)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
        .padding(.bottom, 40)
        .sheet(isPresented: $showingPaywall) {
            PaywallView(reason: message)
                .environment(auth)
                .environment(subscriptions)
        }
    }
}

/// Back-compat alias so existing call sites keep compiling. Delete once every
/// call site has migrated to `PremiumUpsell`.
typealias GuestSignInPrompt = PremiumUpsell

struct MoviePosterCard: View {
    let movie: MovieSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CachedAsyncImage(url: movie.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(2/3, contentMode: .fill)
                case .empty:
                    ZStack {
                        Theme.surface
                        ProgressView().tint(Theme.textSecondary)
                    }.aspectRatio(2/3, contentMode: .fill)
                default:
                    // Missing/broken poster → branded stand-in, not a gray hole.
                    PosterPlaceholder(title: movie.title)
                        .aspectRatio(2/3, contentMode: .fill)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Theme.divider, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.22), radius: 5, y: 3)

            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title)
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                if let year = movie.year, !year.isEmpty {
                    Text(year)
                        .font(.caption2)
                        .foregroundStyle(Theme.gold.opacity(0.75))
                }
            }
        }
    }
}
