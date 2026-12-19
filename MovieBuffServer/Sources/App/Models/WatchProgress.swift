import Vapor
import Fluent

/// How far a user has watched into a series ("I'm on S2 E5"). Drives spoiler-safe
/// episode gating in discussions: comments tagged beyond this point stay hidden.
final class WatchProgress: Model, @unchecked Sendable {
    static let schema = "watch_progress"

    @ID(key: .id) var id: UUID?
    @Parent(key: "user_id") var user: User
    @Field(key: "imdb_id") var imdbID: String
    @Field(key: "season") var season: Int
    @Field(key: "episode") var episode: Int
    @Timestamp(key: "updated_at", on: .update) var updatedAt: Date?

    init() {}

    init(userID: User.IDValue, imdbID: String, season: Int, episode: Int) {
        self.$user.id = userID
        self.imdbID = imdbID
        self.season = season
        self.episode = episode
    }
}
