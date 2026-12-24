import Vapor
import Fluent

/// Background 5-minute loop for re-engagement pushes:
///
/// 1. TONIGHT — Friday evenings (UTC hour from `TONIGHT_PUSH_HOUR_UTC`,
///    default 22), premium users with a device token get a "Tonight picks are
///    ready" nudge, at most once per 5 days.
/// 2. COMMUNITY DIGEST — users with unread in-app notifications newer than
///    their last digest get a "N new updates" push, at most once per 6 hours.
///
/// Both stamps are written BEFORE sending (claim-first, same posture as
/// `PremiereNightScheduler`): a crash mid-send can only under-notify.
enum EngagementPushScheduler {
    private struct TaskKey: StorageKey {
        typealias Value = Task<Void, Never>
    }

    /// At most this many digest pushes per tick, so one sweep can't stampede APNs.
    static let digestBatchLimit = 200
    /// At most this many unread notifications examined per tick.
    static let digestScanLimit = 2000
    static let defaultTonightHourUTC = 22

    static func start(_ app: Application) {
        guard app.storage[TaskKey.self] == nil else { return }
        let task = Task {
            while !Task.isCancelled {
                await tick(app)
                try? await Task.sleep(for: .seconds(300))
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

    static func tick(_ app: Application) async {
        await sendTonightPushes(app)
        await sendDigestPushes(app)
    }

    // MARK: - Tonight (Friday night picks)

    private static func sendTonightPushes(_ app: Application) async {
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let parts = calendar.dateComponents([.weekday, .hour], from: now)
        let targetHour = Environment.get("TONIGHT_PUSH_HOUR_UTC").flatMap(Int.init) ?? defaultTonightHourUTC
        // weekday 6 == Friday in the Gregorian calendar (Sunday == 1).
        guard parts.weekday == 6, parts.hour == targetHour else { return }

        do {
            let tokenUserIDs = Set(
                try await DeviceToken.query(on: app.db)
                    .filter(\.$platform == DevicePlatform.ios.rawValue)
                    .all()
                    .map { $0.$user.id }
            )
            guard !tokenUserIDs.isEmpty else { return }

            // `isPremium` is computed (tier override + expiry), so eligibility is
            // decided in memory. User counts are modest; this runs 12 ticks/week.
            let cutoff = now.addingTimeInterval(-5 * 24 * 60 * 60)
            let users = try await User.query(on: app.db).all()
            var sent = 0
            for user in users {
                guard let userID = user.id,
                      user.isPremium,
                      tokenUserIDs.contains(userID) else { continue }
                if let last = user.lastTonightPushAt, last > cutoff { continue }

                user.lastTonightPushAt = now
                try await user.save(on: app.db)   // claim before sending
                await PushService.sendTonight(recipientID: userID, on: app)
                sent += 1
            }
            if sent > 0 {
                app.logger.info("Tonight push sent to \(sent) premium user(s).")
            }
        } catch {
            app.logger.warning("Tonight push sweep failed: \(error)")
        }
    }

    // MARK: - Community digest (unread in-app notifications)

    private static func sendDigestPushes(_ app: Application) async {
        let now = Date()
        do {
            let unread = try await UserNotification.query(on: app.db)
                .filter(\.$isRead == false)
                .sort(\.$createdAt, .descending)
                .limit(digestScanLimit)
                .all()
            guard !unread.isEmpty else { return }

            var byUser: [UUID: [UserNotification]] = [:]
            for notification in unread {
                byUser[notification.$user.id, default: []].append(notification)
            }

            let userIDs = Array(byUser.keys)
            let tokenUserIDs = Set(
                try await DeviceToken.query(on: app.db)
                    .filter(\.$user.$id ~~ userIDs)
                    .filter(\.$platform == DevicePlatform.ios.rawValue)
                    .all()
                    .map { $0.$user.id }
            )
            guard !tokenUserIDs.isEmpty else { return }

            let users = try await User.query(on: app.db)
                .filter(\.$id ~~ Array(tokenUserIDs))
                .all()

            var sent = 0
            for user in users {
                guard sent < digestBatchLimit else { break }
                guard let userID = user.id, let notifications = byUser[userID] else { continue }

                // Never push a digest to anyone we digested in the last 6 hours.
                if let last = user.lastDigestPushAt,
                   now.timeIntervalSince(last) < 6 * 60 * 60 { continue }

                // Only count notifications newer than the last digest (all of
                // them when we've never sent one).
                let fresh: [UserNotification]
                if let last = user.lastDigestPushAt {
                    fresh = notifications.filter { ($0.createdAt ?? .distantPast) > last }
                } else {
                    fresh = notifications
                }
                guard !fresh.isEmpty else { continue }

                user.lastDigestPushAt = now
                try await user.save(on: app.db)   // claim before sending
                await PushService.sendCommunityDigest(recipientID: userID, unreadCount: fresh.count, on: app)
                sent += 1
            }
            if sent > 0 {
                app.logger.info("Community digest sent to \(sent) user(s).")
            }
        } catch {
            app.logger.warning("Digest push sweep failed: \(error)")
        }
    }
}
