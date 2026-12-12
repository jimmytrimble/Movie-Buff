import Fluent

struct CreateCommunityMembership: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("community_memberships")
            .id()
            .field("community_id", .uuid, .required, .references("communities", "id", onDelete: .cascade))
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("role", .string, .required)
            .field("status", .string, .required)
            .field("accepted_guidelines_at", .datetime)
            .field("created_at", .datetime)
            .unique(on: "community_id", "user_id")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("community_memberships").delete()
    }
}
