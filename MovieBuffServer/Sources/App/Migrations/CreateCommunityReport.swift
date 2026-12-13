import Fluent

struct CreateCommunityReport: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("community_reports")
            .id()
            .field("community_id", .uuid, .required, .references("communities", "id", onDelete: .cascade))
            .field("reporter_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("target_type", .string, .required)
            .field("target_id", .string)
            .field("reason", .string, .required)
            .field("status", .string, .required)
            .field("created_at", .datetime)
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("community_reports").delete()
    }
}
