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

    /// One fan-out room = one channel of one community (nil channel = Lobby).
    struct RoomKey: Hashable {
        let community: UUID
        let channel: UUID?
    }

    /// room → connectionID → connection
    private var rooms: [RoomKey: [UUID: Connection]] = [:]

    func join(community: UUID, channel: UUID?, connection: Connection) {
        let key = RoomKey(community: community, channel: channel)
        rooms[key, default: [:]][connection.id] = connection
    }

    func leave(community: UUID, channel: UUID?, connectionID: UUID) {
        let key = RoomKey(community: community, channel: channel)
        rooms[key]?[connectionID] = nil
        if rooms[key]?.isEmpty == true { rooms[key] = nil }
    }

    /// Minimum gap between messages from one connection (flood control).
    private let minSendInterval: TimeInterval = 1.0

    /// Returns false when the sender is posting too fast.
    func permitSend(community: UUID, channel: UUID?, connectionID: UUID) -> Bool {
        let key = RoomKey(community: community, channel: channel)
        guard var connection = rooms[key]?[connectionID] else { return false }
        let now = Date()
        guard now.timeIntervalSince(connection.lastSentAt) >= minSendInterval else { return false }
        connection.lastSentAt = now
        rooms[key]?[connectionID] = connection
        return true
    }

    /// Sends a frame to everyone in one channel's room, skipping connections
    /// that have the author blocked (or are blocked by them).
    func broadcast(community: UUID, channel: UUID?, authorID: UUID?, frame: String) {
        guard let connections = rooms[RoomKey(community: community, channel: channel)] else { return }
        for connection in connections.values {
            if let authorID, connection.hiddenUserIDs.contains(authorID) { continue }
            connection.ws.send(frame)
        }
    }

    func participantCount(community: UUID) -> Int {
        rooms.filter { $0.key.community == community }.reduce(0) { $0 + $1.value.count }
    }

    /// Users with a live socket anywhere in this community right now — they see
    /// mentions instantly, so they're skipped when sending mention pushes.
    func connectedUserIDs(community: UUID) -> Set<UUID> {
        var ids: Set<UUID> = []
        for (key, connections) in rooms where key.community == community {
            ids.formUnion(connections.values.map(\.userID))
        }
        return ids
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
