import Fluent

/// Adds the optional comma-separated `services` column — the streaming services a user
/// subscribes to. Powers "on your services" badges and shared-service watch-party decks.
struct AddUserServices: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("users")
            .field("services", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("users")
            .deleteField("services")
            .update()
    }
}
