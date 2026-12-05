import Fluent

/// Adds a manual access-tier override column. Null = normal (use subscription);
/// "paid" = force premium; "free" = force free. Edit directly in the DB to grant
/// or revoke access for a specific user.
struct AddUserTierOverride: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("users")
            .field("tier_override", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("users")
            .deleteField("tier_override")
            .update()
    }
}
