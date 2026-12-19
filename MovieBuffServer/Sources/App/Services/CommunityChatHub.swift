import Vapor

/// In-memory fan-out for community chat. One actor guards every live WebSocket;
/// fine for a single Render instance (add Redis pub/sub only if this ever scales out).
actor CommunityChatHub {
    static let shared = CommunityChatHub()

    struct Connection {
        let id: UUID
        let userID: UUID
        /// Users blocked in either direction — their messages are never delivered here.
        let hiddenUserIDs: Set<UUID>
        let ws: WebSocket
        var lastSentAt: Date = .distantPast
    }

    /// communityID → connectionID → connection
    private var rooms: [UUID: [UUID: Connection]] = [:]

    func join(community: UUID, connection: Connection) {
        rooms[community, default: [:]][connection.id] = connection
    }

    func leave(community: UUID, connectionID: UUID) {
        rooms[community]?[connectionID] = nil
        if rooms[community]?.isEmpty == true { rooms[community] = nil }
    }

    /// Minimum gap between messages from one connection (flood control).
    private let minSendInterval: TimeInterval = 1.0

    /// Returns false when the sender is posting too fast.
    func permitSend(community: UUID, connectionID: UUID) -> Bool {
        guard var connection = rooms[community]?[connectionID] else { return false }
        let now = Date()
        guard now.timeIntervalSince(connection.lastSentAt) >= minSendInterval else { return false }
        connection.lastSentAt = now
        rooms[community]?[connectionID] = connection
        return true
    }

    /// Sends a frame to everyone in the room, skipping connections that have the
    /// author blocked (or are blocked by them).
    func broadcast(community: UUID, authorID: UUID?, frame: String) {
        guard let connections = rooms[community] else { return }
        for connection in connections.values {
            if let authorID, connection.hiddenUserIDs.contains(authorID) { continue }
            connection.ws.send(frame)
        }
    }

    func participantCount(community: UUID) -> Int {
        rooms[community]?.count ?? 0
    }

    /// Users with a live socket in this room right now — they see mentions instantly,
    /// so they're skipped when sending mention pushes.
    func connectedUserIDs(community: UUID) -> Set<UUID> {
        Set(rooms[community]?.values.map(\.userID) ?? [])
    }
}

/// Server-side content gate for chat. Deny-list comes from the CHAT_DENYLIST env var
/// (comma-separated, case-insensitive substrings) so it can be tuned without a deploy.
enum ChatContentFilter {
    static func firstViolation(in text: String) -> String? {
        let lowered = text.lowercased()
        let raw = Environment.get("CHAT_DENYLIST") ?? ""
        for term in raw.split(separator: ",") {
            let needle = term.trimmingCharacters(in: .whitespaces).lowercased()
            if !needle.isEmpty, lowered.contains(needle) {
                return "That message isn't allowed here."
            }
        }
        return nil
    }
}
