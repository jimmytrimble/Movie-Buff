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
    }

    // MARK: - List

    @Sendable
    func list(req: Request) async throws -> [CommunityRoomDTO] {
        let (community, _, user) = try await load(req)
        let callerID = try user.requireID()
        let rooms = try await CommunityRoom.query(on: req.db)
            .filter(\.$community.$id == community.requireID())
            .filter(\.$status == CommunityRoomStatus.live.rawValue)
            .with(\.$host)
            .sort(\.$createdAt, .descending)
            .all()
        return try rooms.map { try CommunityRoomDTO($0, callerID: callerID) }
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

        let room = CommunityRoom(
            communityID: try community.requireID(),
            hostID: try user.requireID(),
            title: title,
            livekitRoom: "community-\(try community.requireID().uuidString)-\(UUID().uuidString)"
        )
        try await room.save(on: req.db)
        return try tokenResponse(for: room, user: user, canPublish: true)
    }

    // MARK: - Join

    @Sendable
    func join(req: Request) async throws -> JoinRoomResponse {
        let (_, membership, user) = try await load(req)
        try requirePremium(user)
        try requireMember(membership)

        let room = try await findRoom(req)
        guard room.status == CommunityRoomStatus.live.rawValue else {
            throw Abort(.gone, reason: "This room has ended.")
        }
        // Everyone in a breakout room can speak; hosts/mods can mute via LiveKit later.
        return try tokenResponse(for: room, user: user, canPublish: true)
    }

    // MARK: - End

    @Sendable
    func end(req: Request) async throws -> HTTPStatus {
        let (_, membership, user) = try await load(req)
        let room = try await findRoom(req)
        let userID = try user.requireID()
        let isModerator = membership?.role == CommunityRole.owner.rawValue
            || membership?.role == CommunityRole.moderator.rawValue
        guard room.$host.id == userID || isModerator else {
            throw Abort(.forbidden, reason: "Only the host or a moderator can end this room.")
        }
        room.status = CommunityRoomStatus.ended.rawValue
        try await room.save(on: req.db)
        return .noContent
    }

    // MARK: - Helpers

    private func tokenResponse(for room: CommunityRoom, user: User, canPublish: Bool) throws -> JoinRoomResponse {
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
            canPublish: canPublish
        )
    }

    private func requirePremium(_ user: User) throws {
        guard user.isPremium else {
            throw Abort(.forbidden, reason: "Audio rooms are a Premium feature.")
        }
    }

    private func requireMember(_ membership: CommunityMembership?) throws {
        guard membership?.status == CommunityMemberStatus.active.rawValue else {
            throw Abort(.forbidden, reason: "Join the community to use audio rooms.")
        }
    }

    private func findRoom(_ req: Request) async throws -> CommunityRoom {
        guard let roomID = req.parameters.get("roomID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid roomID")
        }
        guard let room = try await CommunityRoom.query(on: req.db)
            .filter(\.$id == roomID)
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
