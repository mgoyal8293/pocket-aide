import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// Google's OAuth for an installed app, as the iOS client type does it: the authorization code
/// flow with PKCE, the reversed client ID as the callback scheme, and no client secret (an iOS
/// client has none). The pieces here are plain code, so they can be tested.
enum GoogleOAuth {
    static let authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!
    /// Read, search and open mail, and send it after Yes. No delete or archive yet.
    static let scopes = [
        "https://www.googleapis.com/auth/gmail.readonly",
        "https://www.googleapis.com/auth/gmail.modify",
    ]

    /// Whether the text looks like an iOS OAuth client ID ("1234-abc.apps.googleusercontent.com").
    static func isClientID(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: "^[0-9]+-[a-z0-9]+\\.apps\\.googleusercontent\\.com$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "1234-abc.apps.googleusercontent.com" -> "com.googleusercontent.apps.1234-abc".
    static func callbackScheme(clientID: String) -> String {
        let parts = clientID.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".").map(String.init)
        return parts.reversed().joined(separator: ".")
    }

    static func redirectURI(clientID: String) -> String {
        callbackScheme(clientID: clientID) + ":/oauth2redirect"
    }

    // MARK: PKCE

    /// A random code verifier: 64 random bytes, base64url, 86 characters (43 to 128 are allowed).
    static func makeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 64)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<64).map { _ in UInt8.random(in: 0...255) }
        }
        return base64URL(Data(bytes))
    }

    /// The S256 challenge: BASE64URL(SHA256(verifier)).
    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func authorizationURL(clientID: String, challenge: String, state: String, loginHint: String?) -> URL {
        var components = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI(clientID: clientID)),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            // The account chooser every time, so a second and third account can be added.
            URLQueryItem(name: "prompt", value: "select_account consent"),
        ]
        if let loginHint {
            items.append(URLQueryItem(name: "login_hint", value: loginHint))
        }
        components.queryItems = items
        return components.url!
    }

    /// The code in Google's callback, after checking its state.
    static func code(from callback: URL, state: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            throw MailError.failed(error == "access_denied" ? "you didn't allow access" : "Google said \(error)")
        }
        guard value("state") == state else { throw MailError.failed("the sign-in reply didn't match") }
        guard let code = value("code"), !code.isEmpty else { throw MailError.failed("Google sent no sign-in code") }
        return code
    }

    static func form(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = fields.map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)
        }.joined(separator: "&")
        return Data(body.utf8)
    }

    struct TokenResponse: Decodable {
        let access_token: String?
        let expires_in: Double?
        let refresh_token: String?
        let error: String?
    }
}

/// The access tokens in use, refreshed from each account's refresh token in the Keychain. An
/// access token is kept only in memory.
final class GoogleAuth: @unchecked Sendable {
    static let shared = GoogleAuth(keychain: MailKeychain(secrets: KeychainMailSecrets()))

    let keychain: MailKeychain
    private let session: URLSession
    private let lock = NSLock()
    private var cached: [String: (token: String, expires: Date)] = [:]

    init(keychain: MailKeychain, session: URLSession = .shared) {
        self.keychain = keychain
        self.session = session
    }

    /// A working access token for the account. Throws `signedOut` when Google refused the
    /// refresh token, after marking the account "sign in again".
    func accessToken(for account: String, forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh {
            lock.lock()
            let hit = cached[account.lowercased()]
            lock.unlock()
            if let hit, hit.expires > Date().addingTimeInterval(60) {
                return hit.token
            }
        }
        guard let clientID = keychain.clientID else { throw MailError.notSetUp }
        guard let refresh = keychain.refreshToken(account) else {
            keychain.markSignedOut(account)
            throw MailError.signedOut(account)
        }
        var request = URLRequest(url: GoogleOAuth.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = GoogleOAuth.form([
            ("client_id", clientID), ("refresh_token", refresh), ("grant_type", "refresh_token"),
        ])
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let decoded = try? JSONDecoder().decode(GoogleOAuth.TokenResponse.self, from: data)
        if decoded?.error == "invalid_grant" || status == 401 {
            // Testing-mode tokens end after 7 days; a password change or revoked access too.
            keychain.markSignedOut(account)
            throw MailError.signedOut(account)
        }
        guard (200..<300).contains(status), let token = decoded?.access_token else {
            throw MailError.failed("Google didn't renew the sign-in (\(decoded?.error ?? "HTTP \(status)"))")
        }
        lock.lock()
        cached[account.lowercased()] = (token, Date().addingTimeInterval(decoded?.expires_in ?? 3000))
        lock.unlock()
        return token
    }

    /// Signs in one account in Google's own sheet and keeps its refresh token. Returns the address.
    @MainActor
    func signIn(loginHint: String? = nil) async throws -> String {
        guard let clientID = keychain.clientID else { throw MailError.notSetUp }
        let verifier = GoogleOAuth.makeVerifier()
        let state = UUID().uuidString
        let url = GoogleOAuth.authorizationURL(clientID: clientID, challenge: GoogleOAuth.challenge(for: verifier),
                                               state: state, loginHint: loginHint)
        let callback = try await WebSignIn().start(url: url, scheme: GoogleOAuth.callbackScheme(clientID: clientID))
        let code = try GoogleOAuth.code(from: callback, state: state)

        var request = URLRequest(url: GoogleOAuth.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = GoogleOAuth.form([
            ("client_id", clientID), ("code", code), ("code_verifier", verifier),
            ("grant_type", "authorization_code"), ("redirect_uri", GoogleOAuth.redirectURI(clientID: clientID)),
        ])
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let decoded = try? JSONDecoder().decode(GoogleOAuth.TokenResponse.self, from: data)
        guard (200..<300).contains(status), let access = decoded?.access_token else {
            throw MailError.failed("Google didn't finish the sign-in (\(decoded?.error ?? "HTTP \(status)"))")
        }
        guard let refresh = decoded?.refresh_token else {
            throw MailError.failed("Google sent no lasting sign-in; remove Friday at myaccount.google.com > Security > Your connections, then add the account again")
        }
        let address = try await GmailService.profileAddress(accessToken: access, session: session)
        keychain.signedIn(address, refreshToken: refresh)
        lock.lock()
        cached[address.lowercased()] = (access, Date().addingTimeInterval(decoded?.expires_in ?? 3000))
        lock.unlock()
        return address
    }

    /// Signs one account out: its token is revoked at Google (best effort) and removed here.
    func signOut(_ account: String) async {
        if let refresh = keychain.refreshToken(account) {
            await revoke(refresh)
        }
        keychain.remove(account)
        lock.lock()
        cached[account.lowercased()] = nil
        lock.unlock()
    }

    func signOutEverywhere() async {
        for account in keychain.accounts {
            if let refresh = keychain.refreshToken(account.address) {
                await revoke(refresh)
            }
        }
        keychain.removeAllAccounts()
        lock.lock()
        cached = [:]
        lock.unlock()
    }

    private func revoke(_ token: String) async {
        var request = URLRequest(url: GoogleOAuth.revokeEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = GoogleOAuth.form([("token", token)])
        request.timeoutInterval = 10
        _ = try? await session.data(for: request)
    }
}

/// Google's sign-in page in the system's own browser sheet (never a web view), handing back the
/// callback to the reversed-client-ID scheme. No Info.plist URL scheme is needed for this.
@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func start(url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: MailError.failed("the sign-in was closed before it finished"))
                } else {
                    continuation.resume(throwing: MailError.failed(error?.localizedDescription ?? "the sign-in ended"))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                continuation.resume(throwing: MailError.failed("the sign-in sheet couldn't open"))
            }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
            return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
        }
    }
}
