import Vapor

/// Sends transactional email via Resend's HTTP API using Vapor's built-in client
/// (no extra dependency). Configure with `RESEND_API_KEY` and `EMAIL_FROM`.
/// If no API key is set, it degrades gracefully (optionally logging the code in dev).
enum EmailService {
    private struct ResendPayload: Content {
        let from: String
        let to: [String]
        let subject: String
        let html: String
    }

    static func sendPasswordReset(to email: String, code: String, on req: Request) async {
        let subject = "Your \(LegalController.appName) password reset code"
        let html = """
        <div style="font-family:-apple-system,Segoe UI,Roboto,sans-serif;max-width:480px;margin:auto">
          <h2 style="color:#111">\(LegalController.appName) password reset</h2>
          <p>Use this code to reset your password:</p>
          <p style="font-size:30px;font-weight:700;letter-spacing:6px;color:#111">\(code)</p>
          <p style="color:#555">This code expires in 30 minutes. If you didn't request a reset, you can safely ignore this email.</p>
        </div>
        """
        await send(to: email, subject: subject, html: html, devCode: code, on: req)
    }

    /// Emails the moderation admin about a community report (for 24h review). The report
    /// is always stored in the DB regardless; this is the alert. Set `MODERATION_EMAIL`
    /// to receive them, otherwise it just logs.
    static func sendCommunityReport(
        communityName: String,
        reporterLabel: String,
        target: String,
        reason: String,
        on req: Request
    ) async {
        guard let admin = Environment.get("MODERATION_EMAIL"), !admin.isEmpty else {
            req.logger.notice("Community report (stored; set MODERATION_EMAIL for alerts) — community=\(communityName) target=\(target) reason=\(reason)")
            return
        }
        let subject = "[\(LegalController.appName)] Report in \(communityName)"
        let html = """
        <div style="font-family:-apple-system,Segoe UI,Roboto,sans-serif;max-width:560px;margin:auto">
          <h2 style="color:#111">Community report</h2>
          <p><b>Community:</b> \(communityName)</p>
          <p><b>Reported by:</b> \(reporterLabel)</p>
          <p><b>Target:</b> \(target)</p>
          <p><b>Reason:</b></p>
          <p style="white-space:pre-wrap;border-left:3px solid #ccc;padding:4px 0 4px 12px;color:#333">\(reason)</p>
          <p style="color:#888;font-size:12px">Review and act within 24 hours.</p>
        </div>
        """
        await send(to: admin, subject: subject, html: html, devCode: nil, on: req)
    }

    private static func send(to email: String, subject: String, html: String, devCode: String?, on req: Request) async {
        guard let apiKey = Environment.get("RESEND_API_KEY"), !apiKey.isEmpty else {
            // No provider configured. In dev you can opt into logging the code.
            if let devCode, Environment.get("LOG_RESET_CODES") == "true" {
                req.logger.notice("EMAIL (dev, not sent) — to=\(email) code=\(devCode)")
            } else {
                req.logger.info("Email not sent: RESEND_API_KEY not configured.")
            }
            return
        }

        let from = Environment.get("EMAIL_FROM") ?? "\(LegalController.appName) <onboarding@resend.dev>"
        let payload = ResendPayload(from: from, to: [email], subject: subject, html: html)

        do {
            let response = try await req.client.post("https://api.resend.com/emails") { out in
                out.headers.bearerAuthorization = .init(token: apiKey)
                try out.content.encode(payload, as: .json)
            }
            if [.ok, .accepted, .created].contains(response.status) {
                req.logger.info("Password reset email sent to \(email) via Resend.")
            } else {
                // Resend returns a JSON error explaining exactly why (unverified domain,
                // bad `from`, invalid key, etc.) — surface it so it's visible in logs.
                let detail = response.body.map { String(buffer: $0) } ?? "<no body>"
                req.logger.warning("Resend email failed (\(response.status.code)) for \(email): \(detail)")
            }
        } catch {
            req.logger.warning("Resend email error for \(email): \(error)")
        }
    }
}
