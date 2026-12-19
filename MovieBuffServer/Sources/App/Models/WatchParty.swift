import Vapor
import Fluent

enum WatchPartySource: String, Codable {
    case shuffle
    case genre
    case all
}

enum WatchPartyStatus: String, Codable {
    case lobby      // invites sent; waiting for participants to mark ready
    case active     // everyone ready — swiping
    case matched    // a title everyone swiped right on was found
    case ended
}

/// A participant's state within a party. The host is a participant too (ready + isHost).
enum WatchPartyParticipantStatus: String, Codable {
    case invited    // notified, hasn't joined yet
    case ready      // tapped "I'm Ready" (host is ready on create)
    case declined   // turned the invite down
    case left       // joined then left an active party
}

final class WatchParty: Model, @unchecked Sendable {
    static let schema = "watch_parties"

    @ID(key: .id) var id: UUID?
    @Parent(key: "host_id") var host: User
    @Field(key: "source") var source: String
    @OptionalField(key: "genre") var genre: String?
    @Field(key: "deck_json") var deckJSON: String
    /// True when the deck was restricted to services every participant has ("Tonight" mode).
    @OptionalField(key: "only_shared") var onlyShared: Bool?
    /// Set when this is a community party — open for any active community member to join.
    @OptionalParent(key: "community_id") var community: Community?
    @Field(key: "status") var status: String
    @OptionalField(key: "matched_imdb_id") var matchedImdbID: String?
    @Children(for: \.$party) var participants: [WatchPartyParticipant]
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @Timestamp(key: "updated_at", on: .update) var updatedAt: Date?

    init() {}

    init(
        hostID: User.IDValue,
        source: WatchPartySource,
        genre: String?,
        deckJSON: String,
        onlyShared: Bool = false,
        communityID: Community.IDValue? = nil
    ) {
        self.$host.id = hostID
        self.source = source.rawValue
        self.genre = genre
        self.deckJSON = deckJSON
        self.onlyShared = onlyShared
        self.$community.id = communityID
        self.status = WatchPartyStatus.lobby.rawValue
    }
}

final class WatchPartyParticipant: Model, @unchecked Sendable {
    static let schema = "watch_party_participants"

    @ID(key: .id) var id: UUID?
    @Parent(key: "party_id") var party: WatchParty
    @Parent(key: "user_id") var user: User
    @Field(key: "status") var status: String
    @Field(key: "is_host") var isHost: Bool
    @Field(key: "wants_continue") var wantsContinue: Bool
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(
        partyID: WatchParty.IDValue,
        userID: User.IDValue,
        status: WatchPartyParticipantStatus,
        isHost: Bool
    ) {
        self.$party.id = partyID
        self.$user.id = userID
        self.status = status.rawValue
        self.isHost = isHost
        self.wantsContinue = false
    }
}

final class WatchPartyVote: Model, @unchecked Sendable {
    static let schema = "watch_party_votes"

    @ID(key: .id) var id: UUID?
    @Parent(key: "party_id") var party: WatchParty
    @Parent(key: "user_id") var user: User
    @Field(key: "imdb_id") var imdbID: String
    @Field(key: "vote") var vote: Bool
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(partyID: WatchParty.IDValue, userID: User.IDValue, imdbID: String, vote: Bool) {
        self.$party.id = partyID
        self.$user.id = userID
        self.imdbID = imdbID
        self.vote = vote
    }
}
