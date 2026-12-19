import Vapor
import Fluent

/// A scheduled "Premiere Night" inside a community: everyone presses play on the
/// same title at the same time, with the community's audio rooms as the lobby.
final class CommunityEvent: Model, @unchecked Sendable {
    static let schema = "community_events"

    @ID(key: .id) var id: UUID?
    @Parent(key: "community_id") var community: Community
    @Parent(key: "creator_id") var creator: User
    /// The movie/show being premiered.
    @Field(key: "movie_title") var movieTitle: String
    @OptionalField(key: "imdb_id") var imdbID: String?
    @OptionalField(key: "poster_url") var posterURL: String?
    @Field(key: "starts_at") var startsAt: Date
    /// When the "starting now" push was sent (nil = not yet).
    @OptionalField(key: "notified_at") var notifiedAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    @Children(for: \.$event) var rsvps: [CommunityEventRSVP]

    init() {}

    init(communityID: Community.IDValue, creatorID: User.IDValue,
         movieTitle: String, imdbID: String?, posterURL: String?, startsAt: Date) {
        self.$community.id = communityID
        self.$creator.id = creatorID
        self.movieTitle = movieTitle
        self.imdbID = imdbID
        self.posterURL = posterURL
        self.startsAt = startsAt
    }

    /// An event counts as "live" from start time until this many hours later.
    static let liveWindow: TimeInterval = 4 * 60 * 60
}

final class CommunityEventRSVP: Model, @unchecked Sendable {
    static let schema = "community_event_rsvps"

    @ID(key: .id) var id: UUID?
    @Parent(key: "event_id") var event: CommunityEvent
    @Parent(key: "user_id") var user: User
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(eventID: CommunityEvent.IDValue, userID: User.IDValue) {
        self.$event.id = eventID
        self.$user.id = userID
    }
}
