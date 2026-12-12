import SwiftUI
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
            }
            deepLink.clear()
        }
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
#endif

#Preview {
    ContentView()
}
