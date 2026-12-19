import Vapor
import Fluent

final class Comment: Model, @unchecked Sendable {
    static let schema = "comments"

    @ID(key: .id) var id: UUID?
    @Field(key: "imdb_id") var imdbID: String
    @Parent(key: "user_id") var user: User
    @OptionalParent(key: "parent_id") var parent: Comment?
    @Field(key: "content") var content: String
    @Field(key: "is_spoiler") var isSpoiler: Bool
    /// For series: the season/episode this comment discusses. Readers whose watch
    /// progress is behind this point see the comment gated.
    @OptionalField(key: "season") var season: Int?
    @OptionalField(key: "episode") var episode: Int?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @Timestamp(key: "updated_at", on: .update) var updatedAt: Date?

    init() {}

    init(
        imdbID: String,
        userID: User.IDValue,
        content: String,
        parentID: Comment.IDValue? = nil,
        isSpoiler: Bool = false,
        season: Int? = nil,
        episode: Int? = nil
    ) {
        self.imdbID = imdbID
        self.$user.id = userID
        self.content = content
        self.$parent.id = parentID
        self.isSpoiler = isSpoiler
        self.season = season
        self.episode = episode
    }
}
