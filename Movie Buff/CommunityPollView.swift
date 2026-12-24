import SwiftUI

// MARK: - Weekly community poll
//
// "What are we watching this week?" — a members-only poll card embedded in
// CommunityDetailView between the board and the events section. Mods create a
// poll with a closing time + premiere time; members vote (and can suggest
// options); when it closes the server schedules the premiere night.

/// The poll section for a community. Hidden entirely when there's no poll,
/// unless the viewer can manage polls — then a slim "Start this week's poll"
/// CTA shows instead.
struct CommunityPollCard: View {
    let community: CommunityDTO

    @State private var poll: PollDTO?
    @State private var hasLoaded = false
    @State private var isVoting = false
    @State private var showingCreate = false
    @State private var showingSuggest = false
    @State private var confirmingCancel = false

    private let service = CommunityService()

    /// Max options per poll — the suggest row hides at this point.
    private static let maxOptions = 12

    /// Client-side hint only — the server is the real gate.
    private var canManage: Bool {
        poll?.canManage ?? (community.myRole == "owner" || community.myRole == "moderator")
    }

    /// Cancelled polls render like "no poll".
    private var displayPoll: PollDTO? {
        guard let poll, poll.status != "cancelled" else { return nil }
        return poll
    }

    var body: some View {
        Group {
            if !hasLoaded {
                EmptyView()
            } else if let poll = displayPoll {
                VStack(alignment: .leading, spacing: 8) {
                    header(for: poll)
                    if poll.isOpen {
                        openPollCard(poll)
                    } else if poll.isClosed, let winner = poll.winner {
                        winnerCard(winner)
                    } else if canManage {
                        startCTA
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if canManage {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Weekly poll")
                        .font(.sectionTitle)
                        .foregroundStyle(Theme.textPrimary)
                    startCTA
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(isPresented: $showingCreate) {
            PollCreationSheet { question, closesAt, eventAt, movies in
                await createPoll(question: question, closesAt: closesAt,
                                 eventAt: eventAt, movies: movies)
            }
        }
        .sheet(isPresented: $showingSuggest) {
            BoardMoviePickerSheet { movie in
                Task { await suggest(movie) }
            }
        }
        .confirmationDialog("Cancel this poll?", isPresented: $confirmingCancel, titleVisibility: .visible) {
            Button("Cancel the poll", role: .destructive) { Task { await cancelPoll() } }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("Votes so far are discarded and no premiere gets scheduled.")
        }
        .task { await load() }
    }

    // MARK: Header

    private func header(for poll: PollDTO) -> some View {
        HStack {
            Text("Weekly poll")
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            if poll.isOpen, canManage {
                Menu {
                    Button(role: .destructive) {
                        confirmingCancel = true
                    } label: {
                        Label("Cancel poll", systemImage: "xmark.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(4)
                }
            }
        }
    }

    /// Slim call-to-action for mods when no poll is running.
    private var startCTA: some View {
        Button { showingCreate = true } label: {
            Label("Start this week's poll", systemImage: "chart.bar.xaxis")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Theme.gold.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(Theme.gold)
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: Open poll

    private func openPollCard(_ poll: PollDTO) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(poll.question.isEmpty ? "What are we watching this week?" : poll.question)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.textPrimary)
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.caption2)
                    Text(countdownLabel(until: poll.closesAt))
                        .font(.caption.weight(.semibold))
                    Text("· \(poll.totalVotes) vote\(poll.totalVotes == 1 ? "" : "s")")
                        .font(.caption)
                }
                .foregroundStyle(Theme.gold)
            }

            VStack(spacing: 8) {
                ForEach(poll.options) { option in
                    optionRow(option, in: poll)
                }
            }

            if poll.options.count < Self.maxOptions {
                Button { showingSuggest = true } label: {
                    Label("Suggest a movie", systemImage: "plus")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.gold)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Theme.gold.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Text("Winner becomes this week's premiere night 🎬")
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 14)
    }

    private func optionRow(_ option: PollOptionDTO, in poll: PollDTO) -> some View {
        let hasVoted = poll.myOptionID != nil
        let isMine = poll.myOptionID == option.id
        let fraction = poll.totalVotes > 0
            ? Double(option.voteCount) / Double(poll.totalVotes)
            : 0
        let percent = Int((fraction * 100).rounded())

        return Button {
            Task { await vote(option) }
        } label: {
            HStack(spacing: 10) {
                posterThumb(url: option.posterURL, title: option.title)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(option.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if let year = option.year, !year.isEmpty {
                            Text(year)
                                .font(.caption2)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    if hasVoted {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.fill)
                                Capsule()
                                    .fill(Theme.accentGradient)
                                    .frame(width: max(0, geo.size.width * fraction))
                            }
                        }
                        .frame(height: 6)
                    } else {
                        Text("Tap to vote")
                            .font(.caption2)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }

                Spacer(minLength: 6)

                if isMine {
                    HStack(spacing: 5) {
                        Text("\(percent)%")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.gold)
                        Image(systemName: "checkmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(Theme.gold)
                    }
                } else if hasVoted {
                    Text("\(percent)%")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(8)
            .background(
                isMine ? AnyShapeStyle(Theme.gold.opacity(0.10)) : AnyShapeStyle(Theme.surface),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isMine ? Theme.gold.opacity(0.45) : Theme.divider, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isVoting || isMine)
    }

    // MARK: Closed poll

    private func winnerCard(_ winner: PollWinnerDTO) -> some View {
        HStack(spacing: 12) {
            posterThumb(url: winner.posterURL, title: winner.title, width: 44, height: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text("The votes are in 🏆")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(Theme.gold)
                Text(winner.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                Text("Premiere night scheduled — check Events")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.gold.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.gold.opacity(0.4), lineWidth: 1)
        )
    }

    // MARK: Bits

    private func posterThumb(url: URL?, title: String,
                             width: CGFloat = 36, height: CGFloat = 52) -> some View {
        CachedAsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            PosterPlaceholder(title: title)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    /// "Closes in 2d 4h"-style relative countdown.
    private func countdownLabel(until date: Date) -> String {
        let interval = date.timeIntervalSinceNow
        guard interval > 60 else { return "Closing soon" }
        let totalMinutes = Int(interval / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return "Closes in \(days)d \(hours)h" }
        if hours > 0 { return "Closes in \(hours)h \(minutes)m" }
        return "Closes in \(minutes)m"
    }

    // MARK: Networking

    private func load() async {
        guard community.isMember else {
            hasLoaded = true
            return
        }
        do {
            poll = try await service.currentPoll(community.id)
        } catch {
            // Quietly absent — the community page shouldn't error over a poll.
        }
        hasLoaded = true
    }

    private func reload() async {
        if let fresh = try? await service.currentPoll(community.id) {
            poll = fresh
        }
    }

    private func vote(_ option: PollOptionDTO) async {
        guard let current = poll, current.isOpen, current.myOptionID != option.id, !isVoting else { return }
        isVoting = true
        defer { isVoting = false }
        Haptics.success()
        // Optimistic: move the vote locally, then sync and refetch the truth.
        poll = optimisticPoll(current, votingFor: option)
        do {
            try await service.votePoll(community.id, pollID: current.id, optionID: option.id)
            await reload()
        } catch {
            poll = current
            Toasts.shared.showError(error)
        }
    }

    /// Rebuilds the poll as if the vote already landed (counts + myOptionID).
    private func optimisticPoll(_ poll: PollDTO, votingFor option: PollOptionDTO) -> PollDTO {
        let hadVoted = poll.myOptionID != nil
        let options = poll.options.map { existing -> PollOptionDTO in
            var count = existing.voteCount
            if existing.id == option.id { count += 1 }
            if existing.id == poll.myOptionID { count = max(0, count - 1) }
            return PollOptionDTO(
                id: existing.id, imdbID: existing.imdbID, title: existing.title,
                year: existing.year, poster: existing.poster,
                voteCount: count, votedByMe: existing.id == option.id
            )
        }
        return PollDTO(
            id: poll.id, question: poll.question, closesAt: poll.closesAt,
            eventAt: poll.eventAt, status: poll.status,
            totalVotes: hadVoted ? poll.totalVotes : poll.totalVotes + 1,
            myOptionID: option.id, canManage: poll.canManage,
            winner: poll.winner, options: options
        )
    }

    private func suggest(_ movie: MovieSummary) async {
        guard let current = poll else { return }
        do {
            try await service.addPollOption(
                community.id,
                pollID: current.id,
                option: CreatePollOptionRequest(
                    imdbID: movie.imdbID,
                    title: movie.title,
                    year: movie.year,
                    poster: movie.poster.flatMap { $0 == "N/A" ? nil : $0 }
                )
            )
            await reload()
            Haptics.success()
            Toasts.shared.show("Added to the poll", icon: "plus.circle.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func createPoll(question: String?, closesAt: Date, eventAt: Date,
                            movies: [MovieSummary]) async {
        do {
            let created = try await service.createPoll(
                community.id,
                question: question,
                closesAt: closesAt,
                eventAt: eventAt,
                options: movies.map {
                    CreatePollOptionRequest(
                        imdbID: $0.imdbID,
                        title: $0.title,
                        year: $0.year,
                        poster: $0.poster.flatMap { $0 == "N/A" ? nil : $0 }
                    )
                }
            )
            poll = created
            Haptics.success()
            Toasts.shared.show("Poll is live — may the best movie win.", icon: "chart.bar.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func cancelPoll() async {
        guard let current = poll else { return }
        do {
            try await service.cancelPoll(community.id, pollID: current.id)
            poll = nil
            Haptics.warning()
            Toasts.shared.show("Poll cancelled.", icon: "xmark.circle.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }
}

// MARK: - Creation sheet (mods)

/// Mod sheet to start the weekly poll: optional question, closing time,
/// premiere time, and the starting options.
struct PollCreationSheet: View {
    /// (question, closesAt, eventAt, options)
    let onCreate: (String?, Date, Date, [MovieSummary]) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var closesAt = Self.defaultClosesAt()
    @State private var eventAt = Self.defaultPremiereDate(after: Self.defaultClosesAt())
    @State private var movies: [MovieSummary] = []
    @State private var showingPicker = false
    @State private var isCreating = false

    private var trimmedQuestion: String {
        question.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var premiereBeforeClose: Bool { eventAt < closesAt }
    private var canCreate: Bool {
        movies.count >= 2 && !premiereBeforeClose && !isCreating
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Question")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                            TextField("", text: $question,
                                      prompt: Text("What are we watching this week?")
                                        .foregroundColor(.gray))
                                .foregroundStyle(Theme.textPrimary)
                                .padding(12)
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Voting closes")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                            DatePicker("Closes", selection: $closesAt, in: Date()...,
                                       displayedComponents: [.date, .hourAndMinute])
                                .labelsHidden()
                                .tint(Theme.gold)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Premiere night")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text("The winning movie gets a premiere event at this time.")
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                            DatePicker("Premiere", selection: $eventAt, in: Date()...,
                                       displayedComponents: [.date, .hourAndMinute])
                                .labelsHidden()
                                .tint(Theme.gold)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                            if premiereBeforeClose {
                                Text("The premiere has to come after voting closes — nudge it a little later.")
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Movies on the ballot")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                            if movies.isEmpty {
                                Text("Add at least two movies so there's something to vote on. Members can suggest more once the poll is live.")
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            } else if movies.count == 1 {
                                Text("One more to make it a race — add at least two.")
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            ForEach(movies) { movie in
                                HStack(spacing: 8) {
                                    MovieAttachmentChip(movie: movie)
                                    Button {
                                        withAnimation(.snappy(duration: 0.2)) {
                                            movies.removeAll { $0.imdbID == movie.imdbID }
                                        }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            if movies.count < 12 {
                                Button { showingPicker = true } label: {
                                    Label("Add a movie", systemImage: "plus")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(Theme.gold)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(Theme.gold.opacity(0.12), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Button {
                            Task { await create() }
                        } label: {
                            Group {
                                if isCreating { ProgressView().tint(Theme.onAccent) }
                                else { Text("Create poll").font(.headline) }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Theme.accentGradient,
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(Theme.onAccent)
                            .opacity(canCreate ? 1 : 0.5)
                        }
                        .buttonStyle(PressableButtonStyle())
                        .disabled(!canCreate)
                    }
                    .padding()
                }
            }
            .navigationTitle("Weekly poll")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
            }
            .sheet(isPresented: $showingPicker) {
                BoardMoviePickerSheet { movie in
                    if !movies.contains(where: { $0.imdbID == movie.imdbID }) {
                        movies.append(movie)
                    }
                }
            }
            .onChange(of: closesAt) { _, newValue in
                // Keep the premiere after the close when the close moves past it.
                if eventAt < newValue {
                    eventAt = Self.defaultPremiereDate(after: newValue)
                }
            }
        }
    }

    private func create() async {
        isCreating = true
        defer { isCreating = false }
        await onCreate(
            trimmedQuestion.isEmpty ? nil : trimmedQuestion,
            closesAt,
            eventAt,
            movies
        )
        dismiss()
    }

    /// Polls default to a 3-day voting window.
    private static func defaultClosesAt() -> Date {
        Calendar.current.date(byAdding: .day, value: 3, to: Date()) ?? Date()
    }

    /// The following Friday at 8pm after `reference` (never before it).
    static func defaultPremiereDate(after reference: Date) -> Date {
        let calendar = Calendar.current
        var components = DateComponents()
        components.weekday = 6   // Friday
        components.hour = 20
        components.minute = 0
        let friday = calendar.nextDate(after: reference, matching: components,
                                       matchingPolicy: .nextTime)
        return friday ?? reference.addingTimeInterval(3 * 86_400)
    }
}
