import Vapor
import Fluent

/// Weekly community polls: owners/mods open a "what are we watching?" poll,
/// members add options and vote (one vote each, revotable), and when the poll
/// closes the scheduler turns the winner into a premiere night automatically.
/// All routes require active membership in the community (same posture as the
/// board and premiere nights).
struct CommunityPollController: RouteCollection {
    static let maxOptionsAtCreate = 8
    static let maxOptionsTotal = 12
    static let defaultQuestion = "What are we watching this week?"

    func boot(routes: any RoutesBuilder) throws {
        let polls = routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .grouped("communities", ":communityID", "polls")

        polls.get("current", use: current)
        polls.post(use: create)
        polls.post(":pollID", "options", use: addOption)
        polls.post(":pollID", "vote", use: vote)
        polls.delete(":pollID", use: cancel)
    }

    // MARK: - Current poll

    /// The open poll if any, else the most recently closed poll from the last
    /// 7 days (so the community can still see last week's winner), else 404.
    @Sendable
    func current(req: Request) async throws -> PollDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let communityID = try ctx.community.requireID()

        if let open = try await CommunityPoll.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .filter(\.$status == CommunityPollStatus.open.rawValue)
            .with(\.$options)
            .sort(\.$createdAt, .descending)
            .first() {
            return try await makeDTO(open, ctx: ctx, on: req.db)
        }

        let weekAgo = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        if let recent = try await CommunityPoll.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .filter(\.$status == CommunityPollStatus.closed.rawValue)
            .filter(\.$closesAt > weekAgo)
            .with(\.$options)
            .sort(\.$closesAt, .descending)
            .first() {
            return try await makeDTO(recent, ctx: ctx, on: req.db)
        }

        throw Abort(.notFound, reason: "No poll right now.")
    }

    // MARK: - Create

    /// Owner/moderator/app-admin only. One open poll per community at a time.
    @Sendable
    func create(req: Request) async throws -> PollDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        guard canManage(ctx) else {
            throw Abort(.forbidden, reason: "Only the community's moderators can start a poll.")
        }

        let body = try req.content.decode(CreatePollRequest.self)
        let now = Date()
        guard body.closesAt > now else {
            throw Abort(.badRequest, reason: "Pick a voting deadline that's in the future.")
        }
        guard body.eventAt >= body.closesAt else {
            throw Abort(.badRequest, reason: "The premiere night has to be after voting ends.")
        }
        guard body.options.count <= Self.maxOptionsAtCreate else {
            throw Abort(.badRequest, reason: "A poll can start with up to \(Self.maxOptionsAtCreate) options.")
        }

        var cleanOptions: [(imdbID: String, title: String, year: String?, poster: String?)] = []
        var seenIDs = Set<String>()
        for option in body.options {
            let imdbID = option.imdbID.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = option.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !imdbID.isEmpty, !title.isEmpty, title.count <= 200 else {
                throw Abort(.badRequest, reason: "Each option needs a title (up to 200 characters).")
            }
            guard seenIDs.insert(imdbID).inserted else { continue }   // silently dedupe
            cleanOptions.append((imdbID, title, option.year, option.poster))
        }

        let question = (body.question ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard question.count <= 200 else {
            throw Abort(.badRequest, reason: "Keep the question under 200 characters.")
        }

        let communityID = try ctx.community.requireID()
        let alreadyOpen = try await CommunityPoll.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .filter(\.$status == CommunityPollStatus.open.rawValue)
            .count()
        guard alreadyOpen == 0 else {
            throw Abort(.conflict, reason: "There's already an open poll.")
        }

        let poll = CommunityPoll(
            communityID: communityID,
            question: question.isEmpty ? Self.defaultQuestion : question,
            closesAt: body.closesAt,
            eventAt: body.eventAt,
            createdBy: ctx.userID
        )
        try await poll.save(on: req.db)
        let pollID = try poll.requireID()

        for option in cleanOptions {
            let row = CommunityPollOption(
                pollID: pollID,
                imdbID: option.imdbID,
                title: option.title,
                year: option.year,
                poster: option.poster,
                addedBy: ctx.userID
            )
            do {
                try await row.save(on: req.db)
            } catch where isConstraintViolation(error) {
                continue   // duplicate raced in — already there, which is fine
            }
        }

        let fresh = try await findPoll(pollID, in: ctx.community, on: req.db)
        return try await makeDTO(fresh, ctx: ctx, on: req.db)
    }

    // MARK: - Add option

    /// Any active member can suggest a title while the poll is open.
    @Sendable
    func addOption(req: Request) async throws -> PollDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let poll = try await findPoll(req.parameters.require("pollID", as: UUID.self), in: ctx.community, on: req.db)
        try requireOpen(poll)

        let body = try req.content.decode(AddPollOptionRequest.self)
        let imdbID = body.imdbID.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = body.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !imdbID.isEmpty, !title.isEmpty, title.count <= 200 else {
            throw Abort(.badRequest, reason: "Pick the movie or show you want to suggest.")
        }

        guard poll.options.count < Self.maxOptionsTotal else {
            throw Abort(.badRequest, reason: "This poll is full — \(Self.maxOptionsTotal) options max.")
        }
        guard !poll.options.contains(where: { $0.imdbID == imdbID }) else {
            throw Abort(.conflict, reason: "That title is already in the poll.")
        }

        let option = CommunityPollOption(
            pollID: try poll.requireID(),
            imdbID: imdbID,
            title: title,
            year: body.year,
            poster: body.poster,
            addedBy: ctx.userID
        )
        do {
            try await option.save(on: req.db)
        } catch where isConstraintViolation(error) {
            throw Abort(.conflict, reason: "That title is already in the poll.")
        }

        let fresh = try await findPoll(try poll.requireID(), in: ctx.community, on: req.db)
        return try await makeDTO(fresh, ctx: ctx, on: req.db)
    }

    // MARK: - Vote

    /// One vote per member; voting again moves the vote to the new option.
    @Sendable
    func vote(req: Request) async throws -> PollDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let poll = try await findPoll(req.parameters.require("pollID", as: UUID.self), in: ctx.community, on: req.db)
        try requireOpen(poll)

        let body = try req.content.decode(PollVoteRequest.self)
        guard poll.options.contains(where: { $0.id == body.optionID }) else {
            throw Abort(.badRequest, reason: "That option isn't part of this poll.")
        }
        let pollID = try poll.requireID()

        if let existing = try await CommunityPollVote.query(on: req.db)
            .filter(\.$poll.$id == pollID)
            .filter(\.$user.$id == ctx.userID)
            .first() {
            existing.$option.id = body.optionID
            try await existing.save(on: req.db)
        } else {
            let vote = CommunityPollVote(pollID: pollID, optionID: body.optionID, userID: ctx.userID)
            do {
                try await vote.save(on: req.db)
            } catch where isConstraintViolation(error) {
                // Lost a race with our own double-tap — move the winner's vote instead.
                if let winner = try await CommunityPollVote.query(on: req.db)
                    .filter(\.$poll.$id == pollID)
                    .filter(\.$user.$id == ctx.userID)
                    .first() {
                    winner.$option.id = body.optionID
                    try await winner.save(on: req.db)
                }
            }
        }

        let fresh = try await findPoll(pollID, in: ctx.community, on: req.db)
        return try await makeDTO(fresh, ctx: ctx, on: req.db)
    }

    // MARK: - Cancel

    /// Poll creator, community owner/moderator, or app admin.
    @Sendable
    func cancel(req: Request) async throws -> HTTPStatus {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let poll = try await findPoll(req.parameters.require("pollID", as: UUID.self), in: ctx.community, on: req.db)

        guard poll.$creator.id == ctx.userID || canManage(ctx) else {
            throw Abort(.forbidden, reason: "Only the poll's creator or a moderator can cancel it.")
        }
        poll.status = CommunityPollStatus.cancelled.rawValue
        try await poll.save(on: req.db)
        return .noContent
    }

    // MARK: - DTO assembly

    /// Builds the wire DTO using COUNT queries (never loads vote rows in bulk).
    private func makeDTO(_ poll: CommunityPoll, ctx: Context, on db: any Database) async throws -> PollDTO {
        let pollID = try poll.requireID()

        var optionDTOs: [PollDTO.OptionDTO] = []
        var totalVotes = 0
        let myVote = try await CommunityPollVote.query(on: db)
            .filter(\.$poll.$id == pollID)
            .filter(\.$user.$id == ctx.userID)
            .first()
        let myOptionID = myVote?.$option.id

        let sortedOptions = poll.options.sorted {
            ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast)
        }
        for option in sortedOptions {
            let optionID = try option.requireID()
            let count = try await CommunityPollVote.query(on: db)
                .filter(\.$option.$id == optionID)
                .count()
            totalVotes += count
            optionDTOs.append(PollDTO.OptionDTO(
                id: optionID,
                imdbID: option.imdbID,
                title: option.title,
                year: option.year,
                poster: option.poster,
                voteCount: count,
                votedByMe: optionID == myOptionID
            ))
        }
        // voteCount desc, then createdAt asc (stable: input was createdAt-sorted).
        let ranked = optionDTOs.enumerated().sorted {
            if $0.element.voteCount != $1.element.voteCount {
                return $0.element.voteCount > $1.element.voteCount
            }
            return $0.offset < $1.offset
        }.map(\.element)

        let winner: PollDTO.WinnerDTO? = poll.winnerIMDbID.flatMap { imdbID in
            poll.winnerTitle.map { title in
                PollDTO.WinnerDTO(imdbID: imdbID, title: title, poster: poll.winnerPoster)
            }
        }

        return PollDTO(
            id: pollID,
            question: poll.question,
            closesAt: poll.closesAt,
            eventAt: poll.eventAt,
            status: poll.status,
            totalVotes: totalVotes,
            myOptionID: myOptionID,
            canManage: canManage(ctx),
            winner: winner,
            options: ranked
        )
    }

    // MARK: - Helpers

    private struct Context {
        let community: Community
        let membership: CommunityMembership?
        let user: User
        let userID: UUID
    }

    /// Community owner/moderator, or an app admin.
    private func canManage(_ ctx: Context) -> Bool {
        if ctx.user.isAdmin == true { return true }
        guard ctx.membership?.status == CommunityMemberStatus.active.rawValue else { return false }
        return ctx.membership?.role == CommunityRole.owner.rawValue
            || ctx.membership?.role == CommunityRole.moderator.rawValue
    }

    private func requireMember(_ membership: CommunityMembership?) throws {
        guard membership?.status == CommunityMemberStatus.active.rawValue else {
            throw Abort(.forbidden, reason: "Join the community to see its polls.")
        }
    }

    private func requireOpen(_ poll: CommunityPoll) throws {
        guard poll.status == CommunityPollStatus.open.rawValue, poll.closesAt > Date() else {
            throw Abort(.badRequest, reason: "Voting has closed for this poll.")
        }
    }

    /// Scoped to the community in the URL (same security posture as events/rooms).
    private func findPoll(_ pollID: UUID, in community: Community, on db: any Database) async throws -> CommunityPoll {
        guard let poll = try await CommunityPoll.query(on: db)
            .filter(\.$id == pollID)
            .filter(\.$community.$id == community.requireID())
            .with(\.$options)
            .first() else {
            throw Abort(.notFound)
        }
        return poll
    }

    private func load(_ req: Request) async throws -> Context {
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
        return Context(community: community, membership: membership, user: user, userID: userID)
    }
}
