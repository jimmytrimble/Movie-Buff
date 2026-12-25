import SwiftUI

// MARK: - Community home
//
// The community detail screen and everything presented from it: join flow,
// premiere nights, open watch parties, live audio rooms. Split out of
// TheatersView.swift to keep the discover tab readable.

// MARK: - Routes

/// Unique value-routes for screens pushed from a community's home. Closure-based
/// NavigationLinks must never mix with value-based navigation in one stack
/// (iOS 26 corrupts pushes), so these wrap the community in dedicated types,
/// each registered exactly once on whichever stack hosts this screen.
struct CommunityChatRoute: Hashable {
    let community: CommunityDTO
    /// The chat room to open; nil = the community's default Lobby.
    var channel: CommunityChannelDTO? = nil
}

struct CommunityBoardRoute: Hashable {
    let community: CommunityDTO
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
    @State private var showingMembers = false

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

    /// Customizable layout: chat rooms, currently watching, milestones.
    @State private var structure: CommunityStructureDTO?
    @State private var showingStructureEditor = false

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
                    chatRoomsSection
                    if let watching = structure?.currentlyWatching {
                        section(title: "Currently watching") {
                            CurrentlyWatchingCard(watching: watching)
                        }
                    }
                    milestonesList
                    boardSection
                    CommunityPollCard(community: current)
                    eventsSection
                    partiesSection
                    roomsSection
                }
                section(title: "About") {
                    Text(current.description).font(.subheadline).foregroundStyle(Theme.textPrimary)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .cardStyle(cornerRadius: 14)
                }
                section(title: "Community guidelines") {
                    Label {
                        Text(current.guidelines).font(.caption).foregroundStyle(Theme.textSecondary)
                    } icon: {
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundStyle(Theme.gold)
                            .symbolRenderingMode(.hierarchical)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cardStyle(cornerRadius: 14)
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
                    if current.isMember {
                        Button {
                            showingMembers = true
                        } label: {
                            Label("Members", systemImage: "person.3")
                        }
                    }
                    if structure?.canEdit == true {
                        Button {
                            showingStructureEditor = true
                        } label: {
                            Label("Customize community", systemImage: "slider.horizontal.3")
                        }
                    }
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
        .sheet(isPresented: $showingMembers) {
            NavigationStack {
                CommunityMembersView(community: current)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showingMembers = false }
                                .foregroundStyle(Theme.accent)
                        }
                    }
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
        // Chat/board destinations: unique route types, registered once here (this
        // screen appears exactly once per stack — Theaters tab or deep-link sheet).
        .navigationDestination(for: CommunityChatRoute.self) { route in
            CommunityChatView(community: route.community, channel: route.channel)
        }
        .navigationDestination(for: CommunityBoardRoute.self) { route in
            CommunityBoardView(community: route.community)
        }
        .navigationDestination(for: CommunityThreadRoute.self) { route in
            CommunityThreadLoaderView(route: route)
        }
        .sheet(isPresented: $showingStructureEditor) {
            if let structure {
                CommunityStructureEditorSheet(community: current, structure: structure) { updated in
                    self.structure = updated
                }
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
            await loadStructure()
            await loadRooms()
            await loadEvents()
            await loadParties()
        }
    }

    // MARK: - Structure (chat rooms, currently watching, milestones)

    /// Chat rooms list when the community has a custom layout; the classic
    /// single chat doorway while it loads (or when there's just the Lobby).
    @ViewBuilder
    private var chatRoomsSection: some View {
        if let structure, structure.channels.count > 1 || structure.canEdit {
            section(title: "Chat rooms") {
                VStack(spacing: 8) {
                    ForEach(structure.channels) { channel in
                        NavigationLink(value: CommunityChatRoute(community: current, channel: channel)) {
                            ChatRoomRow(channel: channel)
                        }
                        .buttonStyle(.plain)
                    }
                    if structure.canEdit {
                        Button { showingStructureEditor = true } label: {
                            sectionCTALabel("Customize rooms & milestones", icon: "slider.horizontal.3")
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
            }
        } else {
            chatSection
        }
    }

    @ViewBuilder
    private var milestonesList: some View {
        if let structure {
            ForEach(structure.milestones) { milestone in
                CommunityMilestoneCard(community: current, milestone: milestone)
            }
        }
    }

    private func loadStructure() async {
        guard current.isMember else { return }
        structure = (try? await service.structure(current.id)) ?? structure
    }

    // MARK: - Premiere nights

    private var eventsSection: some View {
        section(title: "Premiere nights") {
            VStack(alignment: .leading, spacing: 10) {
                if events.isEmpty {
                    sectionEmptyCard(
                        icon: "calendar.badge.plus",
                        text: "Pick a night, pick a movie, and press play together — audio rooms make it a party."
                    )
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
                    sectionCTALabel("Plan a premiere night", icon: "calendar.badge.plus")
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
            await PremiereWidgetBridge.sync()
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
                    sectionEmptyCard(
                        icon: "popcorn.fill",
                        text: "Can't pick a movie? Start an open party — any member can hop in and swipe until you all match."
                    )
                } else {
                    ForEach(parties) { party in
                        communityPartyRow(party)
                    }
                }
                Button { startCommunityParty() } label: {
                    Group {
                        if isPartyWorking {
                            ProgressView().tint(Theme.gold)
                                .frame(maxWidth: .infinity).padding(.vertical, 11)
                                .background(Theme.gold.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } else {
                            sectionCTALabel("Start a watch party", icon: "popcorn.fill")
                        }
                    }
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
                RingedAvatar(imageData: party.host.avatarImageData, label: party.hostLabel, size: 40)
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
            .padding(12)
            .cardStyle(cornerRadius: 14)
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
                    sectionEmptyCard(
                        icon: "mic.fill",
                        text: "No rooms are live right now. Start one to talk and watch together."
                    )
                } else {
                    ForEach(rooms) { room in
                        Button { startJoin(room) } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle().fill(Theme.accentGradient).frame(width: 40, height: 40)
                                    Image(systemName: "waveform")
                                        .font(.headline).foregroundStyle(Theme.onAccent)
                                        .symbolEffect(.variableColor.iterative, options: .repeating)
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
                            .padding(12)
                            .cardStyle(cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button { startCreateRoom() } label: {
                    sectionCTALabel("Start a room", icon: "mic.fill")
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
        .cardStyle(cornerRadius: 14)
    }

    /// Prominent doorway into the live chat — the community's main hangout.
    private var chatSection: some View {
        NavigationLink(value: CommunityChatRoute(community: current)) {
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

    /// Doorway into the community board (forum) — posts, likes, and comments.
    private var boardSection: some View {
        NavigationLink(value: CommunityBoardRoute(community: current)) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Theme.gold.opacity(0.14)).frame(width: 44, height: 44)
                    Image(systemName: "newspaper.fill")
                        .font(.headline).foregroundStyle(Theme.gold)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Community board")
                        .font(.subheadline.weight(.bold)).foregroundStyle(Theme.textPrimary)
                    Text("Posts and discussions from members")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold)).foregroundStyle(Theme.textSecondary)
            }
            .padding(14)
            .cardStyle(cornerRadius: 14)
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

    /// Friendly inline empty state for a member section — an icon chip + pitch,
    /// carded so the section doesn't collapse into a bare caption.
    private func sectionEmptyCard(icon: String, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.gold)
                .frame(width: 36, height: 36)
                .background(Theme.gold.opacity(0.12), in: Circle())
            Text(text)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 14)
    }

    /// Gold-tinted secondary CTA used by the member sections.
    private func sectionCTALabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity).padding(.vertical, 11)
            .background(Theme.gold.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .foregroundStyle(Theme.gold)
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
            await loadStructure()   // member sections appear as soon as they're in
            await loadRooms()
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


// MARK: - Guidelines & report sheets

/// Shown when joining a community — the member must accept the guidelines to continue.
struct CommunityGuidelinesSheet: View {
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
                            .cardStyle(cornerRadius: 14)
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

// MARK: - Audio rooms

/// Name a new audio room before going live.
struct CreateRoomSheet: View {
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
                        .cardStyle(cornerRadius: 12)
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
struct AudioRoomView: View {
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
        CachedAsyncImage(url: event.posterAsURL) { image in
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
                        CachedAsyncImage(url: movie.posterURL) { image in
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
            CachedAsyncImage(url: movie.posterURL) { image in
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
