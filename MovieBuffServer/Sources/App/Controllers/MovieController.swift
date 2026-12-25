import Vapor
import Fluent

struct MovieController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let protected = routes.grouped(UserToken.authenticator(), User.guardMiddleware())

        // Free tier: browsing, searching, and viewing details are always available
        // to any signed-in user (even without a subscription).
        let movies = protected.grouped("movies")
        movies.get("search", use: search)
        movies.get("browse", use: browse)
        movies.get("feed", use: feed)
        movies.get("categories", use: categories)
        movies.get(":imdbID", use: detail)
        movies.get(":imdbID", "credits", use: credits)

        // Free: saved-list read/write — keeping your own watchlist is part of
        // the core identity tier, available to every signed-in user.
        let myMovies = protected.grouped("me", "movies")
        myMovies.get(use: list)
        myMovies.post(use: save)
        myMovies.post("batch", use: saveBatch)
        myMovies.delete(":imdbID", use: unsave)

        // Premium: resolve movie/TV titles to real OMDB entries. Titles are
        // extracted on-device (Foundation Models) by the Share Extension; the
        // server only matches them against OMDB for imdbIDs + posters.
        let premium = protected.grouped(PremiumMiddleware())
        premium.grouped(RateLimitMiddleware(limit: 20, window: 60, scope: "resolve"))
            .post("movies", "resolve", use: resolve)

        // Premium: identify a movie/TV show from a video still or screenshot via
        // a vision model (billed per call upstream — keep the budget tight; the
        // window stays under RateLimitStore.maxEntryAge so pruning can't reset it).
        premium.grouped(RateLimitMiddleware(limit: 5, window: 300, scope: "identify"))
            .on(.POST, "movies", "identify", body: .collect(maxSize: "4mb"), use: identifyImage)

        // Free: "watched" list — tracks titles the user has already seen.
        // Independent of the saved list, so a movie can be in both.
        let watched = protected.grouped("me", "watched")
        watched.get(use: listWatched)
        watched.post(use: markWatched)
        watched.delete(":imdbID", use: unmarkWatched)
    }

    @Sendable
    func search(req: Request) async throws -> OMDBSearchResponse {
        guard let query = req.query[String.self, at: "q"], !query.isEmpty else {
            throw Abort(.badRequest, reason: "Missing query parameter `q`")
        }
        let page = req.query[Int.self, at: "page"] ?? 1
        let service = try OMDBService.make(for: req)
        return try await service.search(query: query, page: page)
    }

    @Sendable
    func browse(req: Request) async throws -> OMDBSearchResponse {
        let page = max(req.query[Int.self, at: "page"] ?? 1, 1)
        let category = req.query[String.self, at: "category"]
        return try await Self.browseMovies(category: category, page: page, req: req)
    }

    // MARK: - Feed

    /// Personalized Browse feed: a list of titled sections (carousels). Reuses the
    /// existing personalization pipeline and adds anonymous friend activity.
    @Sendable
    func feed(req: Request) async throws -> FeedResponse {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let watchmode = try WatchModeService.make(for: req)
        let omdb = try OMDBService.make(for: req)

        var sections: [FeedSectionDTO] = []

        // 1. Recommended for you — personalized blend.
        if let rec = try? await Self.smartPopular(page: 1, req: req), !rec.results.isEmpty {
            sections.append(FeedSectionDTO(
                id: "recommended",
                title: "Recommended for you",
                kind: "carousel",
                items: rec.results.prefix(15).map {
                    FeedItemDTO(imdbID: $0.imdbID, title: $0.title, year: $0.year, poster: $0.poster)
                }
            ))
        }

        // 2. Popular now — WatchMode global popular.
        if let popular = try? await WatchModeCache.shared.popularTitles(page: 1, using: watchmode) {
            let ids = Array(popular.titles.compactMap(\.imdbID).prefix(20))
            let items = await Self.hydrate(ids: ids, omdb: omdb, limit: 15)
            if !items.isEmpty {
                sections.append(FeedSectionDTO(id: "popular", title: "Popular now", kind: "carousel", items: items))
            }
        }

        // 3. From genres you like — top saved genres (up to 2 carousels).
        let genreIDs = await Self.topGenreIDs(userID: userID, watchmode: watchmode, omdb: omdb, on: req)
        let allGenres = (try? await WatchModeCache.shared.genres(using: watchmode)) ?? []
        for genreID in genreIDs.prefix(2) {
            guard let list = try? await WatchModeCache.shared.listTitles(genreID: genreID, page: 1, using: watchmode) else { continue }
            let ids = Array(list.titles.compactMap(\.imdbID).prefix(20))
            let items = await Self.hydrate(ids: ids, omdb: omdb, limit: 15)
            guard !items.isEmpty else { continue }
            let name = allGenres.first(where: { $0.id == genreID })?.name ?? "your taste"
            sections.append(FeedSectionDTO(id: "genre-\(genreID)", title: "Because you like \(name)", kind: "carousel", items: items))
        }

        // 4. Among your friends — anonymous saved/watched counts (privacy-aware).
        if let friends = try? await Self.friendsActivity(userID: userID, omdb: omdb, on: req), !friends.items.isEmpty {
            sections.append(friends)
        }

        return FeedResponse(sections: sections)
    }

    /// Hydrates imdbIDs into feed items via the shared OMDB detail cache, in order.
    private static func hydrate(ids: [String], omdb: OMDBService, limit: Int) async -> [FeedItemDTO] {
        var out: [FeedItemDTO] = []
        for id in ids {
            if out.count >= limit { break }
            if let d = try? await OMDBDetailCache.shared.detail(for: id, using: omdb) {
                out.append(FeedItemDTO(imdbID: d.imdbID, title: d.title, year: d.year, poster: d.poster))
            }
        }
        return out
    }

    /// "Among your friends": for the caller's accepted friends, tally how many have
    /// each title saved (only friends whose Saved-list visibility isn't "private")
    /// and watched (all friends — watched has no visibility setting). Excludes titles
    /// the caller already saved/watched. Returns counts only — never names or IDs.
    private static func friendsActivity(userID: User.IDValue, omdb: OMDBService, on req: Request) async throws -> FeedSectionDTO {
        let db = req.db
        let friendships = try await Friendship.query(on: db)
            .filter(\.$status == .accepted)
            .group(.or) { or in
                or.filter(\.$requester.$id == userID)
                or.filter(\.$addressee.$id == userID)
            }
            .all()
        let friendIDs = friendships.map { $0.$requester.id == userID ? $0.$addressee.id : $0.$requester.id }
        guard !friendIDs.isEmpty else {
            return FeedSectionDTO(id: "friends", title: "Among your friends", kind: "friends", items: [])
        }

        // Friends whose saved list may be counted (visibility isn't "private").
        let friends = try await User.query(on: db).filter(\.$id ~~ friendIDs).all()
        let savedEligibleIDs = try friends
            .filter { $0.savedVisibility != "private" }
            .map { try $0.requireID() }

        // Exclude what the caller already has (feed is for discovery).
        let mySaved = Set(try await SavedMovie.query(on: db).filter(\.$user.$id == userID).all().map(\.imdbID))
        let myWatched = Set(try await WatchedMovie.query(on: db).filter(\.$user.$id == userID).all().map(\.imdbID))
        let mine = mySaved.union(myWatched)

        // Count distinct friends per title.
        var savedByTitle: [String: Set<UUID>] = [:]
        if !savedEligibleIDs.isEmpty {
            for row in try await SavedMovie.query(on: db).filter(\.$user.$id ~~ savedEligibleIDs).all() {
                savedByTitle[row.imdbID, default: []].insert(row.$user.id)
            }
        }
        var watchedByTitle: [String: Set<UUID>] = [:]
        for row in try await WatchedMovie.query(on: db).filter(\.$user.$id ~~ friendIDs).all() {
            watchedByTitle[row.imdbID, default: []].insert(row.$user.id)
        }

        var combined: [String: (saved: Int, watched: Int)] = [:]
        for (id, set) in savedByTitle { combined[id, default: (0, 0)].saved = set.count }
        for (id, set) in watchedByTitle { combined[id, default: (0, 0)].watched = set.count }

        let ranked = combined
            .filter { !mine.contains($0.key) }
            .sorted { ($0.value.saved + $0.value.watched) > ($1.value.saved + $1.value.watched) }
            .prefix(15)

        // Real faces are strictly opt-in (show_activity_faces) and capped at two
        // per title; everyone else stays an anonymous count. Avatars over 300KB
        // are skipped so a feed response can't balloon.
        let optedInFaces: [UUID: String] = friends.reduce(into: [:]) { out, friend in
            guard friend.showActivityFaces == true,
                  let id = friend.id,
                  let data = friend.avatarData, !data.isEmpty, data.count <= 300_000
            else { return }
            out[id] = data.base64EncodedString()
        }

        var items: [FeedItemDTO] = []
        for (imdbID, counts) in ranked {
            guard let d = try? await OMDBDetailCache.shared.detail(for: imdbID, using: omdb) else { continue }
            // Savers first (stronger signal), then watchers, deduped.
            var faceIDs: [UUID] = []
            for id in (savedByTitle[imdbID] ?? []).sorted(by: { $0.uuidString < $1.uuidString })
            where optedInFaces[id] != nil {
                faceIDs.append(id)
            }
            for id in (watchedByTitle[imdbID] ?? []).sorted(by: { $0.uuidString < $1.uuidString })
            where optedInFaces[id] != nil && !faceIDs.contains(id) {
                faceIDs.append(id)
            }
            let faces = faceIDs.prefix(2).compactMap { optedInFaces[$0] }
            items.append(FeedItemDTO(
                imdbID: d.imdbID,
                title: d.title,
                year: d.year,
                poster: d.poster,
                friendsSaved: counts.saved > 0 ? counts.saved : nil,
                friendsWatched: counts.watched > 0 ? counts.watched : nil,
                friendFaces: faces.isEmpty ? nil : Array(faces)
            ))
        }
        return FeedSectionDTO(id: "friends", title: "Among your friends", kind: "friends", items: items)
    }

    /// Shared browse pipeline used by both `/movies/browse` and `WatchPartyController`.
    /// Tries WatchMode genre match first; falls back to OMDB text search.
    /// When called without a category, produces a personalized+shuffled "smart popular" feed.
    static func browseMovies(category: String?, page: Int, req: Request) async throws -> OMDBSearchResponse {
        if let category, !category.isEmpty {
            do {
                if let genreID = try await resolveGenreID(named: category, req: req) {
                    do {
                        return try await browseByGenre(genreID: genreID, page: page, req: req)
                    } catch {
                        req.logger.error("Browse: WatchMode list-titles failed for genre \(genreID), falling back to text search: \(String(reflecting: error))")
                    }
                } else {
                    req.logger.warning("Browse: category '\(category)' did NOT match any WatchMode genre — falling back to text search")
                }
            } catch {
                req.logger.error("Browse: WatchMode genre lookup failed, falling back to text search: \(String(reflecting: error))")
            }
            return try await browseByTextSearch(category: category, page: page, req: req)
        }
        return try await smartPopular(page: page, req: req)
    }

    /// Personalized popular feed. Blends the current user's top-3 saved genres with WatchMode's
    /// global popular list. Page 1 is shuffled for variety across sessions; deeper pages keep the
    /// natural popularity ordering so pagination remains stable during a single scroll.
    private static func smartPopular(page: Int, req: Request) async throws -> OMDBSearchResponse {
        let watchmode = try WatchModeService.make(for: req)
        let omdb = try OMDBService.make(for: req)
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()

        let personalGenreIDs = await topGenreIDs(userID: userID, watchmode: watchmode, omdb: omdb, on: req)

        var pool: [String] = []
        for genreID in personalGenreIDs.prefix(3) {
            if let list = try? await WatchModeCache.shared.listTitles(genreID: genreID, page: page, using: watchmode) {
                pool.append(contentsOf: list.titles.compactMap(\.imdbID))
            }
        }
        if let popular = try? await WatchModeCache.shared.popularTitles(page: page, using: watchmode) {
            pool.append(contentsOf: popular.titles.compactMap(\.imdbID))
        }

        var seen = Set<String>()
        let candidates = pool.filter { seen.insert($0).inserted }.prefix(60)

        var results: [OMDBSearchResult] = []
        for id in candidates {
            if results.count >= 30 { break }
            if let detail = try? await OMDBDetailCache.shared.detail(for: id, using: omdb) {
                results.append(OMDBSearchResult(
                    imdbID: detail.imdbID,
                    title: detail.title,
                    year: detail.year,
                    type: "movie",
                    poster: detail.poster
                ))
            }
        }

        // Shuffle page 1 for freshness across app opens / logins.
        // Leave subsequent pages in natural popularity order to keep pagination consistent.
        if page == 1 {
            results.shuffle()
        }

        req.logger.info("Smart popular — page=\(page), personalGenres=\(personalGenreIDs.count), returned=\(results.count)")
        return OMDBSearchResponse(results: results, totalResults: String(results.count))
    }

    /// Compute this user's most-saved genres, mapped to WatchMode genre IDs (top 3).
    /// Returns [] if the user has no saved movies or no genre resolves cleanly.
    private static func topGenreIDs(
        userID: User.IDValue,
        watchmode: WatchModeService,
        omdb: OMDBService,
        on req: Request
    ) async -> [Int] {
        let saved = (try? await SavedMovie.query(on: req.db)
            .filter(\.$user.$id == userID)
            .all()) ?? []
        guard !saved.isEmpty else { return [] }

        var counts: [String: Int] = [:]
        for movie in saved {
            guard let detail = try? await OMDBDetailCache.shared.detail(for: movie.imdbID, using: omdb) else { continue }
            let names = (detail.genre ?? "")
                .components(separatedBy: ", ")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for name in names {
                counts[name.lowercased(), default: 0] += 1
            }
        }
        guard !counts.isEmpty else { return [] }

        let ranked = counts.sorted { $0.value > $1.value }.map(\.key)
        let allGenres = (try? await WatchModeCache.shared.genres(using: watchmode)) ?? []
        var ids: [Int] = []
        for name in ranked {
            if let match = allGenres.first(where: { $0.name.lowercased() == name }) {
                ids.append(match.id)
            }
            if ids.count >= 3 { break }
        }
        return ids
    }

    static func resolveGenreID(named name: String, req: Request) async throws -> Int? {
        let service = try WatchModeService.make(for: req)
        let genres = try await WatchModeCache.shared.genres(using: service)
        req.logger.info("Browse: WatchMode catalog has \(genres.count) genres: \(genres.map(\.name).joined(separator: ", "))")
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let match = genres.first { $0.name.lowercased() == target }
        if match == nil {
            req.logger.warning("Browse: no exact match for '\(name)' among WatchMode genres")
        }
        return match?.id
    }

    private static func browseByGenre(genreID: Int, page: Int, req: Request) async throws -> OMDBSearchResponse {
        let watchmode = try WatchModeService.make(for: req)
        let list = try await WatchModeCache.shared.listTitles(genreID: genreID, page: page, using: watchmode)

        // Take up to 30 titles that have an IMDb ID, in the order WatchMode returned them.
        let imdbIDs = list.titles.compactMap(\.imdbID).prefix(30)

        let omdbService = try OMDBService.make(for: req)
        let results: [OMDBSearchResult] = await withTaskGroup(of: (Int, OMDBSearchResult?).self) { group in
            for (index, id) in imdbIDs.enumerated() {
                group.addTask {
                    do {
                        let detail = try await OMDBDetailCache.shared.detail(for: id, using: omdbService)
                        return (index, OMDBSearchResult(
                            imdbID: detail.imdbID,
                            title: detail.title,
                            year: detail.year,
                            type: "movie",
                            poster: detail.poster
                        ))
                    } catch {
                        req.logger.warning("OMDB detail failed for \(id) during browse: \(error)")
                        return (index, nil)
                    }
                }
            }
            var indexed: [(Int, OMDBSearchResult)] = []
            for await (index, result) in group {
                if let result { indexed.append((index, result)) }
            }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }

        let total = list.totalPages.map { String($0 * 30) }
        return OMDBSearchResponse(results: results, totalResults: total)
    }

    private static func browseByTextSearch(category: String?, page: Int, req: Request) async throws -> OMDBSearchResponse {
        let searchTerm = BrowseCategories.searchTerm(for: category)
        let service = try OMDBService.make(for: req)

        // OMDB returns 10 results per page. Fetch 3 pages to get up to 30 items per client page.
        let startPage = (page - 1) * 3 + 1
        var combined: [OMDBSearchResult] = []
        var totalResults: String?

        for omdbPage in startPage..<(startPage + 3) {
            do {
                let response = try await service.search(query: searchTerm, page: omdbPage)
                combined.append(contentsOf: response.results)
                if totalResults == nil { totalResults = response.totalResults }
            } catch {
                break
            }
        }

        combined.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return OMDBSearchResponse(results: combined, totalResults: totalResults)
    }

    @Sendable
    func categories(req: Request) async throws -> [String] {
        // Curated set, in a deliberate order. Every entry maps to a known, result-rich
        // search term via `BrowseCategories.searchTerm`. We used to return WatchMode's
        // full genre list, but many of those ("Adult", "News", "Talk Show",
        // "Action & Adventure") produced empty or irrelevant results.
        BrowseCategories.all
    }

    @Sendable
    func detail(req: Request) async throws -> MovieDetailResponse {
        guard let imdbID = req.parameters.get("imdbID"), !imdbID.isEmpty else {
            throw Abort(.badRequest, reason: "Missing imdbID")
        }
        _ = try req.auth.require(User.self)
        let omdbService = try OMDBService.make(for: req)

        async let omdb = omdbService.detail(imdbID: imdbID)
        // Trailers are free for everyone (identity + discovery tier).
        async let watchmode = Self.fetchWatchMode(imdbID: imdbID, includeTrailer: true, req: req)

        let detail = try await omdb
        let (streaming, genres, trailerKey) = await watchmode
        return MovieDetailResponse(
            from: detail,
            streaming: streaming,
            genres: genres,
            trailerYouTubeKey: trailerKey
        )
    }

    /// Full cast (top-billed) + directors for a movie, resolved via TMDb. Free to view.
    @Sendable
    func credits(req: Request) async throws -> MovieCreditsDTO {
        guard let imdbID = req.parameters.get("imdbID"), !imdbID.isEmpty else {
            throw Abort(.badRequest, reason: "Missing imdbID")
        }
        let service = try TMDbService.make(for: req)
        guard let found = try await service.findByIMDb(imdbID: imdbID) else {
            return MovieCreditsDTO(cast: [], directors: [])
        }
        let credits = try await service.credits(tmdbID: found.id, mediaType: found.mediaType)

        func profile(_ path: String?) -> String? {
            path.map { "https://image.tmdb.org/t/p/w185\($0)" }
        }

        let cast = credits.cast
            .sorted { ($0.order ?? Int.max) < ($1.order ?? Int.max) }
            .prefix(20)
            .map {
                CreditPersonDTO(tmdbID: $0.id, name: $0.name, role: $0.character, profileURL: profile($0.profilePath))
            }

        // Movies list a Director; TV shows don't, so fall back to top creators/EPs.
        let directorJobs: Set<String> = ["Director", "Creator", "Executive Producer"]
        var seenDirectors = Set<Int>()
        let directors = credits.crew
            .filter { directorJobs.contains($0.job ?? "") }
            .filter { seenDirectors.insert($0.id).inserted }
            .prefix(4)
            .map {
                CreditPersonDTO(tmdbID: $0.id, name: $0.name, role: $0.job, profileURL: profile($0.profilePath))
            }

        return MovieCreditsDTO(cast: Array(cast), directors: Array(directors))
    }

    private static func fetchWatchMode(imdbID: String, includeTrailer: Bool, req: Request) async -> (streaming: [StreamingOption], genres: [String], trailerKey: String?) {
        do {
            let service = try WatchModeService.make(for: req)
            let data = try await WatchModeCache.shared.titleData(for: imdbID, using: service)
            req.logger.info("WatchMode returned \(data.sources.count) sources, \(data.details.genreNames?.count ?? 0) genres for \(imdbID)")

            let options = data.sources.compactMap(StreamingOption.init)
            var seen = Set<String>()
            var deduped: [StreamingOption] = []
            for option in options {
                let key = "\(option.name)|\(option.type)"
                if seen.insert(key).inserted { deduped.append(option) }
            }

            let genres = data.details.genreNames ?? []
            // Trailer lookup is a paid TMDb call; only make it for premium users.
            let trailerKey = includeTrailer
                ? await Self.resolveTrailerKey(imdbID: imdbID, details: data.details, req: req)
                : nil
            req.logger.info("WatchMode: \(deduped.count) deduped options for \(imdbID), trailer=\(trailerKey ?? "none")")
            return (deduped, genres, trailerKey)
        } catch {
            req.logger.error("WatchMode fetch failed for \(imdbID): \(String(reflecting: error))")
            return ([], [], nil)
        }
    }

    /// Resolves the trailer for a title, prioritizing correctness over availability.
    ///
    /// The authoritative source is TMDb's `/find` by IMDb id: it maps the exact title,
    /// so the trailer always matches. WatchMode's own `tmdbID`/`trailer` fields are only
    /// used as a last resort — they're sometimes mismapped for obscure/new titles, which
    /// is what produced unrelated trailers (e.g. a different film's video). When TMDb
    /// *knows* the title we trust only TMDb and return `nil` rather than risk a wrong one.
    private static func resolveTrailerKey(imdbID: String, details: WatchModeDetails, req: Request) async -> String? {
        if let tmdb = try? TMDbService.make(for: req) {
            do {
                if let found = try await tmdb.findByIMDb(imdbID: imdbID) {
                    // Title is in TMDb → trust only TMDb so we never serve a mismapped trailer.
                    return try await TMDbTrailerCache.shared.embeddableTrailerKey(
                        for: found.id, mediaType: found.mediaType, using: tmdb, client: req.client
                    )
                }
            } catch {
                req.logger.warning("TMDb trailer lookup via IMDb find failed for \(imdbID): \(error)")
            }

            // TMDb doesn't know this title — best-effort fall back to WatchMode's mapping.
            if let tmdbID = details.tmdbID {
                if let key = try? await TMDbTrailerCache.shared.embeddableTrailerKey(
                    for: tmdbID, using: tmdb, client: req.client
                ) {
                    return key
                }
            }
        }
        return details.trailer.flatMap(Self.youTubeKey(from:))
    }

    /// Extracts the YouTube video ID from any of the URL shapes WatchMode returns:
    ///   https://www.youtube.com/watch?v=ABC123
    ///   https://youtu.be/ABC123
    ///   https://www.youtube.com/embed/ABC123
    private static func youTubeKey(from urlString: String) -> String? {
        guard let components = URLComponents(string: urlString), let host = components.host else {
            return nil
        }
        if host.contains("youtu.be") {
            let key = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return key.isEmpty ? nil : key
        }
        if host.contains("youtube.com") {
            if let v = components.queryItems?.first(where: { $0.name == "v" })?.value, !v.isEmpty {
                return v
            }
            // /embed/<key> or /v/<key>
            let parts = components.path.split(separator: "/")
            if parts.count >= 2, ["embed", "v"].contains(String(parts[0])) {
                return String(parts[1])
            }
        }
        return nil
    }

    @Sendable
    func list(req: Request) async throws -> [SavedMovieDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let movies = try await SavedMovie.query(on: req.db)
            .filter(\.$user.$id == userID)
            .sort(\.$addedAt, .descending)
            .all()
        return try movies.map { try SavedMovieDTO($0) }
    }

    @Sendable
    func save(req: Request) async throws -> SavedMovieDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let body = try req.content.decode(SaveMovieRequest.self)

        let existing = try await SavedMovie.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$imdbID == body.imdbID)
            .first()
        if let existing {
            return try SavedMovieDTO(existing)
        }

        let movie = SavedMovie(
            userID: userID,
            imdbID: body.imdbID,
            title: body.title,
            year: body.year,
            posterURL: body.posterURL
        )
        do {
            try await movie.save(on: req.db)
        } catch where isConstraintViolation(error) {
            // Lost a race with a concurrent save of the same title — return the winner.
            if let winner = try await SavedMovie.query(on: req.db)
                .filter(\.$user.$id == userID)
                .filter(\.$imdbID == body.imdbID)
                .first() {
                return try SavedMovieDTO(winner)
            }
            throw error
        }
        return try SavedMovieDTO(movie)
    }

    /// Resolves movie/TV titles (extracted on-device from a shared post) against
    /// OMDB, returning real imdbIDs + posters the client can save directly.
    /// Titles that OMDB can't match are reported back in `unmatched`.
    @Sendable
    func resolve(req: Request) async throws -> ExtractMoviesResponse {
        _ = try req.auth.require(User.self)
        let body = try req.content.decode(ResolveTitlesRequest.self)

        // Treat the incoming titles as untrusted (a client could be tampered with):
        // trim, cap each title's length, drop blanks, and cap the count so a client
        // can't fan out expensive OMDB calls.
        let titles = body.titles
            .map { TitleInput(
                title: String($0.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)),
                year: $0.year
            ) }
            .filter { !$0.title.isEmpty }
            .prefix(15)
        guard !titles.isEmpty else {
            return ExtractMoviesResponse(matches: [], unmatched: [])
        }

        let omdb = try OMDBService.make(for: req)
        let resolved: [(Int, OMDBSearchResult?, String)] = await withTaskGroup(
            of: (Int, OMDBSearchResult?, String).self
        ) { group in
            for (index, title) in titles.enumerated() {
                group.addTask {
                    let match = try? await Self.resolveTitle(title, omdb: omdb)
                    return (index, match, title.title)
                }
            }
            var collected: [(Int, OMDBSearchResult?, String)] = []
            for await entry in group { collected.append(entry) }
            return collected.sorted { $0.0 < $1.0 }
        }

        var seen = Set<String>()
        var matches: [OMDBSearchResult] = []
        var unmatched: [String] = []
        for (_, match, title) in resolved {
            if let match {
                if seen.insert(match.imdbID).inserted { matches.append(match) }
            } else {
                unmatched.append(title)
            }
        }
        req.logger.info("Resolve: \(titles.count) titles → \(matches.count) matched, \(unmatched.count) unmatched")
        return ExtractMoviesResponse(matches: matches, unmatched: unmatched)
    }

    /// Identifies the movie/TV show in a shared video still or screenshot.
    /// A vision-capable Claude model proposes candidate titles, which are then
    /// resolved against OMDB exactly like `/movies/resolve`; each match keeps
    /// the model's confidence so the client can separate real identifications
    /// from guesses. Candidates OMDB can't match come back in `unmatched`.
    @Sendable
    func identifyImage(req: Request) async throws -> IdentifyImageResponse {
        _ = try req.auth.require(User.self)
        let body = try req.content.decode(IdentifyImageRequest.self)

        // `imagesBase64`, when present, is the complete ordered frame list
        // (several frames sampled across one clip); `imageBase64` alone is the
        // single-still form. Every frame is validated independently.
        let base64Frames = body.imagesBase64.map { Array($0.prefix(3)) } ?? [body.imageBase64]
        var frames: [ClaudeVisionService.Frame] = []
        var frameDatas: [Data] = []
        for base64 in base64Frames {
            guard let imageData = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters]),
                  !imageData.isEmpty else {
                throw Abort(.badRequest, reason: "That image couldn't be read. Try sharing the post again.")
            }
            guard imageData.count <= 3_000_000 else {
                throw Abort(.badRequest, reason: "That image is too large to analyze. Try sharing the post again.")
            }
            guard let mediaType = Self.imageMediaType(of: imageData) else {
                throw Abort(.badRequest, reason: "Only JPEG and PNG stills can be analyzed.")
            }
            frameDatas.append(imageData)
            frames.append(ClaudeVisionService.Frame(
                base64: imageData.base64EncodedString(),
                mediaType: mediaType
            ))
        }

        // Retries of the same post must give the same answer (and not re-bill
        // the vision model): identical frames + caption → the cached response.
        let caption = body.context.map { String($0.prefix(400)) }
        let cacheKey = IdentifyCache.key(frames: frameDatas, caption: caption)
        if let cached = await IdentifyCache.shared.response(for: cacheKey) {
            req.logger.info("Identify: cache hit")
            return cached
        }

        let vision = try ClaudeVisionService.make(for: req)
        let candidates = try await vision.identifyTitles(frames: frames, caption: caption)
        guard !candidates.isEmpty else {
            let empty = IdentifyImageResponse(matches: [], unmatched: [])
            await IdentifyCache.shared.store(empty, for: cacheKey)
            return empty
        }

        let omdb = try OMDBService.make(for: req)
        let resolved: [(Int, OMDBSearchResult?, String, String)] = await withTaskGroup(
            of: (Int, OMDBSearchResult?, String, String).self
        ) { group in
            for (index, candidate) in candidates.enumerated() {
                let input = TitleInput(
                    title: String(candidate.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)),
                    year: candidate.year.isEmpty ? nil : candidate.year
                )
                let confidence = candidate.confidence
                group.addTask {
                    let match = try? await Self.resolveTitle(input, omdb: omdb)
                    return (index, match, input.title, confidence)
                }
            }
            var collected: [(Int, OMDBSearchResult?, String, String)] = []
            for await entry in group { collected.append(entry) }
            // Preserve the model's most-likely-first ordering.
            return collected.sorted { $0.0 < $1.0 }
        }

        var seen = Set<String>()
        var matches: [IdentifiedMatchDTO] = []
        var unmatched: [String] = []
        for (_, match, title, confidence) in resolved {
            if let match {
                if seen.insert(match.imdbID).inserted {
                    matches.append(IdentifiedMatchDTO(movie: match, confidence: confidence))
                }
            } else if !title.isEmpty {
                unmatched.append(title)
            }
        }
        req.logger.info("Identify: \(candidates.count) candidates → \(matches.count) matched, \(unmatched.count) unmatched")
        let response = IdentifyImageResponse(matches: matches, unmatched: unmatched)
        await IdentifyCache.shared.store(response, for: cacheKey)
        return response
    }

    /// Sniffs the image type from magic bytes — the base64 payload comes from an
    /// untrusted client, so the declared type is never trusted.
    private static func imageMediaType(of data: Data) -> String? {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        return nil
    }

    /// Picks the best OMDB search hit for a title: prefer an exact
    /// case-insensitive title match (and matching year when we have one),
    /// falling back to OMDB's top result.
    private static func resolveTitle(
        _ input: TitleInput,
        omdb: OMDBService
    ) async throws -> OMDBSearchResult? {
        let response = try await omdb.search(query: input.title)
        guard !response.results.isEmpty else { return nil }

        let target = input.title.lowercased()
        let exactTitle = response.results.filter { $0.title.lowercased() == target }
        if let year = input.year, !year.isEmpty,
           let match = exactTitle.first(where: { $0.year?.hasPrefix(year) == true }) {
            return match
        }
        return exactTitle.first ?? response.results.first
    }

    /// Saves several movies in one call (Share Extension confirmation screen).
    /// Duplicates are returned as-is rather than re-inserted, matching `save`.
    @Sendable
    func saveBatch(req: Request) async throws -> [SavedMovieDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let body = try req.content.decode(BatchSaveRequest.self)

        var saved: [SavedMovieDTO] = []
        for item in body.movies.prefix(25) {
            if let existing = try await SavedMovie.query(on: req.db)
                .filter(\.$user.$id == userID)
                .filter(\.$imdbID == item.imdbID)
                .first() {
                saved.append(try SavedMovieDTO(existing))
                continue
            }
            let movie = SavedMovie(
                userID: userID,
                imdbID: item.imdbID,
                title: item.title,
                year: item.year,
                posterURL: item.posterURL
            )
            do {
                try await movie.save(on: req.db)
                saved.append(try SavedMovieDTO(movie))
            } catch where isConstraintViolation(error) {
                // Duplicate raced in (double-tapped confirm) — reuse the winner.
                if let winner = try await SavedMovie.query(on: req.db)
                    .filter(\.$user.$id == userID)
                    .filter(\.$imdbID == item.imdbID)
                    .first() {
                    saved.append(try SavedMovieDTO(winner))
                }
            }
        }
        return saved
    }

    @Sendable
    func unsave(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let imdbID = req.parameters.get("imdbID") else {
            throw Abort(.badRequest, reason: "Missing imdbID")
        }
        try await SavedMovie.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$imdbID == imdbID)
            .delete()
        return .noContent
    }

    // MARK: - Watched list

    @Sendable
    func listWatched(req: Request) async throws -> [WatchedMovieDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let movies = try await WatchedMovie.query(on: req.db)
            .filter(\.$user.$id == userID)
            .sort(\.$watchedAt, .descending)
            .all()
        return try movies.map { try WatchedMovieDTO($0) }
    }

    @Sendable
    func markWatched(req: Request) async throws -> WatchedMovieDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let body = try req.content.decode(SaveMovieRequest.self)

        let existing = try await WatchedMovie.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$imdbID == body.imdbID)
            .first()
        if let existing {
            return try WatchedMovieDTO(existing)
        }

        let movie = WatchedMovie(
            userID: userID,
            imdbID: body.imdbID,
            title: body.title,
            year: body.year,
            posterURL: body.posterURL
        )
        do {
            try await movie.save(on: req.db)
        } catch where isConstraintViolation(error) {
            // Lost a race with a concurrent mark of the same title — return the winner.
            if let winner = try await WatchedMovie.query(on: req.db)
                .filter(\.$user.$id == userID)
                .filter(\.$imdbID == body.imdbID)
                .first() {
                return try WatchedMovieDTO(winner)
            }
            throw error
        }
        return try WatchedMovieDTO(movie)
    }

    @Sendable
    func unmarkWatched(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let imdbID = req.parameters.get("imdbID") else {
            throw Abort(.badRequest, reason: "Missing imdbID")
        }
        try await WatchedMovie.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$imdbID == imdbID)
            .delete()
        return .noContent
    }
}
