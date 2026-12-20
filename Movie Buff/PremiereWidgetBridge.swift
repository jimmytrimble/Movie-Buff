import Foundation
import WidgetKit

/// The app↔widget data contract: upcoming RSVP'd premieres, serialized as ISO8601
/// JSON into the shared app-group defaults. `MovieBuffWidgets` keeps an identical
/// copy of this struct — change both together.
nonisolated struct WidgetPremiere: Codable {
    let movieTitle: String
    let communityName: String
    let startsAt: Date
    let imdbID: String?
}

/// Mirrors the user's upcoming premieres into the shared app group so the
/// lock-screen/home-screen widget can render without networking or auth.
enum PremiereWidgetBridge {
    static let suiteName = "group.JJ.Movie-Buff"
    static let defaultsKey = "widget_premieres"
    static let widgetKind = "MovieBuffPremiereWidget"

    /// Fetches the RSVP'd premieres and refreshes the widget timeline.
    /// Safe to call often; quietly does nothing when signed out or offline.
    static func sync() async {
        guard await APIClient.shared.currentAuthToken() != nil else { return }
        guard let premieres = try? await CommunityService().myPremieres() else { return }
        let snapshot = premieres.map {
            WidgetPremiere(
                movieTitle: $0.movieTitle,
                communityName: $0.communityName,
                startsAt: $0.startsAt,
                imdbID: $0.imdbID
            )
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot),
              let defaults = UserDefaults(suiteName: suiteName) else { return }
        defaults.set(data, forKey: defaultsKey)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }
}
