import Vapor
import Fluent

struct WatchPartyController: RouteCollection {
    /// Host + invitees combined is capped at this many people.
    static let maxPartySize = 8

    func boot(routes: any RoutesBuilder) throws {
        let premium = routes
            .grouped(UserToken.authenticator(), User.guardMiddleware(), PremiumMiddleware())
            .grouped("watch-parties")

        premium.get(use: listPending)
        premium.post(use: create)
        premium.get(":partyID", use: get)
        premium.post(":partyID", "ready", use: markReady)
        premium.post(":partyID", "start", use: hostStart)
        premium.post(":partyID", "invite", use: inviteMore)
        premium.post(":partyID", "decline", use: decline)
        premium.post(":partyID", "vote", use: vote)
        premium.post(":partyID", "continue", use: continueSwiping)
        premium.delete(":partyID", use: end)

        // Community parties (Milestone 6): open-join parties inside a community.
        // Listing is free for members (a tease); creating/joining is premium.
        let community = routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .grouped("communities", ":communityID", "watch-parties")
        community.get(use: listCommunityParties)
        community.post(use: createCommunityParty)
        community.post(":partyID", "join", use: joinCommunityParty)
    }

    // MARK: - Community parties

    @Sendable
    func listCommunityParties(req: Request) async throws -> [WatchPartyDTO] {
        let (community, _, user) = try await loadCommunityMember(req)
        let userID = try user.requireID()

        let parties = try await WatchParty.query(on: req.db)
            .filter(\.$community.$id == community.requireID())
            .filter(\.$status != WatchPartyStatus.ended.rawValue)
            .with(\.$host)
            .with(\.$community)
            .with(\.$participants) { $0.with(\.$user) }
            .sort(\.$createdAt, .descending)
            .limit(10)
            .all()

        var out: [WatchPartyDTO] = []
        for party in parties {
            out.append(try await makeDTO(party, currentUserID: userID, on: req.db))
        }
        return out
    }

    @Sendable
    func createCommunityParty(req: Request) async throws -> WatchPartyDTO {
        let (community, _, user) = try await loadCommunityMember(req)
        let userID = try user.requireID()
        try requirePremium(user)
        let communityID = try community.requireID()
        let body = (try? req.content.decode(CreateCommunityPartyRequest.self)) ?? .init(genre: nil)

        // One live community party per host: hand their existing one back instead of stacking.
        if let existing = try await WatchParty.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .filter(\.$host.$id == userID)
            .filter(\.$status != WatchPartyStatus.ended.rawValue)
            .first() {
            let fresh = try await loadFullParty(try existing.requireID(), on: req.db)
            return try await makeDTO(fresh, currentUserID: userID, on: req.db)
        }

        let genre = body.genre?.trimmingCharacters(in: .whitespacesAndNewlines)
        let source: WatchPartySource = (genre?.isEmpty == false) ? .genre : .all
        let deck = try await buildDeck(
            source: source, genre: genre, participantIDs: [userID], on: req
        )
        guard !deck.isEmpty else {
            throw Abort(.badRequest, reason: "No movies available for this selection")
        }

        let encoded = try JSONEncoder().encode(deck)
        let party = WatchParty(
            hostID: userID,
            source: source,
            genre: genre?.isEmpty == true ? nil : genre,
            deckJSON: String(data: encoded, encoding: .utf8) ?? "[]",
            communityID: communityID
        )
        try await party.save(on: req.db)
        try await WatchPartyParticipant(
            partyID: try party.requireID(), userID: userID, status: .ready, isHost: true
        ).save(on: req.db)

        let fresh = try await loadFullParty(try party.requireID(), on: req.db)
        return try await makeDTO(fresh, currentUserID: userID, on: req.db)
    }

    @Sendable
    func joinCommunityParty(req: Request) async throws -> WatchPartyDTO {
        let (community, _, user) = try await loadCommunityMember(req)
        let userID = try user.requireID()
        try requirePremium(user)
        guard let partyID = req.parameters.get("partyID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid partyID")
        }
        guard let party = try await WatchParty.query(on: req.db)
            .filter(\.$id == partyID)
            .filter(\.$community.$id == community.requireID())
            .with(\.$host)
            .with(\.$community)
            .with(\.$participants, { $0.with(\.$user) })
            .first() else {
            throw Abort(.notFound)
        }
        guard party.status == WatchPartyStatus.lobby.rawValue
                || party.status == WatchPartyStatus.active.rawValue else {
            throw Abort(.badRequest, reason: "This party has already wrapped up")
        }

        if let mine = party.participants.first(where: { $0.$user.id == userID }) {
            // Rejoin (or first join after being counted out).
            if mine.status != WatchPartyParticipantStatus.ready.rawValue {
                mine.status = WatchPartyParticipantStatus.ready.rawValue
                try await mine.save(on: req.db)
            }
        } else {
            let inPlay = party.participants.filter {
                $0.status != WatchPartyParticipantStatus.declined.rawValue
                    && $0.status != WatchPartyParticipantStatus.left.rawValue
            }
            guard inPlay.count < Self.maxPartySize else {
                throw Abort(.badRequest, reason: "This party is full (\(Self.maxPartySize) people max)")
            }
            for p in inPlay {
                if try await SafetyController.isBlockedBetween(userID, p.$user.id, on: req.db) {
                    throw Abort(.forbidden, reason: "You can't join this party")
                }
            }
            try await WatchPartyParticipant(
                partyID: partyID, userID: userID, status: .ready, isHost: false
            ).save(on: req.db)
        }

        // Community parties start themselves as soon as two people are in.
        let fresh = try await loadFullParty(partyID, on: req.db)
        if fresh.status == WatchPartyStatus.lobby.rawValue {
            let readyCount = fresh.participants
                .filter { $0.status == WatchPartyParticipantStatus.ready.rawValue }.count
            if readyCount >= 2 {
                fresh.status = WatchPartyStatus.active.rawValue
                try await fresh.save(on: req.db)
            }
        }
        return try await makeDTO(fresh, currentUserID: userID, on: req.db)
    }

    private func requirePremium(_ user: User) throws {
        guard user.isPremium else {
            throw Abort(.paymentRequired,
                        reason: "This feature requires a Movie Buff premium subscription.")
        }
    }

    /// Loads the community in the path and requires the caller to be an active member.
    private func loadCommunityMember(_ req: Request) async throws -> (Community, CommunityMembership, User) {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let communityID = req.parameters.get("communityID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid communityID")
        }
        guard let community = try await Community.find(communityID, on: req.db) else {
            throw Abort(.notFound)
        }
        guard let membership = try await CommunityMembership.query(on: req.db)
            .filter(\.$community.$id == communityID)
            .filter(\.$user.$id == userID)
            .filter(\.$status == CommunityMemberStatus.active.rawValue)
            .first() else {
            throw Abort(.forbidden, reason: "Join the community to see its watch parties")
        }
        return (community, membership, user)
    }

    // MARK: - Listing

    @Sendable
    func listPending(req: Request) async throws -> [WatchPartyDTO] {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()

        // Parties the user is actively part of (not declined / left).
        let myRows = try await WatchPartyParticipant.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$status !~ [
                WatchPartyParticipantStatus.declined.rawValue,
                WatchPartyParticipantStatus.left.rawValue
            ])
            .all()
        let partyIDs = myRows.map { $0.$party.id }
        guard !partyIDs.isEmpty else { return [] }

        let parties = try await WatchParty.query(on: req.db)
            .filter(\.$id ~~ partyIDs)
            .filter(\.$status != WatchPartyStatus.ended.rawValue)
            .with(\.$host)
            .with(\.$community)
            .with(\.$participants) { $0.with(\.$user) }
            .sort(\.$createdAt, .descending)
            .all()

        var out: [WatchPartyDTO] = []
        for party in parties {
            out.append(try await makeDTO(party, currentUserID: userID, on: req.db))
        }
        return out
    }

    // MARK: - Create

    @Sendable
    func create(req: Request) async throws -> WatchPartyDTO {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        let body = try req.content.decode(CreateWatchPartyRequest.self)

        guard let sourceEnum = WatchPartySource(rawValue: body.source) else {
            throw Abort(.badRequest, reason: "Invalid source")
        }
        if sourceEnum == .genre, (body.genre ?? "").isEmpty {
            throw Abort(.badRequest, reason: "genre required when source == \"genre\"")
        }

        // Dedupe and drop self.
        let inviteeIDs = Array(Set(body.inviteeIDs)).filter { $0 != userID }
        guard !inviteeIDs.isEmpty else {
            throw Abort(.badRequest, reason: "Invite at least one person")
        }
        guard inviteeIDs.count <= Self.maxPartySize - 1 else {
            throw Abort(.badRequest, reason: "A watch party can have up to \(Self.maxPartySize) people")
        }

        // Make sure the invited users exist, aren't blocked either way, and are
        // accepted friends — invites by raw user ID would otherwise let anyone
        // spam push notifications at strangers.
        let inviteeUsers = try await User.query(on: req.db).filter(\.$id ~~ inviteeIDs).all()
        guard inviteeUsers.count == inviteeIDs.count else {
            throw Abort(.badRequest, reason: "One of the invited users no longer exists")
        }
        for id in inviteeIDs {
            if try await SafetyController.isBlockedBetween(userID, id, on: req.db) {
                throw Abort(.forbidden, reason: "You can't start a watch party with one of these users")
            }
            guard try await FriendController.acceptedFriendshipExists(userID, id, on: req.db) else {
                throw Abort(.forbidden, reason: "You can only invite friends to a watch party.")
            }
        }

        let participantIDs = [userID] + inviteeIDs

        // "Tonight" mode: restrict the deck to titles streamable on services everyone
        // in the party has. Shuffle decks come from saved lists, so the filter only
        // applies to browse-style decks.
        var sharedSourceIDs: [Int] = []
        let onlyShared = (body.onlyShared ?? false) && sourceEnum != .shuffle
        if onlyShared {
            sharedSourceIDs = try await sharedServiceSourceIDs(
                host: user, invitees: inviteeUsers, on: req
            )
        }

        let deck = try await buildDeck(
            source: sourceEnum,
            genre: body.genre,
            participantIDs: participantIDs,
            sourceIDs: sharedSourceIDs,
            on: req
        )
        if deck.isEmpty {
            throw Abort(.badRequest, reason: onlyShared
                ? "Couldn't find titles on services you all share — try without the filter."
                : "No movies available for this selection")
        }

        let encoded = try JSONEncoder().encode(deck)
        let party = WatchParty(
            hostID: userID,
            source: sourceEnum,
            genre: body.genre,
            deckJSON: String(data: encoded, encoding: .utf8) ?? "[]",
            onlyShared: onlyShared
        )
        try await party.save(on: req.db)
        let partyID = try party.requireID()

        // Host joins ready; invitees start as invited.
        try await WatchPartyParticipant(
            partyID: partyID, userID: userID, status: .ready, isHost: true
        ).save(on: req.db)
        for id in inviteeIDs {
            try await WatchPartyParticipant(
                partyID: partyID, userID: id, status: .invited, isHost: false
            ).save(on: req.db)
        }

        for id in inviteeIDs {
            await PushService.sendWatchPartyInvite(
                recipientID: id,
                senderDisplayName: user.displayName,
                partyID: partyID,
                on: req
            )
        }

        let fresh = try await loadFullParty(partyID, on: req.db)
        return try await makeDTO(fresh, currentUserID: userID, on: req.db)
    }

    // MARK: - Get

    @Sendable
    func get(req: Request) async throws -> WatchPartyDTO {
        let (_, party, userID) = try await loadParty(req)
        return try await makeDTO(party, currentUserID: userID, on: req.db)
    }

    // MARK: - Ready / start

    @Sendable
    func markReady(req: Request) async throws -> WatchPartyDTO {
        let (_, party, userID) = try await loadParty(req)
        guard party.status == WatchPartyStatus.lobby.rawValue else {
            throw Abort(.badRequest, reason: "This party has already started")
        }
        guard let mine = party.participants.first(where: { $0.$user.id == userID }) else {
            throw Abort(.forbidden)
        }
        mine.status = WatchPartyParticipantStatus.ready.rawValue
        try await mine.save(on: req.db)

        try await autoStartIfEveryoneReady(party, on: req.db)
        return try await makeDTO(party, currentUserID: userID, on: req.db)
    }

    @Sendable
    func hostStart(req: Request) async throws -> WatchPartyDTO {
        let (_, party, userID) = try await loadParty(req)
        guard let mine = party.participants.first(where: { $0.$user.id == userID }), mine.isHost else {
            throw Abort(.forbidden, reason: "Only the host can start the party")
        }
        guard party.status == WatchPartyStatus.lobby.rawValue else {
            throw Abort(.badRequest, reason: "This party has already started")
        }
        // Everyone who hasn't marked ready gets dropped from this session.
        for p in party.participants where p.status == WatchPartyParticipantStatus.invited.rawValue {
            p.status = WatchPartyParticipantStatus.declined.rawValue
            try await p.save(on: req.db)
        }
        let readyCount = party.participants.filter { $0.status == WatchPartyParticipantStatus.ready.rawValue }.count
        guard readyCount >= 2 else {
            throw Abort(.badRequest, reason: "You need at least one other person ready to start")
        }
        party.status = WatchPartyStatus.active.rawValue
        try await party.save(on: req.db)
        return try await makeDTO(party, currentUserID: userID, on: req.db)
    }

    @Sendable
    func inviteMore(req: Request) async throws -> WatchPartyDTO {
        let (user, party, userID) = try await loadParty(req)
        guard let mine = party.participants.first(where: { $0.$user.id == userID }), mine.isHost else {
            throw Abort(.forbidden, reason: "Only the host can invite more people")
        }
        guard party.status == WatchPartyStatus.lobby.rawValue else {
            throw Abort(.badRequest, reason: "You can only add people before the party starts")
        }
        let body = try req.content.decode(InviteMoreRequest.self)
        let partyID = try party.requireID()

        let existingIDs = Set(party.participants.map { $0.$user.id })
        let newIDs = Array(Set(body.inviteeIDs)).filter { $0 != userID && !existingIDs.contains($0) }
        guard !newIDs.isEmpty else {
            throw Abort(.badRequest, reason: "No new people to invite")
        }
        guard existingIDs.count + newIDs.count <= Self.maxPartySize else {
            throw Abort(.badRequest, reason: "A watch party can have up to \(Self.maxPartySize) people")
        }
        let newUsers = try await User.query(on: req.db).filter(\.$id ~~ newIDs).all()
        guard newUsers.count == newIDs.count else {
            throw Abort(.badRequest, reason: "One of the invited users no longer exists")
        }
        for id in newIDs {
            if try await SafetyController.isBlockedBetween(userID, id, on: req.db) {
                throw Abort(.forbidden, reason: "You can't invite one of these users")
            }
            guard try await FriendController.acceptedFriendshipExists(userID, id, on: req.db) else {
                throw Abort(.forbidden, reason: "You can only invite friends to a watch party.")
            }
        }
        for id in newIDs {
            try await WatchPartyParticipant(
                partyID: partyID, userID: id, status: .invited, isHost: false
            ).save(on: req.db)
            await PushService.sendWatchPartyInvite(
                recipientID: id,
                senderDisplayName: user.displayName,
                partyID: partyID,
                on: req
            )
        }

        let fresh = try await loadFullParty(partyID, on: req.db)
        return try await makeDTO(fresh, currentUserID: userID, on: req.db)
    }

    // MARK: - Decline / end / leave

    @Sendable
    func decline(req: Request) async throws -> HTTPStatus {
        let (user, party, userID) = try await loadParty(req)
        guard let mine = party.participants.first(where: { $0.$user.id == userID }) else {
            throw Abort(.forbidden)
        }
        if mine.isHost {
            try await party.delete(on: req.db)   // host cancels the whole party
        } else {
            mine.status = WatchPartyParticipantStatus.declined.rawValue
            try await mine.save(on: req.db)
            // Let the host know this invitee bowed out.
            await PushService.sendWatchPartyDecline(
                recipientID: party.$host.id,
                declinerDisplayName: user.displayName,
                partyID: try party.requireID(),
                on: req
            )
        }
        return .noContent
    }

    @Sendable
    func end(req: Request) async throws -> HTTPStatus {
        let (_, party, userID) = try await loadParty(req)
        guard let mine = party.participants.first(where: { $0.$user.id == userID }) else {
            throw Abort(.forbidden)
        }
        if mine.isHost {
            try await party.delete(on: req.db)
        } else {
            mine.status = WatchPartyParticipantStatus.left.rawValue
            try await mine.save(on: req.db)
        }
        return .noContent
    }

    // MARK: - Vote

    @Sendable
    func vote(req: Request) async throws -> WatchPartyVoteResult {
        let (user, party, userID) = try await loadParty(req)
        let body = try req.content.decode(WatchPartyVoteRequest.self)

        guard party.status == WatchPartyStatus.active.rawValue else {
            throw Abort(.badRequest, reason: "Party is not active")
        }
        let partyID = try party.requireID()

        // Idempotent upsert: if this user already voted on this movie, update the vote.
        let existing = try await WatchPartyVote.query(on: req.db)
            .filter(\.$party.$id == partyID)
            .filter(\.$user.$id == userID)
            .filter(\.$imdbID == body.imdbID)
            .first()
        if let existing {
            existing.vote = body.vote
            try await existing.save(on: req.db)
        } else {
            try await WatchPartyVote(
                partyID: partyID, userID: userID, imdbID: body.imdbID, vote: body.vote
            ).save(on: req.db)
        }

        var matchTriggered = false
        if body.vote, party.matchedImdbID == nil {
            // Active voters = participants who are ready (host included).
            let readyIDs = party.participants
                .filter { $0.status == WatchPartyParticipantStatus.ready.rawValue }
                .map { $0.$user.id }
            if readyIDs.count >= 2 {
                let yesVotes = try await WatchPartyVote.query(on: req.db)
                    .filter(\.$party.$id == partyID)
                    .filter(\.$imdbID == body.imdbID)
                    .filter(\.$vote == true)
                    .filter(\.$user.$id ~~ readyIDs)
                    .all()
                let yesUserIDs = Set(yesVotes.map { $0.$user.id })
                // Match only when EVERY ready participant has swiped right.
                if yesUserIDs.count == readyIDs.count {
                    party.status = WatchPartyStatus.matched.rawValue
                    party.matchedImdbID = body.imdbID
                    try await party.save(on: req.db)
                    for p in party.participants where p.wantsContinue {
                        p.wantsContinue = false
                        try await p.save(on: req.db)
                    }
                    matchTriggered = true
                    for id in readyIDs where id != userID {
                        await PushService.sendWatchPartyMatch(
                            recipientID: id,
                            senderDisplayName: user.displayName,
                            partyID: partyID,
                            imdbID: body.imdbID,
                            on: req
                        )
                    }
                }
            }
        }

        let dto = try await makeDTO(party, currentUserID: userID, on: req.db)
        return WatchPartyVoteResult(party: dto, matchTriggered: matchTriggered)
    }

    // MARK: - Continue after a match

    @Sendable
    func continueSwiping(req: Request) async throws -> WatchPartyDTO {
        let (_, party, userID) = try await loadParty(req)
        guard party.status == WatchPartyStatus.matched.rawValue else {
            throw Abort(.badRequest, reason: "Party is not in matched state")
        }
        guard let mine = party.participants.first(where: { $0.$user.id == userID }) else {
            throw Abort(.forbidden)
        }
        mine.wantsContinue = true
        try await mine.save(on: req.db)

        let ready = party.participants.filter { $0.status == WatchPartyParticipantStatus.ready.rawValue }
        if !ready.isEmpty, ready.allSatisfy({ $0.wantsContinue }) {
            party.status = WatchPartyStatus.active.rawValue
            party.matchedImdbID = nil
            try await party.save(on: req.db)
            for p in party.participants where p.wantsContinue {
                p.wantsContinue = false
                try await p.save(on: req.db)
            }
        }
        return try await makeDTO(party, currentUserID: userID, on: req.db)
    }

    // MARK: - Helpers

    /// Flip a lobby to active once every still-in participant is ready (≥2 of them).
    private func autoStartIfEveryoneReady(_ party: WatchParty, on db: any Database) async throws {
        guard party.status == WatchPartyStatus.lobby.rawValue else { return }
        let inPlay = party.participants.filter {
            $0.status != WatchPartyParticipantStatus.declined.rawValue
                && $0.status != WatchPartyParticipantStatus.left.rawValue
        }
        let allReady = inPlay.allSatisfy { $0.status == WatchPartyParticipantStatus.ready.rawValue }
        if allReady, inPlay.count >= 2 {
            party.status = WatchPartyStatus.active.rawValue
            try await party.save(on: db)
        }
    }

    private func loadFullParty(_ partyID: UUID, on db: any Database) async throws -> WatchParty {
        let party = try await WatchParty.query(on: db)
            .filter(\.$id == partyID)
            .with(\.$host)
            .with(\.$community)
            .with(\.$participants) { $0.with(\.$user) }
            .first()
        guard let party else {
            throw Abort(.notFound)
        }
        return party
    }

    private func loadParty(_ req: Request) async throws -> (User, WatchParty, UUID) {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let partyID = req.parameters.get("partyID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid partyID")
        }
        let party = try await loadFullParty(partyID, on: req.db)
        guard party.participants.contains(where: { $0.$user.id == userID }) else {
            throw Abort(.forbidden)
        }
        return (user, party, userID)
    }

    private func makeDTO(
        _ party: WatchParty,
        currentUserID: User.IDValue,
        on db: any Database
    ) async throws -> WatchPartyDTO {
        let deck: [WatchPartyDeckEntry] = (
            try? JSONDecoder().decode(
                [WatchPartyDeckEntry].self,
                from: Data(party.deckJSON.utf8)
            )
        ) ?? []

        let partyID = try party.requireID()
        let myVotes = try await WatchPartyVote.query(on: db)
            .filter(\.$party.$id == partyID)
            .filter(\.$user.$id == currentUserID)
            .all()

        let participants = try party.participants.map { p in
            WatchPartyParticipantDTO(
                user: try UserDTO(p.user),
                status: p.status,
                isHost: p.isHost,
                isReady: p.status == WatchPartyParticipantStatus.ready.rawValue,
                wantsContinue: p.wantsContinue
            )
        }
        let mine = party.participants.first { $0.$user.id == currentUserID }

        return WatchPartyDTO(
            id: partyID,
            host: try UserDTO(party.host),
            participants: participants,
            source: party.source,
            genre: party.genre,
            status: party.status,
            deck: deck,
            onlyShared: party.onlyShared ?? false,
            matchedImdbID: party.matchedImdbID,
            myStatus: mine?.status ?? WatchPartyParticipantStatus.invited.rawValue,
            isHost: mine?.isHost ?? false,
            iWantContinue: mine?.wantsContinue ?? false,
            myVotedImdbIDs: myVotes.map(\.imdbID),
            createdAt: party.createdAt,
            communityID: party.$community.id,
            communityName: party.$community.value.flatMap { $0?.name }
        )
    }

    // MARK: - Deck generation

    private func buildDeck(
        source: WatchPartySource,
        genre: String?,
        participantIDs: [User.IDValue],
        sourceIDs: [Int] = [],
        on req: Request
    ) async throws -> [WatchPartyDeckEntry] {
        switch source {
        case .shuffle:
            return try await shuffleDeck(participantIDs: participantIDs, on: req.db)
        case .genre:
            if !sourceIDs.isEmpty {
                return try await sharedServicesDeck(genre: genre, sourceIDs: sourceIDs, on: req)
            }
            return try await browsedDeck(genre: genre, on: req)
        case .all:
            if !sourceIDs.isEmpty {
                return try await sharedServicesDeck(genre: nil, sourceIDs: sourceIDs, on: req)
            }
            return try await browsedDeck(genre: nil, on: req)
        }
    }

    /// Resolves the WatchMode source IDs for the services *everyone* in the party has.
    /// People who haven't filled in "My services" don't constrain the intersection.
    private func sharedServiceSourceIDs(
        host: User,
        invitees: [User],
        on req: Request
    ) async throws -> [Int] {
        let serviceSets = ([host] + invitees)
            .map { Set(InterestTags.parse($0.services).map { $0.lowercased() }) }
            .filter { !$0.isEmpty }
        guard let first = serviceSets.first else {
            throw Abort(.badRequest, reason: "Add your streaming services in your profile to use this filter.")
        }
        let shared = serviceSets.dropFirst().reduce(first) { $0.intersection($1) }
        guard !shared.isEmpty else {
            throw Abort(.badRequest, reason: "You don't share any streaming services with this group — try without the filter.")
        }

        let watchmode = try WatchModeService.make(for: req)
        let catalog = try await WatchModeCache.shared.sources(using: watchmode)
        let ids = StreamingCatalog.sourceIDs(forServices: Array(shared), in: catalog)
        guard !ids.isEmpty else {
            throw Abort(.badRequest, reason: "Couldn't match your services to a streaming catalog — try without the filter.")
        }
        return ids
    }

    /// A browse-style deck limited to the given WatchMode sources ("Tonight" mode).
    private func sharedServicesDeck(
        genre: String?,
        sourceIDs: [Int],
        on req: Request
    ) async throws -> [WatchPartyDeckEntry] {
        let watchmode = try WatchModeService.make(for: req)
        var genreID: Int? = nil
        if let genre, !genre.isEmpty {
            genreID = try await MovieController.resolveGenreID(named: genre, req: req)
        }
        let list = try await WatchModeCache.shared.listTitles(
            genreID: genreID, sourceIDs: sourceIDs, page: 1, using: watchmode
        )
        let imdbIDs = list.titles.compactMap(\.imdbID).prefix(30)

        // Resolve posters/titles through OMDB (same pipeline the browse tab uses).
        let omdb = try OMDBService.make(for: req)
        var entries: [WatchPartyDeckEntry] = await withTaskGroup(of: (Int, WatchPartyDeckEntry?).self) { group in
            for (index, id) in imdbIDs.enumerated() {
                group.addTask {
                    do {
                        let detail = try await OMDBDetailCache.shared.detail(for: id, using: omdb)
                        return (index, WatchPartyDeckEntry(
                            imdbID: detail.imdbID,
                            title: detail.title,
                            year: detail.year,
                            type: "movie",
                            poster: detail.poster
                        ))
                    } catch {
                        req.logger.warning("OMDB detail failed for \(id) during shared deck: \(error)")
                        return (index, nil)
                    }
                }
            }
            var indexed: [(Int, WatchPartyDeckEntry)] = []
            for await (index, entry) in group {
                if let entry { indexed.append((index, entry)) }
            }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }
        entries.shuffle()
        return entries
    }

    private func shuffleDeck(
        participantIDs: [User.IDValue],
        on db: any Database
    ) async throws -> [WatchPartyDeckEntry] {
        let saved = try await SavedMovie.query(on: db)
            .filter(\.$user.$id ~~ participantIDs)
            .all()
        var seen = Set<String>()
        var entries: [WatchPartyDeckEntry] = []
        for movie in saved {
            if seen.insert(movie.imdbID).inserted {
                entries.append(WatchPartyDeckEntry(
                    imdbID: movie.imdbID,
                    title: movie.title,
                    year: movie.year,
                    type: nil,
                    poster: movie.posterURL
                ))
            }
        }
        entries.shuffle()
        return Array(entries.prefix(30))
    }

    private func browsedDeck(genre: String?, on req: Request) async throws -> [WatchPartyDeckEntry] {
        // Reuse the shared browse pipeline from MovieController.
        let response = try await MovieController.browseMovies(category: genre, page: 1, req: req)
        var entries = response.results.prefix(30).map {
            WatchPartyDeckEntry(
                imdbID: $0.imdbID,
                title: $0.title,
                year: $0.year,
                type: $0.type,
                poster: $0.poster
            )
        }
        entries.shuffle()
        return entries
    }
}
