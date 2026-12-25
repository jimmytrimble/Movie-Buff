import Vapor
import Fluent

/// A creator-defined text chat channel inside a community (Fable-club style).
/// Every community also has an implicit "Lobby" — messages with a nil
/// `channel_id` — which always exists and can't be deleted.
final class CommunityChannel: Model, @unchecked Sendable {
    static let schema = "community_channels"

    @ID(key: .id) var id: UUID?
    @Parent(key: "community_id") var community: Community
    @Field(key: "name") var name: String
    /// Single emoji shown as the channel icon.
    @Field(key: "emoji") var emoji: String
    @Field(key: "sort_order") var sortOrder: Int
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(communityID: Community.IDValue, name: String, emoji: String, sortOrder: Int) {
        self.$community.id = communityID
        self.name = name
        self.emoji = emoji
        self.sortOrder = sortOrder
    }
}

/// A dated stop on a community's watch schedule ("Week 1 · Dec 14"). Its
/// discussion threads are `CommunityPost`s carrying this milestone's id, so
/// comments, likes, and moderation all reuse the existing board machinery.
final class CommunityMilestone: Model, @unchecked Sendable {
    static let schema = "community_milestones"

    @ID(key: .id) var id: UUID?
    @Parent(key: "community_id") var community: Community
    @Field(key: "title") var title: String
    /// Optional display date, "yyyy-MM-dd".
    @OptionalField(key: "date") var date: String?
    @Field(key: "sort_order") var sortOrder: Int
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(communityID: Community.IDValue, title: String, date: String?, sortOrder: Int) {
        self.$community.id = communityID
        self.title = title
        self.date = date
        self.sortOrder = sortOrder
    }
}
