import Fluent

/// Comments on a series can carry the season/episode they discuss, so readers who
/// aren't that far yet see them gated instead of spoiled.
struct AddCommentEpisodeTag: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("comments")
            .field("season", .int)
            .field("episode", .int)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("comments")
            .deleteField("season")
            .deleteField("episode")
            .update()
    }
}
