#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CryptoKit
import Foundation
import DewCore

/// E2E helpers for the mock Dew server (`scripts/mock-dew`, served by the fixture server under `/mock-api` and
/// `/mock-files`; `run-e2e.sh` points the app at it). Tests never reach a real server.
@MainActor
enum E2EDew {
  static var app: AppState? { (NSApp.delegate as? AppDelegate)?.appState }

  /// Stops what Dew Agent's chat is doing in `app` (an answer on its way); set by the agents' tests' provider
  /// (`UIAgentSuiteParts`), nil in a build without Dew Agent.
  static var stopDewAgent: (@MainActor (AppState) -> Void)?
  /// Opens (true) or closes Ask Dew's panel in `app`, as its own button does; set as `stopDewAgent` is.
  static var showAskDew: (@MainActor (AppState, Bool) -> Void)?
  /// Whether Dew Agent names the password manager `name` as the one in use in `app`; set as `stopDewAgent` is.
  static var dewAgentNamesPasswordManager: (@MainActor (AppState, String) -> Bool)?

  /// AI's settings as a fresh profile has them: the default model, every feature at its default.
  static func resetAISettings(_ settings: DewAgentSettings) {
    settings.modelID = DewAgentSettings.defaultModelID
    settings.efforts = [:]
    settings.ai.enabled = true
    for feature in AIFeature.allCases { settings.ai.set(feature, on: feature.defaultOn) }
  }

  static func backend(_ ctx: E2EContext) throws -> DewBackend {
    let backend = try ctx.unwrap(app?.backend, "Dew backend")
    guard DewBackendConfig.isMock(backend.config.apiBase) else { try ctx.skip("the app talks to a real Dew server (no mock --dew-api)") }
    return backend
  }

  /// A JSON request to the mock (`path` under `/mock-api`, e.g. "/__mock/user").
  @discardableResult
  static func mock(_ ctx: E2EContext, _ method: String, _ path: String, body: [String: Any]? = nil) async throws -> JSONValue {
    let backend = try backend(ctx)
    var request = URLRequest(url: backend.config.api(path))
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
    let (data, _) = try await URLSession(configuration: .ephemeral).data(for: request)
    return JSONValue.parse(data)
  }

  /// Clears the mock's users, sign-in emails, cloud sessions and request log.
  static func resetMock(_ ctx: E2EContext) async throws {
    try await mock(ctx, "DELETE", "/__mock/state")
  }

  /// Signs the app in as `email` through the app's own email sign-in: the code the mock "mailed" goes into
  /// `DewAccount.submitCode`, like a typed one. The account exists beforehand (a returning account) unless
  /// `newAccount`: then the sign-in makes it (the server says it's new, so setup keeps going on this Mac) and the name
  /// is given when asked. Returns the session token. (`plan` and `limits` are ignored: Dew has no plans.) `pinned` (a
  /// returning account only) gives it a fixed user id and first sign-in instead of the mock's random UUID and now, so
  /// what's drawn from them (the member card's mascot and Member since, Settings › Account) is the same in every run.
  @discardableResult
  static func signIn(_ ctx: E2EContext, email: String = "e2e@example.com", name: String = "E2E Tester", plan: String = "Free",
                     limits: [String: Int]? = nil, newAccount: Bool = false, pinned: (userID: String, createdAtMs: Int)? = nil,
                     staysSignedIn: Bool = false) async throws -> String {
    let backend = try backend(ctx)
    if backend.account.isSignedIn { backend.account.logOut() }
    if !newAccount {
      var body: [String: Any] = ["email": email, "name": name]
      if let pinned { body["id"] = pinned.userID; body["createdAt"] = pinned.createdAtMs }
      try await mock(ctx, "POST", "/__mock/user", body: body)
    }
    await backend.account.signIn(email: email)
    try ctx.require(backend.account.signInStep == .waitingForCode(email: email), "the code was mailed", "\(backend.account.signInStep)")
    await backend.account.submitCode(try await mailedCode(ctx, email: email))
    if backend.account.signInStep == .askForName {
      if name.isEmpty { backend.account.skipName() } else { await backend.account.continueSignIn(name: name) }
    }
    try ctx.require(backend.account.isSignedIn && backend.account.signInStep == .idle, "signed in to the mock backend", "\(backend.account.signInStep)")
    // Signed out again when the test ends (after its own cleanups, which may still need the account), so the next test
    // doesn't run signed in: Dew Agent then names each page as it's locked, and its title shimmer lays out every sidebar row
    // as it starts and 1.5 s later, which a test counting row layouts catches (hovering Clean up after a reports test).
    // `staysSignedIn`: a relaunch phase whose next launch carries on in the account (it signs out there).
    if !staysSignedIn { ctx.onCleanup { if backend.account.isSignedIn { backend.account.logOut() } } }
    return try ctx.unwrap(backend.account.token, "session token")
  }

  /// The last sign-in email the mock "sent" to `email`: `{code, linkToken, url}`.
  static func mailedEmail(_ ctx: E2EContext, email: String) async throws -> JSONValue {
    try await mock(ctx, "GET", "/__mock/magic-link?email=" + (email.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? email))
  }

  static func mailedCode(_ ctx: E2EContext, email: String) async throws -> String {
    try ctx.unwrap(try await mailedEmail(ctx, email: email)["code"].string, "the code mailed to \(email)")
  }

  static func mailedLink(_ ctx: E2EContext, email: String) async throws -> URL {
    try ctx.unwrap(try await mailedEmail(ctx, email: email)["url"].string.flatMap(URL.init(string:)), "the link mailed to \(email)")
  }

  /// The nonce `mockIDToken`'s tokens are for.
  static let mockNonce = "e2e-nonce"

  /// An unsigned ID token the mock accepts for `/v1/auth/apple` (the real server checks Apple's signature).
  static func mockIDToken(sub: String, email: String, name: String? = nil) -> String {
    let b64 = { (o: [String: Any]) in
      (try! JSONSerialization.data(withJSONObject: o)).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    var claims: [String: Any] = ["iss": "https://appleid.apple.com", "sub": sub, "email": email, "email_verified": true,
                                 "nonce": SHA256.hash(data: Data(mockNonce.utf8)).map { String(format: "%02x", $0) }.joined()]
    if let name { claims["name"] = name }
    return "\(b64(["alg": "none"])).\(b64(claims)).sig"
  }

  static func signOut(_ ctx: E2EContext) throws {
    try backend(ctx).account.logOut()
  }

  /// The last requests the mock saw for `path` (method, headers — authorization, content type, device —, body excerpt).
  static func requests(_ ctx: E2EContext, path: String) async throws -> [JSONValue] {
    try await mock(ctx, "GET", "/__mock/requests?path=" + (path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? path)).array ?? []
  }
}
