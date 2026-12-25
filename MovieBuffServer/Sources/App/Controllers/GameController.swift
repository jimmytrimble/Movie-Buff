import Vapor
import Fluent
import Foundation

/// "The Daily Buff" — one global Hot & Cold movie puzzle per UTC day.
/// Every guess gets a 0–100 closeness score with per-facet feedback (genre,
/// era, director, cast, story), so players converge on the answer instead of
/// shooting in the dark. Clue N still unlocks after N−1 guesses (first six);
/// the run ends on an exact hit, a give-up, or the guess cap.
struct GameController: RouteCollection {
    /// Hot & Cold guess budget per puzzle (sanity cap, not a difficulty knob).
    static let guessCap = 75

    func boot(routes: any RoutesBuilder) throws {
        let protected = routes.grouped(UserToken.authenticator(), User.guardMiddleware())
        let game = protected.grouped("game")

        // Free for every signed-in user (today's puzzle; past dates gate inline).
        game.get("today", use: today)
        game.post("guess", use: guess)
        game.post("giveup", use: giveUp)
        game.get("friends", use: friends)

        // Premium: replay the whole archive.
        protected.grouped(PremiumMiddleware()).get("game", "archive", use: archive)
    }

    // MARK: - Endpoints

    @Sendable
    func today(req: Request) async throws -> GameStateDTO {
        let user = try req.auth.require(User.self)
        let date = try Self.resolveDate(req.query[String.self, at: "date"], for: user)
        let puzzle = try await Self.puzzle(for: date, on: req)
        let result = try await GameResult.query(on: req.db)
            .filter(\.$user.$id == user.requireID())
            .filter(\.$puzzleDate == date)
            .first()
        return try await Self.state(puzzle: puzzle, result: result, user: user, on: req.db)
    }

    @Sendable
    func guess(req: Request) async throws -> GameStateDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let body = try req.content.decode(GameGuessRequest.self)

        let title = body.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let imdbID = body.imdbID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.count <= 200 else {
            throw Abort(.badRequest, reason: "That title looks too long — try picking a movie from search.")
        }
        guard imdbID.count <= 32 else {
            throw Abort(.badRequest, reason: "That movie ID doesn't look right — try picking from search.")
        }
        guard !title.isEmpty || !imdbID.isEmpty else {
            throw Abort(.badRequest, reason: "Pick a movie to guess first.")
        }

        let date = try Self.resolveDate(body.date, for: user)
        let puzzle = try await Self.puzzle(for: date, on: req)

        // First guess creates the result row; racing duplicates collapse onto
        // the winner via the (user_id, puzzle_date) unique constraint.
        let result: GameResult
        if let existing = try await GameResult.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$puzzleDate == date)
            .first() {
            result = existing
        } else {
            let fresh = GameResult(userID: userID, puzzleDate: date)
            do {
                try await fresh.save(on: req.db)
                result = fresh
            } catch where isConstraintViolation(error) {
                guard let winner = try await GameResult.query(on: req.db)
                    .filter(\.$user.$id == userID)
                    .filter(\.$puzzleDate == date)
                    .first() else { throw error }
                result = winner
            }
        }

        guard result.status == "playing" else {
            throw Abort(.conflict, reason: "You've already finished this one.")
        }
        var guesses = result.guesses
        guard guesses.count < Self.guessCap else {
            // Shouldn't happen (status flips at the cap), but never exceed it.
            throw Abort(.conflict, reason: "You've already finished this one.")
        }
        if !imdbID.isEmpty, guesses.contains(where: { $0.imdbID.caseInsensitiveCompare(imdbID) == .orderedSame }) {
            throw Abort(.badRequest, reason: "You already guessed that one — try a different movie.")
        }

        // Correct if the imdbID matches, OR the normalized titles match —
        // generous to remakes (guessing the 2023 remake of a 1989 answer counts).
        let correct = (!imdbID.isEmpty && imdbID.caseInsensitiveCompare(puzzle.imdbID) == .orderedSame)
            || (!title.isEmpty && Self.normalizeTitle(title) == Self.normalizeTitle(puzzle.title))

        var guess = GameGuess(imdbID: imdbID, title: title, correct: correct)
        if correct {
            guess.score = 100
            guess.band = "Bullseye"
            guess.facets = []
            guess.poster = puzzle.posterURL
        } else {
            await Self.heatScore(for: &guess, puzzle: puzzle, req: req)
        }

        guesses.append(guess)
        result.guesses = guesses
        result.attempts = guesses.count
        result.status = correct ? "won" : (guesses.count >= Self.guessCap ? "lost" : "playing")
        try await result.save(on: req.db)

        return try await Self.state(puzzle: puzzle, result: result, user: user, on: req.db)
    }

    /// Ends the run and reveals the answer. Hot & Cold has no natural loss —
    /// this is the only way to see the answer without finding it.
    @Sendable
    func giveUp(req: Request) async throws -> GameStateDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        struct GiveUpRequest: Content { let date: String? }
        let body = try? req.content.decode(GiveUpRequest.self)
        let date = try Self.resolveDate(body?.date, for: user)
        let puzzle = try await Self.puzzle(for: date, on: req)

        let result: GameResult
        if let existing = try await GameResult.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$puzzleDate == date)
            .first() {
            result = existing
        } else {
            result = GameResult(userID: userID, puzzleDate: date)
        }
        if result.status == "playing" {
            result.status = "lost"
            result.attempts = result.guesses.count
            try await result.save(on: req.db)
        }
        return try await Self.state(puzzle: puzzle, result: result, user: user, on: req.db)
    }

    // MARK: - Hot & Cold scoring

    /// Fills in score/band/facets/poster for a wrong guess. Failures never
    /// fail the request — an unresolvable guess just scores "Unknown".
    private static func heatScore(for guess: inout GameGuess, puzzle: DailyPuzzle, req: Request) async {
        guard let detail = await resolveGuess(imdbID: guess.imdbID, title: guess.title, req: req) else {
            guess.score = nil
            guess.band = "Unknown"
            guess.facets = []
            return
        }
        guess.poster = (detail.poster == "N/A") ? nil : detail.poster

        await ensureFacets(on: puzzle, req: req)
        let answer = HeatScore.Answer(
            genres: puzzle.genres,
            year: puzzle.year,
            director: puzzle.director,
            actors: puzzle.actors,
            plot: puzzle.plotRaw
        )
        let (score, band, facets) = HeatScore.evaluate(guess: HeatScore.Guess(detail: detail), answer: answer)
        guess.score = score
        guess.band = band
        guess.facets = facets
    }

    /// Resolves the guessed title to an OMDB detail (cached). Prefers the
    /// imdbID the search picker sent; falls back to a title search.
    private static func resolveGuess(imdbID: String, title: String, req: Request) async -> OMDBMovieDetail? {
        guard let omdb = try? OMDBService.make(for: req) else { return nil }
        if !imdbID.isEmpty, let detail = try? await OMDBDetailCache.shared.detail(for: imdbID, using: omdb) {
            return detail
        }
        guard !title.isEmpty, let search = try? await omdb.search(query: title),
              let first = search.results.first else { return nil }
        return try? await OMDBDetailCache.shared.detail(for: first.imdbID, using: omdb)
    }

    /// Puzzles minted before the Hot & Cold rework lack raw facets — backfill
    /// them once from OMDB. Best-effort: scoring degrades gracefully without.
    private static func ensureFacets(on puzzle: DailyPuzzle, req: Request) async {
        guard puzzle.director == nil, puzzle.actors == nil, puzzle.plotRaw == nil else { return }
        guard let omdb = try? OMDBService.make(for: req),
              let detail = try? await omdb.detail(imdbID: puzzle.imdbID, plot: "short") else { return }
        puzzle.director = clean(detail.director) ?? ""
        puzzle.actors = clean(detail.actors) ?? ""
        puzzle.plotRaw = clean(detail.plot) ?? ""
        try? await puzzle.save(on: req.db)
    }

    /// The caller's accepted friends who FINISHED that date's puzzle.
    @Sendable
    func friends(req: Request) async throws -> [GameFriendResultDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let date = try Self.resolveDate(req.query[String.self, at: "date"], for: user)

        let friendships = try await Friendship.query(on: req.db)
            .filter(\.$status == .accepted)
            .group(.or) { or in
                or.filter(\.$requester.$id == userID)
                or.filter(\.$addressee.$id == userID)
            }
            .all()
        let friendIDs = friendships.map { $0.$requester.id == userID ? $0.$addressee.id : $0.$requester.id }
        guard !friendIDs.isEmpty else { return [] }

        let results = try await GameResult.query(on: req.db)
            .filter(\.$user.$id ~~ friendIDs)
            .filter(\.$puzzleDate == date)
            .filter(\.$status != "playing")
            .all()
        guard !results.isEmpty else { return [] }

        let players = try await User.query(on: req.db)
            .filter(\.$id ~~ results.map { $0.$user.id })
            .all()
        let byID = Dictionary(uniqueKeysWithValues: players.compactMap { u in u.id.map { ($0, u) } })

        return try results
            .compactMap { r -> GameFriendResultDTO? in
                guard let friend = byID[r.$user.id] else { return nil }
                // Default UserDTO init redacts private fields (email, subscription).
                return GameFriendResultDTO(user: try UserDTO(friend), attempts: r.attempts, won: r.status == "won")
            }
            .sorted {
                if $0.won != $1.won { return $0.won }
                return $0.attempts < $1.attempts
            }
    }

    /// Premium: every past puzzle (newest first, cap 60) with the caller's outcome.
    @Sendable
    func archive(req: Request) async throws -> [GameArchiveEntryDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let today = Self.todayString()

        let puzzles = try await DailyPuzzle.query(on: req.db)
            .filter(\.$date < today)
            .sort(\.$date, .descending)
            .limit(60)
            .all()
        guard !puzzles.isEmpty else { return [] }

        let results = try await GameResult.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$puzzleDate ~~ puzzles.map(\.date))
            .all()
        let byDate = Dictionary(uniqueKeysWithValues: results.map { ($0.puzzleDate, $0) })

        return puzzles.map { puzzle in
            let result = byDate[puzzle.date]
            let finished = result.map { $0.status == "won" || $0.status == "lost" } ?? false
            return GameArchiveEntryDTO(
                date: puzzle.date,
                number: puzzle.number,
                // An in-progress run still shows "unplayed" — it can be resumed.
                status: finished ? result!.status : "unplayed",
                attempts: finished ? result!.attempts : nil
            )
        }
    }

    // MARK: - Date handling (UTC days)

    private static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }

    static func todayString() -> String {
        dayFormatter().string(from: Date())
    }

    /// Validates an optional `?date=` / body date. Omitted = today. Future
    /// dates are a 400; past dates are the premium archive.
    static func resolveDate(_ raw: String?, for user: User) throws -> String {
        let today = todayString()
        guard let raw, !raw.isEmpty else { return today }
        let formatter = dayFormatter()
        guard let parsed = formatter.date(from: raw), formatter.string(from: parsed) == raw else {
            throw Abort(.badRequest, reason: "That date doesn't look right.")
        }
        if raw > today {
            throw Abort(.badRequest, reason: "That puzzle isn't out yet — check back soon!")
        }
        if raw < today && !user.isPremium {
            throw Abort(.paymentRequired, reason: "Playing the archive is a Premium perk.")
        }
        return raw
    }

    /// "yyyy-MM-dd" → the previous UTC day, or nil if unparseable.
    private static func previousDay(_ date: String) -> String? {
        let formatter = dayFormatter()
        guard let parsed = formatter.date(from: date) else { return nil }
        return formatter.string(from: parsed.addingTimeInterval(-86_400))
    }

    // MARK: - Lazy puzzle creation

    /// Returns the puzzle for `date`, creating it on first access: take the
    /// lowest-sort_key unused pool entry, resolve it via OMDB, precompute the
    /// clue ladder, and insert race-safely on the unique date.
    static func puzzle(for date: String, on req: Request) async throws -> DailyPuzzle {
        if let existing = try await DailyPuzzle.query(on: req.db).filter(\.$date == date).first() {
            return existing
        }

        // Only TODAY may mint a new puzzle. Letting arbitrary past dates create
        // puzzles would let one premium user drain the whole pool by walking
        // old dates — a gap day simply never ran.
        guard date == todayString() else {
            throw Abort(.notFound, reason: "That day's puzzle never ran — pick another from the archive.")
        }

        let omdb = try OMDBService.make(for: req)
        for _ in 0..<4 {
            guard let entry = try await GamePoolEntry.query(on: req.db)
                .filter(\.$usedOn == nil)
                .sort(\.$sortKey)
                .first() else { break }

            guard let detail = await resolve(entry: entry, omdb: omdb) else {
                // OMDB couldn't resolve this one today — burn it and move on.
                entry.usedOn = "skipped-\(date)"
                try await entry.save(on: req.db)
                req.logger.warning("Daily Buff: OMDB couldn't resolve pool entry '\(entry.title)' (\(entry.year)) — skipped.")
                continue
            }

            let number = try await DailyPuzzle.query(on: req.db).count() + 1
            let puzzle = build(from: entry, detail: detail, date: date, number: number)
            do {
                try await puzzle.save(on: req.db)
            } catch where isConstraintViolation(error) {
                // A concurrent request created today's puzzle first — use theirs.
                if let winner = try await DailyPuzzle.query(on: req.db).filter(\.$date == date).first() {
                    return winner
                }
                throw error
            }
            entry.usedOn = date
            try await entry.save(on: req.db)
            req.logger.info("Daily Buff #\(number) (\(date)): \(puzzle.title) [\(puzzle.imdbID)]")
            return puzzle
        }

        throw Abort(.serviceUnavailable, reason: "Today's puzzle is still loading — try again in a minute.")
    }

    /// Resolves a pool entry (title+year) to a concrete OMDB movie. Prefers an
    /// exact normalized-title match with the right year; a wrong movie is worse
    /// than a skip, so there's no blind "first result" fallback.
    private static func resolve(entry: GamePoolEntry, omdb: OMDBService) async -> OMDBMovieDetail? {
        guard let search = try? await omdb.search(query: entry.title) else { return nil }
        let movies = search.results.filter { ($0.type ?? "movie") == "movie" }
        let target = normalizeTitle(entry.title)
        let exact = movies.filter { normalizeTitle($0.title) == target }
        let pick = exact.first(where: { $0.year?.hasPrefix(entry.year) == true })
            ?? exact.first
            ?? movies.first(where: { $0.year?.hasPrefix(entry.year) == true })
        guard let pick else { return nil }
        return try? await omdb.detail(imdbID: pick.imdbID, plot: "short")
    }

    /// Precomputes every clue field from the OMDB detail.
    private static func build(from entry: GamePoolEntry, detail: OMDBMovieDetail, date: String, number: Int) -> DailyPuzzle {
        let actors = (clean(detail.actors) ?? "")
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let directors = (clean(detail.director) ?? "")
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let genres = clean(detail.genre).map {
            $0.components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        }

        // Redact both the OMDB title and the pool title (they can differ, e.g.
        // "Amélie" vs a diacritic-free seed) plus every cast/director name word.
        let titles = [detail.title, entry.title]
        let plotRedacted = clean(detail.plot).map {
            redactPlot($0, titles: titles, names: actors + directors)
        }

        // Supporting cast member: 3rd listed actor, falling back to the 2nd.
        // Title words are scrubbed from name clues too (e.g. an actor sharing
        // a name word with the title must never leak it).
        let supporting = actors.count >= 3 ? actors[2] : (actors.count >= 2 ? actors[1] : nil)
        let castClue = supporting.map { redactTitleWords(in: $0, titles: titles) }

        var directorLeadClue: String?
        if let director = directors.first, let lead = actors.first {
            let safeDirector = redactTitleWords(in: director, titles: titles)
            let safeLead = redactTitleWords(in: lead, titles: titles)
            directorLeadClue = "Directed by \(safeDirector) · Starring \(safeLead)"
        }

        let puzzle = DailyPuzzle(
            date: date,
            number: number,
            imdbID: detail.imdbID,
            title: detail.title,
            year: clean(detail.year) ?? entry.year,
            genres: genres,
            emoji: entry.emoji,
            plotRedacted: plotRedacted,
            castClue: castClue,
            directorLeadClue: directorLeadClue,
            posterURL: clean(detail.poster)
        )
        // Raw facets feed Hot & Cold scoring; they are never sent to clients.
        puzzle.director = clean(detail.director) ?? ""
        puzzle.actors = clean(detail.actors) ?? ""
        puzzle.plotRaw = clean(detail.plot) ?? ""
        return puzzle
    }

    /// OMDB uses the literal string "N/A" for missing fields.
    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value != "N/A" else { return nil }
        return value
    }

    // MARK: - Clue ladder

    /// All six clues, in reveal order. Callers slice this to the unlocked prefix.
    static func clues(for puzzle: DailyPuzzle) -> [GameClueDTO] {
        var vibe = puzzle.emoji
        if let genres = puzzle.genres {
            vibe = "\(genres)\n\(puzzle.emoji)"
        }
        return [
            GameClueDTO(type: "emoji_genre", label: "The vibe", text: vibe, imageURL: nil),
            GameClueDTO(
                type: "year",
                label: "Release year",
                text: puzzle.year ?? "Lost to time — even the year is a mystery.",
                imageURL: nil
            ),
            GameClueDTO(
                type: "plot",
                label: "The plot",
                text: puzzle.plotRedacted ?? "The plot is a closely guarded secret.",
                imageURL: nil
            ),
            GameClueDTO(
                type: "cast",
                label: "Also starring",
                text: puzzle.castClue ?? "The supporting cast is keeping quiet.",
                imageURL: nil
            ),
            GameClueDTO(
                type: "director_lead",
                label: "Director & star",
                text: puzzle.directorLeadClue ?? "Directed by ▇▇▇ · Starring ▇▇▇",
                imageURL: nil
            ),
            GameClueDTO(
                type: "poster",
                label: "The poster",
                text: puzzle.posterURL == nil ? "No poster survives — trust your gut." : nil,
                imageURL: puzzle.posterURL
            ),
        ]
    }

    // MARK: - State assembly

    static func state(puzzle: DailyPuzzle, result: GameResult?, user: User, on db: any Database) async throws -> GameStateDTO {
        let guesses = result?.guesses ?? []
        let status = result?.status ?? "playing"
        let finished = status != "playing"

        let ladder = clues(for: puzzle)
        let visibleClues = finished ? ladder : Array(ladder.prefix(min(guesses.count + 1, 6)))

        // The answer is serialized ONLY once the run is over.
        let answer = finished
            ? GameAnswerDTO(imdbID: puzzle.imdbID, title: puzzle.title, year: puzzle.year, poster: puzzle.posterURL)
            : nil

        let (streak, stats) = try await streakAndStats(for: user.requireID(), puzzleDate: puzzle.date, on: db)

        return GameStateDTO(
            date: puzzle.date,
            number: puzzle.number,
            status: status,
            attemptsLeft: max(0, Self.guessCap - guesses.count),
            guesses: guesses.map {
                GameGuessDTO(
                    imdbID: $0.imdbID, title: $0.title, correct: $0.correct,
                    score: $0.score, band: $0.band, facets: $0.facets, poster: $0.poster
                )
            },
            clues: visibleClues,
            answer: answer,
            guessCap: Self.guessCap,
            streak: streak,
            stats: stats
        )
    }

    /// Streak + lifetime stats from the user's results, bounded to the most
    /// recent 400 days so the query can never grow unbounded.
    private static func streakAndStats(for userID: UUID, puzzleDate: String, on db: any Database) async throws -> (Int, GameStatsDTO) {
        let results = try await GameResult.query(on: db)
            .filter(\.$user.$id == userID)
            .sort(\.$puzzleDate, .descending)
            .limit(400)
            .all()

        let finished = results.filter { $0.status == "won" || $0.status == "lost" }
        let wonResults = finished.filter { $0.status == "won" }

        // Six buckets of guess counts: 1–3, 4–7, 8–12, 13–20, 21–35, 36+.
        var distribution = [Int](repeating: 0, count: 6)
        for result in wonResults where result.attempts >= 1 {
            let bucket: Int
            switch result.attempts {
            case ...3: bucket = 0
            case ...7: bucket = 1
            case ...12: bucket = 2
            case ...20: bucket = 3
            case ...35: bucket = 4
            default: bucket = 5
            }
            distribution[bucket] += 1
        }

        let wonDates = Set(wonResults.map(\.puzzleDate))

        // Current streak: consecutive won days ending at this puzzle's date,
        // or at the day before when today isn't (yet) won.
        var streak = 0
        var cursor: String? = wonDates.contains(puzzleDate) ? puzzleDate : previousDay(puzzleDate)
        while let day = cursor, wonDates.contains(day) {
            streak += 1
            cursor = previousDay(day)
        }

        // Max streak: longest run of consecutive won days in the window.
        var maxStreak = 0
        var run = 0
        var previous: String?
        for day in wonDates.sorted() {
            if let previous, previousDay(day) == previous {
                run += 1
            } else {
                run = 1
            }
            maxStreak = max(maxStreak, run)
            previous = day
        }

        let stats = GameStatsDTO(
            played: finished.count,
            won: wonResults.count,
            maxStreak: maxStreak,
            distribution: distribution
        )
        return (streak, stats)
    }

    // MARK: - Text normalization & redaction

    /// Case-insensitive, diacritic-insensitive, punctuation-stripped form used
    /// for guess matching ("Amélie!" == "amelie").
    static func normalizeTitle(_ raw: String) -> String {
        let folded = raw.lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let words = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.joined(separator: " ")
    }

    /// Short, common words that happen to appear in titles ("The Matrix",
    /// "No Country for Old Men") but would shred the plot if block-redacted.
    /// The full title PHRASE is still always redacted.
    private static let redactionStopwords: Set<String> = ["the", "and", "for", "with", "from", "into"]

    /// Redacts the full title phrase, each title word (≥3 chars, word-boundary,
    /// case-insensitive), and every cast/director name word (≥2 chars) → "▇▇▇".
    static func redactPlot(_ plot: String, titles: [String], names: [String]) -> String {
        var out = plot
        // Full title phrases first (handles punctuated titles robustly).
        for title in titles {
            if let pattern = phrasePattern(for: title) {
                out = replacing(pattern: pattern, in: out)
            }
        }
        var words = Set<String>()
        for title in titles {
            for word in tokenize(title) where word.count >= 3 && !redactionStopwords.contains(word) {
                words.insert(word)
            }
        }
        for name in names {
            for word in tokenize(name) where word.count >= 2 {
                words.insert(word)
            }
        }
        for word in words {
            out = replacing(pattern: "\\b\(NSRegularExpression.escapedPattern(for: word))\\b", in: out)
        }
        return out
    }

    /// Scrubs title words (≥3 chars) out of a name string — used on the cast
    /// and director clues so a name overlapping the title can't leak it.
    static func redactTitleWords(in name: String, titles: [String]) -> String {
        var out = name
        for title in titles {
            for word in tokenize(title) where word.count >= 3 && !redactionStopwords.contains(word) {
                out = replacing(pattern: "\\b\(NSRegularExpression.escapedPattern(for: word))\\b", in: out)
            }
        }
        return out
    }

    private static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    /// Word-boundary phrase pattern for a title, tolerant of its punctuation:
    /// "Monsters, Inc." → `\bmonsters\W+inc\b`.
    private static func phrasePattern(for title: String) -> String? {
        let words = tokenize(title)
        guard !words.isEmpty else { return nil }
        let escaped = words.map { NSRegularExpression.escapedPattern(for: $0) }
        return "\\b" + escaped.joined(separator: "\\W+") + "\\b"
    }

    private static func replacing(pattern: String, in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "▇▇▇")
    }
}
