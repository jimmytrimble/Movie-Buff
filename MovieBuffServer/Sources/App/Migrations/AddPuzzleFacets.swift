import Fluent

/// Hot & Cold rework of The Daily Buff: the puzzle stores the answer's raw
/// facets (director, actors, plot) so every guess can be scored for closeness
/// without re-hitting OMDB. Nullable — older puzzles backfill lazily.
struct AddPuzzleFacets: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("daily_puzzles")
            .field("director", .string)
            .field("actors", .string)
            .field("plot_raw", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("daily_puzzles")
            .deleteField("director")
            .deleteField("actors")
            .deleteField("plot_raw")
            .update()
    }
}
