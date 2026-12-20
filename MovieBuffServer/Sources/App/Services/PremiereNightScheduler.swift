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
