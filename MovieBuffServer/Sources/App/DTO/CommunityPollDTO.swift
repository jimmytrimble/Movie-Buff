import Vapor

/// Wire shape for a community poll. Options are sorted by voteCount desc,
/// then createdAt asc, so the leader is always first.
struct PollDTO: Content {
    struct OptionDTO: Content {
        let id: UUID
        let imdbID: String
        let title: String
        let year: String?
        let poster: String?
        let voteCount: Int
        let votedByMe: Bool
    }

    struct WinnerDTO: Content {
        let imdbID: String
        let title: String
        let poster: String?
    }

    let id: UUID
    let question: String
    let closesAt: Date
    let eventAt: Date
    /// "open" | "closed" | "cancelled"
    let status: String
    let totalVotes: Int
    /// The option the caller voted for, if any.
    let myOptionID: UUID?
    /// True when the caller is the community owner, a moderator, or an app admin.
    let canManage: Bool
    let winner: WinnerDTO?
    let options: [OptionDTO]
}

/// Body for `POST /communities/:communityID/polls`.
struct CreatePollRequest: Content {
    struct OptionInput: Content {
        let imdbID: String
        let title: String
        let year: String?
        let poster: String?
    }

    let question: String?
    let closesAt: Date
    let eventAt: Date
    let options: [OptionInput]
}

/// Body for `POST /communities/:communityID/polls/:pollID/options`.
struct AddPollOptionRequest: Content {
    let imdbID: String
    let title: String
    let year: String?
    let poster: String?
}

/// Body for `POST /communities/:communityID/polls/:pollID/vote`.
struct PollVoteRequest: Content {
    let optionID: UUID
}
