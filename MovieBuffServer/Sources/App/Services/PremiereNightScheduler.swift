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
}
