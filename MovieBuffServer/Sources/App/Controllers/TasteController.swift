import Vapor
import Fluent

/// Taste-graph features built from data the app already collects:
/// - **Taste Match** — how compatible two users' movie taste is (friend profiles).
/// - **Wrapped** — a user's own year-in-review stats (profile card).
struct TasteController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let protected = routes.grouped(UserToken.authenticator(), User.guardMiddleware())
        let profile = protected.grouped("profile")
        profile.get(":userID", "taste-match", use: tasteMatch)
        profile.get("me", "wrapped", use: wrapped)
    }

    // MARK: - Taste match

    @Sendable
    func tasteMatch(req: Request) async throws -> TasteMatchDTO {
        let viewer = try req.auth.require(User.self)
        let viewerID = try viewer.requireID()
        guard let targetID = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }
        guard targetID != viewerID else {
            throw Abort(.badRequest, reason: "That's you!")
        }
        guard let target = try await User.find(targetID, on: req.db) else {
            throw Abort(.notFound)
        }
        if try await SafetyController.isBlockedBetween(viewerID, targetID, on: req.db) {
            throw Abort(.notFound)
        }
        let isFriend = try await FriendController.acceptedFriendshipExists(viewerID, targetID, on: req.db)
        guard target.isPublic || isFriend else {
            throw Abort(.forbidden, reason: "This profile is private")
        }

        let mine = try await library(of: viewerID, on: req.db)
        let theirs = try await library(of: targetID, on: req.db)

        // --- Component 1: library overlap (watched + saved), Dice coefficient.
        let common = Set(mine.titles.keys).intersection(theirs.titles.keys)
        var components: [(score: Double, weight: Double)] = []
        if !mine.titles.isEmpty && !theirs.titles.isEmpty {
            let dice = 2.0 * Double(common.count) / Double(mine.titles.count + theirs.titles.count)
            // sqrt lifts realistic overlaps (a few shared titles) out of the single digits.
            components.append((min(1.0, dice).squareRoot(), 0.5))
        }

        // --- Component 2: do they agree when they've rated the same trailer?
        let commonRated = Set(mine.ratings.keys).intersection(theirs.ratings.keys)
        if commonRated.count >= 3 {
            let agreements = commonRated.filter { mine.ratings[$0] == theirs.ratings[$0] }.count
            components.append((Double(agreements) / Double(commonRated.count), 0.25))
        }

        // --- Component 3: shared interest tags.
        let myInterests = Set(InterestTags.parse(viewer.interests).map { $0.lowercased() })
        let theirInterests = Set(InterestTags.parse(target.interests).map { $0.lowercased() })
        let sharedInterestKeys = myInterests.intersection(theirInterests)
        if !myInterests.isEmpty && !theirInterests.isEmpty {
            let union = myInterests.union(theirInterests)
            components.append((Double(sharedInterestKeys.count) / Double(union.count), 0.25))
        }

        let totalWeight = components.reduce(0) { $0 + $1.weight }
        let hasEnoughData = totalWeight > 0
        let blended = hasEnoughData
            ? components.reduce(0) { $0 + $1.score * $1.weight } / totalWeight
            : 0
        let score = hasEnoughData ? min(99, max(1, Int((blended * 100).rounded()))) : 0

        // "You both loved" — only titles the target lets this viewer see.
        var bothLoved: [TasteMatchTitleDTO] = []
        let canSeeTitles = ProfileVisibility.parse(target.savedVisibility)
            .allows(isSelf: false, isFriend: isFriend)
        if canSeeTitles {
            let bothUp = common.filter { mine.ratings[$0] == "up" && theirs.ratings[$0] == "up" }
            let ordered = Array(bothUp) + common.subtracting(bothUp).sorted()
            bothLoved = ordered.prefix(6).compactMap { id in
                guard let info = theirs.titles[id] ?? mine.titles[id] else { return nil }
                return TasteMatchTitleDTO(imdbID: id, title: info.title, poster: info.poster)
            }
        }

        // Pretty-case shared interests using the viewer's original casing.
        let sharedInterests = InterestTags.parse(viewer.interests)
            .filter { sharedInterestKeys.contains($0.lowercased()) }

        return TasteMatchDTO(
            score: score,
            hasEnoughData: hasEnoughData,
            sharedTitleCount: common.count,
            sharedInterests: sharedInterests,
            bothLoved: bothLoved
        )
    }

    private struct Library {
        /// imdbID → display info, from watched + saved lists combined.
        var titles: [String: (title: String, poster: String?)] = [:]
        /// imdbID → "up" | "down" trailer rating.
        var ratings: [String: String] = [:]
    }

    private func library(of userID: User.IDValue, on db: any Database) async throws -> Library {
        var lib = Library()
        let watched = try await WatchedMovie.query(on: db).filter(\.$user.$id == userID).all()
        for movie in watched {
            lib.titles[movie.imdbID] = (movie.title, movie.posterURL)
        }
        let saved = try await SavedMovie.query(on: db).filter(\.$user.$id == userID).all()
        for movie in saved where lib.titles[movie.imdbID] == nil {
            lib.titles[movie.imdbID] = (movie.title, movie.posterURL)
        }
        let ratings = try await ReelRating.query(on: db).filter(\.$user.$id == userID).all()
        for rating in ratings {
            lib.ratings[rating.imdbID] = rating.rating
        }
        return lib
    }

    // MARK: - Wrapped

    @Sendable
    func wrapped(req: Request) async throws -> WrappedDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let currentYear = calendar.component(.year, from: Date())
        let year = (try? req.query.get(Int.self, at: "year")) ?? currentYear
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else {
            throw Abort(.badRequest, reason: "Invalid year")
        }

        let watched = try await WatchedMovie.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$watchedAt >= start)
            .filter(\.$watchedAt < end)
            .sort(\.$watchedAt, .ascending)
            .all()

        let savedCount = try await SavedMovie.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$addedAt >= start)
            .filter(\.$addedAt < end)
            .count()

        let ratings = try await ReelRating.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$ratedAt >= start)
            .filter(\.$ratedAt < end)
            .all()
        let thumbsUp = ratings.filter { $0.rating == "up" }.count
        let thumbsDown = ratings.count - thumbsUp

        // Busiest month.
        var byMonth: [Int: Int] = [:]
        for movie in watched {
            if let date = movie.watchedAt {
                byMonth[calendar.component(.month, from: date), default: 0] += 1
            }
        }
        var busiestMonth: String? = nil
        var busiestMonthCount = 0
        if let (month, count) = byMonth.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) {
            busiestMonth = calendar.monthSymbols[month - 1]
            busiestMonthCount = count
        }

        let topGenre = await topGenre(watched: watched, ratings: ratings, on: req)

        let firstWatch = watched.first.map {
            WrappedTitleDTO(imdbID: $0.imdbID, title: $0.title, poster: $0.posterURL, date: $0.watchedAt)
        }
        let posterWall = watched
            .filter { $0.posterURL != nil }
            .suffix(6)
            .map { WrappedTitleDTO(imdbID: $0.imdbID, title: $0.title, poster: $0.posterURL, date: $0.watchedAt) }

        return WrappedDTO(
            year: year,
            totalWatched: watched.count,
            totalSaved: savedCount,
            thumbsUp: thumbsUp,
            thumbsDown: thumbsDown,
            busiestMonth: busiestMonth,
            busiestMonthCount: busiestMonthCount,
            topGenre: topGenre,
            firstWatch: firstWatch,
            posterWall: Array(posterWall)
        )
    }

    /// Most-frequent genre of the year. Trailer ratings already carry genres (free);
    /// otherwise fall back to cached OMDB details for the watched titles.
    private func topGenre(watched: [WatchedMovie], ratings: [ReelRating], on req: Request) async -> String? {
        var counts: [String: Int] = [:]
        for rating in ratings where rating.rating == "up" {
            for genre in rating.genres where !genre.isEmpty {
                counts[genre, default: 0] += 1
            }
        }
        if counts.isEmpty, let omdb = try? OMDBService.make(for: req) {
            let ids = watched.map(\.imdbID).suffix(25)
            await withTaskGroup(of: [String].self) { group in
                for id in ids {
                    group.addTask {
                        guard let detail = try? await OMDBDetailCache.shared.detail(for: id, using: omdb) else { return [] }
                        return (detail.genre ?? "")
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                    }
                }
                for await genres in group {
                    for genre in genres {
                        counts[genre, default: 0] += 1
                    }
                }
            }
        }
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }
}
