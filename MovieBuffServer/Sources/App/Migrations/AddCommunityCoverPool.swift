import Fluent

/// Adds a comma-separated pool of candidate cover URLs (resolved TMDb backdrops), so the
/// server can return a random one per response and covers rotate each reload.
struct AddCommunityCoverPool: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("communities")
            .field("cover_image_urls", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("communities")
            .deleteField("cover_image_urls")
            .update()
    }
}
