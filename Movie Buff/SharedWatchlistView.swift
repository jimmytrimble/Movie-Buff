import SwiftUI

/// Navigation value for pushing the shared watchlist from a friend's profile.
nonisolated struct SharedListRoute: Hashable {
    let friendID: UUID
    let friendName: String
}

/// "Our List" — a watchlist shared between the current user and one friend.
/// Either person can add or remove; additions ping the other side with a push.
struct SharedWatchlistView: View {
    let friendID: UUID
    let friendName: String

    @Environment(AuthStore.self) private var auth

    @State private var items: [SharedListItemDTO] = []
    @State private var isLoading = true
    @State private var showingAdd = false

    private let friendService = FriendService()

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            Group {
                if isLoading {
                    ScrollView { ListRowSkeleton(rows: 6).padding() }
                } else if items.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
        }
        .navigationTitle("Our List")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus.circle.fill").foregroundStyle(Theme.gold)
                }
            }
        }
        .sheet(isPresented: $showingAdd) {
            SharedWatchlistAddSheet(existingIDs: Set(items.map(\.imdbID))) { movie in
                await add(movie)
            }
        }
        .navigationDestination(for: SharedListItemDTO.self) { item in
            MovieDetailView(imdbID: item.imdbID)
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.badge.person.crop")
                .font(.system(size: 52)).foregroundStyle(Theme.textTertiary)
            Text("Movies for you & \(friendName)")
                .font(.headline).foregroundStyle(Theme.textPrimary)
            Text("Add anything either of you wants to watch together. You'll both see the same list, and \(friendName) gets a nudge when you add something.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 36)
            Button {
                showingAdd = true
            } label: {
                Label("Add the first movie", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Theme.gold, in: Capsule())
                    .foregroundStyle(Theme.onAccent)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(items) { item in
                    NavigationLink(value: item) {
                        row(item)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            Task { await remove(item) }
                        } label: {
                            Label("Remove from Our List", systemImage: "trash")
                        }
                    }
                }
            }
            .padding()
        }
    }

    private func row(_ item: SharedListItemDTO) -> some View {
        HStack(spacing: 12) {
            CachedAsyncImage(url: item.posterURL.flatMap(URL.init)) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Theme.surface.overlay {
                        Image(systemName: "film").foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            .frame(width: 52, height: 78)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                if let year = item.year, !year.isEmpty {
                    Text(year).font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Text(item.addedByID == auth.user?.id ? "Added by you" : "Added by \(item.addedByName)")
                    .font(.caption2).foregroundStyle(Theme.textTertiary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(10)
        .cardStyle(cornerRadius: 14)
    }

    private func load() async {
        do {
            items = try await friendService.sharedList(with: friendID)
        } catch {
            Toasts.shared.showError(error)
        }
        isLoading = false
    }

    private func add(_ movie: MovieSummary) async {
        do {
            let item = try await friendService.addToSharedList(
                with: friendID,
                request: AddSharedListItemRequest(
                    imdbID: movie.imdbID,
                    title: movie.title,
                    year: movie.year,
                    posterURL: movie.poster == "N/A" ? nil : movie.poster
                )
            )
            if !items.contains(where: { $0.imdbID == item.imdbID }) {
                withAnimation { items.insert(item, at: 0) }
            }
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func remove(_ item: SharedListItemDTO) async {
        do {
            try await friendService.removeFromSharedList(with: friendID, imdbID: item.imdbID)
            withAnimation { items.removeAll { $0.id == item.id } }
        } catch {
            Toasts.shared.showError(error)
        }
    }
}

/// Search sheet for adding a movie to the shared list.
private struct SharedWatchlistAddSheet: View {
    let existingIDs: Set<String>
    let onAdd: (MovieSummary) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MovieSummary] = []
    @State private var isSearching = false
    @State private var addedIDs: Set<String> = []
    @FocusState private var searchFocused: Bool

    private let movieService = MovieService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                VStack(spacing: 0) {
                    searchField
                    if isSearching {
                        ScrollView { ListRowSkeleton(rows: 4).padding() }
                    } else if results.isEmpty, !query.isEmpty {
                        Text("No results for “\(query)”")
                            .font(.footnote).foregroundStyle(Theme.textSecondary)
                            .padding(.top, 40)
                        Spacer()
                    } else {
                        resultsList
                    }
                }
            }
            .navigationTitle("Add to Our List")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.foregroundStyle(Theme.accent)
                }
            }
        }
        .onAppear { searchFocused = true }
        .task(id: query) {
            // Debounce keystrokes before hitting search.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await search()
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.textTertiary)
            TextField("Search movies & shows", text: $query)
                .focused($searchFocused)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .foregroundStyle(Theme.textPrimary)
                .submitLabel(.search)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .padding()
    }

    private var resultsList: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(results) { movie in
                    HStack(spacing: 12) {
                        CachedAsyncImage(url: movie.posterURL) { phase in
                            if let image = phase.image {
                                image.resizable().aspectRatio(contentMode: .fill)
                            } else {
                                Theme.surface.overlay {
                                    Image(systemName: "film").foregroundStyle(Theme.textTertiary)
                                }
                            }
                        }
                        .frame(width: 44, height: 66)
                        .clipShape(RoundedRectangle(cornerRadius: 7))

                        VStack(alignment: .leading, spacing: 3) {
                            Text(movie.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(2)
                            if let year = movie.year {
                                Text(year).font(.caption).foregroundStyle(Theme.textSecondary)
                            }
                        }
                        Spacer()

                        if existingIDs.contains(movie.imdbID) || addedIDs.contains(movie.imdbID) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3).foregroundStyle(Theme.gold)
                        } else {
                            Button {
                                addedIDs.insert(movie.imdbID)
                                Task { await onAdd(movie) }
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3).foregroundStyle(Theme.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                    .cardStyle(cornerRadius: 12)
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    private func search() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            results = []
            return
        }
        isSearching = true
        defer { isSearching = false }
        do {
            let response = try await movieService.search(query: trimmed)
            results = response.search ?? []
        } catch {
            // Quietly keep the previous results; search retries on the next keystroke.
        }
    }
}
