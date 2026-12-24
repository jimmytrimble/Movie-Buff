import Vapor
import Fluent
import APNSCore
import VaporAPNS

/// Set to `true` in `configureAPNS` once an APNs container is actually registered.
/// Accessing `req.apns.client` with no container configured TRAPS (crashes the
/// process), so every send must gate on this — guarding on `APNS_BUNDLE_ID` alone
/// is not enough, since that env var can be set while the container failed to load.
struct APNSConfiguredKey: StorageKey {
    typealias Value = Bool
}

extension Application {
    var apnsConfigured: Bool { storage[APNSConfiguredKey.self] ?? false }
}

extension Request {
    var apnsConfigured: Bool { application.apnsConfigured }
}

/// Best-effort push notification helper. All calls log-and-swallow failures so a broken
/// APNs configuration or an invalid device token never breaks the calling business logic.
enum PushService {
    struct SharePayload: Codable {
        let type: String      // "movie_share"
        let imdbID: String
        let shareID: String?
    }

    struct WatchPartyPayload: Codable {
        let type: String        // "watch_party_invite" | "watch_party_match" | "watch_party_decline"
        let partyID: String
        let imdbID: String?
    }

    struct MessagePayload: Codable {
        let type: String        // "direct_message"
        let senderID: String
    }

    struct PremierePayload: Codable {
        let type: String        // "premiere_starting"
        let communityID: String
        let imdbID: String?
    }

    struct CommunityPayload: Codable {
        let type: String        // "community_mention" | "community_live"
        let communityID: String
    }

    struct ModerationPayload: Codable {
        let type: String        // "community_report" | "proposal_review" | "proposal_decision"
        let communityID: String?
    }

    /// Moderation traffic: report alerts and proposal reviews to admins,
    /// decisions back to creators. Pairs with a stored UserNotification.
    static func sendModerationAlert(
        recipientID: User.IDValue,
        title: String,
        body: String,
        type: String,
        communityID: UUID?,
        on req: Request
    ) async {
        await sendGeneric(
            to: recipientID,
            title: title,
            subtitle: nil,
            body: body,
            payload: ModerationPayload(type: type, communityID: communityID?.uuidString),
            on: req
        )
    }

    struct SharedListPayload: Codable {
        let type: String        // "shared_list_add"
        let friendID: String
        let imdbID: String
    }

    /// A friend added a movie to the shared watchlist the recipient has with them.
    static func sendSharedListAdd(
        recipientID: User.IDValue,
        adderDisplayName: String,
        adderID: UUID,
        movieTitle: String,
        imdbID: String,
        on req: Request
    ) async {
        await sendGeneric(
            to: recipientID,
            title: "\(adderDisplayName) added to your shared list",
            subtitle: nil,
            body: movieTitle,
            payload: SharedListPayload(
                type: "shared_list_add",
                friendID: adderID.uuidString,
                imdbID: imdbID
            ),
            on: req
        )
    }

    /// Someone @-mentioned the recipient in a community chat they're not currently in.
    static func sendCommunityMention(
        recipientID: User.IDValue,
        senderDisplayName: String,
        communityID: UUID,
        communityName: String,
        preview: String,
        on req: Request
    ) async {
        await sendGeneric(
            to: recipientID,
            title: "\(senderDisplayName) mentioned you",
            subtitle: communityName,
            body: preview,
            payload: CommunityPayload(type: "community_mention", communityID: communityID.uuidString),
            on: req
        )
    }

    /// A proposed community the recipient voted for reached its threshold and went live.
    static func sendCommunityLive(
        recipientID: User.IDValue,
        communityID: UUID,
        communityName: String,
        on req: Request
    ) async {
        await sendGeneric(
            to: recipientID,
            title: "🎉 \(communityName) is live",
            subtitle: nil,
            body: "The community you voted for hit its goal — you're in. Come say hi.",
            payload: CommunityPayload(type: "community_live", communityID: communityID.uuidString),
            on: req
        )
    }

    /// Application-scoped send for background jobs (no Request available).
    static func sendPremiereStarting(
        recipientID: User.IDValue,
        communityID: UUID,
        communityName: String,
        movieTitle: String,
        imdbID: String?,
        on app: Application
    ) async {
        guard app.apnsConfigured,
              let bundleID = Environment.get("APNS_BUNDLE_ID"), !bundleID.isEmpty else { return }
        let tokens: [DeviceToken]
        do {
            tokens = try await DeviceToken.query(on: app.db)
                .filter(\.$user.$id == recipientID)
                .filter(\.$platform == DevicePlatform.ios.rawValue)
                .all()
        } catch { return }
        let payload = PremierePayload(
            type: "premiere_starting",
            communityID: communityID.uuidString,
            imdbID: imdbID
        )
        for token in tokens {
            let alert = APNSAlertNotification(
                alert: APNSAlertNotificationContent(
                    title: .raw("🍿 Premiere night is starting"),
                    subtitle: .raw(movieTitle),
                    body: .raw("The \(communityName) community is pressing play — hop in.")
                ),
                expiration: .immediately,
                priority: .immediately,
                topic: bundleID,
                payload: payload,
                sound: .default
            )
            do {
                try await app.apns.client.sendAlertNotification(alert, deviceToken: token.token)
            } catch let error as APNSError where error.reason == .badDeviceToken || error.reason == .unregistered {
                try? await token.delete(on: app.db)
            } catch {
                app.logger.warning("Premiere push failed: \(error)")
            }
        }
    }

    struct EngagementPayload: Codable {
        let type: String        // "tonight" | "community_digest"
    }

    /// Friday-evening "Tonight picks are ready" nudge (premium users).
    /// Application-scoped: sent from the engagement scheduler, no Request.
    static func sendTonight(recipientID: User.IDValue, on app: Application) async {
        await sendGeneric(
            to: recipientID,
            title: "Movie night? 🍿",
            subtitle: nil,
            body: "Your Tonight picks are ready — find something everyone will love.",
            payload: EngagementPayload(type: "tonight"),
            on: app
        )
    }

    /// "You have N new updates" digest for unread in-app notifications.
    /// Application-scoped: sent from the engagement scheduler, no Request.
    static func sendCommunityDigest(recipientID: User.IDValue, unreadCount: Int, on app: Application) async {
        let plural = unreadCount == 1 ? "" : "s"
        await sendGeneric(
            to: recipientID,
            title: "Movie Buff",
            subtitle: nil,
            body: "You have \(unreadCount) new update\(plural) waiting for you.",
            payload: EngagementPayload(type: "community_digest"),
            on: app
        )
    }

    /// A community poll closed and the winner's premiere night is on the books.
    /// Application-scoped: sent from the poll scheduler, no Request.
    static func sendPollResult(
        recipientID: User.IDValue,
        communityID: UUID,
        communityName: String,
        movieTitle: String,
        on app: Application
    ) async {
        await sendGeneric(
            to: recipientID,
            title: communityName,
            subtitle: nil,
            body: "The votes are in — \(movieTitle) won! Premiere night is scheduled. 🍿",
            payload: CommunityPayload(type: "community_poll_result", communityID: communityID.uuidString),
            on: app
        )
    }

    static func sendMessageNotification(
        recipientID: User.IDValue,
        senderID: User.IDValue,
        senderDisplayName: String,
        preview: String,
        on req: Request
    ) async {
        await sendGeneric(
            to: recipientID,
            title: senderDisplayName,
            subtitle: nil,
            body: preview,
            payload: MessagePayload(type: "direct_message", senderID: senderID.uuidString),
            on: req
        )
    }

    static func sendWatchPartyInvite(
        recipientID: User.IDValue,
        senderDisplayName: String,
        partyID: UUID,
        on req: Request
    ) async {
        await sendGeneric(
            to: recipientID,
            title: "Watch Party invite",
            subtitle: "\(senderDisplayName) wants to pick a movie with you",
            body: nil,
            payload: WatchPartyPayload(
                type: "watch_party_invite",
                partyID: partyID.uuidString,
                imdbID: nil
            ),
            on: req
        )
    }

    static func sendWatchPartyMatch(
        recipientID: User.IDValue,
        senderDisplayName: String,
        partyID: UUID,
        imdbID: String,
        on req: Request
    ) async {
        await sendGeneric(
            to: recipientID,
            title: "It's a match!",
            subtitle: "You and \(senderDisplayName) both picked a movie",
            body: nil,
            payload: WatchPartyPayload(
                type: "watch_party_match",
                partyID: partyID.uuidString,
                imdbID: imdbID
            ),
            on: req
        )
    }

    static func sendWatchPartyDecline(
        recipientID: User.IDValue,
        declinerDisplayName: String,
        partyID: UUID,
        on req: Request
    ) async {
        await sendGeneric(
            to: recipientID,
            title: "Watch Party declined",
            subtitle: "\(declinerDisplayName) can't make your watch party",
            body: nil,
            payload: WatchPartyPayload(
                type: "watch_party_decline",
                partyID: partyID.uuidString,
                imdbID: nil
            ),
            on: req
        )
    }

    private static func sendGeneric<P: Codable & Sendable>(
        to recipientID: User.IDValue,
        title: String,
        subtitle: String?,
        body: String?,
        payload: P,
        on req: Request
    ) async {
        guard req.apnsConfigured,
              let bundleID = Environment.get("APNS_BUNDLE_ID"), !bundleID.isEmpty else { return }
        let tokens: [DeviceToken]
        do {
            tokens = try await DeviceToken.query(on: req.db)
                .filter(\.$user.$id == recipientID)
                .filter(\.$platform == DevicePlatform.ios.rawValue)
                .all()
        } catch { return }
        for token in tokens {
            let alert = APNSAlertNotification(
                alert: APNSAlertNotificationContent(
                    title: .raw(title),
                    subtitle: subtitle.map { .raw($0) },
                    body: body.map { .raw($0) }
                ),
                expiration: .immediately,
                priority: .immediately,
                topic: bundleID,
                payload: payload,
                sound: .default
            )
            do {
                try await req.apns.client.sendAlertNotification(alert, deviceToken: token.token)
            } catch let error as APNSError where error.reason == .badDeviceToken || error.reason == .unregistered {
                try? await token.delete(on: req.db)
            } catch {
                req.logger.warning("Push send failed: \(error)")
            }
        }
    }

    /// Application-scoped twin of the Request-based `sendGeneric` for background
    /// jobs (schedulers) that have no Request. Same best-effort semantics.
    private static func sendGeneric<P: Codable & Sendable>(
        to recipientID: User.IDValue,
        title: String,
        subtitle: String?,
        body: String?,
        payload: P,
        on app: Application
    ) async {
        guard app.apnsConfigured,
              let bundleID = Environment.get("APNS_BUNDLE_ID"), !bundleID.isEmpty else { return }
        let tokens: [DeviceToken]
        do {
            tokens = try await DeviceToken.query(on: app.db)
                .filter(\.$user.$id == recipientID)
                .filter(\.$platform == DevicePlatform.ios.rawValue)
                .all()
        } catch { return }
        for token in tokens {
            let alert = APNSAlertNotification(
                alert: APNSAlertNotificationContent(
                    title: .raw(title),
                    subtitle: subtitle.map { .raw($0) },
                    body: body.map { .raw($0) }
                ),
                expiration: .immediately,
                priority: .immediately,
                topic: bundleID,
                payload: payload,
                sound: .default
            )
            do {
                try await app.apns.client.sendAlertNotification(alert, deviceToken: token.token)
            } catch let error as APNSError where error.reason == .badDeviceToken || error.reason == .unregistered {
                try? await token.delete(on: app.db)
            } catch {
                app.logger.warning("Push send failed: \(error)")
            }
        }
    }

    static func sendShareNotification(
        recipientID: User.IDValue,
        senderDisplayName: String,
        movieTitle: String,
        message: String?,
        imdbID: String,
        shareID: UUID?,
        on req: Request
    ) async {
        guard req.apnsConfigured,
              let bundleID = Environment.get("APNS_BUNDLE_ID"), !bundleID.isEmpty else {
            req.logger.info("APNs not configured — skipping push.")
            return
        }

        let tokens: [DeviceToken]
        do {
            tokens = try await DeviceToken.query(on: req.db)
                .filter(\.$user.$id == recipientID)
                .filter(\.$platform == DevicePlatform.ios.rawValue)
                .all()
        } catch {
            req.logger.warning("Push: failed to fetch device tokens — \(error)")
            return
        }
        guard !tokens.isEmpty else { return }

        let payload = SharePayload(
            type: "movie_share",
            imdbID: imdbID,
            shareID: shareID?.uuidString
        )

        for token in tokens {
            let alert = APNSAlertNotification(
                alert: APNSAlertNotificationContent(
                    title: .raw("\(senderDisplayName) shared a movie"),
                    subtitle: .raw(movieTitle),
                    body: (message?.isEmpty == false) ? .raw(message!) : nil
                ),
                expiration: .immediately,
                priority: .immediately,
                topic: bundleID,
                payload: payload,
                sound: .default
            )

            do {
                try await req.apns.client.sendAlertNotification(
                    alert,
                    deviceToken: token.token
                )
            } catch let error as APNSError where error.reason == .badDeviceToken || error.reason == .unregistered {
                req.logger.info("Push: pruning invalid token \(token.token.prefix(8))…")
                try? await token.delete(on: req.db)
            } catch {
                req.logger.warning("Push: send failed — \(error)")
            }
        }
    }
}
