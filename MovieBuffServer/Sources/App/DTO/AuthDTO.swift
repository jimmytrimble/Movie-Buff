import Vapor

struct RegisterRequest: Content {
    let email: String
    let password: String
    let displayName: String
    /// Optional real name chosen at sign-up.
    let name: String?
    /// Optional movie/TV interest tags chosen at sign-up (drives community suggestions).
    let interests: [String]?
    /// Optional invite code from a friend. Valid codes grant both sides +7 days
    /// premium; invalid/unknown codes are silently ignored (never fail signup).
    let referralCode: String?
}

/// `GET /me/referral` — the caller's shareable invite code + reward progress.
struct ReferralInfoResponse: Content {
    let code: String
    let rewardDays: Int
    let redeemedCount: Int
    let maxRewards: Int
}

extension RegisterRequest: Validatable {
    static func validations(_ validations: inout Validations) {
        validations.add("email", as: String.self, is: .email)
        validations.add("password", as: String.self, is: .count(8...))
        validations.add("displayName", as: String.self, is: .count(1...50))
        validations.add("name", as: String?.self, is: .nil || .count(1...50), required: false)
    }
}

struct LoginResponse: Content {
    let token: String
    let user: UserDTO
}

struct UserDTO: Content {
    let id: UUID
    /// Present ONLY when this DTO describes the requesting user (auth responses,
    /// /auth/me, own profile). Always nil when describing anyone else — emails
    /// are private.
    let email: String?
    let displayName: String
    let name: String?
    let interests: [String]
    let services: [String]
    let isPremium: Bool
    /// App-level moderator (users.is_admin, set directly in the DB).
    let isAdmin: Bool
    /// Self-only, like `email`. Other users only ever see `isPremium`.
    let subscriptionExpiresAt: Date?
    let subscriptionProvider: String?
    let bio: String?
    let isPublic: Bool
    /// Opt-in: avatar may appear on friends' Browse feeds next to activity counts.
    let showActivityFaces: Bool
    /// Avatar as a base64 JPEG (small, client-downscaled). Delivered inline to
    /// avoid authenticated-image-URL handling on the client.
    let avatarBase64: String?
    // Per-section visibility ("private" | "friends" | "public"), for the editor.
    let savedVisibility: String
    let commentsVisibility: String
    let ratingsVisibility: String

    /// `viewerIsSelf` defaults to false so call sites describing *another* user
    /// can't accidentally leak private fields — pass true only where the DTO is
    /// the requesting user themself.
    init(_ user: User, viewerIsSelf: Bool = false) throws {
        self.id = try user.requireID()
        self.email = viewerIsSelf ? user.email : nil
        self.displayName = user.displayName
        self.name = user.name
        self.interests = InterestTags.parse(user.interests)
        self.services = InterestTags.parse(user.services)
        self.isPremium = user.isPremium
        self.isAdmin = user.isAdmin == true
        self.subscriptionExpiresAt = viewerIsSelf ? user.subscriptionExpiresAt : nil
        self.subscriptionProvider = viewerIsSelf ? user.subscriptionProvider : nil
        self.bio = user.bio
        self.isPublic = user.isPublic
        self.showActivityFaces = user.showActivityFaces == true
        self.avatarBase64 = user.avatarData?.base64EncodedString()
        self.savedVisibility = user.savedVisibility
        self.commentsVisibility = user.commentsVisibility
        self.ratingsVisibility = user.ratingsVisibility
    }
}

/// Sent by the iOS client after a successful StoreKit purchase. Carries the
/// signed JWS transaction produced by StoreKit 2 so the server can extract
/// and persist the subscription's expiration.
struct VerifyAppleSubscriptionRequest: Content {
    let signedTransaction: String
    let productID: String
}

/// The body Apple POSTs to our App Store Server Notifications V2 webhook.
/// See https://developer.apple.com/documentation/appstoreservernotifications/responsebodyv2
struct AppleNotificationBody: Content {
    let signedPayload: String
}

struct UpdateProfileRequest: Content {
    let email: String?
    let displayName: String?
    let currentPassword: String?
    let newPassword: String?
}

struct ForgotPasswordRequest: Content {
    let email: String
}

struct ResetPasswordRequest: Content {
    let email: String
    let code: String
    let newPassword: String
}
