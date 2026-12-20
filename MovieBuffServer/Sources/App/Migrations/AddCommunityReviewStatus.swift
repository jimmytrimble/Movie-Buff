import Fluent

struct AddCommunityReviewStatus: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("communities")
            .field("review_status", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("communities")
            .deleteField("review_status")
            .update()
    }
}
