import Foundation
import Observation
import LiveKit

/// One participant tile in an audio room.
struct RoomSpeaker: Identifiable, Equatable {
    let id: String
    /// The Movie Buff user ID (LiveKit identity), used for moderation and reports.
    let userID: UUID?
    let name: String
    let isSpeaking: Bool
    let isMuted: Bool
    /// False when a host/moderator has taken away this person's ability to speak.
    let canSpeak: Bool
    let isLocal: Bool
}

/// Drives a LiveKit audio-only room: connects with the server-minted token, publishes the
/// mic, and exposes a simple participant snapshot for SwiftUI.
@MainActor
@Observable
final class AudioRoomController {
    enum Status: Equatable {
        case connecting
        case connected
        case reconnecting
        case disconnected
    }

    private(set) var status: Status = .connecting
    private(set) var speakers: [RoomSpeaker] = []
    private(set) var isMuted = false
    /// False while a host/moderator has muted you.
    private(set) var canSpeak = true
    /// Set when the room ends for you (removed, or the host closed it). The view shows
    /// this message and dismisses.
    private(set) var endedMessage: String?

    @ObservationIgnored private let room = Room()
    @ObservationIgnored private var bridge: DelegateBridge?
    @ObservationIgnored private var isLeaving = false

    /// Connects to the room and turns the microphone on.
    func connect(url: String, token: String) async throws {
        let bridge = DelegateBridge(owner: self)
        self.bridge = bridge
        room.add(delegate: bridge)

        status = .connecting
        try await room.connect(url: url, token: token)
        do {
            try await room.localParticipant.setMicrophone(enabled: true)
            isMuted = false
        } catch {
            // Mic failed (usually permission denied) — stay in the room as a listener.
            isMuted = true
            Toasts.shared.show(
                "You're listening only — allow microphone access in Settings to talk.",
                icon: "mic.slash.fill"
            )
        }
        status = .connected
        refresh()
    }

    func toggleMute() async {
        guard canSpeak else { return }
        let shouldMute = !isMuted
        do {
            try await room.localParticipant.setMicrophone(enabled: !shouldMute)
            isMuted = shouldMute
        } catch {
            Toasts.shared.showError(error)
        }
        refresh()
    }

    func disconnect() async {
        isLeaving = true
        await room.disconnect()
        status = .disconnected
        speakers = []
    }

    /// Rebuilds the participant snapshot (local user first, then remotes by name).
    fileprivate func refresh() {
        let local = room.localParticipant
        var list = [RoomSpeaker(
            id: "local",
            userID: local.identity.flatMap { UUID(uuidString: $0.stringValue) },
            name: local.name ?? "You",
            isSpeaking: local.isSpeaking && !isMuted,
            isMuted: isMuted,
            canSpeak: canSpeak,
            isLocal: true
        )]
        let remotes = room.remoteParticipants.values
            .map { participant in
                let identity = participant.identity?.stringValue
                return RoomSpeaker(
                    id: identity ?? UUID().uuidString,
                    userID: identity.flatMap(UUID.init(uuidString:)),
                    name: participant.name ?? "Guest",
                    isSpeaking: participant.isSpeaking,
                    isMuted: !participant.isMicrophoneEnabled(),
                    canSpeak: participant.permissions.canPublish,
                    isLocal: false
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        list.append(contentsOf: remotes)
        speakers = list
    }

    fileprivate func handle(connectionState: ConnectionState) {
        switch connectionState {
        case .connected: status = .connected
        case .reconnecting: status = .reconnecting
        case .disconnected: status = .disconnected
        default: break
        }
        refresh()
    }

    /// Reacts to a host/moderator changing your speaking permission.
    fileprivate func handleLocalPermissions(canPublish: Bool) {
        guard canPublish != canSpeak else { return }
        canSpeak = canPublish
        if canPublish {
            Toasts.shared.show("You can speak again — tap the mic to unmute.", icon: "mic.fill")
        } else {
            isMuted = true
            Toasts.shared.show("The host muted you.", icon: "mic.slash.fill")
        }
        refresh()
    }

    fileprivate func handleDisconnect(_ error: LiveKitError?) {
        status = .disconnected
        guard !isLeaving else { return }
        switch error?.type {
        case .participantRemoved:
            endedMessage = "You were removed from this room."
        case .roomDeleted:
            endedMessage = "The host ended this room."
        default:
            endedMessage = "You've been disconnected from the room."
        }
    }
}

/// LiveKit calls delegate methods off the main actor; this bridge hops back to it.
private final class DelegateBridge: RoomDelegate, @unchecked Sendable {
    private weak var owner: AudioRoomController?

    init(owner: AudioRoomController) {
        self.owner = owner
    }

    private func update(_ work: @escaping @MainActor (AudioRoomController) -> Void) {
        Task { @MainActor [weak owner] in
            guard let owner else { return }
            work(owner)
        }
    }

    func room(_ room: Room, didUpdateConnectionState connectionState: ConnectionState, from oldConnectionState: ConnectionState) {
        update { $0.handle(connectionState: connectionState) }
    }

    func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        update { $0.handleDisconnect(error) }
    }

    func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        update { $0.refresh() }
    }

    func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        update { $0.refresh() }
    }

    func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) {
        update { $0.refresh() }
    }

    func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        update { $0.refresh() }
    }

    func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool) {
        update { $0.refresh() }
    }

    func room(_ room: Room, participant: Participant, didUpdatePermissions permissions: ParticipantPermissions) {
        let isLocal = participant is LocalParticipant
        let canPublish = permissions.canPublish
        update { owner in
            if isLocal {
                owner.handleLocalPermissions(canPublish: canPublish)
            } else {
                owner.refresh()
            }
        }
    }
}
