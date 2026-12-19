import Fluent

/// Tracks whether the "it's starting" push went out for a premiere night, so the
/// scheduler loop never double-sends.
struct AddCommunityEventNotified: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("community_events")
            .field("notified_at", .datetime)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("community_events")
            .deleteField("notified_at")
            .update()
    }
}
