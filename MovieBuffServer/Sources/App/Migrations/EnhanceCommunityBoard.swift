import Fluent

/// Board round 2: movie attachments + edited flag on posts, one-level comment
/// replies, and comment likes (likes only — no down-votes anywhere).
struct EnhanceCommunityBoard: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(CommunityPost.schema)
            .field("imdb_id", .string)
            .field("movie_title", .string)
            .field("movie_year", .string)
            .field("movie_poster", .string)
            .field("edited_at", .datetime)
            .update()

        try await database.schema(CommunityPostComment.schema)
            .field("parent_id", .uuid, .references(CommunityPostComment.schema, "id", onDelete: .cascade))
            .update()

        try await database.schema(CommunityPostCommentLike.schema)
            .id()
            .field("comment_id", .uuid, .required, .references(CommunityPostComment.schema, "id", onDelete: .cascade))
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("created_at", .datetime)
            .unique(on: "comment_id", "user_id")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema(CommunityPostCommentLike.schema).delete()
        try await database.schema(CommunityPostComment.schema)
            .deleteField("parent_id")
            .update()
        try await database.schema(CommunityPost.schema)
            .deleteField("imdb_id")
            .deleteField("movie_title")
            .deleteField("movie_year")
            .deleteField("movie_poster")
            .deleteField("edited_at")
            .update()
    }
}
