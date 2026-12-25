import Foundation

/// Hot & Cold closeness scoring for The Daily Buff: how "warm" a guessed
/// movie is relative to the secret answer, 0–100, from metadata only —
/// deterministic, free, and identical for every player.
///
/// Weights (sum 100): genre 28 · era 16 · director 16 · cast 20 · story 14 ·
/// format 6. Facet chips describe the RELATION only (counts, year gaps) and
/// never name the answer's people — names would act as bonus clues.
enum HeatScore {
    struct Answer {
        let genres: Set<String>
        let year: Int?
        let directors: Set<String>
        let actors: Set<String>
        let plotWords: Set<String>

        init(genres: String?, year: String?, director: String?, actors: String?, plot: String?) {
            self.genres = HeatScore.nameSet(genres, separators: ["·", ","])
            self.year = HeatScore.leadingYear(year)
            self.directors = HeatScore.nameSet(director, separators: [","])
            self.actors = HeatScore.nameSet(actors, separators: [","])
            self.plotWords = HeatScore.contentWords(plot)
        }
    }

    struct Guess {
        let genres: Set<String>
        let year: Int?
        let directors: Set<String>
        let actors: Set<String>
        let plotWords: Set<String>
        let isMovie: Bool

        init(detail: OMDBMovieDetail) {
            self.genres = HeatScore.nameSet(detail.genre, separators: [","])
            self.year = HeatScore.leadingYear(detail.year)
            self.directors = HeatScore.nameSet(detail.director, separators: [","])
            self.actors = HeatScore.nameSet(detail.actors, separators: [","])
            self.plotWords = HeatScore.contentWords(detail.plot)
            self.isMovie = (detail.type ?? "movie").lowercased() != "series"
        }
    }

    /// Scores a (non-exact) guess against the answer.
    static func evaluate(guess: Guess, answer: Answer) -> (score: Int, band: String, facets: [GameFacetDTO]) {
        var score = 0.0
        var facets: [GameFacetDTO] = []

        // Genre — Jaccard overlap.
        let sharedGenres = guess.genres.intersection(answer.genres)
        let genreUnion = guess.genres.union(answer.genres)
        let genreJaccard = genreUnion.isEmpty ? 0 : Double(sharedGenres.count) / Double(genreUnion.count)
        score += genreJaccard * 28
        facets.append(GameFacetDTO(
            label: "Genre",
            match: genreJaccard >= 0.65 ? "full" : (sharedGenres.isEmpty ? "none" : "partial"),
            detail: sharedGenres.isEmpty
                ? nil
                : sharedGenres.map(\.capitalized).sorted().joined(separator: ", ")
        ))

        // Era — linear falloff to zero at 25 years apart.
        if let guessYear = guess.year, let answerYear = answer.year {
            let gap = abs(guessYear - answerYear)
            score += max(0, 1 - Double(gap) / 25) * 16
            let detail: String
            switch gap {
            case 0: detail = "Same year!"
            case 1: detail = "1 year off"
            case ..<25: detail = "\(gap) years off"
            default: detail = "25+ years off"
            }
            facets.append(GameFacetDTO(
                label: "Era",
                match: gap <= 2 ? "full" : (gap <= 10 ? "partial" : "none"),
                detail: detail
            ))
        } else {
            facets.append(GameFacetDTO(label: "Era", match: "none", detail: nil))
        }

        // Director — any overlap. Count only, never the name.
        let sharedDirectors = guess.directors.intersection(answer.directors)
        if !sharedDirectors.isEmpty { score += 16 }
        facets.append(GameFacetDTO(
            label: "Director",
            match: sharedDirectors.isEmpty ? "none" : "full",
            detail: sharedDirectors.isEmpty ? nil : "Same director"
        ))

        // Cast — OMDB lists the top ~4; two shared stars is a near-lock.
        let sharedActors = guess.actors.intersection(answer.actors)
        score += Double(min(sharedActors.count, 2)) * 10
        facets.append(GameFacetDTO(
            label: "Cast",
            match: sharedActors.count >= 2 ? "full" : (sharedActors.isEmpty ? "none" : "partial"),
            detail: sharedActors.isEmpty
                ? nil
                : (sharedActors.count == 1 ? "1 shared star" : "\(sharedActors.count) shared stars")
        ))

        // Story — keyword overlap between the short plots.
        let sharedWords = guess.plotWords.intersection(answer.plotWords)
        let smaller = max(1, min(guess.plotWords.count, answer.plotWords.count))
        let storyRatio = answer.plotWords.isEmpty || guess.plotWords.isEmpty
            ? 0
            : Double(sharedWords.count) / Double(smaller)
        score += min(1, storyRatio * 2) * 14
        facets.append(GameFacetDTO(
            label: "Story",
            match: storyRatio >= 0.34 ? "full" : (storyRatio >= 0.12 ? "partial" : "none"),
            detail: nil
        ))

        // Format — the answer pool is movies; a series guess runs colder.
        if guess.isMovie { score += 6 }

        let total = max(0, min(99, Int(score.rounded())))
        return (total, band(for: total), facets)
    }

    /// Temperature band for a 0–100 score.
    static func band(for score: Int) -> String {
        switch score {
        case 100...: return "Bullseye"
        case 75...: return "Scorching"
        case 55...: return "Hot"
        case 35...: return "Warm"
        case 15...: return "Cold"
        default: return "Freezing"
        }
    }

    // MARK: - Normalization

    private static func nameSet(_ raw: String?, separators: [Character]) -> Set<String> {
        guard let raw, !raw.isEmpty, raw != "N/A" else { return [] }
        var parts = [raw]
        for separator in separators {
            parts = parts.flatMap { $0.split(separator: separator).map(String.init) }
        }
        return Set(
            parts
                .map { normalize($0) }
                .filter { !$0.isEmpty }
        )
    }

    private static func leadingYear(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        return Int(raw.prefix(4))
    }

    private static let stopwords: Set<String> = [
        "with", "that", "this", "from", "into", "their", "them", "they", "when",
        "where", "while", "after", "before", "about", "must", "young", "life",
        "story", "world", "finds", "himself", "herself", "becomes", "against",
        "between", "through", "which", "will", "have", "been", "being", "only",
        "more", "most", "other", "some", "than", "then", "over", "down", "back",
    ]

    /// Distinctive plot words: ≥4 letters, lowercased, minus generic stopwords.
    private static func contentWords(_ raw: String?) -> Set<String> {
        guard let raw, !raw.isEmpty, raw != "N/A" else { return [] }
        let tokens = raw.lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter })
            .map(String.init)
        return Set(tokens.filter { $0.count >= 4 && !stopwords.contains($0) })
    }

    private static func normalize(_ raw: String) -> String {
        raw.lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
