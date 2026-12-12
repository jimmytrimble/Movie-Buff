import Fluent

struct CreateCommunity: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("communities")
            .id()
            .field("name", .string, .required)
            .field("slug", .string, .required)
            .field("description", .string, .required)
            .field("category", .string, .required)
            .field("cover_color_hex", .string, .required)
            .field("cover_image_data", .data)
            .field("is_official", .bool, .required)
            .field("created_by", .uuid, .references("users", "id", onDelete: .setNull))
            .field("status", .string, .required)
            .field("guidelines", .string, .required)
            .field("member_count", .int, .required)
            .field("required_to_go_live", .int, .required)
            .field("created_at", .datetime)
            .field("updated_at", .datetime)
            .unique(on: "slug")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("communities").delete()
    }
}
