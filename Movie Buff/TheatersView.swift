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
                Text("Dreaming of a community we don't have yet? Propose it — it goes live once 5 people vote for it.")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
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

                VStack(alignment: .leading, spacing: 0) {
                    SectionHeader(searchText.isEmpty ? "All communities" : "Results",
                                  count: filteredAll.count)
                        .padding(.bottom, 4)
                    if isLoading && all.isEmpty {
                        ProgressView().tint(Theme.accent).frame(maxWidth: .infinity).padding(.top, 30)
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
                    Label(errorMessage, systemImage: "wifi.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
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
private struct CommunityCoverBackground: View {
    let community: CommunityDTO
    var iconSize: CGFloat
    var iconOpacity: Double = 1.0

    var body: some View {
        if let url = community.coverImageURL.flatMap({ URL(string: $0) }) {
            AsyncImage(url: url) { phase in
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
            CommunityCoverBackground(community: community, iconSize: 18)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(community.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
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
        .flatListRow(inset: 56)
    }
}

// MARK: - Detail

struct CommunityDetailView: View {
    let community: CommunityDTO

    @Environment(AuthStore.self) private var auth

    @State private var current: CommunityDTO
    @State private var isWorking = false
    @State private var showingLeaveConfirm = false
    @State private var showingJoinGuidelines = false
    @State private var showingReport = false

    @State private var rooms: [CommunityRoomDTO] = []
    @State private var events: [CommunityEventDTO] = []
    @State private var parties: [WatchPartyDTO] = []
    /// A community party the user just opened/joined — pushes the swiping session.
    @State private var activeParty: WatchPartyDTO?
    @State private var isPartyWorking = false
    @State private var showingPlanEvent = false
    @State private var showingCreateRoom = false
    @State private var showingPaywall = false
    @State private var paywallReason = "Audio rooms are a Premium feature."
    @State private var activeRoom: JoinRoomResponse?
    /// Room created from the sheet, presented once the sheet finishes dismissing.
    @State private var pendingRoom: JoinRoomResponse?
    @State private var activeRoomIsHost = false

    private let service = CommunityService()

    init(community: CommunityDTO) {
        self.community = community
        _current = State(initialValue: community)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                banner
                joinButton
                if current.isMember {
                    chatSection
                    eventsSection
                    partiesSection
                    roomsSection
                }
                section(title: "About") {
                    Text(current.description).font(.subheadline).foregroundStyle(Theme.textPrimary)
                }
                section(title: "Community guidelines") {
                    Text(current.guidelines).font(.caption).foregroundStyle(Theme.textSecondary)
                }
                if !current.isMember {
                    comingSoon
                }
            }
            .padding()
        }
        .background(Theme.backgroundGradient.ignoresSafeArea())
        .navigationTitle(current.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showingReport = true
                    } label: {
                        Label("Report community", systemImage: "flag")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").foregroundStyle(Theme.accent)
                }
            }
        }
        .confirmationDialog("Leave \(current.name)?", isPresented: $showingLeaveConfirm, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { Task { await setMembership(join: false) } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showingJoinGuidelines) {
            CommunityGuidelinesSheet(community: current) {
                await agreeAndJoin()
            }
        }
        .sheet(isPresented: $showingReport) {
            CommunityReportSheet(communityName: current.name) { reason in
                await submitReport(reason)
            }
        }
        .sheet(isPresented: $showingCreateRoom, onDismiss: {
            // Present the room only after the sheet is fully gone — starting a
            // fullScreenCover while a sheet is still up gets silently dropped.
            if let pending = pendingRoom {
                pendingRoom = nil
                activeRoom = pending
            }
        }) {
            CreateRoomSheet { title in await createRoom(title) }
        }
        .sheet(isPresented: $showingPaywall) {
            PaywallView(reason: paywallReason)
        }
        .navigationDestination(item: $activeParty) { party in
            if let uid = auth.user?.id {
                WatchPartyRootView(party: party, currentUserID: uid)
            }
        }
        .sheet(isPresented: $showingPlanEvent) {
            PlanPremiereSheet { title, imdbID, poster, startsAt in
                await createEvent(movieTitle: title, imdbID: imdbID, posterURL: poster, startsAt: startsAt)
            }
        }
        .fullScreenCover(item: $activeRoom) { room in
            AudioRoomView(
                communityID: current.id,
                communityName: current.name,
                join: room,
                isHost: activeRoomIsHost,
                onClose: { Task { await loadRooms() } }
            )
        }
        .task {
            await refresh()
            await loadRooms()
            await loadEvents()
            await loadParties()
        }
    }

    // MARK: - Premiere nights

    private var eventsSection: some View {
        section(title: "Premiere nights") {
            VStack(alignment: .leading, spacing: 10) {
                if events.isEmpty {
                    Text("Pick a night, pick a movie, and press play together — audio rooms make it a party.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                } else {
                    ForEach(events) { event in
                        PremiereEventRow(
                            event: event,
                            onRSVP: { Task { await toggleRSVP(event) } },
                            onCancel: event.canDelete ? { Task { await cancelEvent(event) } } : nil
                        )
                    }
                }
                Button { showingPlanEvent = true } label: {
                    Label("Plan a premiere night", systemImage: "calendar.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(Theme.textPrimary)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    private func loadEvents() async {
        guard current.isMember else { return }
        events = (try? await service.listEvents(current.id)) ?? events
    }

    private func createEvent(movieTitle: String, imdbID: String?, posterURL: String?, startsAt: Date) async {
        do {
            let created = try await service.createEvent(
                current.id, movieTitle: movieTitle, imdbID: imdbID,
                posterURL: posterURL, startsAt: startsAt
            )
            events.append(created)
            events.sort { $0.startsAt < $1.startsAt }
            Toasts.shared.show("Premiere night planned — the community can RSVP now.", icon: "calendar.badge.checkmark")
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func toggleRSVP(_ event: CommunityEventDTO) async {
        do {
            let updated = try await service.toggleRSVP(current.id, eventID: event.id)
            if let idx = events.firstIndex(where: { $0.id == event.id }) {
                events[idx] = updated
            }
            Haptics.light()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func cancelEvent(_ event: CommunityEventDTO) async {
        do {
            try await service.deleteEvent(current.id, eventID: event.id)
            events.removeAll { $0.id == event.id }
        } catch {
            Toasts.shared.showError(error)
        }
    }

    // MARK: - Community watch parties

    private var partiesSection: some View {
        section(title: "Watch parties") {
            VStack(alignment: .leading, spacing: 10) {
                if parties.isEmpty {
                    Text("Can't pick a movie? Start an open party — any member can hop in and swipe until you all match.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                } else {
                    ForEach(parties) { party in
                        communityPartyRow(party)
                    }
                }
                Button { startCommunityParty() } label: {
                    Group {
                        if isPartyWorking { ProgressView().tint(Theme.textPrimary) }
                        else { Label("Start a watch party", systemImage: "popcorn.fill") }
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(Theme.textPrimary)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(isPartyWorking)
            }
        }
    }

    private func communityPartyRow(_ party: WatchPartyDTO) -> some View {
        let iAmIn = party.myStatusEnum == .ready || party.isHost
        let swiping = party.readyParticipants.count
        return Button { openOrJoinParty(party, iAmIn: iAmIn) } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Theme.accentGradient).frame(width: 40, height: 40)
                    Image(systemName: "popcorn.fill").font(.headline).foregroundStyle(Theme.onAccent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(party.hostLabel)'s party")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                    Text(party.statusEnum == .matched
                         ? "They found their movie 🎬"
                         : "\(swiping) swiping · \(party.genre?.capitalized ?? "Surprise mix")")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                if party.statusEnum != .matched || iAmIn {
                    Text(iAmIn ? "Open" : "Join")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(iAmIn ? Theme.textPrimary : Theme.onAccent)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(iAmIn ? AnyShapeStyle(Theme.fill) : AnyShapeStyle(Theme.accentGradient),
                                    in: Capsule())
                }
            }
            .flatListRow(inset: 0)
        }
        .buttonStyle(.plain)
        .disabled(isPartyWorking || (party.statusEnum == .matched && !iAmIn))
    }

    private func loadParties() async {
        guard current.isMember else { return }
        parties = (try? await service.listParties(current.id)) ?? parties
    }

    private func startCommunityParty() {
        guard auth.isPremium else {
            paywallReason = "Watch parties are a Premium feature."
            showingPaywall = true
            return
        }
        isPartyWorking = true
        Task {
            defer { isPartyWorking = false }
            do {
                let party = try await service.createParty(current.id, genre: nil)
                if let idx = parties.firstIndex(where: { $0.id == party.id }) {
                    parties[idx] = party   // server handed back an existing live party
                } else {
                    parties.insert(party, at: 0)
                }
                activeParty = party
            } catch {
                Toasts.shared.showError(error)
            }
        }
    }

    private func openOrJoinParty(_ party: WatchPartyDTO, iAmIn: Bool) {
        guard auth.isPremium else {
            paywallReason = "Watch parties are a Premium feature."
            showingPaywall = true
            return
        }
        isPartyWorking = true
        Task {
            defer { isPartyWorking = false }
            do {
                let fresh = iAmIn
                    ? party
                    : try await service.joinParty(current.id, partyID: party.id)
                if let idx = parties.firstIndex(where: { $0.id == fresh.id }) {
                    parties[idx] = fresh
                }
                activeParty = fresh
                Haptics.light()
            } catch {
                Toasts.shared.showError(error)
            }
        }
    }

    // MARK: - Audio rooms

    private var roomsSection: some View {
        section(title: "Live audio rooms") {
            VStack(alignment: .leading, spacing: 10) {
                if rooms.isEmpty {
                    Text("No rooms are live right now. Start one to talk and watch together.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                } else {
                    ForEach(rooms) { room in
                        Button { startJoin(room) } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle().fill(Theme.accentGradient).frame(width: 40, height: 40)
                                    Image(systemName: "waveform").font(.headline).foregroundStyle(Theme.onAccent)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(room.title).font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    Text("Hosted by \(room.hostName)").font(.caption).foregroundStyle(Theme.textSecondary)
                                }
                                Spacer()
                                Label("LIVE", systemImage: "dot.radiowaves.left.and.right")
                                    .font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
                            }
                            .flatListRow(inset: 0)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button { startCreateRoom() } label: {
                    Label("Start a room", systemImage: "mic.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(Theme.textPrimary)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    private var banner: some View {
        ZStack(alignment: .bottomLeading) {
            CommunityCoverBackground(community: current, iconSize: 150, iconOpacity: 0.16)
            LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                if current.isOfficial {
                    Label("Official community", systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.bold)).foregroundStyle(.white)
                }
                Text(current.name).font(.title.weight(.black)).foregroundStyle(.white)
                Text("\(current.category) · \(current.memberCount) member\(current.memberCount == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.white.opacity(0.85))
            }
            .padding(16)
        }
        .frame(height: 160)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var joinButton: some View {
        if current.isMember {
            Button { showingLeaveConfirm = true } label: {
                Label("Joined", systemImage: "checkmark")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(Theme.textPrimary)
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(isWorking)
        } else {
            Button { showingJoinGuidelines = true } label: {
                Group {
                    if isWorking { ProgressView().tint(Theme.onAccent) }
                    else { Label("Join", systemImage: "plus") }
                }
                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(Theme.onAccent)
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(isWorking)
        }
    }

    private var comingSoon: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Live chat for members", systemImage: "bubble.left.and.bubble.right.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
            Text("Join to chat live with members. Anyone who breaks the guidelines can be reported, blocked, and removed.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
    }

    /// Prominent doorway into the live chat — the community's main hangout.
    private var chatSection: some View {
        NavigationLink {
            CommunityChatView(community: current)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Theme.accentGradient).frame(width: 44, height: 44)
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.headline).foregroundStyle(Theme.onAccent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Community chat")
                        .font(.subheadline.weight(.bold)).foregroundStyle(Theme.textPrimary)
                    Text("Talk movies live with \(current.memberCount) member\(current.memberCount == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold)).foregroundStyle(Theme.textSecondary)
            }
            .padding(14)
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

    @ViewBuilder
    private func section<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.sectionTitle).foregroundStyle(Theme.textPrimary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func refresh() async {
        if let fresh = try? await service.get(current.id) { current = fresh }
    }

    private func setMembership(join: Bool) async {
        isWorking = true
        defer { isWorking = false }
        do {
            if join {
                current = try await service.join(current.id)
            } else {
                try await service.leave(current.id)
                current = try await service.get(current.id)
            }
            Haptics.success()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    /// Join + record guidelines acceptance in one step (required before participating).
    private func agreeAndJoin() async {
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await service.join(current.id)
            current = try await service.acceptGuidelines(current.id)
            Haptics.success()
            await loadRooms()   // the rooms section appears as soon as they're a member
            await loadEvents()
            await loadParties()
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func submitReport(_ reason: String) async {
        do {
            try await service.report(current.id, reason: reason, targetType: "community")
            Toasts.shared.show("Thanks — your report was sent to our team.", icon: "checkmark.circle.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func loadRooms() async {
        guard current.isMember else { return }
        rooms = (try? await service.listRooms(current.id)) ?? []
    }

    private func startCreateRoom() {
        guard auth.isPremium else { showingPaywall = true; return }
        showingCreateRoom = true
    }

    private func startJoin(_ room: CommunityRoomDTO) {
        guard auth.isPremium else { showingPaywall = true; return }
        Task {
            do {
                let join = try await service.joinRoom(current.id, roomID: room.id)
                activeRoomIsHost = room.isHost
                activeRoom = join
            } catch {
                Toasts.shared.showError(error)
            }
        }
    }

    private func createRoom(_ title: String) async {
        do {
            let join = try await service.createRoom(current.id, title: title)
            activeRoomIsHost = true
            pendingRoom = join   // presented by the create sheet's onDismiss
        } catch {
            Toasts.shared.showError(error)
        }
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
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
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
                        Text("Pitch a community you wish existed. It goes live for everyone — with you as its owner — once 5 people vote for it.")
                            .font(.subheadline).foregroundStyle(Theme.textSecondary)

                        TextField("", text: $name,
                                  prompt: Text("Name — e.g. “Korean Thrillers”").foregroundColor(.gray))
                            .padding(14)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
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
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline, lineWidth: 1))

                        TextField("", text: $pitch,
                                  prompt: Text("What's it about, and who's it for?").foregroundColor(.gray),
                                  axis: .vertical)
                            .lineLimit(3...6)
                            .padding(14)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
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

// MARK: - Guidelines & report sheets

/// Shown when joining a community — the member must accept the guidelines to continue.
private struct CommunityGuidelinesSheet: View {
    let community: CommunityDTO
    let onAgree: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Before you join \(community.name)")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("By joining, you agree to keep this a safe, respectful space and to follow the community guidelines:")
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                        Text(community.guidelines)
                            .font(.callout)
                            .foregroundStyle(Theme.textPrimary)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
                    }
                    .padding()
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task {
                        isWorking = true
                        await onAgree()
                        isWorking = false
                        dismiss()
                    }
                } label: {
                    Group {
                        if isWorking { ProgressView().tint(Theme.onAccent) }
                        else { Text("Agree & Join") }
                    }
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(Theme.onAccent)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(isWorking)
                .padding()
                .background(.ultraThinMaterial)
            }
            .navigationTitle("Community Guidelines")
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

/// Reason picker for reporting a community.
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

// MARK: - Audio rooms

/// Name a new audio room before going live.
private struct CreateRoomSheet: View {
    let onCreate: (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 16) {
                    Text("Start a live audio room where members can hop in to talk and watch together.")
                        .font(.subheadline).foregroundStyle(Theme.textSecondary)
                    TextField("Room title", text: $title)
                        .textFieldStyle(.plain)
                        .padding(14)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                }
                .padding()
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task {
                        isWorking = true
                        await onCreate(title.trimmingCharacters(in: .whitespacesAndNewlines))
                        isWorking = false
                        dismiss()
                    }
                } label: {
                    Group {
                        if isWorking { ProgressView().tint(Theme.onAccent) }
                        else { Label("Go live", systemImage: "mic.fill") }
                    }
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(Theme.onAccent)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(isWorking || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .padding()
                .background(.ultraThinMaterial)
            }
            .navigationTitle("New audio room")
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

/// Live audio room screen. The server mints a LiveKit token (`join`); `AudioRoomController`
/// connects with it, publishes the mic, and tracks who's in the room / speaking.
private struct AudioRoomView: View {
    let communityID: UUID
    let communityName: String
    let join: JoinRoomResponse
    let isHost: Bool
    let onClose: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var controller = AudioRoomController()
    @State private var isEnding = false
    @State private var reportTarget: RoomSpeaker?
    @State private var removeTarget: RoomSpeaker?

    private let service = CommunityService()
    private let columns = [GridItem(.adaptive(minimum: 92), spacing: 18)]

    /// Room host or community owner/moderator.
    private var canModerate: Bool { join.canModerate ?? isHost }

    private let reportReasons = [
        "Harassment or hate speech",
        "Sexual or explicit content",
        "Threats or dangerous behavior",
        "Spam or scams",
        "Other",
    ]

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.black, Theme.accent.opacity(0.25), Color.black],
                startPoint: .top, endPoint: .bottom
            ).ignoresSafeArea()

            VStack(spacing: 20) {
                header
                statusLine
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 22) {
                        ForEach(controller.speakers) { speaker in
                            if speaker.isLocal || speaker.userID == nil {
                                speakerTile(speaker)
                            } else {
                                speakerTile(speaker)
                                    .contextMenu { participantMenu(for: speaker) }
                            }
                        }
                    }
                    .padding(.top, 12)
                }
                if controller.speakers.count > 1 {
                    Text("Press and hold someone to \(canModerate ? "moderate or " : "")report them.")
                        .font(.caption2).foregroundStyle(.white.opacity(0.5))
                }
                controls
            }
            .padding()
        }
        .task { await connect() }
        .onChange(of: controller.endedMessage) { _, message in
            guard let message else { return }
            Toasts.shared.show(message, icon: "info.circle.fill")
            onClose()
            dismiss()
        }
        .confirmationDialog(
            "Report \(reportTarget?.name ?? "this person")?",
            isPresented: Binding(get: { reportTarget != nil }, set: { if !$0 { reportTarget = nil } }),
            titleVisibility: .visible,
            presenting: reportTarget
        ) { speaker in
            ForEach(reportReasons, id: \.self) { reason in
                Button(reason) { Task { await report(speaker, reason: reason) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Our team reviews every report. They won't know it was you.")
        }
        .confirmationDialog(
            "Remove \(removeTarget?.name ?? "this person")?",
            isPresented: Binding(get: { removeTarget != nil }, set: { if !$0 { removeTarget = nil } }),
            titleVisibility: .visible,
            presenting: removeTarget
        ) { speaker in
            Button("Remove from room", role: .destructive) {
                Task { await moderate(.remove, speaker) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("They'll be disconnected and can't rejoin this room.")
        }
    }

    /// Press-and-hold menu on another participant.
    @ViewBuilder
    private func participantMenu(for speaker: RoomSpeaker) -> some View {
        let isRoomHost = speaker.userID != nil && speaker.userID == join.hostID
        if canModerate && !isRoomHost {
            if speaker.canSpeak {
                Button {
                    Task { await moderate(.mute, speaker) }
                } label: {
                    Label("Mute \(speaker.name)", systemImage: "mic.slash")
                }
            } else {
                Button {
                    Task { await moderate(.unmute, speaker) }
                } label: {
                    Label("Allow to speak", systemImage: "mic")
                }
            }
            Button(role: .destructive) {
                removeTarget = speaker
            } label: {
                Label("Remove from room", systemImage: "person.fill.xmark")
            }
        }
        Button {
            reportTarget = speaker
        } label: {
            Label("Report", systemImage: "flag")
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        switch controller.status {
        case .connecting:
            Label("Connecting…", systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption).foregroundStyle(.white.opacity(0.7))
        case .reconnecting:
            Label("Reconnecting…", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption).foregroundStyle(.white.opacity(0.7))
        case .connected:
            Label("\(controller.speakers.count) in the room", systemImage: "person.2.fill")
                .font(.caption).foregroundStyle(.white.opacity(0.7))
        case .disconnected:
            Label("Disconnected", systemImage: "wifi.slash")
                .font(.caption).foregroundStyle(.white.opacity(0.7))
        }
    }

    private var header: some View {
        VStack(spacing: 4) {
            Text(join.title).font(.title2.weight(.bold)).foregroundStyle(.white)
            Text(communityName).font(.caption).foregroundStyle(.white.opacity(0.7))
        }
        .padding(.top, 8)
    }

    /// Avatar circle with initial; glows gold while the person is speaking.
    private func speakerTile(_ speaker: RoomSpeaker) -> some View {
        VStack(spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Circle()
                    .fill(speaker.isLocal ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.15)))
                    .frame(width: 76, height: 76)
                    .overlay(
                        Text(String(speaker.name.prefix(1)).uppercased())
                            .font(.title.weight(.bold))
                            .foregroundStyle(speaker.isLocal ? Theme.onAccent : .white)
                    )
                    .overlay(
                        Circle()
                            .stroke(Theme.accent, lineWidth: speaker.isSpeaking ? 3 : 0)
                            .padding(-4)
                    )
                    .animation(.easeOut(duration: 0.2), value: speaker.isSpeaking)

                if speaker.isMuted {
                    Image(systemName: "mic.slash.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(Color.black.opacity(0.75), in: Circle())
                }
            }
            Text(speaker.isLocal ? (isHost ? "You (host)" : "You") : speaker.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if !speaker.canSpeak {
                Text("Muted by host")
                    .font(.caption2).foregroundStyle(.white.opacity(0.6))
            } else if !speaker.isLocal, speaker.userID != nil, speaker.userID == join.hostID {
                Text("Host")
                    .font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 28) {
            Button {
                Haptics.light()
                Task { await controller.toggleMute() }
            } label: {
                VStack(spacing: 6) {
                    controlIcon(controller.isMuted ? "mic.slash.fill" : "mic.fill",
                                tint: controller.isMuted ? .white : Theme.onAccent,
                                bg: controller.isMuted ? Color.white.opacity(0.15) : Theme.accent)
                    Text(!controller.canSpeak ? "Muted by host" : (controller.isMuted ? "Unmute" : "Mute"))
                        .font(.caption).foregroundStyle(.white.opacity(0.8))
                }
            }
            .disabled(controller.status != .connected || !controller.canSpeak)
            .opacity(controller.canSpeak ? 1 : 0.5)

            Button { leave() } label: {
                VStack(spacing: 6) {
                    controlIcon("phone.down.fill", tint: .white, bg: Color.white.opacity(0.22))
                    Text(isHost ? "End" : "Leave").font(.caption).foregroundStyle(.white.opacity(0.8))
                }
            }
            .disabled(isEnding)
        }
        .padding(.bottom, 12)
    }

    private func controlIcon(_ name: String, tint: Color, bg: Color) -> some View {
        Image(systemName: name)
            .font(.title2).foregroundStyle(tint)
            .frame(width: 64, height: 64)
            .background(bg, in: Circle())
    }

    private func connect() async {
        do {
            try await controller.connect(url: join.serverURL, token: join.token)
        } catch {
            // Don't leave the user stranded on "Connecting…" — report and close.
            Toasts.shared.showError(error)
            await controller.disconnect()
            onClose()
            dismiss()
        }
    }

    private func moderate(_ action: CommunityService.RoomModeration, _ speaker: RoomSpeaker) async {
        guard let userID = speaker.userID else { return }
        do {
            try await service.moderate(action, userID: userID, communityID: communityID, roomID: join.roomID)
            Haptics.success()
            switch action {
            case .mute: Toasts.shared.show("\(speaker.name) was muted.", icon: "mic.slash.fill")
            case .unmute: Toasts.shared.show("\(speaker.name) can speak again.", icon: "mic.fill")
            case .remove: Toasts.shared.show("\(speaker.name) was removed.", icon: "person.fill.xmark")
            }
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func report(_ speaker: RoomSpeaker, reason: String) async {
        guard let userID = speaker.userID else { return }
        do {
            try await service.report(
                communityID,
                reason: "Audio room \"\(join.title)\": \(reason)",
                targetType: "user",
                targetUserID: userID
            )
            Toasts.shared.show("Thanks — your report was sent to our team.", icon: "checkmark.circle.fill")
        } catch {
            Toasts.shared.showError(error)
        }
    }

    private func leave() {
        Task {
            await controller.disconnect()
            if isHost {
                isEnding = true
                try? await service.endRoom(communityID, roomID: join.roomID)
                isEnding = false
            }
            onClose()
            dismiss()
        }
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

// MARK: - Premiere nights (rows + planner)

/// One scheduled community screening: poster, when, who's in, RSVP.
struct PremiereEventRow: View {
    let event: CommunityEventDTO
    let onRSVP: () -> Void
    var onCancel: (() -> Void)?

    @State private var confirmingCancel = false

    var body: some View {
        HStack(spacing: 12) {
            poster

            VStack(alignment: .leading, spacing: 3) {
                if event.isLive {
                    Label("HAPPENING NOW", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(Theme.gold)
                } else {
                    Text(event.startsAt.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().hour().minute()))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.gold)
                }
                Text(event.movieTitle)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                Text("\(event.goingCount) going · by \(event.hostName)")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }

            Spacer()

            Button(action: onRSVP) {
                Text(event.isGoing ? "Going ✓" : "RSVP")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(event.isGoing ? AnyShapeStyle(Theme.fill) : AnyShapeStyle(Theme.accentGradient),
                                in: Capsule())
                    .foregroundStyle(event.isGoing ? Theme.textPrimary : Theme.onAccent)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(
            event.isLive ? AnyShapeStyle(Theme.gold.opacity(0.10)) : AnyShapeStyle(Theme.surface),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(event.isLive ? Theme.gold.opacity(0.5) : Theme.divider, lineWidth: 1)
        )
        .contextMenu {
            if onCancel != nil {
                Button(role: .destructive) { confirmingCancel = true } label: {
                    Label("Cancel premiere night", systemImage: "calendar.badge.minus")
                }
            }
        }
        .confirmationDialog("Cancel this premiere night?", isPresented: $confirmingCancel, titleVisibility: .visible) {
            Button("Cancel it", role: .destructive) { onCancel?() }
            Button("Keep it", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var poster: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        Group {
            if let imdbID = event.imdbID {
                NavigationLink(value: MovieSummary(
                    title: event.movieTitle, year: nil, imdbID: imdbID, type: nil, poster: event.posterURL
                )) { posterImage }
                .buttonStyle(.plain)
            } else {
                posterImage
            }
        }
        .frame(width: 44, height: 64)
        .clipShape(shape)
    }

    private var posterImage: some View {
        AsyncImage(url: event.posterAsURL) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Rectangle().fill(Theme.fill)
                .overlay(Image(systemName: "film").font(.caption).foregroundStyle(Theme.textTertiary))
        }
        .frame(width: 44, height: 64)
    }
}

/// Plan a premiere night: search the title, pick the night, done.
struct PlanPremiereSheet: View {
    /// (movieTitle, imdbID, posterURL, startsAt)
    let onCreate: (String, String?, String?, Date) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MovieSummary] = []
    @State private var selected: MovieSummary?
    @State private var startsAt = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
    @State private var isSearching = false
    @State private var isCreating = false

    private let movies = MovieService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let selected {
                            selectedCard(selected)
                        } else {
                            searchSection
                        }

                        if selected != nil {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("When").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                                DatePicker("Starts", selection: $startsAt, in: Date()...,
                                           displayedComponents: [.date, .hourAndMinute])
                                    .datePickerStyle(.graphical)
                                    .tint(Theme.gold)
                                    .padding(10)
                                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                            }

                            Button {
                                Task { await create() }
                            } label: {
                                Group {
                                    if isCreating { ProgressView().tint(Theme.onAccent) }
                                    else { Text("Schedule premiere night").font(.headline) }
                                }
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                                .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(Theme.onAccent)
                            }
                            .buttonStyle(PressableButtonStyle())
                            .disabled(isCreating)
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Premiere Night")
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

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What are you premiering?")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.textSecondary)
                TextField("", text: $query,
                          prompt: Text("Search movies & shows").foregroundColor(.gray))
                    .foregroundStyle(Theme.textPrimary)
                    .onSubmit { Task { await search() } }
                if isSearching { ProgressView().tint(Theme.textSecondary).scaleEffect(0.8) }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12))

            ForEach(results) { movie in
                Button { selected = movie } label: {
                    HStack(spacing: 10) {
                        AsyncImage(url: movie.posterURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: { Rectangle().fill(Theme.fill) }
                        .frame(width: 36, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(movie.title).font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary).lineLimit(1)
                            if let year = movie.year {
                                Text(year).font(.caption).foregroundStyle(Theme.textSecondary)
                            }
                        }
                        Spacer()
                    }
                    .flatListRow(inset: 46)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func selectedCard(_ movie: MovieSummary) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: movie.posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: { Rectangle().fill(Theme.fill) }
            .frame(width: 56, height: 82)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title).font(.headline).foregroundStyle(Theme.textPrimary).lineLimit(2)
                if let year = movie.year {
                    Text(year).font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            Button {
                selected = nil
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.gold.opacity(0.35), lineWidth: 1))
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

    private func create() async {
        guard let selected else { return }
        isCreating = true
        defer { isCreating = false }
        await onCreate(selected.title, selected.imdbID, selected.poster, startsAt)
        dismiss()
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
                        AsyncImage(url: url) { image in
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
