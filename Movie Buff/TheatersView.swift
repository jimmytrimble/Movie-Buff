import SwiftUI

// MARK: - Theaters (Communities) tab

/// The "Theaters" tab: discover and join movie/TV communities. Free with limits.
/// Chat, posts, and moderation land in later milestones.
struct TheatersView: View {
    @Environment(AuthStore.self) private var auth

    @State private var suggested: [CommunityDTO] = []
    @State private var all: [CommunityDTO] = []
    @State private var proposals: [CommunityProposalDTO] = []
    @State private var showingPropose = false
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let service = CommunityService()

    private var filteredAll: [CommunityDTO] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.lowercased().contains(q) || $0.category.lowercased().contains(q) }
    }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            if auth.isGuest {
                ScrollView {
                    PremiumUpsell(
                        title: "Sign in to join communities",
                        message: "Find your people and watch together — never watch alone."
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
                    Image(systemName: "theatermasks.fill").foregroundStyle(Theme.accent)
                    Text("Theaters").font(.sectionTitle).foregroundStyle(Theme.textPrimary)
                }
            }
            ToolbarItem(placement: .topBarTrailing) { ProfileToolbarButton() }
        }
        .navigationDestination(for: CommunityDTO.self) { community in
            CommunityDetailView(community: community)
        }
        .navigationDestination(for: MovieSummary.self) { movie in
            MovieDetailView(imdbID: movie.imdbID)
        }
        .task { if !auth.isGuest { await load() } }
        .sheet(isPresented: $showingPropose) {
            ProposeCommunitySheet(
                categories: Array(Set(all.map(\.category))).sorted()
            ) { proposal in
                proposals.insert(proposal, at: 0)
            }
        }
    }

    // MARK: - Proposals (Phase 1b)

    /// User-proposed communities gathering votes, plus the door to propose your own.
    private var proposalsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader("Up for a vote")
                Spacer()
                Button { showingPropose = true } label: {
                    Label("Propose", systemImage: "lightbulb.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Theme.accentGradient, in: Capsule())
                }
                .buttonStyle(PressableButtonStyle())
            }
            if proposals.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "lightbulb.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.gold)
                        .frame(width: 36, height: 36)
                        .background(Theme.gold.opacity(0.12), in: Circle())
                    Text("Dreaming of a community we don't have yet? Propose it — it goes live once 5 people vote for it.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle(cornerRadius: 14)
            } else {
                ForEach(proposals) { proposal in
                    CommunityProposalRow(
                        proposal: proposal,
                        onVote: { Task { await vote(proposal) } },
                        onWithdraw: proposal.isMine ? { Task { await withdraw(proposal) } } : nil
                    )
                }
            }
        }
    }

    private func vote(_ proposal: CommunityProposalDTO) async {
        do {
            let updated = try await service.voteProposal(proposal.id)
            if updated.votes >= updated.required {
                proposals.removeAll { $0.id == updated.id }
                Toasts.shared.show("🎉 \(updated.name) is live — you're in!", icon: "party.popper.fill")
                await load()
            } else if let idx = proposals.firstIndex(where: { $0.id == updated.id }) {
                proposals[idx] = updated
            }
            Haptics.light()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func withdraw(_ proposal: CommunityProposalDTO) async {
        do {
            try await service.withdrawProposal(proposal.id)
            proposals.removeAll { $0.id == proposal.id }
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero
                searchBar

                if searchText.isEmpty, !suggested.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader("Suggested for you")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(suggested) { community in
                                    NavigationLink(value: community) {
                                        CommunityCoverCard(community: community)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                if searchText.isEmpty {
                    proposalsSection
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(searchText.isEmpty ? "All communities" : "Results",
                                  count: filteredAll.count)
                    if isLoading && all.isEmpty {
                        ListRowSkeleton(rows: 6)
                    } else {
                        ForEach(filteredAll) { community in
                            NavigationLink(value: community) {
                                CommunityRow(community: community)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let errorMessage, filteredAll.isEmpty {
                    EmptyStateView(
                        icon: "wifi.exclamationmark",
                        title: "Couldn't load communities",
                        message: errorMessage
                    )
                    .padding(.top, 12)
                }
            }
            .padding()
        }
        .refreshable { await load() }
    }

    private var hero: some View {
        TheatersMarquee(
            backdropURLs: (suggested + all)
                .compactMap { $0.coverImageURL.flatMap(URL.init(string:)) }
                .prefix(4)
                .map { $0 }
        )
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.textTertiary)
            TextField("", text: $searchText, prompt: Text("Search communities").foregroundColor(.gray))
                .foregroundStyle(Theme.textPrimary)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(Theme.fill, in: Capsule())
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        async let suggestedTask = try? await service.suggested()
        async let allTask = try? await service.list()
        async let proposalsTask = try? await service.proposals()
        let (s, a, p) = await (suggestedTask, allTask, proposalsTask)
        if let s { suggested = s }
        if let a { all = a }
        if let p { proposals = p }
        if a == nil && all.isEmpty {
            errorMessage = "Couldn't load communities. Pull to refresh."
        } else {
            errorMessage = nil
        }
    }
}

// MARK: - Cards

/// Cover fill for a community: the provided image URL when set, otherwise a generated
/// color gradient + themed icon. Reused by the rail card, list swatch, and detail banner.
struct CommunityCoverBackground: View {
    let community: CommunityDTO
    var iconSize: CGFloat
    var iconOpacity: Double = 1.0

    var body: some View {
        if let url = community.coverImageURL.flatMap({ URL(string: $0) }) {
            CachedAsyncImage(url: url) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    generated
                }
            }
        } else {
            generated
        }
    }

    private var generated: some View {
        ZStack {
            CommunityArt.gradient(community.coverColorHex)
            Image(systemName: CommunityArt.icon(slug: community.slug, category: community.category))
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.white.opacity(iconOpacity))
        }
    }
}

/// Large cover card used in the "Suggested" rail.
private struct CommunityCoverCard: View {
    let community: CommunityDTO

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CommunityCoverBackground(community: community, iconSize: 92, iconOpacity: 0.18)
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 3) {
                if community.isOfficial {
                    Text("OFFICIAL").font(.system(size: 9, weight: .heavy)).tracking(1)
                        .foregroundStyle(.white.opacity(0.9))
                }
                Text(community.name).font(.headline).foregroundStyle(.white).lineLimit(1)
                Text("\(community.memberCount) member\(community.memberCount == 1 ? "" : "s")")
                    .font(.caption2).foregroundStyle(.white.opacity(0.85))
            }
            .padding(12)
        }
        .frame(width: 210, height: 125)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Flat list row for the "All communities" list.
private struct CommunityRow: View {
    let community: CommunityDTO

    var body: some View {
        HStack(spacing: 12) {
            CommunityCoverBackground(community: community, iconSize: 24)
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(community.name)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if community.isOfficial {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.gold)
                    }
                }
                Text("\(community.category) · \(community.memberCount) member\(community.memberCount == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if community.isMember {
                Text("Joined")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.fill, in: Capsule())
            } else {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(10)
        .cardStyle(cornerRadius: 16)
    }
}

// MARK: - Proposals (Phase 1b)

/// A proposed community: swatch, pitch, and a vote control with progress toward go-live.
private struct CommunityProposalRow: View {
    let proposal: CommunityProposalDTO
    let onVote: () -> Void
    let onWithdraw: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(CommunityArt.gradient(proposal.coverColorHex))
                    .frame(width: 44, height: 44)
                Image(systemName: "lightbulb.fill")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.9))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(proposal.name)
                    .font(.subheadline.weight(.bold)).foregroundStyle(Theme.textPrimary)
                Text(proposal.description)
                    .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
                HStack(spacing: 8) {
                    ProgressView(value: Double(min(proposal.votes, proposal.required)),
                                 total: Double(max(1, proposal.required)))
                        .tint(Theme.gold)
                        .frame(maxWidth: 80)
                    Text("\(proposal.votes)/\(proposal.required) · by \(proposal.creatorName)")
                        .font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                if proposal.isAwaitingReview {
                    Label(
                        proposal.votes >= proposal.required
                            ? "Goes live after a mod approves it"
                            : "Awaiting mod approval",
                        systemImage: "checkmark.shield"
                    )
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textTertiary)
                }
            }
            Spacer(minLength: 8)
            Button(action: onVote) {
                VStack(spacing: 2) {
                    Image(systemName: proposal.iVoted ? "checkmark" : "arrowshape.up.fill")
                    Text(proposal.iVoted ? "Voted" : "Vote")
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(proposal.iVoted ? Theme.gold : Theme.onAccent)
                .frame(width: 52, height: 46)
                .background(proposal.iVoted
                            ? AnyShapeStyle(Theme.gold.opacity(0.14))
                            : AnyShapeStyle(Theme.accentGradient),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .cardStyle(cornerRadius: 14)
        .contextMenu {
            if let onWithdraw {
                Button(role: .destructive, action: onWithdraw) {
                    Label("Withdraw proposal", systemImage: "trash")
                }
            }
        }
    }
}

/// Pitch a new community. It opens for everyone once 5 people vote for it.
private struct ProposeCommunitySheet: View {
    let categories: [String]
    let onCreated: (CommunityProposalDTO) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var category = ""
    @State private var pitch = ""
    @State private var isWorking = false

    private let service = CommunityService()
    private var options: [String] {
        categories.isEmpty ? ["Franchise", "Genre", "Movies", "TV Shows"] : categories
    }
    private var canSubmit: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3
            && pitch.trimmingCharacters(in: .whitespacesAndNewlines).count >= 10
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Pitch a community you wish existed. It goes live for everyone — with you as its owner — once 5 people vote for it and a moderator approves it.")
                            .font(.subheadline).foregroundStyle(Theme.textSecondary)

                        TextField("", text: $name,
                                  prompt: Text("Name — e.g. “Korean Thrillers”").foregroundColor(.gray))
                            .padding(14)
                            .cardStyle(cornerRadius: 12)
                            .foregroundStyle(Theme.textPrimary)

                        HStack {
                            Text("Category").font(.subheadline).foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Picker("Category", selection: $category) {
                                ForEach(options, id: \.self) { Text($0).tag($0) }
                            }
                            .pickerStyle(.menu)
                            .tint(Theme.accent)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .cardStyle(cornerRadius: 12)

                        TextField("", text: $pitch,
                                  prompt: Text("What's it about, and who's it for?").foregroundColor(.gray),
                                  axis: .vertical)
                            .lineLimit(3...6)
                            .padding(14)
                            .cardStyle(cornerRadius: 12)
                            .foregroundStyle(Theme.textPrimary)

                        Button { submit() } label: {
                            Group {
                                if isWorking { ProgressView().tint(Theme.onAccent) }
                                else { Label("Put it up for a vote", systemImage: "lightbulb.fill") }
                            }
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(canSubmit ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.fill),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(canSubmit ? Theme.onAccent : Theme.textTertiary)
                        }
                        .buttonStyle(PressableButtonStyle())
                        .disabled(!canSubmit || isWorking)

                        Text("Proposals follow the community guidelines and are reviewed by our team.")
                            .font(.caption2).foregroundStyle(Theme.textTertiary)
                    }
                    .padding()
                }
            }
            .navigationTitle("Propose a community")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Theme.accent)
                }
            }
            .onAppear { if category.isEmpty { category = options.first ?? "Community" } }
        }
    }

    private func submit() {
        guard canSubmit, !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            // Same on-device screen the chat uses — catch obvious bad-faith pitches early.
            if await ContentScreen.shouldBlock(name + "\n" + pitch) {
                Toasts.shared.show("Let's keep it friendly — try a different name or pitch.", icon: "hand.raised")
                return
            }
            do {
                let proposal = try await service.propose(
                    name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    description: pitch.trimmingCharacters(in: .whitespacesAndNewlines),
                    category: category
                )
                onCreated(proposal)
                Toasts.shared.show("Your proposal is up — rally 4 more votes!", icon: "lightbulb.fill")
                dismiss()
            } catch {
                Toasts.shared.showError(error)
            }
        }
    }
}

struct CommunityReportSheet: View {
    let communityName: String
    let onSubmit: (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    private let reasons = [
        "Hate speech or harassment",
        "Sexual or explicit content",
        "Violence or dangerous content",
        "Spam or scams",
        "Misinformation",
        "Other",
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Why are you reporting \(communityName)?")
                            .font(.subheadline).foregroundStyle(Theme.textSecondary)
                            .padding(.bottom, 4)
                        ForEach(reasons, id: \.self) { reason in
                            Button {
                                Task { await onSubmit(reason); dismiss() }
                            } label: {
                                HStack {
                                    Text(reason).foregroundStyle(Theme.textPrimary).font(.subheadline)
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(Theme.textTertiary).font(.caption)
                                }
                                .flatListRow(inset: 0)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Report community")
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
}

// MARK: - Community artwork

/// Themed cover art for communities: a brand-colored gradient plus a fitting icon.
/// (We can't legally use franchise imagery, so each community gets a distinct,
/// copyright-safe generated cover.)
enum CommunityArt {
    static func icon(slug: String, category: String) -> String {
        switch slug {
        case "marvel":        return "bolt.fill"
        case "star-wars":     return "sparkles"
        case "hunger-games":  return "flame.fill"
        case "silo":          return "building.2.fill"
        case "rom-coms":      return "heart.fill"
        case "horror":        return "moon.fill"
        case "comedy":        return "face.smiling.fill"
        case "sci-fi":        return "atom"
        case "thriller":      return "eye.fill"
        case "anime":         return "star.fill"
        case "a24-indie":     return "film.fill"
        case "classics":      return "film.stack.fill"
        default:              return categoryIcon(category)
        }
    }

    static func categoryIcon(_ category: String) -> String {
        switch category.lowercased() {
        case "romance":            return "heart.fill"
        case "horror":             return "moon.fill"
        case "comedy":             return "face.smiling.fill"
        case "sci-fi":             return "atom"
        case "thriller":           return "eye.fill"
        case "anime":              return "star.fill"
        case "fantasy":            return "wand.and.stars"
        case "superhero":          return "bolt.fill"
        case "indie", "studio":    return "film.fill"
        case "classics":           return "film.stack.fill"
        default:                   return "popcorn.fill"
        }
    }

    static func gradient(_ hex: String) -> LinearGradient {
        LinearGradient(
            colors: [Color(communityHex: hex, scale: 1.08), Color(communityHex: hex, scale: 0.62)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }
}

extension Color {
    /// Builds a color from a 6-digit hex string (no leading '#'), optionally scaling
    /// brightness (`scale` > 1 lightens, < 1 darkens) for gradients.
    init(communityHex hex: String, scale: Double = 1.0) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = min(1, Double((value >> 16) & 0xFF) / 255 * scale)
        let g = min(1, Double((value >> 8) & 0xFF) / 255 * scale)
        let b = min(1, Double(value & 0xFF) / 255 * scale)
        self = Color(red: r, green: g, blue: b)
    }
}

// MARK: - Theaters marquee hero

/// The Theaters tab's cinematic header: drifting community backdrops behind the
/// headline (a gold sparkle stage until covers load). Mirrors the Party marquee.
struct TheatersMarquee: View {
    let backdropURLs: [URL]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            backdrop
                .frame(height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            LinearGradient(colors: [.clear, .black.opacity(0.74)],
                           startPoint: .top, endPoint: .bottom)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            VStack(alignment: .leading, spacing: 3) {
                Text("NEVER WATCH ALONE")
                    .font(.caption2.weight(.heavy)).tracking(2)
                    .foregroundStyle(Theme.gold)
                Text("Find your people")
                    .font(.system(.title2, design: .rounded).weight(.black))
                    .foregroundStyle(.white)
                Text("Communities, live chat, audio rooms & premiere nights.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
            }
            .padding(14)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 5).repeatForever(autoreverses: true)) { drift = true }
        }
    }

    @ViewBuilder
    private var backdrop: some View {
        if backdropURLs.isEmpty {
            ZStack {
                LinearGradient(colors: [Color(red: 0.13, green: 0.09, blue: 0.02),
                                        Color(red: 0.05, green: 0.03, blue: 0.01)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                ForEach(0..<5, id: \.self) { i in
                    Image(systemName: i.isMultiple(of: 2) ? "theatermasks.fill" : "sparkles")
                        .font(.system(size: [32, 20, 26, 18, 24][i]))
                        .foregroundStyle(Theme.gold.opacity(0.22))
                        .offset(x: [-125, -45, 25, 90, 140][i],
                                y: [-26, 32, -40, 18, -8][i] + (drift ? [5, -7, 6, -5, 7][i] : 0))
                }
            }
        } else {
            GeometryReader { geo in
                HStack(spacing: 8) {
                    ForEach(Array(backdropURLs.enumerated()), id: \.offset) { i, url in
                        CachedAsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Rectangle().fill(Theme.fill)
                        }
                        .frame(width: geo.size.width / CGFloat(max(1, backdropURLs.count)) + 24,
                               height: geo.size.height + 24)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .rotationEffect(.degrees(i.isMultiple(of: 2) ? -2.5 : 2.5))
                        .offset(y: (i.isMultiple(of: 2) ? 6 : -4) + (drift ? (i.isMultiple(of: 2) ? -3 : 3) : 0))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .background(Color.black)
            }
        }
    }
}
