import Vapor
import Fluent

/// A board post inside a community (Reddit-style): a titled update members can
/// like and comment on. Moderators/owners can pin or remove posts.
final class CommunityPost: Model, @unchecked Sendable {
    static let schema = "community_posts"

    @ID(key: .id) var id: UUID?
    @Parent(key: "community_id") var community: Community
    @Parent(key: "author_id") var author: User
    @Field(key: "title") var title: String
    @Field(key: "body") var body: String
    /// Pinned posts float to the top of the board (moderator/owner action).
    @Field(key: "pinned") var pinned: Bool
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @Timestamp(key: "updated_at", on: .update) var updatedAt: Date?

    @Children(for: \.$post) var comments: [CommunityPostComment]
    @Children(for: \.$post) var likes: [CommunityPostLike]

    init() {}

    init(communityID: Community.IDValue, authorID: User.IDValue, title: String, body: String) {
        self.$community.id = communityID
        self.$author.id = authorID
        self.title = title
        self.body = body
        self.pinned = false
    }
}

/// A flat comment under a board post.
final class CommunityPostComment: Model, @unchecked Sendable {
    static let schema = "community_post_comments"

    @ID(key: .id) var id: UUID?
    @Parent(key: "post_id") var post: CommunityPost
    @Parent(key: "author_id") var author: User
    @Field(key: "body") var body: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(postID: CommunityPost.IDValue, authorID: User.IDValue, body: String) {
        self.$post.id = postID
        self.$author.id = authorID
        self.body = body
    }
}

/// One user's like on a board post (unique per post+user).
final class CommunityPostLike: Model, @unchecked Sendable {
    static let schema = "community_post_likes"

    @ID(key: .id) var id: UUID?
    @Parent(key: "post_id") var post: CommunityPost
    @Parent(key: "user_id") var user: User
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(postID: CommunityPost.IDValue, userID: User.IDValue) {
        self.$post.id = postID
        self.$user.id = userID
    }
}
