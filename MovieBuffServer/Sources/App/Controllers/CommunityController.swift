import Vapor
import Fluent

/// Communities (Phase 1 / Milestone 1): browse live communities, join/leave, and accept
/// guidelines. Chat, posts, moderation, and watch parties land in later milestones.
/// Free with limits — joining is capped for free accounts.
struct CommunityController: RouteCollection {
    /// Free accounts can be an active member of at most this many communities.
    static let freeJoinLimit = 5

    /// A representative title per official community, used to fetch a TMDb backdrop for
    /// the cover (resolved lazily and cached in `coverImageURL`). TMDb images are
    /// attributed in the app's legal/about screens.
    static let backdropQueries: [String: String] = [
        "marvel":        "The Avengers",
        "star-wars":     "Star Wars",
        "hunger-games":  "The Hunger Games",
        "silo":          "Silo",
        "rom-coms":      "Crazy Rich Asians",
        "horror":        "The Conjuring",
        "comedy":        "Superbad",
        "sci-fi":        "Interstellar",
        "thriller":      "Gone Girl",
        "anime":         "Spirited Away",
        "a24-indie":     "Everything Everywhere All at Once",
        "classics":      "Casablanca",
    ]

    func boot(routes: any RoutesBuilder) throws {
        let protected = routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .grouped("communities")

        protected.get(use: list)
        protected.get("suggested", use: suggested)
        protected.get("proposed", use: proposed)
        protected.post(use: propose)
        protected.post(":communityID", "vote", use: voteProposal)
        protected.post(":communityID", "review", use: reviewProposal)
        protected.delete(":communityID", use: withdrawProposal)
        protected.get(":communityID", use: get)
        protected.post(":communityID", "join", use: join)
        protected.post(":communityID", "leave", use: leave)
        protected.post(":communityID", "accept-guidelines", use: acceptGuidelines)
        protected.post(":communityID", "report", use: report)
        protected.post(":communityID", "members", ":userID", "ban", use: banMember)
    }

    // MARK: - Listing

    @Sendable
    func list(req: Request) async throws -> [CommunityDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()

        var query = Community.query(on: req.db)
            .filter(\.$status == CommunityStatus.live.rawValue)
        if let category = req.query[String.self, at: "category"], !category.isEmpty {
            query = query.filter(\.$category == category)
        }
        if let q = req.query[String.self, at: "q"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !q.isEmpty {
            query = query.filter(\.$name ~~ q)
        }

        let communities = try await query
            .sort(\.$memberCount, .descending)
            .sort(\.$name)
            .limit(100)
            .all()
        await backfillCovers(communities, on: req)

        let ids = communities.compactMap { $0.id }
        let memberships = try await CommunityMembership.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$community.$id ~~ ids)
            .all()
        let byCommunity = Dictionary(
            memberships.map { ($0.$community.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        return try communities.map {
            try CommunityDTO($0, membership: byCommunity[try $0.requireID()])
        }
    }

    // MARK: - Suggested (by interests)

    /// Communities to suggest on the Theaters tab: live communities the caller hasn't
    /// joined, prioritizing ones that match their interest tags, then popular ones.
    @Sendable
    func suggested(req: Request) async throws -> [CommunityDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let interests = InterestTags.parse(user.interests).map { $0.lowercased() }

        let live = try await Community.query(on: req.db)
            .filter(\.$status == CommunityStatus.live.rawValue)
            .all()
        let joined = try await CommunityMembership.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$status == CommunityMemberStatus.active.rawValue)
            .all()
        let joinedIDs = Set(joined.map { $0.$community.id })

        func matchesInterests(_ c: Community) -> Bool {
            guard !interests.isEmpty else { return false }
            let name = c.name.lowercased()
            let category = c.category.lowercased()
            return interests.contains { tag in
                name.contains(tag) || category.contains(tag) || tag.contains(name)
            }
        }

        let candidates = live.filter { !joinedIDs.contains((try? $0.requireID()) ?? UUID()) }
        var ranked = candidates.filter(matchesInterests).sorted { $0.memberCount > $1.memberCount }

        // Fill with popular (non-matching) communities so the section is never empty.
        if ranked.count < 6 {
            let rankedIDs = Set(ranked.compactMap { $0.id })
            let filler = candidates
                .filter { !rankedIDs.contains((try? $0.requireID()) ?? UUID()) }
                .sorted { $0.memberCount > $1.memberCount }
            ranked.append(contentsOf: filler.prefix(6 - ranked.count))
        }

        let result = Array(ranked.prefix(12))
        await backfillCovers(result, on: req)
        return try result.map { try CommunityDTO($0, membership: nil) }
    }

    // MARK: - Detail

    @Sendable
    func get(req: Request) async throws -> CommunityDTO {
        let (community, membership, _) = try await load(req)
        await backfillCovers([community], on: req)
        return try CommunityDTO(community, membership: membership)
    }

    // MARK: - Join / leave

    @Sendable
    func join(req: Request) async throws -> CommunityDTO {
        let (community, existing, user) = try await load(req)
        let userID = try user.requireID()

        guard community.status == CommunityStatus.live.rawValue else {
            throw Abort(.badRequest, reason: "This community isn't live yet")
        }
        if let existing {
            if existing.status == CommunityMemberStatus.banned.rawValue {
                throw Abort(.forbidden, reason: "You can't join this community")
            }
            return try CommunityDTO(community, membership: existing)   // already a member
        }

        if !user.isPremium {
            let count = try await CommunityMembership.query(on: req.db)
                .filter(\.$user.$id == userID)
                .filter(\.$status == CommunityMemberStatus.active.rawValue)
                .count()
            guard count < Self.freeJoinLimit else {
                // 402: the fix is upgrading, not permissions.
                throw Abort(.paymentRequired,
                            reason: "Free accounts can join up to \(Self.freeJoinLimit) communities. Go Premium for unlimited.")
            }
        }

        let membership = CommunityMembership(
            communityID: try community.requireID(),
            userID: userID
        )
        try await membership.save(on: req.db)
        community.memberCount += 1
        try await community.save(on: req.db)
        return try CommunityDTO(community, membership: membership)
    }

    @Sendable
    func leave(req: Request) async throws -> HTTPStatus {
        let (community, existing, _) = try await load(req)
        guard let existing, existing.status == CommunityMemberStatus.active.rawValue else {
            return .noContent
        }
        try await existing.delete(on: req.db)
        community.memberCount = max(0, community.memberCount - 1)
        try await community.save(on: req.db)
        return .noContent
    }

    // MARK: - Guidelines

    @Sendable
    func acceptGuidelines(req: Request) async throws -> CommunityDTO {
        let (community, existing, _) = try await load(req)
        guard let membership = existing, membership.status == CommunityMemberStatus.active.rawValue else {
            throw Abort(.badRequest, reason: "Join the community first")
        }
        membership.acceptedGuidelinesAt = Date()
        try await membership.save(on: req.db)
        return try CommunityDTO(community, membership: membership)
    }

    // MARK: - Proposals (Phase 1b: user-created communities)

    /// Votes needed for a proposed community to go live.
    static let proposalVoteThreshold = 5
    /// Active proposals one account may have open at once.
    static let freeProposalLimit = 1
    static let premiumProposalLimit = 3

    private static let proposalPalette = [
        "C0392B", "8E44AD", "2980B9", "16A085", "D35400", "2C3E50", "27AE60", "B8860B",
    ]

    /// Create a proposed community. It goes live once enough people vote for it.
    @Sendable
    func propose(req: Request) async throws -> CommunityProposalDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let body = try req.content.decode(CreateCommunityProposalRequest.self)

        let name = body.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = body.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let category = (body.category ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...40).contains(name.count) else {
            throw Abort(.badRequest, reason: "Give it a name between 3 and 40 characters.")
        }
        guard (10...300).contains(description.count) else {
            throw Abort(.badRequest, reason: "Describe it in 10–300 characters so people know what they're voting for.")
        }
        if ChatContentFilter.firstViolation(in: name + " " + description) != nil {
            throw Abort(.badRequest, reason: "That name or description isn't allowed here.")
        }

        // One open proposal free / three for premium.
        let openProposals = try await Community.query(on: req.db)
            .filter(\.$status == CommunityStatus.proposed.rawValue)
            .filter(\.$createdBy.$id == userID)
            .count()
        let limit = user.isPremium ? Self.premiumProposalLimit : Self.freeProposalLimit
        guard openProposals < limit else {
            // 402: the fix is upgrading, not permissions.
            throw Abort(.paymentRequired, reason: user.isPremium
                ? "You can have up to \(limit) open proposals at once."
                : "Free accounts can have 1 open proposal at a time. Go Premium for up to \(Self.premiumProposalLimit).")
        }

        // No duplicate names against anything live or still proposed.
        let clash = try await Community.query(on: req.db)
            .filter(\.$status != CommunityStatus.archived.rawValue)
            .all()
            .contains { $0.name.lowercased() == name.lowercased() }
        guard !clash else {
            throw Abort(.conflict, reason: "A community with that name already exists.")
        }

        let community = Community(
            name: name,
            slug: try await uniqueSlug(for: name, on: req.db),
            description: description,
            category: category.isEmpty ? "Community" : String(category.prefix(30)),
            coverColorHex: Self.proposalPalette[abs(name.hashValue) % Self.proposalPalette.count],
            isOfficial: false,
            createdByID: userID,
            status: .proposed,
            guidelines: "Be kind, keep spoilers tagged, and stay on topic. Moderators may remove content that breaks the vibe.",
            requiredToGoLive: Self.proposalVoteThreshold
        )
        community.reviewStatus = "pending"
        try await community.save(on: req.db)
        let communityID = try community.requireID()

        // The proposer's vote comes free.
        try await CommunityProposalVote(communityID: communityID, userID: userID).save(on: req.db)

        // Let the moderation inbox know a user-created community is gathering votes.
        await EmailService.sendCommunityReport(
            communityName: name,
            reporterLabel: user.displayName,
            target: "new community proposal",
            reason: "Category: \(community.category)\n\n\(description)",
            on: req
        )
        await ModerationService.notifyAdmins(
            type: "proposal_review",
            title: "New community proposal: \(name)",
            body: "By \(user.displayName) · \(community.category)\n\(description)",
            communityID: communityID,
            on: req
        )

        return CommunityProposalDTO(
            id: communityID, name: name, description: description,
            category: community.category, coverColorHex: community.coverColorHex,
            creatorName: user.displayName, votes: 1, required: community.requiredToGoLive,
            iVoted: true, isMine: true, createdAt: community.createdAt,
            reviewStatus: community.reviewStatus
        )
    }

    /// Open proposals, most-voted first.
    @Sendable
    func proposed(req: Request) async throws -> [CommunityProposalDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()

        let proposals = try await Community.query(on: req.db)
            .filter(\.$status == CommunityStatus.proposed.rawValue)
            .with(\.$createdBy)
            .sort(\.$createdAt, .descending)
            .limit(50)
            .all()
        guard !proposals.isEmpty else { return [] }

        let ids = proposals.compactMap { $0.id }
        let votes = try await CommunityProposalVote.query(on: req.db)
            .filter(\.$community.$id ~~ ids)
            .all()
        var counts: [UUID: Int] = [:]
        var mine: Set<UUID> = []
        for vote in votes {
            counts[vote.$community.id, default: 0] += 1
            if vote.$user.id == userID { mine.insert(vote.$community.id) }
        }

        return try proposals.map { proposal in
            let id = try proposal.requireID()
            return CommunityProposalDTO(
                id: id,
                name: proposal.name,
                description: proposal.description,
                category: proposal.category,
                coverColorHex: proposal.coverColorHex,
                creatorName: proposal.createdBy?.displayName ?? "A movie buff",
                votes: counts[id] ?? 0,
                required: max(1, proposal.requiredToGoLive),
                iVoted: mine.contains(id),
                isMine: proposal.$createdBy.id == userID,
                createdAt: proposal.createdAt,
                reviewStatus: proposal.reviewStatus
            )
        }
        .sorted { $0.votes > $1.votes }
    }

    /// Toggle your vote on a proposal. Hitting the threshold flips it live: the
    /// proposer becomes owner and every voter is auto-joined (they asked for it).
    @Sendable
    func voteProposal(req: Request) async throws -> CommunityProposalDTO {
        let (community, _, user) = try await load(req)
        let userID = try user.requireID()
        let communityID = try community.requireID()
        guard community.status == CommunityStatus.proposed.rawValue else {
            throw Abort(.badRequest, reason: "This community is already live")
        }

        if let existing = try await CommunityProposalVote.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .filter(\.$user.$id == userID)
            .first() {
            guard community.$createdBy.id != userID else {
                throw Abort(.badRequest, reason: "You proposed this one — your vote stays.")
            }
            try await existing.delete(on: req.db)
        } else {
            do {
                try await CommunityProposalVote(communityID: communityID, userID: userID).save(on: req.db)
            } catch where isConstraintViolation(error) {
                // Lost a race with a concurrent vote — it's already recorded.
            }
        }

        let votes = try await CommunityProposalVote.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .all()

        // Enough votes alone isn't enough — an admin must have approved it too.
        if votes.count >= max(1, community.requiredToGoLive), community.isReviewApproved {
            try await goLive(community, votes: votes, on: req)
        }

        try await community.$createdBy.load(on: req.db)
        return CommunityProposalDTO(
            id: communityID,
            name: community.name,
            description: community.description,
            category: community.category,
            coverColorHex: community.coverColorHex,
            creatorName: community.createdBy?.displayName ?? "A movie buff",
            votes: votes.count,
            required: max(1, community.requiredToGoLive),
            iVoted: votes.contains { $0.$user.id == userID },
            isMine: community.$createdBy.id == userID,
            createdAt: community.createdAt,
            reviewStatus: community.reviewStatus
        )
    }

    /// Admin-only: approve or deny a proposed community, with a reason that's relayed
    /// to the creator's notifications. Deny deletes the proposal outright (votes
    /// cascade); the creator keeps the decision notification since it stores a plain
    /// UUID, not a foreign key.
    @Sendable
    func reviewProposal(req: Request) async throws -> HTTPStatus {
        let (community, _, admin) = try await load(req)
        guard admin.isAdmin == true else {
            throw Abort(.forbidden, reason: "Only app admins can review proposals")
        }
        guard community.status == CommunityStatus.proposed.rawValue else {
            throw Abort(.badRequest, reason: "Only proposed communities can be reviewed")
        }
        let body = try req.content.decode(ReviewProposalRequest.self)
        let reason = body.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...500).contains(reason.count) else {
            throw Abort(.badRequest, reason: "Give the creator a reason (3–500 characters).")
        }

        let communityID = try community.requireID()
        let creatorID = community.$createdBy.id

        if body.approve {
            community.reviewStatus = "approved"
            try await community.save(on: req.db)
            if let creatorID {
                await ModerationService.notify(
                    userID: creatorID,
                    type: "proposal_decision",
                    title: "\"\(community.name)\" was approved ✅",
                    body: "Your community proposal passed review. It goes live as soon as it reaches \(max(1, community.requiredToGoLive)) votes.\n\nModerator note: \(reason)",
                    communityID: communityID,
                    on: req
                )
            }
            // If the votes are already there, flip it live right away.
            let votes = try await CommunityProposalVote.query(on: req.db)
                .filter(\.$community.$id == communityID)
                .all()
            if votes.count >= max(1, community.requiredToGoLive) {
                try await goLive(community, votes: votes, on: req)
            }
        } else {
            // Notify first — the notification survives the delete (no FK on community_id).
            if let creatorID {
                await ModerationService.notify(
                    userID: creatorID,
                    type: "proposal_decision",
                    title: "\"\(community.name)\" wasn't approved",
                    body: "A moderator reviewed your community proposal and it can't go live.\n\nReason: \(reason)",
                    communityID: nil,
                    on: req
                )
            }
            try await community.delete(on: req.db)
        }
        return .noContent
    }

    /// The proposer can withdraw a proposal that hasn't gone live yet.
    @Sendable
    func withdrawProposal(req: Request) async throws -> HTTPStatus {
        let (community, _, user) = try await load(req)
        guard community.status == CommunityStatus.proposed.rawValue else {
            throw Abort(.badRequest, reason: "Live communities can't be withdrawn")
        }
        guard community.$createdBy.id == (try user.requireID()) else {
            throw Abort(.forbidden, reason: "Only the proposer can withdraw this")
        }
        try await community.delete(on: req.db)
        return .noContent
    }

    private func goLive(_ community: Community, votes: [CommunityProposalVote], on req: Request) async throws {
        let communityID = try community.requireID()
        community.status = CommunityStatus.live.rawValue
        try await community.save(on: req.db)

        // Everyone who voted gets a seat; the proposer owns the room.
        var joined = 0
        for vote in votes {
            let voterID = vote.$user.id
            let existing = try await CommunityMembership.query(on: req.db)
                .filter(\.$community.$id == communityID)
                .filter(\.$user.$id == voterID)
                .first()
            guard existing == nil else { continue }
            let membership = CommunityMembership(
                communityID: communityID,
                userID: voterID,
                role: voterID == community.$createdBy.id ? .owner : .member
            )
            try await membership.save(on: req.db)
            joined += 1
        }
        community.memberCount += joined
        try await community.save(on: req.db)

        for vote in votes {
            await PushService.sendCommunityLive(
                recipientID: vote.$user.id,
                communityID: communityID,
                communityName: community.name,
                on: req
            )
        }
    }

    private func uniqueSlug(for name: String, on db: any Database) async throws -> String {
        let base = name.lowercased()
            .map { $0.isLetter || $0.isNumber ? String($0) : "-" }
            .joined()
            .split(separator: "-")
            .joined(separator: "-")
        let root = base.isEmpty ? "community" : String(base.prefix(40))
        var candidate = root
        var attempt = 2
        while try await Community.query(on: db).filter(\.$slug == candidate).count() > 0 {
            candidate = "\(root)-\(attempt)"
            attempt += 1
        }
        return candidate
    }

    // MARK: - Moderation / safety

    /// Report a community (or a member/message within it). Stored for review and emailed
    /// to the moderation admin. Any authenticated user may report.
    @Sendable
    func report(req: Request) async throws -> HTTPStatus {
        let (community, _, reporter) = try await load(req)
        let body = try req.content.decode(CommunityReportRequest.self)
        let reason = body.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...1000).contains(reason.count) else {
            throw Abort(.badRequest, reason: "Please describe the issue (up to 1000 characters).")
        }
        let targetType = body.targetType ?? "community"

        try await CommunityReport(
            communityID: try community.requireID(),
            reporterID: try reporter.requireID(),
            targetType: targetType,
            targetID: body.targetUserID?.uuidString,
            reason: reason
        ).save(on: req.db)

        let target = targetType + (body.targetUserID.map { " (\($0.uuidString))" } ?? "")
        await EmailService.sendCommunityReport(
            communityName: community.name,
            reporterLabel: reporter.displayName,
            target: target,
            reason: reason,
            on: req
        )
        await ModerationService.notifyAdmins(
            type: "community_report",
            title: "Community reported: \(community.name)",
            body: "\(reporter.displayName) reported \(target)\n\(reason)",
            communityID: try community.requireID(),
            on: req
        )
        return .noContent
    }

    /// Ban a member (owner/moderator only). Reuses the membership `banned` status so the
    /// user can't rejoin; their content is hidden client-side via the global block list.
    @Sendable
    func banMember(req: Request) async throws -> HTTPStatus {
        let (community, myMembership, user) = try await load(req)
        let isAppAdmin = user.isAdmin == true
        // The caller's membership must be ACTIVE — a banned ex-moderator keeps
        // their role string but must have no power here.
        let isActiveMod = myMembership?.status == CommunityMemberStatus.active.rawValue
            && (myMembership?.role == CommunityRole.owner.rawValue
                || myMembership?.role == CommunityRole.moderator.rawValue)
        guard isActiveMod || isAppAdmin else {
            throw Abort(.forbidden, reason: "Only community moderators can remove members")
        }
        guard let targetUserID = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }
        guard let target = try await CommunityMembership.query(on: req.db)
            .filter(\.$community.$id == community.requireID())
            .filter(\.$user.$id == targetUserID)
            .first() else {
            throw Abort(.notFound)
        }
        // Nobody bans the community owner, and only the owner (or an app admin)
        // can ban a fellow moderator.
        guard target.role != CommunityRole.owner.rawValue else {
            throw Abort(.forbidden, reason: "The community owner can't be removed.")
        }
        if target.role == CommunityRole.moderator.rawValue {
            let isOwner = myMembership?.status == CommunityMemberStatus.active.rawValue
                && myMembership?.role == CommunityRole.owner.rawValue
            guard isOwner || isAppAdmin else {
                throw Abort(.forbidden, reason: "Only the community owner can remove a moderator.")
            }
        }
        let wasActive = target.status == CommunityMemberStatus.active.rawValue
        target.status = CommunityMemberStatus.banned.rawValue
        try await target.save(on: req.db)
        if wasActive {
            community.memberCount = max(0, community.memberCount - 1)
            try await community.save(on: req.db)
        }
        return .noContent
    }

    // MARK: - Helpers

    /// Lazily resolve TMDb backdrop cover art for official communities that don't have a
    /// cover yet, caching the URL in `coverImageURL` so it's only fetched once. Resolves
    /// the HTTP lookups concurrently, then persists sequentially (SQLite-safe).
    private func backfillCovers(_ communities: [Community], on req: Request) async {
        let missing = communities.filter {
            $0.isOfficial && ($0.coverImagePool ?? "").isEmpty && Self.backdropQueries[$0.slug] != nil
        }
        guard !missing.isEmpty, let tmdb = try? TMDbService.make(for: req) else { return }

        let resolved: [UUID: [String]] = await withTaskGroup(of: (UUID, [String]).self) { group in
            for community in missing {
                guard let id = community.id, let query = Self.backdropQueries[community.slug] else { continue }
                group.addTask { (id, (try? await tmdb.backdropURLs(query: query)) ?? []) }
            }
            var map: [UUID: [String]] = [:]
            for await (id, urls) in group {
                if !urls.isEmpty { map[id] = urls }
            }
            return map
        }

        for community in missing {
            if let id = community.id, let urls = resolved[id], !urls.isEmpty {
                community.coverImagePool = urls.joined(separator: ",")
                try? await community.save(on: req.db)
            }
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
