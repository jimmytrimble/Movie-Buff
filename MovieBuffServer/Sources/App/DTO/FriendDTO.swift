import Vapor

struct FriendRequestBody: Content {
    /// Email or display name typed by the user. Optional now that search
    /// results no longer expose emails — selection flows send `userID`.
    let email: String?
    /// Direct target from a search result or profile.
    let userID: UUID?
}

struct FriendDTO: Content {
    let friendshipID: UUID
    let user: UserDTO
    let status: FriendshipStatus
    let direction: Direction
    /// When the friendship was last advanced — acceptance time for accepted
    /// rows, request time for pending ones. Feeds the client's
    /// "recently added" sort.
    let since: Date?

    enum Direction: String, Content {
        case outgoing
        case incoming
    }
}

struct ShareMovieRequest: Content {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
    let message: String?
}

struct SharedMovieDTO: Content {
    let id: UUID
    let fromUser: UserDTO
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
    let message: String?
    let isRead: Bool
    let sharedAt: Date?
}

struct UnreadShareCountDTO: Content {
    let count: Int
}

struct AddSharedListItemRequest: Content {
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
}

struct SharedListItemDTO: Content {
    let id: UUID
    let imdbID: String
    let title: String
    let year: String?
    let posterURL: String?
    let addedByID: UUID
    let addedByName: String
    let createdAt: Date?
}

/// The full state of the shared list between the caller and a friend:
/// "none" (never started), "pending" (invite awaiting the other's approval),
/// or "accepted" (live — items populated).
struct SharedListStateDTO: Content {
    let status: String
    /// For "pending": whether the caller sent the invite (vs. needs to respond).
    let requestedByMe: Bool
    let items: [SharedListItemDTO]
}

struct RespondSharedListRequest: Content {
    let accept: Bool
}
