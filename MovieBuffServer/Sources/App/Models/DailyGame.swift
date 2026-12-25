import Vapor
import Fluent

/// One hand-authored candidate for a future Daily Buff puzzle. imdbIDs are
/// deliberately NOT stored here — the daily job resolves title+year against
/// OMDB at selection time so a typo'd ID can never poison a puzzle.
final class GamePoolEntry: Model, @unchecked Sendable {
    static let schema = "game_pool"

    @ID(key: .id) var id: UUID?
    @Field(key: "title") var title: String
    @Field(key: "year") var year: String
    /// 3–7 emoji plot summary shown as clue 1.
    @Field(key: "emoji") var emoji: String
    /// Fixed shuffled ordering — the lowest unused sort_key becomes the next puzzle.
    @Field(key: "sort_key") var sortKey: Int
    /// nil = available; "yyyy-MM-dd" = became that day's puzzle;
    /// "skipped-yyyy-MM-dd" = OMDB couldn't resolve it that day.
    @OptionalField(key: "used_on") var usedOn: String?

    init() {}

    init(title: String, year: String, emoji: String, sortKey: Int) {
        self.title = title
        self.year = year
        self.emoji = emoji
        self.sortKey = sortKey
    }
}

/// The one global puzzle for a UTC day. Clue fields are precomputed at
/// creation so every player sees identical clues and we never re-hit OMDB.
final class DailyPuzzle: Model, @unchecked Sendable {
    static let schema = "daily_puzzles"

    @ID(key: .id) var id: UUID?
    /// "yyyy-MM-dd" in UTC — unique.
    @Field(key: "date") var date: String
    /// 1-based puzzle number ("Daily Buff #42").
    @Field(key: "number") var number: Int
    @Field(key: "imdb_id") var imdbID: String
    @Field(key: "title") var title: String
    @OptionalField(key: "year") var year: String?
    /// " · "-joined genre list, e.g. "Sci-Fi · Adventure".
    @OptionalField(key: "genres") var genres: String?
    @Field(key: "emoji") var emoji: String
    /// OMDB short plot with the title and all cast/director name words → "▇▇▇".
    @OptionalField(key: "plot_redacted") var plotRedacted: String?
    /// A supporting cast member (3rd or 2nd listed actor).
    @OptionalField(key: "cast_clue") var castClue: String?
    /// "Directed by X · Starring Y".
    @OptionalField(key: "director_lead_clue") var directorLeadClue: String?
    @OptionalField(key: "poster_url") var posterURL: String?
    // Answer facets for Hot & Cold scoring — never serialized to clients.
    // Nullable so puzzles minted before the rework backfill lazily on first guess.
    @OptionalField(key: "director") var director: String?
    @OptionalField(key: "actors") var actors: String?
    @OptionalField(key: "plot_raw") var plotRaw: String?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(
        date: String,
        number: Int,
        imdbID: String,
        title: String,
        year: String?,
        genres: String?,
        emoji: String,
        plotRedacted: String?,
        castClue: String?,
        directorLeadClue: String?,
        posterURL: String?
    ) {
        self.date = date
        self.number = number
        self.imdbID = imdbID
        self.title = title
        self.year = year
        self.genres = genres
        self.emoji = emoji
        self.plotRedacted = plotRedacted
        self.castClue = castClue
        self.directorLeadClue = directorLeadClue
        self.posterURL = posterURL
    }
}

/// One stored guess — same keys as the wire DTO so the JSON column reads cleanly.
/// Heat fields are optional so rows stored before the Hot & Cold rework decode.
struct GameGuess: Codable {
    let imdbID: String
    let title: String
    let correct: Bool
    /// 0–100 closeness to the answer (100 = the answer itself).
    var score: Int?
    /// "Freezing" | "Cold" | "Warm" | "Hot" | "Scorching" | "Bullseye" | "Unknown"
    var band: String?
    var facets: [GameFacetDTO]?
    var poster: String?
}

/// One user's run at one day's puzzle. Unique per (user, puzzle_date).
final class GameResult: Model, @unchecked Sendable {
    static let schema = "game_results"

    @ID(key: .id) var id: UUID?
    @Parent(key: "user_id") var user: User
    @Field(key: "puzzle_date") var puzzleDate: String
    /// JSON array of GameGuess, stored as text (portable across SQLite/Postgres).
    @Field(key: "guesses") var guessesJSON: String
    /// "playing" | "won" | "lost"
    @Field(key: "status") var status: String
    @Field(key: "attempts") var attempts: Int
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @Timestamp(key: "updated_at", on: .update) var updatedAt: Date?

    var guesses: [GameGuess] {
        get {
            (try? JSONDecoder().decode([GameGuess].self, from: Data(guessesJSON.utf8))) ?? []
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue),
                  let json = String(data: data, encoding: .utf8) else {
                guessesJSON = "[]"
                return
            }
            guessesJSON = json
        }
    }

    init() {}

    init(userID: User.IDValue, puzzleDate: String) {
        self.$user.id = userID
        self.puzzleDate = puzzleDate
        self.guessesJSON = "[]"
        self.status = "playing"
        self.attempts = 0
    }
}
