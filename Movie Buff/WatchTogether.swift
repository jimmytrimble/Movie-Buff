import SwiftUI
import GroupActivities
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A SharePlay activity that gets everyone on a FaceTime call onto the same title in the
/// same streaming app. Movie Buff can't control another app's player, so once everyone
/// is on the title, the streaming app's own SharePlay keeps playback in sync.
nonisolated struct WatchTogetherActivity: GroupActivity {
    static let activityIdentifier = "JJ.Movie-Buff.watch-together"

    let imdbID: String
    let title: String
    let serviceName: String
    let appURL: URL?
    let webURL: URL?

    var metadata: GroupActivityMetadata {
        var metadata = GroupActivityMetadata()
        metadata.type = .watchTogether
        metadata.title = title
        metadata.subtitle = "Watch together on \(serviceName)"
        metadata.fallbackURL = webURL ?? appURL
        return metadata
    }
}

/// Opens a title in its streaming app, falling back to the web page if the app isn't installed.
enum StreamingLauncher {
    static func open(appURL: URL?, webURL: URL?) {
        #if canImport(UIKit)
        if let appURL {
            UIApplication.shared.open(appURL, options: [:]) { opened in
                if !opened, let webURL {
                    UIApplication.shared.open(webURL)
                }
            }
        } else if let webURL {
            UIApplication.shared.open(webURL)
        }
        #elseif canImport(AppKit)
        if let url = webURL ?? appURL {
            NSWorkspace.shared.open(url)
        }
        #endif
    }
}

/// Listens for Watch Together sessions (started here or by a friend on FaceTime) and
/// opens the shared title on this device.
@MainActor
final class WatchTogetherCoordinator {
    static let shared = WatchTogetherCoordinator()

    private var session: GroupSession<WatchTogetherActivity>?
    private var isObserving = false

    func observeSessions() async {
        guard !isObserving else { return }
        isObserving = true
        defer { isObserving = false }

        for await session in WatchTogetherActivity.sessions() {
            self.session?.leave()
            self.session = session
            session.join()

            let activity = session.activity
            Toasts.shared.show(
                "Opening \(activity.title) on \(activity.serviceName). Press play, then choose SharePlay to sync up.",
                icon: "shareplay"
            )
            // Give the toast a moment before switching apps.
            try? await Task.sleep(for: .seconds(1.5))
            StreamingLauncher.open(appURL: activity.appURL, webURL: activity.webURL)
        }
    }
}

#if canImport(UIKit)
/// System sheet that invites people over FaceTime when no call is active yet.
struct WatchTogetherSharingSheet: UIViewControllerRepresentable {
    let activity: WatchTogetherActivity

    func makeUIViewController(context: Context) -> GroupActivitySharingController {
        let activity = activity
        return GroupActivitySharingController(preparationHandler: { activity })
    }

    func updateUIViewController(_ uiViewController: GroupActivitySharingController, context: Context) {}
}
#endif
