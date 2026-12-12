import SwiftUI

// MARK: - Theaters (Communities) tab

/// The "Theaters" tab: discover and join movie/TV communities. Free with limits.
/// Chat, posts, and moderation land in later milestones.
struct TheatersView: View {
    @Environment(AuthStore.self) private var auth

    @State private var suggested: [CommunityDTO] = []
    @State private var all: [CommunityDTO] = []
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
        .task { if !auth.isGuest { await load() } }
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
        VStack(alignment: .leading, spacing: 4) {
            Text("NEVER WATCH ALONE")
                .font(.caption2.weight(.heavy)).tracking(2).foregroundStyle(Theme.gold)
            Text("Find your people")
                .font(.system(.title2, design: .default).weight(.black)).foregroundStyle(Theme.textPrimary)
            Text("Join communities around the movies and shows you love.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        let (s, a) = await (suggestedTask, allTask)
        if let s { suggested = s }
        if let a { all = a }
        if a == nil && all.isEmpty {
            errorMessage = "Couldn't load communities. Pull to refresh."
        } else {
            errorMessage = nil
        }
    }
}

// MARK: - Cards

/// Large cover card used in the "Suggested" rail.
private struct CommunityCoverCard: View {
    let community: CommunityDTO

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(communityHex: community.coverColorHex)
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
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(communityHex: community.coverColorHex))
                .frame(width: 44, height: 44)
                .overlay(
                    Text(String(community.name.prefix(1)))
                        .font(.headline.weight(.black)).foregroundStyle(.white)
                )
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

    @State private var current: CommunityDTO
    @State private var isWorking = false
    @State private var showingLeaveConfirm = false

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
                section(title: "About") {
                    Text(current.description).font(.subheadline).foregroundStyle(Theme.textPrimary)
                }
                section(title: "Community guidelines") {
                    Text(current.guidelines).font(.caption).foregroundStyle(Theme.textSecondary)
                }
                comingSoon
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
        .confirmationDialog("Leave \(current.name)?", isPresented: $showingLeaveConfirm, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { Task { await setMembership(join: false) } }
            Button("Cancel", role: .cancel) {}
        }
        .task { await refresh() }
    }

    private var banner: some View {
        ZStack(alignment: .bottomLeading) {
            Color(communityHex: current.coverColorHex)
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
            Button { Task { await setMembership(join: true) } } label: {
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
            Label("Live chat & discussion coming soon", systemImage: "bubble.left.and.bubble.right.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
            Text("You'll be able to chat and post with members here. Anyone who breaks the guidelines can be reported, blocked, and removed.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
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
}

// MARK: - Helpers

extension Color {
    /// Builds a color from a 6-digit hex string (no leading '#'), for community covers.
    init(communityHex hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        self = Color(red: r, green: g, blue: b)
    }
}
