import Vapor
import Vapor
import Fluent
import FluentSQLiteDriver
import FluentPostgresDriver
import NIOSSL
import APNS
import APNSCore
import VaporAPNS
import Crypto

public func configure(_ app: Application) async throws {
    try configureDatabase(app)

    app.migrations.add(CreateUser())
    app.migrations.add(CreateUserToken())
    app.migrations.add(CreateSavedMovie())
    app.migrations.add(CreateFriendship())
    app.migrations.add(CreateSharedMovie())
    app.migrations.add(CreateDeviceToken())
    app.migrations.add(CreatePasswordResetToken())
    app.migrations.add(CreateWatchParty())
    app.migrations.add(CreateComment())
    app.migrations.add(EnhanceComments())
    app.migrations.add(AddCommentSpoilerFlag())
    app.migrations.add(AddUserSubscription())
    app.migrations.add(CreateWatchedMovie())
    app.migrations.add(CreateReelRating())
    app.migrations.add(AddUserProfile())
    app.migrations.add(CreateMessage())
    app.migrations.add(AddProfileSectionVisibility())
    app.migrations.add(CreateUserSafety())
    app.migrations.add(AddUserTierOverride())
    app.migrations.add(RedesignWatchPartyGroup())
    app.migrations.add(AddUserName())
    app.migrations.add(AddUserInterests())
    app.migrations.add(CreateCommunity())
    app.migrations.add(CreateCommunityMembership())
    app.migrations.add(AddCommunityCoverImageURL())
    app.migrations.add(AddCommunityCoverPool())
    app.migrations.add(CreateCommunityReport())
    app.migrations.add(CreateCommunityRoom())
    app.migrations.add(AddCommunityRoomBannedUsers())
    app.migrations.add(AddUserServices())
    app.migrations.add(AddWatchPartySharedServices())
    app.migrations.add(CreateWatchProgress())
    app.migrations.add(AddCommentEpisodeTag())
    app.migrations.add(CreateCommunityEvent())
    app.migrations.add(AddCommunityEventNotified())
    app.migrations.add(CreateCommunityMessage())
    app.migrations.add(AddWatchPartyCommunity())
    app.migrations.add(CreateCommunityProposalVote())
    app.migrations.add(AddResetTokenAttempts())
    app.migrations.add(CreateSharedListItem())
    app.migrations.add(AddUserIsAdmin())
    app.migrations.add(CreateUserNotification())
    app.migrations.add(AddCommunityReviewStatus())
    app.migrations.add(CreateSharedList())
    app.migrations.add(AddUserShowActivityFaces())
    app.migrations.add(CreateCommunityBoard())
    app.migrations.add(EnhanceCommunityBoard())
    app.migrations.add(SeedOfficialCommunities())
    app.migrations.add(AddReelsQuota())
    app.migrations.add(CreateCommunityPoll())
    app.migrations.add(AddReferral())
    app.migrations.add(AddEngagementPushTracking())
    app.migrations.add(CreateDailyGame())
    app.migrations.add(SeedGamePool())
    app.migrations.add(AddCommunityStructure())
    app.migrations.add(AddPuzzleFacets())

    // Always run pending migrations at boot. Fluent tracks which ones have already run,
    // so re-applying is a no-op — safe in production and lets Render deploys migrate
    // themselves without manual intervention.
    try await app.autoMigrate()

    app.routes.defaultMaxBodySize = "1mb"

    // Bind to all interfaces so devices on the same LAN (phones, etc.) can reach the server.
    // Override with `--hostname` / `--port` CLI flags if needed.
    app.http.server.configuration.hostname = "0.0.0.0"
    app.http.server.configuration.port = 8080

    try configureAPNS(app)
    try routes(app)
    PremiereNightScheduler.start(app)
    EngagementPushScheduler.start(app)
    DemoProfileSeeder.start(app)
}

private func configureDatabase(_ app: Application) throws {
    guard let urlString = Environment.get("DATABASE_URL"),
          let url = URL(string: urlString),
          url.scheme?.lowercased().hasPrefix("postgres") == true else {
        app.databases.use(.sqlite(.file("moviebuff.sqlite")), as: .sqlite)
        app.logger.info("Using local SQLite database (moviebuff.sqlite).")
        return
    }

    guard let host = url.host, let user = url.user else {
        throw Abort(.internalServerError, reason: "DATABASE_URL is malformed (missing host or user).")
    }
    let port = url.port ?? 5432
    let password = url.password
    let database = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path

    // Render's managed Postgres presents a cert that isn't in the container's trust store,
    // so full verification fails. TLS is still on — we just skip chain + hostname verification.
    var tlsConfig = TLSConfiguration.makeClientConfiguration()
    tlsConfig.certificateVerification = .none
    let sslContext = try NIOSSLContext(configuration: tlsConfig)

    let config = SQLPostgresConfiguration(
        hostname: host,
        port: port,
        username: user,
        password: password,
        database: database.isEmpty ? nil : database,
        tls: .prefer(sslContext)
    )
    app.databases.use(.postgres(configuration: config), as: .psql)
    app.logger.info("Using Postgres database from DATABASE_URL (TLS preferred, unverified cert).")
}

private func configureAPNS(_ app: Application) throws {
    guard
        let keyID = Environment.get("APNS_KEY_ID"),
        let teamID = Environment.get("APNS_TEAM_ID")
    else {
        app.logger.info("APNs not configured (missing APNS_KEY_ID / APNS_TEAM_ID) — push notifications disabled.")
        return
    }

    // The .p8 key can be provided two ways. Prefer APNS_KEY_P8 (the full
    // -----BEGIN PRIVATE KEY----- block pasted directly into an env var) since it
    // avoids any filesystem/permission issues in the container. Fall back to
    // APNS_KEY_PATH (e.g. a Render Secret File mounted at /etc/secrets/AuthKey.p8).
    let pem: String
    if let inline = Environment.get("APNS_KEY_P8"), !inline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        // Env vars often arrive with literal "\n" rather than real newlines.
        pem = inline.contains("\\n") ? inline.replacingOccurrences(of: "\\n", with: "\n") : inline
    } else if let keyPath = Environment.get("APNS_KEY_PATH"),
              let fileContents = try? String(contentsOfFile: keyPath, encoding: .utf8) {
        pem = fileContents
    } else {
        app.logger.warning("APNs not configured: set APNS_KEY_P8 (inline key) or APNS_KEY_PATH (readable .p8 file) — push notifications disabled.")
        return
    }

    do {
        let privateKey = try P256.Signing.PrivateKey(pemRepresentation: pem)

        let isProduction = Environment.get("APNS_ENVIRONMENT")?.lowercased() == "production"

        let apnsConfig = APNSClientConfiguration(
            authenticationMethod: .jwt(
                privateKey: privateKey,
                keyIdentifier: keyID,
                teamIdentifier: teamID
            ),
            environment: isProduction ? .production : .development
        )

        app.apns.containers.use(
            apnsConfig,
            eventLoopGroupProvider: .shared(app.eventLoopGroup),
            responseDecoder: JSONDecoder(),
            requestEncoder: JSONEncoder(),
            as: .default
        )
        app.storage[APNSConfiguredKey.self] = true
        app.logger.info("APNs configured (\(isProduction ? "production" : "development")).")
    } catch {
        app.logger.warning("Failed to configure APNs — push notifications disabled. \(error)")
    }
}
