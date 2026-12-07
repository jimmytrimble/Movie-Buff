import Fluent

/// Replaces the original 1-to-1 watch party schema (initiator/recipient columns)
/// with a group model: a `host_id` on the party plus a `watch_party_participants`
/// join table so a party can have up to 8 people with per-person ready/declined
/// state. Pre-launch with only seeded test data, so this drops and recreates the
/// party + votes tables rather than attempting an in-place column migration.
struct RedesignWatchPartyGroup: AsyncMigration {
    func prepare(on database: any Database) async throws {
        // Drop the old 1-to-1 tables (votes first — FK to parties).
        try await database.schema("watch_party_votes").delete()
        try await database.schema("watch_parties").delete()

        try await database.schema("watch_parties")
            .id()
            .field("host_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("source", .string, .required)      // "shuffle" | "genre" | "all"
            .field("genre", .string)                  // only when source == "genre"
            .field("deck_json", .string, .required)   // JSON [{imdbID,title,year,poster,type}]
            .field("status", .string, .required)      // lobby | active | matched | ended
            .field("matched_imdb_id", .string)
            .field("created_at", .datetime)
            .field("updated_at", .datetime)
            .create()

        try await database.schema("watch_party_participants")
            .id()
            .field("party_id", .uuid, .required, .references("watch_parties", "id", onDelete: .cascade))
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("status", .string, .required)      // invited | ready | declined | left
            .field("is_host", .bool, .required, .sql(.default(false)))
            .field("wants_continue", .bool, .required, .sql(.default(false)))
            .field("created_at", .datetime)
            .unique(on: "party_id", "user_id")
            .create()

        try await database.schema("watch_party_votes")
            .id()
            .field("party_id", .uuid, .required, .references("watch_parties", "id", onDelete: .cascade))
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("imdb_id", .string, .required)
            .field("vote", .bool, .required)          // true = yes / right swipe
            .field("created_at", .datetime)
            .unique(on: "party_id", "user_id", "imdb_id")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("watch_party_votes").delete()
        try await database.schema("watch_party_participants").delete()
        try await database.schema("watch_parties").delete()
    }
}
