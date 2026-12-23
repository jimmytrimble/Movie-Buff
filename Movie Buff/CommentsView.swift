import SwiftUI

struct CommentsView: View {
    let imdbID: String
    let movieTitle: String
    /// Series get episode-gated, spoiler-safe discussion (progress marker + tags).
    var isSeries: Bool = false

    @Environment(\.dismiss) private var dismiss
    @State private var comments: [CommentDTO] = []
    @State private var filter: CommentFilter = .all
    @State private var draft: String = ""
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var isPosting = false
    @State private var hasMore = true
    @State private var errorMessage: String?
    @FocusState private var isInputFocused: Bool

    // Reply state
    @State private var replyingTo: CommentDTO?
    // Expanded reply threads: parentID → replies
    @State private var expandedReplies: [UUID: [CommentDTO]] = [:]
    @State private var loadingReplies: Set<UUID> = []
    // Report sheet
    @State private var reportingComment: CommentDTO?
    // Spoiler state
    @State private var draftIsSpoiler: Bool = false
    @State private var revealedSpoilers: Set<UUID> = []
    // Episode gating (series only)
    @State private var myProgress = WatchProgressDTO(season: nil, episode: nil)
    @State private var showingProgressSheet = false
    @State private var draftTagsEpisode = false

    private let service = CommentService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                VStack(spacing: 0) {
                    filterBar
                    content
                    if let replyingTo { replyContextBar(replyingTo) }
                    inputBar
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
                    VStack(spacing: 2) {
                        Text("Comments")
                            .font(.sectionTitle)
                            .foregroundStyle(Theme.textPrimary)
                        Text(movieTitle)
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
            }
            .task { await reload() }
            .task(id: filter) { await reload() }
            .sheet(item: $reportingComment) { comment in
                ReportSheet(comment: comment) { reason in
                    Task { await report(comment, reason: reason) }
                }
                #if os(iOS)
                .presentationDetents([.medium])
                #endif
            }
            .sheet(isPresented: $showingProgressSheet) {
                WatchProgressSheet(showTitle: movieTitle, progress: myProgress) { updated in
                    Task { await saveProgress(updated) }
                }
                #if os(iOS)
                .presentationDetents([.height(380)])
                #endif
            }
        }
    }

    // MARK: - Episode gating

    /// Non-nil when this comment should sit behind an episode gate for the current
    /// reader: it's tagged beyond their progress (or they have no progress set).
    private func episodeGate(for comment: CommentDTO) -> String? {
        guard isSeries, !comment.isMine,
              let season = comment.season, let episode = comment.episode,
              !revealedSpoilers.contains(comment.id),
              myProgress.isBehind(season: season, episode: episode)
        else { return nil }
        return "S\(season) · E\(episode) — ahead of you"
    }

    private func saveProgress(_ updated: WatchProgressDTO) async {
        do {
            if let season = updated.season, let episode = updated.episode {
                myProgress = try await service.setProgress(imdbID: imdbID, season: season, episode: episode)
                Toasts.shared.show("Caught up through S\(season) · E\(episode). Anything beyond stays hidden.",
                                   icon: "eye.slash")
            } else {
                try await service.clearProgress(imdbID: imdbID)
                myProgress = WatchProgressDTO(season: nil, episode: nil)
            }
        } catch {
            Toasts.shared.showError(error)
        }
    }

    // MARK: - Filter bar

    private var filterBar: some View {
        HStack(spacing: 8) {
            filterPill(label: "All", value: .all)
            filterPill(label: "Friends", value: .friends)
            Spacer()
            if isSeries {
                Button { showingProgressSheet = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "eye.slash").font(.caption)
                        Text(myProgress.label.map { "I'm on \($0)" } ?? "Set my episode")
                            .font(.footnote.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Theme.fill))
                    .foregroundStyle(Theme.gold)
                    .overlay(Capsule().stroke(Theme.gold.opacity(0.4), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private func filterPill(label: String, value: CommentFilter) -> some View {
        Button {
            if filter != value { filter = value }
        } label: {
            Text(label)
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(filter == value ? Theme.accent : Color.white.opacity(0.08))
                )
                .foregroundStyle(filter == value ? .black : .white)
                .overlay(
                    Capsule().stroke(
                        filter == value ? Color.clear : Color.white.opacity(0.15),
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - List

    @ViewBuilder
    private var content: some View {
        if isLoading && comments.isEmpty {
            Spacer()
            ProgressView().tint(Theme.accent)
            Spacer()
        } else if comments.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(comments) { comment in
                        commentThread(for: comment)
                            .task {
                                if comment.id == comments.last?.id, hasMore, !isLoadingMore {
                                    await loadMore()
                                }
                            }
                    }
                    if isLoadingMore {
                        ProgressView().tint(Theme.accent).padding(12)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 12)
            }
            .refreshable { await reload() }
        }
    }

    private func commentThread(for comment: CommentDTO) -> some View {
        VStack(spacing: 0) {
            CommentRow(
                comment: comment,
                isReply: false,
                isRevealed: revealedSpoilers.contains(comment.id),
                episodeGate: episodeGate(for: comment),
                onLike: { Task { await toggleLike(comment) } },
                onReply: { replyingTo = comment; isInputFocused = true },
                onDelete: { Task { await deleteComment(comment) } },
                onReport: { reportingComment = comment },
                onReveal: { revealedSpoilers.insert(comment.id) }
            )

            // Reply thread
            if comment.replyCount > 0 || expandedReplies[comment.id] != nil {
                repliesSection(for: comment)
            }
        }
    }

    @ViewBuilder
    private func repliesSection(for parent: CommentDTO) -> some View {
        let replies = expandedReplies[parent.id]

        if let replies {
            VStack(spacing: 0) {
                ForEach(replies) { reply in
                    CommentRow(
                        comment: reply,
                        isReply: true,
                        isRevealed: revealedSpoilers.contains(reply.id),
                        episodeGate: episodeGate(for: reply),
                        onLike: { Task { await toggleLike(reply) } },
                        onReply: { replyingTo = parent; isInputFocused = true },
                        onDelete: { Task { await deleteComment(reply) } },
                        onReport: { reportingComment = reply },
                        onReveal: { revealedSpoilers.insert(reply.id) }
                    )
                }
                Button {
                    expandedReplies[parent.id] = nil
                } label: {
                    Text("Hide replies")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 44)
            }
        } else {
            Button {
                Task { await loadReplies(for: parent) }
            } label: {
                HStack(spacing: 8) {
                    Rectangle().fill(Color.white.opacity(0.15)).frame(width: 24, height: 1)
                    if loadingReplies.contains(parent.id) {
                        ProgressView().tint(Theme.accent).scaleEffect(0.7)
                    } else {
                        Text("View \(parent.replyCount) \(parent.replyCount == 1 ? "reply" : "replies")")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.gold)
                    }
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 44)
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            icon: filter == .friends ? "person.2.slash" : "bubble.left.and.bubble.right",
            title: filter == .friends ? "No friends' comments yet" : "No comments yet",
            message: filter == .friends
                ? "When a friend comments on this movie, it'll show up here."
                : "Be the first to share what you thought."
        )
    }

    // MARK: - Reply context + input

    private func replyContextBar(_ target: CommentDTO) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.caption).foregroundStyle(Theme.gold)
            Text("Replying to \(Text(target.author.displayLabel).font(.caption.weight(.semibold)).foregroundStyle(Theme.textPrimary))")
                .font(.caption).foregroundStyle(Theme.textSecondary)
            Spacer()
            Button {
                replyingTo = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.surface.opacity(0.7))
    }

    private var inputBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                TextField("", text: $draft,
                          prompt: Text(replyingTo == nil ? "Add a comment…" : "Add a reply…").foregroundColor(.gray),
                          axis: .vertical)
                    .lineLimit(1...4)
                    #if os(iOS)
                    .textInputAutocapitalization(.sentences)
                    #endif
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: 20))
                    .foregroundStyle(Theme.textPrimary)
                    .focused($isInputFocused)

                Button {
                    Task { await post() }
                } label: {
                    if isPosting {
                        ProgressView().tint(.black).frame(width: 36, height: 36)
                    } else {
                        Image(systemName: "paperplane.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(canPost ? .black : .white.opacity(0.4))
                            .frame(width: 36, height: 36)
                    }
                }
                .background(canPost ? Theme.accent : Color.white.opacity(0.08), in: Circle())
                .buttonStyle(.plain)
                .disabled(!canPost || isPosting)
            }

            HStack(spacing: 8) {
                Button {
                    draftIsSpoiler.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: draftIsSpoiler ? "eye.slash.fill" : "eye.slash")
                            .font(.caption)
                        Text("Mark as spoiler")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(draftIsSpoiler ? Theme.accent : Color.white.opacity(0.08))
                    )
                    .foregroundStyle(draftIsSpoiler ? .black : .white.opacity(0.75))
                    .overlay(
                        Capsule().stroke(draftIsSpoiler ? Color.clear : Color.white.opacity(0.15), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                if isSeries, let label = myProgress.label {
                    Button {
                        draftTagsEpisode.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "tv").font(.caption)
                            Text("Tag \(label)").font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(draftTagsEpisode ? Theme.accent : Color.white.opacity(0.08)))
                        .foregroundStyle(draftTagsEpisode ? .black : .white.opacity(0.75))
                        .overlay(Capsule().stroke(draftTagsEpisode ? Color.clear : Color.white.opacity(0.15), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.background.opacity(0.95))
    }

    private var canPost: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Actions

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        expandedReplies.removeAll()
        do {
            let page = try await service.page(imdbID: imdbID, filter: filter)
            comments = page.comments
            hasMore = page.hasMore
        } catch {
            Toasts.shared.showError(error)
        }
        // Episode progress is additive — quietly absent on older servers.
        if isSeries, myProgress.season == nil {
            myProgress = (try? await service.progress(imdbID: imdbID))
                ?? WatchProgressDTO(season: nil, episode: nil)
        }
    }

    private func loadMore() async {
        guard let last = comments.last, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await service.page(imdbID: imdbID, filter: filter, before: last.id)
            comments.append(contentsOf: page.comments)
            hasMore = page.hasMore
        } catch {
            hasMore = false
        }
    }

    private func loadReplies(for parent: CommentDTO) async {
        loadingReplies.insert(parent.id)
        defer { loadingReplies.remove(parent.id) }
        do {
            let replies = try await service.replies(imdbID: imdbID, commentID: parent.id)
            expandedReplies[parent.id] = replies
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func post() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isPosting = true
        defer { isPosting = false }
        let parent = replyingTo
        let spoiler = draftIsSpoiler
        let tagSeason = draftTagsEpisode ? myProgress.season : nil
        let tagEpisode = draftTagsEpisode ? myProgress.episode : nil
        do {
            let posted = try await service.post(imdbID: imdbID, content: text, parentID: parent?.id,
                                                isSpoiler: spoiler, season: tagSeason, episode: tagEpisode)
            if let parent {
                // Append to expanded replies + bump reply count.
                expandedReplies[parent.id, default: []].append(posted)
                if let idx = comments.firstIndex(where: { $0.id == parent.id }) {
                    let old = comments[idx]
                    comments[idx] = CommentDTO(
                        id: old.id, author: old.author, content: old.content,
                        createdAt: old.createdAt, parentID: old.parentID,
                        replyCount: old.replyCount + 1,
                        likeCount: old.likeCount, isLiked: old.isLiked, isMine: old.isMine,
                        isSpoiler: old.isSpoiler,
                        season: old.season, episode: old.episode
                    )
                }
            } else {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                    comments.insert(posted, at: 0)
                }
            }
            Haptics.light()
            draft = ""
            replyingTo = nil
            draftIsSpoiler = false
            isInputFocused = false
            // Author sees their own spoilers unblurred.
            if spoiler { revealedSpoilers.insert(posted.id) }
        } catch {
            // The draft stays in the field so the user can retry.
            Toasts.shared.showError(error)
        }
    }

    private func toggleLike(_ comment: CommentDTO) async {
        do {
            let result = try await service.toggleLike(imdbID: imdbID, commentID: comment.id)
            updateComment(comment.id) { old in
                CommentDTO(
                    id: old.id, author: old.author, content: old.content,
                    createdAt: old.createdAt, parentID: old.parentID,
                    replyCount: old.replyCount,
                    likeCount: result.likeCount, isLiked: result.isLiked, isMine: old.isMine,
                    isSpoiler: old.isSpoiler,
                        season: old.season, episode: old.episode
                )
            }
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func deleteComment(_ comment: CommentDTO) async {
        do {
            try await service.delete(imdbID: imdbID, commentID: comment.id)
            comments.removeAll { $0.id == comment.id }
            // Also strip from any expanded reply thread.
            for parentID in expandedReplies.keys {
                expandedReplies[parentID]?.removeAll { $0.id == comment.id }
                if let parentIdx = comments.firstIndex(where: { $0.id == parentID }) {
                    let old = comments[parentIdx]
                    comments[parentIdx] = CommentDTO(
                        id: old.id, author: old.author, content: old.content,
                        createdAt: old.createdAt, parentID: old.parentID,
                        replyCount: max(0, old.replyCount - 1),
                        likeCount: old.likeCount, isLiked: old.isLiked, isMine: old.isMine,
                        isSpoiler: old.isSpoiler,
                        season: old.season, episode: old.episode
                    )
                }
            }
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func report(_ comment: CommentDTO, reason: String) async {
        do {
            try await service.report(imdbID: imdbID, commentID: comment.id, reason: reason)
            Toasts.shared.show("Reported — thanks for the heads up", icon: "flag.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }

    /// Update a comment in place regardless of whether it's a top-level or a reply.
    private func updateComment(_ id: UUID, transform: (CommentDTO) -> CommentDTO) {
        if let idx = comments.firstIndex(where: { $0.id == id }) {
            comments[idx] = transform(comments[idx])
            return
        }
        for parentID in expandedReplies.keys {
            if let idx = expandedReplies[parentID]?.firstIndex(where: { $0.id == id }) {
                expandedReplies[parentID]![idx] = transform(expandedReplies[parentID]![idx])
                return
            }
        }
    }
}

// MARK: - Row

private struct CommentRow: View {
    let comment: CommentDTO
    let isReply: Bool
    let isRevealed: Bool
    /// Non-nil when the comment is tagged beyond the reader's episode progress;
    /// shown as the gate label instead of the generic spoiler one.
    var episodeGate: String? = nil
    let onLike: () -> Void
    let onReply: () -> Void
    let onDelete: () -> Void
    let onReport: () -> Void
    let onReveal: () -> Void

    /// A user's own spoiler comments always show; others' need a tap to reveal.
    private var shouldObscure: Bool {
        episodeGate != nil || (comment.isSpoiler && !comment.isMine && !isRevealed)
    }

    private var authorName: String {
        if comment.isMine { return "You" }
        if let name = comment.author.displayName, !name.isEmpty { return name }
        return "Movie Buff user"
    }

    private var relativeTime: String {
        guard let date = comment.createdAt else { return "" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            avatar
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(authorName)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(comment.isMine ? Theme.gold : .white)
                    if !relativeTime.isEmpty {
                        Text(relativeTime)
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    if comment.isSpoiler {
                        Text("SPOILER")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.accent, in: Capsule())
                    }
                    if let episodeLabel = comment.episodeLabel {
                        Text(episodeLabel)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Theme.gold)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.gold.opacity(0.14), in: Capsule())
                    }
                    Spacer()
                    Menu {
                        if comment.isMine {
                            Button("Delete", role: .destructive, action: onDelete)
                        } else {
                            Button("Report", role: .destructive, action: onReport)
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 6)
                    }
                }
                ZStack {
                    Text(comment.content)
                        .font(.subheadline)
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .blur(radius: shouldObscure ? 6 : 0)
                        .opacity(shouldObscure ? 0.35 : 1)
                    if shouldObscure {
                        Button(action: onReveal) {
                            HStack(spacing: 6) {
                                Image(systemName: episodeGate != nil ? "tv.slash" : "eye.slash.fill")
                                Text(episodeGate ?? "Spoiler — tap to reveal")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Theme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Actions row
                HStack(spacing: 16) {
                    Button(action: onLike) {
                        HStack(spacing: 4) {
                            Image(systemName: comment.isLiked ? "heart.fill" : "heart")
                                .foregroundStyle(comment.isLiked ? Color.red : Theme.textSecondary)
                            if comment.likeCount > 0 {
                                Text("\(comment.likeCount)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Theme.textPrimary)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    if !isReply {
                        Button(action: onReply) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrowshape.turn.up.left")
                                Text("Reply")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
            }
        }
        .flatListRow(inset: 46)
        .padding(.leading, isReply ? 32 : 0)
    }

    private var avatar: some View {
        Circle()
            .fill(LinearGradient(colors: [Theme.gold, Theme.goldSoft],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: isReply ? 28 : 34, height: isReply ? 28 : 34)
            .overlay(
                Text(initials)
                    .font(.caption.weight(.black))
                    .foregroundStyle(Theme.onAccent)
            )
    }

    private var initials: String {
        let source = comment.author.displayName?.isEmpty == false
            ? comment.author.displayName!
            : "?"
        let parts = source.split(separator: " ")
        if let first = parts.first, let ch = first.first {
            if parts.count > 1, let second = parts[1].first {
                return String([ch, second]).uppercased()
            }
            return String(ch).uppercased()
        }
        return "?"
    }
}

// MARK: - Report sheet

private struct ReportSheet: View {
    let comment: CommentDTO
    let onSubmit: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private let reasons: [String] = [
        "Spam",
        "Harassment or hate speech",
        "Off-topic",
        "Misinformation",
        "Sexual or explicit",
        "Other",
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    Text("Why are you reporting this comment?")
                        .font(.headline)
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal)

                    Text("\u{201C}\(comment.content)\u{201D}")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal)
                        .lineLimit(2)

                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(reasons, id: \.self) { reason in
                                Button {
                                    onSubmit(reason)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Text(reason)
                                            .foregroundStyle(Theme.textPrimary)
                                            .font(.subheadline)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    .flatListRow(inset: 0)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
                .padding(.top)
            }
            .navigationTitle("Report")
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
            }
        }
    }
}

// MARK: - Watch progress sheet (series episode gating)

/// "Where are you in the show?" — season/episode steppers. Comments tagged beyond
/// this point stay hidden behind a gate.
struct WatchProgressSheet: View {
    let showTitle: String
    let progress: WatchProgressDTO
    let onSave: (WatchProgressDTO) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var season: Int = 1
    @State private var episode: Int = 1

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                VStack(spacing: 18) {
                    Text("Comments tagged past this point are hidden until you catch up.")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)

                    HStack(spacing: 0) {
                        VStack(spacing: 4) {
                            Text("Season").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                            Picker("Season", selection: $season) {
                                ForEach(1...50, id: \.self) { Text("S\($0)").tag($0) }
                            }
                            .pickerStyle(.wheel)
                            .frame(height: 120)
                        }
                        VStack(spacing: 4) {
                            Text("Episode").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                            Picker("Episode", selection: $episode) {
                                ForEach(1...100, id: \.self) { Text("E\($0)").tag($0) }
                            }
                            .pickerStyle(.wheel)
                            .frame(height: 120)
                        }
                    }
                    .padding(.horizontal)

                    Button {
                        onSave(WatchProgressDTO(season: season, episode: episode))
                        dismiss()
                    } label: {
                        Text("I'm caught up through S\(season) · E\(episode)")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(Theme.onAccent)
                    }
                    .padding(.horizontal)

                    if progress.season != nil {
                        Button {
                            onSave(WatchProgressDTO(season: nil, episode: nil))
                            dismiss()
                        } label: {
                            Text("Clear my progress")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 10)
            }
            .navigationTitle(showTitle)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .onAppear {
            season = progress.season ?? 1
            episode = progress.episode ?? 1
        }
    }
}
