import Vapor
import Fluent

enum CommunityRoomStatus: String, Codable {
    case live
    case ended
}

/// A live audio breakout room inside a community (Threads/Clubhouse style). The actual
/// audio flows through LiveKit; this just stores room metadata + who hosts it. Premium.
final class CommunityRoom: Model, @unchecked Sendable {
    static let schema = "community_rooms"

    @ID(key: .id) var id: UUID?
    @Parent(key: "community_id") var community: Community
    @Parent(key: "host_id") var host: User
    @Field(key: "title") var title: String
    @Field(key: "status") var status: String
    /// The LiveKit room name clients connect to (unique).
    @Field(key: "livekit_room") var livekitRoom: String
    /// Comma-separated user IDs removed from this room by a moderator (can't rejoin).
    @OptionalField(key: "banned_user_ids") var bannedUserIDs: String?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @Timestamp(key: "ended_at", on: .update) var endedAt: Date?

    init() {}

    init(
        communityID: Community.IDValue,
        hostID: User.IDValue,
        title: String,
        livekitRoom: String,
        status: CommunityRoomStatus = .live
    ) {
        self.$community.id = communityID
        self.$host.id = hostID
        self.title = title
        self.livekitRoom = livekitRoom
        self.status = status.rawValue
    }

    func isBanned(_ userID: UUID) -> Bool {
        (bannedUserIDs ?? "").split(separator: ",").contains { $0 == userID.uuidString }
    }

    func ban(_ userID: UUID) {
        guard !isBanned(userID) else { return }
        let existing = (bannedUserIDs ?? "").split(separator: ",").map(String.init)
        bannedUserIDs = (existing + [userID.uuidString]).joined(separator: ",")
    }
}
