import Vapor
import Fluent

/// User-safety features required for user-generated content: blocking and
/// reporting other users. Authenticated (not premium-gated).
struct SafetyController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let protected = routes.grouped(UserToken.authenticator(), User.guardMiddleware())

        let blocks = protected.grouped("blocks")
        blocks.get(use: listBlocks)
        blocks.post(":userID", use: block)
        blocks.delete(":userID", use: unblock)

        protected.post("reports", "users", ":userID", use: reportUser)
    }

    @Sendable
    func listBlocks(req: Request) async throws -> [UserDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let blocks = try await UserBlock.query(on: req.db)
            .filter(\.$blocker.$id == userID)
            .with(\.$blocked)
            .all()
        return try blocks.map { try UserDTO($0.blocked) }
    }

    @Sendable
    func block(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let targetID = try Self.targetID(req)
        guard targetID != userID else {
            throw Abort(.badRequest, reason: "You can't block yourself")
        }
        guard try await User.find(targetID, on: req.db) != nil else {
            throw Abort(.notFound)
        }
        let existing = try await UserBlock.query(on: req.db)
            .filter(\.$blocker.$id == userID)
            .filter(\.$blocked.$id == targetID)
            .first()
        if existing == nil {
            try await UserBlock(blockerID: userID, blockedID: targetID).save(on: req.db)
        }
        return .noContent
    }

    @Sendable
    func unblock(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let targetID = try Self.targetID(req)
        try await UserBlock.query(on: req.db)
            .filter(\.$blocker.$id == userID)
            .filter(\.$blocked.$id == targetID)
            .delete()
        return .noContent
    }

    @Sendable
    func reportUser(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let targetID = try Self.targetID(req)
        guard targetID != userID else {
            throw Abort(.badRequest, reason: "You can't report yourself")
        }
        guard try await User.find(targetID, on: req.db) != nil else {
            throw Abort(.notFound)
        }
        let body = try req.content.decode(ReportUserRequest.self)
        let reason = body.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...500).contains(reason.count) else {
            throw Abort(.badRequest, reason: "Please provide a reason (max 500 characters)")
        }
        try await UserReport(reporterID: userID, reportedID: targetID, reason: reason).save(on: req.db)
        return .noContent
    }

    // MARK: - Helpers

    private static func targetID(_ req: Request) throws -> UUID {
        guard let id = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }
        return id
    }

    /// True if either user has blocked the other. Used to gate messaging and
    /// profile visibility.
    static func isBlockedBetween(_ a: User.IDValue, _ b: User.IDValue, on db: any Database) async throws -> Bool {
        try await UserBlock.query(on: db)
            .group(.or) { or in
                or.group(.and) { g in
                    g.filter(\.$blocker.$id == a)
                    g.filter(\.$blocked.$id == b)
                }
                or.group(.and) { g in
                    g.filter(\.$blocker.$id == b)
                    g.filter(\.$blocked.$id == a)
                }
            }
            .first() != nil
    }

    /// IDs the given user has blocked or been blocked by — content from these
    /// users should be hidden.
    static func blockedRelatedIDs(for userID: User.IDValue, on db: any Database) async throws -> Set<UUID> {
        let rows = try await UserBlock.query(on: db)
            .group(.or) { or in
                or.filter(\.$blocker.$id == userID)
                or.filter(\.$blocked.$id == userID)
            }
            .all()
        var ids = Set<UUID>()
        for row in rows {
            ids.insert(row.$blocker.id)
            ids.insert(row.$blocked.id)
        }
        ids.remove(userID)
        return ids
    }
}
