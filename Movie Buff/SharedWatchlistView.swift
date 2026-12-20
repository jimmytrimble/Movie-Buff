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
    @State private var listStatus = "none"      // "none" | "pending" | "declined" | "accepted"
    @State private var requestedByMe = false
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var isWorking = false
    @State private var showingAdd = false

    private let friendService = FriendService()

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            Group {
                if isLoading {
                    ScrollView { ListRowSkeleton(rows: 6).padding() }
                } else if loadFailed {
                    // Never guess a state on a failed load — a populated list
                    // must not masquerade as "start a list?".
                    retryState
                } else if listStatus == "accepted" {
                    if items.isEmpty { emptyState } else { list }
                } else if listStatus == "pending" {
                    if requestedByMe { waitingState } else { inviteReceivedState }
                } else if listStatus == "declined", requestedByMe {
                    declinedState
                } else {
                    startState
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
            // Adding only makes sense once both sides have agreed to the list.
            if listStatus == "accepted" {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingAdd = true
                    } label: {
                        Image(systemName: "plus.circle.fill").foregroundStyle(Theme.gold)
                    }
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

    // MARK: Invite flow states

    /// No list yet — offer to send an invite. Nothing exists until the friend accepts.
    private var startState: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.badge.person.crop")
                .font(.system(size: 52)).foregroundStyle(Theme.gold)
            Text("Start a shared list with \(friendName)?")
                .font(.headline).foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
            Text("\(friendName) gets a request first — the list only starts once they accept, so nobody ends up with lists they didn't ask for.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 36)
            Button {
                Task { await sendInvite() }
            } label: {
                Group {
                    if isWorking {
                        ProgressView().tint(Theme.onAccent)
                    } else {
                        Label("Send Invite", systemImage: "paperplane.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 11)
                .background(Theme.accentGradient, in: Capsule())
                .foregroundStyle(Theme.onAccent)
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    /// Invite sent — waiting on the friend, with a way to take it back.
    private var waitingState: some View {
        VStack(spacing: 14) {
            Image(systemName: "paperplane.circle.fill")
                .font(.system(size: 52)).foregroundStyle(Theme.gold)
                .symbolRenderingMode(.hierarchical)
            Text("Invite sent")
                .font(.headline).foregroundStyle(Theme.textPrimary)
            Text("\(friendName) got a notification about your shared list. As soon as they accept, you can both start adding movies here.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 36)
            Button {
                Task { await respond(accept: false) }   // requester + accept:false = withdraw
            } label: {
                if isWorking {
                    ProgressView().tint(Theme.textSecondary)
                } else {
                    Text("Cancel Invite")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Theme.fill, in: Capsule())
                }
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    /// They passed — no re-invite button, so declines actually stick.
    private var declinedState: some View {
        VStack(spacing: 14) {
            Image(systemName: "moon.zzz.fill")
                .font(.system(size: 52)).foregroundStyle(Theme.textTertiary)
            Text("\(friendName) passed for now")
                .font(.headline).foregroundStyle(Theme.textPrimary)
            Text("No shared list this time. If they change their mind, they can start one from their side any time.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 36)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    /// Load failed — offer retry instead of guessing a state.
    private var retryState: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 52)).foregroundStyle(Theme.textTertiary)
            Text("Couldn't load Our List")
                .font(.headline).foregroundStyle(Theme.textPrimary)
            Text("Check your connection and try again — your list is safe.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 36)
            Button {
                Task {
                    isLoading = true
                    await load()
                }
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Theme.surface, in: Capsule())
                    .foregroundStyle(Theme.textPrimary)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    /// The friend asked — accept or pass.
    private var inviteReceivedState: some View {
        VStack(spacing: 14) {
            Image(systemName: "envelope.open.fill")
                .font(.system(size: 52)).foregroundStyle(Theme.gold)
                .symbolRenderingMode(.hierarchical)
            Text("\(friendName) wants to start a shared list")
                .font(.headline).foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
            Text("A watchlist you both add to — they get a nudge when you add something, and you when they do.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 36)
            HStack(spacing: 12) {
                Button {
                    Task { await respond(accept: false) }
                } label: {
                    Text("No Thanks")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .background(Theme.surface, in: Capsule())
                        .foregroundStyle(Theme.textPrimary)
                }
                .buttonStyle(.plain)
                Button {
                    Task { await respond(accept: true) }
                } label: {
                    Group {
                        if isWorking {
                            ProgressView().tint(Theme.onAccent)
                        } else {
                            Label("Accept", systemImage: "checkmark")
                                .font(.subheadline.weight(.bold))
                        }
                    }
                    .padding(.horizontal, 22).padding(.vertical, 11)
                    .background(Theme.accentGradient, in: Capsule())
                    .foregroundStyle(Theme.onAccent)
                }
                .buttonStyle(.plain)
            }
            .disabled(isWorking)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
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
            apply(try await friendService.sharedList(with: friendID))
            loadFailed = false
        } catch {
            loadFailed = true
            Toasts.shared.showError(error)
        }
        isLoading = false
    }

    private func apply(_ state: SharedListStateDTO) {
        listStatus = state.status
        requestedByMe = state.requestedByMe
        items = state.items
    }

    private func sendInvite() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let state = try await friendService.requestSharedList(with: friendID)
            apply(state)
            Haptics.light()
            // Only claim an invite went out when one actually did — the server
            // may instead report an existing invite, or flip straight to
            // accepted when both sides have asked.
            if state.status == "pending", state.requestedByMe {
                Toasts.shared.show("Invite sent to \(friendName).", icon: "paperplane")
            } else if state.status == "accepted" {
                Toasts.shared.show("You and \(friendName) now share a list 🎬", icon: "rectangle.stack.badge.person.crop")
            }
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func respond(accept: Bool) async {
        isWorking = true
        defer { isWorking = false }
        do {
            apply(try await friendService.respondSharedList(with: friendID, accept: accept))
            if accept {
                Haptics.success()
                Toasts.shared.show("You and \(friendName) now share a list 🎬", icon: "rectangle.stack.badge.person.crop")
            }
        } catch {
            Toasts.shared.showError(error)
        }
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
