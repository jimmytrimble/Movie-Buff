import Fluent

struct CreateSharedListItem: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("shared_list_items")
            .id()
            .field("user_a", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("user_b", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("added_by", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("imdb_id", .string, .required)
            .field("title", .string, .required)
            .field("year", .string)
            .field("poster_url", .string)
            .field("created_at", .datetime)
            .unique(on: "user_a", "user_b", "imdb_id")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("shared_list_items").delete()
    }
}
