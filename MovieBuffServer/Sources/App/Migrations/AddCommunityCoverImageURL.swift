import Fluent

/// Adds an optional cover image URL to communities. When set, the client renders it
/// instead of the generated color+icon cover.
struct AddCommunityCoverImageURL: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("communities")
            .field("cover_image_url", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("communities")
            .deleteField("cover_image_url")
            .update()
    }
}
