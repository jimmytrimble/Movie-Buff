import SwiftUI
import FoundationModels

/// Structured output for on-device guided generation: a short list of real titles
/// the model believes match the user's description or mood.
@Generable
struct MovieSuggestions {
    @Guide(description: "Between 12 and 20 real, existing movie or TV show titles that match the request, most relevant first. Titles only — no years or extra words.")
    var titles: [String]
}

/// "Find" tab: describe a movie you can't name, or just your mood, and get grounded
/// suggestions. An on-device model (Apple Intelligence / FoundationModels) interprets
/// the request into candidate titles, which we resolve to real movies — with posters —
/// via the existing movie search. Premium-gated.
struct DiscoverView: View {
    @Environment(AuthStore.self) private var auth
    /// Poster → detail zoom transition namespace for this stack.
    @Namespace private var posterZoom

    @State private var query = ""
    @State private var results: [MovieSummary] = []
    @State private var isThinking = false
    @State private var isLoadingMore = false
    @State private var canLoadMore = false
    @State private var errorMessage: String?
    @State private var hasSearched = false

    /// The description the current results belong to (used for "load more" batches).
    @State private var activeDescription = ""
    /// Titles the model has already proposed (lowercased), so later batches don't repeat.
    @State private var seenTitles = Set<String>()
    /// imdbIDs already shown, to dedupe resolved matches across batches.
    @State private var seenIDs = Set<String>()
    /// Safety cap so auto-loading can't run forever.
    private let maxResults = 60

    private let movieService = MovieService()
    private let columns = [GridItem(.flexible(), spacing: 14),
                           GridItem(.flexible(), spacing: 14)]

    /// Example taps to seed the field — a mix of "name that movie" and mood prompts.
    private let examples = [
        "A hacker discovers reality is a simulation",
        "Cozy feel-good movie for a rainy night",
        "That one with the spinning top at the end",
        "Something tense I can't look away from",
        "Animated adventure the whole family will love",
    ]

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            if !auth.isPremium {
                ScrollView {
                    PremiumUpsell(
                        title: auth.isGuest ? "Sign in to use Find" : "Premium unlocks Find",
                        message: "Describe a movie you can't name — or just your mood — and get instant picks."
                    )
                }
            } else {
                content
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
                    Image(systemName: "sparkles").foregroundStyle(Theme.accent)
                    Text("Find").font(.sectionTitle).foregroundStyle(Theme.textPrimary)
                }
            }
        }
        .environment(\.posterZoomNamespace, posterZoom)
        .navigationDestination(for: MovieSummary.self) { movie in
            MovieDetailView(imdbID: movie.imdbID)
                .posterZoomDestination(id: movie.imdbID)
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                searchField
                if results.isEmpty && !isThinking && !hasSearched {
                    exampleChips
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if isThinking {
                    thinkingState
                } else if hasSearched && results.isEmpty && errorMessage == nil {
                    emptyResults
                } else if !results.isEmpty {
                    resultsGrid
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("CAN'T REMEMBER? CAN'T DECIDE?")
                .font(.caption2.weight(.heavy))
                .tracking(2)
                .foregroundStyle(Theme.gold)
            Text("Describe it, we'll find it")
                .font(.system(.title2, design: .default).weight(.black))
                .foregroundStyle(Theme.textPrimary)
            Text("Name a plot you half-remember, or just say what you're in the mood for.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var searchField: some View {
        VStack(spacing: 10) {
            TextField("", text: $query,
                      prompt: Text("e.g. “a heist movie set in dreams”").foregroundColor(.gray),
                      axis: .vertical)
                .lineLimit(1...4)
                .padding(12)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(Theme.textPrimary)
                .submitLabel(.search)
                .onSubmit { Task { await runDiscovery() } }

            Button {
                Task { await runDiscovery() }
            } label: {
                HStack(spacing: 8) {
                    if isThinking { ProgressView().tint(Theme.onAccent) }
                    else { Image(systemName: "sparkles") }
                    Text(isThinking ? "Thinking…" : "Find matches")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(Theme.onAccent)
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(isThinking || query.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
        }
    }

    private var exampleChips: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Try one of these").font(.caption).foregroundStyle(Theme.textTertiary)
            FlowChips(items: examples) { example in
                query = example
                Task { await runDiscovery() }
            }
        }
    }

    private var thinkingState: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Theme.gold)
                .symbolEffect(.pulse, options: .repeating)
            Text("Reading your description…")
                .font(.footnote.weight(.semibold)).foregroundStyle(Theme.textPrimary)
            Text("Matching it against everything on film, right on your device.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private var emptyResults: some View {
        EmptyStateView(
            icon: "questionmark.film",
            title: "No matches found",
            message: "Try adding a detail — a character, a scene, the vibe, or the era."
        )
        .padding(.top, 12)
    }

    private var resultsGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Matches", count: results.count)
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(results) { movie in
                    NavigationLink(value: movie) {
                        MoviePosterCard(movie: movie)
                    }
                    .posterZoomSource(id: movie.imdbID)
                    .buttonStyle(.plain)
                    .posterAppear()
                    .task {
                        if movie.id == results.last?.id { await loadMore() }
                    }
                }
            }
            if isLoadingMore {
                ProgressView().tint(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else if !canLoadMore && !results.isEmpty {
                Text("That's everything we found.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
    }

    // MARK: - Discovery

    private func runDiscovery() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 else { return }
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        errorMessage = nil
        isThinking = true
        hasSearched = true
        results = []
        seenTitles = []
        seenIDs = []
        canLoadMore = false
        activeDescription = text
        defer { isThinking = false }

        do {
            let added = try await fetchBatch(for: text)
            canLoadMore = added > 0 && results.count < maxResults
        } catch let error as DiscoveryError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "Something went wrong interpreting that. Please try again."
        }
    }

    /// Auto-called as the user nears the end of the list; asks the model for more
    /// titles it hasn't suggested yet and appends them until the list is exhausted.
    private func loadMore() async {
        guard canLoadMore, !isLoadingMore, !isThinking, !activeDescription.isEmpty else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let added = (try? await fetchBatch(for: activeDescription)) ?? 0
        canLoadMore = added > 0 && results.count < maxResults
    }

    /// Generates one batch of titles (excluding ones already seen), resolves them to
    /// real movies in parallel, dedupes, and appends. Returns how many were added.
    @discardableResult
    private func fetchBatch(for description: String) async throws -> Int {
        let titles = try await suggestTitles(for: description, excluding: seenTitles)
        let fresh = titles.filter { seenTitles.insert($0.lowercased()).inserted }
        guard !fresh.isEmpty else { return 0 }

        let resolved = await resolve(fresh)
        let newOnes = resolved.filter { seenIDs.insert($0.imdbID).inserted }
        results.append(contentsOf: newOnes)
        return newOnes.count
    }

    /// Resolves candidate titles to real movies (with posters) in parallel, preserving
    /// the model's relevance order.
    private func resolve(_ titles: [String]) async -> [MovieSummary] {
        let service = movieService
        let matches: [Int: MovieSummary] = await withTaskGroup(of: (Int, MovieSummary?).self) { group in
            for (index, title) in titles.enumerated() {
                group.addTask { (index, try? await service.search(query: title).movies.first) }
            }
            var out: [Int: MovieSummary] = [:]
            for await (index, match) in group {
                if let match { out[index] = match }
            }
            return out
        }
        return titles.indices.compactMap { matches[$0] }
    }

    /// Runs the on-device model with guided generation to turn free-form text into titles,
    /// optionally excluding titles already shown so each batch brings something new.
    private func suggestTitles(for description: String, excluding seen: Set<String>) async throws -> [String] {
        guard case .available = SystemLanguageModel.default.availability else {
            throw DiscoveryError.unavailable
        }
        let session = LanguageModelSession()
        var prompt = """
        You are a film and TV expert. A user will describe a movie or show they can't name, \
        or describe the mood/vibe they want to watch. Suggest real, existing, well-known titles \
        that best match. For a plot description, prioritize the single most likely exact match first, \
        then close alternatives. For a mood, return a varied spread. Only return real titles.

        User's description: "\(description)"
        """
        if !seen.isEmpty {
            // Keep the exclusion list bounded so we don't blow the context window.
            let exclude = seen.prefix(40).joined(separator: ", ")
            prompt += "\n\nDo NOT repeat any of these already-suggested titles: \(exclude)."
        }
        let response = try await session.respond(to: prompt, generating: MovieSuggestions.self)
        return response.content.titles
    }
}

enum DiscoveryError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "On-device intelligence isn't available on this device. It requires Apple Intelligence to be enabled."
        }
    }
}

/// A simple wrapping chip layout for the example prompts.
private struct FlowChips: View {
    let items: [String]
    let onTap: (String) -> Void

    var body: some View {
        FlexibleWrap(items: items, spacing: 8) { item in
            Button { onTap(item) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.gold)
                    Text(item)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.textPrimary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.surface, in: Capsule())
                .overlay(Capsule().stroke(Theme.gold.opacity(0.25), lineWidth: 1))
            }
            .buttonStyle(PressableButtonStyle())
        }
    }
}

/// Lightweight flow layout that wraps chips onto multiple lines.
private struct FlexibleWrap<Content: View>: View {
    let items: [String]
    let spacing: CGFloat
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        Layout(spacing: spacing) {
            ForEach(items, id: \.self) { content($0) }
        }
    }

    /// A minimal flow layout (SwiftUI `Layout`) that places items left-to-right, wrapping.
    private struct Layout: SwiftUI.Layout {
        var spacing: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let maxWidth = proposal.width ?? .infinity
            var rowWidth: CGFloat = 0
            var rowHeight: CGFloat = 0
            var totalHeight: CGFloat = 0
            var totalWidth: CGFloat = 0
            for subview in subviews {
                let size = subview.sizeThatFits(.unspecified)
                if rowWidth + size.width > maxWidth, rowWidth > 0 {
                    totalHeight += rowHeight + spacing
                    totalWidth = max(totalWidth, rowWidth - spacing)
                    rowWidth = 0
                    rowHeight = 0
                }
                rowWidth += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            totalHeight += rowHeight
            totalWidth = max(totalWidth, rowWidth - spacing)
            return CGSize(width: min(totalWidth, maxWidth), height: totalHeight)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            var x = bounds.minX
            var y = bounds.minY
            var rowHeight: CGFloat = 0
            for subview in subviews {
                let size = subview.sizeThatFits(.unspecified)
                if x + size.width > bounds.maxX, x > bounds.minX {
                    x = bounds.minX
                    y += rowHeight + spacing
                    rowHeight = 0
                }
                subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
        }
    }
}
