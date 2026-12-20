import Vapor
import Fluent

/// The shared watchlist ("Our List") between two friends, as an explicit
/// opt-in: one friend requests it, the other accepts before any items can be
/// added — so nobody collects shared lists they never asked for. The pair is
/// normalized like `SharedListItem` so each friendship has at most one list.
final class SharedList: Model, @unchecked Sendable {
    static let schema = "shared_lists"

    enum Status: String, Codable {
        case pending
        case accepted
        /// Kept (not deleted) so the requester can't spam fresh invites; the
        /// decliner can revive the list from their side, which counts as
        /// mutual consent and accepts it immediately.
        case declined
    }

    @ID(key: .id) var id: UUID?
    @Parent(key: "user_a") var userA: User
    @Parent(key: "user_b") var userB: User
    /// Who sent the invite — the *other* member is the one who may accept.
    @Parent(key: "requested_by") var requestedBy: User
    @Field(key: "status") var status: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @Timestamp(key: "updated_at", on: .update) var updatedAt: Date?

    init() {}

    init(pair: (User.IDValue, User.IDValue), requestedByID: User.IDValue, status: Status = .pending) {
        let (a, b) = SharedListItem.normalizedPair(pair.0, pair.1)
        self.$userA.id = a
        self.$userB.id = b
        self.$requestedBy.id = requestedByID
        self.status = status.rawValue
    }

    var isAccepted: Bool { status == Status.accepted.rawValue }
}
