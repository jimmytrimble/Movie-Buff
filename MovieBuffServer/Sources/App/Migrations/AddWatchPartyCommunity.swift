import Fluent

/// Community watch parties (Milestone 6): a party can belong to a community, where
/// any active member can join it instead of being invited one by one.
struct AddWatchPartyCommunity: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("watch_parties")
            .field("community_id", .uuid, .references("communities", "id", onDelete: .cascade))
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("watch_parties")
            .deleteField("community_id")
            .update()
    }
}
