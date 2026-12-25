import Vapor

// MARK: - The Daily Buff wire contract
// These shapes are frozen — the iOS client decodes them key-for-key.

/// Full state of one user's run at one day's puzzle.
struct GameStateDTO: Content {
    let date: String
    let number: Int
    /// "playing" | "won" | "lost"
    let status: String
    let attemptsLeft: Int
    let guesses: [GameGuessDTO]
    /// min(guesses+1, 6) entries while playing; all 6 once finished.
    let clues: [GameClueDTO]
    /// Present ONLY when status != "playing" — never leak the answer mid-game.
    let answer: GameAnswerDTO?
    /// Hot & Cold guess budget (nil on pre-rework servers → client assumes 6).
    let guessCap: Int?
    /// Consecutive WON days ending at this puzzle's date or the day before.
    let streak: Int
    let stats: GameStatsDTO
}

struct GameGuessDTO: Content {
    let imdbID: String
    let title: String
    let correct: Bool
    // Hot & Cold fields — optional so pre-rework rows (and old clients) keep working.
    /// 0–100 closeness to the answer.
    let score: Int?
    /// "Freezing" | "Cold" | "Warm" | "Hot" | "Scorching" | "Bullseye" | "Unknown"
    let band: String?
    let facets: [GameFacetDTO]?
    let poster: String?
}

/// One per-facet feedback chip for a Hot & Cold guess.
struct GameFacetDTO: Content, Codable {
    /// "Genre" | "Era" | "Director" | "Cast" | "Story" | "Format"
    let label: String
    /// "full" | "partial" | "none"
    let match: String
    /// Short human detail, e.g. "Comedy, Drama" or "3 years off".
    let detail: String?
}

struct GameClueDTO: Content {
    /// "emoji_genre" | "year" | "plot" | "cast" | "director_lead" | "poster"
    let type: String
    let label: String
    /// Set for every clue except the poster.
    let text: String?
    /// Set only for the poster clue (client blurs it).
    let imageURL: String?
}

struct GameAnswerDTO: Content {
    let imdbID: String
    let title: String
    let year: String?
    let poster: String?
}

struct GameStatsDTO: Content {
    let played: Int
    let won: Int
    let maxStreak: Int
    /// 6 ints — wins by attempt count (index 0 = won on first guess).
    let distribution: [Int]
}

/// Body of `POST /game/guess`.
struct GameGuessRequest: Content {
    let imdbID: String
    let title: String
    /// Optional "yyyy-MM-dd"; omitted = today UTC. Past dates require premium.
    let date: String?
}

/// One row of `GET /game/friends` — a friend who finished that day's puzzle.
struct GameFriendResultDTO: Content {
    let user: UserDTO
    let attempts: Int
    let won: Bool
}

/// One row of `GET /game/archive` (premium).
struct GameArchiveEntryDTO: Content {
    let date: String
    let number: Int
    /// "won" | "lost" | "unplayed"
    let status: String
    /// Present only when the puzzle was finished.
    let attempts: Int?
}
