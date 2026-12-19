import Fluent

struct CreateCommunityMessage: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("community_messages")
            .id()
            .field("community_id", .uuid, .required, .references("communities", "id", onDelete: .cascade))
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("content", .string, .required)
            .field("created_at", .datetime)
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("community_messages").delete()
    }
}
