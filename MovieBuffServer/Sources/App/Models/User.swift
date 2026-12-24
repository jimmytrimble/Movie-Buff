import Vapor
import Fluent

final class User: Model, @unchecked Sendable {
    static let schema = "users"

    @ID(key: .id) var id: UUID?
    @Field(key: "email") var email: String
    @Field(key: "password_hash") var passwordHash: String
    /// The handle shown throughout the app (set at signup, always present).
    @Field(key: "display_name") var displayName: String
    /// Optional real name, settable at signup and in the profile editor. Searchable
    /// alongside `displayName`; never required.
    @OptionalField(key: "name") var name: String?
    /// Comma-separated movie/TV interest tags (genres & franchises) chosen at signup
    /// and editable in the profile. Used to suggest communities to join.
    @OptionalField(key: "interests") var interests: String?
    /// Comma-separated streaming services the user subscribes to (canonical names from
    /// `StreamingCatalog`). Drives "on your services" hints and shared watch-party decks.
    @OptionalField(key: "services") var services: String?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    // Subscription state — provider-agnostic. `subscriptionProvider` distinguishes
    // Apple/Square/admin-granted so future providers can plug in without a schema change.
    @OptionalField(key: "subscription_provider") var subscriptionProvider: String?
    @OptionalField(key: "subscription_expires_at") var subscriptionExpiresAt: Date?
    @OptionalField(key: "subscription_original_id") var subscriptionOriginalID: String?
    @OptionalField(key: "subscription_product_id") var subscriptionProductID: String?
    /// Manual admin override of access tier. Set to "paid" to force premium or
    /// "free" to force free, regardless of subscription state. Nil = use the
    /// subscription fields normally. Edit this column directly in the DB.
    @OptionalField(key: "tier_override") var tierOverride: String?
    /// App-wide moderation admin. Receives community reports and reviews
    /// community proposals. No endpoint sets this — edit the column directly
    /// in the DB (same trust model as `tier_override`).
    @OptionalField(key: "is_admin") var isAdmin: Bool?

    // Profile — a general (non-premium) feature.
    @OptionalField(key: "bio") var bio: String?
    /// When true, the user can be found in profile search and their profile is
    /// viewable by anyone. When false, only the user and accepted friends can view it.
    @Field(key: "is_public") var isPublic: Bool
    /// Opt-in: show this user's avatar on friends' Browse feeds next to
    /// "N friends saved this". Nil/false = anonymous counts only.
    @OptionalField(key: "show_activity_faces") var showActivityFaces: Bool?
    /// Per-section visibility: "private" (only me), "friends", or "public".
    @Field(key: "saved_visibility") var savedVisibility: String
    @Field(key: "comments_visibility") var commentsVisibility: String
    @Field(key: "ratings_visibility") var ratingsVisibility: String
    /// Avatar stored as resized JPEG bytes (client downscales before upload), so it
    /// survives Render's ephemeral filesystem without external object storage.
    @OptionalField(key: "avatar_data") var avatarData: Data?
    @OptionalField(key: "avatar_content_type") var avatarContentType: String?

    // Reels daily quota for free users (premium is unlimited). The date is a
    // UTC "yyyy-MM-dd" string; when it differs from today the count resets.
    @OptionalField(key: "reels_quota_date") var reelsQuotaDate: String?
    @OptionalField(key: "reels_quota_count") var reelsQuotaCount: Int?

    // Invite loop. `referralCode` is this user's own shareable code (lazily
    // generated, unique). `referredBy` records who invited them.
    // `referralRewardsGranted` counts +7-day rewards already granted to this
    // user as an inviter (capped at 5).
    @OptionalField(key: "referral_code") var referralCode: String?
    @OptionalField(key: "referred_by") var referredBy: UUID?
    @OptionalField(key: "referral_rewards_granted") var referralRewardsGranted: Int?

    // Re-engagement push stamps (claim-first, so a crash mid-send can only
    // under-notify).
    @OptionalField(key: "last_tonight_push_at") var lastTonightPushAt: Date?
    @OptionalField(key: "last_digest_push_at") var lastDigestPushAt: Date?

    @Children(for: \.$user) var savedMovies: [SavedMovie]
    @Children(for: \.$user) var tokens: [UserToken]

    /// True when the user has premium access. A manual `tierOverride` always wins:
    /// "paid" forces premium on, "free" forces it off. Otherwise falls back to the
    /// subscription expiry.
    var isPremium: Bool {
        switch tierOverride?.lowercased() {
        case "paid": return true
        case "free": return false
        default: break
        }
        guard let expiry = subscriptionExpiresAt else { return false }
        return expiry > Date()
    }

    init() {}

    init(id: UUID? = nil, email: String, passwordHash: String, displayName: String) {
        self.id = id
        self.email = email.lowercased()
        self.passwordHash = passwordHash
        self.displayName = displayName
        self.isPublic = false
        self.savedVisibility = ProfileVisibility.friends.rawValue
        self.commentsVisibility = ProfileVisibility.friends.rawValue
        self.ratingsVisibility = ProfileVisibility.friends.rawValue
    }

    func generateToken() throws -> UserToken {
        try UserToken(
            value: [UInt8].random(count: 32).base64,
            userID: self.requireID()
        )
    }
}

extension User: ModelAuthenticatable {
    static let usernameKey = \User.$email
    static let passwordHashKey = \User.$passwordHash

    func verify(password: String) throws -> Bool {
        try Bcrypt.verify(password, created: self.passwordHash)
    }
}
