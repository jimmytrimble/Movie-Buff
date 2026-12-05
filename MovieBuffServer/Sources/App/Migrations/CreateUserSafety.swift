import Fluent

/// Tables backing user blocking and user reporting (App Store UGC safety).
struct CreateUserSafety: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("user_blocks")
            .id()
            .field("blocker_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("blocked_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("created_at", .datetime)
            .unique(on: "blocker_id", "blocked_id")
            .create()

        try await database.schema("user_reports")
            .id()
            .field("reporter_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("reported_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("reason", .string, .required)
            .field("created_at", .datetime)
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("user_reports").delete()
        try await database.schema("user_blocks").delete()
    }
}
