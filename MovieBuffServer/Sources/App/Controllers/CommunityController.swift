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
                throw Abort(.forbidden,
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
        return .noContent
    }

    /// Ban a member (owner/moderator only). Reuses the membership `banned` status so the
    /// user can't rejoin; their content is hidden client-side via the global block list.
    @Sendable
    func banMember(req: Request) async throws -> HTTPStatus {
        let (community, myMembership, _) = try await load(req)
        guard let mine = myMembership,
              mine.role == CommunityRole.owner.rawValue || mine.role == CommunityRole.moderator.rawValue else {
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
