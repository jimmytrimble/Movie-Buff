import Fluent

struct CreateWatchProgress: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("watch_progress")
            .id()
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("imdb_id", .string, .required)
            .field("season", .int, .required)
            .field("episode", .int, .required)
            .field("updated_at", .datetime)
            .unique(on: "user_id", "imdb_id")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("watch_progress").delete()
    }
}
