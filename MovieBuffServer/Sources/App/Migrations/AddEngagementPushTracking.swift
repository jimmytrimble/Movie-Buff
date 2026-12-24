import Fluent

/// Stamps for the re-engagement push loops (Tonight picks + community digest).
/// Both are written BEFORE the push goes out (claim-first) so a crash mid-send
/// can only under-notify, never spam.
struct AddEngagementPushTracking: AsyncMigration {
    // One column per statement: SQLite can't batch ADD/DROP COLUMN in one ALTER.
    func prepare(on database: any Database) async throws {
        try await database.schema("users").field("last_tonight_push_at", .datetime).update()
        try await database.schema("users").field("last_digest_push_at", .datetime).update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("users").deleteField("last_tonight_push_at").update()
        try await database.schema("users").deleteField("last_digest_push_at").update()
    }
}
