import SwiftUI
import CoreSpotlight
#if canImport(UIKit)
import UIKit
#endif

struct ContentView: View {
    @State private var auth = AuthStore()
    @State private var subscriptions = SubscriptionStore()
    @State private var deepLink = DeepLinkRouter()
    @State private var showPaywall = false
    @AppStorage(AppThemeMode.storageKey) private var themeModeRaw = AppThemeMode.system.rawValue

    private var themeScheme: ColorScheme? { AppThemeMode.current(themeModeRaw).colorScheme }
    #if os(iOS)
    @Environment(PushCoordinator.self) private var push
    #endif

    var body: some View {
        Group {
            if auth.isAuthenticated {
                HomeView()
            } else {
                AuthView()
            }
        }
        .environment(auth)
        .environment(subscriptions)
        .toastOverlay()
        .environment(Toasts.shared)
        .preferredColorScheme(themeScheme)
        #if os(iOS)
        // `.preferredColorScheme` doesn't reach presented sheets, so the settings
        // screen wouldn't flip until dismissed. Overriding the window's interface
        // style updates the whole app — including any open sheet — immediately.
        .onChange(of: themeModeRaw) { _, newValue in
            applyWindowStyle(AppThemeMode.current(newValue))
        }
        .onAppear { applyWindowStyle(AppThemeMode.current(themeModeRaw)) }
        #endif
        .onOpenURL { deepLink.handle($0) }
        .onChange(of: deepLink.pendingRoute) { _, route in
            guard let route else { return }
            switch route {
            case .premium:
                showPaywall = true
            case .signIn:
                // Drop out of guest mode so the sign-in / create-account flow shows.
                if auth.isGuest { auth.exitGuestMode() }
            case .movie(let imdbID):
                #if os(iOS)
                push.handleNotificationTap(imdbID: imdbID)
                #endif
            }
            deepLink.clear()
        }
        #if os(iOS)
        // Spotlight: tapping an indexed watchlist movie opens its detail screen.
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let imdbID = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
                push.handleNotificationTap(imdbID: imdbID)
            }
        }
        #endif
        .sheet(isPresented: $showPaywall) {
            PaywallView()
                .environment(auth)
                .environment(subscriptions)
        }
        .task {
            APIClient.shared.warmUp()   // wake the server dyno while the first screen loads
            await auth.restore()
            // Kick off StoreKit listeners. Any renewal/refund/family-sharing event
            // will POST the fresh transaction to our server and refresh the User.
            subscriptions.start {
                await auth.refreshUser()
            }
            // Sync existing entitlements on launch so a purchase made on another
            // device (or before signing in) is reflected in `isPremium`.
            await subscriptions.syncCurrentEntitlements()
            await auth.refreshUser()
            // Keep the premiere widget's data fresh on every launch.
            await PremiereWidgetBridge.sync()
        }
        #if os(iOS)
        .sheet(item: pendingSheetBinding) { item in
            NavigationStack {
                MovieDetailView(imdbID: item.value)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { push.clearPending() }
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    // This sheet's own stack: person filmography links by value.
                    .navigationDestination(for: MovieSummary.self) { movie in
                        MovieDetailView(imdbID: movie.imdbID)
                    }
            }
            .preferredColorScheme(themeScheme)
            .environment(auth)
        }
        // "community_digest" push → the notifications inbox (same surface as the bell).
        .sheet(isPresented: pendingInboxBinding) {
            PushInboxSheet()
                .preferredColorScheme(themeScheme)
                .environment(auth)
        }
        .sheet(item: pendingCommunityBinding) { item in
            NavigationStack {
                CommunityDeepLinkView(communityID: item.value)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { push.clearPending() }
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    // Premiere rows and deeper screens in this sheet's stack
                    // (movie detail → person filmography) link by MovieSummary.
                    .navigationDestination(for: MovieSummary.self) { movie in
                        MovieDetailView(imdbID: movie.imdbID)
                    }
            }
            .preferredColorScheme(themeScheme)
            .environment(auth)
        }
        #endif
    }

    #if os(iOS)
    private var pendingSheetBinding: Binding<PendingDeepLink?> {
        Binding(
            get: { push.pendingImdbID.map(PendingDeepLink.init) },
            set: { if $0 == nil { push.clearPending() } }
        )
    }

    private var pendingCommunityBinding: Binding<PendingCommunityLink?> {
        Binding(
            get: { push.pendingCommunityID.map(PendingCommunityLink.init) },
            set: { if $0 == nil { push.clearPending() } }
        )
    }

    private var pendingInboxBinding: Binding<Bool> {
        Binding(
            get: { push.pendingInbox },
            set: { if !$0 { push.pendingInbox = false } }
        )
    }

    /// Force the chosen appearance onto every window so presented sheets flip live.
    private func applyWindowStyle(_ mode: AppThemeMode) {
        let style: UIUserInterfaceStyle
        switch mode {
        case .system: style = .unspecified
        case .light:  style = .light
        case .dark:   style = .dark
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
    #endif
}

#if os(iOS)
private struct PendingDeepLink: Identifiable {
    let value: String
    var id: String { value }
}

/// Hosts the notifications inbox for a "community_digest" push tap. The inbox
/// normally lives behind the bell in FriendsView with HomeView's store; from a
/// push we present the same view with its own store instance.
private struct PushInboxSheet: View {
    @State private var notifications = NotificationsStore()

    var body: some View {
        NotificationsInboxView()
            .environment(notifications)
    }
}

private struct PendingCommunityLink: Identifiable {
    let value: UUID
    var id: UUID { value }
}

/// Fetches a community by id (from a premiere-night push) and lands in its detail view.
struct CommunityDeepLinkView: View {
    let communityID: UUID
    @State private var community: CommunityDTO?
    @State private var failed = false

    var body: some View {
        Group {
            if let community {
                CommunityDetailView(community: community)
            } else if failed {
                VStack(spacing: 10) {
                    Image(systemName: "theatermasks").font(.system(size: 44)).foregroundStyle(Theme.textTertiary)
                    Text("Couldn't open this community right now.")
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                }
            } else {
                ZStack {
                    Theme.backgroundGradient.ignoresSafeArea()
                    ProgressView().tint(Theme.accent)
                }
            }
        }
        .task {
            do {
                community = try await CommunityService().get(communityID)
            } catch {
                failed = true
            }
        }
    }
}
#endif

#Preview {
    ContentView()
}
