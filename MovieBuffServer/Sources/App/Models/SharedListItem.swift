import Vapor
import Fluent

/// One movie on the shared watchlist between two friends ("Our List"). The pair is
/// normalized (userA < userB by UUID string) so each friendship has exactly one list
/// regardless of who adds — a unique index on (user_a, user_b, imdb_id) dedupes.
final class SharedListItem: Model, @unchecked Sendable {
    static let schema = "shared_list_items"

    @ID(key: .id) var id: UUID?
    @Parent(key: "user_a") var userA: User
    @Parent(key: "user_b") var userB: User
    /// Which of the two added it (for the "added by" label).
    @Parent(key: "added_by") var addedBy: User
    @Field(key: "imdb_id") var imdbID: String
    @Field(key: "title") var title: String
    @OptionalField(key: "year") var year: String?
    @OptionalField(key: "poster_url") var posterURL: String?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(
        pair: (User.IDValue, User.IDValue),
        addedByID: User.IDValue,
        imdbID: String,
        title: String,
        year: String?,
        posterURL: String?
    ) {
        let (a, b) = Self.normalizedPair(pair.0, pair.1)
        self.$userA.id = a
        self.$userB.id = b
        self.$addedBy.id = addedByID
        self.imdbID = imdbID
        self.title = title
        self.year = year
        self.posterURL = posterURL
    }

    /// Canonical ordering so (me, friend) and (friend, me) land on the same row.
    static func normalizedPair(_ a: User.IDValue, _ b: User.IDValue) -> (User.IDValue, User.IDValue) {
        a.uuidString < b.uuidString ? (a, b) : (b, a)
    }
}
