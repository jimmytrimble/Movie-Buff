import Foundation
import FoundationModels

/// Structured verdict for on-device chat moderation (guided generation).
@Generable
struct ModerationVerdict {
    @Guide(description: "True only when the text contains harassment, hate speech, slurs, sexually explicit content, threats, bullying, or solicits personal contact information. Enthusiastic movie talk, criticism, spoilers, and mild profanity are NOT harmful.")
    var isHarmful: Bool
}

/// On-device content filter (Apple Intelligence / FoundationModels) run before
/// user-generated text leaves the device — community chat messages and community
/// proposals. The server's deny-list remains the backstop, so this FAILS OPEN:
/// if the model is unavailable, slow, or errors, the text is allowed through.
enum ContentScreen {
    /// Returns true when the text should be blocked from sending.
    static func shouldBlock(_ text: String) async -> Bool {
        guard case .available = SystemLanguageModel.default.availability else { return false }

        let check = Task {
            let session = LanguageModelSession(instructions: """
            You moderate a friendly movie-community chat. Classify the user's message. \
            Harassment, hate speech, slurs, sexually explicit content, threats, bullying, \
            and requests for personal or contact information are harmful. Passionate movie \
            opinions, criticism, spoilers, and mild profanity are not harmful.
            """)
            let response = try await session.respond(
                to: "Message to classify: \"\(text)\"",
                generating: ModerationVerdict.self
            )
            return response.content.isHarmful
        }
        // Never hold the send button hostage — give the model a few seconds, then let go.
        let timeout = Task {
            try? await Task.sleep(for: .seconds(4))
            check.cancel()
        }
        defer { timeout.cancel() }

        do {
            return try await check.value
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal:
                // The message itself tripped Apple's safety layer — that's a verdict too.
                return true
            default:
                return false
            }
        } catch {
            return false   // timeout/cancellation or anything unexpected → server backstop
        }
    }
}
