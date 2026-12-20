import Fluent

struct CreateUserNotification: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("user_notifications")
            .id()
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("type", .string, .required)
            .field("title", .string, .required)
            .field("body", .string, .required)
            .field("community_id", .uuid)
            .field("is_read", .bool, .required)
            .field("created_at", .datetime)
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("user_notifications").delete()
    }
}
