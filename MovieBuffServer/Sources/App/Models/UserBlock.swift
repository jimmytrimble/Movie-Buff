import Vapor
import Fluent

/// One user blocking another. Independent of friendship, so anyone can be blocked.
/// A block hides the blocked user's content from the blocker and prevents contact
/// in either direction.
final class UserBlock: Model, @unchecked Sendable {
    static let schema = "user_blocks"

    @ID(key: .id) var id: UUID?
    @Parent(key: "blocker_id") var blocker: User
    @Parent(key: "blocked_id") var blocked: User
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(blockerID: User.IDValue, blockedID: User.IDValue) {
        self.$blocker.id = blockerID
        self.$blocked.id = blockedID
    }
}
