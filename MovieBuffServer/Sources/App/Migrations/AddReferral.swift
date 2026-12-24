import Fluent
import FluentSQL

/// Invite loop: each user gets a lazily generated unique 6-char referral code.
/// `referred_by` records the inviter; `referral_rewards_granted` counts how many
/// +7-day premium rewards the user has earned as an inviter (capped in code).
///
/// The unique constraint is added as a separate index (not an inline column
/// constraint) because SQLite's ALTER TABLE can't add a UNIQUE column.
struct AddReferral: AsyncMigration {
    // One column per statement: SQLite can't batch ADD/DROP COLUMN in one ALTER.
    func prepare(on database: any Database) async throws {
        try await database.schema("users").field("referral_code", .string).update()
        try await database.schema("users").field("referred_by", .uuid).update()
        try await database.schema("users").field("referral_rewards_granted", .int).update()
        if let sql = database as? any SQLDatabase {
            try await sql.raw("CREATE UNIQUE INDEX IF NOT EXISTS users_referral_code_idx ON users (referral_code)").run()
        }
    }

    func revert(on database: any Database) async throws {
        if let sql = database as? any SQLDatabase {
            try await sql.raw("DROP INDEX IF EXISTS users_referral_code_idx").run()
        }
        try await database.schema("users").deleteField("referral_code").update()
        try await database.schema("users").deleteField("referred_by").update()
        try await database.schema("users").deleteField("referral_rewards_granted").update()
    }
}
