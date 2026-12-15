import AuthenticationServices
import SwiftUI

/// Đăng nhập / tạo tài khoản Cedar247 ngay trong app.
struct AuthView: View {
    @EnvironmentObject private var account: AccountStore
    @Environment(\.colorScheme) private var colorScheme
    /// F7: the server's last answer to "may the app offer Sign in with Apple?" (`AppleSignIn`).
    @AppStorage(AppleSignIn.enabledKey) private var appleEnabled = false
    /// The raw nonce of this screen's Apple requests. One per screen, ✗ per tap: a second tap must
    /// not change it under a request already on its way (the single-use code stops a replay).
    @State private var appleNonce = AppleSignIn.newNonce()

    @State private var isRegistering = false
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    /// F8: a friend's invite code — sent only when creating an account (the only moment one can be
    /// entered; server `auth/register`).
    @State private var inviteCode = ""
    /// The last error was about the invite code: its helper line gives way to the error.
    @State private var inviteError = false
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var showForgotPassword = false
    @FocusState private var focused: Field?

    private enum Field { case name, email, password, invite }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "house.and.flag")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text(isRegistering
                 ? String(localized: "Create your account")
                 : String(localized: "Sign in to Cedar247"))
                .font(.title2.weight(.bold))
            Text(String(localized: "Send your scans to our team and get professional floor plans back — right in this app."))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            // F7 (mockup 81): on top, above the email field, in both modes.
            if AppleSignIn.builtIn && appleEnabled {
                appleButton
                orDivider
            }

            VStack(spacing: 12) {
                if isRegistering {
                    TextField(String(localized: "Your name"), text: $name)
                        .textContentType(.name)
                        .fogField($focused, .name)
                }
                TextField("Email", text: $email)
                    .keyboardType(.emailAddress)
                    // C9 (2.79): `.username`, ✗ `.emailAddress` — Password AutoFill pairs the
                    // account field with the password below (saved / suggested passwords; with
                    // the webcredentials entitlement, the ones saved on cedar247.com too).
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .fogField($focused, .email)
                SecureField(String(localized: "Password (min 8 characters)"), text: $password)
                    .textContentType(isRegistering ? .newPassword : .password)
                    .fogField($focused, .password)
                if isRegistering {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField(String(localized: "Invite code"), text: $inviteCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            // Monospaced once a code is typed (the placeholder matches the fields above).
                            .font(inviteCode.isEmpty ? Font.body : Font.body.monospaced())
                            .fogField($focused, .invite)
                        if !inviteError {
                            WrappedText(String(localized: "Invite code (optional) — it can only be added now."),
                                        style: .footnote, color: .secondaryLabel)
                                .padding(.horizontal, 4)
                        }
                    }
                }
            }

            if let errorMessage {
                // WrappedText: the invite errors run to 4–5 lines in German (trap #44).
                WrappedText(errorMessage, style: .footnote, alignment: .center, color: .systemRed)
            }

            Button {
                submit()
            } label: {
                Group {
                    if isBusy {
                        ProgressView().tint(Theme.onAccent)
                    } else {
                        Text(isRegistering
                             ? String(localized: "Create account")
                             : String(localized: "Sign in"))
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(FogPrimary(busy: isBusy))
            .disabled(isBusy || email.isEmpty || password.isEmpty || (isRegistering && name.isEmpty))

            Button {
                isRegistering.toggle()
                errorMessage = nil
                inviteError = false
            } label: {
                Text(isRegistering
                     ? String(localized: "Already have an account? Sign in")
                     : String(localized: "New here? Create an account"))
                    .font(.subheadline)
            }

            if !isRegistering {
                Button {
                    showForgotPassword = true
                } label: {
                    Text(String(localized: "Forgot password?"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(24)
        .sheet(isPresented: $showForgotPassword) {
            ForgotPasswordView()
        }
        .task {
            // Asked on every visit; the stored answer shows the button at once next time. No
            // answer (offline) keeps the last one.
            guard AppleSignIn.builtIn, let on = try? await APIClient.shared.appleSignInEnabled() else { return }
            appleEnabled = on
        }
    }

    /// Apple's own button: black on a light screen, white on a dark one (Apple's guidelines).
    private var appleButton: some View {
        SignInWithAppleButton(.signIn) { request in
            AppleSignIn.configure(request, nonce: appleNonce)
        } onCompletion: { result in
            appleCompleted(result)
        }
        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
        // The style is read when the button is made: a new identity redraws it when the phone
        // switches appearance.
        .id(colorScheme)
        .frame(height: 50)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .disabled(isBusy)
    }

    private var orDivider: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Text(String(localized: "or"))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
    }

    private func appleCompleted(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .failure(let error):
            // Closing the Apple sheet is not an error.
            if !AppleSignIn.isCancel(error) {
                errorMessage = String(localized: "Couldn't sign in with Apple. Please try again.")
            }
        case .success(let authorization):
            guard let apple = authorization.credential as? ASAuthorizationAppleIDCredential,
                  var credential = AppleSignIn.credential(from: apple, nonce: appleNonce) else {
                errorMessage = String(localized: "Couldn't sign in with Apple. Please try again.")
                return
            }
            // An invite code typed on the create form goes along: it applies if this sign-in
            // creates the account (the only moment a code can be entered).
            let code = isRegistering ? inviteCode.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            // Apple shared no name: the one typed on the create form, if any.
            if credential.name.isEmpty, isRegistering {
                credential.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let ready = credential
            run { try await account.signInWithApple(ready, inviteCode: code) }
        }
    }

    /// A refused invite code (F8) comes with a `code` and creates nothing: the customer fixes the
    /// code or empties the field. The server's English sentence is the same text as these keys.
    private static func message(for error: Error) -> String {
        switch (error as? APIError)?.code ?? "" {
        case "invite_invalid":
            return String(localized: "This invite code isn't valid. Check it, or leave the field empty.")
        case "invite_not_eligible":
            return String(localized: "This invite code can't be used for this account or on this iPhone. Leave the field empty to create your account.")
        case "invite_closed":
            return String(localized: "Invite codes can't be used at the moment. Leave the field empty to create your account.")
        default:
            return error.localizedDescription
        }
    }

    private func submit() {
        run {
            if isRegistering {
                try await account.register(email: email, password: password, name: name,
                                           inviteCode: inviteCode.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                try await account.login(email: email, password: password)
            }
        }
    }

    /// One sign-in attempt (email form or Apple): busy while it runs, its error under the fields.
    private func run(_ attempt: @escaping @MainActor () async throws -> Void) {
        isBusy = true
        errorMessage = nil
        inviteError = false
        Task {
            do {
                try await attempt()
            } catch {
                errorMessage = Self.message(for: error)
                let code = (error as? APIError)?.code ?? ""
                inviteError = code.hasPrefix("invite_")
                // Its sentence points at "Forgot password?", which only the sign-in form shows.
                if code == "apple_email_taken" { isRegistering = false }
            }
            isBusy = false
        }
    }
}
