import Vapor

/// Simple in-memory sliding-window rate limiter. Keyed by client IP within a
/// named scope, so different route groups get independent budgets.
///
/// Note: state is per-process. That's correct for a single instance (Render runs
/// WEB_CONCURRENCY=1 here). If you scale to multiple instances, move this to a
/// shared store (e.g. Redis).
actor RateLimitStore {
    static let shared = RateLimitStore()

    private var hits: [String: [Date]] = [:]
    private var lastPrunedAt = Date()
    /// Sweep stale keys at most this often, so the dictionary can't grow without
    /// bound when clients rotate addresses.
    private let pruneInterval: TimeInterval = 300
    /// Entries older than this are dead for every window we use (our longest is 60s).
    private let maxEntryAge: TimeInterval = 600

    /// Records a hit and returns whether it's allowed under `limit` per `window`.
    func allow(key: String, limit: Int, window: TimeInterval, now: Date = Date()) -> Bool {
        pruneIfDue(now: now)
        let recent = (hits[key] ?? []).filter { now.timeIntervalSince($0) < window }
        guard recent.count < limit else {
            hits[key] = recent
            return false
        }
        hits[key] = recent + [now]
        return true
    }

    /// Drops keys whose newest hit is older than `maxEntryAge`.
    private func pruneIfDue(now: Date) {
        guard now.timeIntervalSince(lastPrunedAt) >= pruneInterval else { return }
        lastPrunedAt = now
        hits = hits.filter { _, dates in
            guard let newest = dates.max() else { return false }
            return now.timeIntervalSince(newest) < maxEntryAge
        }
    }
}

struct RateLimitMiddleware: AsyncMiddleware {
    let limit: Int
    let window: TimeInterval
    /// Namespace so, e.g., "auth" and "resolve" don't share a budget.
    let scope: String

    init(limit: Int, window: TimeInterval = 60, scope: String) {
        self.limit = limit
        self.window = window
        self.scope = scope
    }

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let key = "\(scope):\(Self.clientIP(request))"
        guard await RateLimitStore.shared.allow(key: key, limit: limit, window: window) else {
            throw Abort(.tooManyRequests, reason: "Too many requests. Please slow down and try again shortly.")
        }
        return try await next.respond(to: request)
    }

    /// Render terminates TLS at a proxy and APPENDS the real client IP to
    /// `X-Forwarded-For`. Earlier entries are whatever the client claims — fully
    /// spoofable — so keying on the first entry would let an attacker reset their
    /// budget on every request. Use the LAST entry (the proxy-appended one),
    /// falling back to the socket peer address.
    private static func clientIP(_ request: Request) -> String {
        if let forwarded = request.headers.first(name: "X-Forwarded-For"),
           let last = forwarded.split(separator: ",").last {
            let trimmed = last.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { return trimmed }
        }
        return request.remoteAddress?.ipAddress ?? "unknown"
    }
}
