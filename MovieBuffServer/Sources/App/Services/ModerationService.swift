import Vapor
import Fluent

/// Fans moderation events out to app admins (`users.is_admin = true`) and
/// delivers decisions back to creators. Every alert is both a persistent
/// in-app notification (survives until read) and a push (best-effort).
enum ModerationService {
    static func admins(on db: any Database) async throws -> [User] {
        try await User.query(on: db)
            .filter(\.$isAdmin == true)
            .all()
    }

    /// Notify every admin. Best-effort: moderation fan-out must never fail the
    /// user-facing request that triggered it.
    static func notifyAdmins(
        type: String,
        title: String,
        body: String,
        communityID: UUID?,
        on req: Request
    ) async {
        let admins = (try? await admins(on: req.db)) ?? []
        guard !admins.isEmpty else {
            req.logger.notice("Moderation alert '\(title)' had no admins to notify — set is_admin=true on your account in the DB.")
            return
        }
        for admin in admins {
            guard let adminID = admin.id else { continue }
            await notify(userID: adminID, type: type, title: title, body: body,
                         communityID: communityID, on: req)
        }
    }

    /// Notify one user (e.g. a proposal's creator about the review decision).
    static func notify(
        userID: User.IDValue,
        type: String,
        title: String,
        body: String,
        communityID: UUID?,
        on req: Request
    ) async {
        let notification = UserNotification(
            userID: userID, type: type, title: title,
            body: String(body.prefix(1000)), communityID: communityID
        )
        do {
            try await notification.save(on: req.db)
        } catch {
            req.logger.warning("Couldn't store notification for \(userID): \(error)")
        }
        await PushService.sendModerationAlert(
            recipientID: userID, title: title, body: String(body.prefix(160)),
            type: type, communityID: communityID, on: req
        )
    }
}
