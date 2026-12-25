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

// MARK: - Proposals (Phase 1b)

/// A user-proposed community gathering votes to go live.
struct CommunityProposalDTO: Content {
    let id: UUID
    let name: String
    let description: String
    let category: String
    let coverColorHex: String
    let creatorName: String
    let votes: Int
    let required: Int
    let iVoted: Bool
    let isMine: Bool
    let createdAt: Date?
    /// Moderation review: "pending" | "approved" (nil = pending, predates review).
    let reviewStatus: String?
}

struct CreateCommunityProposalRequest: Content {
    let name: String
    let description: String
    let category: String?
}

/// Admin decision on a proposed community. The reason is relayed to the creator.
struct ReviewProposalRequest: Content {
    let approve: Bool
    let reason: String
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

// MARK: - Premiere Nights

struct MyPremiereDTO: Content {
    let id: UUID
    let movieTitle: String
    let imdbID: String?
    let posterURL: String?
    let startsAt: Date
    let communityID: UUID
    let communityName: String
}

struct CommunityEventDTO: Content {
    let id: UUID
    let movieTitle: String
    let imdbID: String?
    let posterURL: String?
    let startsAt: Date
    let hostName: String
    let goingCount: Int
    let isGoing: Bool
    /// Within the live window (start → +4h) right now.
    let isLive: Bool
    /// Caller may cancel it (planner or community moderator).
    let canDelete: Bool

    init(_ event: CommunityEvent, callerID: UUID, canModerate: Bool) throws {
        self.id = try event.requireID()
        self.movieTitle = event.movieTitle
        self.imdbID = event.imdbID
        self.posterURL = event.posterURL
        self.startsAt = event.startsAt
        self.hostName = event.creator.displayName
        self.goingCount = event.rsvps.count
        self.isGoing = event.rsvps.contains { $0.$user.id == callerID }
        let now = Date()
        self.isLive = event.startsAt <= now && now < event.startsAt.addingTimeInterval(CommunityEvent.liveWindow)
        self.canDelete = event.$creator.id == callerID || canModerate
    }
}

struct CreateCommunityEventRequest: Content {
    let movieTitle: String
    let imdbID: String?
    let posterURL: String?
    let startsAt: Date
}

// MARK: - Community board (forum)

/// A board post with its social counts, shaped for the caller.
struct CommunityPostDTO: Content {
    let id: UUID
    let title: String
    let body: String
    let authorID: UUID
    let authorName: String
    /// The author's community role ("owner"/"moderator") for flair; nil for members.
    let authorRole: String?
    let isPinned: Bool
    let likeCount: Int
    let commentCount: Int
    let likedByMe: Bool
    let isMine: Bool
    /// Caller may pin/remove any post here (community moderator/owner or app admin).
    let canModerate: Bool
    /// Optional movie attachment.
    let imdbID: String?
    let movieTitle: String?
    let movieYear: String?
    let moviePoster: String?
    /// Set once the author has edited the post.
    let editedAt: Date?
    let createdAt: Date?
}

struct CreateCommunityPostRequest: Content {
    let title: String
    let body: String
    /// Optional movie attachment (imdbID + movieTitle required together).
    let imdbID: String?
    let movieTitle: String?
    let movieYear: String?
    let moviePoster: String?
}

/// Author-only edit of title/body (attachment stays as posted).
struct EditCommunityPostRequest: Content {
    let title: String
    let body: String
}

struct CommunityPostCommentDTO: Content {
    let id: UUID
    /// Top-level comment this reply belongs to; nil for top-level comments.
    let parentID: UUID?
    let authorID: UUID
    let authorName: String
    let authorRole: String?
    let body: String
    let likeCount: Int
    let likedByMe: Bool
    let createdAt: Date?
    let isMine: Bool
    /// Author, community moderator/owner, or app admin.
    let canDelete: Bool
}

struct CreateCommunityPostCommentRequest: Content {
    let body: String
    /// Reply target: a top-level comment's id (replies-to-replies re-anchor to the root).
    let parentID: UUID?
}

/// A community member with their role, for the manage-members sheet.
struct CommunityMemberDTO: Content {
    let userID: UUID
    let displayName: String
    let name: String?
    let role: String
    let avatarBase64: String?
    let joinedAt: Date?
}

/// Owner-only role change: "moderator" or "member".
struct UpdateMemberRoleRequest: Content {
    let role: String
}

// MARK: - Community structure (Fable-style layout)

/// One chat channel. The implicit Lobby is serialized with a nil id — it
/// always exists and can't be renamed or deleted.
struct CommunityChannelDTO: Content {
    let id: UUID?
    let name: String
    let emoji: String
    let sortOrder: Int
    let messageCount: Int
}

/// One discussion thread under a milestone (backed by a board post).
struct CommunityThreadDTO: Content {
    let postID: UUID
    let title: String
    let commentCount: Int
}

struct CommunityMilestoneDTO: Content {
    let id: UUID
    let title: String
    /// Optional display date, "yyyy-MM-dd".
    let date: String?
    let sortOrder: Int
    let threads: [CommunityThreadDTO]
}

struct CurrentlyWatchingDTO: Content {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
}

/// The whole customizable layout of a community in one response.
struct CommunityStructureDTO: Content {
    let channels: [CommunityChannelDTO]
    let currentlyWatching: CurrentlyWatchingDTO?
    let milestones: [CommunityMilestoneDTO]
    /// Caller is the owner or a moderator and may customize the layout.
    let canEdit: Bool
}

struct CreateChannelRequest: Content {
    let name: String
    let emoji: String?
}

struct UpdateChannelRequest: Content {
    let name: String?
    let emoji: String?
    let sortOrder: Int?
}

/// nil / empty imdbID clears the card.
struct SetCurrentlyWatchingRequest: Content {
    let imdbID: String?
}

struct CreateMilestoneRequest: Content {
    let title: String
    /// Optional "yyyy-MM-dd".
    let date: String?
}

struct UpdateMilestoneRequest: Content {
    let title: String?
    let date: String?
    let sortOrder: Int?
}

struct CreateThreadRequest: Content {
    let title: String
}

// MARK: - Community chat

struct CommunityMessageDTO: Content {
    let id: UUID
    let authorID: UUID
    let authorName: String
    let content: String
    let createdAt: Date?
    /// Convenience for history responses; live frames send false and the client
    /// compares `authorID` against its own user instead.
    let isMine: Bool

    init(id: UUID, authorID: UUID, authorName: String, content: String, createdAt: Date?, isMine: Bool) {
        self.id = id
        self.authorID = authorID
        self.authorName = authorName
        self.content = content
        self.createdAt = createdAt
        self.isMine = isMine
    }

    init(_ message: CommunityMessage, callerID: UUID) throws {
        self.id = try message.requireID()
        self.authorID = message.$user.id
        self.authorName = message.user.displayName
        self.content = message.content
        self.createdAt = message.createdAt
        self.isMine = message.$user.id == callerID
    }
}
