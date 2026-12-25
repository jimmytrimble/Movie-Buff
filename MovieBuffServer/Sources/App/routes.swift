import Vapor

func routes(_ app: Application) throws {
    app.get("health") { _ in
        HealthResponse(status: "ok")
    }

    try app.register(collection: AuthController())
    try app.register(collection: MovieController())
    try app.register(collection: FriendController())
    try app.register(collection: DeviceTokenController())
    try app.register(collection: WatchPartyController())
    try app.register(collection: ReelsController())
    try app.register(collection: CommentController())
    try app.register(collection: SubscriptionController())
    try app.register(collection: PeopleController())
    try app.register(collection: ProfileController())
    try app.register(collection: MessageController())
    try app.register(collection: SafetyController())
    try app.register(collection: LegalController())
    try app.register(collection: CommunityController())
    try app.register(collection: CommunityRoomController())
    try app.register(collection: TasteController())
    try app.register(collection: CommunityEventController())
    try app.register(collection: CommunityChatController())
    try app.register(collection: CommunityStructureController())
    try app.register(collection: CommunityBoardController())
    try app.register(collection: CommunityPollController())
    try app.register(collection: NotificationController())
    try app.register(collection: GameController())
}

struct HealthResponse: Content {
    let status: String
}
