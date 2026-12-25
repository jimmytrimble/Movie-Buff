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
        posts.patch(":postID", use: editPost)
        posts.delete(":postID", use: deletePost)
        posts.post(":postID", "pin", use: togglePin)
        posts.post(":postID", "like", use: toggleLike)
        posts.get(":postID", "comments", use: comments)
        posts.post(":postID", "comments", use: addComment)
        posts.delete(":postID", "comments", ":commentID", use: deleteComment)
        posts.post(":postID", "comments", ":commentID", "like", use: toggleCommentLike)

        community.get("members", use: members)
        community.post("members", ":userID", "role", use: updateRole)
    }

    // MARK: - Posts

    /// Board feed. Default: pinned posts first, then newest, paginated with
    /// `?before=<postID>` (cursor on createdAt, pinned excluded from cursor pages
    /// so they only show once). `?sort=top` instead returns the most-liked posts
    /// (single page — no cursor).
    @Sendable
    func list(req: Request) async throws -> [CommunityPostDTO] {
        let ctx = try await load(req)
        try requireMember(ctx.membership)

        let hidden = try await hiddenUserIDs(for: ctx.userID, on: req.db)

        if req.query[String.self, at: "sort"] == "top" {
            // Rank the 150 most recent posts by like count; likes only — positivity.
            var recent = try await CommunityPost.query(on: req.db)
                .filter(\.$community.$id == ctx.community.requireID())
                .filter(\.$milestone.$id == nil)
                .with(\.$author)
                .sort(\.$createdAt, .descending)
                .limit(150)
                .all()
            recent.removeAll { hidden.contains($0.$author.id) }
            let dtos = try await decorate(recent, ctx: ctx, on: req.db)
            return dtos
                .sorted {
                    if $0.likeCount != $1.likeCount { return $0.likeCount > $1.likeCount }
                    return ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
                }
                .prefix(50)
                .map { $0 }
        }

        var posts: [CommunityPost] = []

        var query = try CommunityPost.query(on: req.db)
            .filter(\.$community.$id == ctx.community.requireID())
            .filter(\.$milestone.$id == nil)
            .with(\.$author)
            .sort(\.$createdAt, .descending)
            .sort(\.$id, .descending)

        // Cursor ref is scoped to THIS community, and ties on createdAt break on id
        // so posts sharing a timestamp are neither skipped nor repeated.
        if let beforeID = req.query[UUID.self, at: "before"],
           let ref = try await CommunityPost.query(on: req.db)
               .filter(\.$id == beforeID)
               .filter(\.$community.$id == ctx.community.requireID())
               .first(),
           let refDate = ref.createdAt,
           let refID = ref.id {
            query = query
                .group(.or) { or in
                    or.filter(\.$createdAt < refDate)
                    or.group(.and) { and in
                        and.filter(\.$createdAt == refDate)
                        and.filter(\.$id < refID)
                    }
                }
                .filter(\.$pinned == false)
        } else {
            // First page: pinned posts lead, independent of age.
            let pinned = try await CommunityPost.query(on: req.db)
                .filter(\.$community.$id == ctx.community.requireID())
                .filter(\.$milestone.$id == nil)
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

        // Optional movie attachment: id + title travel together or not at all.
        let imdbID = body.imdbID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let movieTitle = body.movieTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !imdbID.isEmpty || !movieTitle.isEmpty {
            guard !imdbID.isEmpty, !movieTitle.isEmpty,
                  imdbID.count <= 20, movieTitle.count <= 200 else {
                throw Abort(.badRequest, reason: "That movie attachment looks off — pick it again.")
            }
            post.imdbID = imdbID
            post.movieTitle = movieTitle
            post.movieYear = (body.movieYear?.prefix(10)).map(String.init)
            post.moviePoster = (body.moviePoster?.prefix(500)).map(String.init)
        }

        try await post.save(on: req.db)
        post.$author.value = ctx.user
        return try await decorate([post], ctx: ctx, on: req.db).first!
    }

    /// Author-only edit of title/body; stamps `editedAt` for the "(edited)" label.
    @Sendable
    func editPost(req: Request) async throws -> CommunityPostDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let post = try await findPost(req, in: ctx.community)
        guard post.$author.id == ctx.userID else {
            throw Abort(.forbidden, reason: "Only the author can edit this post.")
        }
        let body = try req.content.decode(EditCommunityPostRequest.self)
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
        post.title = title
        post.body = text
        post.editedAt = Date()
        try await post.save(on: req.db)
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
            do {
                try await CommunityPostLike(postID: postID, userID: ctx.userID).save(on: req.db)
            } catch where isConstraintViolation(error) {
                // Concurrent double-tap: the like already landed — that's the goal state.
            }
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
            .sort(\.$id, .descending)

        // Same stable-cursor shape as the post list: ref scoped to this post,
        // id as the tiebreaker for equal timestamps.
        if let beforeID = req.query[UUID.self, at: "before"],
           let ref = try await CommunityPostComment.query(on: req.db)
               .filter(\.$id == beforeID)
               .filter(\.$post.$id == post.requireID())
               .first(),
           let refDate = ref.createdAt,
           let refID = ref.id {
            query = query.group(.or) { or in
                or.filter(\.$createdAt < refDate)
                or.group(.and) { and in
                    and.filter(\.$createdAt == refDate)
                    and.filter(\.$id < refID)
                }
            }
        }

        let comments = try await query.limit(commentPageSize).all()
            .filter { !hidden.contains($0.$author.id) }
            .reversed()
        return try await decorateComments(Array(comments), ctx: ctx, on: req.db)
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

        // Replies nest exactly one level: replying to a reply re-anchors to its root.
        var parentID: UUID? = nil
        var parentAuthorID: UUID? = nil
        if let requestedParent = body.parentID {
            guard let parent = try await CommunityPostComment.query(on: req.db)
                .filter(\.$id == requestedParent)
                .filter(\.$post.$id == post.requireID())
                .first() else {
                throw Abort(.notFound, reason: "That comment is gone.")
            }
            parentID = parent.$parent.id ?? parent.id
            parentAuthorID = parent.$author.id
        }

        let comment = CommunityPostComment(
            postID: try post.requireID(),
            authorID: ctx.userID,
            body: text,
            parentID: parentID
        )
        try await comment.save(on: req.db)
        comment.$author.value = ctx.user

        // Notify the post author and (for replies) the comment author — once each,
        // never yourself, never across a block.
        let hidden = try await hiddenUserIDs(for: ctx.userID, on: req.db)
        var recipients: [UUID: String] = [:]
        if post.$author.id != ctx.userID, !hidden.contains(post.$author.id) {
            recipients[post.$author.id] = "\(ctx.user.displayName) commented on \"\(String(post.title.prefix(60)))\""
        }
        if let parentAuthorID, parentAuthorID != ctx.userID, !hidden.contains(parentAuthorID) {
            recipients[parentAuthorID] = "\(ctx.user.displayName) replied to your comment on \"\(String(post.title.prefix(60)))\""
        }
        for (recipient, title) in recipients {
            await ModerationService.notify(
                userID: recipient,
                type: "community_post_comment",
                title: title,
                body: String(text.prefix(200)),
                communityID: try ctx.community.requireID(),
                on: req
            )
        }

        return try await decorateComments([comment], ctx: ctx, on: req.db).first!
    }

    /// Toggle a like on a comment. Likes only — positivity.
    @Sendable
    func toggleCommentLike(req: Request) async throws -> CommunityPostCommentDTO {
        let ctx = try await load(req)
        try requireMember(ctx.membership)
        let post = try await findPost(req, in: ctx.community)
        guard let commentID = req.parameters.get("commentID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid commentID")
        }
        guard let comment = try await CommunityPostComment.query(on: req.db)
            .filter(\.$id == commentID)
            .filter(\.$post.$id == post.requireID())
            .with(\.$author)
            .first() else {
            throw Abort(.notFound)
        }

        if let existing = try await CommunityPostCommentLike.query(on: req.db)
            .filter(\.$comment.$id == commentID)
            .filter(\.$user.$id == ctx.userID)
            .first() {
            try await existing.delete(on: req.db)
        } else {
            do {
                try await CommunityPostCommentLike(commentID: commentID, userID: ctx.userID).save(on: req.db)
            } catch where isConstraintViolation(error) {
                // Concurrent double-tap: the like already landed — that's the goal state.
            }
        }
        return try await decorateComments([comment], ctx: ctx, on: req.db).first!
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

        // Counts via COUNT queries — never load every like/comment row into
        // memory (a popular post would otherwise pull tens of thousands of rows
        // per page view). Page sizes are small, so one count per post is fine.
        var likeCounts: [UUID: Int] = [:]
        var commentCounts: [UUID: Int] = [:]
        for id in ids {
            likeCounts[id] = try await CommunityPostLike.query(on: db)
                .filter(\.$post.$id == id)
                .count()
            commentCounts[id] = try await CommunityPostComment.query(on: db)
                .filter(\.$post.$id == id)
                .count()
        }
        // The viewer's own likes: one bounded query (≤ one row per post on the page).
        let mine = Set(
            try await CommunityPostLike.query(on: db)
                .filter(\.$post.$id ~~ ids)
                .filter(\.$user.$id == ctx.userID)
                .all()
                .map { $0.$post.id }
        )

        let moderator = canModerate(ctx)
        let roles = try await roleMap(for: posts.map { $0.$author.id }, ctx: ctx, on: db)
        return try posts.map { post in
            let id = try post.requireID()
            return CommunityPostDTO(
                id: id,
                title: post.title,
                body: post.body,
                authorID: post.$author.id,
                authorName: post.author.displayName,
                authorRole: roles[post.$author.id],
                isPinned: post.pinned,
                likeCount: likeCounts[id] ?? 0,
                commentCount: commentCounts[id] ?? 0,
                likedByMe: mine.contains(id),
                isMine: post.$author.id == ctx.userID,
                canModerate: moderator,
                imdbID: post.imdbID,
                movieTitle: post.movieTitle,
                movieYear: post.movieYear,
                moviePoster: post.moviePoster,
                editedAt: post.editedAt,
                createdAt: post.createdAt
            )
        }
    }

    /// Batch-decorates comments with like counts, caller flags, and author flair.
    private func decorateComments(
        _ comments: [CommunityPostComment],
        ctx: Context,
        on db: any Database
    ) async throws -> [CommunityPostCommentDTO] {
        guard !comments.isEmpty else { return [] }
        let ids = comments.compactMap { $0.id }

        // Same shape as decorate(): COUNT per comment + one query for the
        // viewer's own likes, instead of loading every like row.
        var likeCounts: [UUID: Int] = [:]
        for id in ids {
            likeCounts[id] = try await CommunityPostCommentLike.query(on: db)
                .filter(\.$comment.$id == id)
                .count()
        }
        let mine = Set(
            try await CommunityPostCommentLike.query(on: db)
                .filter(\.$comment.$id ~~ ids)
                .filter(\.$user.$id == ctx.userID)
                .all()
                .map { $0.$comment.id }
        )

        let moderator = canModerate(ctx)
        let roles = try await roleMap(for: comments.map { $0.$author.id }, ctx: ctx, on: db)
        return try comments.map { comment in
            let id = try comment.requireID()
            return CommunityPostCommentDTO(
                id: id,
                parentID: comment.$parent.id,
                authorID: comment.$author.id,
                authorName: comment.author.displayName,
                authorRole: roles[comment.$author.id],
                body: comment.body,
                likeCount: likeCounts[id] ?? 0,
                likedByMe: mine.contains(id),
                createdAt: comment.createdAt,
                isMine: comment.$author.id == ctx.userID,
                canDelete: comment.$author.id == ctx.userID || moderator
            )
        }
    }

    /// Owner/moderator flair per author (members return no entry).
    private func roleMap(
        for authorIDs: [UUID],
        ctx: Context,
        on db: any Database
    ) async throws -> [UUID: String] {
        let unique = Array(Set(authorIDs))
        guard !unique.isEmpty else { return [:] }
        let memberships = try await CommunityMembership.query(on: db)
            .filter(\.$community.$id == ctx.community.requireID())
            .filter(\.$user.$id ~~ unique)
            .filter(\.$status == CommunityMemberStatus.active.rawValue)
            .all()
        return memberships.reduce(into: [:]) { out, membership in
            if membership.role == CommunityRole.owner.rawValue
                || membership.role == CommunityRole.moderator.rawValue {
                out[membership.$user.id] = membership.role
            }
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
