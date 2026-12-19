import Fluent

/// Tracks wrong-code attempts on a password-reset token so it can be burned
/// after a handful of guesses (brute-force protection for the 6-digit code).
struct AddResetTokenAttempts: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema("password_reset_tokens")
            .field("attempts", .int)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema("password_reset_tokens")
            .deleteField("attempts")
            .update()
    }
}
