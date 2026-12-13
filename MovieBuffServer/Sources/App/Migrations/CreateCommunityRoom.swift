import Fluent

struct CreateCommunityRoom: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("community_rooms")
            .id()
            .field("community_id", .uuid, .required, .references("communities", "id", onDelete: .cascade))
            .field("host_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("title", .string, .required)
            .field("status", .string, .required)
            .field("livekit_room", .string, .required)
            .field("created_at", .datetime)
            .field("ended_at", .datetime)
            .unique(on: "livekit_room")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("community_rooms").delete()
    }
}
