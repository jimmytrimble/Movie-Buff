import Vapor
import Crypto

/// LiveKit configuration, read from the environment. Audio rooms stay disabled until all
/// three are set (on Render): LIVEKIT_URL (wss://...), LIVEKIT_API_KEY, LIVEKIT_API_SECRET.
enum LiveKitConfig {
    static var url: String? { Environment.get("LIVEKIT_URL") }
    static var apiKey: String? { Environment.get("LIVEKIT_API_KEY") }
    static var apiSecret: String? { Environment.get("LIVEKIT_API_SECRET") }

    static var isConfigured: Bool {
        guard let url, let apiKey, let apiSecret else { return false }
        return !url.isEmpty && !apiKey.isEmpty && !apiSecret.isEmpty
    }
}

/// Mints LiveKit access tokens (HS256 JWTs with a video grant) so the client can join a room.
/// Signed locally with the API secret — no network call needed.
enum LiveKitTokenService {
    /// - Parameters:
    ///   - identity: stable per-user id (used by LiveKit to dedupe/identify participants).
    ///   - name: display name shown to other participants.
    ///   - room: the LiveKit room name to join.
    ///   - canPublish: whether this participant may speak (false = listener only).
    static func mint(
        identity: String,
        name: String,
        room: String,
        canPublish: Bool,
        ttl: TimeInterval = 60 * 60
    ) throws -> String {
        let grant: [String: Any] = [
            "room": room,
            "roomJoin": true,
            "canPublish": canPublish,
            "canSubscribe": true,
            "canPublishData": true,
        ]
        return try sign(grant: grant, subject: identity, name: name, ttl: ttl)
    }

    /// Short-lived server-side token allowing admin actions (mute/remove/close) on one room.
    static func adminToken(room: String) throws -> String {
        try sign(grant: ["room": room, "roomAdmin": true], subject: "movie-buff-server", name: nil, ttl: 60)
    }

    private static func sign(grant: [String: Any], subject: String, name: String?, ttl: TimeInterval) throws -> String {
        guard let apiKey = LiveKitConfig.apiKey, let secret = LiveKitConfig.apiSecret,
              !apiKey.isEmpty, !secret.isEmpty else {
            throw Abort(.serviceUnavailable, reason: "Audio rooms aren't available yet.")
        }

        let now = Date()
        let header = ["alg": "HS256", "typ": "JWT"]
        var payload: [String: Any] = [
            "iss": apiKey,
            "sub": subject,
            "nbf": Int(now.timeIntervalSince1970),
            "exp": Int(now.addingTimeInterval(ttl).timeIntervalSince1970),
            "video": grant,
        ]
        if let name { payload["name"] = name }

        let headerSegment = base64url(try JSONSerialization.data(withJSONObject: header))
        let payloadSegment = base64url(try JSONSerialization.data(withJSONObject: payload))
        let signingInput = "\(headerSegment).\(payloadSegment)"

        let key = SymmetricKey(data: Data(secret.utf8))
        let signature = HMAC<SHA256>.authenticationCode(for: Data(signingInput.utf8), using: key)
        let signatureSegment = base64url(Data(signature))

        return "\(signingInput).\(signatureSegment)"
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Minimal client for LiveKit's server API (Twirp over HTTPS) used for moderation.
enum LiveKitRoomService {
    /// Stops a participant from speaking (or lets them speak again). LiveKit unpublishes
    /// their mic immediately when `canPublish` is false, and they can't turn it back on.
    static func setCanPublish(_ canPublish: Bool, identity: String, room: String, on req: Request) async throws {
        try await call("UpdateParticipant", room: room, body: [
            "room": room,
            "identity": identity,
            "permission": [
                "can_subscribe": true,
                "can_publish": canPublish,
                "can_publish_data": true,
            ],
        ], on: req)
    }

    /// Kicks a participant out of the room right away.
    static func removeParticipant(identity: String, room: String, on req: Request) async throws {
        try await call("RemoveParticipant", room: room, body: ["room": room, "identity": identity], on: req)
    }

    /// Closes the room for everyone still connected.
    static func deleteRoom(_ room: String, on req: Request) async throws {
        try await call("DeleteRoom", room: room, body: ["room": room], on: req)
    }

    private static func call(_ method: String, room: String, body: [String: Any], on req: Request) async throws {
        guard let wsURL = LiveKitConfig.url else {
            throw Abort(.serviceUnavailable, reason: "Audio rooms aren't available yet.")
        }
        let base = wsURL
            .replacingOccurrences(of: "wss://", with: "https://")
            .replacingOccurrences(of: "ws://", with: "http://")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let token = try LiveKitTokenService.adminToken(room: room)
        let data = try JSONSerialization.data(withJSONObject: body)

        let response = try await req.client.post(URI(string: "\(base)/twirp/livekit.RoomService/\(method)")) { outgoing in
            outgoing.headers.bearerAuthorization = BearerAuthorization(token: token)
            outgoing.headers.contentType = .json
            outgoing.body = ByteBuffer(data: data)
        }
        guard (200..<300).contains(response.status.code) else {
            let detail = response.body.map { String(buffer: $0) } ?? ""
            req.logger.warning("LiveKit \(method) failed: \(response.status.code) \(detail)")
            throw Abort(.badGateway, reason: "Couldn't update the room right now. Please try again.")
        }
    }
}
