import Vapor
import Fluent

/// Persistent in-app notifications (moderation alerts, proposal decisions).
struct NotificationController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let me = routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .grouped("me", "notifications")
        me.get(use: list)
        me.post(":notificationID", "read", use: markRead)
        me.post("read-all", use: markAllRead)
    }

    @Sendable
    func list(req: Request) async throws -> [UserNotificationDTO] {
        let user = try req.auth.require(User.self)
        let notifications = try await UserNotification.query(on: req.db)
            .filter(\.$user.$id == user.requireID())
            .sort(\.$createdAt, .descending)
            .limit(50)
            .all()
        return try notifications.map { try UserNotificationDTO($0) }
    }

    @Sendable
    func markRead(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        guard let id = req.parameters.get("notificationID", as: UUID.self) else {
            throw Abort(.badRequest, reason: "Invalid notificationID")
        }
        guard let notification = try await UserNotification.find(id, on: req.db) else {
            throw Abort(.notFound)
        }
        guard notification.$user.id == (try user.requireID()) else {
            throw Abort(.forbidden)
        }
        notification.isRead = true
        try await notification.save(on: req.db)
        return .noContent
    }

    @Sendable
    func markAllRead(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        try await UserNotification.query(on: req.db)
            .filter(\.$user.$id == user.requireID())
            .filter(\.$isRead == false)
            .set(\.$isRead, to: true)
            .update()
        return .noContent
    }
}

struct UserNotificationDTO: Content {
    let id: UUID
    let type: String
    let title: String
    let body: String
    let communityID: UUID?
    let isRead: Bool
    let createdAt: Date?

    init(_ notification: UserNotification) throws {
        self.id = try notification.requireID()
        self.type = notification.type
        self.title = notification.title
        self.body = notification.body
        self.communityID = notification.communityID
        self.isRead = notification.isRead
        self.createdAt = notification.createdAt
    }
}
