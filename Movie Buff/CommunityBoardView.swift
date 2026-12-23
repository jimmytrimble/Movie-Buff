import SwiftUI

// MARK: - Community board (forum)

/// Sort for the board feed. Likes only — there is deliberately no down-vote.
private enum BoardSort: String, CaseIterable, Identifiable {
    case newest
    case top
    var id: String { rawValue }
    var label: String { self == .newest ? "Newest" : "Top" }
    var icon: String { self == .newest ? "clock" : "heart.fill" }
}

/// Reddit-style board for a community: pinned + recent posts members can like,
/// comment on (with one level of replies), and (for moderators/owners) pin or remove.
struct CommunityBoardView: View {
    let community: CommunityDTO

    @State private var posts: [CommunityPostDTO] = []
    @State private var sort: BoardSort = .newest
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var errorMessage: String?
    @State private var showingComposer = false
    @State private var editTarget: CommunityPostDTO?

    private let service = CommunityService()

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()

            VStack(spacing: 0) {
                sortBar
                if posts.isEmpty {
                    Spacer()
                    if isLoading {
                        ProgressView().tint(Theme.textSecondary)
                    } else if let errorMessage {
                        RetryErrorView(message: errorMessage) { Task { await loadFirstPage() } }
                    } else {
                        EmptyStateView(
                            icon: "square.and.pencil",
                            title: "No posts yet",
                            message: "Kick off the board — share news, hot takes, or a watch recommendation.",
                            actionTitle: "Write the first post",
                            action: { showingComposer = true }
                        )
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(posts) { post in
                                NavigationLink(value: post) {
                                    CommunityPostCard(post: post)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { postMenu(for: post) }
                                .task {
                                    if post.id == posts.last?.id, sort == .newest, hasMore, !isLoadingMore {
                                        await loadMore()
                                    }
                                }
                            }
                            if isLoadingMore {
                                ProgressView().tint(Theme.textSecondary).padding(16)
                            }
                        }
                        .padding()
                    }
                    .refreshable { await loadFirstPage() }
                }
            }
        }
        .navigationTitle("Board")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingComposer = true } label: {
                    Image(systemName: "square.and.pencil")
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .sheet(isPresented: $showingComposer) {
            PostComposerSheet(communityName: community.name) { title, body, movie in
                await createPost(title: title, body: body, movie: movie)
            }
        }
        .sheet(item: $editTarget) { target in
            PostComposerSheet(communityName: community.name, editing: target) { title, body, _ in
                await editPost(target, title: title, body: body)
            }
        }
        .navigationDestination(for: CommunityPostDTO.self) { post in
            CommunityPostDetailView(community: community, post: post) { updated in
                applyUpdate(updated)
            } onDelete: { deletedID in
                posts.removeAll { $0.id == deletedID }
            }
        }
        .task(id: sort) { await loadFirstPage() }
    }

    /// Newest / Top toggle. Top ranks by likes — positivity only.
    private var sortBar: some View {
        HStack(spacing: 8) {
            ForEach(BoardSort.allCases) { option in
                Button {
                    guard sort != option else { return }
                    sort = option
                    Haptics.light()
                } label: {
                    Label(option.label, systemImage: option.icon)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(sort == option ? AnyShapeStyle(Theme.accentGradient)
                                                          : AnyShapeStyle(Theme.fill))
                        )
                        .foregroundStyle(sort == option ? Theme.onAccent : Theme.textPrimary)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    // MARK: Post actions

    @ViewBuilder
    private func postMenu(for post: CommunityPostDTO) -> some View {
        if post.isMine {
            Button {
                editTarget = post
            } label: {
                Label("Edit post", systemImage: "pencil")
            }
        }
        if post.canModerate {
            Button {
                Task { await togglePin(post) }
            } label: {
                Label(post.isPinned ? "Unpin" : "Pin to top",
                      systemImage: post.isPinned ? "pin.slash" : "pin")
            }
        }
        if post.isMine || post.canModerate {
            Button(role: .destructive) {
                Task { await deletePost(post) }
            } label: {
                Label("Delete post", systemImage: "trash")
            }
        }
        if !post.isMine {
            Button {
                Task { await report(post) }
            } label: {
                Label("Report", systemImage: "flag")
            }
        }
    }

    private func applyUpdate(_ updated: CommunityPostDTO) {
        if let index = posts.firstIndex(where: { $0.id == updated.id }) {
            posts[index] = updated
        }
    }

    private func loadFirstPage() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            posts = try await service.posts(community.id, sort: sort == .top ? "top" : nil)
            hasMore = sort == .newest && !posts.isEmpty
        } catch {
            errorMessage = UserError.friendly(error)
        }
    }

    private func loadMore() async {
        guard let last = posts.last(where: { !$0.isPinned }) ?? posts.last else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = try await service.posts(community.id, before: last.id)
            let existing = Set(posts.map(\.id))
            let fresh = next.filter { !existing.contains($0.id) }
            posts.append(contentsOf: fresh)
            if fresh.isEmpty { hasMore = false }
        } catch {
            hasMore = false
        }
    }

    private func createPost(title: String, body: String, movie: MovieSummary?) async {
        do {
            let post = try await service.createPost(community.id, title: title, body: body, movie: movie)
            posts.insert(post, at: posts.prefix(while: { $0.isPinned }).count)
            Haptics.success()
            Toasts.shared.show("Posted to \(community.name)", icon: "checkmark.circle.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func editPost(_ post: CommunityPostDTO, title: String, body: String) async {
        do {
            let updated = try await service.editPost(community.id, postID: post.id, title: title, body: body)
            applyUpdate(updated)
            Haptics.success()
            Toasts.shared.show("Post updated", icon: "checkmark.circle.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func togglePin(_ post: CommunityPostDTO) async {
        do {
            let updated = try await service.togglePin(community.id, postID: post.id)
            applyUpdate(updated)
            // Keep ordering honest: pinned first, then newest.
            posts.sort {
                if $0.isPinned != $1.isPinned { return $0.isPinned }
                return ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
            }
            Haptics.light()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func deletePost(_ post: CommunityPostDTO) async {
        do {
            try await service.deletePost(community.id, postID: post.id)
            posts.removeAll { $0.id == post.id }
            Haptics.warning()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func report(_ post: CommunityPostDTO) async {
        do {
            try await service.report(
                community.id,
                reason: "Board post \"\(post.title.prefix(80))\" (\(post.id.uuidString)) by \(post.authorName)",
                targetType: "post",
                targetUserID: post.authorID
            )
            Toasts.shared.show("Reported — thanks for the heads up", icon: "flag.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }
}

// MARK: - Author flair

/// Small Owner/Mod chip rendered beside author names on posts and comments.
struct AuthorFlair: View {
    let role: String?

    var body: some View {
        switch role {
        case "owner":
            Label("Owner", systemImage: "crown.fill")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 6).padding(.vertical, 2.5)
                .background(Theme.accentGradient, in: Capsule())
        case "moderator":
            Text("MOD")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(Theme.gold)
                .padding(.horizontal, 6).padding(.vertical, 2.5)
                .background(Theme.gold.opacity(0.14), in: Capsule())
                .overlay(Capsule().stroke(Theme.gold.opacity(0.4), lineWidth: 1))
        default:
            EmptyView()
        }
    }
}

// MARK: - Movie attachment chip

/// Compact movie card attached to a post: poster thumb + title/year.
struct MovieAttachmentChip: View {
    let movie: MovieSummary

    var body: some View {
        HStack(spacing: 10) {
            CachedAsyncImage(url: movie.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(2/3, contentMode: .fill)
                default:
                    PosterPlaceholder(title: movie.title)
                        .aspectRatio(2/3, contentMode: .fill)
                }
            }
            .frame(width: 34, height: 51)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let year = movie.year, !year.isEmpty {
                    Text(year).font(.caption2).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(8)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Theme.divider, lineWidth: 1)
        )
    }
}

// MARK: - Post card

/// One post in the board list: pin badge, title, body preview, attachment, social footer.
struct CommunityPostCard: View {
    let post: CommunityPostDTO

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if post.isPinned {
                Label("Pinned", systemImage: "pin.fill")
                    .font(.caption2.weight(.heavy))
                    .foregroundStyle(Theme.gold)
            }
            Text(post.title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.leading)
            if !post.body.isEmpty {
                Text(post.body)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            if let movie = post.attachedMovie {
                MovieAttachmentChip(movie: movie)
            }
            HStack(spacing: 8) {
                InitialAvatar(label: post.authorName, size: 20, singleInitial: true)
                Text(post.authorName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                AuthorFlair(role: post.authorRole)
                if let when = post.createdAt?.boardRelativeLabel {
                    Text(when).font(.caption2).foregroundStyle(Theme.textTertiary)
                }
                if post.editedAt != nil {
                    Text("(edited)").font(.caption2).foregroundStyle(Theme.textTertiary)
                }
                Spacer()
                Label("\(post.likeCount)", systemImage: post.likedByMe ? "heart.fill" : "heart")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(post.likedByMe ? Theme.gold : Theme.textSecondary)
                Label("\(post.commentCount)", systemImage: "bubble.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 14)
        .overlay(alignment: .topLeading) {
            if post.isPinned {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Theme.gold.opacity(0.35), lineWidth: 1)
            }
        }
    }
}

// MARK: - Composer (new + edit)

struct PostComposerSheet: View {
    let communityName: String
    /// When set, the sheet edits this post (title/body only — attachment stays).
    var editing: CommunityPostDTO? = nil
    let onSubmit: (String, String, MovieSummary?) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var body_ = ""
    @State private var attachedMovie: MovieSummary?
    @State private var isPosting = false
    @State private var showingMoviePicker = false
    @FocusState private var titleFocused: Bool

    private var isEditing: Bool { editing != nil }
    private var canPost: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3
            && !body_.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Title", text: $title, axis: .vertical)
                        .font(.headline)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1...3)
                        .padding(12)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .focused($titleFocused)

                    TextEditor(text: $body_)
                        .font(.subheadline)
                        .foregroundStyle(Theme.textPrimary)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 150)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .topLeading) {
                            if body_.isEmpty {
                                Text("What's happening in \(communityName)?")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.textTertiary)
                                    .padding(.top, 16)
                                    .padding(.leading, 13)
                                    .allowsHitTesting(false)
                            }
                        }

                    if !isEditing {
                        if let movie = attachedMovie {
                            HStack(spacing: 8) {
                                MovieAttachmentChip(movie: movie)
                                Button {
                                    withAnimation(.snappy(duration: 0.2)) { attachedMovie = nil }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(Theme.textTertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
                            Button {
                                showingMoviePicker = true
                            } label: {
                                Label("Attach a movie or show", systemImage: "film")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Theme.gold)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(Theme.gold.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer()
                }
                .padding()
            }
            .navigationTitle(isEditing ? "Edit post" : "New post")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        guard !isPosting else { return }
                        isPosting = true
                        Task {
                            await onSubmit(
                                title.trimmingCharacters(in: .whitespacesAndNewlines),
                                body_.trimmingCharacters(in: .whitespacesAndNewlines),
                                attachedMovie
                            )
                            isPosting = false
                            dismiss()
                        }
                    } label: {
                        if isPosting {
                            ProgressView().tint(Theme.accent)
                        } else {
                            Text(isEditing ? "Save" : "Post")
                                .bold()
                                .foregroundStyle(canPost ? Theme.accent : Theme.textTertiary)
                        }
                    }
                    .disabled(!canPost || isPosting)
                }
            }
            .sheet(isPresented: $showingMoviePicker) {
                BoardMoviePickerSheet { movie in
                    attachedMovie = movie
                }
            }
            .onAppear {
                if let editing, title.isEmpty, body_.isEmpty {
                    title = editing.title
                    body_ = editing.body
                }
                titleFocused = true
            }
        }
    }
}

/// Search-and-pick a movie to attach to a post.
struct BoardMoviePickerSheet: View {
    let onPick: (MovieSummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MovieSummary] = []
    @State private var isSearching = false

    private let service = MovieService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                if results.isEmpty {
                    if isSearching {
                        ProgressView().tint(Theme.textSecondary)
                    } else {
                        EmptyStateView(
                            icon: "film",
                            title: query.isEmpty ? "Attach a movie" : "No matches",
                            message: query.isEmpty
                                ? "Search for the movie or show your post is about."
                                : "Nothing found for \u{201C}\(query)\u{201D}."
                        )
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(results) { movie in
                                Button {
                                    onPick(movie)
                                    dismiss()
                                } label: {
                                    MovieAttachmentChip(movie: movie)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Attach a movie")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .pinnedSearchable(text: $query, prompt: "Search movies & shows")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
            }
            .task(id: query) { await search() }
        }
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
            let response = try await service.search(query: term)
            guard !Task.isCancelled else { return }
            results = response.movies
        } catch {
            results = []
        }
    }
}

// MARK: - Post detail (threaded comments)

struct CommunityPostDetailView: View {
    let community: CommunityDTO
    @State var post: CommunityPostDTO
    var onUpdate: (CommunityPostDTO) -> Void = { _ in }
    var onDelete: (UUID) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var comments: [CommunityPostCommentDTO] = []
    @State private var isLoading = false
    @State private var draft = ""
    @State private var isSending = false
    @State private var replyTarget: CommunityPostCommentDTO?
    @State private var showingEdit = false
    @State private var movieDetail: MovieSummary?
    @FocusState private var inputFocused: Bool

    private let service = CommunityService()

    /// Top-level comments in order. Replies whose root fell off the loaded page
    /// are promoted to top-level so nothing silently disappears.
    private var topLevel: [CommunityPostCommentDTO] {
        let ids = Set(comments.map(\.id))
        return comments.filter { $0.parentID == nil || !ids.contains($0.parentID!) }
    }

    private func replies(to comment: CommunityPostCommentDTO) -> [CommunityPostCommentDTO] {
        comments.filter { $0.parentID == comment.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    Divider().overlay(Theme.divider)
                    if isLoading && comments.isEmpty {
                        ProgressView().tint(Theme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                    } else if comments.isEmpty {
                        Text("No comments yet — start the conversation.")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(topLevel) { comment in
                                VStack(alignment: .leading, spacing: 10) {
                                    commentRow(comment)
                                    let children = replies(to: comment)
                                    if !children.isEmpty {
                                        VStack(alignment: .leading, spacing: 10) {
                                            ForEach(children) { reply in
                                                commentRow(reply)
                                            }
                                        }
                                        .padding(.leading, 14)
                                        .overlay(alignment: .leading) {
                                            Rectangle()
                                                .fill(Theme.divider)
                                                .frame(width: 2)
                                                .clipShape(Capsule())
                                        }
                                        .padding(.leading, 15)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            inputBar
        }
        .background(Theme.backgroundGradient.ignoresSafeArea())
        .navigationTitle("Post")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if post.isMine {
                        Button {
                            showingEdit = true
                        } label: {
                            Label("Edit post", systemImage: "pencil")
                        }
                    }
                    if post.canModerate {
                        Button {
                            Task { await togglePin() }
                        } label: {
                            Label(post.isPinned ? "Unpin" : "Pin to top",
                                  systemImage: post.isPinned ? "pin.slash" : "pin")
                        }
                    }
                    if post.isMine || post.canModerate {
                        Button(role: .destructive) {
                            Task { await deletePost() }
                        } label: {
                            Label("Delete post", systemImage: "trash")
                        }
                    }
                    if !post.isMine {
                        Button {
                            Task { await reportPost() }
                        } label: {
                            Label("Report", systemImage: "flag")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").foregroundStyle(Theme.accent)
                }
            }
        }
        .sheet(isPresented: $showingEdit) {
            PostComposerSheet(communityName: community.name, editing: post) { title, body, _ in
                await editPost(title: title, body: body)
            }
        }
        .sheet(item: $movieDetail) { movie in
            NavigationStack {
                MovieDetailView(imdbID: movie.imdbID)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { movieDetail = nil }
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    // This sheet's own stack: person filmography links by value.
                    .navigationDestination(for: MovieSummary.self) { linked in
                        MovieDetailView(imdbID: linked.imdbID)
                    }
            }
        }
        .task { await loadComments() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            if post.isPinned {
                Label("Pinned", systemImage: "pin.fill")
                    .font(.caption2.weight(.heavy))
                    .foregroundStyle(Theme.gold)
            }
            Text(post.title)
                .font(.title3.weight(.black))
                .foregroundStyle(Theme.textPrimary)
            HStack(spacing: 8) {
                InitialAvatar(label: post.authorName, size: 24, singleInitial: true)
                Text(post.authorName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                AuthorFlair(role: post.authorRole)
                if let when = post.createdAt?.boardRelativeLabel {
                    Text(when).font(.caption2).foregroundStyle(Theme.textTertiary)
                }
                if post.editedAt != nil {
                    Text("(edited)").font(.caption2).foregroundStyle(Theme.textTertiary)
                }
            }
            if !post.body.isEmpty {
                Text(post.body)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let movie = post.attachedMovie {
                Button {
                    movieDetail = movie
                } label: {
                    MovieAttachmentChip(movie: movie)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 16) {
                Button {
                    Task { await toggleLike() }
                } label: {
                    Label("\(post.likeCount)", systemImage: post.likedByMe ? "heart.fill" : "heart")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(post.likedByMe ? Theme.gold : Theme.textSecondary)
                }
                .buttonStyle(.plain)
                Label("\(comments.count)", systemImage: "bubble.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
            }
            .padding(.top, 2)
        }
    }

    private func commentRow(_ comment: CommunityPostCommentDTO) -> some View {
        HStack(alignment: .top, spacing: 10) {
            InitialAvatar(label: comment.authorName, size: 30, singleInitial: true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(comment.authorName)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    AuthorFlair(role: comment.authorRole)
                    if let when = comment.createdAt?.boardRelativeLabel {
                        Text(when).font(.caption2).foregroundStyle(Theme.textTertiary)
                    }
                }
                Text(comment.body)
                    .font(.footnote)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    Button {
                        Task { await toggleCommentLike(comment) }
                    } label: {
                        Label("\(comment.likeCount)", systemImage: comment.likedByMe ? "heart.fill" : "heart")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(comment.likedByMe ? Theme.gold : Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    Button {
                        replyTarget = comment
                        inputFocused = true
                    } label: {
                        Text("Reply")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 1)
            }
            Spacer(minLength: 0)
        }
        .contextMenu {
            if comment.canDelete {
                Button(role: .destructive) {
                    Task { await deleteComment(comment) }
                } label: {
                    Label("Delete comment", systemImage: "trash")
                }
            }
        }
    }

    private var inputBar: some View {
        VStack(spacing: 0) {
            if let replyTarget {
                HStack(spacing: 8) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.gold)
                    Text("Replying to \(replyTarget.authorName)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        self.replyTarget = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(Theme.surface)
            }
            HStack(spacing: 10) {
                TextField(replyTarget == nil ? "Add a comment…" : "Write a reply…",
                          text: $draft, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(1...4)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
                    .focused($inputFocused)
                Button {
                    Task { await sendComment() }
                } label: {
                    ZStack {
                        Circle().fill(Theme.accentGradient).frame(width: 36, height: 36)
                        if isSending {
                            ProgressView().tint(Theme.onAccent)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Theme.onAccent)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(isSending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(Theme.background)
        }
    }

    // MARK: Actions

    private func loadComments() async {
        isLoading = true
        defer { isLoading = false }
        do {
            comments = try await service.postComments(community.id, postID: post.id)
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func sendComment() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isSending = true
        defer { isSending = false }
        do {
            let comment = try await service.addPostComment(
                community.id, postID: post.id, body: text, parentID: replyTarget?.id
            )
            // Keep replies grouped under their thread; top-level goes to the end.
            if let parentID = comment.parentID,
               let anchor = comments.lastIndex(where: { $0.parentID == parentID || $0.id == parentID }) {
                comments.insert(comment, at: anchor + 1)
            } else {
                comments.append(comment)
            }
            draft = ""
            replyTarget = nil
            Haptics.light()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func deleteComment(_ comment: CommunityPostCommentDTO) async {
        do {
            try await service.deletePostComment(community.id, postID: post.id, commentID: comment.id)
            comments.removeAll { $0.id == comment.id || $0.parentID == comment.id }
            Haptics.warning()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func toggleCommentLike(_ comment: CommunityPostCommentDTO) async {
        do {
            let updated = try await service.toggleCommentLike(
                community.id, postID: post.id, commentID: comment.id
            )
            if let index = comments.firstIndex(where: { $0.id == updated.id }) {
                comments[index] = updated
            }
            Haptics.light()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func toggleLike() async {
        do {
            let updated = try await service.toggleLike(community.id, postID: post.id)
            post = updated
            onUpdate(updated)
            Haptics.light()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func togglePin() async {
        do {
            let updated = try await service.togglePin(community.id, postID: post.id)
            post = updated
            onUpdate(updated)
            Haptics.light()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func editPost(title: String, body: String) async {
        do {
            let updated = try await service.editPost(community.id, postID: post.id, title: title, body: body)
            post = updated
            onUpdate(updated)
            Haptics.success()
            Toasts.shared.show("Post updated", icon: "checkmark.circle.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func deletePost() async {
        do {
            try await service.deletePost(community.id, postID: post.id)
            onDelete(post.id)
            Haptics.warning()
            dismiss()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func reportPost() async {
        do {
            try await service.report(
                community.id,
                reason: "Board post \"\(post.title.prefix(80))\" (\(post.id.uuidString)) by \(post.authorName)",
                targetType: "post",
                targetUserID: post.authorID
            )
            Toasts.shared.show("Reported — thanks for the heads up", icon: "flag.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }
}

// MARK: - Members & moderators

/// Members list with roles. The owner can promote members to moderator (and back);
/// owners and moderators can remove members from the community.
struct CommunityMembersView: View {
    let community: CommunityDTO

    @Environment(AuthStore.self) private var auth
    @State private var members: [CommunityMemberDTO] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var banTarget: CommunityMemberDTO?

    private let service = CommunityService()

    /// The caller manages roles: community owner or app admin.
    private var canManageRoles: Bool {
        community.myRole == "owner" || auth.user?.isAdmin == true
    }
    /// The caller can remove members: owner or moderator.
    private var canBan: Bool {
        canManageRoles || community.myRole == "moderator"
    }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()

            if members.isEmpty {
                if isLoading {
                    ProgressView().tint(Theme.textSecondary)
                } else if let errorMessage {
                    RetryErrorView(message: errorMessage) { Task { await load() } }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(members) { member in
                            memberRow(member)
                        }
                    }
                    .padding()
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle("Members")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .confirmationDialog(
            "Remove \(banTarget?.displayName ?? "this member") from \(community.name)?",
            isPresented: Binding(get: { banTarget != nil }, set: { if !$0 { banTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove from community", role: .destructive) {
                if let target = banTarget { Task { await ban(target) } }
            }
            Button("Cancel", role: .cancel) { banTarget = nil }
        }
        .task { await load() }
    }

    private func memberRow(_ member: CommunityMemberDTO) -> some View {
        HStack(spacing: 12) {
            RingedAvatar(imageData: member.avatarImageData, label: member.displayName, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(member.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                if let name = member.name, !name.isEmpty {
                    Text(name).font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            roleBadge(member.role)
            if member.userID != auth.user?.id, member.role != "owner", canBan || canManageRoles {
                Menu {
                    if canManageRoles {
                        if member.role == "moderator" {
                            Button {
                                Task { await setRole(member, role: "member") }
                            } label: {
                                Label("Remove moderator", systemImage: "person.badge.minus")
                            }
                        } else {
                            Button {
                                Task { await setRole(member, role: "moderator") }
                            } label: {
                                Label("Make moderator", systemImage: "person.badge.shield.checkmark")
                            }
                        }
                    }
                    if canBan {
                        Button(role: .destructive) {
                            banTarget = member
                        } label: {
                            Label("Remove from community", systemImage: "person.fill.xmark")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(6)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .cardStyle(cornerRadius: 14)
    }

    @ViewBuilder
    private func roleBadge(_ role: String) -> some View {
        switch role {
        case "owner":
            Label("Owner", systemImage: "crown.fill")
                .font(.caption2.weight(.heavy))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Theme.accentGradient, in: Capsule())
        case "moderator":
            Text("Mod")
                .font(.caption2.weight(.heavy))
                .foregroundStyle(Theme.gold)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Theme.gold.opacity(0.14), in: Capsule())
                .overlay(Capsule().stroke(Theme.gold.opacity(0.4), lineWidth: 1))
        default:
            EmptyView()
        }
    }

    // MARK: Actions

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            members = try await service.members(community.id)
        } catch {
            errorMessage = UserError.friendly(error)
        }
    }

    private func setRole(_ member: CommunityMemberDTO, role: String) async {
        do {
            let updated = try await service.updateMemberRole(community.id, userID: member.userID, role: role)
            if let index = members.firstIndex(where: { $0.userID == member.userID }) {
                members[index] = updated
            }
            Haptics.success()
            Toasts.shared.show(
                role == "moderator"
                    ? "\(member.displayName) is now a moderator"
                    : "\(member.displayName) is no longer a moderator",
                icon: "person.badge.shield.checkmark"
            )
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func ban(_ member: CommunityMemberDTO) async {
        banTarget = nil
        do {
            try await service.banMember(community.id, userID: member.userID)
            members.removeAll { $0.userID == member.userID }
            Haptics.warning()
            Toasts.shared.show("\(member.displayName) was removed", icon: "person.fill.xmark")
        } catch {
            Toasts.shared.showError(error)
        }
    }
}

// MARK: - Helpers

extension Date {
    /// Compact "2h ago"-style label for board posts and comments.
    var boardRelativeLabel: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: self, relativeTo: Date())
    }
}
