import Vapor

/// Serves the Privacy Policy and Terms of Use as public HTML pages, so the app
/// and App Store Connect can link to them (required for subscriptions + UGC).
/// NOT DONE: the Privacy/Terms copy is generic — it names no legal entity or
/// governing-law jurisdiction. Have it reviewed and fill those in before launch.
struct LegalController: RouteCollection {
    static let appName = "Movie Buff"
    static let contactEmail = "jamiel@swiftlybuilt.net"
    static let lastUpdated = "December 1, 2026"

    func boot(routes: any RoutesBuilder) throws {
        routes.get("privacy", use: privacy)
        routes.get("terms", use: terms)
    }

    @Sendable
    func privacy(req: Request) async throws -> Response {
        Self.htmlResponse(title: "Privacy Policy", body: Self.privacyBody)
    }

    @Sendable
    func terms(req: Request) async throws -> Response {
        Self.htmlResponse(title: "Terms of Use", body: Self.termsBody)
    }

    private static func htmlResponse(title: String, body: String) -> Response {
        var headers = HTTPHeaders()
        headers.contentType = .html
        return Response(status: .ok, headers: headers, body: .init(string: page(title: title, body: body)))
    }

    private static func page(title: String, body: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>\(appName) — \(title)</title>
          <style>
            :root { color-scheme: dark; }
            body { margin: 0; background: #0a0a0a; color: #e9e9e9;
                   font: 16px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
            .wrap { max-width: 720px; margin: 0 auto; padding: 40px 22px 80px; }
            h1 { color: #f0b90b; font-size: 28px; margin-bottom: 4px; }
            h2 { color: #f0b90b; font-size: 19px; margin-top: 32px; }
            a { color: #f0b90b; }
            .updated { color: #8a8a8a; font-size: 14px; margin-bottom: 28px; }
            li { margin: 6px 0; }
          </style>
        </head>
        <body>
          <div class="wrap">
            <h1>\(appName)</h1>
            <h2 style="margin-top:6px">\(title)</h2>
            <p class="updated">Last updated: \(lastUpdated)</p>
            \(body)
            <h2>Contact</h2>
            <p>Questions? Email us at <a href="mailto:\(contactEmail)">\(contactEmail)</a>.</p>
          </div>
        </body>
        </html>
        """
    }

    // MARK: - Content

    private static var privacyBody: String {
        """
        <p>This Privacy Policy explains what information \(appName) ("we", "us") collects,
        how we use it, and the choices you have. By using the \(appName) app you agree to this policy.</p>

        <h2>Information we collect</h2>
        <ul>
          <li><strong>Account information</strong> — your email address and display name. Passwords are stored only as a salted hash; we never store your plain-text password.</li>
          <li><strong>Content you create</strong> — saved and watched movies, ratings, comments, your profile bio and avatar image, direct messages, and movies you share with friends.</li>
          <li><strong>Social connections</strong> — friend requests and friendships, and any users you block or report.</li>
          <li><strong>Device tokens</strong> — if you enable notifications, a push token so we can deliver alerts.</li>
          <li><strong>Subscription status</strong> — whether you have an active subscription (processed by Apple; we do not receive your payment card details).</li>
        </ul>

        <h2>On-device processing</h2>
        <p>When you share a post or video to \(appName) to find movies, the text and media are analyzed
        <strong>entirely on your device</strong> using Apple's on-device intelligence. That content is not uploaded to us.</p>

        <h2>How we use information</h2>
        <ul>
          <li>To provide core features — your lists, feed recommendations, comments, friends, and messaging.</li>
          <li>To keep the community safe — reviewing reports and enforcing our Terms.</li>
          <li>To send notifications you've enabled.</li>
          <li>To operate and improve the app.</li>
        </ul>

        <h2>How information is shared</h2>
        <p>We do not sell your personal information. We share limited data only with service providers that help us run the app:</p>
        <ul>
          <li><strong>Apple</strong> — for in-app purchases and push notifications.</li>
          <li><strong>Hosting</strong> — our servers are hosted by Render.</li>
          <li><strong>Movie data providers</strong> — we query OMDb, TMDb, and WatchMode for movie details; your identity is not sent to them.</li>
        </ul>
        <p>Other users can see content you choose to make visible to them, such as your public profile, comments,
        and messages you send. You control section visibility (saved list, comments, ratings) in your profile settings.</p>

        <h2>Data retention and deletion</h2>
        <p>We keep your information while your account is active. You can permanently delete your account at any time
        from <em>Profile → Account &amp; Security → Delete Account</em>. Deleting your account removes your profile, lists,
        comments, messages, and related data from our systems.</p>

        <h2>Children</h2>
        <p>\(appName) is not directed to children under 13, and we do not knowingly collect information from them.</p>

        <h2>Your choices</h2>
        <ul>
          <li>Edit or hide profile information in the app.</li>
          <li>Disable notifications in iOS Settings.</li>
          <li>Delete your account to remove your data.</li>
        </ul>

        <h2>Changes</h2>
        <p>We may update this policy; we'll revise the "Last updated" date above when we do.</p>
        """
    }

    private static var termsBody: String {
        """
        <p>These Terms of Use ("Terms") govern your use of the \(appName) app. By creating an account or using the app,
        you agree to these Terms.</p>

        <h2>Eligibility &amp; accounts</h2>
        <p>You must be at least 13 years old to use \(appName). You are responsible for your account and for keeping
        your login credentials secure.</p>

        <h2>User content &amp; community rules</h2>
        <p>\(appName) lets you post comments, send messages, and create a profile. You are responsible for the content
        you create. You agree not to post or send content that is unlawful, harassing, hateful, threatening, sexually
        explicit, or otherwise objectionable.</p>
        <p><strong>We have zero tolerance for objectionable content or abusive users.</strong> You can report a comment
        or a user, and you can block any user, from within the app. We review reports and may remove content and
        terminate accounts that violate these Terms, typically within 24 hours of a report.</p>

        <h2>Subscriptions</h2>
        <p>\(appName) offers an auto-renewable subscription that unlocks premium features. Payment is charged to your
        Apple ID at confirmation of purchase. Subscriptions automatically renew unless auto-renew is turned off at least
        24 hours before the end of the current period. You can manage or cancel your subscription in
        <em>Settings → Apple ID → Subscriptions</em>. Any unused portion of a free trial is forfeited when you purchase a subscription.</p>

        <h2>Acceptable use</h2>
        <p>You agree not to misuse the app, including attempting to disrupt the service, access it through unauthorized
        means, or infringe others' rights.</p>

        <h2>Movie information</h2>
        <p>Movie details, posters, and trailers are provided by third-party sources and are used for informational
        purposes. \(appName) is not affiliated with the studios or platforms referenced.</p>

        <h2>Termination</h2>
        <p>You may stop using \(appName) and delete your account at any time. We may suspend or terminate accounts that
        violate these Terms.</p>

        <h2>Disclaimers</h2>
        <p>The app is provided "as is" without warranties of any kind. To the maximum extent permitted by law, we are
        not liable for any indirect or consequential damages arising from your use of the app.</p>

        <h2>Changes</h2>
        <p>We may update these Terms; continued use after changes constitutes acceptance. We'll revise the
        "Last updated" date above when we do.</p>
        """
    }
}
