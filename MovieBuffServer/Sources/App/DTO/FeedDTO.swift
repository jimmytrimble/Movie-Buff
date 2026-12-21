import Vapor

/// One movie in a feed section. Keys match the OMDB-style shape the client already
/// decodes into `MovieSummary`, plus optional anonymous friend-activity counts.
struct FeedItemDTO: Content {
    let imdbID: String
    let title: String
    let year: String?
    let poster: String?
    let friendsSaved: Int?
    let friendsWatched: Int?
    /// Up to two base64 JPEG avatars of friends who engaged with this title AND
    /// opted in (`users.show_activity_faces`). Absent otherwise.
    let friendFaces: [String]?

    enum CodingKeys: String, CodingKey {
        case imdbID
        case title = "Title"
        case year = "Year"
        case poster = "Poster"
        case friendsSaved
        case friendsWatched
        case friendFaces
    }

    init(
        imdbID: String,
        title: String,
        year: String?,
        poster: String?,
        friendsSaved: Int? = nil,
        friendsWatched: Int? = nil,
        friendFaces: [String]? = nil
    ) {
        self.imdbID = imdbID
        self.title = title
        self.year = year
        self.poster = poster
        self.friendsSaved = friendsSaved
        self.friendsWatched = friendsWatched
        self.friendFaces = friendFaces
    }
}

struct FeedSectionDTO: Content {
    let id: String
    let title: String
    let kind: String   // "carousel" | "friends"
    let items: [FeedItemDTO]
}

struct FeedResponse: Content {
    let sections: [FeedSectionDTO]
}
