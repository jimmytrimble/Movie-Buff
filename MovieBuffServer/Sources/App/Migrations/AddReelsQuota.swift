import Fluent

/// Daily reels cap for free users: `reels_quota_date` holds the UTC day
/// ("yyyy-MM-dd") the counter applies to; `reels_quota_count` is how many reels
/// were served that day. Premium users bypass the quota entirely.
struct AddReelsQuota: AsyncMigration {
    // One column per statement: SQLite can't batch ADD/DROP COLUMN in one ALTER.
    func prepare(on database: any Database) async throws {
        try await database.schema("users").field("reels_quota_date", .string).update()
        try await database.schema("users").field("reels_quota_count", .int).update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("users").deleteField("reels_quota_date").update()
        try await database.schema("users").deleteField("reels_quota_count").update()
    }
}
