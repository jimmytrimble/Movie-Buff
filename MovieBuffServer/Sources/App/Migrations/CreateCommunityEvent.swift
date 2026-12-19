import Fluent

struct CreateCommunityEvent: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("community_events")
            .id()
            .field("community_id", .uuid, .required, .references("communities", "id", onDelete: .cascade))
            .field("creator_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("movie_title", .string, .required)
            .field("imdb_id", .string)
            .field("poster_url", .string)
            .field("starts_at", .datetime, .required)
            .field("created_at", .datetime)
            .create()

        try await database.schema("community_event_rsvps")
            .id()
            .field("event_id", .uuid, .required, .references("community_events", "id", onDelete: .cascade))
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("created_at", .datetime)
            .unique(on: "event_id", "user_id")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("community_event_rsvps").delete()
        try await database.schema("community_events").delete()
    }
}
