import Vapor
import Fluent

struct EmailOrDisplayNameAuthenticator: AsyncBasicAuthenticator {
    func authenticate(basic: BasicAuthorization, for request: Request) async throws {
        let identifier = basic.username
        let normalizedEmail = identifier.lowercased()

        // Email wins outright: emails are unique, display names aren't, and
        // display names can't contain "@" (enforced at register/update) — so an
        // email identifier can only ever mean the email's owner. Fall back to
        // display name only when no email row matches.
        var user = try await User.query(on: request.db)
            .filter(\.$email == normalizedEmail)
            .first()
        if user == nil {
            user = try await User.query(on: request.db)
                .filter(\.$displayName == identifier)
                .first()
        }

        guard let user, try user.verify(password: basic.password) else {
            return
        }
        request.auth.login(user)
    }
}

struct AuthController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let auth = routes.grouped("auth")

        // Throttle unauthenticated auth endpoints per-IP to blunt brute-force and abuse.
        let limited = auth.grouped(RateLimitMiddleware(limit: 15, window: 60, scope: "auth"))
        limited.post("register", use: register)
        limited.grouped(EmailOrDisplayNameAuthenticator()).post("login", use: login)
        // Password-reset request/confirm get a tighter budget.
        let resetLimited = auth.grouped(RateLimitMiddleware(limit: 6, window: 60, scope: "auth-reset"))
        resetLimited.post("forgot-password", use: forgotPassword)
        resetLimited.post("reset-password", use: resetPassword)

        let tokenProtected = auth.grouped(UserToken.authenticator(), User.guardMiddleware())
        tokenProtected.get("me", use: me)
        tokenProtected.post("logout", use: logout)
        tokenProtected.patch("me", use: updateProfile)
        tokenProtected.delete("me", use: deleteAccount)

        // Invite loop: the caller's shareable code + reward progress (top-level
        // /me/referral, outside the /auth prefix).
        routes
            .grouped(UserToken.authenticator(), User.guardMiddleware())
            .get("me", "referral", use: referralInfo)
    }

    // MARK: - Referrals

    /// Days of premium granted to each side of a successful referral.
    static let referralRewardDays = 7
    /// Rewards one inviter can earn (the new user's grant is never capped).
    static let referralMaxRewards = 5
    /// Unambiguous uppercase alphabet: no 0/O or 1/I.
    private static let referralAlphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    private static func generateReferralCode() -> String {
        String((0..<6).compactMap { _ in referralAlphabet.randomElement() })
    }

    /// Lazily creates (and persists) the caller's unique invite code.
    @Sendable
    func referralInfo(req: Request) async throws -> ReferralInfoResponse {
        let user = try req.auth.require(User.self)

        if user.referralCode == nil {
            // Retry on the (unlikely) unique-index collision.
            for _ in 0..<8 where user.referralCode == nil {
                let candidate = Self.generateReferralCode()
                let taken = try await User.query(on: req.db)
                    .filter(\.$referralCode == candidate)
                    .count() > 0
                guard !taken else { continue }
                user.referralCode = candidate
                do {
                    try await user.save(on: req.db)
                } catch where isConstraintViolation(error) {
                    user.referralCode = nil   // lost the race — try another code
                }
            }
        }
        guard let code = user.referralCode else {
            throw Abort(.internalServerError, reason: "We couldn't create your invite code — please try again.")
        }
        return ReferralInfoResponse(
            code: code,
            rewardDays: Self.referralRewardDays,
            redeemedCount: user.referralRewardsGranted ?? 0,
            maxRewards: Self.referralMaxRewards
        )
    }

    /// Extends premium by `days` from max(now, current expiry). Never clobbers
    /// Apple/founder provider metadata — for those the expiry just moves out.
    private static func grantReferralPremium(to user: User, days: Int) {
        let base = max(Date(), user.subscriptionExpiresAt ?? .distantPast)
        user.subscriptionExpiresAt = base.addingTimeInterval(TimeInterval(days) * 24 * 60 * 60)
        if user.subscriptionProvider == nil || user.subscriptionProvider == "referral" {
            user.subscriptionProvider = "referral"
        }
    }

    /// Permanently deletes the signed-in user's account and all their data.
    /// Every table referencing `users` uses `ON DELETE CASCADE`, so removing the
    /// user row removes saved/watched movies, comments, friendships, messages,
    /// shares, device tokens, ratings, blocks, reports, and tokens.
    @Sendable
    func deleteAccount(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        try await user.delete(on: req.db)
        return .noContent
    }

    @Sendable
    func register(req: Request) async throws -> LoginResponse {
        try RegisterRequest.validate(content: req)
        let body = try req.content.decode(RegisterRequest.self)

        // Display names must never look like an email — "@" is reserved so a
        // handle can't impersonate someone's sign-in address.
        guard !body.displayName.contains("@") else {
            throw Abort(.badRequest, reason: "Display names can't contain \"@\" — pick a handle instead.")
        }

        let normalizedEmail = body.email.lowercased()
        let existing = try await User.query(on: req.db)
            .filter(\.$email == normalizedEmail)
            .first()
        if existing != nil {
            throw Abort(.conflict, reason: "An account with that email already exists")
        }

        let user = User(
            email: normalizedEmail,
            passwordHash: try Bcrypt.hash(body.password),
            displayName: body.displayName
        )
        if let name = body.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            user.name = name
        }
        if let interests = body.interests {
            user.interests = InterestTags.serialize(interests)
        }

        // Launch promo: the first N accounts become "founders" with complimentary
        // premium. Limit is configurable via FOUNDER_LIMIT (default 50). Counted
        // just before insert — a small race near the cutoff is acceptable ("~50").
        let founderLimit = Int(Environment.get("FOUNDER_LIMIT") ?? "50") ?? 50
        // The 50 founder slots are reserved for real App Store downloads. Exclude
        // seed/admin/test accounts from the headcount: anything with a `tier_override`
        // set (e.g. the "amr" comp) and any ".test" email (the seeded fake friends).
        let existingUserCount = try await User.query(on: req.db)
            .filter(\.$tierOverride == nil)
            .filter(\.$email !~ ".test")
            .count()
        if existingUserCount < founderLimit {
            user.subscriptionProvider = "founder"
            user.subscriptionProductID = "founder"
            // Far-future expiry so founders keep premium indefinitely. (Apple
            // webhooks match on subscriptionOriginalID, which stays nil here, so
            // they won't disturb founder grants.)
            user.subscriptionExpiresAt = Calendar.current.date(byAdding: .year, value: 100, to: Date())
                ?? Date().addingTimeInterval(100 * 365 * 24 * 60 * 60)
        }

        // Invite loop: applied AFTER the founder check so a founder's lifetime
        // grant is never replaced by a 7-day one. Invalid/unknown codes are
        // ignored silently — a bad code must never fail registration.
        var inviter: User?
        if let raw = body.referralCode?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let code = raw.uppercased()
            if let found = try await User.query(on: req.db)
                .filter(\.$referralCode == code)
                .first() {
                inviter = found
                user.referredBy = found.id
                if user.subscriptionProvider != "founder" {
                    Self.grantReferralPremium(to: user, days: Self.referralRewardDays)
                }
            } else {
                req.logger.info("Registration carried an unknown referral code — ignoring it.")
            }
        }

        try await user.save(on: req.db)

        // Reward the inviter (+7 days), capped at `referralMaxRewards` redemptions.
        // Best-effort: a failure here never breaks the new user's signup.
        if let inviter, (inviter.referralRewardsGranted ?? 0) < Self.referralMaxRewards {
            Self.grantReferralPremium(to: inviter, days: Self.referralRewardDays)
            inviter.referralRewardsGranted = (inviter.referralRewardsGranted ?? 0) + 1
            do {
                try await inviter.save(on: req.db)
            } catch {
                req.logger.warning("Couldn't grant referral reward to inviter: \(error)")
            }
        }

        let token = try user.generateToken()
        try await token.save(on: req.db)

        return LoginResponse(token: token.value, user: try UserDTO(user, viewerIsSelf: true))
    }

    @Sendable
    func login(req: Request) async throws -> LoginResponse {
        let user = try req.auth.require(User.self)
        let token = try user.generateToken()
        try await token.save(on: req.db)
        return LoginResponse(token: token.value, user: try UserDTO(user, viewerIsSelf: true))
    }

    @Sendable
    func me(req: Request) async throws -> UserDTO {
        let user = try req.auth.require(User.self)
        return try UserDTO(user, viewerIsSelf: true)
    }

    @Sendable
    func updateProfile(req: Request) async throws -> UserDTO {
        let user = try req.auth.require(User.self)
        let body = try req.content.decode(UpdateProfileRequest.self)

        if let rawEmail = body.email {
            let newEmail = rawEmail.lowercased()
            if newEmail != user.email {
                guard newEmail.contains("@") else {
                    throw Abort(.badRequest, reason: "Invalid email")
                }
                // Changing the sign-in identity requires re-proving the password,
                // so a leaked session token alone can't take over the account
                // (email change → password reset would otherwise complete the theft).
                guard let currentPassword = body.currentPassword,
                      (try? Bcrypt.verify(currentPassword, created: user.passwordHash)) == true else {
                    throw Abort(.unauthorized, reason: "Enter your current password to change your email.")
                }
                if try await User.query(on: req.db)
                    .filter(\.$email == newEmail)
                    .first() != nil
                {
                    throw Abort(.conflict, reason: "Email already in use")
                }
                user.email = newEmail
            }
        }

        if let name = body.displayName {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...50).contains(trimmed.count) else {
                throw Abort(.badRequest, reason: "Display name must be 1–50 characters")
            }
            guard !trimmed.contains("@") else {
                throw Abort(.badRequest, reason: "Display names can't contain \"@\" — pick a handle instead.")
            }
            user.displayName = trimmed
        }

        if let newPassword = body.newPassword {
            guard let currentPassword = body.currentPassword else {
                throw Abort(.badRequest, reason: "Current password required to change password")
            }
            guard try Bcrypt.verify(currentPassword, created: user.passwordHash) else {
                throw Abort(.unauthorized, reason: "Current password is incorrect")
            }
            guard newPassword.count >= 8 else {
                throw Abort(.badRequest, reason: "New password must be at least 8 characters")
            }
            user.passwordHash = try Bcrypt.hash(newPassword)
        }

        try await user.save(on: req.db)
        return try UserDTO(user, viewerIsSelf: true)
    }

    @Sendable
    func forgotPassword(req: Request) async throws -> HTTPStatus {
        let body = try req.content.decode(ForgotPasswordRequest.self)
        let normalizedEmail = body.email.lowercased()

        // Always return 204 so we don't leak whether the email is registered.
        guard let user = try await User.query(on: req.db)
            .filter(\.$email == normalizedEmail)
            .first()
        else {
            return .noContent
        }
        let userID = try user.requireID()

        // Invalidate any prior unused tokens for this user.
        try await PasswordResetToken.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$used == false)
            .delete()

        let code = String(format: "%06d", Int.random(in: 0...999_999))
        let expiration = Date().addingTimeInterval(30 * 60)  // 30 minutes
        let token = PasswordResetToken(userID: userID, token: code, expiresAt: expiration)
        try await token.save(on: req.db)

        // Email the code via Resend (see EmailService). If no provider is configured,
        // this degrades gracefully and never logs the code in production.
        await EmailService.sendPasswordReset(to: user.email, code: code, on: req)

        return .noContent
    }

    @Sendable
    func resetPassword(req: Request) async throws -> HTTPStatus {
        let body = try req.content.decode(ResetPasswordRequest.self)
        guard body.newPassword.count >= 8 else {
            throw Abort(.badRequest, reason: "New password must be at least 8 characters")
        }
        let normalizedEmail = body.email.lowercased()

        guard let user = try await User.query(on: req.db)
            .filter(\.$email == normalizedEmail)
            .first()
        else {
            throw Abort(.badRequest, reason: "Invalid code or email")
        }
        let userID = try user.requireID()

        // Look the token up by user (not by code) so wrong guesses can be counted —
        // after a few misses the token burns, making the 6-digit code unguessable
        // even from many IPs.
        guard let token = try await PasswordResetToken.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$used == false)
            .sort(\.$createdAt, .descending)
            .first(),
            token.expiresAt > Date()
        else {
            throw Abort(.badRequest, reason: "Invalid or expired code")
        }
        guard token.token == body.code else {
            let attempts = (token.attempts ?? 0) + 1
            if attempts >= 5 {
                try await token.delete(on: req.db)
            } else {
                token.attempts = attempts
                try await token.save(on: req.db)
            }
            throw Abort(.badRequest, reason: "Invalid or expired code")
        }

        user.passwordHash = try Bcrypt.hash(body.newPassword)
        try await user.save(on: req.db)

        token.used = true
        try await token.save(on: req.db)

        // Invalidate all active sessions after a password reset.
        try await UserToken.query(on: req.db)
            .filter(\.$user.$id == userID)
            .delete()

        req.logger.info("Password reset completed for \(user.email)")
        return .noContent
    }

    @Sendable
    func logout(req: Request) async throws -> HTTPStatus {
        let user = try req.auth.require(User.self)
        let userID = try user.requireID()
        guard let bearer = req.headers.bearerAuthorization else {
            throw Abort(.unauthorized)
        }
        try await UserToken.query(on: req.db)
            .filter(\.$user.$id == userID)
            .filter(\.$value == bearer.token)
            .delete()
        return .noContent
    }
}
