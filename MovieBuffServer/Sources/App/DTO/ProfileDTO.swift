import Vapor

/// Who can see a given profile section. Combined with the overall `isPublic`
/// gate: a viewer must first be allowed to view the profile at all, then each
/// section is additionally filtered by its own visibility.
enum ProfileVisibility: String, Content, CaseIterable {
    case `private`   // only the owner
    case friends     // owner + accepted friends
    case `public`    // anyone who can view the profile

    /// Whether a viewer with the given relationship may see a section at this level.
    func allows(isSelf: Bool, isFriend: Bool) -> Bool {
        switch self {
        case .private: return isSelf
        case .friends: return isSelf || isFriend
        case .public:  return true
        }
    }

    static func parse(_ raw: String) -> ProfileVisibility {
        ProfileVisibility(rawValue: raw) ?? .friends
    }
}

/// A user's full profile: identity + bio + visibility (via `UserDTO`), plus the
/// content they've produced. Returned for the signed-in user and for other users
/// the caller is allowed to see (self, accepted friend, or a public profile).
struct ProfileDTO: Content {
    let user: UserDTO
    let isSelf: Bool
    let isFriend: Bool
    let savedCount: Int
    let commentCount: Int
    let savedMovies: [SavedMovieDTO]
    let comments: [ProfileCommentDTO]
    let ratings: [ProfileRatingDTO]
}

/// A comment the profile owner left on a movie/show.
struct ProfileCommentDTO: Content {
    let id: UUID
    let imdbID: String
    let content: String
    let isSpoiler: Bool
    let createdAt: Date?
}

/// A thumbs up/down the profile owner gave a trailer.
struct ProfileRatingDTO: Content {
    let imdbID: String
    let rating: String   // "up" | "down"
}

/// PATCH /profile/me — edit the general-profile fields. Both optional so the
/// client can update either independently.
struct UpdateProfileInfoRequest: Content {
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

/// PUT /profile/me/avatar — the client downscales to ~256px JPEG and sends the
/// base64 bytes.
struct UploadAvatarRequest: Content {
    let imageBase64: String
}

// MARK: - Taste match

/// GET /profile/:userID/taste-match — how compatible the caller's taste is with
/// another user's, from library overlap + trailer-rating agreement + shared interests.
struct TasteMatchDTO: Content {
    /// 1–99 compatibility score (never 0 or 100 — taste isn't that exact).
    let score: Int
    /// False when neither user has enough activity to compare.
    let hasEnoughData: Bool
    /// How many titles appear in both users' libraries (watched + saved).
    let sharedTitleCount: Int
    let sharedInterests: [String]
    /// Up to 6 titles both users loved, honoring the other user's visibility settings.
    let bothLoved: [TasteMatchTitleDTO]
}

struct TasteMatchTitleDTO: Content {
    let imdbID: String
    let title: String
    let poster: String?
}

// MARK: - Wrapped

/// GET /profile/me/wrapped?year= — the caller's year-in-review stats.
struct WrappedDTO: Content {
    let year: Int
    let totalWatched: Int
    let totalSaved: Int
    let thumbsUp: Int
    let thumbsDown: Int
    let busiestMonth: String?
    let busiestMonthCount: Int
    let topGenre: String?
    let firstWatch: WrappedTitleDTO?
    /// Up to 6 recent posters from the year, for the card's collage.
    let posterWall: [WrappedTitleDTO]
}

struct WrappedTitleDTO: Content {
    let imdbID: String
    let title: String
    let poster: String?
    let date: Date?
}
