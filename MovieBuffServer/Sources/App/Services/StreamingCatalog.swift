import Foundation

/// The canonical list of streaming services a user can mark as "mine", plus the fuzzy
/// matching that ties those canonical names to WatchMode's source names ("Peacock Premium",
/// "Paramount+ with Showtime", …). The client shows the same canonical names as chips.
enum StreamingCatalog {
    /// Canonical service names, in display order. Keep in sync with the client's list.
    static let all: [String] = [
        "Netflix", "Hulu", "Max", "Disney+", "Prime Video", "Apple TV+",
        "Paramount+", "Peacock", "Starz", "AMC+", "Crunchyroll",
        "Tubi", "Pluto TV", "MUBI", "Shudder", "Criterion Channel",
    ]

    /// Normalized aliases per canonical name. Matching is exact, or prefix when the
    /// alias is long enough to be unambiguous (so "Peacock Premium" matches "Peacock"
    /// but "Max" never prefix-matches anything else).
    private static let aliases: [String: [String]] = [
        "Netflix": ["netflix"],
        "Hulu": ["hulu"],
        "Max": ["max", "hbomax", "hbo"],
        "Disney+": ["disney+", "disneyplus"],
        "Prime Video": ["primevideo", "amazonprimevideo", "amazonprime"],
        "Apple TV+": ["appletv+", "appletvplus"],
        "Paramount+": ["paramount+", "paramountplus"],
        "Peacock": ["peacock"],
        "Starz": ["starz"],
        "AMC+": ["amc+", "amcplus"],
        "Crunchyroll": ["crunchyroll"],
        "Tubi": ["tubi", "tubitv"],
        "Pluto TV": ["plutotv"],
        "MUBI": ["mubi"],
        "Shudder": ["shudder"],
        "Criterion Channel": ["criterionchannel", "thecriterionchannel"],
    ]

    /// Lowercase and strip whitespace/periods, keeping "+" (it distinguishes
    /// "Apple TV+" the subscription from "Apple TV" the purchase store).
    static func normalize(_ name: String) -> String {
        name.lowercased().filter { !$0.isWhitespace && $0 != "." }
    }

    /// The canonical service a WatchMode source name belongs to, if any.
    static func canonicalName(forSource sourceName: String) -> String? {
        let normalized = normalize(sourceName)
        for (canonical, keys) in aliases {
            for key in keys {
                if normalized == key { return canonical }
                if key.count >= 4 && normalized.hasPrefix(key) { return canonical }
            }
        }
        return nil
    }

    /// Whether a WatchMode source (by name) is one of the user's selected services.
    static func source(_ sourceName: String, isAmong services: [String]) -> Bool {
        guard let canonical = canonicalName(forSource: sourceName) else { return false }
        return services.contains { $0.caseInsensitiveCompare(canonical) == .orderedSame }
    }

    /// Translates canonical service names into WatchMode source IDs using the live
    /// `/sources/` catalog. Only subscription/free sources count — a service's rental
    /// storefront shouldn't satisfy "we can all stream it".
    static func sourceIDs(forServices services: [String], in catalog: [WatchModeNetworkSource]) -> [Int] {
        guard !services.isEmpty else { return [] }
        var ids: Set<Int> = []
        for source in catalog {
            if let type = source.type, type == "purchase" || type == "tve" { continue }
            if Self.source(source.name, isAmong: services) {
                ids.insert(source.id)
            }
        }
        return ids.sorted()
    }
}
