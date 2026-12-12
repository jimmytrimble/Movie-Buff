import Fluent

/// Adds the optional comma-separated `interests` column used to suggest communities.
struct AddUserInterests: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("users")
            .field("interests", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("users")
            .deleteField("interests")
            .update()
    }
}
