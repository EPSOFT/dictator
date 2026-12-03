import CryptoKit
import Foundation

public struct GoogleOAuthClient: Equatable {
    public let clientId: String
    public let clientSecret: String

    public init(clientId: String, clientSecret: String) {
        self.clientId = clientId
        self.clientSecret = clientSecret
    }

    public static let fileName = "google-oauth.json"
    public static let idVariable = "AGENT_HARNESS_GOOGLE_CLIENT_ID"
    public static let secretVariable = "AGENT_HARNESS_GOOGLE_CLIENT_SECRET"

    public static func load(file: URL?, bundledFile: URL? = Bundle.main.url(forResource: "google-oauth", withExtension: "json"), environment: [String: String] = ProcessInfo.processInfo.environment) -> GoogleOAuthClient? {
        if let id = environment[idVariable]?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            return GoogleOAuthClient(clientId: id, clientSecret: environment[secretVariable]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        }
        let override = environment["DICTATOR_GOOGLE_OAUTH_CLIENT_FILE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        for url in [override, file, bundledFile].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url), let client = parse(data) { return client }
        }
        return nil
    }

    static func parse(_ data: Data) -> GoogleOAuthClient? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let fields = object["installed"] as? [String: Any] ?? object
        guard let id = (fields["client_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return nil
        }
        return GoogleOAuthClient(clientId: id, clientSecret: (fields["client_secret"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }
}

public struct GoogleCredentials: Codable, Equatable {
    public var email: String?
    public var connectedAt: Date?
    public var refreshToken: String
    public var accessToken: String?
    public var expiresAt: Date?
    public var scopes: [String]

    public init(email: String?, refreshToken: String, accessToken: String?, expiresAt: Date?, scopes: [String]) {
        self.email = email
        self.refreshToken = refreshToken
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.scopes = scopes
    }
}

public final class GoogleAccount {
    public typealias Fetch = (URLRequest) -> (status: Int, body: Data)?

    public static let authorizeURL = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let tokenURL = "https://oauth2.googleapis.com/token"
    public static let revokeURL = "https://oauth2.googleapis.com/revoke"
    public static let callbackPath = "/callback"
    public static let identityScopes = ["openid", "email"]

    public let service: String
    public let title: String
    public let scopes: [String]
    private let client: () -> GoogleOAuthClient?
    private let read: () -> String?
    private let write: (String?) throws -> Void
    private let fetch: Fetch
    private let journal: Journal?
    private let now: () -> Date
    private let lock = NSLock()
    private let renewing = NSLock()
    private var cached: GoogleCredentials??
    private var missingCheckedAt: Date?
    var onSignInEnded: (() -> Void)?
    private var renewalFailedAt: Date?

    public init(service: String, title: String, scopes: [String], client: @escaping () -> GoogleOAuthClient?, read: @escaping () -> String?, write: @escaping (String?) throws -> Void, journal: Journal? = nil, fetch: Fetch? = nil, now: @escaping () -> Date = Date.init) {
        self.service = service
        self.title = title
        self.scopes = scopes
        self.client = client
        self.read = read
        self.write = write
        self.journal = journal
        self.fetch = fetch ?? LLMKeyValidator.urlSessionFetch
        self.now = now
    }

    public convenience init(service: String, title: String, scopes: [String], client: @escaping () -> GoogleOAuthClient?, secrets: SecretStore, journal: Journal?) {
        let account = "google-" + service
        self.init(service: service, title: title, scopes: scopes, client: client, read: { (try? secrets.get(account: account)) ?? nil }, write: { value in
            if let value {
                try secrets.set(account: account, value: value)
            } else {
                try secrets.remove(account: account)
            }
        }, journal: journal)
    }

    private var missingClient: CoreL10n.Message {
        service == "googlecalendar" ? CoreL10n.message("calendar.missingClient") : CoreL10n.message("google.sign.in.with.google.needs.a.google.oauth.client")
    }

    public var isConfigured: Bool {
        return client() != nil
    }

    public var credentials: GoogleCredentials? {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
    }

    public var isSignedIn: Bool {
        return credentials != nil
    }

    private func loadLocked() -> GoogleCredentials? {
        if let cached {
            return cached
        }
        if let missingCheckedAt, now().timeIntervalSince(missingCheckedAt) < 30 {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let value = read().flatMap { try? decoder.decode(GoogleCredentials.self, from: Data($0.utf8)) }
        if let value {
            cached = .some(value)
            missingCheckedAt = nil
        } else {
            missingCheckedAt = now()
        }
        return value
    }

    private func saveLocked(_ credentials: GoogleCredentials?) throws {
        if let credentials {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            try write(String(decoding: try encoder.encode(credentials), as: UTF8.self))
        } else {
            try write(nil)
        }
        cached = .some(credentials)
        missingCheckedAt = nil
    }

    public struct Authorization {
        public let url: URL
        public let state: String
        public let verifier: String
        public let redirectURI: String
        public let client: GoogleOAuthClient
    }

    public static func challenge(_ verifier: String) -> String {
        return ChatGPTAccount.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public func beginSignIn(redirectURI: String, loginHint: String? = nil) -> Result<Authorization, HarnessFailure> {
        guard let client = client() else {
            return .failure(HarnessFailure(missingClient))
        }
        let state = ChatGPTAccount.randomToken()
        let verifier = ChatGPTAccount.randomToken(bytes: 48)
        var items = [
            URLQueryItem(name: "client_id", value: client.clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: (GoogleAccount.identityScopes + scopes).joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: GoogleAccount.challenge(verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]
        if let email = credentials?.email ?? loginHint {
            items.append(URLQueryItem(name: "login_hint", value: email))
        }
        var components = URLComponents(string: GoogleAccount.authorizeURL)!
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return .success(Authorization(url: components.url!, state: state, verifier: verifier, redirectURI: redirectURI, client: client))
    }

    public func completeSignIn(_ authorization: Authorization, callback query: [String: String], cancelled: () -> Bool = { false }) -> Result<GoogleCredentials, HarnessFailure> {
        guard query["state"] == authorization.state else {
            return .failure(HarnessFailure(CoreL10n.message("chatGPTAccount.the.sign.in.answer.didn.t.match.this")))
        }
        if let error = query["error"] {
            return .failure(HarnessFailure(error == "access_denied" ? CoreL10n.message("google.accessDenied", title) : CoreL10n.message("google.google.sign.in.failed", query["error_description"] ?? error)))
        }
        guard let code = query["code"], !code.isEmpty else {
            return .failure(HarnessFailure(CoreL10n.message("google.google.didn.t.return.a.sign.in.code.try")))
        }
        var fields = [
            "grant_type": "authorization_code",
            "client_id": authorization.client.clientId,
            "code": code,
            "code_verifier": authorization.verifier,
            "redirect_uri": authorization.redirectURI
        ]
        if !authorization.client.clientSecret.isEmpty {
            fields["client_secret"] = authorization.client.clientSecret
        }
        guard let response = fetch(ChatGPTAccount.formRequest(GoogleAccount.tokenURL, fields)) else {
            return .failure(HarnessFailure(CoreL10n.message("google.couldn.t.reach.google.check.the.internet.connection")))
        }
        let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:]
        guard response.status == 200, let access = object["access_token"] as? String, !access.isEmpty else {
            return .failure(HarnessFailure(CoreL10n.message("google.google.didn.t.finish.the.sign.in.try.again", object["error"] as? String ?? "HTTP \(response.status)")))
        }
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled() else {
            return .failure(HarnessFailure(CoreL10n.message("google.the.google.sign.in.was.cancelled")))
        }
        let email = (object["id_token"] as? String).flatMap(GoogleAccount.email(idToken:))
        let granted = (object["scope"] as? String)?.split(separator: " ").map(String.init) ?? scopes
        guard Set(scopes).isSubset(of: granted) else {
            return .failure(HarnessFailure(CoreL10n.message("google.needs.every.permission.on.google.s.screen.sign.in", title)))
        }
        let previous = loadLocked()
        let sameAccount = email != nil && previous?.email == email
        guard let refresh = (object["refresh_token"] as? String) ?? (sameAccount ? previous?.refreshToken : nil), !refresh.isEmpty else {
            return .failure(HarnessFailure(CoreL10n.message("google.google.didn.t.allow.offline.access.try.again.and")))
        }
        var credentials = GoogleCredentials(email: email, refreshToken: refresh, accessToken: access, expiresAt: now().addingTimeInterval(TimeInterval((object["expires_in"] as? NSNumber)?.intValue ?? 3600)), scopes: granted)
        credentials.connectedAt = now()
        do {
            try saveLocked(credentials)
        } catch {
            return .failure(HarnessFailure(CoreL10n.message("chatGPTAccount.couldn.t.save.the.sign.in.in.the", error)))
        }
        renewalFailedAt = nil
        journal?.log("google", "\(service): signed in")
        return .success(credentials)
    }

    public static func email(idToken: String) -> String? {
        let parts = idToken.split(separator: ".")
        guard parts.count >= 2, let payload = ChatGPTAccount.base64URLDecode(String(parts[1])), let claims = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else {
            return nil
        }
        return claims["email"] as? String
    }

    public var signInAgain: String {
        return "The \(title) sign-in ended. Sign in with Google again in Dictator → Plugins."
    }

    public func accessToken() -> Result<String, HarnessFailure> {
        renewing.lock()
        defer { renewing.unlock() }
        lock.lock()
        let loaded = loadLocked()
        let failedAt = renewalFailedAt
        lock.unlock()
        guard var credentials = loaded else {
            return .failure(HarnessFailure(CoreL10n.message("google.isn.t.connected.ask.the.user.to.sign.in", title)))
        }
        if let token = credentials.accessToken, let expires = credentials.expiresAt {
            let left = expires.timeIntervalSince(now())
            if left > 120 {
                return .success(token)
            }
            if left > 0, let failedAt, now().timeIntervalSince(failedAt) < ChatGPTAccount.renewalBackoff {
                return .success(token)
            }
        }
        if let failedAt, now().timeIntervalSince(failedAt) < ChatGPTAccount.renewalBackoff {
            return .failure(HarnessFailure(CoreL10n.message("google.renewing.the.sign.in.failed.a.moment.ago.it", title), retryable: true))
        }
        let used = credentials.refreshToken
        guard let client = client() else {
            return .failure(HarnessFailure(missingClient))
        }
        var fields = ["grant_type": "refresh_token", "client_id": client.clientId, "refresh_token": credentials.refreshToken]
        if !client.clientSecret.isEmpty {
            fields["client_secret"] = client.clientSecret
        }
        guard let response = fetch(ChatGPTAccount.formRequest(GoogleAccount.tokenURL, fields)) else {
            noteRenewalFailed()
            return .failure(HarnessFailure(CoreL10n.message("google.couldn.t.reach.google.to.renew.the.sign.in", title)))
        }
        let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:]
        guard response.status == 200, let access = object["access_token"] as? String, !access.isEmpty else {
            let code = object["error"] as? String ?? ""
            if code == "invalid_grant" || code == "unauthorized_client" {
                lock.lock()
                if loadLocked()?.refreshToken == used {
                    try? saveLocked(nil)
                    cached = .some(nil)
                }
                renewalFailedAt = nil
                lock.unlock()
                onSignInEnded?()
                journal?.log("google", "\(service): the sign-in ended (\(code))")
                return .failure(HarnessFailure(CoreL10n.message("google.the.sign.in.ended.sign.in.with.google.again", title)))
            }
            noteRenewalFailed()
            journal?.log("google", "\(service): renewing the sign-in failed: HTTP \(response.status) \(code)")
            return .failure(HarnessFailure(CoreL10n.message("google.google.couldn.t.renew.the.sign.in.right.now", title, response.status)))
        }
        credentials.accessToken = access
        credentials.expiresAt = now().addingTimeInterval(TimeInterval((object["expires_in"] as? NSNumber)?.intValue ?? 3600))
        if let rotated = object["refresh_token"] as? String, !rotated.isEmpty {
            credentials.refreshToken = rotated
        }
        lock.lock()
        defer { lock.unlock() }
        renewalFailedAt = nil
        guard let current = loadLocked(), current.refreshToken == used else {
            guard let token = loadLocked()?.accessToken else {
                return .failure(HarnessFailure(CoreL10n.message("google.isn.t.connected.ask.the.user.to.sign.in", title)))
            }
            return .success(token)
        }
        do {
            try saveLocked(credentials)
        } catch {
            cached = .some(credentials)
            journal?.log("google", "\(service): couldn't save the renewed sign-in: \(error)")
        }
        return .success(access)
    }

    private func noteRenewalFailed() {
        lock.lock()
        renewalFailedAt = now()
        lock.unlock()
    }

    public func expireAccessToken(rejected: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard var credentials = loadLocked(), rejected == nil || rejected == credentials.accessToken else {
            return
        }
        credentials.accessToken = nil
        credentials.expiresAt = nil
        cached = .some(credentials)
        try? saveLocked(credentials)
    }

    func endSignIn(rejected token: String) throws {
        let ended = try lock.withLock {
            guard loadLocked()?.accessToken == token else { return false }
            try saveLocked(nil)
            return true
        }
        if ended { onSignInEnded?() }
    }

    @discardableResult
    public func signOut(preserving other: GoogleAccount? = nil) -> Result<Void, HarnessFailure> {
        let otherCredentials = other?.credentials
        lock.lock()
        let credentials = loadLocked()
        do {
            try saveLocked(nil)
        } catch {
            lock.unlock()
            return .failure(HarnessFailure(error))
        }
        lock.unlock()
        let differentAccount = credentials?.email.flatMap { email in
            otherCredentials?.email.map { email.caseInsensitiveCompare($0) != .orderedSame }
        } ?? false
        if otherCredentials == nil || differentAccount, let token = credentials?.refreshToken {
            guard let response = fetch(ChatGPTAccount.formRequest(GoogleAccount.revokeURL, ["token": token])),
                  response.status == 200 || response.status == 400 else {
                return .failure(HarnessFailure(CoreL10n.message("google.revokeFailed", title)))
            }
        }
        journal?.log("google", "\(service): signed out")
        return .success(())
    }

    public static let notConfigured = "Sign in with Google needs a Google OAuth client. Add google-oauth.json to Dictator's settings folder, or use a Gmail app password."
}

public final class GoogleSignIn {
    public static let timeout: TimeInterval = 300

    private let account: GoogleAccount
    private let openURL: (URL) -> Void
    private let lock = NSLock()
    private var running = false
    private var cancelRequested = false
    private var failure: HarnessFailure?

    public init(account: GoogleAccount, openURL: @escaping (URL) -> Void) {
        self.account = account
        self.openURL = openURL
    }

    public var status: (running: Bool, failure: HarnessFailure?) {
        lock.withLock { (running, failure) }
    }

    public var isRunning: Bool { status.running }

    public func cancel() {
        lock.lock()
        cancelRequested = true
        lock.unlock()
    }

    public func run(timeout: TimeInterval = GoogleSignIn.timeout, loginHint: String? = nil, stateChanged: () -> Void = {}) -> Result<GoogleCredentials, HarnessFailure> {
        lock.lock()
        guard !running else {
            lock.unlock()
            return .failure(HarnessFailure(CoreL10n.message("google.a.google.sign.in.is.already.open.in.the")))
        }
        running = true
        cancelRequested = false
        failure = nil
        lock.unlock()
        stateChanged()
        let result = authorize(timeout: timeout, loginHint: loginHint)
        lock.withLock {
            running = false
            if case let .failure(error) = result { failure = error }
        }
        stateChanged()
        return result
    }

    private func authorize(timeout: TimeInterval, loginHint: String?) -> Result<GoogleCredentials, HarnessFailure> {
        let loopback: ChatGPTLoopback
        do {
            loopback = try ChatGPTLoopback(preferredPort: nil, path: GoogleAccount.callbackPath, product: account.title)
        } catch {
            return .failure(HarnessFailure(error))
        }
        let authorization: GoogleAccount.Authorization
        switch account.beginSignIn(redirectURI: loopback.redirectURI, loginHint: loginHint) {
        case let .failure(error):
            return .failure(error)
        case let .success(value):
            authorization = value
        }
        openURL(authorization.url)
        let cancelled = {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.cancelRequested
        }
        var result: Result<GoogleCredentials, HarnessFailure>?
        _ = loopback.waitForCallback(timeout: timeout, cancelled: cancelled, complete: { query in
            let exchange = self.account.completeSignIn(authorization, callback: query, cancelled: cancelled)
            result = exchange
            if case .success = exchange { return true }
            return false
        })
        if let result { return result }
        if cancelled() {
            return .failure(HarnessFailure(CoreL10n.message("google.the.google.sign.in.was.cancelled")))
        }
        return .failure(HarnessFailure(CoreL10n.message("google.the.google.sign.in.wasn.t.finished.in.the")))
    }
}

public struct GmailConnector {
    public let isConfigured: () -> Bool
    public let isSignedIn: () -> Bool
    public let signIn: () -> Void

    public init(isConfigured: @escaping () -> Bool, isSignedIn: @escaping () -> Bool, signIn: @escaping () -> Void) {
        self.isConfigured = isConfigured
        self.isSignedIn = isSignedIn
        self.signIn = signIn
    }
}
