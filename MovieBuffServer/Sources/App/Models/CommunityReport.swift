import Vapor
import Fluent

/// A report raised inside a community (the community itself, a member, or — later —
/// a message/post). Stored for the moderation review queue and emailed to the admin.
final class CommunityReport: Model, @unchecked Sendable {
    static let schema = "community_reports"

    @ID(key: .id) var id: UUID?
    @Parent(key: "community_id") var community: Community
    @Parent(key: "reporter_id") var reporter: User
    /// "community" | "user" | "message" | "post"
    @Field(key: "target_type") var targetType: String
    /// The reported thing's id (e.g. a user UUID or message id), when applicable.
    @OptionalField(key: "target_id") var targetID: String?
    @Field(key: "reason") var reason: String
    /// "open" | "resolved"
    @Field(key: "status") var status: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(
        communityID: Community.IDValue,
        reporterID: User.IDValue,
        targetType: String,
        targetID: String? = nil,
        reason: String,
        status: String = "open"
    ) {
        self.$community.id = communityID
        self.$reporter.id = reporterID
        self.targetType = targetType
        self.targetID = targetID
        self.reason = reason
        self.status = status
    }
}
