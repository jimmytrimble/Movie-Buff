import Vapor
import Fluent

/// Live community chat (Milestone 4): WebSocket for real-time messages, REST for
/// history and moderation. Free for active members; rate-limited in the hub.
struct CommunityChatController: RouteCollection {
    private let pageSize = 50
    private let maxMessageLength = 500

    func boot(routes: any RoutesBuilder) throws {
        let chat = routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .grouped("communities", ":communityID")

        chat.get("messages", use: history)
        chat.delete("messages", ":messageID", use: deleteMessage)
        chat.webSocket("chat", onUpgrade: connect)
    }

    // MARK: - History (REST, paginated backwards)

    @Sendable
    func history(req: Request) async throws -> [CommunityMessageDTO] {
        let (community, membership, user) = try await load(req)
        try requireMember(membership)
        let userID = try user.requireID()

        let channelID = try await Self.validatedChannelID(req, community: community)
        var query = try CommunityMessage.query(on: req.db)
            .filter(\.$community.$id == community.requireID())
            .filter(\.$channel.$id == channelID)
            .with(\.$user)
            .sort(\.$createdAt, .descending)

        if let beforeID = req.query[UUID.self, at: "before"],
           let ref = try await CommunityMessage.find(beforeID, on: req.db),
           let refDate = ref.createdAt {
            query = query.filter(\.$createdAt < refDate)
        }

        let hidden = try await hiddenUserIDs(for: userID, on: req.db)
        let messages = try await query.limit(pageSize).all()
        return try messages
            .filter { !hidden.contains($0.$user.id) }
            .reversed()
            .map { try CommunityMessageDTO($0, callerID: userID) }
    }

    // MARK: - Delete (author, owner, or moderator)

    @Sendable
    func deleteMessage(req: Request) async throws -> HTTPStatus {
        let (community, membership, user) = try await load(req)
        try requireMember(membership)
        let userID = try user.requireID()
        guard let messageID = req.parameters.get("messageID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid messageID")
        }
        guard let message = try await CommunityMessage.query(on: req.db)
            .filter(\.$id == messageID)
            .filter(\.$community.$id == community.requireID())
            .first() else {
            throw Abort(.notFound)
        }
        guard message.$user.id == userID || isCommunityModerator(membership) else {
            throw Abort(.forbidden, reason: "You can only delete your own messages.")
        }
        try await message.delete(on: req.db)

        let frame = ChatFrame.deleted(messageID: messageID)
        await CommunityChatHub.shared.broadcast(
            community: try community.requireID(), channel: message.$channel.id,
            authorID: nil, frame: frame
        )
        return .noContent
    }

    // MARK: - WebSocket

    @Sendable
    func connect(req: Request, ws: WebSocket) async {
        do {
            let (community, membership, user) = try await load(req)
            try requireMember(membership)
            let communityID = try community.requireID()
            let channelID = try await Self.validatedChannelID(req, community: community)
            let userID = try user.requireID()
            let displayName = user.displayName
            let hidden = try await hiddenUserIDs(for: userID, on: req.db)

            let connectionID = UUID()
            await CommunityChatHub.shared.join(
                community: communityID, channel: channelID,
                connection: .init(id: connectionID, userID: userID, hiddenUserIDs: hidden, ws: ws)
            )

            ws.onText { ws, text in
                await handleIncoming(
                    text, communityID: communityID, channelID: channelID, connectionID: connectionID,
                    userID: userID, displayName: displayName, req: req, ws: ws
                )
            }
            ws.onClose.whenComplete { _ in
                Task {
                    await CommunityChatHub.shared.leave(
                        community: communityID, channel: channelID, connectionID: connectionID
                    )
                }
            }
        } catch {
            try? await ws.send(ChatFrame.error("Join the community to chat."))
            try? await ws.close(code: .policyViolation)
        }
    }

    private func handleIncoming(
        _ text: String,
        communityID: UUID,
        channelID: UUID?,
        connectionID: UUID,
        userID: UUID,
        displayName: String,
        req: Request,
        ws: WebSocket
    ) async {
        guard let data = text.data(using: .utf8),
              let incoming = try? JSONDecoder().decode(IncomingChatFrame.self, from: data),
              incoming.type == "send" else { return }

        let content = (incoming.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        guard content.count <= maxMessageLength else {
            try? await ws.send(ChatFrame.error("Keep messages under \(maxMessageLength) characters."))
            return
        }
        if let violation = ChatContentFilter.firstViolation(in: content) {
            try? await ws.send(ChatFrame.error(violation))
            return
        }
        guard await CommunityChatHub.shared.permitSend(
            community: communityID, channel: channelID, connectionID: connectionID
        ) else {
            try? await ws.send(ChatFrame.error("You're sending messages too quickly."))
            return
        }

        do {
            let message = CommunityMessage(
                communityID: communityID, userID: userID, content: content, channelID: channelID
            )
            try await message.save(on: req.db)
            let dto = CommunityMessageDTO(
                id: try message.requireID(),
                authorID: userID,
                authorName: displayName,
                content: content,
                createdAt: message.createdAt,
                isMine: false   // each client decides from authorID
            )
            await CommunityChatHub.shared.broadcast(
                community: communityID, channel: channelID, authorID: userID, frame: ChatFrame.message(dto)
            )
            await notifyMentions(
                in: content, communityID: communityID,
                authorID: userID, authorName: displayName, req: req
            )
        } catch {
            req.logger.warning("Chat message save failed: \(error)")
            try? await ws.send(ChatFrame.error("Couldn't send that — try again."))
        }
    }

    /// Pushes "X mentioned you" to members whose display name appears after an "@"
    /// in the message. Members with a live socket in the room are skipped (they see
    /// it instantly), as are blocked pairs — the hub never delivered it to them.
    private func notifyMentions(
        in content: String,
        communityID: UUID,
        authorID: UUID,
        authorName: String,
        req: Request
    ) async {
        guard content.contains("@") else { return }
        let lowered = content.lowercased()
        do {
            guard let community = try await Community.find(communityID, on: req.db) else { return }
            let memberships = try await CommunityMembership.query(on: req.db)
                .filter(\.$community.$id == communityID)
                .filter(\.$status == CommunityMemberStatus.active.rawValue)
                .with(\.$user)
                .limit(500)
                .all()
            let hidden = try await hiddenUserIDs(for: authorID, on: req.db)
            let online = await CommunityChatHub.shared.connectedUserIDs(community: communityID)

            for membership in memberships {
                let member = membership.user
                guard let memberID = member.id,
                      memberID != authorID,
                      !hidden.contains(memberID),
                      !online.contains(memberID) else { continue }
                let name = member.displayName.trimmingCharacters(in: .whitespaces)
                guard name.count >= 2, lowered.contains("@" + name.lowercased()) else { continue }
                await PushService.sendCommunityMention(
                    recipientID: memberID,
                    senderDisplayName: authorName,
                    communityID: communityID,
                    communityName: community.name,
                    preview: String(content.prefix(120)),
                    on: req
                )
            }
        } catch {
            req.logger.warning("Mention notification pass failed: \(error)")
        }
    }

    // MARK: - Helpers

    /// Reads the optional `?channel=` query parameter and verifies the channel
    /// belongs to this community. nil = the implicit Lobby. A channel id from
    /// another community must 404 — membership was checked against THIS one.
    static func validatedChannelID(_ req: Request, community: Community) async throws -> UUID? {
        guard let channelID = req.query[UUID.self, at: "channel"] else { return nil }
        guard let channel = try await CommunityChannel.query(on: req.db)
            .filter(\.$id == channelID)
            .filter(\.$community.$id == community.requireID())
            .first() else {
            throw Abort(.notFound, reason: "That chat room no longer exists.")
        }
        return try channel.requireID()
    }

    /// Users blocked in either direction, hidden from this viewer's chat entirely.
    private func hiddenUserIDs(for userID: UUID, on db: any Database) async throws -> Set<UUID> {
        let blocks = try await UserBlock.query(on: db)
            .group(.or) { or in
                or.filter(\.$blocker.$id == userID)
                or.filter(\.$blocked.$id == userID)
            }
            .all()
        var hidden: Set<UUID> = []
        for block in blocks {
            hidden.insert(block.$blocker.id == userID ? block.$blocked.id : block.$blocker.id)
        }
        return hidden
    }

    private func isCommunityModerator(_ membership: CommunityMembership?) -> Bool {
        guard membership?.status == CommunityMemberStatus.active.rawValue else { return false }
        return membership?.role == CommunityRole.owner.rawValue
            || membership?.role == CommunityRole.moderator.rawValue
    }

    private func requireMember(_ membership: CommunityMembership?) throws {
        guard membership?.status == CommunityMemberStatus.active.rawValue else {
            throw Abort(.forbidden, reason: "Join the community to chat.")
        }
    }

    private func load(_ req: Request) async throws -> (Community, CommunityMembership?, User) {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let communityID = req.parameters.get("communityID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid communityID")
        }
        guard let community = try await Community.find(communityID, on: req.db) else {
            throw Abort(.notFound)
        }
        let membership = try await CommunityMembership.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .filter(\.$user.$id == userID)
            .first()
        return (community, membership, user)
    }
}

// MARK: - Wire frames

/// Client → server frame.
struct IncomingChatFrame: Codable {
    let type: String       // "send"
    let content: String?
}

/// Server → client frames, encoded once as JSON strings for broadcast.
enum ChatFrame {
    private struct MessageFrame: Encodable {
        let type = "message"
        let message: CommunityMessageDTO
    }
    private struct DeletedFrame: Encodable {
        let type = "deleted"
        let messageID: UUID
    }
    private struct ErrorFrame: Encodable {
        let type = "error"
        let reason: String
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static func message(_ dto: CommunityMessageDTO) -> String { encode(MessageFrame(message: dto)) }
    static func deleted(messageID: UUID) -> String { encode(DeletedFrame(messageID: messageID)) }
    static func error(_ reason: String) -> String { encode(ErrorFrame(reason: reason)) }
}
