import Fluent

/// Adds `only_shared` to watch parties — when true, the deck was built only from titles
/// streamable on services every participant subscribes to ("Tonight" mode).
struct AddWatchPartySharedServices: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("watch_parties")
            .field("only_shared", .bool)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("watch_parties")
            .deleteField("only_shared")
            .update()
    }
}
