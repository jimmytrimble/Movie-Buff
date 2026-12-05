import Vapor
import Fluent

/// A report filed against a user for abusive behavior. Stored for moderation review.
final class UserReport: Model, @unchecked Sendable {
    static let schema = "user_reports"

    @ID(key: .id) var id: UUID?
    @Parent(key: "reporter_id") var reporter: User
    @Parent(key: "reported_id") var reported: User
    @Field(key: "reason") var reason: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(reporterID: User.IDValue, reportedID: User.IDValue, reason: String) {
        self.$reporter.id = reporterID
        self.$reported.id = reportedID
        self.reason = reason
    }
}
