import Foundation

/// Serialize/parse the comma-separated `User.interests` tag string.
enum InterestTags {
    static func parse(_ raw: String?) -> [String] {
        (raw ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Clean, dedupe (case-insensitively), cap, and join. Returns nil when empty.
    static func serialize(_ tags: [String]) -> String? {
        var seen = Set<String>()
        let unique = tags
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        let capped = Array(unique.prefix(20))
        return capped.isEmpty ? nil : capped.joined(separator: ",")
    }
}
