import Vapor
import Fluent

/// One user's vote for a proposed (user-created) community to go live (Phase 1b).
/// The proposer's own vote is created with the proposal.
final class CommunityProposalVote: Model, @unchecked Sendable {
    static let schema = "community_proposal_votes"

    @ID(key: .id) var id: UUID?
    @Parent(key: "community_id") var community: Community
    @Parent(key: "user_id") var user: User
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(communityID: Community.IDValue, userID: User.IDValue) {
        self.$community.id = communityID
        self.$user.id = userID
    }
}
