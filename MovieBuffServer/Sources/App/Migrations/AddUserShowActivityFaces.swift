import Fluent

/// Opt-in flag for showing the user's avatar on friends' Browse feeds
/// ("2 friends saved this" with real faces). Nil/false = counts only.
struct AddUserShowActivityFaces: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("users")
            .field("show_activity_faces", .bool)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("users")
            .deleteField("show_activity_faces")
            .update()
    }
}
