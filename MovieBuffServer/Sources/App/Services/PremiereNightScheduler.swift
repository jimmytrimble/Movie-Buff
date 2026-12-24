import Vapor
import Fluent

/// Background minute-loop that pushes "it's starting" to everyone who RSVP'd to a
/// premiere night. Single-instance friendly (Render): the `notifiedAt` stamp is
/// written before sending, so a crash mid-send can only under-notify, never spam.
enum PremiereNightScheduler {
    private struct TaskKey: StorageKey {
        typealias Value = Task<Void, Never>
    }

    static func start(_ app: Application) {
        guard app.storage[TaskKey.self] == nil else { return }
        let task = Task {
            while !Task.isCancelled {
                await tick(app)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        app.storage[TaskKey.self] = task
        app.lifecycle.use(Shutdown())
    }

    private struct Shutdown: LifecycleHandler {
        func shutdown(_ app: Application) {
            app.storage[TaskKey.self]?.cancel()
        }
    }

    private static func tick(_ app: Application) async {
        let now = Date()
        // Only events whose start just passed. The lower bound keeps a rebooted
        // server from blasting notifications for long-finished events.
        let recent = now.addingTimeInterval(-15 * 60)
        do {
            let due = try await CommunityEvent.query(on: app.db)
                .filter(\.$startsAt <= now)
                .filter(\.$startsAt > recent)
                .filter(\.$notifiedAt == nil)
                .with(\.$community)
                .with(\.$rsvps)
                .all()

            for event in due {
                event.notifiedAt = now
                try await event.save(on: app.db)   // claim before sending
                let eventID = try event.requireID()
                let communityID = event.$community.id
                app.logger.info("Premiere night \(eventID) starting — notifying \(event.rsvps.count) RSVPs")
                await openPremiereLobby(for: event, communityID: communityID, on: app)
                for rsvp in event.rsvps {
                    await PushService.sendPremiereStarting(
                        recipientID: rsvp.$user.id,
                        communityID: communityID,
                        communityName: event.community.name,
                        movieTitle: event.movieTitle,
                        imdbID: event.imdbID,
                        on: app
                    )
                }
            }
        } catch {
            app.logger.warning("Premiere scheduler tick failed: \(error)")
        }

        await closeDuePolls(app)
    }

    // MARK: - Weekly poll → premiere night

    /// Closes polls whose voting deadline passed: picks the winner (max votes;
    /// tie → earliest-created option), schedules the premiere night, RSVPs the
    /// voters + poll creator so the existing "starting now" machinery reaches
    /// them, and announces the result to the whole community. The poll is marked
    /// closed BEFORE any push goes out (claim-first) so a reboot can't double-send.
    private static func closeDuePolls(_ app: Application) async {
        let now = Date()
        do {
            let due = try await CommunityPoll.query(on: app.db)
                .filter(\.$status == CommunityPollStatus.open.rawValue)
                .filter(\.$closesAt <= now)
                .with(\.$options)
                .with(\.$community)
                .all()
            for poll in due {
                do {
                    try await close(poll, on: app)
                } catch {
                    app.logger.warning("Couldn't close poll \(poll.id?.uuidString ?? "?"): \(error)")
                }
            }
        } catch {
            app.logger.warning("Poll scheduler sweep failed: \(error)")
        }
    }

    private static func close(_ poll: CommunityPoll, on app: Application) async throws {
        let pollID = try poll.requireID()
        let communityID = poll.$community.id

        // Winner: most votes; ties go to the earliest-added option. An option
        // needs at least one vote — all-zero polls close with no winner.
        var winner: CommunityPollOption?
        var winnerVotes = 0
        let optionsByAge = poll.options.sorted {
            ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast)
        }
        for option in optionsByAge {
            let count = try await CommunityPollVote.query(on: app.db)
                .filter(\.$option.$id == option.requireID())
                .count()
            if count > winnerVotes {
                winner = option
                winnerVotes = count
            }
        }

        // Claim before sending anything: closed + winner fields first.
        poll.status = CommunityPollStatus.closed.rawValue
        if let winner {
            poll.winnerIMDbID = winner.imdbID
            poll.winnerTitle = winner.title
            poll.winnerPoster = winner.poster
        }
        try await poll.save(on: app.db)

        guard let winner else {
            app.logger.info("Poll \(pollID) closed with no votes — no premiere scheduled.")
            return
        }
        app.logger.info("Poll \(pollID) closed — '\(winner.title)' won with \(winnerVotes) vote(s).")

        // Schedule the premiere night. Mirrors CommunityEventController.create,
        // so the existing premiere-push loop announces it when it starts.
        let event = CommunityEvent(
            communityID: communityID,
            creatorID: poll.$creator.id,
            movieTitle: winner.title,
            imdbID: winner.imdbID,
            posterURL: winner.poster,
            startsAt: poll.eventAt
        )
        try await event.save(on: app.db)
        let eventID = try event.requireID()

        // RSVP every voter plus the poll creator so the "starting now" push
        // reaches the people who planned this night.
        var attendeeIDs = try await CommunityPollVote.query(on: app.db)
            .filter(\.$poll.$id == pollID)
            .all()
            .map { $0.$user.id }
        attendeeIDs.append(poll.$creator.id)
        var seen = Set<UUID>()
        for userID in attendeeIDs where seen.insert(userID).inserted {
            do {
                try await CommunityEventRSVP(eventID: eventID, userID: userID).save(on: app.db)
            } catch where isConstraintViolation(error) {
                continue
            }
        }

        // Announce the result to every active member right away.
        let members = try await CommunityMembership.query(on: app.db)
            .filter(\.$community.$id == communityID)
            .filter(\.$status == CommunityMemberStatus.active.rawValue)
            .all()
        for member in members {
            await PushService.sendPollResult(
                recipientID: member.$user.id,
                communityID: communityID,
                communityName: poll.community.name,
                movieTitle: winner.title,
                on: app
            )
        }
    }

    /// Auto-opens a live audio lobby when a premiere starts, hosted by the event's
    /// creator, so people tapping the push land in an already-live room. Best-effort:
    /// a failure here never blocks the notifications. Skipped when LiveKit isn't
    /// configured (no audio backend to connect to) or the creator already hosts a
    /// live room in the community (they opened their own lobby early).
    private static func openPremiereLobby(
        for event: CommunityEvent,
        communityID: Community.IDValue,
        on app: Application
    ) async {
        guard LiveKitConfig.isConfigured else { return }
        do {
            let existing = try await CommunityRoom.query(on: app.db)
                .filter(\.$community.$id == communityID)
                .filter(\.$host.$id == event.$creator.id)
                .filter(\.$status == CommunityRoomStatus.live.rawValue)
                .first()
            guard existing == nil else { return }

            let room = CommunityRoom(
                communityID: communityID,
                hostID: event.$creator.id,
                title: "🍿 \(event.movieTitle) — Premiere",
                livekitRoom: "community-\(communityID.uuidString)-\(UUID().uuidString)"
            )
            try await room.save(on: app.db)
            app.logger.info("Opened premiere lobby room for event \(event.id?.uuidString ?? "?")")
        } catch {
            app.logger.warning("Couldn't open premiere lobby for event \(event.id?.uuidString ?? "?"): \(error)")
        }
    }
}
