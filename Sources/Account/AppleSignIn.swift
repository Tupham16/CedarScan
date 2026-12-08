import AuthenticationServices
import CryptoKit
import Foundation

/// F7 "Sign in with Apple" (owner 20/10/2026, mockup 81). The app offers it only when BOTH hold:
///  - this BUILD can: `CedarAppleSignIn` in Info.plist, which release.yml sets together with the
///    entitlement (repo variable APPLE_SIGN_IN). build.yml is unsigned, so an AltStore build has
///    no entitlement and the Apple sheet would only fail there;
///  - the SERVER can: it holds the owner's Apple key (`GET auth/apple` → `enabled`).
enum AppleSignIn {
    static let builtIn = !((Bundle.main.object(forInfoDictionaryKey: "CedarAppleSignIn") as? String) ?? "").isEmpty

    /// UserDefaults: the server's last answer, so the button is there at once on the next visit.
    /// No dot in the name: `@AppStorage` watches it by key path.
    static let enabledKey = "appleSignInEnabled"

    /// What the server checks (`POST auth/apple`, `account/delete` → `apple`).
    struct Credential {
        let identityToken: String
        let authorizationCode: String
        /// The RAW nonce: Apple got its SHA-256 and returns that inside the identity token.
        let nonce: String
        /// Apple's id of the person for our team: the key their name is remembered under.
        let user: String
        /// Empty unless Apple shared it.
        var name: String
    }

    static func newNonce() -> String {
        // `UInt8.random` draws from the system's cryptographic generator.
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// `nonce` = the raw one; the caller keeps it for `credential(from:nonce:)`.
    static func configure(_ request: ASAuthorizationAppleIDRequest, nonce: String,
                          scopes: [ASAuthorization.Scope] = [.fullName, .email]) {
        request.requestedScopes = scopes
        request.nonce = sha256(nonce)
    }

    static func credential(from apple: ASAuthorizationAppleIDCredential, nonce: String) -> Credential? {
        guard let token = apple.identityToken.flatMap({ String(data: $0, encoding: .utf8) }),
              let code = apple.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        // Apple gives the name ONCE, on the person's first sign-in to this app. Kept here until the
        // server has answered (`forgetName`): a first attempt lost to the network would otherwise
        // lose the name for good.
        let key = nameKey(apple.user)
        let given = apple.fullName
            .map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !given.isEmpty { UserDefaults.standard.set(given, forKey: key) }
        let name = given.isEmpty ? (UserDefaults.standard.string(forKey: key) ?? "") : given
        return Credential(identityToken: token, authorizationCode: code, nonce: nonce, user: apple.user, name: name)
    }

    static func forgetName(_ user: String) {
        UserDefaults.standard.removeObject(forKey: nameKey(user))
    }

    private static func nameKey(_ user: String) -> String { "apple-sign-in.name." + user }

    /// The customer closed the Apple sheet: not an error, nothing to show.
    static func isCancel(_ error: Error) -> Bool {
        (error as? ASAuthorizationError)?.code == .canceled
    }
}
