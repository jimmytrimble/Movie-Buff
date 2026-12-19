import Foundation

struct User: Codable, Identifiable, Hashable {
    let id: UUID?
    let email: String
    let displayName: String?
    var name: String?
    var interests: [String]?
    /// Streaming services the user subscribes to (canonical `StreamingServiceOptions` names).
    var services: [String]?
    let isPremium: Bool?
    let subscriptionExpiresAt: Date?
    let subscriptionProvider: String?
    var bio: String?
    var isPublic: Bool?
    var avatarBase64: String?
    var savedVisibility: String?
    var commentsVisibility: String?
    var ratingsVisibility: String?

    var avatarImageData: Data? { avatarBase64.flatMap { Data(base64Encoded: $0) } }
}

/// Who can see a profile section. Raw values match the server.
enum ProfileVisibility: String, Codable, CaseIterable, Identifiable {
    case `private`
    case friends
    case `public`

    var id: String { rawValue }
    var label: String {
        switch self {
        case .private: return "Only me"
        case .friends: return "Friends"
        case .public:  return "Public"
        }
    }
}

struct RegisterRequest: Codable {
    let email: String
    let password: String
    let displayName: String
    let name: String?
    let interests: [String]?
}

// MARK: - Communities

struct CommunityReportRequest: Codable {
    let reason: String
    let targetType: String?
    let targetUserID: UUID?
}

struct CommunityDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let name: String
    let slug: String
    let description: String
    let category: String
    let coverColorHex: String
    let coverImageURL: String?
    let isOfficial: Bool
    let status: String
    let guidelines: String
    let memberCount: Int
    let isMember: Bool
    let myRole: String?
    let hasAcceptedGuidelines: Bool
}

/// A user-proposed community gathering votes to go live (Phase 1b).
struct CommunityProposalDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let name: String
    let description: String
    let category: String
    let coverColorHex: String
    let creatorName: String
    let votes: Int
    let required: Int
    let iVoted: Bool
    let isMine: Bool
    let createdAt: Date?
}

struct CreateCommunityProposalRequest: Codable {
    let name: String
    let description: String
    let category: String?
}

/// Starting an open-join watch party inside a community.
struct CreateCommunityPartyRequest: Codable {
    let genre: String?
}

// MARK: - Audio rooms

struct CommunityRoomDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let title: String
    let status: String
    let hostID: UUID
    let hostName: String
    let isHost: Bool
}

struct CreateRoomRequest: Codable {
    let title: String
}

/// Everything needed to connect to LiveKit for a room.
struct JoinRoomResponse: Codable, Identifiable {
    let roomID: UUID
    let title: String
    let serverURL: String
    let token: String
    let canPublish: Bool
    /// Host or community moderator. Optional so older servers still decode.
    let canModerate: Bool?
    let hostID: UUID?

    var id: UUID { roomID }
}

struct AuthResponse: Codable {
    let token: String
    let user: User
}

struct SavedMovie: Codable, Identifiable, Hashable {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?

    var id: String { imdbID }

    var posterAsURL: URL? {
        guard let posterURL, posterURL != "N/A" else { return nil }
        return URL(string: posterURL)
    }

    var summary: MovieSummary {
        MovieSummary(
            title: title,
            year: year,
            imdbID: imdbID,
            type: nil,
            poster: posterURL
        )
    }
}

struct SaveMovieRequest: Codable {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
}

struct UserDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let email: String
    let displayName: String?
    let name: String?
    var interests: [String]?
    /// Streaming services the user subscribes to (canonical names from `StreamingServiceOptions`).
    var services: [String]?
    var bio: String?
    var isPublic: Bool?
    var avatarBase64: String?
    var savedVisibility: String?
    var commentsVisibility: String?
    var ratingsVisibility: String?

    var avatarImageData: Data? { avatarBase64.flatMap { Data(base64Encoded: $0) } }

    var displayLabel: String {
        if let name = displayName, !name.isEmpty { return name }
        return email
    }
}

enum FriendshipStatus: String, Codable, Hashable {
    case pending
    case accepted
    case blocked
}

enum FriendDirection: String, Codable, Hashable {
    case incoming
    case outgoing
}

struct FriendDTO: Codable, Identifiable, Hashable {
    let friendshipID: UUID
    let user: UserDTO
    let status: FriendshipStatus
    let direction: FriendDirection

    var id: UUID { friendshipID }

    var displayLabel: String {
        if let name = user.displayName, !name.isEmpty { return name }
        return user.email
    }
}

struct FriendRequestBody: Codable {
    let email: String
}

struct ShareMovieRequest: Codable {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
    let message: String?
}

struct SharedMovieDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let fromUser: UserDTO
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
    let message: String?
    let isRead: Bool
}

struct UnreadCountResponse: Codable {
    let count: Int
}

struct RegisterDeviceTokenRequest: Codable {
    let token: String
    let platform: String
}

struct UpdateProfileRequest: Codable {
    let email: String?
    let displayName: String?
    let currentPassword: String?
    let newPassword: String?
}

struct ForgotPasswordRequest: Codable {
    let email: String
}

struct ResetPasswordRequest: Codable {
    let email: String
    let code: String
    let newPassword: String
}

// MARK: - Watch Party (Movie Match)

enum WatchPartySource: String, Codable {
    case shuffle
    case genre
    case all
}

enum WatchPartyStatus: String, Codable {
    case lobby      // invites sent; waiting for everyone to mark ready
    case active     // everyone ready — swiping
    case matched
    case ended
}

enum WatchPartyParticipantStatus: String, Codable {
    case invited
    case ready
    case declined
    case left
}

struct WatchPartyDeckEntry: Codable, Identifiable, Hashable {
    let imdbID: String
    let title: String
    let year: String?
    let type: String?
    let poster: String?

    var id: String { imdbID }
    var posterURL: URL? {
        guard let poster, poster != "N/A", let url = URL(string: poster) else { return nil }
        return url
    }
}

struct WatchPartyParticipantDTO: Codable, Identifiable, Hashable {
    let user: UserDTO
    let status: String
    let isHost: Bool
    let isReady: Bool
    let wantsContinue: Bool

    var id: UUID { user.id }
    var statusEnum: WatchPartyParticipantStatus {
        WatchPartyParticipantStatus(rawValue: status) ?? .invited
    }
    var displayLabel: String {
        if let name = user.displayName, !name.isEmpty { return name }
        return user.email
    }
}

struct WatchPartyDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let host: UserDTO
    let participants: [WatchPartyParticipantDTO]
    let source: String
    let genre: String?
    let status: String
    let deck: [WatchPartyDeckEntry]
    /// True when the deck only contains titles everyone can stream (older servers omit it).
    let onlyShared: Bool?
    let matchedImdbID: String?
    /// The current user's own participant status.
    let myStatus: String
    /// Whether the current user hosts this party.
    let isHost: Bool
    /// Whether the current user opted to keep swiping after a match.
    let iWantContinue: Bool
    let myVotedImdbIDs: [String]
    let createdAt: Date?
    /// Set when this is a community party (open join for members). Optional so
    /// older servers still decode.
    let communityID: UUID?
    let communityName: String?

    var statusEnum: WatchPartyStatus { WatchPartyStatus(rawValue: status) ?? .ended }
    var sourceEnum: WatchPartySource { WatchPartySource(rawValue: source) ?? .shuffle }
    var myStatusEnum: WatchPartyParticipantStatus {
        WatchPartyParticipantStatus(rawValue: myStatus) ?? .invited
    }

    /// Participants still in the party (not declined / left).
    var inPlayParticipants: [WatchPartyParticipantDTO] {
        participants.filter { $0.statusEnum != .declined && $0.statusEnum != .left }
    }
    var readyParticipants: [WatchPartyParticipantDTO] {
        participants.filter { $0.isReady }
    }
    var allReady: Bool {
        let inPlay = inPlayParticipants
        return !inPlay.isEmpty && inPlay.allSatisfy { $0.isReady }
    }

    func others(excluding userID: UUID) -> [WatchPartyParticipantDTO] {
        participants.filter { $0.user.id != userID }
    }

    var hostLabel: String {
        if let name = host.displayName, !name.isEmpty { return name }
        return host.email
    }
}

// MARK: - Comments

enum CommentFilter: String, Codable {
    case all
    case friends
}

struct CommentDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let author: UserDTO
    let content: String
    let createdAt: Date?
    let parentID: UUID?
    let replyCount: Int
    let likeCount: Int
    let isLiked: Bool
    let isMine: Bool
    let isSpoiler: Bool
    /// Series episode tag — the comment discusses up to this point.
    var season: Int?
    var episode: Int?

    var episodeLabel: String? {
        guard let season, let episode else { return nil }
        return "S\(season) · E\(episode)"
    }
}

struct CommentPage: Codable {
    let comments: [CommentDTO]
    let hasMore: Bool
}

struct CreateCommentRequest: Codable {
    let content: String
    let parentID: UUID?
    let isSpoiler: Bool?
    let season: Int?
    let episode: Int?
}

/// The caller's watch position in a series; both nil = not set.
struct WatchProgressDTO: Codable, Hashable {
    let season: Int?
    let episode: Int?

    var label: String? {
        guard let season, let episode else { return nil }
        return "S\(season) · E\(episode)"
    }

    /// Whether a comment tagged (season, episode) is still ahead of this progress.
    func isBehind(season commentSeason: Int, episode commentEpisode: Int) -> Bool {
        guard let season, let episode else { return true }   // no progress set → gate everything tagged
        if commentSeason != season { return commentSeason > season }
        return commentEpisode > episode
    }
}

struct LikeResult: Codable {
    let likeCount: Int
    let isLiked: Bool
}

struct ReportCommentRequest: Codable {
    let reason: String
}

struct CreateWatchPartyRequest: Codable {
    let inviteeIDs: [UUID]
    let source: String
    let genre: String?
    /// Only deal titles streamable on services everyone in the party has.
    let onlyShared: Bool?
}

struct InviteMoreRequest: Codable {
    let inviteeIDs: [UUID]
}

struct WatchPartyVoteRequest: Codable {
    let imdbID: String
    let vote: Bool
}

struct WatchPartyVoteResult: Codable {
    let party: WatchPartyDTO
    let matchTriggered: Bool
}

// MARK: - Reels

enum ReelRatingValue: String, Codable {
    case up
    case down
}

struct RateReelRequest: Codable {
    let rating: String
    let genres: [String]
}

struct ReelRatingEntry: Codable, Identifiable, Hashable {
    let imdbID: String
    let rating: String

    var id: String { imdbID }
    var value: ReelRatingValue? { ReelRatingValue(rawValue: rating) }
}

struct ReelEntry: Codable, Identifiable, Hashable {
    let imdbID: String
    let title: String
    let year: String?
    let poster: String?
    let trailer: String
    let trailerThumbnail: String?
    let genres: [String]

    var id: String { imdbID }

    /// Extract the YouTube video ID from a variety of URL shapes.
    var youtubeID: String? {
        // youtu.be/<id>
        if let host = URL(string: trailer)?.host, host.contains("youtu.be") {
            return URL(string: trailer)?.lastPathComponent
        }
        // youtube.com/watch?v=<id>
        if let items = URLComponents(string: trailer)?.queryItems,
           let v = items.first(where: { $0.name == "v" })?.value {
            return v
        }
        // youtube.com/embed/<id>
        if let path = URL(string: trailer)?.path, path.contains("/embed/") {
            return URL(string: trailer)?.lastPathComponent
        }
        return nil
    }

    var thumbnailURL: URL? {
        if let t = trailerThumbnail, let url = URL(string: t) { return url }
        if let poster, poster != "N/A", let url = URL(string: poster) { return url }
        return nil
    }
}

struct StreamingSource: Codable, Hashable, Identifiable {
    let name: String
    let type: String
    let price: Double?
    let format: String?
    let webURL: String?
    let iosURL: String?

    var id: String { "\(name)|\(type)|\(format ?? "")" }

    var bestURL: URL? {
        appLink ?? webLink
    }

    /// Deep link that opens the exact title inside the service's iOS app (if installed).
    var appLink: URL? {
        iosURL.flatMap { URL(string: $0) }
    }

    /// Web page for the title; used when the service's app isn't installed.
    var webLink: URL? {
        webURL.flatMap { URL(string: $0) }
    }

    /// Services whose apps support SharePlay (synced playback over FaceTime).
    var supportsSharePlay: Bool {
        let key = name.lowercased().filter { $0.isLetter || $0.isNumber }
        if key == "max" { return true }
        let prefixes = ["appletv", "disney", "hbomax", "hulu", "paramount", "plutotv", "mubi", "showtime"]
        return prefixes.contains { key.hasPrefix($0) }
    }

    var displayType: String {
        switch type.lowercased() {
        case "subscription", "sub": return "Stream"
        case "free":                return "Free"
        case "tve", "tv":           return "TV"
        case "rent":                return "Rent"
        case "buy":                 return "Buy"
        default:                    return type.capitalized
        }
    }

    var typeSortRank: Int {
        switch type.lowercased() {
        case "subscription", "sub": return 0
        case "free":                return 1
        case "tve", "tv":           return 2
        case "rent":                return 3
        case "buy":                 return 4
        default:                    return 5
        }
    }

    /// Whether this source is one of the user's own services ("My services" in the profile).
    func isOn(services: [String]) -> Bool {
        StreamingServiceOptions.matches(sourceName: name, services: services)
    }
}

/// The canonical streaming services a user can mark as "mine" in their profile.
/// Mirrors the server's `StreamingCatalog` — keep the two lists in sync.
enum StreamingServiceOptions {
    static let all: [String] = [
        "Netflix", "Hulu", "Max", "Disney+", "Prime Video", "Apple TV+",
        "Paramount+", "Peacock", "Starz", "AMC+", "Crunchyroll",
        "Tubi", "Pluto TV", "MUBI", "Shudder", "Criterion Channel",
    ]

    /// Normalized aliases per canonical name; matching is exact, or prefix for
    /// aliases ≥4 chars (so "Peacock Premium" matches "Peacock" but "Max" stays exact).
    private static let aliases: [String: [String]] = [
        "Netflix": ["netflix"],
        "Hulu": ["hulu"],
        "Max": ["max", "hbomax", "hbo"],
        "Disney+": ["disney+", "disneyplus"],
        "Prime Video": ["primevideo", "amazonprimevideo", "amazonprime"],
        "Apple TV+": ["appletv+", "appletvplus"],
        "Paramount+": ["paramount+", "paramountplus"],
        "Peacock": ["peacock"],
        "Starz": ["starz"],
        "AMC+": ["amc+", "amcplus"],
        "Crunchyroll": ["crunchyroll"],
        "Tubi": ["tubi", "tubitv"],
        "Pluto TV": ["plutotv"],
        "MUBI": ["mubi"],
        "Shudder": ["shudder"],
        "Criterion Channel": ["criterionchannel", "thecriterionchannel"],
    ]

    /// Keep "+" while normalizing — it distinguishes "Apple TV+" from the
    /// "Apple TV" purchase storefront.
    private static func normalize(_ name: String) -> String {
        name.lowercased().filter { !$0.isWhitespace && $0 != "." }
    }

    static func canonicalName(forSource sourceName: String) -> String? {
        let normalized = normalize(sourceName)
        for (canonical, keys) in aliases {
            for key in keys {
                if normalized == key { return canonical }
                if key.count >= 4 && normalized.hasPrefix(key) { return canonical }
            }
        }
        return nil
    }

    static func matches(sourceName: String, services: [String]) -> Bool {
        guard let canonical = canonicalName(forSource: sourceName) else { return false }
        return services.contains { $0.caseInsensitiveCompare(canonical) == .orderedSame }
    }
}

struct MovieSummary: Codable, Identifiable, Hashable {
    let title: String
    let year: String?
    let imdbID: String
    let type: String?
    let poster: String?

    var id: String { imdbID }

    enum CodingKeys: String, CodingKey {
        case title = "Title"
        case year = "Year"
        case imdbID
        case type = "Type"
        case poster = "Poster"
    }

    var posterURL: URL? {
        guard let poster, poster != "N/A", let url = URL(string: poster) else { return nil }
        return url
    }
}

struct MovieSearchResponse: Codable {
    let search: [MovieSummary]?
    let totalResults: String?
    let response: String?

    enum CodingKeys: String, CodingKey {
        case search = "Search"
        case totalResults
        case response = "Response"
    }

    var movies: [MovieSummary] { search ?? [] }
}

struct MovieDetail: Codable, Identifiable, Hashable {
    let title: String
    let year: String?
    let rated: String?
    let released: String?
    let runtime: String?
    let genre: String?
    let director: String?
    let writer: String?
    let actors: String?
    let plot: String?
    let poster: String?
    let imdbRating: String?
    let imdbID: String
    let streaming: [StreamingSource]?
    let genres: [String]?
    let trailerYouTubeKey: String?
    /// "movie" | "series" — enables series-only features like episode gating.
    var type: String?

    var id: String { imdbID }
    var isSeries: Bool { type?.lowercased() == "series" }

    enum CodingKeys: String, CodingKey {
        case title = "Title"
        case year = "Year"
        case rated = "Rated"
        case released = "Released"
        case runtime = "Runtime"
        case genre = "Genre"
        case director = "Director"
        case writer = "Writer"
        case actors = "Actors"
        case plot = "Plot"
        case poster = "Poster"
        case imdbRating
        case imdbID
        case streaming
        case genres
        case trailerYouTubeKey
        case type
    }

    var posterURL: URL? {
        guard let poster, poster != "N/A", let url = URL(string: poster) else { return nil }
        return url
    }

    var summary: MovieSummary {
        MovieSummary(title: title, year: year, imdbID: imdbID, type: nil, poster: poster)
    }
}
// MARK: - People

struct PersonSummary: Codable, Identifiable, Hashable {
    let tmdbID: Int
    let name: String
    let profileURL: String?
    let knownFor: String?

    var id: Int { tmdbID }
    var profileImageURL: URL? { profileURL.flatMap(URL.init(string:)) }
}

struct PersonSearchResponse: Codable {
    let results: [PersonSummary]
}

/// A cast or crew member on a movie, with the TMDb id for navigation into PersonView.
struct CreditPerson: Codable, Identifiable, Hashable {
    let tmdbID: Int
    let name: String
    let role: String?
    let profileURL: String?

    var id: Int { tmdbID }
    var profileImageURL: URL? { profileURL.flatMap(URL.init(string:)) }
    var personSummary: PersonSummary {
        PersonSummary(tmdbID: tmdbID, name: name, profileURL: profileURL, knownFor: role)
    }
}

struct MovieCredits: Codable, Hashable {
    let cast: [CreditPerson]
    let directors: [CreditPerson]
}

struct PersonMovieCredit: Codable, Identifiable, Hashable {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
    let character: String?
    let job: String?
    let mediaType: String?   // "movie" or "tv" — nil-safe for older responses

    var id: String { imdbID }
    var isTV: Bool { mediaType == "tv" }

    var summary: MovieSummary {
        MovieSummary(title: title, year: year, imdbID: imdbID, type: nil, poster: posterURL)
    }
}

struct PersonMovieCreditsResponse: Codable {
    let results: [PersonMovieCredit]
}

// MARK: - Profiles

struct ProfileDTO: Codable, Hashable {
    let user: UserDTO
    let isSelf: Bool
    let isFriend: Bool
    let savedCount: Int
    let commentCount: Int
    let savedMovies: [SavedMovie]
    let comments: [ProfileCommentDTO]
    let ratings: [ProfileRatingDTO]
}

struct ProfileCommentDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let imdbID: String
    let content: String
    let isSpoiler: Bool
    let createdAt: Date?
}

struct ProfileRatingDTO: Codable, Identifiable, Hashable {
    let imdbID: String
    let rating: String

    var id: String { imdbID }
    var value: ReelRatingValue? { ReelRatingValue(rawValue: rating) }
}

struct UpdateProfileInfoRequest: Codable {
    let bio: String?
    let name: String?
    let interests: [String]?
    let services: [String]?
    let isPublic: Bool?
    let savedVisibility: String?
    let commentsVisibility: String?
    let ratingsVisibility: String?
}

// MARK: - Community chat

struct CommunityMessageDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let authorID: UUID
    let authorName: String
    let content: String
    let createdAt: Date?
    /// Set by history responses; live frames send false — compare `authorID` instead.
    let isMine: Bool
}

// MARK: - Premiere Nights

struct CommunityEventDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let movieTitle: String
    let imdbID: String?
    let posterURL: String?
    let startsAt: Date
    let hostName: String
    let goingCount: Int
    let isGoing: Bool
    let isLive: Bool
    let canDelete: Bool

    var posterAsURL: URL? {
        guard let posterURL, posterURL != "N/A" else { return nil }
        return URL(string: posterURL)
    }
}

struct CreateCommunityEventRequest: Codable {
    let movieTitle: String
    let imdbID: String?
    let posterURL: String?
    let startsAt: Date
}

// MARK: - Taste match & Wrapped

struct TasteMatchDTO: Codable, Hashable {
    let score: Int
    let hasEnoughData: Bool
    let sharedTitleCount: Int
    let sharedInterests: [String]
    let bothLoved: [TasteMatchTitleDTO]
}

struct TasteMatchTitleDTO: Codable, Identifiable, Hashable {
    let imdbID: String
    let title: String
    let poster: String?

    var id: String { imdbID }
    var posterURL: URL? {
        guard let poster, poster != "N/A" else { return nil }
        return URL(string: poster)
    }
}

struct WrappedDTO: Codable, Hashable {
    let year: Int
    let totalWatched: Int
    let totalSaved: Int
    let thumbsUp: Int
    let thumbsDown: Int
    let busiestMonth: String?
    let busiestMonthCount: Int
    let topGenre: String?
    let firstWatch: WrappedTitleDTO?
    let posterWall: [WrappedTitleDTO]
}

struct WrappedTitleDTO: Codable, Identifiable, Hashable {
    let imdbID: String
    let title: String
    let poster: String?
    let date: Date?

    var id: String { imdbID }
    var posterURL: URL? {
        guard let poster, poster != "N/A" else { return nil }
        return URL(string: poster)
    }
}

struct UploadAvatarRequest: Codable {
    let imageBase64: String
}

// MARK: - Messaging

struct MessageMovieDTO: Codable, Hashable {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?

    var posterAsURL: URL? {
        guard let posterURL, posterURL != "N/A" else { return nil }
        return URL(string: posterURL)
    }
}

struct MessageDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let senderID: UUID
    let recipientID: UUID
    let body: String?
    let movie: MessageMovieDTO?
    let isRead: Bool
    let createdAt: Date?
    let isMine: Bool
}

struct ConversationDTO: Codable, Identifiable, Hashable {
    let user: UserDTO
    let lastMessage: MessageDTO
    let unreadCount: Int

    var id: UUID { user.id }
}

struct SendMessageRequest: Codable {
    let body: String?
    let movie: MessageMovieDTO?
}

struct ReportUserRequest: Codable {
    let reason: String
}

// MARK: - Browse feed

struct FeedItem: Codable, Identifiable, Hashable {
    let imdbID: String
    let title: String
    let year: String?
    let poster: String?
    let friendsSaved: Int?
    let friendsWatched: Int?

    var id: String { imdbID }

    enum CodingKeys: String, CodingKey {
        case imdbID
        case title = "Title"
        case year = "Year"
        case poster = "Poster"
        case friendsSaved
        case friendsWatched
    }

    var summary: MovieSummary {
        MovieSummary(title: title, year: year, imdbID: imdbID, type: nil, poster: poster)
    }
}

struct FeedSection: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let kind: String   // "carousel" | "friends"
    let items: [FeedItem]
}

struct FeedResponse: Codable {
    let sections: [FeedSection]
}

