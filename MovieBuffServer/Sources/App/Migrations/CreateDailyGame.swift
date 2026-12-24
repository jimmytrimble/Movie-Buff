import Fluent

/// "The Daily Buff" — one global Wordle-style movie puzzle per UTC day.
/// `game_pool` holds the hand-authored candidates (seeded by `SeedGamePool`),
/// `daily_puzzles` the lazily created per-day puzzle with precomputed clues,
/// `game_results` one row per (user, day) with the guess history.
struct CreateDailyGame: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("game_pool")
            .id()
            .field("title", .string, .required)
            .field("year", .string, .required)
            .field("emoji", .string, .required)
            .field("sort_key", .int, .required)
            .field("used_on", .string)
            .create()

        try await database.schema("daily_puzzles")
            .id()
            .field("date", .string, .required)
            .field("number", .int, .required)
            .field("imdb_id", .string, .required)
            .field("title", .string, .required)
            .field("year", .string)
            .field("genres", .string)
            .field("emoji", .string, .required)
            .field("plot_redacted", .string)
            .field("cast_clue", .string)
            .field("director_lead_clue", .string)
            .field("poster_url", .string)
            .field("created_at", .datetime)
            .unique(on: "date")
            .create()

        try await database.schema("game_results")
            .id()
            .field("user_id", .uuid, .required, .references("users", "id", onDelete: .cascade))
            .field("puzzle_date", .string, .required)
            .field("guesses", .string, .required)
            .field("status", .string, .required)
            .field("attempts", .int, .required)
            .field("created_at", .datetime)
            .field("updated_at", .datetime)
            .unique(on: "user_id", "puzzle_date")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("game_results").delete()
        try await database.schema("daily_puzzles").delete()
        try await database.schema("game_pool").delete()
    }
}
