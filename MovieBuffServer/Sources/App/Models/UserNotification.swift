import Vapor
import Fluent

/// A persistent in-app notification (moderation alerts, proposal decisions).
/// Unlike pushes these survive until read, so an admin who misses the banner
/// still sees the report in their inbox. `communityID` is a plain UUID, not a
/// foreign key, so the notification outlives a denied (deleted) proposal.
final class UserNotification: Model, @unchecked Sendable {
    static let schema = "user_notifications"

    @ID(key: .id) var id: UUID?
    @Parent(key: "user_id") var user: User
    /// "community_report" | "proposal_review" | "proposal_decision"
    @Field(key: "type") var type: String
    @Field(key: "title") var title: String
    @Field(key: "body") var body: String
    @OptionalField(key: "community_id") var communityID: UUID?
    @Field(key: "is_read") var isRead: Bool
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(userID: User.IDValue, type: String, title: String, body: String, communityID: UUID? = nil) {
        self.$user.id = userID
        self.type = type
        self.title = title
        self.body = body
        self.communityID = communityID
        self.isRead = false
    }
}
