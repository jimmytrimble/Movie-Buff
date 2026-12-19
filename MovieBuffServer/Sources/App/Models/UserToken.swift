import Vapor
import Fluent

final class UserToken: Model, @unchecked Sendable {
    static let schema = "user_tokens"

    @ID(key: .id) var id: UUID?
    @Field(key: "value") var value: String
    @Parent(key: "user_id") var user: User
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(id: UUID? = nil, value: String, userID: User.IDValue) {
        self.id = id
        self.value = value
        self.$user.id = userID
    }
}

extension UserToken: ModelTokenAuthenticatable {
    /// Sessions silently expire after this long; the client's 401 handling sends
    /// the user back through sign-in. Caps the blast radius of a leaked token.
    static let lifetime: TimeInterval = 90 * 24 * 60 * 60   // 90 days

    static let valueKey = \UserToken.$value
    static let userKey = \UserToken.$user

    var isValid: Bool {
        guard let createdAt else { return false }
        return Date().timeIntervalSince(createdAt) < Self.lifetime
    }
}
