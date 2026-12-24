import Fluent

/// Weekly community poll → auto premiere night. A poll collects movie options
/// and one vote per member; when it closes the winning title becomes a
/// `CommunityEvent` at `event_at` so the existing premiere machinery announces it.
struct CreateCommunityPoll: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("community_polls")
            .id()
            .field("community_id", .uuid, .required, .references("communities", "id", onDelete: .cascade))
            .field("question", .string, .required)
            .field("closes_at", .datetime, .required)
            .field("event_at", .datetime, .required)
            .field("status", .string, .required)
            .field("winner_imdb_id", .string)
            .field("winner_title", .string)
            .field("winner_poster", .string)
            .field("created_by", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("created_at", .datetime)
            .field("updated_at", .datetime)
            .create()

        try await database.schema("community_poll_options")
            .id()
            .field("poll_id", .uuid, .required, .references("community_polls", "id", onDelete: .cascade))
            .field("imdb_id", .string, .required)
            .field("title", .string, .required)
            .field("year", .string)
            .field("poster", .string)
            .field("added_by", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("created_at", .datetime)
            .unique(on: "poll_id", "imdb_id")
            .create()

        try await database.schema("community_poll_votes")
            .id()
            .field("poll_id", .uuid, .required, .references("community_polls", "id", onDelete: .cascade))
            .field("option_id", .uuid, .required, .references("community_poll_options", "id", onDelete: .cascade))
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("created_at", .datetime)
            .unique(on: "poll_id", "user_id")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("community_poll_votes").delete()
        try await database.schema("community_poll_options").delete()
        try await database.schema("community_polls").delete()
    }
}
