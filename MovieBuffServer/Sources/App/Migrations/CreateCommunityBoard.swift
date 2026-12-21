import Fluent

/// Community board (forum): posts, flat comments, and post likes.
struct CreateCommunityBoard: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(CommunityPost.schema)
            .id()
            .field("community_id", .uuid, .required, .references("communities", "id", onDelete: .cascade))
            .field("author_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("title", .string, .required)
            .field("body", .string, .required)
            .field("pinned", .bool, .required, .sql(.default(false)))
            .field("created_at", .datetime)
            .field("updated_at", .datetime)
            .create()

        try await database.schema(CommunityPostComment.schema)
            .id()
            .field("post_id", .uuid, .required, .references(CommunityPost.schema, "id", onDelete: .cascade))
            .field("author_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("body", .string, .required)
            .field("created_at", .datetime)
            .create()

        try await database.schema(CommunityPostLike.schema)
            .id()
            .field("post_id", .uuid, .required, .references(CommunityPost.schema, "id", onDelete: .cascade))
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("created_at", .datetime)
            .unique(on: "post_id", "user_id")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema(CommunityPostLike.schema).delete()
        try await database.schema(CommunityPostComment.schema).delete()
        try await database.schema(CommunityPost.schema).delete()
    }
}
