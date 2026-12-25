import Vapor
import Fluent

/// The customizable, Fable-style layout of a community: creator-defined chat
/// channels, a "Currently watching" title, and dated milestones whose
/// discussion threads are board posts. Reading is open to any signed-in user
/// (it doubles as the pre-join preview); editing is owner/moderator only.
struct CommunityStructureController: RouteCollection {
    private static let maxChannels = 12
    private static let maxMilestones = 20
    private static let maxThreadsPerMilestone = 40

    func boot(routes: any RoutesBuilder) throws {
        let community = routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .grouped("communities", ":communityID")

        community.get("structure", use: structure)
        community.put("current", use: setCurrent)

        let channels = community.grouped("channels")
        channels.post(use: createChannel)
        channels.patch(":channelID", use: updateChannel)
        channels.delete(":channelID", use: deleteChannel)

        let milestones = community.grouped("milestones")
        milestones.post(use: createMilestone)
        milestones.patch(":milestoneID", use: updateMilestone)
        milestones.delete(":milestoneID", use: deleteMilestone)
        milestones.post(":milestoneID", "threads", use: createThread)
    }

    // MARK: - Read

    @Sendable
    func structure(req: Request) async throws -> CommunityStructureDTO {
        let (community, membership, _) = try await load(req)
        let communityID = try community.requireID()

        // Channels, Lobby first. Counts are per-channel COUNT queries — the
        // channel cap keeps this a handful of cheap indexed counts.
        let channels = try await CommunityChannel.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .sort(\.$sortOrder)
            .sort(\.$createdAt)
            .all()

        let lobbyCount = try await CommunityMessage.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .filter(\.$channel.$id == nil)
            .count()
        var channelDTOs = [CommunityChannelDTO(
            id: nil, name: "Lobby", emoji: "🛋️", sortOrder: -1, messageCount: lobbyCount
        )]
        for channel in channels {
            let count = try await CommunityMessage.query(on: req.db)
                .filter(\.$channel.$id == channel.requireID())
                .count()
            channelDTOs.append(CommunityChannelDTO(
                id: try channel.requireID(),
                name: channel.name,
                emoji: channel.emoji,
                sortOrder: channel.sortOrder,
                messageCount: count
            ))
        }

        // Milestones + their threads (posts), with comment counts.
        let milestones = try await CommunityMilestone.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .sort(\.$sortOrder)
            .sort(\.$createdAt)
            .all()
        let threads = milestones.isEmpty ? [] : try await CommunityPost.query(on: req.db)
            .filter(\.$milestone.$id ~~ milestones.map { try $0.requireID() })
            .with(\.$comments)
            .sort(\.$createdAt)
            .all()
        let threadsByMilestone = Dictionary(grouping: threads) { $0.$milestone.id }

        let milestoneDTOs = try milestones.map { milestone in
            let own = threadsByMilestone[try milestone.requireID()] ?? []
            return CommunityMilestoneDTO(
                id: try milestone.requireID(),
                title: milestone.title,
                date: milestone.date,
                sortOrder: milestone.sortOrder,
                threads: try own.map {
                    CommunityThreadDTO(
                        postID: try $0.requireID(),
                        title: $0.title,
                        commentCount: $0.comments.count
                    )
                }
            )
        }

        var current: CurrentlyWatchingDTO?
        if let imdbID = community.currentImdbID, let title = community.currentTitle {
            current = CurrentlyWatchingDTO(
                imdbID: imdbID,
                title: title,
                year: community.currentYear,
                posterURL: community.currentPosterURL
            )
        }

        return CommunityStructureDTO(
            channels: channelDTOs,
            currentlyWatching: current,
            milestones: milestoneDTOs,
            canEdit: isModerator(membership)
        )
    }

    // MARK: - Currently watching

    @Sendable
    func setCurrent(req: Request) async throws -> CommunityStructureDTO {
        let (community, membership, _) = try await load(req)
        try requireModerator(membership)
        let body = try req.content.decode(SetCurrentlyWatchingRequest.self)

        let imdbID = body.imdbID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if imdbID.isEmpty {
            community.currentImdbID = nil
            community.currentTitle = nil
            community.currentYear = nil
            community.currentPosterURL = nil
        } else {
            guard imdbID.count <= 32 else {
                throw Abort(.badRequest, reason: "That title ID doesn't look right.")
            }
            // Resolve server-side so the card can't be spoofed with arbitrary text.
            let omdb = try OMDBService.make(for: req)
            guard let detail = try? await OMDBDetailCache.shared.detail(for: imdbID, using: omdb) else {
                throw Abort(.badRequest, reason: "We couldn't find that title — try picking it from search again.")
            }
            community.currentImdbID = detail.imdbID
            community.currentTitle = detail.title
            community.currentYear = detail.year
            community.currentPosterURL = (detail.poster == "N/A") ? nil : detail.poster
        }
        try await community.save(on: req.db)
        return try await structure(req: req)
    }

    // MARK: - Channels

    @Sendable
    func createChannel(req: Request) async throws -> CommunityChannelDTO {
        let (community, membership, _) = try await load(req)
        try requireModerator(membership)
        let communityID = try community.requireID()
        let body = try req.content.decode(CreateChannelRequest.self)

        let name = body.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(name.count) else {
            throw Abort(.badRequest, reason: "Give the room a name (up to 40 characters).")
        }
        let emoji = Self.sanitizedEmoji(body.emoji)

        let count = try await CommunityChannel.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .count()
        guard count < Self.maxChannels else {
            throw Abort(.badRequest, reason: "A theater can have up to \(Self.maxChannels) chat rooms.")
        }

        let channel = CommunityChannel(
            communityID: communityID, name: name, emoji: emoji, sortOrder: count
        )
        try await channel.save(on: req.db)
        return CommunityChannelDTO(
            id: try channel.requireID(), name: name, emoji: emoji,
            sortOrder: channel.sortOrder, messageCount: 0
        )
    }

    @Sendable
    func updateChannel(req: Request) async throws -> HTTPStatus {
        let (community, membership, _) = try await load(req)
        try requireModerator(membership)
        let channel = try await findChannel(req, in: community)
        let body = try req.content.decode(UpdateChannelRequest.self)

        if let raw = body.name {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...40).contains(name.count) else {
                throw Abort(.badRequest, reason: "Room names can be up to 40 characters.")
            }
            channel.name = name
        }
        if let emoji = body.emoji {
            channel.emoji = Self.sanitizedEmoji(emoji)
        }
        if let order = body.sortOrder {
            channel.sortOrder = max(0, min(order, Self.maxChannels))
        }
        try await channel.save(on: req.db)
        return .noContent
    }

    @Sendable
    func deleteChannel(req: Request) async throws -> HTTPStatus {
        let (community, membership, _) = try await load(req)
        try requireModerator(membership)
        let channel = try await findChannel(req, in: community)
        // Messages in the channel cascade-delete with it (FK onDelete).
        try await channel.delete(on: req.db)
        return .noContent
    }

    // MARK: - Milestones

    @Sendable
    func createMilestone(req: Request) async throws -> CommunityMilestoneDTO {
        let (community, membership, _) = try await load(req)
        try requireModerator(membership)
        let communityID = try community.requireID()
        let body = try req.content.decode(CreateMilestoneRequest.self)

        let title = body.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(title.count) else {
            throw Abort(.badRequest, reason: "Give the milestone a title (up to 60 characters).")
        }
        let date = try Self.validatedDate(body.date)

        let count = try await CommunityMilestone.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .count()
        guard count < Self.maxMilestones else {
            throw Abort(.badRequest, reason: "A theater can have up to \(Self.maxMilestones) milestones.")
        }

        let milestone = CommunityMilestone(
            communityID: communityID, title: title, date: date, sortOrder: count
        )
        try await milestone.save(on: req.db)
        return CommunityMilestoneDTO(
            id: try milestone.requireID(), title: title, date: date,
            sortOrder: milestone.sortOrder, threads: []
        )
    }

    @Sendable
    func updateMilestone(req: Request) async throws -> HTTPStatus {
        let (community, membership, _) = try await load(req)
        try requireModerator(membership)
        let milestone = try await findMilestone(req, in: community)
        let body = try req.content.decode(UpdateMilestoneRequest.self)

        if let raw = body.title {
            let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...60).contains(title.count) else {
                throw Abort(.badRequest, reason: "Milestone titles can be up to 60 characters.")
            }
            milestone.title = title
        }
        if let raw = body.date {
            // Empty string clears the date chip.
            milestone.date = raw.isEmpty ? nil : try Self.validatedDate(raw)
        }
        if let order = body.sortOrder {
            milestone.sortOrder = max(0, min(order, Self.maxMilestones))
        }
        try await milestone.save(on: req.db)
        return .noContent
    }

    @Sendable
    func deleteMilestone(req: Request) async throws -> HTTPStatus {
        let (community, membership, _) = try await load(req)
        try requireModerator(membership)
        let milestone = try await findMilestone(req, in: community)
        // Threads survive as regular board posts (FK sets milestone_id NULL) —
        // deleting a schedule must never delete members' discussions.
        try await milestone.delete(on: req.db)
        return .noContent
    }

    /// Creates a discussion thread under a milestone — a board post authored
    /// by the moderator, so comments/likes/moderation all work as usual.
    @Sendable
    func createThread(req: Request) async throws -> CommunityThreadDTO {
        let (community, membership, user) = try await load(req)
        try requireModerator(membership)
        let milestone = try await findMilestone(req, in: community)
        let body = try req.content.decode(CreateThreadRequest.self)

        let title = body.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(title.count) else {
            throw Abort(.badRequest, reason: "Give the thread a title (up to 80 characters).")
        }

        let existing = try await CommunityPost.query(on: req.db)
            .filter(\.$milestone.$id == milestone.requireID())
            .count()
        guard existing < Self.maxThreadsPerMilestone else {
            throw Abort(.badRequest, reason: "A milestone can have up to \(Self.maxThreadsPerMilestone) threads.")
        }

        let post = CommunityPost(
            communityID: try community.requireID(),
            authorID: try user.requireID(),
            title: title,
            body: ""
        )
        post.$milestone.id = try milestone.requireID()
        try await post.save(on: req.db)
        return CommunityThreadDTO(postID: try post.requireID(), title: title, commentCount: 0)
    }

    // MARK: - Helpers

    private static func sanitizedEmoji(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4 else { return "💬" }
        return trimmed
    }

    /// Accepts only "yyyy-MM-dd"; nil passes through.
    private static func validatedDate(_ raw: String?) throws -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        guard raw.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil else {
            throw Abort(.badRequest, reason: "That date doesn't look right.")
        }
        return raw
    }

    private func isModerator(_ membership: CommunityMembership?) -> Bool {
        guard membership?.status == CommunityMemberStatus.active.rawValue else { return false }
        return membership?.role == CommunityRole.owner.rawValue
            || membership?.role == CommunityRole.moderator.rawValue
    }

    private func requireModerator(_ membership: CommunityMembership?) throws {
        guard isModerator(membership) else {
            throw Abort(.forbidden, reason: "Only the owner or a moderator can customize this theater.")
        }
    }

    private func findChannel(_ req: Request, in community: Community) async throws -> CommunityChannel {
        guard let channelID = req.parameters.get("channelID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid channelID")
        }
        guard let channel = try await CommunityChannel.query(on: req.db)
            .filter(\.$id == channelID)
            .filter(\.$community.$id == community.requireID())
            .first() else {
            throw Abort(.notFound)
        }
        return channel
    }

    private func findMilestone(_ req: Request, in community: Community) async throws -> CommunityMilestone {
        guard let milestoneID = req.parameters.get("milestoneID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid milestoneID")
        }
        guard let milestone = try await CommunityMilestone.query(on: req.db)
            .filter(\.$id == milestoneID)
            .filter(\.$community.$id == community.requireID())
            .first() else {
            throw Abort(.notFound)
        }
        return milestone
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
