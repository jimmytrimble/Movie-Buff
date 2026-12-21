import Vapor
import Fluent

/// Community board (forum): titled posts members can like and comment on,
/// alongside the live chat. Moderation mirrors chat — the author, community
/// moderators/owner, and app admins can remove content; mods can pin posts.
/// The community owner assigns/demotes moderators via the members endpoints.
struct CommunityBoardController: RouteCollection {
    private let pageSize = 25
    private let commentPageSize = 50
    private let maxTitleLength = 120
    private let maxBodyLength = 4000
    private let maxCommentLength = 1000

    func boot(routes: any RoutesBuilder) throws {
        let community = routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .grouped("communities", ":communityID")

        let posts = community.grouped("posts")
        posts.get(use: list)
        posts.post(use: create)
        posts.get(":postID", use: get)
        posts.delete(":postID", use: deletePost)
        posts.post(":postID", "pin", use: togglePin)
        posts.post(":postID", "like", use: toggleLike)
        posts.get(":postID", "comments", use: comments)
        posts.post(":postID", "comments", use: addComment)
        posts.delete(":postID", "comments", ":commentID", use: deleteComment)

        community.get("members", use: members)
        community.post("members", ":userID", "role", use: updateRole)
    }

    // MARK: - Posts

    /// Board feed: pinned posts first, then newest. Paginated with `?before=<postID>`
    /// (cursor on createdAt, pinned excluded from cursor pages so they only show once).
    @Sendable
    func list(req: Request) async throws -> [CommunityPostDTO] {
        let ctx = try await load(req)
        try requireMember(ctx.membership)

        let hidden = try await hiddenUserIDs(for: ctx.userID, on: req.db)
        var posts: [CommunityPost] = []

        var query = try CommunityPost.query(on: req.db)
            .filter(\.$community.$id == ctx.community.requireID())
            .with(\.$author)
            .sort(\.$createdAt, .descending)

        if let beforeID = req.query[UUID.self, at: "before"],
           let ref = try await CommunityPost.find(beforeID, on: req.db),
           let refDate = ref.createdAt {
            query = query.filter(\.$createdAt < refDate).filter(\.$pinned == false)
        } else {
            // First page: pinned posts lead, independent of age.
            let pinned = try await CommunityPost.query(on: req.db)
                .filter(\.$community.$id == ctx.community.requireID())
                .filter(\.$pinned == true)
                .with(\.$author)
                .sort(\.$createdAt, .descending)
                .limit(10)
                .all()
            posts.append(contentsOf: pinned)
            query = query.filter(\.$pinned == false)
        }

        posts.append(contentsOf: try await query.limit(pageSize).all())
        posts.removeAll { hidden.contains($0.$author.id) }
        return try await decorate(posts, ctx: ctx, on: req.db)
    }

    @Sendable
    func get(req: Request) async throws -> CommunityPostDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let post = try await findPost(req, in: ctx.community)
        guard let dto = try await decorate([post], ctx: ctx, on: req.db).first else {
            throw Abort(.notFound)
        }
        return dto
    }

    @Sendable
    func create(req: Request) async throws -> CommunityPostDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let body = try req.content.decode(CreateCommunityPostRequest.self)

        let title = body.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = body.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...maxTitleLength).contains(title.count) else {
            throw Abort(.badRequest, reason: "Give your post a title (3–\(maxTitleLength) characters).")
        }
        guard (1...maxBodyLength).contains(text.count) else {
            throw Abort(.badRequest, reason: "Posts can be up to \(maxBodyLength) characters.")
        }
        if let violation = ChatContentFilter.firstViolation(in: title + " " + text) {
            throw Abort(.badRequest, reason: violation)
        }

        let post = CommunityPost(
            communityID: try ctx.community.requireID(),
            authorID: ctx.userID,
            title: title,
            body: text
        )
        try await post.save(on: req.db)
        post.$author.value = ctx.user
        return try await decorate([post], ctx: ctx, on: req.db).first!
    }

    @Sendable
    func deletePost(req: Request) async throws -> HTTPStatus {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let post = try await findPost(req, in: ctx.community)
        guard post.$author.id == ctx.userID || canModerate(ctx) else {
            throw Abort(.forbidden, reason: "Only the author or a moderator can remove this post.")
        }
        try await post.delete(on: req.db)
        return .noContent
    }

    /// Moderator/owner: pin or unpin a post (toggles).
    @Sendable
    func togglePin(req: Request) async throws -> CommunityPostDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        guard canModerate(ctx) else {
            throw Abort(.forbidden, reason: "Only moderators can pin posts.")
        }
        let post = try await findPost(req, in: ctx.community)
        post.pinned.toggle()
        try await post.save(on: req.db)
        return try await decorate([post], ctx: ctx, on: req.db).first!
    }

    @Sendable
    func toggleLike(req: Request) async throws -> CommunityPostDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let post = try await findPost(req, in: ctx.community)
        let postID = try post.requireID()

        if let existing = try await CommunityPostLike.query(on: req.db)
            .filter(\.$post.$id == postID)
            .filter(\.$user.$id == ctx.userID)
            .first() {
            try await existing.delete(on: req.db)
        } else {
            try await CommunityPostLike(postID: postID, userID: ctx.userID).save(on: req.db)
        }
        return try await decorate([post], ctx: ctx, on: req.db).first!
    }

    // MARK: - Comments

    @Sendable
    func comments(req: Request) async throws -> [CommunityPostCommentDTO] {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let post = try await findPost(req, in: ctx.community)
        let hidden = try await hiddenUserIDs(for: ctx.userID, on: req.db)

        var query = try CommunityPostComment.query(on: req.db)
            .filter(\.$post.$id == post.requireID())
            .with(\.$author)
            .sort(\.$createdAt, .descending)

        if let beforeID = req.query[UUID.self, at: "before"],
           let ref = try await CommunityPostComment.find(beforeID, on: req.db),
           let refDate = ref.createdAt {
            query = query.filter(\.$createdAt < refDate)
        }

        let moderator = canModerate(ctx)
        let comments = try await query.limit(commentPageSize).all()
        return try comments
            .filter { !hidden.contains($0.$author.id) }
            .reversed()
            .map { comment in
                CommunityPostCommentDTO(
                    id: try comment.requireID(),
                    authorID: comment.$author.id,
                    authorName: comment.author.displayName,
                    body: comment.body,
                    createdAt: comment.createdAt,
                    isMine: comment.$author.id == ctx.userID,
                    canDelete: comment.$author.id == ctx.userID || moderator
                )
            }
    }

    @Sendable
    func addComment(req: Request) async throws -> CommunityPostCommentDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let post = try await findPost(req, in: ctx.community)
        let body = try req.content.decode(CreateCommunityPostCommentRequest.self)

        let text = body.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...maxCommentLength).contains(text.count) else {
            throw Abort(.badRequest, reason: "Comments can be up to \(maxCommentLength) characters.")
        }
        if let violation = ChatContentFilter.firstViolation(in: text) {
            throw Abort(.badRequest, reason: violation)
        }

        let comment = CommunityPostComment(
            postID: try post.requireID(),
            authorID: ctx.userID,
            body: text
        )
        try await comment.save(on: req.db)

        // Let the post author know (unless they commented on their own post).
        if post.$author.id != ctx.userID {
            let hidden = try await hiddenUserIDs(for: ctx.userID, on: req.db)
            if !hidden.contains(post.$author.id) {
                await ModerationService.notify(
                    userID: post.$author.id,
                    type: "community_post_comment",
                    title: "\(ctx.user.displayName) commented on \"\(String(post.title.prefix(60)))\"",
                    body: String(text.prefix(200)),
                    communityID: try ctx.community.requireID(),
                    on: req
                )
            }
        }

        return CommunityPostCommentDTO(
            id: try comment.requireID(),
            authorID: ctx.userID,
            authorName: ctx.user.displayName,
            body: text,
            createdAt: comment.createdAt,
            isMine: true,
            canDelete: true
        )
    }

    @Sendable
    func deleteComment(req: Request) async throws -> HTTPStatus {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let post = try await findPost(req, in: ctx.community)
        guard let commentID = req.parameters.get("commentID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid commentID")
        }
        guard let comment = try await CommunityPostComment.query(on: req.db)
            .filter(\.$id == commentID)
            .filter(\.$post.$id == post.requireID())
            .first() else {
            throw Abort(.notFound)
        }
        guard comment.$author.id == ctx.userID || canModerate(ctx) else {
            throw Abort(.forbidden, reason: "Only the author or a moderator can remove this comment.")
        }
        try await comment.delete(on: req.db)
        return .noContent
    }

    // MARK: - Members & roles

    /// Active members with their roles: owner first, then moderators, then members
    /// (newest last), capped at 200 for the manage sheet.
    @Sendable
    func members(req: Request) async throws -> [CommunityMemberDTO] {
        let ctx = try await load(req)
        try requireMember(ctx.membership)

        let memberships = try await CommunityMembership.query(on: req.db)
            .filter(\.$community.$id == ctx.community.requireID())
            .filter(\.$status == CommunityMemberStatus.active.rawValue)
            .with(\.$user)
            .sort(\.$createdAt, .ascending)
            .limit(200)
            .all()

        func rank(_ role: String) -> Int {
            switch role {
            case CommunityRole.owner.rawValue: return 0
            case CommunityRole.moderator.rawValue: return 1
            default: return 2
            }
        }

        return memberships
            .sorted { rank($0.role) < rank($1.role) }
            .map { membership in
                let user = membership.user
                return CommunityMemberDTO(
                    userID: membership.$user.id,
                    displayName: user.displayName,
                    name: user.name,
                    role: membership.role,
                    avatarBase64: user.avatarData?.base64EncodedString(),
                    joinedAt: membership.createdAt
                )
            }
    }

    /// Owner (or app admin) promotes/demotes a member: role = "moderator" | "member".
    /// The owner's own role can't be changed here, and ownership isn't transferable.
    @Sendable
    func updateRole(req: Request) async throws -> CommunityMemberDTO {
        let ctx = try await load(req)
        let isOwner = ctx.membership?.status == CommunityMemberStatus.active.rawValue
            && ctx.membership?.role == CommunityRole.owner.rawValue
        guard isOwner || ctx.user.isAdmin == true else {
            throw Abort(.forbidden, reason: "Only the community owner can manage moderators.")
        }
        guard let targetUserID = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }
        let body = try req.content.decode(UpdateMemberRoleRequest.self)
        guard body.role == CommunityRole.moderator.rawValue
                || body.role == CommunityRole.member.rawValue else {
            throw Abort(.badRequest, reason: "Role must be \"moderator\" or \"member\".")
        }

        guard let target = try await CommunityMembership.query(on: req.db)
            .filter(\.$community.$id == ctx.community.requireID())
            .filter(\.$user.$id == targetUserID)
            .with(\.$user)
            .first(),
            target.status == CommunityMemberStatus.active.rawValue else {
            throw Abort(.notFound, reason: "That user isn't an active member.")
        }
        guard target.role != CommunityRole.owner.rawValue else {
            throw Abort(.badRequest, reason: "The owner's role can't be changed.")
        }

        let promoted = body.role == CommunityRole.moderator.rawValue && target.role != body.role
        target.role = body.role
        try await target.save(on: req.db)

        if promoted {
            await ModerationService.notify(
                userID: targetUserID,
                type: "community_role",
                title: "You're now a moderator of \(ctx.community.name)",
                body: "The community owner made you a moderator. You can pin posts and remove content that breaks the guidelines.",
                communityID: try ctx.community.requireID(),
                on: req
            )
        }

        return CommunityMemberDTO(
            userID: targetUserID,
            displayName: target.user.displayName,
            name: target.user.name,
            role: target.role,
            avatarBase64: target.user.avatarData?.base64EncodedString(),
            joinedAt: target.createdAt
        )
    }

    // MARK: - Helpers

    private struct Context {
        let community: Community
        let membership: CommunityMembership?
        let user: User
        let userID: UUID
    }

    /// Batch-decorates posts with like/comment counts and caller flags.
    private func decorate(
        _ posts: [CommunityPost],
        ctx: Context,
        on db: any Database
    ) async throws -> [CommunityPostDTO] {
        guard !posts.isEmpty else { return [] }
        let ids = posts.compactMap { $0.id }

        let likes = try await CommunityPostLike.query(on: db)
            .filter(\.$post.$id ~~ ids)
            .all()
        let comments = try await CommunityPostComment.query(on: db)
            .filter(\.$post.$id ~~ ids)
            .all()

        var likeCounts: [UUID: Int] = [:]
        var mine: Set<UUID> = []
        for like in likes {
            likeCounts[like.$post.id, default: 0] += 1
            if like.$user.id == ctx.userID { mine.insert(like.$post.id) }
        }
        var commentCounts: [UUID: Int] = [:]
        for comment in comments {
            commentCounts[comment.$post.id, default: 0] += 1
        }

        let moderator = canModerate(ctx)
        return try posts.map { post in
            let id = try post.requireID()
            return CommunityPostDTO(
                id: id,
                title: post.title,
                body: post.body,
                authorID: post.$author.id,
                authorName: post.author.displayName,
                isPinned: post.pinned,
                likeCount: likeCounts[id] ?? 0,
                commentCount: commentCounts[id] ?? 0,
                likedByMe: mine.contains(id),
                isMine: post.$author.id == ctx.userID,
                canModerate: moderator,
                createdAt: post.createdAt
            )
        }
    }

    private func findPost(_ req: Request, in community: Community) async throws -> CommunityPost {
        guard let postID = req.parameters.get("postID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid postID")
        }
        guard let post = try await CommunityPost.query(on: req.db)
            .filter(\.$id == postID)
            .filter(\.$community.$id == community.requireID())
            .with(\.$author)
            .first() else {
            throw Abort(.notFound)
        }
        return post
    }

    /// Community moderator/owner, or an app admin.
    private func canModerate(_ ctx: Context) -> Bool {
        if ctx.user.isAdmin == true { return true }
        guard ctx.membership?.status == CommunityMemberStatus.active.rawValue else { return false }
        return ctx.membership?.role == CommunityRole.owner.rawValue
            || ctx.membership?.role == CommunityRole.moderator.rawValue
    }

    private func requireMember(_ membership: CommunityMembership?) throws {
        guard membership?.status == CommunityMemberStatus.active.rawValue else {
            throw Abort(.forbidden, reason: "Join the community to use the board.")
        }
    }

    /// Users blocked in either direction, hidden from this viewer entirely.
    private func hiddenUserIDs(for userID: UUID, on db: any Database) async throws -> Set<UUID> {
        let blocks = try await UserBlock.query(on: db)
            .group(.or) { or in
                or.filter(\.$blocker.$id == userID)
                or.filter(\.$blocked.$id == userID)
            }
            .all()
        var hidden: Set<UUID> = []
        for block in blocks {
            hidden.insert(block.$blocker.id == userID ? block.$blocked.id : block.$blocker.id)
        }
        return hidden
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
