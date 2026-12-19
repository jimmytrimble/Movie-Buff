import Vapor

struct CommentDTO: Content {
    let id: UUID
    let author: UserDTO
    let content: String
    let createdAt: Date?
    let parentID: UUID?
    let replyCount: Int
    let likeCount: Int
    let isLiked: Bool
    let isMine: Bool
    let isSpoiler: Bool
    /// Series episode tag ("discusses up to SxEy"); nil for untagged/movie comments.
    let season: Int?
    let episode: Int?
}

struct CommentPage: Content {
    let comments: [CommentDTO]
    let hasMore: Bool
}

struct CreateCommentRequest: Content {
    let content: String
    let parentID: UUID?
    let isSpoiler: Bool?
    /// Optional series episode tag (both required together).
    let season: Int?
    let episode: Int?
}

/// GET/PUT /movies/:imdbID/progress — the caller's watch position in a series.
/// Both nil means "no progress set".
struct WatchProgressDTO: Content {
    let season: Int?
    let episode: Int?
}

extension CreateCommentRequest: Validatable {
    static func validations(_ validations: inout Validations) {
        validations.add("content", as: String.self, is: .count(1...500))
    }
}

struct LikeResult: Content {
    let likeCount: Int
    let isLiked: Bool
}

struct ReportCommentRequest: Content {
    let reason: String
}
