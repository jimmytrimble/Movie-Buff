import SwiftUI

enum Theme {
    static let background = Color(red: 0.03, green: 0.03, blue: 0.03)
    static let surface = Color(red: 0.11, green: 0.10, blue: 0.10)
    static let gold = Color(red: 0.94, green: 0.72, blue: 0.10)
    static let goldSoft = Color(red: 0.78, green: 0.58, blue: 0.08)
    static let accent = gold

    static let backgroundGradient = LinearGradient(
        colors: [
            Color(red: 0.06, green: 0.05, blue: 0.05),
            Color(red: 0.02, green: 0.02, blue: 0.02)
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

struct HomeView: View {
    @Environment(AuthStore.self) private var auth
    @State private var notifications = NotificationsStore()
    @State private var browseFeed = BrowseFeedStore()

    var body: some View {
        TabView {
            NavigationStack { BrowseView() }
                .tabItem { Label("Browse", systemImage: "film.circle") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
            NavigationStack {
                if auth.isPremium {
                    ReelsView()
                } else {
                    ZStack {
                        Theme.backgroundGradient.ignoresSafeArea()
                        ScrollView {
                            PremiumUpsell(
                                title: auth.isGuest ? "Sign in to watch Reels" : "Premium unlocks Reels",
                                message: "Swipe through trailers picked for your taste."
                            )
                        }
                    }
                }
            }
                .tabItem { Label("Reels", systemImage: "play.house") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
            NavigationStack { SavedView() }
                .tabItem { Label("Saved", systemImage: "bookmark.fill") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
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
            NavigationStack { FriendsView() }
                .tabItem { Label("Friends", systemImage: "person.2.fill") }
                .toolbarBackground(Theme.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .badge(notifications.incomingRequestCount)
        }
        .tint(Theme.accent)
        .environment(notifications)
        .environment(browseFeed)
        .task {
            if auth.isPremium { await notifications.refresh() }
        }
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
            errorMessage = error.localizedDescription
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
            errorMessage = error.localizedDescription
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

    func loadCategoriesIfNeeded() async {
        guard categories.isEmpty else { return }
        do {
            categories = try await service.categories()
        } catch {
            // Categories are optional — fall back to just "All".
        }
    }
}

struct BrowseView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(BrowseFeedStore.self) private var browseFeed

    enum SearchScope: String, CaseIterable, Identifiable {
        case movies
        case people
        var id: String { rawValue }
        var label: String { self == .movies ? "Movies" : "People" }
    }

    @State private var showingProfile = false
    @State private var searchResults: [MovieSummary] = []
    @State private var peopleResults: [PersonSummary] = []
    @State private var selectedCategory: String? = nil
    @State private var searchQuery = ""
    @State private var searchScope: SearchScope = .movies

    @State private var isSearching = false
    @State private var searchError: String?
    /// Recent search terms, newest first, persisted across launches (newline-separated).
    @AppStorage("recentMovieSearches") private var recentSearchesRaw = ""

    private let service = MovieService()
    private let peopleService = PeopleService()
    private let columns = [GridItem(.flexible(), spacing: 14),
                           GridItem(.flexible(), spacing: 14)]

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
                        heroBanner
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
        .toolbarColorScheme(.dark, for: .navigationBar)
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
            ToolbarItem(placement: .principal) {
                Image("MovieBuffClear")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 100)
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    showingProfile = true
                } label: {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .sheet(isPresented: $showingProfile) {
            ProfileView().environment(auth)
        }
        .navigationDestination(for: MovieSummary.self) { movie in
            MovieDetailView(imdbID: movie.imdbID)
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

    private var heroBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("NOW SHOWING")
                .font(.marqueeLabel)
                .foregroundStyle(Theme.gold)
                .tracking(4)
            Text("Discover your next favorite")
                .font(.system(.title2, design: .default).weight(.black))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.top, 8)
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
                .background(.white.opacity(0.08), in: Circle())
        }
    }

    private var sectionHeader: some View {
        HStack {
            Text(sectionTitle)
                .font(.sectionTitle)
                .foregroundStyle(.white)
            if isSearching || (isLoadingBrowse && browseMovies.isEmpty) {
                ProgressView().tint(.white.opacity(0.6)).scaleEffect(0.8)
            }
            Spacer()
            let count = isSearchingMode && searchScope == .people ? peopleResults.count : displayedMovies.count
            if count > 0 {
                Text("\(count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.08), in: Capsule())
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
                ForEach(browseFeed.sections) { section in
                    FeedCarousel(section: section)
                }
            }
        }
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
            LazyVStack(spacing: 10) {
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
        VStack(spacing: 12) {
            ProgressView().tint(Theme.accent)
            Text("Loading movies…")
                .foregroundStyle(.white.opacity(0.5))
                .font(.footnote)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private var feedLoadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(0..<3, id: \.self) { _ in
                PosterCarouselSkeleton()
            }
        }
    }

    private func emptyResults(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "list.and.film")
                .font(.system(size: 56))
                .foregroundStyle(.white.opacity(0.3))
            Text(message)
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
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
                searchError = error.localizedDescription
            }
        } catch {
            searchError = error.localizedDescription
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
                    Capsule().fill(isSelected ? Theme.accent : Color.white.opacity(0.08))
                )
                .foregroundStyle(isSelected ? .black : .white)
                .overlay(
                    Capsule().stroke(
                        isSelected ? Color.clear : Color.white.opacity(0.15),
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(section.title)
                .font(.sectionTitle)
                .foregroundStyle(.white)
                .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(section.items) { item in
                        NavigationLink(value: item.summary) {
                            FeedCard(item: item)
                        }
                        .buttonStyle(.plain)
                        .posterAppear()
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

/// A single poster in a feed carousel, with an optional anonymous friend-activity caption.
private struct FeedCard: View {
    let item: FeedItem
    private let width: CGFloat = 120

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MoviePosterCard(movie: item.summary)
            if let caption = friendCaption {
                Label(caption, systemImage: "person.2.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.gold)
                    .lineLimit(1)
            }
        }
        .frame(width: width)
    }

    private var friendCaption: String? {
        var parts: [String] = []
        if let saved = item.friendsSaved, saved > 0 {
            parts.append("\(saved) saved")
        }
        if let watched = item.friendsWatched, watched > 0 {
            parts.append("\(watched) watched")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct SavedView: View {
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
                if !auth.isPremium {
                    PremiumUpsell(
                        title: auth.isGuest ? "Sign in to save movies" : "Premium unlocks Saved",
                        message: auth.isGuest
                            ? "Your saved list stays with your account so it's there whenever you sign in."
                            : "Keep every movie you want to watch in one place, in sync across your devices."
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
                                .posterAppear()
                                .contextMenu { contextMenu(for: saved) }
                            }
                        }
                        .padding()
                    }
                }
                if let error = errorMessage {
                    Text(error).foregroundStyle(.red).padding()
                }
            }
        }
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Image("MovieBuffIcon")
                        .resizable()
                        .scaledToFit()
                        .frame(height: 22)
                    Text("Saved")
                        .font(.sectionTitle)
                        .foregroundStyle(.white)
                }
            }
        }
        .refreshable {
            if auth.isPremium { await load() }
        }
        .navigationDestination(for: MovieSummary.self) { movie in
            MovieDetailView(imdbID: movie.imdbID)
        }
        .task {
            if auth.isPremium { await load() }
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
                    .background(.white.opacity(0.08), in: Capsule())
            }
            Spacer()
            if selectedTab == .saved {
                Button {
                    withAnimation(.snappy) { hideWatched.toggle() }
                } label: {
                    Label(hideWatched ? "Unwatched" : "All", systemImage: hideWatched ? "eye.slash.fill" : "eye")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(hideWatched ? .black : .white.opacity(0.7))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(hideWatched ? Theme.accent : .white.opacity(0.08), in: Capsule())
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
                .foregroundStyle(.white)
            Text(selectedTab == .saved
                 ? "Tap the bookmark on a movie to save it here."
                 : "Mark a movie as watched to track what you've seen.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.55))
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
        do { movies = try await savedResult } catch { failures.append("watchlist") }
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
            errorMessage = error.localizedDescription
        }
    }

    private func unmarkWatched(_ movie: SavedMovie) async {
        do {
            try await service.unmarkWatched(imdbID: movie.imdbID)
            watched.removeAll { $0.imdbID == movie.imdbID }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeFromSaved(_ movie: SavedMovie) async {
        do {
            try await service.unsave(imdbID: movie.imdbID)
            movies.removeAll { $0.imdbID == movie.imdbID }
        } catch {
            errorMessage = error.localizedDescription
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
            Image(systemName: isGuest ? "lock.circle.fill" : "star.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(Theme.gold)
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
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
                    .padding(.vertical, 12)
                    .background(
                        LinearGradient(colors: [Theme.gold, Theme.goldSoft],
                                       startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                    .foregroundStyle(.black)
            }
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
            AsyncImage(url: movie.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(2/3, contentMode: .fill)
                case .failure:
                    ZStack {
                        Theme.surface
                        Image(systemName: "film")
                            .font(.title)
                            .foregroundStyle(.white.opacity(0.4))
                    }.aspectRatio(2/3, contentMode: .fill)
                case .empty:
                    ZStack {
                        Theme.surface
                        ProgressView().tint(.white.opacity(0.5))
                    }.aspectRatio(2/3, contentMode: .fill)
                @unknown default:
                    Theme.surface.aspectRatio(2/3, contentMode: .fill)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(.white.opacity(0.06), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.4), radius: 6, y: 3)

            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title)
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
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
