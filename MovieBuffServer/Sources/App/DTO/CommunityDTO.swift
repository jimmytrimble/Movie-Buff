import Vapor

struct CommunityDTO: Content {
    let id: UUID
    let name: String
    let slug: String
    let description: String
    let category: String
    let coverColorHex: String
    let coverImageURL: String?
    let isOfficial: Bool
    let status: String
    let guidelines: String
    let memberCount: Int
    /// The caller's relationship to this community.
    let isMember: Bool
    let myRole: String?
    let hasAcceptedGuidelines: Bool

    init(_ community: Community, membership: CommunityMembership?) throws {
        self.id = try community.requireID()
        self.name = community.name
        self.slug = community.slug
        self.description = community.description
        self.category = community.category
        self.coverColorHex = community.coverColorHex
        // Pick a random backdrop from the pool each response so covers rotate per reload
        // and differ per user; fall back to a single explicit image if set.
        let pool = (community.coverImagePool ?? "")
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        self.coverImageURL = pool.randomElement() ?? community.coverImageURL
        self.isOfficial = community.isOfficial
        self.status = community.status
        self.guidelines = community.guidelines
        self.memberCount = community.memberCount

        let active = membership?.status == CommunityMemberStatus.active.rawValue
        self.isMember = active
        self.myRole = active ? membership?.role : nil
        self.hasAcceptedGuidelines = membership?.acceptedGuidelinesAt != nil
    }
}

struct CommunityReportRequest: Content {
    let reason: String
    /// "community" (default) | "user" | "message" | "post"
    let targetType: String?
    /// For user reports: the member being reported.
    let targetUserID: UUID?
}

// MARK: - Audio rooms

struct CommunityRoomDTO: Content {
    let id: UUID
    let title: String
    let status: String
    let hostID: UUID
    let hostName: String
    let isHost: Bool

    init(_ room: CommunityRoom, callerID: UUID) throws {
        self.id = try room.requireID()
        self.title = room.title
        self.status = room.status
        self.hostID = room.$host.id
        self.hostName = room.host.displayName
        self.isHost = room.$host.id == callerID
    }
}

struct CreateRoomRequest: Content {
    let title: String
}

/// Everything the client needs to connect to LiveKit for a room.
struct JoinRoomResponse: Content {
    let roomID: UUID
    let title: String
    let serverURL: String
    let token: String
    let canPublish: Bool
    /// True for the room host and community owners/moderators.
    let canModerate: Bool
    let hostID: UUID
}
