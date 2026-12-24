import Vapor
import Fluent

/// Live audio breakout rooms inside a community (LiveKit-backed, premium-only). Members
/// create rooms and hop in to talk while watching together — no video. The server owns
/// room metadata and mints LiveKit join tokens; audio flows peer→SFU via LiveKit.
struct CommunityRoomController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let rooms = routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .grouped("communities", ":communityID", "rooms")

        rooms.get(use: list)
        rooms.post(use: create)
        rooms.post(":roomID", "join", use: join)
        rooms.post(":roomID", "end", use: end)

        let participants = rooms.grouped(":roomID", "participants", ":userID")
        participants.post("mute", use: muteParticipant)
        participants.post("unmute", use: unmuteParticipant)
        participants.post("remove", use: removeParticipant)
    }

    // MARK: - List

    /// Rooms whose host vanished (app killed, crash) would stay "live" forever;
    /// treat anything older than this as abandoned and end it lazily.
    static let staleRoomAge: TimeInterval = 12 * 60 * 60

    @Sendable
    func list(req: Request) async throws -> [CommunityRoomDTO] {
        let (community, membership, user) = try await load(req)
        try requireMember(membership)
        let callerID = try user.requireID()
        let rooms = try await CommunityRoom.query(on: req.db)
            .filter(\.$community.$id == community.requireID())
            .filter(\.$status == CommunityRoomStatus.live.rawValue)
            .with(\.$host)
            .sort(\.$createdAt, .descending)
            .all()

        // Lazily sweep abandoned rooms out of the listing.
        let cutoff = Date().addingTimeInterval(-Self.staleRoomAge)
        var live: [CommunityRoom] = []
        for room in rooms {
            if let created = room.createdAt, created < cutoff {
                room.status = CommunityRoomStatus.ended.rawValue
                try? await room.save(on: req.db)
            } else {
                live.append(room)
            }
        }
        return try live.map { try CommunityRoomDTO($0, callerID: callerID) }
    }

    // MARK: - Create

    @Sendable
    func create(req: Request) async throws -> JoinRoomResponse {
        let (community, membership, user) = try await load(req)
        try requirePremium(user)
        try requireMember(membership)

        let body = try req.content.decode(CreateRoomRequest.self)
        let title = body.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(title.count) else {
            throw Abort(.badRequest, reason: "Give your room a title (up to 80 characters).")
        }

        // One live room per host per community: if they already have one (e.g. the app
        // died before they entered it), put them back in it instead of stacking duplicates.
        if let existing = try await CommunityRoom.query(on: req.db)
            .filter(\.$community.$id == community.requireID())
            .filter(\.$host.$id == user.requireID())
            .filter(\.$status == CommunityRoomStatus.live.rawValue)
            .first() {
            return try tokenResponse(for: existing, user: user, canPublish: true, canModerate: true)
        }

        let room = CommunityRoom(
            communityID: try community.requireID(),
            hostID: try user.requireID(),
            title: title,
            livekitRoom: "community-\(try community.requireID().uuidString)-\(UUID().uuidString)"
        )
        try await room.save(on: req.db)
        return try tokenResponse(for: room, user: user, canPublish: true, canModerate: true)
    }

    // MARK: - Join

    @Sendable
    func join(req: Request) async throws -> JoinRoomResponse {
        let (community, membership, user) = try await load(req)
        try requirePremium(user)
        try requireMember(membership)

        let room = try await findRoom(req, in: community)
        guard room.status == CommunityRoomStatus.live.rawValue else {
            throw Abort(.gone, reason: "This room has ended.")
        }
        let userID = try user.requireID()
        guard !room.isBanned(userID) else {
            throw Abort(.forbidden, reason: "You were removed from this room.")
        }
        // Everyone in a breakout room can speak; the host or a moderator can mute/remove.
        let canModerate = room.$host.id == userID || isCommunityModerator(membership)
        return try tokenResponse(for: room, user: user, canPublish: true, canModerate: canModerate)
    }

    // MARK: - End

    @Sendable
    func end(req: Request) async throws -> HTTPStatus {
        let (community, membership, user) = try await load(req)
        let room = try await findRoom(req, in: community)
        let userID = try user.requireID()
        guard room.$host.id == userID || isCommunityModerator(membership) else {
            throw Abort(.forbidden, reason: "Only the host or a moderator can end this room.")
        }
        room.status = CommunityRoomStatus.ended.rawValue
        try await room.save(on: req.db)
        // Disconnect anyone still in the room. Best-effort: the room is already marked ended.
        do {
            try await LiveKitRoomService.deleteRoom(room.livekitRoom, on: req)
        } catch {
            req.logger.warning("Couldn't close LiveKit room \(room.livekitRoom): \(error)")
        }
        return .noContent
    }

    // MARK: - Moderation

    @Sendable
    func muteParticipant(req: Request) async throws -> HTTPStatus {
        let (room, targetID) = try await moderationTarget(req)
        try await LiveKitRoomService.setCanPublish(false, identity: targetID.uuidString, room: room.livekitRoom, on: req)
        return .noContent
    }

    @Sendable
    func unmuteParticipant(req: Request) async throws -> HTTPStatus {
        let (room, targetID) = try await moderationTarget(req)
        try await LiveKitRoomService.setCanPublish(true, identity: targetID.uuidString, room: room.livekitRoom, on: req)
        return .noContent
    }

    /// Removes someone from the room and blocks them from rejoining it.
    @Sendable
    func removeParticipant(req: Request) async throws -> HTTPStatus {
        let (room, targetID) = try await moderationTarget(req)
        room.ban(targetID)
        try await room.save(on: req.db)
        do {
            try await LiveKitRoomService.removeParticipant(identity: targetID.uuidString, room: room.livekitRoom, on: req)
        } catch {
            // They may have already left; the ban still keeps them out.
            req.logger.info("RemoveParticipant for \(targetID) failed (likely already left): \(error)")
        }
        return .noContent
    }

    /// Validates that the caller can moderate this room and returns the target user.
    /// Nobody can moderate themselves or the room's host.
    private func moderationTarget(_ req: Request) async throws -> (CommunityRoom, UUID) {
        let (community, membership, user) = try await load(req)
        let room = try await findRoom(req, in: community)
        let callerID = try user.requireID()
        guard room.$host.id == callerID || isCommunityModerator(membership) else {
            throw Abort(.forbidden, reason: "Only the host or a moderator can do that.")
        }
        guard room.status == CommunityRoomStatus.live.rawValue else {
            throw Abort(.gone, reason: "This room has ended.")
        }
        guard let targetID = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }
        guard targetID != callerID, targetID != room.$host.id else {
            throw Abort(.badRequest, reason: "You can't do that to this person.")
        }
        return (room, targetID)
    }

    // MARK: - Helpers

    private func isCommunityModerator(_ membership: CommunityMembership?) -> Bool {
        guard membership?.status == CommunityMemberStatus.active.rawValue else { return false }
        return membership?.role == CommunityRole.owner.rawValue
            || membership?.role == CommunityRole.moderator.rawValue
    }

    private func tokenResponse(for room: CommunityRoom, user: User, canPublish: Bool, canModerate: Bool) throws -> JoinRoomResponse {
        guard let serverURL = LiveKitConfig.url, LiveKitConfig.isConfigured else {
            throw Abort(.serviceUnavailable, reason: "Audio rooms aren't available yet.")
        }
        let token = try LiveKitTokenService.mint(
            identity: try user.requireID().uuidString,
            name: user.displayName,
            room: room.livekitRoom,
            canPublish: canPublish
        )
        return JoinRoomResponse(
            roomID: try room.requireID(),
            title: room.title,
            serverURL: serverURL,
            token: token,
            canPublish: canPublish,
            canModerate: canModerate,
            hostID: room.$host.id
        )
    }

    private func requirePremium(_ user: User) throws {
        guard user.isPremium else {
            // 402 is the app-wide "needs premium" signal (403 stays for bans/roles).
            throw Abort(.paymentRequired, reason: "Audio rooms are a Premium feature.")
        }
    }

    private func requireMember(_ membership: CommunityMembership?) throws {
        guard membership?.status == CommunityMemberStatus.active.rawValue else {
            throw Abort(.forbidden, reason: "Join the community to use audio rooms.")
        }
    }

    /// Looks up the room, scoped to the community in the URL. The scoping is a security
    /// requirement: membership/moderator checks run against `:communityID`, so a room
    /// from any other community must 404 rather than inherit those privileges.
    private func findRoom(_ req: Request, in community: Community) async throws -> CommunityRoom {
        guard let roomID = req.parameters.get("roomID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid roomID")
        }
        guard let room = try await CommunityRoom.query(on: req.db)
            .filter(\.$id == roomID)
            .filter(\.$community.$id == community.requireID())
            .with(\.$host)
            .first() else {
            throw Abort(.notFound)
        }
        return room
    }

    private func load(_ req: Request) async throws -> (Community, CommunityMembership?, User) {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let communityID = req.parameters.get("communityID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid communityID")
        }
        guard let community = try await Community.find(communityID, on: req.db) else {
            throw Abort(.notFound)
        }
        let membership = try await CommunityMembership.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .filter(\.$user.$id == userID)
            .first()
        return (community, membership, user)
    }
}
