import Vapor
import Fluent

enum CommunityPollStatus: String, Codable {
    case open
    case closed
    case cancelled
}

/// A weekly "what are we watching?" poll inside a community. When `closesAt`
/// passes, the scheduler picks the winner and creates a `CommunityEvent`
/// (premiere night) at `eventAt`.
final class CommunityPoll: Model, @unchecked Sendable {
    static let schema = "community_polls"

    @ID(key: .id) var id: UUID?
    @Parent(key: "community_id") var community: Community
    @Field(key: "question") var question: String
    /// Voting ends at this moment; the scheduler closes the poll shortly after.
    @Field(key: "closes_at") var closesAt: Date
    /// When the resulting premiere night will happen.
    @Field(key: "event_at") var eventAt: Date
    /// "open" | "closed" | "cancelled"
    @Field(key: "status") var status: String
    @OptionalField(key: "winner_imdb_id") var winnerIMDbID: String?
    @OptionalField(key: "winner_title") var winnerTitle: String?
    @OptionalField(key: "winner_poster") var winnerPoster: String?
    @Parent(key: "created_by") var creator: User
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @Timestamp(key: "updated_at", on: .update) var updatedAt: Date?

    @Children(for: \.$poll) var options: [CommunityPollOption]

    init() {}

    init(
        communityID: Community.IDValue,
        question: String,
        closesAt: Date,
        eventAt: Date,
        createdBy: User.IDValue,
        status: CommunityPollStatus = .open
    ) {
        self.$community.id = communityID
        self.question = question
        self.closesAt = closesAt
        self.eventAt = eventAt
        self.status = status.rawValue
        self.$creator.id = createdBy
    }
}

/// One movie/show candidate in a poll. Unique per (poll, imdbID).
final class CommunityPollOption: Model, @unchecked Sendable {
    static let schema = "community_poll_options"

    @ID(key: .id) var id: UUID?
    @Parent(key: "poll_id") var poll: CommunityPoll
    @Field(key: "imdb_id") var imdbID: String
    @Field(key: "title") var title: String
    @OptionalField(key: "year") var year: String?
    @OptionalField(key: "poster") var poster: String?
    @Parent(key: "added_by") var addedBy: User
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(
        pollID: CommunityPoll.IDValue,
        imdbID: String,
        title: String,
        year: String?,
        poster: String?,
        addedBy: User.IDValue
    ) {
        self.$poll.id = pollID
        self.imdbID = imdbID
        self.title = title
        self.year = year
        self.poster = poster
        self.$addedBy.id = addedBy
    }
}

/// One vote per user per poll (unique constraint); revoting moves the vote.
final class CommunityPollVote: Model, @unchecked Sendable {
    static let schema = "community_poll_votes"

    @ID(key: .id) var id: UUID?
    @Parent(key: "poll_id") var poll: CommunityPoll
    @Parent(key: "option_id") var option: CommunityPollOption
    @Parent(key: "user_id") var user: User
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(pollID: CommunityPoll.IDValue, optionID: CommunityPollOption.IDValue, userID: User.IDValue) {
        self.$poll.id = pollID
        self.$option.id = optionID
        self.$user.id = userID
    }
}
