import Fluent

struct CreateSharedList: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("shared_lists")
            .id()
            .field("user_a", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("user_b", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("requested_by", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("status", .string, .required)
            .field("created_at", .datetime)
            .field("updated_at", .datetime)
            .unique(on: "user_a", "user_b")
            .create()

        // Grandfather existing lists: any pair that already has items predates
        // the invite flow, so mark it accepted rather than locking people out
        // of lists they were actively using.
        let items = try await SharedListItem.query(on: database).all()
        var seen = Set<String>()
        for item in items {
            let a = item.$userA.id
            let b = item.$userB.id
            let key = "\(a.uuidString)|\(b.uuidString)"
            guard seen.insert(key).inserted else { continue }
            try await SharedList(pair: (a, b), requestedByID: item.$addedBy.id, status: .accepted)
                .save(on: database)
        }
    }

    func revert(on database: any Database) async throws {
        try await database.schema("shared_lists").delete()
    }
}
