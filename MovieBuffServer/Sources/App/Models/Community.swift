import Vapor
import Fluent

enum CommunityStatus: String, Codable {
    case proposed   // user-created, awaiting enough members/votes to go live (Phase 1b)
    case live       // visible and joinable
    case archived
}

/// A themed movie/TV community (e.g. "Marvel", "Horror"). Official ones are seeded;
/// user-created ones start `proposed` and go `live` after a vote threshold (Phase 1b).
final class Community: Model, @unchecked Sendable {
    static let schema = "communities"

    @ID(key: .id) var id: UUID?
    @Field(key: "name") var name: String
    @Field(key: "slug") var slug: String
    @Field(key: "description") var description: String
    @Field(key: "category") var category: String
    /// Brand color as a 6-digit hex string (no leading '#'), for the cover fallback.
    @Field(key: "cover_color_hex") var coverColorHex: String
    @OptionalField(key: "cover_image_data") var coverImageData: Data?
    /// Optional cover image URL. When set, the client shows this instead of the
    /// generated color+icon cover. Use your own art, licensed/CC0 images, or TMDb
    /// artwork (with attribution) — not scraped franchise promo images.
    @OptionalField(key: "cover_image_url") var coverImageURL: String?
    /// Comma-separated pool of candidate cover URLs (resolved TMDb backdrops). The DTO
    /// picks a random one per response so covers rotate each reload. Takes precedence
    /// over `coverImageURL` for official communities. (TMDb URLs contain no commas.)
    @OptionalField(key: "cover_image_urls") var coverImagePool: String?
    @Field(key: "is_official") var isOfficial: Bool
    @OptionalParent(key: "created_by") var createdBy: User?
    @Field(key: "status") var status: String
    @Field(key: "guidelines") var guidelines: String
    /// Denormalized active-member count for cheap listing.
    @Field(key: "member_count") var memberCount: Int
    /// For proposed (user-created) communities: how many members/votes to go live.
    @Field(key: "required_to_go_live") var requiredToGoLive: Int
    /// Moderation review of a proposal: "pending" | "approved". A denied proposal
    /// is deleted outright (the creator keeps the decision notification). Only
    /// "approved" lets a proposal go live — nil counts as pending, so proposals
    /// that predate this field also wait for review. Irrelevant once live.
    @OptionalField(key: "review_status") var reviewStatus: String?

    // "Currently watching" card (set by owners/moderators, resolved via OMDB).
    @OptionalField(key: "current_imdb_id") var currentImdbID: String?
    @OptionalField(key: "current_title") var currentTitle: String?
    @OptionalField(key: "current_year") var currentYear: String?
    @OptionalField(key: "current_poster_url") var currentPosterURL: String?

    var isReviewApproved: Bool { reviewStatus == "approved" }
    @Children(for: \.$community) var memberships: [CommunityMembership]
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @Timestamp(key: "updated_at", on: .update) var updatedAt: Date?

    init() {}

    init(
        id: UUID? = nil,
        name: String,
        slug: String,
        description: String,
        category: String,
        coverColorHex: String,
        coverImageURL: String? = nil,
        isOfficial: Bool,
        createdByID: User.IDValue? = nil,
        status: CommunityStatus = .live,
        guidelines: String,
        memberCount: Int = 0,
        requiredToGoLive: Int = 0
    ) {
        self.id = id
        self.name = name
        self.slug = slug
        self.description = description
        self.category = category
        self.coverColorHex = coverColorHex
        self.coverImageData = nil
        self.coverImageURL = coverImageURL
        self.isOfficial = isOfficial
        self.$createdBy.id = createdByID
        self.status = status.rawValue
        self.guidelines = guidelines
        self.memberCount = memberCount
        self.requiredToGoLive = requiredToGoLive
    }
}
