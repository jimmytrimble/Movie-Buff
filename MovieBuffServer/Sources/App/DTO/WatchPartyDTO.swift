import Vapor

struct WatchPartyDeckEntry: Content, Codable {
    let imdbID: String
    let title: String
    let year: String?
    let type: String?
    let poster: String?
}

struct CreateWatchPartyRequest: Content {
    let inviteeIDs: [UUID]      // 1...7 — host plus invitees is capped at 8
    let source: String         // "shuffle" | "genre" | "all"
    let genre: String?         // required when source == "genre"
}

struct InviteMoreRequest: Content {
    let inviteeIDs: [UUID]
}

struct WatchPartyParticipantDTO: Content {
    let user: UserDTO
    let status: String         // invited | ready | declined | left
    let isHost: Bool
    let isReady: Bool
    let wantsContinue: Bool
}

struct WatchPartyDTO: Content {
    let id: UUID
    let host: UserDTO
    let participants: [WatchPartyParticipantDTO]
    let source: String
    let genre: String?
    let status: String
    let deck: [WatchPartyDeckEntry]
    let matchedImdbID: String?
    /// The current user's own participant status (invited | ready | …).
    let myStatus: String
    /// Whether the current user hosts this party.
    let isHost: Bool
    /// Whether the current user has opted to keep swiping after a match.
    let iWantContinue: Bool
    /// Which imdbIDs the *current* user has already voted on (so client can resume).
    let myVotedImdbIDs: [String]
    let createdAt: Date?
}

struct WatchPartyVoteRequest: Content {
    let imdbID: String
    let vote: Bool     // true = yes / right swipe
}

struct WatchPartyVoteResult: Content {
    /// The freshly updated session.
    let party: WatchPartyDTO
    /// True if this vote created the match (everyone else had also voted yes).
    let matchTriggered: Bool
}
