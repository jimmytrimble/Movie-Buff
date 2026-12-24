import SwiftUI

/// The "Movie Buff" wordmark styled like a cinema "Now Showing" marquee title —
/// a heavy serif in white with a soft, warm gold glow.
struct MovieBuffTitle: View {
    var fontSize: CGFloat = 46

    var body: some View {
        Text("Movie Buff")
            .font(.system(size: fontSize, weight: .black, design: .serif))
            .foregroundStyle(Theme.textPrimary)
            .tracking(0.5)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            // Layered gold shadows create a soft marquee bloom; the dark shadow
            // keeps it legible over the hero image.
            .shadow(color: Theme.gold.opacity(0.6), radius: 10)
            .shadow(color: Theme.gold.opacity(0.35), radius: 22)
            .shadow(color: .black.opacity(0.55), radius: 4, y: 3)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
    }
}

struct AuthView: View {
    @Environment(AuthStore.self) private var auth

    @State private var isRegistering = false
    @State private var loginIdentifier = ""
    @State private var email = ""
    @State private var displayName = ""
    @State private var name = ""
    @State private var selectedInterests: Set<String> = []
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var inviteCode = ""
    @State private var showingResetSheet = false

    private var passwordTooShort: Bool { !password.isEmpty && password.count < 8 }
    private var passwordMismatch: Bool {
        isRegistering && !confirmPassword.isEmpty && confirmPassword != password
    }
    private var canSubmit: Bool {
        guard password.count >= 8 else { return false }
        if isRegistering {
            guard !email.isEmpty, !trimmedDisplayName.isEmpty,
                  confirmPassword == password else { return false }
        } else {
            guard !loginIdentifier.isEmpty else { return false }
        }
        return true
    }

    private var trimmedDisplayName: String {
        displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedInviteCode: String {
        inviteCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    var body: some View {
        ZStack(alignment: .top) {
            Theme.background.ignoresSafeArea()
            heroBackground

            ScrollView {
                VStack(spacing: 22) {
                    hero
                        .padding(.top, 104)
                    fields
                    if let error = auth.errorMessage {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.footnote)
                            .foregroundStyle(Theme.textPrimary)
                            .padding(10)
                            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
                            .multilineTextAlignment(.leading)
                    }
                    primaryButton
                    secondaryLinks
                    guestSection
                    legalFooter
                    Spacer(minLength: 24)
                }
                .padding(.horizontal, 24)
            }
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
        }
        .sheet(isPresented: $showingResetSheet) {
            PasswordResetSheet()
                .environment(auth)
        }
    }

    // MARK: - Hero

    /// Cinema photo pinned to the top, fading into the dark background.
    /// The photo is an overlay on a flexible `Color.clear` so its (oversized,
    /// scaledToFill) intrinsic width can't widen the layout and push the form
    /// past the screen edges.
    private var heroBackground: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(height: 420)
                .overlay {
                    Image("TheaterBackground")
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
                .overlay(
                    LinearGradient(
                        colors: [Theme.background.opacity(0.3),
                                 Theme.background.opacity(0.75),
                                 Theme.background],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay(Theme.background.opacity(0.2))
            Spacer()
        }
        .ignoresSafeArea(edges: .top)
    }

    private var hero: some View {
        VStack(spacing: 10) {
            MovieBuffTitle(fontSize: 46)
            VStack(spacing: 6) {
                Text(isRegistering ? "JOIN THE SHOW" : "WELCOME BACK")
                    .font(.marqueeLabel)
                    .tracking(4)
                    .foregroundStyle(Theme.gold)
                Text(isRegistering ? "Create your account" : "Sign in to continue")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Fields

    private var fields: some View {
        VStack(spacing: 12) {
            if isRegistering {
                inputRow(icon: "envelope.fill") {
                    TextField("", text: $email, prompt: fieldPrompt("Email"))
                        .textContentType(.emailAddress)
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                }
                inputRow(icon: "at") {
                    TextField("", text: $displayName, prompt: fieldPrompt("Display name"))
                        .textContentType(.username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                }
                inputRow(icon: "person.fill") {
                    TextField("", text: $name, prompt: fieldPrompt("Name (optional)"))
                        .textContentType(.name)
                        #if os(iOS)
                        .textInputAutocapitalization(.words)
                        #endif
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("What do you like to watch?")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Text("Pick a few — we'll suggest communities to join.")
                        .font(.caption2)
                        .foregroundStyle(Theme.textTertiary)
                    SelectableChips(options: InterestOptions.all, selected: $selectedInterests)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                inputRow(icon: "person.fill") {
                    TextField("", text: $loginIdentifier,
                              prompt: fieldPrompt("Email or display name"))
                        .textContentType(.username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                }
            }

            inputRow(icon: "lock.fill", error: passwordTooShort) {
                SecureField("", text: $password, prompt: fieldPrompt("Password"))
                    .textContentType(isRegistering ? .newPassword : .password)
            }
            if passwordTooShort {
                hint("Password must be at least 8 characters.")
            }

            if isRegistering {
                inputRow(icon: "lock.fill", error: passwordMismatch) {
                    SecureField("", text: $confirmPassword, prompt: fieldPrompt("Confirm password"))
                        .textContentType(.newPassword)
                }
                if passwordMismatch {
                    hint("Passwords do not match.")
                }
                inputRow(icon: "gift.fill") {
                    TextField("", text: $inviteCode, prompt: fieldPrompt("Invite code (optional)"))
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                        .autocorrectionDisabled()
                        .onChange(of: inviteCode) { _, newValue in
                            // Codes are 6 characters — trim anything extra as they type.
                            let cleaned = String(newValue.prefix(6))
                            if cleaned != newValue { inviteCode = cleaned }
                        }
                }
                if !trimmedInviteCode.isEmpty {
                    hint("You and your friend each get a week of Premium. 🍿")
                }
            }
        }
    }

    // MARK: - Buttons

    private var primaryButton: some View {
        Button {
            Task { await submit() }
        } label: {
            HStack(spacing: 8) {
                if auth.isLoading { ProgressView().tint(.black) }
                Text(isRegistering ? "Create Account" : "Sign In")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                LinearGradient(colors: [Theme.gold, Theme.goldSoft],
                               startPoint: .leading, endPoint: .trailing),
                in: Capsule()
            )
            .foregroundStyle(Theme.onAccent)
            .opacity(canSubmit ? 1 : 0.45)
        }
        .disabled(!canSubmit || auth.isLoading)
        .padding(.top, 4)
    }

    private var secondaryLinks: some View {
        VStack(spacing: 10) {
            Button {
                withAnimation { isRegistering.toggle(); confirmPassword = "" }
            } label: {
                Text(isRegistering
                     ? "Already have an account? Sign in"
                     : "New here? Create an account")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.gold)
            }
            if !isRegistering {
                Button("Forgot password?") { showingResetSheet = true }
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private var guestSection: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Rectangle().fill(Theme.fill).frame(height: 1)
                Text("or").font(.caption).foregroundStyle(Theme.textTertiary)
                Rectangle().fill(Theme.fill).frame(height: 1)
            }

            Button {
                auth.continueAsGuest()
            } label: {
                Text("Continue as Guest")
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Theme.fill, in: Capsule())
                    .overlay(
                        Capsule().stroke(Theme.divider, lineWidth: 1)
                    )
            }
        }
        .padding(.top, 4)
    }

    private var legalFooter: some View {
        VStack(spacing: 2) {
            Text("By continuing you agree to our")
                .foregroundStyle(Theme.textTertiary)
            HStack(spacing: 4) {
                Link("Terms of Use", destination: Config.termsOfUseURL)
                Text("and").foregroundStyle(Theme.textTertiary)
                Link("Privacy Policy", destination: Config.privacyPolicyURL)
            }
            .foregroundStyle(Theme.gold)
        }
        .font(.caption2)
        .multilineTextAlignment(.center)
        .padding(.top, 10)
    }

    // MARK: - Field building blocks

    @ViewBuilder
    private func inputRow<Field: View>(
        icon: String,
        error: Bool = false,
        @ViewBuilder field: () -> Field
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(Theme.gold.opacity(0.85))
                .frame(width: 22)
            field()
                .foregroundStyle(Theme.textPrimary)
                .tint(Theme.gold)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(error ? Color.orange.opacity(0.6) : Theme.divider, lineWidth: 1)
        )
    }

    private func fieldPrompt(_ text: String) -> Text {
        Text(text).foregroundColor(Theme.textSecondary)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func submit() async {
        if isRegistering {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            await auth.register(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                displayName: trimmedDisplayName,
                name: trimmedName.isEmpty ? nil : trimmedName,
                interests: selectedInterests.isEmpty ? nil : Array(selectedInterests),
                referralCode: trimmedInviteCode.isEmpty ? nil : trimmedInviteCode
            )
        } else {
            await auth.login(
                identifier: loginIdentifier.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
        }
    }
}
