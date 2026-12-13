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
        guard let apiKey = LiveKitConfig.apiKey, let secret = LiveKitConfig.apiSecret,
              !apiKey.isEmpty, !secret.isEmpty else {
            throw Abort(.serviceUnavailable, reason: "Audio rooms aren't available yet.")
        }

        let now = Date()
        let header = ["alg": "HS256", "typ": "JWT"]
        let grant: [String: Any] = [
            "room": room,
            "roomJoin": true,
            "canPublish": canPublish,
            "canSubscribe": true,
            "canPublishData": true,
        ]
        let payload: [String: Any] = [
            "iss": apiKey,
            "sub": identity,
            "name": name,
            "nbf": Int(now.timeIntervalSince1970),
            "exp": Int(now.addingTimeInterval(ttl).timeIntervalSince1970),
            "video": grant,
        ]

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
