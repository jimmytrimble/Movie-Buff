import Vapor

struct TMDbService {
    let client: any Client
    let apiKey: String

    private static let baseURL = "https://api.themoviedb.org/3"

    init(client: any Client, apiKey: String) {
        self.client = client
        self.apiKey = apiKey
    }

    static func make(for req: Request) throws -> TMDbService {
        guard let key = Environment.get("TMDB_API_KEY"), !key.isEmpty else {
            throw Abort(.internalServerError, reason: "TMDB_API_KEY is not configured")
        }
        return TMDbService(client: req.client, apiKey: key)
    }

    // MARK: - People

    /// Free-text search for actors, directors, etc. Returns up to 20 matches per page.
    func searchPeople(query: String, page: Int = 1) async throws -> TMDbPersonSearchResponse {
        let uri = URI(string: "\(Self.baseURL)/search/person")
        let response = try await client.get(uri) { req in
            try req.query.encode([
                "api_key": apiKey,
                "query": query,
                "page": String(page),
                "include_adult": "false",
            ])
        }
        guard response.status == .ok else {
            throw Abort(.badGateway, reason: "TMDb search/person responded with \(response.status.code)")
        }
        return try response.content.decode(TMDbPersonSearchResponse.self)
    }

    /// A person's movie + TV credits combined into one call. Each item carries
    /// `mediaType` so callers can partition them.
    func combinedCredits(personID: Int) async throws -> TMDbCombinedCreditsResponse {
        let uri = URI(string: "\(Self.baseURL)/person/\(personID)/combined_credits")
        let response = try await client.get(uri) { req in
            try req.query.encode(["api_key": apiKey])
        }
        guard response.status == .ok else {
            throw Abort(.badGateway, reason: "TMDb combined_credits responded with \(response.status.code)")
        }
        return try response.content.decode(TMDbCombinedCreditsResponse.self)
    }

    /// Fetches external IDs for a movie or TV show. `mediaType` should be
    /// "movie" or "tv" — TMDb uses different paths for each.
    func externalIDs(tmdbID: Int, mediaType: String) async throws -> TMDbExternalIDs {
        let path = mediaType == "tv" ? "tv" : "movie"
        let uri = URI(string: "\(Self.baseURL)/\(path)/\(tmdbID)/external_ids")
        let response = try await client.get(uri) { req in
            try req.query.encode(["api_key": apiKey])
        }
        guard response.status == .ok else {
            throw Abort(.badGateway, reason: "TMDb external_ids responded with \(response.status.code)")
        }
        return try response.content.decode(TMDbExternalIDs.self)
    }

    // MARK: - Artwork

    /// A pool of backdrop image URLs for a community cover: the top search result's full
    /// image set plus other related results' backdrops, de-duplicated. The caller picks a
    /// random one per response so covers vary each load. (TMDb images are attributed in-app.)
    func backdropURLs(query: String, limit: Int = 12, size: String = "w780") async throws -> [String] {
        let searchURI = URI(string: "\(Self.baseURL)/search/multi")
        let searchResponse = try await client.get(searchURI) { req in
            try req.query.encode([
                "api_key": apiKey,
                "query": query,
                "include_adult": "false",
                "page": "1",
            ])
        }
        guard searchResponse.status == .ok else { return [] }
        let results = (try? searchResponse.content.decode(TMDbMultiSearchResponse.self))?.results ?? []

        // Start with every related result's backdrop (variety across titles)...
        var paths: [String] = results.compactMap { $0.backdropPath }

        // ...then add the top title's full backdrop set (variety of scenes).
        if let top = results.first(where: { $0.id != nil && ($0.mediaType == "movie" || $0.mediaType == "tv") }),
           let id = top.id {
            let type = top.mediaType == "tv" ? "tv" : "movie"
            let imagesURI = URI(string: "\(Self.baseURL)/\(type)/\(id)/images")
            let imagesResponse = try? await client.get(imagesURI) { req in
                try req.query.encode(["api_key": apiKey, "include_image_language": "en,null"])
            }
            if let imagesResponse, imagesResponse.status == .ok,
               let images = try? imagesResponse.content.decode(TMDbImagesResponse.self) {
                paths.append(contentsOf: images.backdrops.map { $0.filePath })
            }
        }

        var seen = Set<String>()
        let unique = paths.filter { seen.insert($0).inserted }
        return unique.prefix(limit).map { "https://image.tmdb.org/t/p/\(size)\($0)" }
    }

    // MARK: - Movie credits

    /// Resolves an IMDb ID to a TMDb movie/TV id via the `/find` endpoint.
    func findByIMDb(imdbID: String) async throws -> (id: Int, mediaType: String)? {
        let uri = URI(string: "\(Self.baseURL)/find/\(imdbID)")
        let response = try await client.get(uri) { req in
            try req.query.encode(["api_key": apiKey, "external_source": "imdb_id"])
        }
        guard response.status == .ok else {
            throw Abort(.badGateway, reason: "TMDb find responded with \(response.status.code)")
        }
        let found = try response.content.decode(TMDbFindResponse.self)
        if let movie = found.movieResults.first { return (movie.id, "movie") }
        if let tv = found.tvResults.first { return (tv.id, "tv") }
        return nil
    }

    /// Full cast + crew for a movie or TV show.
    func credits(tmdbID: Int, mediaType: String) async throws -> TMDbCreditsResponse {
        let path = mediaType == "tv" ? "tv" : "movie"
        let uri = URI(string: "\(Self.baseURL)/\(path)/\(tmdbID)/credits")
        let response = try await client.get(uri) { req in
            try req.query.encode(["api_key": apiKey])
        }
        guard response.status == .ok else {
            throw Abort(.badGateway, reason: "TMDb credits responded with \(response.status.code)")
        }
        return try response.content.decode(TMDbCreditsResponse.self)
    }

    // MARK: - Trailers

    /// Returns all YouTube video IDs for a movie, ordered by preference:
    /// official Trailer → any Trailer → official Teaser → any Teaser.
    /// Caller is expected to walk the list and pick the first embeddable one.
    func trailerKeys(tmdbID: Int, mediaType: String = "movie") async throws -> [String] {
        let path = mediaType == "tv" ? "tv" : "movie"
        let uri = URI(string: "\(Self.baseURL)/\(path)/\(tmdbID)/videos")
        let response = try await client.get(uri) { req in
            try req.query.encode(["api_key": apiKey])
        }
        guard response.status == .ok else { return [] }
        let payload = try response.content.decode(TMDbVideosResponse.self)
        let youtube = payload.results.filter { $0.site == "YouTube" && !$0.key.isEmpty }
        let ranked = youtube.sorted { a, b in
            preferenceScore(a) > preferenceScore(b)
        }
        return ranked.map(\.key)
    }

    private func preferenceScore(_ v: TMDbVideo) -> Int {
        var score = 0
        if v.type == "Trailer" { score += 10 }
        else if v.type == "Teaser" { score += 5 }
        if v.official == true { score += 2 }
        return score
    }
}

struct TMDbMultiSearchResponse: Content {
    let results: [TMDbMultiResult]
}

struct TMDbMultiResult: Content {
    let id: Int?
    let backdropPath: String?
    let mediaType: String?

    enum CodingKeys: String, CodingKey {
        case id
        case backdropPath = "backdrop_path"
        case mediaType = "media_type"
    }
}

struct TMDbImagesResponse: Content {
    let backdrops: [TMDbImage]
}

struct TMDbImage: Content {
    let filePath: String

    enum CodingKeys: String, CodingKey {
        case filePath = "file_path"
    }
}

struct TMDbVideosResponse: Content {
    let id: Int
    let results: [TMDbVideo]
}

struct TMDbVideo: Content {
    let key: String
    let name: String
    let site: String
    let type: String
    let official: Bool?
}

struct TMDbPersonSearchResponse: Content {
    let page: Int
    let results: [TMDbPerson]
    let totalResults: Int?
    let totalPages: Int?

    enum CodingKeys: String, CodingKey {
        case page
        case results
        case totalResults = "total_results"
        case totalPages = "total_pages"
    }
}

struct TMDbPerson: Content {
    let id: Int
    let name: String
    let profilePath: String?
    let knownForDepartment: String?
    let popularity: Double?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case profilePath = "profile_path"
        case knownForDepartment = "known_for_department"
        case popularity
    }
}

struct TMDbCombinedCreditsResponse: Content {
    let cast: [TMDbCombinedCredit]
    let crew: [TMDbCombinedCredit]
}

/// Handles both movie and TV entries — TV shows use `name` / `first_air_date`
/// where movies use `title` / `release_date`. The `mediaType` discriminator
/// tells us which flavor we're looking at.
struct TMDbCombinedCredit: Content {
    let id: Int
    let mediaType: String   // "movie" or "tv"
    let title: String?
    let originalTitle: String?
    let name: String?           // TV shows use `name`
    let originalName: String?
    let releaseDate: String?
    let firstAirDate: String?   // TV shows use `first_air_date`
    let posterPath: String?
    let character: String?
    let job: String?
    let voteAverage: Double?
    let popularity: Double?

    enum CodingKeys: String, CodingKey {
        case id
        case mediaType = "media_type"
        case title
        case originalTitle = "original_title"
        case name
        case originalName = "original_name"
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
        case posterPath = "poster_path"
        case character
        case job
        case voteAverage = "vote_average"
        case popularity
    }

    /// Prefers `title` (movie) → `name` (TV) → original fallbacks.
    var displayTitle: String {
        title ?? name ?? originalTitle ?? originalName ?? "Untitled"
    }

    /// Prefers `release_date` (movie) → `first_air_date` (TV).
    var displayDate: String? {
        releaseDate ?? firstAirDate
    }
}

struct TMDbExternalIDs: Content {
    let imdbID: String?

    enum CodingKeys: String, CodingKey {
        case imdbID = "imdb_id"
    }
}

struct TMDbFindResponse: Content {
    let movieResults: [TMDbFindItem]
    let tvResults: [TMDbFindItem]

    enum CodingKeys: String, CodingKey {
        case movieResults = "movie_results"
        case tvResults = "tv_results"
    }
}

struct TMDbFindItem: Content {
    let id: Int
}

struct TMDbCreditsResponse: Content {
    let cast: [TMDbCreditMember]
    let crew: [TMDbCreditMember]
}

struct TMDbCreditMember: Content {
    let id: Int
    let name: String
    let character: String?
    let job: String?
    let department: String?
    let profilePath: String?
    let order: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, character, job, department
        case profilePath = "profile_path"
        case order
    }
}

/// 24h cache for TMDb trailer lookups, keyed by tmdbID. Nil results are cached too so we
/// don't hammer TMDb when a movie has no trailer. Each candidate is verified against
/// YouTube's oEmbed endpoint so we skip trailers whose owners disabled embedding.
actor TMDbTrailerCache {
    static let shared = TMDbTrailerCache()

    private struct Entry {
        let key: String?
        let expiresAt: Date
    }

    // Keyed by "mediaType-tmdbID" since TMDb movie and TV ids share the same number space.
    private var cache: [String: Entry] = [:]
    private let ttl: TimeInterval = 24 * 60 * 60

    func embeddableTrailerKey(
        for tmdbID: Int,
        mediaType: String = "movie",
        using service: TMDbService,
        client: any Client
    ) async throws -> String? {
        let cacheKey = "\(mediaType)-\(tmdbID)"
        if let entry = cache[cacheKey], entry.expiresAt > Date() {
            return entry.key
        }
        let candidates = try await service.trailerKeys(tmdbID: tmdbID, mediaType: mediaType)
        for key in candidates {
            if await Self.isEmbeddable(youtubeID: key, client: client) {
                cache[cacheKey] = Entry(key: key, expiresAt: Date().addingTimeInterval(ttl))
                return key
            }
        }
        // Cache the negative result so we don't retry a movie with only non-embeddable trailers.
        cache[cacheKey] = Entry(key: nil, expiresAt: Date().addingTimeInterval(ttl))
        return nil
    }

    /// YouTube's oEmbed endpoint returns 200 for embeddable videos, 401/403/404 otherwise.
    /// No API key required. Cheap and reliable.
    private static func isEmbeddable(youtubeID: String, client: any Client) async -> Bool {
        let uri = URI(string: "https://www.youtube.com/oembed")
        do {
            let response = try await client.get(uri) { req in
                try req.query.encode([
                    "url": "https://www.youtube.com/watch?v=\(youtubeID)",
                    "format": "json",
                ])
            }
            return response.status == .ok
        } catch {
            return false
        }
    }
}
