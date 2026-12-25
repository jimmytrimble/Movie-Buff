import Foundation

nonisolated struct User: Codable, Identifiable, Hashable {
    let id: UUID?
    let email: String
    let displayName: String?
    var name: String?
    var interests: [String]?
    /// Streaming services the user subscribes to (canonical `StreamingServiceOptions` names).
    var services: [String]?
    let isPremium: Bool?
    /// App-level moderator; set directly in the server DB. Optional so older
    /// server responses still decode.
    let isAdmin: Bool?
    let subscriptionExpiresAt: Date?
    let subscriptionProvider: String?
    var bio: String?
    var isPublic: Bool?
    /// Opt-in: avatar may appear on friends' Browse feeds beside activity counts.
    var showActivityFaces: Bool?
    var avatarBase64: String?
    var savedVisibility: String?
    var commentsVisibility: String?
    var ratingsVisibility: String?

    var avatarImageData: Data? { avatarBase64.flatMap { Data(base64Encoded: $0) } }
}

/// Who can see a profile section. Raw values match the server.
nonisolated enum ProfileVisibility: String, Codable, CaseIterable, Identifiable {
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

nonisolated struct RegisterRequest: Codable {
    let email: String
    let password: String
    let displayName: String
    let name: String?
    let interests: [String]?
    /// Optional invite code from a friend — invalid codes are silently ignored server-side.
    let referralCode: String?
}

// MARK: - Invite loop (referrals)

/// The signed-in user's invite code and reward progress (`GET /me/referral`).
nonisolated struct ReferralDTO: Codable, Hashable {
    let code: String
    let rewardDays: Int
    let redeemedCount: Int
    let maxRewards: Int
}

// MARK: - Communities

nonisolated struct CommunityReportRequest: Codable {
    let reason: String
    let targetType: String?
    let targetUserID: UUID?
}

nonisolated struct CommunityDTO: Codable, Identifiable, Hashable {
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

// MARK: - Community board (forum)

nonisolated struct CommunityPostDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let title: String
    let body: String
    let authorID: UUID
    let authorName: String
    /// "owner" / "moderator" flair; nil for regular members.
    let authorRole: String?
    let isPinned: Bool
    let likeCount: Int
    let commentCount: Int
    let likedByMe: Bool
    let isMine: Bool
    /// Caller can pin/remove posts here (community moderator/owner or app admin).
    let canModerate: Bool
    /// Optional movie attachment.
    let imdbID: String?
    let movieTitle: String?
    let movieYear: String?
    let moviePoster: String?
    /// Set once the author has edited the post.
    let editedAt: Date?
    let createdAt: Date?

    var attachedMovie: MovieSummary? {
        guard let imdbID, let movieTitle else { return nil }
        return MovieSummary(title: movieTitle, year: movieYear, imdbID: imdbID, type: nil, poster: moviePoster)
    }
}

nonisolated struct CommunityPostCommentDTO: Codable, Identifiable, Hashable {
    let id: UUID
    /// Top-level comment this reply belongs to; nil for top-level comments.
    let parentID: UUID?
    let authorID: UUID
    let authorName: String
    let authorRole: String?
    let body: String
    let likeCount: Int
    let likedByMe: Bool
    let createdAt: Date?
    let isMine: Bool
    let canDelete: Bool
}

nonisolated struct CreateCommunityPostRequest: Codable {
    let title: String
    let body: String
    let imdbID: String?
    let movieTitle: String?
    let movieYear: String?
    let moviePoster: String?
}

nonisolated struct EditCommunityPostRequest: Codable {
    let title: String
    let body: String
}

nonisolated struct CreateCommunityPostCommentRequest: Codable {
    let body: String
    let parentID: UUID?
}

/// A community member with their role, for the members sheet.
nonisolated struct CommunityMemberDTO: Codable, Identifiable, Hashable {
    let userID: UUID
    let displayName: String
    let name: String?
    let role: String
    let avatarBase64: String?
    let joinedAt: Date?

    var id: UUID { userID }
    var avatarImageData: Data? { avatarBase64.flatMap { Data(base64Encoded: $0) } }
}

nonisolated struct UpdateMemberRoleRequest: Codable {
    let role: String
}

/// A user-proposed community gathering votes to go live (Phase 1b).
nonisolated struct CommunityProposalDTO: Codable, Identifiable, Hashable {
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
    /// Moderation review: "pending" | "approved". nil = pending (or older server).
    let reviewStatus: String?

    var isAwaitingReview: Bool { reviewStatus != "approved" }
}

nonisolated struct CreateCommunityProposalRequest: Codable {
    let name: String
    let description: String
    let category: String?
}

/// Starting an open-join watch party inside a community.
nonisolated struct CreateCommunityPartyRequest: Codable {
    let genre: String?
}

// MARK: - Moderation / notifications

/// A persistent in-app notification (moderation alerts to admins, proposal
/// decisions back to creators).
nonisolated struct UserNotificationDTO: Codable, Identifiable, Hashable {
    let id: UUID
    /// "community_report" | "proposal_review" | "proposal_decision"
    /// | "shared_list_request" | "shared_list_accepted"
    let type: String
    let title: String
    let body: String
    let communityID: UUID?
    let isRead: Bool
    let createdAt: Date?
}

/// Admin decision on a proposed community; the reason reaches the creator.
nonisolated struct ReviewProposalRequest: Codable {
    let approve: Bool
    let reason: String
}

// MARK: - Audio rooms

nonisolated struct CommunityRoomDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let title: String
    let status: String
    let hostID: UUID
    let hostName: String
    let isHost: Bool
}

nonisolated struct CreateRoomRequest: Codable {
    let title: String
}

/// Everything needed to connect to LiveKit for a room.
nonisolated struct JoinRoomResponse: Codable, Identifiable {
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

nonisolated struct AuthResponse: Codable {
    let token: String
    let user: User
}

nonisolated struct SavedMovie: Codable, Identifiable, Hashable {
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

nonisolated struct SaveMovieRequest: Codable {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
}

nonisolated struct UserDTO: Codable, Identifiable, Hashable {
    let id: UUID
    /// Only sent for the current user (`/me`); the server omits it for others.
    let email: String?
    let displayName: String?
    let name: String?
    var interests: [String]?
    /// Streaming services the user subscribes to (canonical names from `StreamingServiceOptions`).
    var services: [String]?
    var bio: String?
    var isPublic: Bool?
    /// Opt-in: avatar may appear on friends' Browse feeds beside activity counts.
    var showActivityFaces: Bool?
    var avatarBase64: String?
    var savedVisibility: String?
    var commentsVisibility: String?
    var ratingsVisibility: String?

    var avatarImageData: Data? { avatarBase64.flatMap { Data(base64Encoded: $0) } }

    var displayLabel: String {
        if let name = displayName, !name.isEmpty { return name }
        if let email, !email.isEmpty { return email }
        return "Movie Buff member"
    }
}

nonisolated enum FriendshipStatus: String, Codable, Hashable {
    case pending
    case accepted
    case blocked
}

nonisolated enum FriendDirection: String, Codable, Hashable {
    case incoming
    case outgoing
}

nonisolated struct FriendDTO: Codable, Identifiable, Hashable {
    let friendshipID: UUID
    let user: UserDTO
    let status: FriendshipStatus
    let direction: FriendDirection
    /// When the friendship was accepted (request time for pending rows).
    /// Optional — older servers don't send it.
    let since: Date?

    var id: UUID { friendshipID }

    var displayLabel: String { user.displayLabel }
}

nonisolated struct FriendRequestBody: Codable {
    /// Typed email or display name (manual add flow).
    let email: String?
    /// Direct target from a search result or profile — emails aren't exposed
    /// for other users anymore, so selection flows send the ID.
    let userID: UUID?
}

nonisolated struct ShareMovieRequest: Codable {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
    let message: String?
}

nonisolated struct SharedMovieDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let fromUser: UserDTO
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
    let message: String?
    let isRead: Bool
}

nonisolated struct MyPremiereDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let movieTitle: String
    let imdbID: String?
    let posterURL: String?
    let startsAt: Date
    let communityID: UUID
    let communityName: String
}

nonisolated struct AddSharedListItemRequest: Codable {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
}

nonisolated struct SharedListItemDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
    let addedByID: UUID
    let addedByName: String
    let createdAt: Date?
}

/// Shared-list state with a friend: "none" | "pending" | "declined" | "accepted".
/// Items are only populated once accepted.
nonisolated struct SharedListStateDTO: Codable, Hashable {
    let status: String
    let requestedByMe: Bool
    let items: [SharedListItemDTO]
}

nonisolated struct RespondSharedListRequest: Codable {
    let accept: Bool
}

nonisolated struct UnreadCountResponse: Codable {
    let count: Int
}

nonisolated struct RegisterDeviceTokenRequest: Codable {
    let token: String
    let platform: String
}

nonisolated struct UpdateProfileRequest: Codable {
    let email: String?
    let displayName: String?
    let currentPassword: String?
    let newPassword: String?
}

nonisolated struct ForgotPasswordRequest: Codable {
    let email: String
}

nonisolated struct ResetPasswordRequest: Codable {
    let email: String
    let code: String
    let newPassword: String
}

// MARK: - Watch Party (Movie Match)

nonisolated enum WatchPartySource: String, Codable {
    case shuffle
    case genre
    case all
}

nonisolated enum WatchPartyStatus: String, Codable {
    case lobby      // invites sent; waiting for everyone to mark ready
    case active     // everyone ready — swiping
    case matched
    case ended
}

nonisolated enum WatchPartyParticipantStatus: String, Codable {
    case invited
    case ready
    case declined
    case left
}

nonisolated struct WatchPartyDeckEntry: Codable, Identifiable, Hashable {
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

nonisolated struct WatchPartyParticipantDTO: Codable, Identifiable, Hashable {
    let user: UserDTO
    let status: String
    let isHost: Bool
    let isReady: Bool
    let wantsContinue: Bool

    var id: UUID { user.id }
    var statusEnum: WatchPartyParticipantStatus {
        WatchPartyParticipantStatus(rawValue: status) ?? .invited
    }
    var displayLabel: String { user.displayLabel }
}

nonisolated struct WatchPartyDTO: Codable, Identifiable, Hashable {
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

    var hostLabel: String { host.displayLabel }
}

// MARK: - Comments

nonisolated enum CommentFilter: String, Codable {
    case all
    case friends
}

nonisolated struct CommentDTO: Codable, Identifiable, Hashable {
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

nonisolated struct CommentPage: Codable {
    let comments: [CommentDTO]
    let hasMore: Bool
}

nonisolated struct CreateCommentRequest: Codable {
    let content: String
    let parentID: UUID?
    let isSpoiler: Bool?
    let season: Int?
    let episode: Int?
}

/// The caller's watch position in a series; both nil = not set.
nonisolated struct WatchProgressDTO: Codable, Hashable {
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

nonisolated struct LikeResult: Codable {
    let likeCount: Int
    let isLiked: Bool
}

nonisolated struct ReportCommentRequest: Codable {
    let reason: String
}

nonisolated struct CreateWatchPartyRequest: Codable {
    let inviteeIDs: [UUID]
    let source: String
    let genre: String?
    /// Only deal titles streamable on services everyone in the party has.
    let onlyShared: Bool?
}

nonisolated struct InviteMoreRequest: Codable {
    let inviteeIDs: [UUID]
}

nonisolated struct WatchPartyVoteRequest: Codable {
    let imdbID: String
    let vote: Bool
}

nonisolated struct WatchPartyVoteResult: Codable {
    let party: WatchPartyDTO
    let matchTriggered: Bool
}

// MARK: - Reels

nonisolated enum ReelRatingValue: String, Codable {
    case up
    case down
}

nonisolated struct RateReelRequest: Codable {
    let rating: String
    let genres: [String]
}

nonisolated struct ReelRatingEntry: Codable, Identifiable, Hashable {
    let imdbID: String
    let rating: String

    var id: String { imdbID }
    var value: ReelRatingValue? { ReelRatingValue(rawValue: rating) }
}

/// Envelope for `GET /reels`: the page of reels plus whether the free daily cap
/// (10/day) has been hit. Premium users always get `dailyLimitReached == false`.
nonisolated struct ReelsFeedResponse: Codable {
    let reels: [ReelEntry]
    let dailyLimitReached: Bool
}

nonisolated struct ReelEntry: Codable, Identifiable, Hashable {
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

nonisolated struct StreamingSource: Codable, Hashable, Identifiable {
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
nonisolated enum StreamingServiceOptions {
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

nonisolated struct MovieSummary: Codable, Identifiable, Hashable {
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

nonisolated struct MovieSearchResponse: Codable {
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

nonisolated struct MovieDetail: Codable, Identifiable, Hashable {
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

nonisolated struct PersonSummary: Codable, Identifiable, Hashable {
    let tmdbID: Int
    let name: String
    let profileURL: String?
    let knownFor: String?

    var id: Int { tmdbID }
    var profileImageURL: URL? { profileURL.flatMap(URL.init(string:)) }
}

nonisolated struct PersonSearchResponse: Codable {
    let results: [PersonSummary]
}

/// A cast or crew member on a movie, with the TMDb id for navigation into PersonView.
nonisolated struct CreditPerson: Codable, Identifiable, Hashable {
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

nonisolated struct MovieCredits: Codable, Hashable {
    let cast: [CreditPerson]
    let directors: [CreditPerson]
}

nonisolated struct PersonMovieCredit: Codable, Identifiable, Hashable {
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

nonisolated struct PersonMovieCreditsResponse: Codable {
    let results: [PersonMovieCredit]
}

// MARK: - Profiles

nonisolated struct ProfileDTO: Codable, Hashable {
    let user: UserDTO
    let isSelf: Bool
    let isFriend: Bool
    let savedCount: Int
    let commentCount: Int
    let savedMovies: [SavedMovie]
    let comments: [ProfileCommentDTO]
    let ratings: [ProfileRatingDTO]
}

nonisolated struct ProfileCommentDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let imdbID: String
    let content: String
    let isSpoiler: Bool
    let createdAt: Date?
}

nonisolated struct ProfileRatingDTO: Codable, Identifiable, Hashable {
    let imdbID: String
    let rating: String

    var id: String { imdbID }
    var value: ReelRatingValue? { ReelRatingValue(rawValue: rating) }
}

nonisolated struct UpdateProfileInfoRequest: Codable {
    let bio: String?
    let name: String?
    let interests: [String]?
    let services: [String]?
    let isPublic: Bool?
    /// Opt-in to showing the avatar on friends' feeds beside activity counts.
    let showActivityFaces: Bool?
    let savedVisibility: String?
    let commentsVisibility: String?
    let ratingsVisibility: String?
}

// MARK: - Community chat

nonisolated struct CommunityMessageDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let authorID: UUID
    let authorName: String
    let content: String
    let createdAt: Date?
    /// Set by history responses; live frames send false — compare `authorID` instead.
    let isMine: Bool
}

// MARK: - Community structure (channels, currently watching, milestones)

/// One chat room. `id == nil` is the built-in Lobby (pre-structure messages).
nonisolated struct CommunityChannelDTO: Codable, Identifiable, Hashable {
    let id: UUID?
    let name: String
    let emoji: String
    let sortOrder: Int
    let messageCount: Int
}

/// One discussion thread under a milestone (backed by a board post).
nonisolated struct CommunityThreadDTO: Codable, Identifiable, Hashable {
    let postID: UUID
    let title: String
    let commentCount: Int

    var id: UUID { postID }
}

nonisolated struct CommunityMilestoneDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let title: String
    /// Optional display date, "yyyy-MM-dd".
    let date: String?
    let sortOrder: Int
    let threads: [CommunityThreadDTO]
}

nonisolated struct CurrentlyWatchingDTO: Codable, Hashable {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?

    var posterAsURL: URL? {
        guard let posterURL, posterURL != "N/A" else { return nil }
        return URL(string: posterURL)
    }

    var summary: MovieSummary {
        MovieSummary(title: title, year: year, imdbID: imdbID, type: nil, poster: posterURL)
    }
}

/// The whole customizable layout of a community in one response.
nonisolated struct CommunityStructureDTO: Codable, Hashable {
    let channels: [CommunityChannelDTO]
    let currentlyWatching: CurrentlyWatchingDTO?
    let milestones: [CommunityMilestoneDTO]
    /// Caller is the owner or a moderator and may customize the layout.
    let canEdit: Bool
}

nonisolated struct CreateChannelRequest: Codable {
    let name: String
    let emoji: String?
}

nonisolated struct UpdateChannelRequest: Codable {
    let name: String?
    let emoji: String?
    let sortOrder: Int?
}

/// nil / empty imdbID clears the card.
nonisolated struct SetCurrentlyWatchingRequest: Codable {
    let imdbID: String?
}

nonisolated struct CreateMilestoneRequest: Codable {
    let title: String
    let date: String?   // "yyyy-MM-dd"
}

nonisolated struct UpdateMilestoneRequest: Codable {
    let title: String?
    let date: String?
    let sortOrder: Int?
}

nonisolated struct CreateThreadRequest: Codable {
    let title: String
}

// MARK: - Premiere Nights

nonisolated struct CommunityEventDTO: Codable, Identifiable, Hashable {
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

nonisolated struct CreateCommunityEventRequest: Codable {
    let movieTitle: String
    let imdbID: String?
    let posterURL: String?
    let startsAt: Date
}

// MARK: - Weekly community polls

/// One votable movie in a community poll. Options arrive pre-sorted by votes.
nonisolated struct PollOptionDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let imdbID: String
    let title: String
    let year: String?
    let poster: String?
    let voteCount: Int
    let votedByMe: Bool

    var posterURL: URL? {
        guard let poster, poster != "N/A" else { return nil }
        return URL(string: poster)
    }
}

/// The winning title of a closed poll.
nonisolated struct PollWinnerDTO: Codable, Hashable {
    let imdbID: String
    let title: String
    let poster: String?

    var posterURL: URL? {
        guard let poster, poster != "N/A" else { return nil }
        return URL(string: poster)
    }
}

/// A community's weekly "what are we watching" poll.
nonisolated struct PollDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let question: String
    let closesAt: Date
    let eventAt: Date
    /// "open" | "closed" | "cancelled"
    let status: String
    let totalVotes: Int
    /// The option the caller voted for, if any.
    let myOptionID: UUID?
    /// Caller can cancel the poll (creator/mods).
    let canManage: Bool
    let winner: PollWinnerDTO?
    let options: [PollOptionDTO]

    var isOpen: Bool { status == "open" }
    var isClosed: Bool { status == "closed" }
}

/// A movie added as a poll option (creation + member suggestions).
nonisolated struct CreatePollOptionRequest: Codable {
    let imdbID: String
    let title: String
    let year: String?
    let poster: String?
}

nonisolated struct CreatePollRequest: Codable {
    let question: String?
    let closesAt: Date
    let eventAt: Date
    let options: [CreatePollOptionRequest]
}

nonisolated struct VotePollRequest: Codable {
    let optionID: UUID
}

// MARK: - Taste match & Wrapped

nonisolated struct TasteMatchDTO: Codable, Hashable {
    let score: Int
    let hasEnoughData: Bool
    let sharedTitleCount: Int
    let sharedInterests: [String]
    let bothLoved: [TasteMatchTitleDTO]
}

nonisolated struct TasteMatchTitleDTO: Codable, Identifiable, Hashable {
    let imdbID: String
    let title: String
    let poster: String?

    var id: String { imdbID }
    var posterURL: URL? {
        guard let poster, poster != "N/A" else { return nil }
        return URL(string: poster)
    }
}

nonisolated struct WrappedDTO: Codable, Hashable {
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

nonisolated struct WrappedTitleDTO: Codable, Identifiable, Hashable {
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

nonisolated struct UploadAvatarRequest: Codable {
    let imageBase64: String
}

// MARK: - Messaging

nonisolated struct MessageMovieDTO: Codable, Hashable {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?

    var posterAsURL: URL? {
        guard let posterURL, posterURL != "N/A" else { return nil }
        return URL(string: posterURL)
    }
}

nonisolated struct MessageDTO: Codable, Identifiable, Hashable {
    let id: UUID
    let senderID: UUID
    let recipientID: UUID
    let body: String?
    let movie: MessageMovieDTO?
    let isRead: Bool
    let createdAt: Date?
    let isMine: Bool
}

nonisolated struct ConversationDTO: Codable, Identifiable, Hashable {
    let user: UserDTO
    let lastMessage: MessageDTO
    let unreadCount: Int

    var id: UUID { user.id }
}

nonisolated struct SendMessageRequest: Codable {
    let body: String?
    let movie: MessageMovieDTO?
}

nonisolated struct ReportUserRequest: Codable {
    let reason: String
}

// MARK: - Browse feed

nonisolated struct FeedItem: Codable, Identifiable, Hashable {
    let imdbID: String
    let title: String
    let year: String?
    let poster: String?
    let friendsSaved: Int?
    let friendsWatched: Int?
    /// Up to two base64 avatars of friends who opted in to activity faces.
    let friendFaces: [String]?

    var id: String { imdbID }

    enum CodingKeys: String, CodingKey {
        case imdbID
        case title = "Title"
        case year = "Year"
        case poster = "Poster"
        case friendsSaved
        case friendsWatched
        case friendFaces
    }

    var summary: MovieSummary {
        MovieSummary(title: title, year: year, imdbID: imdbID, type: nil, poster: poster)
    }

    var friendFaceData: [Data] {
        (friendFaces ?? []).compactMap { Data(base64Encoded: $0) }
    }
}

nonisolated struct FeedSection: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let kind: String   // "carousel" | "friends"
    let items: [FeedItem]
}

nonisolated struct FeedResponse: Codable {
    let sections: [FeedSection]
}

// MARK: - The Daily Buff (daily movie guessing game)

nonisolated struct GameClueDTO: Codable, Hashable {
    let type: String      // "emoji_genre" | "year" | "plot" | "cast" | "director_lead" | "poster"
    let label: String     // display label comes from the server
    let text: String?
    let imageURL: String?

    var imageURLValue: URL? {
        guard let imageURL, !imageURL.isEmpty else { return nil }
        return URL(string: imageURL)
    }
}

nonisolated struct GameGuessDTO: Codable, Hashable {
    let imdbID: String
    let title: String
    let correct: Bool
    // Hot & Cold fields — optional so pre-rework responses still decode.
    /// 0–100 closeness to the answer (100 = the answer itself).
    let score: Int?
    /// "Freezing" | "Cold" | "Warm" | "Hot" | "Scorching" | "Bullseye" | "Unknown"
    let band: String?
    let facets: [GameFacetDTO]?
    let poster: String?

    var posterURL: URL? {
        guard let poster, poster != "N/A" else { return nil }
        return URL(string: poster)
    }
}

/// One per-facet feedback chip for a Hot & Cold guess.
nonisolated struct GameFacetDTO: Codable, Hashable {
    let label: String    // "Genre" | "Era" | "Director" | "Cast" | "Story" | "Format"
    let match: String    // "full" | "partial" | "none"
    let detail: String?  // e.g. "Comedy, Drama" or "3 years off"
}

nonisolated struct GameAnswerDTO: Codable, Hashable {
    let imdbID: String
    let title: String
    let year: String?
    let poster: String?

    var posterURL: URL? {
        guard let poster, poster != "N/A" else { return nil }
        return URL(string: poster)
    }

    var summary: MovieSummary {
        MovieSummary(title: title, year: year, imdbID: imdbID, type: nil, poster: poster)
    }
}

nonisolated struct GameStatsDTO: Codable, Hashable {
    let played: Int
    let won: Int
    let maxStreak: Int
    /// Six ints — wins by number of attempts used (index 0 = won in 1).
    let distribution: [Int]
}

nonisolated struct GameStateDTO: Codable, Hashable {
    let date: String      // "yyyy-MM-dd"
    let number: Int
    let status: String    // "playing" | "won" | "lost"
    let attemptsLeft: Int
    let guesses: [GameGuessDTO]
    let clues: [GameClueDTO]
    /// Present only once the game is finished.
    let answer: GameAnswerDTO?
    /// Hot & Cold guess budget (nil on pre-rework servers → assume classic 6).
    let guessCap: Int?
    let streak: Int
    let stats: GameStatsDTO

    var isFinished: Bool { status != "playing" }
    var won: Bool { status == "won" }
    var attemptsUsed: Int { guesses.count }
    /// Effective guess budget for display.
    var cap: Int { guessCap ?? 6 }
}

nonisolated struct GameFriendResultDTO: Codable, Identifiable, Hashable {
    let user: UserDTO
    let attempts: Int
    let won: Bool

    var id: UUID { user.id }
}

nonisolated struct GameArchiveEntryDTO: Codable, Identifiable, Hashable {
    let date: String      // "yyyy-MM-dd"
    let number: Int
    let status: String    // "won" | "lost" | "unplayed"
    let attempts: Int?

    var id: String { date }
}

