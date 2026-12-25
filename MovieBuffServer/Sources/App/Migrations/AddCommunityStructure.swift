import Fluent

/// Fable-style customizable community structure: creator-defined chat
/// channels, a "Currently watching" title, and dated milestones whose
/// discussion threads are board posts.
struct AddCommunityStructure: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("community_channels")
            .id()
            .field("community_id", .uuid, .required, .references("communities", "id", onDelete: .cascade))
            .field("name", .string, .required)
            .field("emoji", .string, .required)
            .field("sort_order", .int, .required)
            .field("created_at", .datetime)
            .create()

        try await database.schema("community_milestones")
            .id()
            .field("community_id", .uuid, .required, .references("communities", "id", onDelete: .cascade))
            .field("title", .string, .required)
            .field("date", .string)
            .field("sort_order", .int, .required)
            .field("created_at", .datetime)
            .create()

        // Messages gain a channel; nil = the implicit Lobby (back-compatible:
        // every pre-existing message is a Lobby message).
        try await database.schema("community_messages")
            .field("channel_id", .uuid, .references("community_channels", "id", onDelete: .cascade))
            .update()

        // A post under a milestone is one of its discussion threads.
        try await database.schema("community_posts")
            .field("milestone_id", .uuid, .references("community_milestones", "id", onDelete: .setNull))
            .update()

        // "Currently watching" card, set by moderators.
        try await database.schema("communities")
            .field("current_imdb_id", .string)
            .field("current_title", .string)
            .field("current_year", .string)
            .field("current_poster_url", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("communities")
            .deleteField("current_imdb_id")
            .deleteField("current_title")
            .deleteField("current_year")
            .deleteField("current_poster_url")
            .update()
        try await database.schema("community_posts").deleteField("milestone_id").update()
        try await database.schema("community_messages").deleteField("channel_id").update()
        try await database.schema("community_milestones").delete()
        try await database.schema("community_channels").delete()
    }
}
