import SwiftUI

// MARK: - Community structure (Fable-style layout)
//
// The customizable anatomy of a community's home: chat rooms, a "Currently
// watching" card, and dated milestones whose discussion threads are board
// posts. Display components live here along with the moderator editor sheet.

// MARK: - Routes

/// Opens one milestone thread (a board post) from the community home.
/// Only the post id travels; the loader fetches the full post on push.
struct CommunityThreadRoute: Hashable {
    let community: CommunityDTO
    let postID: UUID
    let title: String
}

/// Fetches the board post behind a milestone thread, then shows the regular
/// post detail screen (comments, likes, moderation all come for free).
struct CommunityThreadLoaderView: View {
    let route: CommunityThreadRoute

    @State private var post: CommunityPostDTO?
    @State private var failed = false

    private let service = CommunityService()

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            if let post {
                CommunityPostDetailView(community: route.community, post: post)
            } else if failed {
                VStack(spacing: 14) {
                    EmptyStateView(
                        icon: "bubble.left.and.text.bubble.right",
                        title: "Couldn't open this thread",
                        message: "It may have been removed, or the connection hiccuped."
                    )
                    Button {
                        failed = false
                        Task { await load() }
                    } label: {
                        Text("Try again")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 22).padding(.vertical, 10)
                            .background(Theme.accentGradient, in: Capsule())
                            .foregroundStyle(Theme.onAccent)
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            } else {
                ProgressView().tint(Theme.accent)
            }
        }
        .navigationTitle(route.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
    }

    private func load() async {
        guard post == nil else { return }
        do {
            post = try await service.post(route.community.id, postID: route.postID)
        } catch {
            failed = true
        }
    }
}

// MARK: - Display components

/// One chat room row on the community home.
struct ChatRoomRow: View {
    let channel: CommunityChannelDTO

    var body: some View {
        HStack(spacing: 12) {
            Text(channel.emoji)
                .font(.title3)
                .frame(width: 40, height: 40)
                .background(Theme.fill, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.name)
                    .font(.subheadline.weight(.bold)).foregroundStyle(Theme.textPrimary)
                Text("\(channel.messageCount) message\(channel.messageCount == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold)).foregroundStyle(Theme.textSecondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 14)
    }
}

/// The "Currently watching" hero card — tapping opens the movie's detail page.
struct CurrentlyWatchingCard: View {
    let watching: CurrentlyWatchingDTO

    var body: some View {
        NavigationLink(value: watching.summary) {
            HStack(spacing: 12) {
                CachedAsyncImage(url: watching.posterAsURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(Theme.fill)
                        .overlay(Image(systemName: "film").foregroundStyle(Theme.textTertiary))
                }
                .frame(width: 56, height: 82)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 3) {
                    Label("Currently watching", systemImage: "play.circle.fill")
                        .font(.caption2.weight(.bold)).foregroundStyle(Theme.gold)
                    Text(watching.title)
                        .font(.headline).foregroundStyle(Theme.textPrimary).lineLimit(2)
                    if let year = watching.year {
                        Text(year).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold)).foregroundStyle(Theme.textSecondary)
            }
            .padding(12)
            .background(
                LinearGradient(colors: [Theme.gold.opacity(0.14), Theme.surface],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Theme.gold.opacity(0.35), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

/// One milestone with its discussion threads.
struct CommunityMilestoneCard: View {
    let community: CommunityDTO
    let milestone: CommunityMilestoneDTO

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "flag.checkered")
                    .font(.caption.weight(.bold)).foregroundStyle(Theme.gold)
                Text(milestone.title)
                    .font(.sectionTitle).foregroundStyle(Theme.textPrimary)
                if let date = Self.formattedDate(milestone.date) {
                    Text("· \(date)")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            if milestone.threads.isEmpty {
                Text("No discussion threads yet.")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cardStyle(cornerRadius: 14)
            } else {
                VStack(spacing: 6) {
                    ForEach(milestone.threads) { thread in
                        NavigationLink(value: CommunityThreadRoute(
                            community: community, postID: thread.postID, title: thread.title
                        )) {
                            HStack(spacing: 10) {
                                Image(systemName: "number")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Theme.gold)
                                    .frame(width: 30, height: 30)
                                    .background(Theme.gold.opacity(0.12), in: Circle())
                                Text(thread.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Label("\(thread.commentCount)", systemImage: "bubble.right")
                                    .font(.caption).foregroundStyle(Theme.textSecondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.bold)).foregroundStyle(Theme.textTertiary)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .cardStyle(cornerRadius: 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "yyyy-MM-dd" → "Dec 14" (nil when absent or malformed).
    static func formattedDate(_ raw: String?) -> String? {
        guard let raw, let date = milestoneDateFormatter.date(from: raw) else { return nil }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// Shared "yyyy-MM-dd" formatter for milestone dates.
let milestoneDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    return formatter
}()

// MARK: - Moderator editor

/// Owner/moderator customization of the community's layout: chat rooms,
/// the currently-watching title, milestones, and their discussion threads.
struct CommunityStructureEditorSheet: View {
    let community: CommunityDTO
    @State var structure: CommunityStructureDTO
    /// Called whenever the layout changes so the home screen stays in sync.
    var onUpdate: (CommunityStructureDTO) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showingMoviePicker = false
    @State private var renamingChannel: CommunityChannelDTO?
    @State private var renameText = ""
    @State private var deletingChannel: CommunityChannelDTO?
    @State private var deletingMilestone: CommunityMilestoneDTO?

    private let service = CommunityService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        roomsSection
                        currentlyWatchingSection
                        milestonesSection
                    }
                    .padding()
                }
            }
            .navigationTitle("Customize community")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.foregroundStyle(Theme.accent)
                }
            }
            .sheet(isPresented: $showingMoviePicker) {
                CurrentlyWatchingPickerSheet { imdbID in
                    await setWatching(imdbID)
                }
            }
            .alert("Rename room", isPresented: renameBinding) {
                TextField("Room name", text: $renameText)
                Button("Save") { Task { await renameChannel() } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Delete \"\(deletingChannel?.name ?? "this room")\"? Its messages are deleted too.",
                isPresented: deleteChannelBinding, titleVisibility: .visible
            ) {
                Button("Delete room", role: .destructive) { Task { await deleteChannel() } }
                Button("Keep it", role: .cancel) {}
            }
            .confirmationDialog(
                "Remove \"\(deletingMilestone?.title ?? "this milestone")\"? Its threads move to the community board.",
                isPresented: deleteMilestoneBinding, titleVisibility: .visible
            ) {
                Button("Remove milestone", role: .destructive) { Task { await deleteMilestone() } }
                Button("Keep it", role: .cancel) {}
            }
        }
    }

    // MARK: Chat rooms

    private var roomsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chat rooms").font(.sectionTitle).foregroundStyle(Theme.textPrimary)
            Text("Give the community dedicated spaces — intros, hot takes, episode talk.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
            VStack(spacing: 6) {
                ForEach(structure.channels) { channel in
                    HStack(spacing: 10) {
                        Text(channel.emoji).font(.body)
                            .frame(width: 32, height: 32)
                            .background(Theme.fill, in: Circle())
                        Text(channel.name)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                        Spacer()
                        if channel.id == nil {
                            Text("Built-in")
                                .font(.caption2.weight(.bold)).foregroundStyle(Theme.textTertiary)
                        } else {
                            Button {
                                renameText = channel.name
                                renamingChannel = channel
                            } label: {
                                Image(systemName: "pencil").foregroundStyle(Theme.textSecondary)
                            }
                            .buttonStyle(.plain)
                            Button {
                                deletingChannel = channel
                            } label: {
                                Image(systemName: "trash").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                    .cardStyle(cornerRadius: 12)
                }
                AddChannelRow { name, emoji in
                    await addChannel(name: name, emoji: emoji)
                }
            }
        }
    }

    // MARK: Currently watching

    private var currentlyWatchingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Currently watching").font(.sectionTitle).foregroundStyle(Theme.textPrimary)
            Text("Pin what the community is watching together right now.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
            if let watching = structure.currentlyWatching {
                HStack(spacing: 12) {
                    CachedAsyncImage(url: watching.posterAsURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: { Rectangle().fill(Theme.fill) }
                    .frame(width: 44, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(watching.title)
                            .font(.subheadline.weight(.bold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                        if let year = watching.year {
                            Text(year).font(.caption).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    Spacer()
                    Button {
                        Task { await setWatching(nil) }
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .cardStyle(cornerRadius: 14)
            }
            Button { showingMoviePicker = true } label: {
                Label(structure.currentlyWatching == nil ? "Pick a title" : "Change title",
                      systemImage: "film")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .background(Theme.gold.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(Theme.gold)
            }
            .buttonStyle(PressableButtonStyle())
        }
    }

    // MARK: Milestones

    private var milestonesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Milestones").font(.sectionTitle).foregroundStyle(Theme.textPrimary)
            Text("Break the watch into checkpoints — each gets its own discussion threads.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
            VStack(spacing: 10) {
                ForEach(structure.milestones) { milestone in
                    EditorMilestoneCard(
                        milestone: milestone,
                        onAddThread: { title in await addThread(milestone, title: title) },
                        onDelete: { deletingMilestone = milestone }
                    )
                }
                AddMilestoneRow { title, date in
                    await addMilestone(title: title, date: date)
                }
            }
        }
    }

    // MARK: Alert/dialog bindings

    private var renameBinding: Binding<Bool> {
        Binding(get: { renamingChannel != nil },
                set: { if !$0 { renamingChannel = nil } })
    }

    private var deleteChannelBinding: Binding<Bool> {
        Binding(get: { deletingChannel != nil },
                set: { if !$0 { deletingChannel = nil } })
    }

    private var deleteMilestoneBinding: Binding<Bool> {
        Binding(get: { deletingMilestone != nil },
                set: { if !$0 { deletingMilestone = nil } })
    }

    // MARK: Mutations

    /// Re-fetches the layout after any change so counts and ordering stay honest.
    private func reload() async {
        if let fresh = try? await service.structure(community.id) {
            structure = fresh
            onUpdate(fresh)
        }
    }

    private func addChannel(name: String, emoji: String?) async {
        do {
            _ = try await service.createChannel(community.id, name: name, emoji: emoji)
            Haptics.success()
            await reload()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func renameChannel() async {
        guard let channel = renamingChannel, let channelID = channel.id else { return }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingChannel = nil
        guard !name.isEmpty, name != channel.name else { return }
        do {
            _ = try await service.updateChannel(community.id, channelID: channelID, name: name)
            await reload()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func deleteChannel() async {
        guard let channelID = deletingChannel?.id else { return }
        deletingChannel = nil
        do {
            try await service.deleteChannel(community.id, channelID: channelID)
            await reload()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func setWatching(_ imdbID: String?) async {
        do {
            let fresh = try await service.setCurrentlyWatching(community.id, imdbID: imdbID)
            structure = fresh
            onUpdate(fresh)
            Haptics.success()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func addMilestone(title: String, date: String?) async {
        do {
            _ = try await service.createMilestone(community.id, title: title, date: date)
            Haptics.success()
            await reload()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func deleteMilestone() async {
        guard let milestoneID = deletingMilestone?.id else { return }
        deletingMilestone = nil
        do {
            try await service.deleteMilestone(community.id, milestoneID: milestoneID)
            await reload()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func addThread(_ milestone: CommunityMilestoneDTO, title: String) async {
        do {
            _ = try await service.createThread(community.id, milestoneID: milestone.id, title: title)
            Haptics.success()
            await reload()
        } catch {
            Toasts.shared.showError(error)
        }
    }
}

// MARK: - Editor pieces

/// Inline "add a chat room" row: emoji + name + add button.
private struct AddChannelRow: View {
    let onAdd: (String, String?) async -> Void

    @State private var name = ""
    @State private var emoji = ""
    @State private var isWorking = false

    var body: some View {
        HStack(spacing: 8) {
            TextField("", text: $emoji, prompt: Text("💬").foregroundColor(.gray))
                .multilineTextAlignment(.center)
                .frame(width: 44)
                .padding(.vertical, 10)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(Theme.textPrimary)
            TextField("", text: $name, prompt: Text("New room name").foregroundColor(.gray))
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(Theme.textPrimary)
                .onSubmit { submit() }
            Button {
                submit()
            } label: {
                Group {
                    if isWorking { ProgressView().tint(Theme.onAccent).scaleEffect(0.7) }
                    else { Image(systemName: "plus").font(.body.weight(.semibold)) }
                }
                .frame(width: 36, height: 36)
                .background(canAdd ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.fill), in: Circle())
                .foregroundStyle(canAdd ? Theme.onAccent : Theme.textTertiary)
            }
            .buttonStyle(.plain)
            .disabled(!canAdd || isWorking)
        }
    }

    private var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isWorking else { return }
        let emojiValue = emoji.trimmingCharacters(in: .whitespaces)
        Task {
            isWorking = true
            defer { isWorking = false }
            await onAdd(trimmed, emojiValue.isEmpty ? nil : emojiValue)
            name = ""
            emoji = ""
        }
    }
}

/// One milestone inside the editor: threads, inline thread creation, delete.
private struct EditorMilestoneCard: View {
    let milestone: CommunityMilestoneDTO
    let onAddThread: (String) async -> Void
    let onDelete: () -> Void

    @State private var threadDraft = ""
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "flag.checkered")
                    .font(.caption.weight(.bold)).foregroundStyle(Theme.gold)
                Text(milestone.title)
                    .font(.subheadline.weight(.bold)).foregroundStyle(Theme.textPrimary)
                if let date = CommunityMilestoneCard.formattedDate(milestone.date) {
                    Text("· \(date)").font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button(action: onDelete) {
                    Image(systemName: "trash").font(.caption).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            ForEach(milestone.threads) { thread in
                HStack(spacing: 8) {
                    Image(systemName: "number").font(.caption.weight(.bold)).foregroundStyle(Theme.gold)
                    Text(thread.title)
                        .font(.caption).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Spacer()
                    Text("\(thread.commentCount)")
                        .font(.caption2).foregroundStyle(Theme.textTertiary)
                }
            }
            HStack(spacing: 8) {
                TextField("", text: $threadDraft,
                          prompt: Text("New thread title").foregroundColor(.gray))
                    .font(.caption)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(Theme.textPrimary)
                    .onSubmit { submit() }
                Button {
                    submit()
                } label: {
                    if isWorking {
                        ProgressView().scaleEffect(0.6).tint(Theme.gold)
                    } else {
                        Image(systemName: "plus.circle.fill").foregroundStyle(Theme.gold)
                    }
                }
                .buttonStyle(.plain)
                .disabled(threadDraft.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
            }
        }
        .padding(12)
        .cardStyle(cornerRadius: 14)
    }

    private func submit() {
        let title = threadDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !isWorking else { return }
        Task {
            isWorking = true
            defer { isWorking = false }
            await onAddThread(title)
            threadDraft = ""
        }
    }
}

/// Inline "add a milestone" row: title + optional date.
private struct AddMilestoneRow: View {
    let onAdd: (String, String?) async -> Void

    @State private var title = ""
    @State private var hasDate = false
    @State private var date = Date()
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("", text: $title,
                      prompt: Text("New milestone — e.g. \"Episodes 1–3\"").foregroundColor(.gray))
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(Theme.textPrimary)
            HStack {
                Toggle(isOn: $hasDate) {
                    Text("Date").font(.caption).foregroundStyle(Theme.textSecondary)
                }
                .tint(Theme.gold)
                .fixedSize()
                if hasDate {
                    DatePicker("", selection: $date, displayedComponents: .date)
                        .labelsHidden()
                        .tint(Theme.gold)
                }
                Spacer()
                Button {
                    submit()
                } label: {
                    Group {
                        if isWorking { ProgressView().tint(Theme.onAccent).scaleEffect(0.7) }
                        else { Label("Add", systemImage: "plus").font(.caption.weight(.bold)) }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(canAdd ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.fill),
                                in: Capsule())
                    .foregroundStyle(canAdd ? Theme.onAccent : Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .disabled(!canAdd || isWorking)
            }
        }
        .padding(12)
        .cardStyle(cornerRadius: 14)
    }

    private var canAdd: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isWorking else { return }
        let dateString = hasDate ? milestoneDateFormatter.string(from: date) : nil
        Task {
            isWorking = true
            defer { isWorking = false }
            await onAdd(trimmed, dateString)
            title = ""
            hasDate = false
        }
    }
}

/// Movie search → pick the community's currently-watching title.
private struct CurrentlyWatchingPickerSheet: View {
    let onPick: (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MovieSummary] = []
    @State private var isSearching = false
    @State private var isSaving = false

    private let movies = MovieService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(Theme.textSecondary)
                            TextField("", text: $query,
                                      prompt: Text("Search movies & shows").foregroundColor(.gray))
                                .foregroundStyle(Theme.textPrimary)
                                .onSubmit { Task { await search() } }
                            if isSearching {
                                ProgressView().tint(Theme.textSecondary).scaleEffect(0.8)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12))

                        ForEach(results) { movie in
                            Button {
                                Task { await pick(movie) }
                            } label: {
                                HStack(spacing: 10) {
                                    CachedAsyncImage(url: movie.posterURL) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: { Rectangle().fill(Theme.fill) }
                                    .frame(width: 36, height: 52)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(movie.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Theme.textPrimary).lineLimit(1)
                                        if let year = movie.year {
                                            Text(year).font(.caption).foregroundStyle(Theme.textSecondary)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(10)
                                .cardStyle(cornerRadius: 12)
                            }
                            .buttonStyle(.plain)
                            .disabled(isSaving)
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Currently watching")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let response = try await movies.search(query: text)
            results = Array((response.search ?? []).prefix(8))
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func pick(_ movie: MovieSummary) async {
        isSaving = true
        defer { isSaving = false }
        await onPick(movie.imdbID)
        dismiss()
    }
}
