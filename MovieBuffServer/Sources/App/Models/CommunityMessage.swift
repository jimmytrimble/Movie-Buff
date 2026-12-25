import Vapor
import Fluent

/// One text message in a community's live chat.
final class CommunityMessage: Model, @unchecked Sendable {
    static let schema = "community_messages"

    @ID(key: .id) var id: UUID?
    @Parent(key: "community_id") var community: Community
    @Parent(key: "user_id") var user: User
    /// Which creator-defined channel this belongs to; nil = the implicit Lobby.
    @OptionalParent(key: "channel_id") var channel: CommunityChannel?
    @Field(key: "content") var content: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(communityID: Community.IDValue, userID: User.IDValue, content: String, channelID: UUID? = nil) {
        self.$community.id = communityID
        self.$user.id = userID
        self.$channel.id = channelID
        self.content = content
    }
}
