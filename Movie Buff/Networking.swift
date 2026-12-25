import Foundation

enum APIError: LocalizedError {
    case invalidURL
    case invalidResponse
    case decoding(Error)
    case server(status: Int, message: String?)
    case network(Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid URL."
        case .invalidResponse: return "Invalid response from server."
        case .decoding(let e): return "Failed to decode response: \(e.localizedDescription)"
        case .server(let status, let message):
            if let message, !message.isEmpty { return message }
            switch status {
            case 502, 503, 504:
                return "The server is temporarily unavailable — it may be waking up. Please try again in a moment."
            case 500:
                return "Something went wrong on our end. Please try again."
            default:
                return "Server error (\(status))."
            }
        case .network(let e): return e.localizedDescription
        }
    }
}

nonisolated struct EmptyResponse: Codable {
    nonisolated init() {}
}

private nonisolated struct AnyEncodable: Encodable {
    nonisolated let wrapped: any Encodable
    nonisolated func encode(to encoder: Encoder) throws {
        try wrapped.encode(to: encoder)
    }
}

actor APIClient {
    static let shared = APIClient()

    private let baseURL: URL
    private let session: URLSession
    private var authToken: String?

    init(baseURL: URL = Config.apiBaseURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    func setAuthToken(_ token: String?) {
        self.authToken = token
    }

    /// Current bearer token — for WebSocket upgrades, which build their own URLRequest.
    func currentAuthToken() -> String? { authToken }

    /// ws(s):// URL for a WebSocket path on the API host.
    nonisolated static func webSocketURL(path: String) -> URL? {
        guard var components = URLComponents(
            url: Config.apiBaseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        ) else { return nil }
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        return components.url
    }

    /// Fire-and-forget ping to wake the server's dyno (Render free tier cold-starts
    /// in ~30–60s). Called at launch so the backend is warming up while the user
    /// reads the first screen, rather than the first real request eating the stall.
    nonisolated func warmUp() {
        Task.detached {
            var request = URLRequest(url: Config.apiBaseURL.appendingPathComponent("/health"))
            request.timeoutInterval = 30
            _ = try? await URLSession.shared.data(for: request)
        }
    }

    func request<T: Decodable>(
        path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        headers: [String: String] = [:],
        authorized: Bool = false
    ) async throws -> T {
        guard var components = URLComponents(
            url: baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        ) else {
            throw APIError.invalidURL
        }
        if !query.isEmpty {
            components.queryItems = query
            // URLComponents leaves "+" unescaped in query values, and Vapor decodes
            // a literal "+" as a space — so a search for "Paramount+" would reach
            // the server as "Paramount ". Percent-encode it explicitly.
            components.percentEncodedQuery = components.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw APIError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if authorized, let token = authToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }

        if let body {
            request.httpBody = try JSONEncoder().encode(AnyEncodable(wrapped: body))
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.network(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        guard (200..<300).contains(http.statusCode) else {
            let message = extractErrorMessage(from: data)
            throw APIError.server(status: http.statusCode, message: message)
        }

        if T.self == EmptyResponse.self {
            return EmptyResponse() as! T
        }

        do {
            return try Self.jsonDecoder.decode(T.self, from: data)
        } catch {
            #if DEBUG
            let preview = String(data: data.prefix(512), encoding: .utf8) ?? "<binary>"
            print("APIClient decode failure for \(T.self): \(error)\nbody: \(preview)")
            #endif
            throw APIError.decoding(error)
        }
    }

    /// Shared decoder that tolerates Vapor's default numeric date encoding *and* ISO 8601
    /// strings, so backend date encoding changes don't crash the client.
    private static let jsonDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            let container = try d.singleValueContainer()
            if let string = try? container.decode(String.self) {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = iso.date(from: string) { return date }
                iso.formatOptions = [.withInternetDateTime]
                if let date = iso.date(from: string) { return date }
                // Try RFC-3339-ish without timezone / with space (Fluent SQLite sometimes emits this).
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.timeZone = TimeZone(secondsFromGMT: 0)
                for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSZ",
                               "yyyy-MM-dd'T'HH:mm:ssZ",
                               "yyyy-MM-dd HH:mm:ss",
                               "yyyy-MM-dd"] {
                    df.dateFormat = format
                    if let date = df.date(from: string) { return date }
                }
            }
            if let double = try? container.decode(Double.self) {
                // Vapor's default `.deferredToDate` uses seconds since 2001-01-01.
                return Date(timeIntervalSinceReferenceDate: double)
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unrecognized date format"
            )
        }
        return decoder
    }()

    private func extractErrorMessage(from data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["reason", "error", "message"] {
                if let value = json[key] as? String, !value.isEmpty {
                    return value
                }
            }
        }
        let raw = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Don't surface an HTML error page (e.g. a hosting 502/503/504 page) as the
        // message — let the caller fall back to a friendly status-based string.
        if let raw, !raw.isEmpty, !raw.hasPrefix("<") {
            return raw
        }
        return nil
    }
}

struct AuthService {
    let client: APIClient

    init(client: APIClient = .shared) { self.client = client }

    func register(email: String, password: String, displayName: String, name: String?, interests: [String]?, referralCode: String? = nil) async throws -> AuthResponse {
        try await client.request(
            path: "/auth/register",
            method: "POST",
            body: RegisterRequest(email: email, password: password, displayName: displayName, name: name, interests: interests, referralCode: referralCode)
        )
    }

    func login(identifier: String, password: String) async throws -> AuthResponse {
        let credentials = Data("\(identifier):\(password)".utf8).base64EncodedString()
        return try await client.request(
            path: "/auth/login",
            method: "POST",
            headers: ["Authorization": "Basic \(credentials)"]
        )
    }

    func me() async throws -> User {
        try await client.request(path: "/auth/me", authorized: true)
    }

    func logout() async throws {
        let _: EmptyResponse = try await client.request(
            path: "/auth/logout",
            method: "POST",
            authorized: true
        )
    }

    func updateProfile(_ request: UpdateProfileRequest) async throws -> User {
        try await client.request(
            path: "/auth/me",
            method: "PATCH",
            body: request,
            authorized: true
        )
    }

    func deleteAccount() async throws {
        let _: EmptyResponse = try await client.request(
            path: "/auth/me",
            method: "DELETE",
            authorized: true
        )
    }

    func forgotPassword(email: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/auth/forgot-password",
            method: "POST",
            body: ForgotPasswordRequest(email: email)
        )
    }

    func resetPassword(email: String, code: String, newPassword: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/auth/reset-password",
            method: "POST",
            body: ResetPasswordRequest(email: email, code: code, newPassword: newPassword)
        )
    }
}

struct MovieService {
    let client: APIClient

    init(client: APIClient = .shared) { self.client = client }

    func search(query: String, page: Int = 1) async throws -> MovieSearchResponse {
        try await client.request(
            path: "/movies/search",
            query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "page", value: String(page))
            ],
            authorized: true
        )
    }

    func feed() async throws -> FeedResponse {
        try await client.request(path: "/movies/feed", authorized: true)
    }

    func browse(category: String?, page: Int) async throws -> MovieSearchResponse {
        var query: [URLQueryItem] = [URLQueryItem(name: "page", value: String(page))]
        if let category, !category.isEmpty {
            query.append(URLQueryItem(name: "category", value: category))
        }
        return try await client.request(
            path: "/movies/browse",
            query: query,
            authorized: true
        )
    }

    func categories() async throws -> [String] {
        try await client.request(path: "/movies/categories", authorized: true)
    }

    func detail(imdbID: String) async throws -> MovieDetail {
        try await client.request(path: "/movies/\(imdbID)", authorized: true)
    }

    func credits(imdbID: String) async throws -> MovieCredits {
        try await client.request(path: "/movies/\(imdbID)/credits", authorized: true)
    }

    func savedMovies() async throws -> [SavedMovie] {
        try await client.request(path: "/me/movies", authorized: true)
    }

    func save(_ request: SaveMovieRequest) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/me/movies",
            method: "POST",
            body: request,
            authorized: true
        )
    }

    func unsave(imdbID: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/me/movies/\(imdbID)",
            method: "DELETE",
            authorized: true
        )
    }

    // MARK: - Watched list

    func watchedMovies() async throws -> [SavedMovie] {
        try await client.request(path: "/me/watched", authorized: true)
    }

    func markWatched(_ request: SaveMovieRequest) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/me/watched",
            method: "POST",
            body: request,
            authorized: true
        )
    }

    func unmarkWatched(imdbID: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/me/watched/\(imdbID)",
            method: "DELETE",
            authorized: true
        )
    }
}

struct FriendService {
    let client: APIClient

    init(client: APIClient = .shared) { self.client = client }

    func list() async throws -> [FriendDTO] {
        try await client.request(path: "/friends", authorized: true)
    }

    func sendRequest(email: String) async throws -> FriendDTO {
        try await client.request(
            path: "/friends/requests",
            method: "POST",
            body: FriendRequestBody(email: email, userID: nil),
            authorized: true
        )
    }

    func sendRequest(userID: UUID) async throws -> FriendDTO {
        try await client.request(
            path: "/friends/requests",
            method: "POST",
            body: FriendRequestBody(email: nil, userID: userID),
            authorized: true
        )
    }

    func searchUsers(query: String) async throws -> [UserDTO] {
        try await client.request(
            path: "/friends/search",
            query: [URLQueryItem(name: "q", value: query)],
            authorized: true
        )
    }

    func unreadCount() async throws -> Int {
        let response: UnreadCountResponse = try await client.request(
            path: "/shares/unread-count",
            authorized: true
        )
        return response.count
    }

    func accept(friendshipID: UUID) async throws -> FriendDTO {
        try await client.request(
            path: "/friends/\(friendshipID.uuidString)/accept",
            method: "POST",
            authorized: true
        )
    }

    func removeOrDecline(friendshipID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/friends/\(friendshipID.uuidString)",
            method: "DELETE",
            authorized: true
        )
    }

    func friendMovies(userID: UUID) async throws -> [SavedMovie] {
        try await client.request(
            path: "/friends/users/\(userID.uuidString)/movies",
            authorized: true
        )
    }

    func shareMovie(userID: UUID, request: ShareMovieRequest) async throws -> SharedMovieDTO {
        try await client.request(
            path: "/friends/users/\(userID.uuidString)/share",
            method: "POST",
            body: request,
            authorized: true
        )
    }

    func inbox() async throws -> [SharedMovieDTO] {
        try await client.request(path: "/shares", authorized: true)
    }

    // MARK: Shared watchlist ("Our List")

    func sharedList(with userID: UUID) async throws -> SharedListStateDTO {
        try await client.request(
            path: "/friends/users/\(userID.uuidString)/shared-list",
            authorized: true
        )
    }

    /// Invite this friend to start a shared list (idempotent).
    func requestSharedList(with userID: UUID) async throws -> SharedListStateDTO {
        try await client.request(
            path: "/friends/users/\(userID.uuidString)/shared-list/request",
            method: "POST",
            authorized: true
        )
    }

    /// Accept or decline a friend's shared-list invite.
    func respondSharedList(with userID: UUID, accept: Bool) async throws -> SharedListStateDTO {
        try await client.request(
            path: "/friends/users/\(userID.uuidString)/shared-list/respond",
            method: "POST",
            body: RespondSharedListRequest(accept: accept),
            authorized: true
        )
    }

    func addToSharedList(with userID: UUID, request: AddSharedListItemRequest) async throws -> SharedListItemDTO {
        try await client.request(
            path: "/friends/users/\(userID.uuidString)/shared-list",
            method: "POST",
            body: request,
            authorized: true
        )
    }

    func removeFromSharedList(with userID: UUID, imdbID: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/friends/users/\(userID.uuidString)/shared-list/\(imdbID)",
            method: "DELETE",
            authorized: true
        )
    }

    func markShareRead(shareID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/shares/\(shareID.uuidString)/read",
            method: "POST",
            authorized: true
        )
    }

    func registerDeviceToken(token: String, platform: String = "ios") async throws {
        let _: EmptyResponse = try await client.request(
            path: "/me/device-tokens",
            method: "POST",
            body: RegisterDeviceTokenRequest(token: token, platform: platform),
            authorized: true
        )
    }

    func unregisterDeviceToken(token: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/me/device-tokens/\(token)",
            method: "DELETE",
            authorized: true
        )
    }
}

struct WatchPartyService {
    let client: APIClient
    init(client: APIClient = .shared) { self.client = client }

    func listPending() async throws -> [WatchPartyDTO] {
        try await client.request(path: "/watch-parties", authorized: true)
    }

    func create(inviteeIDs: [UUID], source: WatchPartySource, genre: String?, onlyShared: Bool = false) async throws -> WatchPartyDTO {
        try await client.request(
            path: "/watch-parties",
            method: "POST",
            body: CreateWatchPartyRequest(
                inviteeIDs: inviteeIDs,
                source: source.rawValue,
                genre: genre,
                onlyShared: onlyShared
            ),
            authorized: true
        )
    }

    func get(_ partyID: UUID) async throws -> WatchPartyDTO {
        try await client.request(path: "/watch-parties/\(partyID.uuidString)", authorized: true)
    }

    func markReady(_ partyID: UUID) async throws -> WatchPartyDTO {
        try await client.request(
            path: "/watch-parties/\(partyID.uuidString)/ready",
            method: "POST",
            authorized: true
        )
    }

    func hostStart(_ partyID: UUID) async throws -> WatchPartyDTO {
        try await client.request(
            path: "/watch-parties/\(partyID.uuidString)/start",
            method: "POST",
            authorized: true
        )
    }

    func invite(_ partyID: UUID, inviteeIDs: [UUID]) async throws -> WatchPartyDTO {
        try await client.request(
            path: "/watch-parties/\(partyID.uuidString)/invite",
            method: "POST",
            body: InviteMoreRequest(inviteeIDs: inviteeIDs),
            authorized: true
        )
    }

    func decline(_ partyID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/watch-parties/\(partyID.uuidString)/decline",
            method: "POST",
            authorized: true
        )
    }

    func end(_ partyID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/watch-parties/\(partyID.uuidString)",
            method: "DELETE",
            authorized: true
        )
    }

    func vote(_ partyID: UUID, imdbID: String, vote: Bool) async throws -> WatchPartyVoteResult {
        try await client.request(
            path: "/watch-parties/\(partyID.uuidString)/vote",
            method: "POST",
            body: WatchPartyVoteRequest(imdbID: imdbID, vote: vote),
            authorized: true
        )
    }

    func continueSwiping(_ partyID: UUID) async throws -> WatchPartyDTO {
        try await client.request(
            path: "/watch-parties/\(partyID.uuidString)/continue",
            method: "POST",
            authorized: true
        )
    }
}

struct ReelsService {
    let client: APIClient
    init(client: APIClient = .shared) { self.client = client }

    /// One page of the trailer feed plus whether the free daily cap was hit.
    func feed(page: Int = 1) async throws -> ReelsFeedResponse {
        try await client.request(
            path: "/reels",
            query: [URLQueryItem(name: "page", value: String(page))],
            authorized: true
        )
    }

    /// Record a thumbs-up/down on a trailer so future feeds show more or less of its style.
    func rate(imdbID: String, rating: ReelRatingValue, genres: [String]) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/reels/\(imdbID)/rate",
            method: "POST",
            body: RateReelRequest(rating: rating.rawValue, genres: genres),
            authorized: true
        )
    }

    /// The current user's saved trailer ratings, used to restore thumbs state.
    func ratings() async throws -> [ReelRatingEntry] {
        try await client.request(path: "/reels/ratings", authorized: true)
    }

    /// Clear a previously recorded rating for a trailer.
    func clearRating(imdbID: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/reels/\(imdbID)/rate",
            method: "DELETE",
            authorized: true
        )
    }
}

struct PeopleService {
    let client: APIClient
    init(client: APIClient = .shared) { self.client = client }

    func search(query: String, page: Int = 1) async throws -> [PersonSummary] {
        let response: PersonSearchResponse = try await client.request(
            path: "/people/search",
            query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "page", value: String(page))
            ],
            authorized: true
        )
        return response.results
    }

    func filmography(tmdbID: Int) async throws -> [PersonMovieCredit] {
        let response: PersonMovieCreditsResponse = try await client.request(
            path: "/people/\(tmdbID)/movies",
            authorized: true
        )
        return response.results
    }
}

/// Invite-a-friend referral info (`GET /me/referral`).
struct ReferralService {
    let client: APIClient
    init(client: APIClient = .shared) { self.client = client }

    func myReferral() async throws -> ReferralDTO {
        try await client.request(path: "/me/referral", authorized: true)
    }
}

struct SubscriptionService {
    let client: APIClient
    init(client: APIClient = .shared) { self.client = client }

    /// Sends the StoreKit JWS transaction to the server for verification.
    /// Server updates the user's subscription state and returns the fresh User.
    func verifyApple(signedTransaction: String, productID: String) async throws -> User {
        try await client.request(
            path: "/me/subscription/apple/verify",
            method: "POST",
            body: VerifyAppleSubscriptionRequest(
                signedTransaction: signedTransaction,
                productID: productID
            ),
            authorized: true
        )
    }
}

nonisolated struct VerifyAppleSubscriptionRequest: Codable {
    let signedTransaction: String
    let productID: String
}

struct CommentService {
    let client: APIClient
    init(client: APIClient = .shared) { self.client = client }

    func page(imdbID: String, filter: CommentFilter, before: UUID? = nil) async throws -> CommentPage {
        var query: [URLQueryItem] = [URLQueryItem(name: "filter", value: filter.rawValue)]
        if let before {
            query.append(URLQueryItem(name: "before", value: before.uuidString))
        }
        return try await client.request(
            path: "/movies/\(imdbID)/comments",
            query: query,
            authorized: true
        )
    }

    func replies(imdbID: String, commentID: UUID) async throws -> [CommentDTO] {
        try await client.request(
            path: "/movies/\(imdbID)/comments/\(commentID.uuidString)/replies",
            authorized: true
        )
    }

    func post(imdbID: String, content: String, parentID: UUID? = nil, isSpoiler: Bool = false,
              season: Int? = nil, episode: Int? = nil) async throws -> CommentDTO {
        try await client.request(
            path: "/movies/\(imdbID)/comments",
            method: "POST",
            body: CreateCommentRequest(content: content, parentID: parentID, isSpoiler: isSpoiler,
                                       season: season, episode: episode),
            authorized: true
        )
    }

    // MARK: Watch progress (series episode gating)

    func progress(imdbID: String) async throws -> WatchProgressDTO {
        try await client.request(path: "/movies/\(imdbID)/progress", authorized: true)
    }

    func setProgress(imdbID: String, season: Int, episode: Int) async throws -> WatchProgressDTO {
        try await client.request(
            path: "/movies/\(imdbID)/progress",
            method: "PUT",
            body: WatchProgressDTO(season: season, episode: episode),
            authorized: true
        )
    }

    func clearProgress(imdbID: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/movies/\(imdbID)/progress", method: "DELETE", authorized: true)
    }

    func delete(imdbID: String, commentID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/movies/\(imdbID)/comments/\(commentID.uuidString)",
            method: "DELETE",
            authorized: true
        )
    }

    func toggleLike(imdbID: String, commentID: UUID) async throws -> LikeResult {
        try await client.request(
            path: "/movies/\(imdbID)/comments/\(commentID.uuidString)/like",
            method: "POST",
            authorized: true
        )
    }

    func report(imdbID: String, commentID: UUID, reason: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/movies/\(imdbID)/comments/\(commentID.uuidString)/report",
            method: "POST",
            body: ReportCommentRequest(reason: reason),
            authorized: true
        )
    }
}

struct ProfileService {
    let client: APIClient
    init(client: APIClient = .shared) { self.client = client }

    func me() async throws -> ProfileDTO {
        try await client.request(path: "/profile/me", authorized: true)
    }

    func profile(userID: UUID) async throws -> ProfileDTO {
        try await client.request(path: "/profile/\(userID.uuidString)", authorized: true)
    }

    func updateInfo(
        bio: String? = nil,
        name: String? = nil,
        interests: [String]? = nil,
        services: [String]? = nil,
        isPublic: Bool? = nil,
        showActivityFaces: Bool? = nil,
        savedVisibility: String? = nil,
        commentsVisibility: String? = nil,
        ratingsVisibility: String? = nil
    ) async throws -> ProfileDTO {
        try await client.request(
            path: "/profile/me",
            method: "PATCH",
            body: UpdateProfileInfoRequest(
                bio: bio,
                name: name,
                interests: interests,
                services: services,
                isPublic: isPublic,
                showActivityFaces: showActivityFaces,
                savedVisibility: savedVisibility,
                commentsVisibility: commentsVisibility,
                ratingsVisibility: ratingsVisibility
            ),
            authorized: true
        )
    }

    /// Taste compatibility between the signed-in user and another profile.
    func tasteMatch(userID: UUID) async throws -> TasteMatchDTO {
        try await client.request(
            path: "/profile/\(userID.uuidString)/taste-match",
            authorized: true
        )
    }

    /// The signed-in user's year-in-review stats.
    func wrapped(year: Int? = nil) async throws -> WrappedDTO {
        try await client.request(
            path: "/profile/me/wrapped",
            query: year.map { [URLQueryItem(name: "year", value: String($0))] } ?? [],
            authorized: true
        )
    }

    func uploadAvatar(imageBase64: String) async throws -> UserDTO {
        try await client.request(
            path: "/profile/me/avatar",
            method: "PUT",
            body: UploadAvatarRequest(imageBase64: imageBase64),
            authorized: true
        )
    }

    func deleteAvatar() async throws -> UserDTO {
        try await client.request(path: "/profile/me/avatar", method: "DELETE", authorized: true)
    }

    func search(query: String) async throws -> [UserDTO] {
        try await client.request(
            path: "/profile/search",
            query: [URLQueryItem(name: "q", value: query)],
            authorized: true
        )
    }
}

struct SafetyService {
    let client: APIClient
    init(client: APIClient = .shared) { self.client = client }

    func block(userID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/blocks/\(userID.uuidString)", method: "POST", authorized: true)
    }

    func unblock(userID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/blocks/\(userID.uuidString)", method: "DELETE", authorized: true)
    }

    func blockedUsers() async throws -> [UserDTO] {
        try await client.request(path: "/blocks", authorized: true)
    }

    func reportUser(userID: UUID, reason: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/reports/users/\(userID.uuidString)",
            method: "POST",
            body: ReportUserRequest(reason: reason),
            authorized: true)
    }
}

struct MessageService {
    let client: APIClient
    init(client: APIClient = .shared) { self.client = client }

    func conversations() async throws -> [ConversationDTO] {
        try await client.request(path: "/messages/conversations", authorized: true)
    }

    func unreadCount() async throws -> Int {
        let response: UnreadCountResponse = try await client.request(
            path: "/messages/unread-count",
            authorized: true
        )
        return response.count
    }

    func thread(userID: UUID) async throws -> [MessageDTO] {
        try await client.request(path: "/messages/with/\(userID.uuidString)", authorized: true)
    }

    func send(userID: UUID, body: String?, movie: MessageMovieDTO?) async throws -> MessageDTO {
        try await client.request(
            path: "/messages/with/\(userID.uuidString)",
            method: "POST",
            body: SendMessageRequest(body: body, movie: movie),
            authorized: true
        )
    }
}

// MARK: - Communities

final class CommunityService {
    private let client: APIClient
    init(client: APIClient = .shared) { self.client = client }

    func list(category: String? = nil, query: String? = nil) async throws -> [CommunityDTO] {
        var items: [URLQueryItem] = []
        if let category, !category.isEmpty { items.append(URLQueryItem(name: "category", value: category)) }
        if let query, !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
        return try await client.request(path: "/communities", query: items, authorized: true)
    }

    func suggested() async throws -> [CommunityDTO] {
        try await client.request(path: "/communities/suggested", authorized: true)
    }

    func get(_ id: UUID) async throws -> CommunityDTO {
        try await client.request(path: "/communities/\(id.uuidString)", authorized: true)
    }

    func join(_ id: UUID) async throws -> CommunityDTO {
        try await client.request(path: "/communities/\(id.uuidString)/join", method: "POST", authorized: true)
    }

    func leave(_ id: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(id.uuidString)/leave", method: "POST", authorized: true
        )
    }

    func acceptGuidelines(_ id: UUID) async throws -> CommunityDTO {
        try await client.request(
            path: "/communities/\(id.uuidString)/accept-guidelines", method: "POST", authorized: true
        )
    }

    func report(_ id: UUID, reason: String, targetType: String? = nil, targetUserID: UUID? = nil) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(id.uuidString)/report",
            method: "POST",
            body: CommunityReportRequest(reason: reason, targetType: targetType, targetUserID: targetUserID),
            authorized: true
        )
    }

    // MARK: - Audio rooms

    func listRooms(_ communityID: UUID) async throws -> [CommunityRoomDTO] {
        try await client.request(path: "/communities/\(communityID.uuidString)/rooms", authorized: true)
    }

    func createRoom(_ communityID: UUID, title: String) async throws -> JoinRoomResponse {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/rooms",
            method: "POST",
            body: CreateRoomRequest(title: title),
            authorized: true
        )
    }

    func joinRoom(_ communityID: UUID, roomID: UUID) async throws -> JoinRoomResponse {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/rooms/\(roomID.uuidString)/join",
            method: "POST",
            authorized: true
        )
    }

    func endRoom(_ communityID: UUID, roomID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/rooms/\(roomID.uuidString)/end",
            method: "POST",
            authorized: true
        )
    }

    enum RoomModeration: String {
        case mute, unmute, remove
    }

    /// Host/moderator action on someone in an audio room.
    func moderate(_ action: RoomModeration, userID: UUID, communityID: UUID, roomID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/rooms/\(roomID.uuidString)/participants/\(userID.uuidString)/\(action.rawValue)",
            method: "POST",
            authorized: true
        )
    }

    // MARK: Community board (forum)

    func posts(_ communityID: UUID, before: UUID? = nil, sort: String? = nil) async throws -> [CommunityPostDTO] {
        var query: [URLQueryItem] = []
        if let before { query.append(URLQueryItem(name: "before", value: before.uuidString)) }
        if let sort { query.append(URLQueryItem(name: "sort", value: sort)) }
        return try await client.request(
            path: "/communities/\(communityID.uuidString)/posts",
            query: query,
            authorized: true
        )
    }

    func createPost(_ communityID: UUID, title: String, body: String, movie: MovieSummary? = nil) async throws -> CommunityPostDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/posts",
            method: "POST",
            body: CreateCommunityPostRequest(
                title: title,
                body: body,
                imdbID: movie?.imdbID,
                movieTitle: movie?.title,
                movieYear: movie?.year,
                moviePoster: movie?.poster.flatMap { $0 == "N/A" ? nil : $0 }
            ),
            authorized: true
        )
    }

    func editPost(_ communityID: UUID, postID: UUID, title: String, body: String) async throws -> CommunityPostDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/posts/\(postID.uuidString)",
            method: "PATCH",
            body: EditCommunityPostRequest(title: title, body: body),
            authorized: true
        )
    }

    func deletePost(_ communityID: UUID, postID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/posts/\(postID.uuidString)",
            method: "DELETE",
            authorized: true
        )
    }

    func togglePin(_ communityID: UUID, postID: UUID) async throws -> CommunityPostDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/posts/\(postID.uuidString)/pin",
            method: "POST",
            authorized: true
        )
    }

    func toggleLike(_ communityID: UUID, postID: UUID) async throws -> CommunityPostDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/posts/\(postID.uuidString)/like",
            method: "POST",
            authorized: true
        )
    }

    func postComments(_ communityID: UUID, postID: UUID, before: UUID? = nil) async throws -> [CommunityPostCommentDTO] {
        var query: [URLQueryItem] = []
        if let before { query.append(URLQueryItem(name: "before", value: before.uuidString)) }
        return try await client.request(
            path: "/communities/\(communityID.uuidString)/posts/\(postID.uuidString)/comments",
            query: query,
            authorized: true
        )
    }

    func addPostComment(_ communityID: UUID, postID: UUID, body: String, parentID: UUID? = nil) async throws -> CommunityPostCommentDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/posts/\(postID.uuidString)/comments",
            method: "POST",
            body: CreateCommunityPostCommentRequest(body: body, parentID: parentID),
            authorized: true
        )
    }

    func toggleCommentLike(_ communityID: UUID, postID: UUID, commentID: UUID) async throws -> CommunityPostCommentDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/posts/\(postID.uuidString)/comments/\(commentID.uuidString)/like",
            method: "POST",
            authorized: true
        )
    }

    func deletePostComment(_ communityID: UUID, postID: UUID, commentID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/posts/\(postID.uuidString)/comments/\(commentID.uuidString)",
            method: "DELETE",
            authorized: true
        )
    }

    // MARK: Members & roles

    func members(_ communityID: UUID) async throws -> [CommunityMemberDTO] {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/members",
            authorized: true
        )
    }

    /// Owner-only: role = "moderator" | "member".
    func updateMemberRole(_ communityID: UUID, userID: UUID, role: String) async throws -> CommunityMemberDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/members/\(userID.uuidString)/role",
            method: "POST",
            body: UpdateMemberRoleRequest(role: role),
            authorized: true
        )
    }

    /// Owner/moderator: ban a member from the community.
    func banMember(_ communityID: UUID, userID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/members/\(userID.uuidString)/ban",
            method: "POST",
            authorized: true
        )
    }

    // MARK: Community chat

    func messages(_ communityID: UUID, before: UUID? = nil, channel: UUID? = nil) async throws -> [CommunityMessageDTO] {
        var query: [URLQueryItem] = []
        if let before { query.append(URLQueryItem(name: "before", value: before.uuidString)) }
        if let channel { query.append(URLQueryItem(name: "channel", value: channel.uuidString)) }
        return try await client.request(
            path: "/communities/\(communityID.uuidString)/messages",
            query: query,
            authorized: true
        )
    }

    func deleteMessage(_ communityID: UUID, messageID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/messages/\(messageID.uuidString)",
            method: "DELETE",
            authorized: true
        )
    }

    // MARK: Community structure (channels, currently watching, milestones)

    func structure(_ communityID: UUID) async throws -> CommunityStructureDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/structure",
            authorized: true
        )
    }

    func createChannel(_ communityID: UUID, name: String, emoji: String?) async throws -> CommunityChannelDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/channels",
            method: "POST",
            body: CreateChannelRequest(name: name, emoji: emoji),
            authorized: true
        )
    }

    func updateChannel(_ communityID: UUID, channelID: UUID, name: String? = nil,
                       emoji: String? = nil, sortOrder: Int? = nil) async throws -> CommunityChannelDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/channels/\(channelID.uuidString)",
            method: "PATCH",
            body: UpdateChannelRequest(name: name, emoji: emoji, sortOrder: sortOrder),
            authorized: true
        )
    }

    func deleteChannel(_ communityID: UUID, channelID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/channels/\(channelID.uuidString)",
            method: "DELETE",
            authorized: true
        )
    }

    /// nil / empty imdbID clears the card. Returns the refreshed structure.
    func setCurrentlyWatching(_ communityID: UUID, imdbID: String?) async throws -> CommunityStructureDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/current",
            method: "PUT",
            body: SetCurrentlyWatchingRequest(imdbID: imdbID),
            authorized: true
        )
    }

    func createMilestone(_ communityID: UUID, title: String, date: String?) async throws -> CommunityMilestoneDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/milestones",
            method: "POST",
            body: CreateMilestoneRequest(title: title, date: date),
            authorized: true
        )
    }

    func updateMilestone(_ communityID: UUID, milestoneID: UUID, title: String? = nil,
                         date: String? = nil, sortOrder: Int? = nil) async throws -> CommunityMilestoneDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/milestones/\(milestoneID.uuidString)",
            method: "PATCH",
            body: UpdateMilestoneRequest(title: title, date: date, sortOrder: sortOrder),
            authorized: true
        )
    }

    /// Threads under the milestone survive as regular board posts.
    func deleteMilestone(_ communityID: UUID, milestoneID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/milestones/\(milestoneID.uuidString)",
            method: "DELETE",
            authorized: true
        )
    }

    func createThread(_ communityID: UUID, milestoneID: UUID, title: String) async throws -> CommunityThreadDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/milestones/\(milestoneID.uuidString)/threads",
            method: "POST",
            body: CreateThreadRequest(title: title),
            authorized: true
        )
    }

    /// One board post by id — used to open a milestone thread.
    func post(_ communityID: UUID, postID: UUID) async throws -> CommunityPostDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/posts/\(postID.uuidString)",
            authorized: true
        )
    }

    // MARK: Weekly polls

    /// The community's current poll — nil when none is running (server 404s).
    func currentPoll(_ communityID: UUID) async throws -> PollDTO? {
        do {
            return try await client.request(
                path: "/communities/\(communityID.uuidString)/polls/current",
                authorized: true
            )
        } catch let error as APIError {
            // 404 means "no poll this week" — not an error.
            if case .server(let status, _) = error, status == 404 { return nil }
            throw error
        }
    }

    /// Mod/owner only (server-checked).
    func createPoll(_ communityID: UUID, question: String?, closesAt: Date,
                    eventAt: Date, options: [CreatePollOptionRequest]) async throws -> PollDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/polls",
            method: "POST",
            body: CreatePollRequest(question: question, closesAt: closesAt,
                                    eventAt: eventAt, options: options),
            authorized: true
        )
    }

    /// Any member can suggest a movie. The response body is intentionally ignored
    /// (the contract allows either the poll or the option) — callers re-fetch
    /// the current poll afterwards.
    func addPollOption(_ communityID: UUID, pollID: UUID, option: CreatePollOptionRequest) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/polls/\(pollID.uuidString)/options",
            method: "POST",
            body: option,
            authorized: true
        )
    }

    /// Cast (or change) the caller's vote. Callers re-fetch the poll after.
    func votePoll(_ communityID: UUID, pollID: UUID, optionID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/polls/\(pollID.uuidString)/vote",
            method: "POST",
            body: VotePollRequest(optionID: optionID),
            authorized: true
        )
    }

    /// Cancel the poll (creator/mods).
    func cancelPoll(_ communityID: UUID, pollID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/polls/\(pollID.uuidString)",
            method: "DELETE",
            authorized: true
        )
    }

    // MARK: Premiere Nights

    func listEvents(_ communityID: UUID) async throws -> [CommunityEventDTO] {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/events",
            authorized: true
        )
    }

    func createEvent(_ communityID: UUID, movieTitle: String, imdbID: String?,
                     posterURL: String?, startsAt: Date) async throws -> CommunityEventDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/events",
            method: "POST",
            body: CreateCommunityEventRequest(movieTitle: movieTitle, imdbID: imdbID,
                                              posterURL: posterURL, startsAt: startsAt),
            authorized: true
        )
    }

    func toggleRSVP(_ communityID: UUID, eventID: UUID) async throws -> CommunityEventDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/events/\(eventID.uuidString)/rsvp",
            method: "POST",
            authorized: true
        )
    }

    func deleteEvent(_ communityID: UUID, eventID: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(communityID.uuidString)/events/\(eventID.uuidString)",
            method: "DELETE",
            authorized: true
        )
    }

    /// Every upcoming premiere the user RSVP'd to, across all communities.
    func myPremieres() async throws -> [MyPremiereDTO] {
        try await client.request(path: "/me/premieres", authorized: true)
    }

    // MARK: Community watch parties

    func listParties(_ communityID: UUID) async throws -> [WatchPartyDTO] {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/watch-parties",
            authorized: true
        )
    }

    func createParty(_ communityID: UUID, genre: String?) async throws -> WatchPartyDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/watch-parties",
            method: "POST",
            body: CreateCommunityPartyRequest(genre: genre),
            authorized: true
        )
    }

    func joinParty(_ communityID: UUID, partyID: UUID) async throws -> WatchPartyDTO {
        try await client.request(
            path: "/communities/\(communityID.uuidString)/watch-parties/\(partyID.uuidString)/join",
            method: "POST",
            authorized: true
        )
    }

    // MARK: Proposals (Phase 1b)

    func proposals() async throws -> [CommunityProposalDTO] {
        try await client.request(path: "/communities/proposed", authorized: true)
    }

    func propose(name: String, description: String, category: String?) async throws -> CommunityProposalDTO {
        try await client.request(
            path: "/communities",
            method: "POST",
            body: CreateCommunityProposalRequest(name: name, description: description, category: category),
            authorized: true
        )
    }

    func voteProposal(_ id: UUID) async throws -> CommunityProposalDTO {
        try await client.request(
            path: "/communities/\(id.uuidString)/vote", method: "POST", authorized: true
        )
    }

    func withdrawProposal(_ id: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(id.uuidString)", method: "DELETE", authorized: true
        )
    }

    /// Admin-only: approve or deny a proposed community with a reason.
    func reviewProposal(_ id: UUID, approve: Bool, reason: String) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/communities/\(id.uuidString)/review",
            method: "POST",
            body: ReviewProposalRequest(approve: approve, reason: reason),
            authorized: true
        )
    }
}

// MARK: - Persistent in-app notifications

struct NotificationService {
    let client = APIClient.shared

    func notifications() async throws -> [UserNotificationDTO] {
        try await client.request(path: "/me/notifications", authorized: true)
    }

    func markRead(_ id: UUID) async throws {
        let _: EmptyResponse = try await client.request(
            path: "/me/notifications/\(id.uuidString)/read", method: "POST", authorized: true
        )
    }

    func markAllRead() async throws {
        let _: EmptyResponse = try await client.request(
            path: "/me/notifications/read-all", method: "POST", authorized: true
        )
    }
}

// MARK: - The Daily Buff (daily movie guessing game)

nonisolated private struct GameGuessRequest: Encodable {
    let imdbID: String
    let title: String
    let date: String?
}

nonisolated private struct GameGiveUpRequest: Encodable {
    let date: String?
}

struct GameService {
    let client: APIClient

    init(client: APIClient = .shared) { self.client = client }

    /// Today's puzzle state — or a past day's when `date` ("yyyy-MM-dd") is given.
    /// Past dates are a premium perk; the server answers 402 for free users.
    /// A 503 means today's puzzle is still being generated.
    func today(date: String? = nil) async throws -> GameStateDTO {
        try await client.request(
            path: "/game/today",
            query: date.map { [URLQueryItem(name: "date", value: $0)] } ?? [],
            authorized: true
        )
    }

    func guess(imdbID: String, title: String, date: String? = nil) async throws -> GameStateDTO {
        try await client.request(
            path: "/game/guess",
            method: "POST",
            body: GameGuessRequest(imdbID: imdbID, title: title, date: date),
            authorized: true
        )
    }

    /// Reveal the answer and end the run as a loss.
    func giveUp(date: String? = nil) async throws -> GameStateDTO {
        try await client.request(
            path: "/game/giveup",
            method: "POST",
            body: GameGiveUpRequest(date: date),
            authorized: true
        )
    }

    func friends(date: String? = nil) async throws -> [GameFriendResultDTO] {
        try await client.request(
            path: "/game/friends",
            query: date.map { [URLQueryItem(name: "date", value: $0)] } ?? [],
            authorized: true
        )
    }

    /// Premium: the full back catalog, newest first. 402 for free/lapsed users.
    func archive() async throws -> [GameArchiveEntryDTO] {
        try await client.request(path: "/game/archive", authorized: true)
    }
}
