import Fluent

struct CreateCommunityProposalVote: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("community_proposal_votes")
            .id()
            .field("community_id", .uuid, .required,
                   .references("communities", "id", onDelete: .cascade))
            .field("user_id", .uuid, .required,
                   .references("users", "id", onDelete: .cascade))
            .field("created_at", .datetime)
            .unique(on: "community_id", "user_id")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("community_proposal_votes").delete()
    }
}
