import Vapor
import Fluent

struct FriendController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        // Free: the social graph (friends, requests, shares) is part of the
        // identity tier — any signed-in user.
        let protected = routes.grouped(UserToken.authenticator(), User.guardMiddleware())

        let friends = protected.grouped("friends")
        friends.get(use: list)
        friends.get("search", use: searchUsers)
        friends.post("requests", use: sendRequest)
        friends.post(":friendshipID", "accept", use: accept)
        friends.delete(":friendshipID", use: removeOrDecline)
        friends.get("users", ":userID", "movies", use: friendSavedMovies)
        friends.post("users", ":userID", "share", use: shareMovie)

        // Premium: shared watchlists are an experience/capacity feature.
        // Rejections here are 402 (PremiumMiddleware) so the client can route
        // straight to the paywall.
        let premiumFriends = protected.grouped(PremiumMiddleware()).grouped("friends")
        premiumFriends.get("users", ":userID", "shared-list", use: sharedList)
        premiumFriends.post("users", ":userID", "shared-list", "request", use: requestSharedList)
        premiumFriends.post("users", ":userID", "shared-list", "respond", use: respondSharedList)
        premiumFriends.post("users", ":userID", "shared-list", use: addSharedListItem)
        premiumFriends.delete("users", ":userID", "shared-list", ":imdbID", use: removeSharedListItem)

        let shares = protected.grouped("shares")
        shares.get(use: listShares)
        shares.get("unread-count", use: unreadShareCount)
        shares.post(":shareID", "read", use: markShareRead)
    }

    // MARK: - Friend list & requests

    @Sendable
    func list(req: Request) async throws -> [FriendDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()

        let friendships = try await Friendship.query(on: req.db)
            .group(.or) { group in
                group.filter(\.$requester.$id == userID)
                group.filter(\.$addressee.$id == userID)
            }
            .with(\.$requester)
            .with(\.$addressee)
            .all()

        let sorted = friendships.sorted { a, b in
            let aRank = Self.statusRank(a.status)
            let bRank = Self.statusRank(b.status)
            if aRank != bRank { return aRank < bRank }
            // Secondary: most recently updated first for ties.
            let aDate = a.updatedAt ?? a.createdAt ?? .distantPast
            let bDate = b.updatedAt ?? b.createdAt ?? .distantPast
            return aDate > bDate
        }

        return try sorted.map { friendship in
            let iAmRequester = friendship.$requester.id == userID
            let otherUser = iAmRequester ? friendship.addressee : friendship.requester
            return FriendDTO(
                friendshipID: try friendship.requireID(),
                user: try UserDTO(otherUser),
                status: friendship.status,
                direction: iAmRequester ? .outgoing : .incoming,
                since: friendship.updatedAt ?? friendship.createdAt
            )
        }
    }

    private static func statusRank(_ status: FriendshipStatus) -> Int {
        switch status {
        case .accepted: return 0
        case .pending:  return 1
        case .blocked:  return 2
        }
    }

    @Sendable
    func searchUsers(req: Request) async throws -> [UserDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()

        guard let raw = req.query[String.self, at: "q"] else { return [] }
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return [] }

        // Collect user IDs already tied to the caller (any friendship status) so we can hide them.
        let existing = try await Friendship.query(on: req.db)
            .group(.or) { group in
                group.filter(\.$requester.$id == userID)
                group.filter(\.$addressee.$id == userID)
            }
            .all()

        var excludedIDs = Set<UUID>()
        excludedIDs.insert(userID)
        for friendship in existing {
            excludedIDs.insert(friendship.$requester.id)
            excludedIDs.insert(friendship.$addressee.id)
        }
        // Blocks (either direction) hide people from search entirely.
        excludedIDs.formUnion(try await SafetyController.blockedRelatedIDs(for: userID, on: req.db))

        // Match on the public name fields (displayName or the optional real name).
        // SQLite LIKE is case-insensitive for ASCII, so `~~` is a contains-match.
        // Email is intentionally NOT searchable — users are found by name, not email.
        // Only public profiles are discoverable (mirrors ProfileController.search).
        let matches = try await User.query(on: req.db)
            .filter(\.$isPublic == true)
            .group(.or) { group in
                group.filter(\.$displayName ~~ query)
                group.filter(\.$name ~~ query)
            }
            .limit(25)
            .all()

        let filtered = matches.filter {
            guard let id = $0.id else { return false }
            return !excludedIDs.contains(id)
        }

        return try filtered.map { try UserDTO($0) }
    }

    @Sendable
    func sendRequest(req: Request) async throws -> FriendDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let body = try req.content.decode(FriendRequestBody.self)
        // Selection flows (search results, profiles) send the user's ID since
        // emails are no longer exposed; typing an email or display name still works.
        let match: User?
        if let targetUserID = body.userID {
            match = try await User.find(targetUserID, on: req.db)
        } else if let raw = body.email?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let loweredEmail = raw.lowercased()
            match = try await User.query(on: req.db)
                .group(.or) { or in
                    or.filter(\.$email == loweredEmail)
                    or.filter(\.$displayName == raw)
                }
                .first()
        } else {
            throw Abort(.badRequest, reason: "Enter a name or email to send a request")
        }
        guard let target = match else {
            throw Abort(.notFound, reason: "No user with that name or email")
        }
        let targetID = try target.requireID()

        if targetID == userID {
            throw Abort(.badRequest, reason: "You cannot add yourself as a friend")
        }

        let existing = try await Friendship.query(on: req.db)
            .group(.or) { group in
                group.group(.and) { g in
                    g.filter(\.$requester.$id == userID)
                    g.filter(\.$addressee.$id == targetID)
                }
                group.group(.and) { g in
                    g.filter(\.$requester.$id == targetID)
                    g.filter(\.$addressee.$id == userID)
                }
            }
            .first()
        if existing != nil {
            throw Abort(.conflict, reason: "A friendship or pending request already exists")
        }

        let friendship = Friendship(requesterID: userID, addresseeID: targetID, status: .pending)
        try await friendship.save(on: req.db)

        return FriendDTO(
            friendshipID: try friendship.requireID(),
            user: try UserDTO(target),
            status: friendship.status,
            direction: .outgoing,
            since: friendship.createdAt
        )
    }

    @Sendable
    func accept(req: Request) async throws -> FriendDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let friendshipID = req.parameters.get("friendshipID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid friendshipID")
        }

        guard let friendship = try await Friendship.query(on: req.db)
            .filter(\.$id == friendshipID)
            .with(\.$requester)
            .with(\.$addressee)
            .first()
        else {
            throw Abort(.notFound)
        }

        guard friendship.$addressee.id == userID else {
            throw Abort(.forbidden, reason: "Only the addressee can accept a request")
        }
        guard friendship.status == .pending else {
            throw Abort(.badRequest, reason: "Friendship is not pending")
        }

        friendship.status = .accepted
        try await friendship.save(on: req.db)

        return FriendDTO(
            friendshipID: try friendship.requireID(),
            user: try UserDTO(friendship.requester),
            status: friendship.status,
            direction: .incoming,
            since: friendship.updatedAt ?? friendship.createdAt
        )
    }

    @Sendable
    func removeOrDecline(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let friendshipID = req.parameters.get("friendshipID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid friendshipID")
        }

        guard let friendship = try await Friendship.find(friendshipID, on: req.db) else {
            throw Abort(.notFound)
        }
        guard friendship.$requester.id == userID || friendship.$addressee.id == userID else {
            throw Abort(.forbidden)
        }

        let requesterID = friendship.$requester.id
        let addresseeID = friendship.$addressee.id

        // Cascade: remove any shares between these two users (either direction).
        try await SharedMovie.query(on: req.db)
            .group(.or) { group in
                group.group(.and) { g in
                    g.filter(\.$sender.$id == requesterID)
                    g.filter(\.$recipient.$id == addresseeID)
                }
                group.group(.and) { g in
                    g.filter(\.$sender.$id == addresseeID)
                    g.filter(\.$recipient.$id == requesterID)
                }
            }
            .delete()

        // Consent doesn't survive an unfriend: drop the pair's SharedList row so
        // re-friending later requires a fresh invite/accept before the old list
        // (whose items stay dormant in shared_list_items) comes back.
        let (pairA, pairB) = SharedListItem.normalizedPair(requesterID, addresseeID)
        try await SharedList.query(on: req.db)
            .filter(\.$userA.$id == pairA)
            .filter(\.$userB.$id == pairB)
            .delete()

        try await friendship.delete(on: req.db)
        return .noContent
    }

    // MARK: - Friend's saved movies

    @Sendable
    func friendSavedMovies(req: Request) async throws -> [SavedMovieDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let friendID = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }

        try await requireAcceptedFriendship(userID: userID, otherID: friendID, on: req.db)

        // Honor the friend's saved-list visibility: "private" hides it even from
        // friends (same behavior as ProfileController.buildProfile).
        guard let friend = try await User.find(friendID, on: req.db) else {
            throw Abort(.notFound)
        }
        guard ProfileVisibility.parse(friend.savedVisibility).allows(isSelf: false, isFriend: true) else {
            return []
        }

        let movies = try await SavedMovie.query(on: req.db)
            .filter(\.$user.$id == friendID)
            .sort(\.$addedAt, .descending)
            .limit(200)
            .all()
        return try movies.map { try SavedMovieDTO($0) }
    }

    // MARK: - Shared watchlist ("Our List")
    //
    // A shared list is opt-in: one friend requests it, the other accepts.
    // Until the pair's SharedList row is accepted, no items can be added —
    // so nobody accumulates shared lists they never agreed to.

    private func findSharedList(userID: UUID, friendID: UUID, on db: any Database) async throws -> SharedList? {
        let (a, b) = SharedListItem.normalizedPair(userID, friendID)
        return try await SharedList.query(on: db)
            .filter(\.$userA.$id == a)
            .filter(\.$userB.$id == b)
            .first()
    }

    /// "Isabella Marsh (BingeBella)" when a real name is set, else the handle.
    private static func inviteLabel(for user: User) -> String {
        if let name = user.name, !name.isEmpty { return "\(name) (\(user.displayName))" }
        return user.displayName
    }

    /// Current state as the caller sees it, with items loaded when accepted —
    /// so idempotent request/respond replies never blank out a populated list.
    private func sharedListStateDTO(
        _ list: SharedList?,
        userID: UUID,
        friendID: UUID,
        on db: any Database
    ) async throws -> SharedListStateDTO {
        guard let list else {
            return SharedListStateDTO(status: "none", requestedByMe: false, items: [])
        }
        let requestedByMe = list.$requestedBy.id == userID
        guard list.isAccepted else {
            return SharedListStateDTO(status: list.status, requestedByMe: requestedByMe, items: [])
        }
        let (a, b) = SharedListItem.normalizedPair(userID, friendID)
        let items = try await SharedListItem.query(on: db)
            .filter(\.$userA.$id == a)
            .filter(\.$userB.$id == b)
            .with(\.$addedBy)
            .sort(\.$createdAt, .descending)
            .all()
        return SharedListStateDTO(
            status: "accepted",
            requestedByMe: requestedByMe,
            items: try items.map { try Self.makeSharedListItemDTO($0) }
        )
    }

    /// Both sides have signalled they want the list — flip it live and tell the
    /// one who asked first.
    private func acceptSharedList(_ list: SharedList, acceptor: User, on req: Request) async throws {
        list.status = SharedList.Status.accepted.rawValue
        try await list.save(on: req.db)
        let requesterID = list.$requestedBy.id
        if requesterID != (try acceptor.requireID()) {
            await ModerationService.notify(
                userID: requesterID,
                type: "shared_list_accepted",
                title: "\(Self.inviteLabel(for: acceptor)) accepted your shared list",
                body: "Your shared watchlist is live — start adding movies from their profile.",
                communityID: nil,
                on: req
            )
        }
    }

    @Sendable
    func sharedList(req: Request) async throws -> SharedListStateDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let friendID = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }
        try await requireAcceptedFriendship(userID: userID, otherID: friendID, on: req.db)
        let list = try await findSharedList(userID: userID, friendID: friendID, on: req.db)
        return try await sharedListStateDTO(list, userID: userID, friendID: friendID, on: req.db)
    }

    /// Invite a friend to start a shared list. Idempotent, and consent-aware:
    /// - no row → create pending + notify the friend
    /// - pending, I'm the requester → current state (no repeat notification)
    /// - pending, I'm the invitee → counts as accepting (both sides want it)
    /// - declined, I'm the requester → current state (NO re-invite spam)
    /// - declined, I'm the decliner → I changed my mind; accepts immediately
    /// - accepted → current state with items
    @Sendable
    func requestSharedList(req: Request) async throws -> SharedListStateDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let friendID = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }
        guard friendID != userID else {
            throw Abort(.badRequest, reason: "You can't start a shared list with yourself")
        }
        try await requireAcceptedFriendship(userID: userID, otherID: friendID, on: req.db)

        if let existing = try await findSharedList(userID: userID, friendID: friendID, on: req.db) {
            // The non-requester asking for the list = mutual consent → accept.
            if !existing.isAccepted, existing.$requestedBy.id != userID {
                try await acceptSharedList(existing, acceptor: user, on: req)
            }
            return try await sharedListStateDTO(existing, userID: userID, friendID: friendID, on: req.db)
        }

        let list = SharedList(pair: (userID, friendID), requestedByID: userID)
        do {
            try await list.save(on: req.db)
        } catch {
            // Lost a race with a concurrent request (unique pair index) —
            // fall back to whatever row won.
            let existing = try await findSharedList(userID: userID, friendID: friendID, on: req.db)
            return try await sharedListStateDTO(existing, userID: userID, friendID: friendID, on: req.db)
        }

        await ModerationService.notify(
            userID: friendID,
            type: "shared_list_request",
            title: "\(Self.inviteLabel(for: user)) requested to start a shared list",
            body: "Open their profile and tap Our List to accept or pass.",
            communityID: nil,
            on: req
        )
        return SharedListStateDTO(status: "pending", requestedByMe: true, items: [])
    }

    /// Respond to a shared-list invite.
    /// Invitee: accept → live (+ notify requester); decline → row kept as
    /// "declined" so repeat invites can't spam them. Requester: accept:false
    /// withdraws their own pending invite. Accepting an already-accepted list
    /// is idempotent (second device / retried request).
    @Sendable
    func respondSharedList(req: Request) async throws -> SharedListStateDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let friendID = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }
        let body = try req.content.decode(RespondSharedListRequest.self)
        try await requireAcceptedFriendship(userID: userID, otherID: friendID, on: req.db)

        guard let list = try await findSharedList(userID: userID, friendID: friendID, on: req.db) else {
            throw Abort(.notFound, reason: "There's no shared list invite here")
        }
        if list.isAccepted {
            // Already live (accepted elsewhere / retried accept) — not an error.
            return try await sharedListStateDTO(list, userID: userID, friendID: friendID, on: req.db)
        }

        if list.$requestedBy.id == userID {
            guard !body.accept else {
                throw Abort(.badRequest, reason: "Waiting on your friend — they have to accept your invite")
            }
            // Withdraw my own invite.
            try await list.delete(on: req.db)
            return SharedListStateDTO(status: "none", requestedByMe: false, items: [])
        }

        if body.accept {
            try await acceptSharedList(list, acceptor: user, on: req)
        } else {
            list.status = SharedList.Status.declined.rawValue
            try await list.save(on: req.db)
        }
        return try await sharedListStateDTO(list, userID: userID, friendID: friendID, on: req.db)
    }

    @Sendable
    func addSharedListItem(req: Request) async throws -> SharedListItemDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let friendID = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }
        let body = try req.content.decode(AddSharedListItemRequest.self)
        guard !body.imdbID.isEmpty, !body.title.isEmpty, body.title.count <= 300 else {
            throw Abort(.badRequest, reason: "Invalid movie")
        }
        try await requireAcceptedFriendship(userID: userID, otherID: friendID, on: req.db)
        guard let list = try await findSharedList(userID: userID, friendID: friendID, on: req.db),
              list.isAccepted else {
            throw Abort(.forbidden, reason: "You two haven't started a shared list yet — send an invite first")
        }

        let (a, b) = SharedListItem.normalizedPair(userID, friendID)
        // Already on the list (either friend added it) — return the existing row.
        if let existing = try await SharedListItem.query(on: req.db)
            .filter(\.$userA.$id == a)
            .filter(\.$userB.$id == b)
            .filter(\.$imdbID == body.imdbID)
            .with(\.$addedBy)
            .first()
        {
            return try Self.makeSharedListItemDTO(existing)
        }

        let item = SharedListItem(
            pair: (userID, friendID),
            addedByID: userID,
            imdbID: body.imdbID,
            title: body.title,
            year: body.year,
            posterURL: body.posterURL
        )
        try await item.save(on: req.db)

        await PushService.sendSharedListAdd(
            recipientID: friendID,
            adderDisplayName: user.displayName,
            adderID: userID,
            movieTitle: item.title,
            imdbID: item.imdbID,
            on: req
        )

        return SharedListItemDTO(
            id: try item.requireID(),
            imdbID: item.imdbID,
            title: item.title,
            year: item.year,
            posterURL: item.posterURL,
            addedByID: userID,
            addedByName: user.displayName,
            createdAt: item.createdAt
        )
    }

    @Sendable
    func removeSharedListItem(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let friendID = req.parameters.get("userID", as: UUID.self),
              let imdbID = req.parameters.get("imdbID") else {
            throw Abort(.badRequest, reason: "Invalid parameters")
        }
        try await requireAcceptedFriendship(userID: userID, otherID: friendID, on: req.db)
        guard let list = try await findSharedList(userID: userID, friendID: friendID, on: req.db),
              list.isAccepted else {
            throw Abort(.forbidden, reason: "You two haven't started a shared list yet")
        }

        // Either friend can remove any item — it's a shared list.
        let (a, b) = SharedListItem.normalizedPair(userID, friendID)
        try await SharedListItem.query(on: req.db)
            .filter(\.$userA.$id == a)
            .filter(\.$userB.$id == b)
            .filter(\.$imdbID == imdbID)
            .delete()
        return .noContent
    }

    private static func makeSharedListItemDTO(_ item: SharedListItem) throws -> SharedListItemDTO {
        SharedListItemDTO(
            id: try item.requireID(),
            imdbID: item.imdbID,
            title: item.title,
            year: item.year,
            posterURL: item.posterURL,
            addedByID: item.$addedBy.id,
            addedByName: item.addedBy.displayName,
            createdAt: item.createdAt
        )
    }

    // MARK: - Sharing

    @Sendable
    func shareMovie(req: Request) async throws -> SharedMovieDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let recipientID = req.parameters.get("userID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid userID")
        }
        let body = try req.content.decode(ShareMovieRequest.self)

        try await requireAcceptedFriendship(userID: userID, otherID: recipientID, on: req.db)

        // Dedupe: if the same movie was previously shared to this recipient, refresh the existing
        // row (updates sharedAt, resets isRead, refreshes message/poster) instead of inserting a
        // duplicate.
        if let existing = try await SharedMovie.query(on: req.db)
            .filter(\.$sender.$id == userID)
            .filter(\.$recipient.$id == recipientID)
            .filter(\.$imdbID == body.imdbID)
            .first()
        {
            existing.title = body.title
            existing.year = body.year
            existing.posterURL = body.posterURL
            existing.message = body.message
            existing.isRead = false
            existing.sharedAt = Date()
            try await existing.save(on: req.db)

            await PushService.sendShareNotification(
                recipientID: recipientID,
                senderDisplayName: user.displayName,
                movieTitle: existing.title,
                message: existing.message,
                imdbID: existing.imdbID,
                shareID: existing.id,
                on: req
            )

            return SharedMovieDTO(
                id: try existing.requireID(),
                fromUser: try UserDTO(user),
                imdbID: existing.imdbID,
                title: existing.title,
                year: existing.year,
                posterURL: existing.posterURL,
                message: existing.message,
                isRead: existing.isRead,
                sharedAt: existing.sharedAt
            )
        }

        let share = SharedMovie(
            senderID: userID,
            recipientID: recipientID,
            imdbID: body.imdbID,
            title: body.title,
            year: body.year,
            posterURL: body.posterURL,
            message: body.message
        )
        try await share.save(on: req.db)

        await PushService.sendShareNotification(
            recipientID: recipientID,
            senderDisplayName: user.displayName,
            movieTitle: share.title,
            message: share.message,
            imdbID: share.imdbID,
            shareID: share.id,
            on: req
        )

        return SharedMovieDTO(
            id: try share.requireID(),
            fromUser: try UserDTO(user),
            imdbID: share.imdbID,
            title: share.title,
            year: share.year,
            posterURL: share.posterURL,
            message: share.message,
            isRead: share.isRead,
            sharedAt: share.sharedAt
        )
    }

    @Sendable
    func listShares(req: Request) async throws -> [SharedMovieDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()

        let shares = try await SharedMovie.query(on: req.db)
            .filter(\.$recipient.$id == userID)
            .with(\.$sender)
            .sort(\.$sharedAt, .descending)
            .all()

        return try shares.map { share in
            SharedMovieDTO(
                id: try share.requireID(),
                fromUser: try UserDTO(share.sender),
                imdbID: share.imdbID,
                title: share.title,
                year: share.year,
                posterURL: share.posterURL,
                message: share.message,
                isRead: share.isRead,
                sharedAt: share.sharedAt
            )
        }
    }

    @Sendable
    func unreadShareCount(req: Request) async throws -> UnreadShareCountDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let count = try await SharedMovie.query(on: req.db)
            .filter(\.$recipient.$id == userID)
            .filter(\.$isRead == false)
            .count()
        return UnreadShareCountDTO(count: count)
    }

    @Sendable
    func markShareRead(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let shareID = req.parameters.get("shareID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid shareID")
        }
        guard let share = try await SharedMovie.find(shareID, on: req.db) else {
            throw Abort(.notFound)
        }
        guard share.$recipient.id == userID else {
            throw Abort(.forbidden)
        }
        share.isRead = true
        try await share.save(on: req.db)
        return .noContent
    }

    // MARK: - Helpers

    private func requireAcceptedFriendship(
        userID: User.IDValue,
        otherID: User.IDValue,
        on db: any Database
    ) async throws {
        let friendship = try await Friendship.query(on: db)
            .filter(\.$status == .accepted)
            .group(.or) { group in
                group.group(.and) { g in
                    g.filter(\.$requester.$id == userID)
                    g.filter(\.$addressee.$id == otherID)
                }
                group.group(.and) { g in
                    g.filter(\.$requester.$id == otherID)
                    g.filter(\.$addressee.$id == userID)
                }
            }
            .first()
        if friendship == nil {
            throw Abort(.forbidden, reason: "You are not friends with this user")
        }
    }

    /// Whether an accepted friendship exists between the two users (either direction).
    /// Shared with other controllers (taste match, profiles).
    static func acceptedFriendshipExists(
        _ a: User.IDValue,
        _ b: User.IDValue,
        on db: any Database
    ) async throws -> Bool {
        try await Friendship.query(on: db)
            .filter(\.$status == .accepted)
            .group(.or) { group in
                group.group(.and) { g in
                    g.filter(\.$requester.$id == a)
                    g.filter(\.$addressee.$id == b)
                }
                group.group(.and) { g in
                    g.filter(\.$requester.$id == b)
                    g.filter(\.$addressee.$id == a)
                }
            }
            .first() != nil
    }
}
