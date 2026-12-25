import Foundation
import Crypto

/// In-memory cache of visual-identification results, keyed by a hash of the
/// exact frames + caption sent to the vision model.
///
/// Why: users retry shares of the same post, and each retry used to re-roll
/// the vision model — burning a billed call and a rate-limit slot, and
/// sometimes returning a *different* candidate list, which reads as broken.
/// A cache hit makes identical input give identical output, free.
///
/// Empty results are cached too (a successful "nothing recognizable" is a
/// real answer); upstream failures throw before storing, so transient errors
/// are never pinned.
actor IdentifyCache {
    static let shared = IdentifyCache()

    private struct Entry {
        let response: IdentifyImageResponse
        let expiresAt: Date
    }

    private var entries: [String: Entry] = [:]
    /// Long enough to cover a whole retry session (and most re-shares of a
    /// viral post), short enough that a newly released title can surface.
    private let ttl: TimeInterval = 12 * 60 * 60
    /// Each entry is a handful of small structs; 500 keeps memory trivial on
    /// Render's small dyno.
    private let maxEntries = 500

    /// Stable key over everything that influences the model's answer.
    static func key(frames: [Data], caption: String?) -> String {
        var hasher = SHA256()
        for frame in frames {
            hasher.update(data: frame)
        }
        if let caption {
            hasher.update(data: Data(caption.utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func response(for key: String) -> IdentifyImageResponse? {
        guard let entry = entries[key] else { return nil }
        guard entry.expiresAt > Date() else {
            entries[key] = nil
            return nil
        }
        return entry.response
    }

    func store(_ response: IdentifyImageResponse, for key: String) {
        if entries.count >= maxEntries {
            let now = Date()
            entries = entries.filter { $0.value.expiresAt > now }
            // Still full after pruning expired → evict the oldest entry.
            if entries.count >= maxEntries,
               let victim = entries.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                entries[victim] = nil
            }
        }
        entries[key] = Entry(response: response, expiresAt: Date().addingTimeInterval(ttl))
    }
}
