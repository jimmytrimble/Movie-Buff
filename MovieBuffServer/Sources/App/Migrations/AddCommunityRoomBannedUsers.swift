import Fluent

/// Tracks members removed from an audio room so they can't rejoin it.
struct AddCommunityRoomBannedUsers: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("community_rooms")
            .field("banned_user_ids", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("community_rooms")
            .deleteField("banned_user_ids")
            .update()
    }
}
