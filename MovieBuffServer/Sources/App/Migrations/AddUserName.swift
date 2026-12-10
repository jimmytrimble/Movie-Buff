import Fluent

/// Adds an optional real-name column. Set at signup or in the profile editor, and
/// searchable alongside `display_name`. Null = not provided.
struct AddUserName: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("users")
            .field("name", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("users")
            .deleteField("name")
            .update()
    }
}
