import Vapor
import Fluent

enum CommunityRole: String, Codable {
    case owner
    case moderator
    case member
}

enum CommunityMemberStatus: String, Codable {
    case active
    case banned
}

/// A user's membership in a community. The owner is a member too (role == owner).
final class CommunityMembership: Model, @unchecked Sendable {
    static let schema = "community_memberships"

    @ID(key: .id) var id: UUID?
    @Parent(key: "community_id") var community: Community
    @Parent(key: "user_id") var user: User
    @Field(key: "role") var role: String
    @Field(key: "status") var status: String
    /// Set when the member accepts the community guidelines (gate for posting/chatting).
    @OptionalField(key: "accepted_guidelines_at") var acceptedGuidelinesAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(
        communityID: Community.IDValue,
        userID: User.IDValue,
        role: CommunityRole = .member,
        status: CommunityMemberStatus = .active,
        acceptedGuidelinesAt: Date? = nil
    ) {
        self.$community.id = communityID
        self.$user.id = userID
        self.role = role.rawValue
        self.status = status.rawValue
        self.acceptedGuidelinesAt = acceptedGuidelinesAt
    }
}
