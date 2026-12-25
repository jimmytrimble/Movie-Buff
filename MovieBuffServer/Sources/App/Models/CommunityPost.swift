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
    /// Optional movie attachment — a tappable movie card on the post.
    @OptionalField(key: "imdb_id") var imdbID: String?
    @OptionalField(key: "movie_title") var movieTitle: String?
    @OptionalField(key: "movie_year") var movieYear: String?
    @OptionalField(key: "movie_poster") var moviePoster: String?
    /// Set when the author edits the post ("(edited)" label). `updatedAt` can't be
    /// used — pin toggles touch it too.
    @OptionalField(key: "edited_at") var editedAt: Date?
    /// When set, this post is a discussion thread under a milestone (it leaves
    /// the main board feed and appears in the community's structure instead).
    @OptionalParent(key: "milestone_id") var milestone: CommunityMilestone?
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

/// A comment under a board post. One level of nesting: replies carry the
/// top-level comment they belong to in `parent` (never a reply's id).
final class CommunityPostComment: Model, @unchecked Sendable {
    static let schema = "community_post_comments"

    @ID(key: .id) var id: UUID?
    @Parent(key: "post_id") var post: CommunityPost
    @Parent(key: "author_id") var author: User
    @OptionalParent(key: "parent_id") var parent: CommunityPostComment?
    @Field(key: "body") var body: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(postID: CommunityPost.IDValue, authorID: User.IDValue, body: String, parentID: UUID? = nil) {
        self.$post.id = postID
        self.$author.id = authorID
        self.$parent.id = parentID
        self.body = body
    }
}

/// One user's like on a comment (unique per comment+user). Likes only —
/// there is deliberately no down-vote anywhere on the board.
final class CommunityPostCommentLike: Model, @unchecked Sendable {
    static let schema = "community_post_comment_likes"

    @ID(key: .id) var id: UUID?
    @Parent(key: "comment_id") var comment: CommunityPostComment
    @Parent(key: "user_id") var user: User
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(commentID: CommunityPostComment.IDValue, userID: User.IDValue) {
        self.$comment.id = commentID
        self.$user.id = userID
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
