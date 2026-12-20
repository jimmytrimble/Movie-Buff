import Vapor
import Fluent

/// "Premiere Nights" — scheduled community screenings. Any active member can plan
/// one; members RSVP and the event shows as live during its window so everyone can
/// hop into an audio room and press play together.
struct CommunityEventController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let events = routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .grouped("communities", ":communityID", "events")

        events.get(use: list)
        events.post(use: create)
        events.post(":eventID", "rsvp", use: toggleRSVP)
        events.delete(":eventID", use: delete)

        // Cross-community: every upcoming premiere the caller RSVP'd to
        // (feeds the lock-screen widget).
        routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .get("me", "premieres", use: myPremieres)
    }

    // MARK: - My upcoming premieres

    @Sendable
    func myPremieres(req: Request) async throws -> [MyPremiereDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()

        let horizon = Date().addingTimeInterval(-CommunityEvent.liveWindow)
        let rsvps = try await CommunityEventRSVP.query(on: req.db)
            .filter(\.$user.$id == userID)
            .with(\.$event, { $0.with(\.$community) })
            .all()

        return rsvps
            .map(\.event)
            .filter { $0.startsAt > horizon }
            .sorted { $0.startsAt < $1.startsAt }
            .prefix(10)
            .compactMap { event in
                guard let id = event.id else { return nil }
                return MyPremiereDTO(
                    id: id,
                    movieTitle: event.movieTitle,
                    imdbID: event.imdbID,
                    posterURL: event.posterURL,
                    startsAt: event.startsAt,
                    communityID: event.$community.id,
                    communityName: event.community.name
                )
            }
    }

    // MARK: - List (upcoming + currently live)

    @Sendable
    func list(req: Request) async throws -> [CommunityEventDTO] {
        let (community, membership, user) = try await load(req)
        try requireMember(membership)
        let callerID = try user.requireID()

        let horizon = Date().addingTimeInterval(-CommunityEvent.liveWindow)
        let events = try await CommunityEvent.query(on: req.db)
            .filter(\.$community.$id == community.requireID())
            .filter(\.$startsAt > horizon)
            .with(\.$creator)
            .with(\.$rsvps)
            .sort(\.$startsAt, .ascending)
            .all()

        let canModerate = isCommunityModerator(membership)
        return try events.map { try CommunityEventDTO($0, callerID: callerID, canModerate: canModerate) }
    }

    // MARK: - Create

    @Sendable
    func create(req: Request) async throws -> CommunityEventDTO {
        let (community, membership, user) = try await load(req)
        try requireMember(membership)

        let body = try req.content.decode(CreateCommunityEventRequest.self)
        let title = body.movieTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...120).contains(title.count) else {
            throw Abort(.badRequest, reason: "Pick the movie or show you're premiering.")
        }
        guard body.startsAt > Date().addingTimeInterval(-60 * 60) else {
            throw Abort(.badRequest, reason: "Pick a start time that hasn't already passed.")
        }
        guard body.startsAt < Date().addingTimeInterval(90 * 24 * 60 * 60) else {
            throw Abort(.badRequest, reason: "Premiere nights can be planned up to 90 days out.")
        }

        let event = CommunityEvent(
            communityID: try community.requireID(),
            creatorID: try user.requireID(),
            movieTitle: title,
            imdbID: body.imdbID,
            posterURL: body.posterURL,
            startsAt: body.startsAt
        )
        try await event.save(on: req.db)
        // The planner is going, obviously.
        try await CommunityEventRSVP(eventID: event.requireID(), userID: user.requireID())
            .save(on: req.db)

        let fresh = try await findEvent(try event.requireID(), in: community, on: req.db)
        return try CommunityEventDTO(fresh, callerID: try user.requireID(),
                                     canModerate: isCommunityModerator(membership))
    }

    // MARK: - RSVP toggle

    @Sendable
    func toggleRSVP(req: Request) async throws -> CommunityEventDTO {
        let (community, membership, user) = try await load(req)
        try requireMember(membership)
        let userID = try user.requireID()
        guard let eventID = req.parameters.get("eventID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid eventID")
        }
        // Validates the event exists and belongs to this community before touching RSVPs.
        _ = try await findEvent(eventID, in: community, on: req.db)

        if let existing = try await CommunityEventRSVP.query(on: req.db)
            .filter(\.$event.$id == eventID)
            .filter(\.$user.$id == userID)
            .first() {
            try await existing.delete(on: req.db)
        } else {
            try await CommunityEventRSVP(eventID: eventID, userID: userID).save(on: req.db)
        }

        let fresh = try await findEvent(eventID, in: community, on: req.db)
        return try CommunityEventDTO(fresh, callerID: userID,
                                     canModerate: isCommunityModerator(membership))
    }

    // MARK: - Delete

    @Sendable
    func delete(req: Request) async throws -> HTTPStatus {
        let (community, membership, user) = try await load(req)
        let userID = try user.requireID()
        guard let eventID = req.parameters.get("eventID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid eventID")
        }
        let event = try await findEvent(eventID, in: community, on: req.db)
        guard event.$creator.id == userID || isCommunityModerator(membership) else {
            throw Abort(.forbidden, reason: "Only the planner or a moderator can cancel this.")
        }
        try await event.delete(on: req.db)
        return .noContent
    }

    // MARK: - Helpers

    /// Scoped to the community in the URL (same security posture as audio rooms).
    private func findEvent(
        _ eventID: UUID,
        in community: Community,
        on db: any Database
    ) async throws -> CommunityEvent {
        guard let event = try await CommunityEvent.query(on: db)
            .filter(\.$id == eventID)
            .filter(\.$community.$id == community.requireID())
            .with(\.$creator)
            .with(\.$rsvps)
            .first() else {
            throw Abort(.notFound)
        }
        return event
    }

    private func isCommunityModerator(_ membership: CommunityMembership?) -> Bool {
        guard membership?.status == CommunityMemberStatus.active.rawValue else { return false }
        return membership?.role == CommunityRole.owner.rawValue
            || membership?.role == CommunityRole.moderator.rawValue
    }

    private func requireMember(_ membership: CommunityMembership?) throws {
        guard membership?.status == CommunityMemberStatus.active.rawValue else {
            throw Abort(.forbidden, reason: "Join the community to see premiere nights.")
        }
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
