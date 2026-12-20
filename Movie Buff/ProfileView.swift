import SwiftUI
import PhotosUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Shared avatar helpers

/// Cross-platform SwiftUI image from raw bytes (avatars are delivered as base64).
func platformImage(from data: Data) -> Image? {
    #if canImport(UIKit)
    if let image = UIImage(data: data) { return Image(uiImage: image) }
    #elseif canImport(AppKit)
    if let image = NSImage(data: data) { return Image(nsImage: image) }
    #endif
    return nil
}

/// Circular avatar: the user's image if present, otherwise gold initials.
struct ProfileAvatar: View {
    let imageData: Data?
    let label: String
    var size: CGFloat = 72

    private var initials: String {
        let words = label.split(separator: " ")
        if let first = words.first, let firstChar = first.first {
            if words.count > 1, let secondChar = words[1].first {
                return String([firstChar, secondChar]).uppercased()
            }
            return String(firstChar).uppercased()
        }
        return "?"
    }

    var body: some View {
        Group {
            if let imageData, let image = platformImage(from: imageData) {
                image.resizable().scaledToFill()
            } else {
                Circle()
                    .fill(LinearGradient(colors: [Theme.gold, Theme.goldSoft],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(
                        Text(initials)
                            .font(.system(size: size * 0.4, weight: .black))
                            .foregroundStyle(Theme.onAccent)
                    )
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

enum ProfileTab: String, CaseIterable {
    case saved = "Saved"
    case comments = "Comments"
    case ratings = "Ratings"
}

/// Permanent top-right toolbar button that opens the current user's profile as a sheet.
/// Replaces the old Profile tab so the slot can be used by Theaters.
struct ProfileToolbarButton: View {
    @Environment(AuthStore.self) private var auth
    @Environment(NotificationsStore.self) private var notifications
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            ZStack(alignment: .topTrailing) {
                ProfileAvatar(
                    imageData: auth.user?.avatarImageData,
                    label: auth.user?.displayName ?? "You",
                    size: 30
                )
                if notifications.incomingRequestCount > 0 {
                    Circle().fill(Color.red).frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Theme.background, lineWidth: 1.5))
                        .offset(x: 3, y: -3)
                }
            }
        }
        .sheet(isPresented: $showing) { ProfileView() }
    }
}

// MARK: - Signed-in user's own profile

/// Value-based routes for ProfileView's toolbar pushes. Closure-based
/// NavigationLinks must not be mixed with value-based destinations in the same
/// stack — on iOS 26 that cancels pushes mid-transition and can hang navigation.
nonisolated enum ProfileRoute: Hashable {
    case friends
    case settings
}

struct ProfileView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(NotificationsStore.self) private var notifications
    @Environment(SubscriptionStore.self) private var subscriptions
    @Environment(\.dismiss) private var dismiss

    @State private var profile: ProfileDTO?
    @State private var isLoading = false
    @State private var errorMessage: String?

    @State private var bioDraft = ""
    @State private var nameDraft = ""
    @State private var isEditing = false
    @State private var isPublic = false
    @State private var savedVis: ProfileVisibility = .friends
    @State private var commentsVis: ProfileVisibility = .friends
    @State private var ratingsVis: ProfileVisibility = .friends
    @State private var isSavingInfo = false

    @State private var photoItem: PhotosPickerItem?
    @State private var isUploadingAvatar = false

    @State private var selectedTab: ProfileTab = .saved

    @State private var selectedServices: Set<String> = []
    @State private var wrapped: WrappedDTO?
    @State private var showingWrapped = false

    private let service = ProfileService()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                if auth.isGuest {
                    guestPrompt
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            header
                            if isEditing {
                                editSettingsBox
                            }
                            statsBar
                            if let wrapped, wrapped.totalWatched >= 3, !isEditing {
                                WrappedTeaserCard(wrapped: wrapped) { showingWrapped = true }
                            }
                            ProfileContentTabs(profile: profile, selectedTab: $selectedTab)
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle(auth.isGuest ? "Account" : "Profile")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: ProfileRoute.friends) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "person.2.fill")
                                .foregroundStyle(Theme.accent)
                            if notifications.incomingRequestCount > 0 {
                                Text("\(notifications.incomingRequestCount)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Color.red, in: Capsule())
                                    .offset(x: 10, y: -8)
                            }
                        }
                    }
                }
                if !auth.isGuest {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { toggleEditing() } label: {
                            Text(isEditing ? "Done" : "Edit")
                                .fontWeight(isEditing ? .semibold : .regular)
                                .foregroundStyle(Theme.accent)
                        }
                        NavigationLink(value: ProfileRoute.settings) {
                            Image(systemName: "gearshape.fill")
                                .foregroundStyle(Theme.accent)
                        }
                    }
                }
            }
            .navigationDestination(for: MovieSummary.self) { movie in
                MovieDetailView(imdbID: movie.imdbID)
            }
            .navigationDestination(for: ProfileRoute.self) { route in
                switch route {
                case .friends: FriendsView()
                case .settings: AccountSettingsView()
                }
            }
            .task { await load() }
            .fullScreenCover(isPresented: $showingWrapped) {
                if let wrapped {
                    WrappedStoryView(wrapped: wrapped, displayName: identityLabel)
                }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                ProfileAvatar(imageData: auth.user?.avatarImageData, label: identityLabel, size: 96)
                    .shadow(color: Theme.gold.opacity(0.35), radius: 12, y: 4)
                #if canImport(UIKit)
                if isEditing {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Image(systemName: isUploadingAvatar ? "hourglass" : "camera.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.onAccent)
                            .padding(8)
                            .background(Theme.accent, in: Circle())
                    }
                    .disabled(isUploadingAvatar)
                }
                #endif
            }
            Text(identityLabel)
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)
            if let realName = profile?.user.name, !realName.isEmpty {
                Text(realName)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
            }

            bioView
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .onChange(of: photoItem) { _, newItem in
            guard let newItem else { return }
            Task { await uploadAvatar(newItem) }
        }
    }

    /// Read-only bio shown in the header. Editing happens in the Edit box.
    @ViewBuilder
    private var bioView: some View {
        if let bio = profile?.user.bio, !bio.isEmpty {
            Text(bio)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    /// Enter/leave edit mode. Persists a changed bio when leaving.
    private func toggleEditing() {
        if isEditing {
            let trimmedBio = bioDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedName = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let bioChanged = trimmedBio != (profile?.user.bio ?? "")
            let nameChanged = trimmedName != (profile?.user.name ?? "")
            let servicesChanged = selectedServices != Set(profile?.user.services ?? [])
            if bioChanged || nameChanged || servicesChanged {
                Task {
                    await saveInfo(
                        bio: bioChanged || nameChanged ? bioDraft : nil,
                        name: bioChanged || nameChanged ? nameDraft : nil,
                        services: servicesChanged ? orderedServices(selectedServices) : nil
                    )
                }
            }
        } else {
            bioDraft = profile?.user.bio ?? ""
            nameDraft = profile?.user.name ?? ""
            selectedServices = Set(profile?.user.services ?? [])
        }
        withAnimation(.easeInOut(duration: 0.2)) { isEditing.toggle() }
    }

    /// Conditionally-rendered settings box (bio + visibility), shown only in Edit mode.
    private var editSettingsBox: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Name").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                TextField("", text: $nameDraft,
                          prompt: Text("Add your name").foregroundColor(.gray))
                    #if os(iOS)
                    .textInputAutocapitalization(.words)
                    #endif
                    .modifier(ProfileFieldStyle())
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Bio").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                TextField("", text: $bioDraft,
                          prompt: Text("Add a short bio").foregroundColor(.gray),
                          axis: .vertical)
                    .lineLimit(3, reservesSpace: true)
                    .modifier(ProfileFieldStyle())
            }
            servicesSection
            visibilitySection
            sectionPrivacySection
        }
        .padding(14)
        .background(Theme.surface.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.accent.opacity(0.3), lineWidth: 1)
        )
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// "My streaming services" — powers the ✓ badges on Where to Watch and the
    /// "only what we can all stream" watch-party filter.
    private var servicesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("My streaming services")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("Used to highlight titles you can watch now, and to build watch-party decks everyone can stream.")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            SelectableChips(options: StreamingServiceOptions.all, selected: $selectedServices)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    /// Preserve the catalog's canonical ordering when persisting the selection.
    private func orderedServices(_ selection: Set<String>) -> [String] {
        StreamingServiceOptions.all.filter { selection.contains($0) }
    }

    private var visibilitySection: some View {
        // Custom binding so toggling saves immediately, but programmatic updates
        // from load()/save() (which set `isPublic` directly) don't write back.
        let binding = Binding(
            get: { isPublic },
            set: { newValue in
                isPublic = newValue
                Task { await saveInfo(isPublic: newValue) }
            }
        )
        return Toggle(isOn: binding) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Public profile").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                Text(isPublic ? "Anyone can find and view your profile."
                              : "Only you and your friends can view your profile.")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .tint(Theme.accent)
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    /// Per-section visibility: who can see each part of the profile.
    private var sectionPrivacySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Who can see")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
            visibilityPickerRow(title: "Saved list", selection: $savedVis) { newValue in
                Task { await saveInfo(savedVisibility: newValue) }
            }
            visibilityPickerRow(title: "Comments", selection: $commentsVis) { newValue in
                Task { await saveInfo(commentsVisibility: newValue) }
            }
            visibilityPickerRow(title: "Ratings", selection: $ratingsVis) { newValue in
                Task { await saveInfo(ratingsVisibility: newValue) }
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func visibilityPickerRow(
        title: String,
        selection: Binding<ProfileVisibility>,
        onChange: @escaping (ProfileVisibility) -> Void
    ) -> some View {
        // Custom binding so only user changes save (not programmatic load()).
        let binding = Binding<ProfileVisibility>(
            get: { selection.wrappedValue },
            set: { newValue in selection.wrappedValue = newValue; onChange(newValue) }
        )
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Theme.textSecondary)
            Picker(title, selection: binding) {
                ForEach(ProfileVisibility.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var statsBar: some View {
        HStack(spacing: 0) {
            stat(count: profile?.savedCount ?? 0, label: "Saved")
            divider
            stat(count: profile?.commentCount ?? 0, label: "Comments")
            divider
            stat(count: profile?.ratings.count ?? 0, label: "Ratings")
        }
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.divider).frame(height: 0.5) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 0.5) }
    }

    private func stat(count: Int, label: String) -> some View {
        VStack(spacing: 2) {
            Text("\(count)").font(.title3.weight(.black)).foregroundStyle(Theme.textPrimary)
            Text(label).font(.caption2).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var divider: some View {
        Rectangle().fill(Theme.fill).frame(width: 1, height: 28)
    }

    private var identityLabel: String {
        if let name = auth.user?.displayName, !name.isEmpty { return name }
        return auth.user?.email ?? "You"
    }

    private var guestPrompt: some View {
        VStack(spacing: 18) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.system(size: 64))
                .foregroundStyle(Theme.gold)
                .padding(.top, 32)
            Text("You're browsing as a guest")
                .font(.sectionTitle)
                .foregroundStyle(Theme.textPrimary)
            Text("Create an account to build your profile, save movies, and message friends.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button {
                auth.exitGuestMode()
                dismiss()
            } label: {
                Text("Sign In or Create Account")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        LinearGradient(colors: [Theme.gold, Theme.goldSoft],
                                       startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                    .foregroundStyle(Theme.onAccent)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding()
    }

    // MARK: Actions

    private func load() async {
        guard !auth.isGuest else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await service.me()
            profile = loaded
            isPublic = loaded.user.isPublic ?? false
            bioDraft = loaded.user.bio ?? ""
            nameDraft = loaded.user.name ?? ""
            savedVis = loaded.user.savedVisibility.flatMap(ProfileVisibility.init) ?? .friends
            commentsVis = loaded.user.commentsVisibility.flatMap(ProfileVisibility.init) ?? .friends
            ratingsVis = loaded.user.ratingsVisibility.flatMap(ProfileVisibility.init) ?? .friends
            selectedServices = Set(loaded.user.services ?? [])
        } catch {
            errorMessage = error.localizedDescription
        }
        // Year-in-review card; quietly absent when the server predates it.
        wrapped = try? await service.wrapped()
    }

    private func saveInfo(
        bio: String? = nil,
        name: String? = nil,
        services: [String]? = nil,
        isPublic newPublic: Bool? = nil,
        savedVisibility: ProfileVisibility? = nil,
        commentsVisibility: ProfileVisibility? = nil,
        ratingsVisibility: ProfileVisibility? = nil
    ) async {
        isSavingInfo = true
        defer { isSavingInfo = false }
        do {
            let updated = try await service.updateInfo(
                bio: bio?.trimmingCharacters(in: .whitespacesAndNewlines),
                name: name?.trimmingCharacters(in: .whitespacesAndNewlines),
                services: services,
                isPublic: newPublic,
                savedVisibility: savedVisibility?.rawValue,
                commentsVisibility: commentsVisibility?.rawValue,
                ratingsVisibility: ratingsVisibility?.rawValue
            )
            profile = updated
            self.isPublic = updated.user.isPublic ?? false
            await auth.refreshUser()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func uploadAvatar(_ item: PhotosPickerItem) async {
        #if canImport(UIKit)
        isUploadingAvatar = true
        defer { isUploadingAvatar = false; photoItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let base64 = Self.downscaledJPEGBase64(data) else {
                errorMessage = "Couldn't read that image."
                return
            }
            _ = try await service.uploadAvatar(imageBase64: base64)
            await auth.refreshUser()
        } catch {
            errorMessage = error.localizedDescription
        }
        #endif
    }

    #if canImport(UIKit)
    /// Downscale to a small square-ish JPEG so avatars stay tiny (base64 in JSON).
    static func downscaledJPEGBase64(_ data: Data, maxDimension: CGFloat = 256, quality: CGFloat = 0.8) -> String? {
        guard let image = UIImage(data: data) else { return nil }
        let longest = max(image.size.width, image.size.height)
        let scale = longest > maxDimension ? maxDimension / longest : 1
        let newSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        return resized.jpegData(compressionQuality: quality)?.base64EncodedString()
    }
    #endif
}

// MARK: - Shared profile content (saved / comments / ratings)

/// Renders a profile's content lists. Reused by the self profile and the public
/// profile view. Expects to live inside a `NavigationStack` that provides a
/// `navigationDestination(for: MovieSummary.self)`.
struct ProfileContentTabs: View {
    let profile: ProfileDTO?
    @Binding var selectedTab: ProfileTab
    @State private var showingWatchlist = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            threadsTabBar

            switch selectedTab {
            case .saved:    savedGrid
            case .comments: commentsList
            case .ratings:  ratingsList
            }
        }
    }

    /// Threads/Instagram-style underline tab bar: evenly spaced labels with the
    /// selected one bolded and underlined, over a full-width hairline.
    private var threadsTabBar: some View {
        HStack(spacing: 0) {
            ForEach(ProfileTab.allCases, id: \.self) { tab in
                Button {
                    withAnimation(.snappy(duration: 0.2)) { selectedTab = tab }
                } label: {
                    VStack(spacing: 8) {
                        Text(tab.rawValue)
                            .font(.subheadline.weight(selectedTab == tab ? .bold : .medium))
                            .foregroundStyle(selectedTab == tab ? Theme.textPrimary : Theme.textSecondary)
                        Rectangle()
                            .fill(selectedTab == tab ? Theme.textPrimary : Color.clear)
                            .frame(height: 2)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.divider).frame(height: 0.5)
        }
    }

    private var columns: [GridItem] {
        [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14),
         GridItem(.flexible(), spacing: 14)]
    }

    @ViewBuilder
    private var savedGrid: some View {
        let movies = profile?.savedMovies ?? []
        VStack(alignment: .leading, spacing: 12) {
            if profile?.isSelf == true {
                Button { showingWatchlist = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                        Text("Manage watchlist")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
            }
            if movies.isEmpty {
                emptyRow("No saved movies yet.")
            } else {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(movies) { saved in
                        NavigationLink(value: saved.summary) {
                            ProfilePoster(posterURL: saved.posterAsURL, title: saved.title)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .sheet(isPresented: $showingWatchlist) {
            NavigationStack {
                SavedView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showingWatchlist = false }
                                .foregroundStyle(Theme.accent)
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private var commentsList: some View {
        let comments = profile?.comments ?? []
        if comments.isEmpty {
            emptyRow("No comments yet.")
        } else {
            VStack(spacing: 10) {
                ForEach(comments) { comment in
                    NavigationLink(value: MovieSummary(title: comment.imdbID, year: nil,
                                                       imdbID: comment.imdbID, type: nil, poster: nil)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(comment.content)
                                .font(.subheadline)
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if comment.isSpoiler {
                                Text("Spoiler").font(.caption2.weight(.bold)).foregroundStyle(.orange)
                            }
                        }
                        .padding(12)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var ratingsList: some View {
        let ratings = profile?.ratings ?? []
        if ratings.isEmpty {
            emptyRow("No ratings yet.")
        } else {
            VStack(spacing: 8) {
                ForEach(ratings) { rating in
                    NavigationLink(value: MovieSummary(title: rating.imdbID, year: nil,
                                                       imdbID: rating.imdbID, type: nil, poster: nil)) {
                        HStack {
                            Image(systemName: rating.value == .up ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                                .foregroundStyle(rating.value == .up ? .green : .red)
                            Text(rating.imdbID).font(.subheadline).foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.textTertiary)
                        }
                        .padding(12)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.textTertiary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
    }
}

/// Small poster tile used in profile grids.
struct ProfilePoster: View {
    let posterURL: URL?
    let title: String

    var body: some View {
        CachedAsyncImage(url: posterURL) { phase in
            switch phase {
            case .success(let image):
                image.resizable().aspectRatio(2/3, contentMode: .fill)
            default:
                ZStack {
                    Theme.surface
                    Image(systemName: "film").foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .aspectRatio(2/3, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Account & security (email / display name / password)

struct AccountSettingsView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var displayName = ""
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""

    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var successMessage: String?
    @State private var showingDeleteConfirm = false
    /// Second safety gate — deleting only proceeds after BOTH confirmations.
    @State private var showingFinalDeleteConfirm = false
    @State private var isDeleting = false
    @AppStorage(AppThemeMode.storageKey) private var themeModeRaw = AppThemeMode.system.rawValue

    private var currentEmail: String { auth.user?.email ?? "" }
    private var currentDisplayName: String { auth.user?.displayName ?? "" }

    private var wantsPasswordChange: Bool {
        !newPassword.isEmpty || !confirmPassword.isEmpty
    }
    private var emailChanged: Bool { !email.isEmpty && email != currentEmail }
    private var passwordTooShort: Bool { !newPassword.isEmpty && newPassword.count < 8 }
    private var passwordMismatch: Bool { !confirmPassword.isEmpty && confirmPassword != newPassword }

    private var canSave: Bool {
        if isSaving { return false }
        let nameChanged = !displayName.isEmpty && displayName != currentDisplayName
        if wantsPasswordChange {
            guard !currentPassword.isEmpty, newPassword.count >= 8, confirmPassword == newPassword
            else { return false }
            return true
        }
        // Changing the email requires re-entering the current password (the server
        // enforces this too — it stops a stolen session from hijacking the account).
        if emailChanged && currentPassword.isEmpty { return false }
        return emailChanged || nameChanged
    }

    var body: some View {
        ZStack {
            Theme.backgroundGradient.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    section(title: "Appearance") {
                        Picker("Appearance", selection: $themeModeRaw) {
                            ForEach(AppThemeMode.allCases) { mode in
                                Label(mode.label, systemImage: mode.icon).tag(mode.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                        Text("Choose how Movie Buff looks. System follows your device setting.")
                            .font(.caption).foregroundStyle(Theme.textTertiary)
                    }

                    section(title: "Account") {
                        fieldLabel("Email")
                        TextField("", text: $email, prompt: Text(currentEmail).foregroundColor(.gray))
                            .textContentType(.emailAddress)
                            #if os(iOS)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .modifier(ProfileFieldStyle())
                        if emailChanged && currentPassword.isEmpty {
                            hint("To change your email, also enter your current password below.")
                        }
                        fieldLabel("Display Name")
                        TextField("", text: $displayName,
                                  prompt: Text(currentDisplayName).foregroundColor(.gray))
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .modifier(ProfileFieldStyle())
                    }

                    section(title: "Change Password") {
                        Text("Leave blank to keep your current password.")
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                        fieldLabel("Current Password")
                        SecureField("", text: $currentPassword,
                                    prompt: Text("Current").foregroundColor(.gray))
                            .modifier(ProfileFieldStyle())
                        fieldLabel("New Password (min 8)")
                        SecureField("", text: $newPassword, prompt: Text("New").foregroundColor(.gray))
                            .modifier(ProfileFieldStyle(highlight: passwordTooShort))
                        if passwordTooShort { hint("New password must be at least 8 characters.") }
                        fieldLabel("Confirm New Password")
                        SecureField("", text: $confirmPassword,
                                    prompt: Text("Confirm").foregroundColor(.gray))
                            .modifier(ProfileFieldStyle(highlight: passwordMismatch))
                        if passwordMismatch { hint("Passwords do not match.") }
                    }

                    if let successMessage { banner(text: successMessage, color: .green) }
                    if let errorMessage { banner(text: errorMessage, color: .orange) }

                    signOutButton.padding(.top, 8)

                    section(title: "Danger Zone") {
                        Text("Permanently delete your account and all your data. This can't be undone.")
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                        deleteAccountButton
                    }
                }
                .padding()
            }
        }
        .confirmationDialog(
            "Delete your account?",
            isPresented: $showingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Continue", role: .destructive) {
                showingFinalDeleteConfirm = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes your profile, lists, comments, messages, and friends. This can't be undone.")
        }
        .alert("Are you absolutely sure?", isPresented: $showingFinalDeleteConfirm) {
            Button("Delete Everything", role: .destructive) {
                Task { await deleteAccount() }
            }
            Button("Keep My Account", role: .cancel) {}
        } message: {
            Text("Last check: your account and every trace of your activity will be gone forever. There is no way to recover it.")
        }
        .navigationTitle("Account & Security")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await save() }
                } label: {
                    if isSaving { ProgressView().tint(Theme.accent) }
                    else { Text("Save").foregroundStyle(Theme.accent) }
                }
                .disabled(!canSave)
            }
        }
        .onAppear {
            if email.isEmpty { email = currentEmail }
            if displayName.isEmpty { displayName = currentDisplayName }
        }
    }

    private var signOutButton: some View {
        Button(role: .destructive) {
            Task { await auth.logout(); dismiss() }
        } label: {
            HStack {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                Text("Sign Out").font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(Theme.textPrimary)
        }
        .buttonStyle(.plain)
    }

    private var deleteAccountButton: some View {
        Button {
            showingDeleteConfirm = true
        } label: {
            HStack {
                if isDeleting { ProgressView().tint(.red) }
                else { Image(systemName: "trash.fill") }
                Text("Delete Account").font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            // Deliberately loud: destructive red so it can't be mistaken for a
            // normal action (the two confirmations are the real safety net).
            .foregroundStyle(.red)
            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12).stroke(Color.red.opacity(0.45), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isDeleting)
    }

    private func deleteAccount() async {
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await auth.deleteAccount()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func section<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.sectionTitle).foregroundStyle(Theme.textPrimary)
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(14)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func banner(text: String, color: Color) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil
        successMessage = nil

        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let emailChanged = trimmedEmail != currentEmail && !trimmedEmail.isEmpty
        let nameChanged = trimmedName != currentDisplayName

        do {
            try await auth.updateProfile(
                email: emailChanged ? trimmedEmail : nil,
                displayName: nameChanged ? trimmedName : nil,
                currentPassword: (wantsPasswordChange || emailChanged) ? currentPassword : nil,
                newPassword: wantsPasswordChange ? newPassword : nil
            )
            successMessage = "Profile updated."
            currentPassword = ""; newPassword = ""; confirmPassword = ""
            try? await Task.sleep(nanoseconds: 900_000_000)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ProfileFieldStyle: ViewModifier {
    var highlight: Bool = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(Theme.textPrimary)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(highlight ? Color.red.opacity(0.7) : Color.clear, lineWidth: 1)
            )
    }
}

struct PasswordResetSheet: View {
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss

    enum Step { case email, code }

    @State private var step: Step = .email
    @State private var email = ""
    @State private var code = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""

    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.backgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch step {
                        case .email: emailStep
                        case .code:  codeStep
                        }
                        if let infoMessage { banner(text: infoMessage, color: .green) }
                        if let errorMessage { banner(text: errorMessage, color: .orange) }
                    }
                    .padding()
                }
            }
            .navigationTitle("Reset Password")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    private var emailStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enter the email associated with your account. We'll send you a 6-digit code.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
            TextField("", text: $email, prompt: Text("you@example.com").foregroundColor(.gray))
                .textContentType(.emailAddress)
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .modifier(ProfileFieldStyle())
            Button {
                Task { await requestCode() }
            } label: { buttonLabel(title: "Send Code", loading: isSubmitting) }
            .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty || isSubmitting)
        }
    }

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("If \(email) has an account, you'll receive a 6-digit code. Enter it below along with your new password.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
            TextField("", text: $code, prompt: Text("6-digit code").foregroundColor(.gray))
                #if os(iOS)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                #endif
                .modifier(ProfileFieldStyle())
            SecureField("", text: $newPassword, prompt: Text("New password (min 8)").foregroundColor(.gray))
                .modifier(ProfileFieldStyle(highlight: !newPassword.isEmpty && newPassword.count < 8))
            SecureField("", text: $confirmPassword, prompt: Text("Confirm new password").foregroundColor(.gray))
                .modifier(ProfileFieldStyle(highlight: !confirmPassword.isEmpty && confirmPassword != newPassword))
            Button {
                Task { await submitReset() }
            } label: { buttonLabel(title: "Reset Password", loading: isSubmitting) }
            .disabled(!canSubmitReset || isSubmitting)
            Button("Use a different email") {
                step = .email; code = ""; newPassword = ""; confirmPassword = ""
                infoMessage = nil; errorMessage = nil
            }
            .font(.footnote).foregroundStyle(.yellow).padding(.top, 4)
        }
    }

    private var canSubmitReset: Bool {
        code.count >= 4 && newPassword.count >= 8 && confirmPassword == newPassword
    }

    private func buttonLabel(title: String, loading: Bool) -> some View {
        HStack {
            if loading { ProgressView().tint(.black) }
            Text(title).font(.headline)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
        .foregroundStyle(Theme.onAccent)
    }

    private func banner(text: String, color: Color) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func requestCode() async {
        isSubmitting = true
        defer { isSubmitting = false }
        errorMessage = nil; infoMessage = nil
        do {
            try await auth.forgotPassword(email: email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            infoMessage = "If that email is registered, a code has been sent. Check your inbox."
            step = .code
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submitReset() async {
        isSubmitting = true
        defer { isSubmitting = false }
        errorMessage = nil; infoMessage = nil
        do {
            try await auth.resetPassword(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                code: code.trimmingCharacters(in: .whitespaces),
                newPassword: newPassword
            )
            infoMessage = "Password updated. You can now sign in."
            try? await Task.sleep(nanoseconds: 900_000_000)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Wrapped (year in review)

/// Compact profile row inviting the user into their year-in-review. One tap, zero clutter.
struct WrappedTeaserCard: View {
    let wrapped: WrappedDTO
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                posterStack
                VStack(alignment: .leading, spacing: 3) {
                    Text("Your \(String(wrapped.year)) in movies")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.textPrimary)
                    Text("\(wrapped.totalWatched) watched\(wrapped.topGenre.map { " · mostly \($0)" } ?? "")")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Theme.gold)
            }
            .padding(12)
            .background(
                LinearGradient(colors: [Theme.gold.opacity(0.18), Theme.surface],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Theme.gold.opacity(0.35), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var posterStack: some View {
        HStack(spacing: -14) {
            ForEach(Array(wrapped.posterWall.suffix(3).enumerated()), id: \.element.id) { index, title in
                CachedAsyncImage(url: title.posterURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(Theme.fill)
                }
                .frame(width: 34, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.background, lineWidth: 1.5))
                .zIndex(Double(index))
            }
        }
    }
}

/// The renderable card itself (also used for the share image).
struct WrappedShareCard: View {
    let wrapped: WrappedDTO
    let displayName: String
    /// Prefetched poster bytes by imdbID — required for ImageRenderer, where
    /// AsyncImage can't load. In-app it also avoids a reload flash.
    var posterImages: [String: Data] = [:]

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 4) {
                Text("\(String(wrapped.year)) WRAPPED")
                    .font(.caption.weight(.black))
                    .tracking(3)
                    .foregroundStyle(Theme.gold)
                Text(displayName)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Theme.textPrimary)
            }

            if !wrapped.posterWall.isEmpty {
                HStack(spacing: 8) {
                    ForEach(wrapped.posterWall.suffix(4)) { title in
                        Group {
                            if let data = posterImages[title.imdbID], let image = platformImage(from: data) {
                                image.resizable().scaledToFill()
                            } else {
                                CachedAsyncImage(url: title.posterURL) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Rectangle().fill(Theme.fill)
                                }
                            }
                        }
                        .frame(width: 64, height: 94)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            VStack(spacing: 10) {
                wrappedStat(value: "\(wrapped.totalWatched)", label: "movies & shows watched")
                if let genre = wrapped.topGenre {
                    wrappedStat(value: genre, label: "top genre")
                }
                if let month = wrapped.busiestMonth, wrapped.busiestMonthCount > 1 {
                    wrappedStat(value: month, label: "biggest month — \(wrapped.busiestMonthCount) watches")
                }
                if let first = wrapped.firstWatch {
                    wrappedStat(value: first.title, label: "first watch of the year")
                }
                if wrapped.thumbsUp + wrapped.thumbsDown > 0 {
                    wrappedStat(value: "\(wrapped.thumbsUp) 👍  ·  \(wrapped.thumbsDown) 👎",
                                label: "trailer verdicts")
                }
                if wrapped.totalSaved > 0 {
                    wrappedStat(value: "\(wrapped.totalSaved)", label: "titles saved for later")
                }
            }

            Text("Movie Buff")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .background(
            LinearGradient(colors: [Theme.gold.opacity(0.22), Theme.surface],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Theme.gold.opacity(0.4), lineWidth: 1)
        )
    }

    private func wrappedStat(value: String, label: String) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.headline.weight(.heavy))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }
}
