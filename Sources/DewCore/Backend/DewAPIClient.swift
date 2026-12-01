import Foundation

/// Dew's own server:
/// - `Authorization: Bearer <session token>`;
/// - JSON bodies (camelCase) and answers; success is any 2xx;
/// - errors are `{"error": {"code", "message"}}` with a meaningful status, `message` written for people.
public struct DewAPIClient: Sendable {
  public let config: DewBackendConfig
  let transport: any DewHTTPTransport
  /// Settings › AI as requests see it: a request to a model goes only while its feature is on.
  public let aiGate: AIGate

  public init(config: DewBackendConfig, transport: any DewHTTPTransport = URLSessionDewTransport(), aiGate: AIGate = AIGate()) {
    self.config = config
    self.transport = AIGatedTransport(base: transport, gate: aiGate)
    self.aiGate = aiGate
  }

  // MARK: Sign-in

  /// What every sign-in answers: the session token, the account, and whether it was just made.
  public struct SignIn: Decodable, Sendable, Equatable {
    public var token: String
    public var user: DewUser
    public var isNew: Bool
  }

  /// `POST /v1/auth/email/start {email}`: mails a 6-digit code and a sign-in link (the same answer for any address).
  public func startEmailSignIn(email: String) async throws {
    struct Body: Encodable { let email: String }
    _ = try await send(json("POST", "/v1/auth/email/start", body: Body(email: email)))
  }

  /// `POST /v1/auth/email/verify {email, code}`.
  public func verifyEmail(_ email: String, code: String) async throws -> SignIn {
    struct Body: Encodable { let email: String; let code: String }
    return try Self.decode(SignIn.self, try await send(json("POST", "/v1/auth/email/verify", body: Body(email: email, code: code))))
  }

  /// `POST /v1/auth/email/verify {linkToken}`: the emailed link (used up).
  public func verifyEmailLink(_ link: DewMagicLink) async throws -> SignIn {
    struct Body: Encodable { let linkToken: String }
    return try Self.decode(SignIn.self, try await send(json("POST", "/v1/auth/email/verify", body: Body(linkToken: link.token))))
  }

  /// `POST /v1/auth/email/link-info {linkToken}` → the address a link signs in to, without using it up.
  public func emailLinkInfo(_ link: DewMagicLink) async throws -> String {
    struct Body: Encodable { let linkToken: String }
    struct Response: Decodable { let email: String }
    return try Self.decode(Response.self, try await send(json("POST", "/v1/auth/email/link-info", body: Body(linkToken: link.token)))).email
  }

  /// `POST /v1/auth/apple {idToken, nonce, name?}` (the server checks the token with Apple's keys).
  public func signInWithApple(idToken: String, nonce: String, name: String?) async throws -> SignIn {
    struct Body: Encodable { let idToken: String; let nonce: String; let name: String? }
    return try Self.decode(SignIn.self, try await send(json("POST", "/v1/auth/apple", body: Body(idToken: idToken, nonce: nonce, name: name))))
  }

  /// `POST /v1/auth/google {idToken, nonce}`: a Google ID token the app got itself.
  public func signInWithGoogle(idToken: String, nonce: String) async throws -> SignIn {
    struct Body: Encodable { let idToken: String; let nonce: String }
    return try Self.decode(SignIn.self, try await send(json("POST", "/v1/auth/google", body: Body(idToken: idToken, nonce: nonce))))
  }

  /// `POST /v1/auth/google/code {code, codeVerifier, nonce}`: Google's code, which the server exchanges with its own
  /// client (`GoogleSignIn`).
  public func signInWithGoogle(_ grant: GoogleSignIn.Grant) async throws -> SignIn {
    struct Body: Encodable { let code: String; let codeVerifier: String; let nonce: String }
    let body = Body(code: grant.code, codeVerifier: grant.verifier, nonce: grant.nonce)
    return try Self.decode(SignIn.self, try await send(json("POST", "/v1/auth/google/code", body: body)))
  }

  /// `POST /v1/auth/logout`: ends this session on the server.
  public func logOut(token: String) async throws {
    _ = try await send(request("POST", "/v1/auth/logout", token: token))
  }

  // MARK: Account

  /// `GET /v1/me`: the check-in (account, cloud session head, today's Dew Agent use).
  public func me(token: String) async throws -> DewCheckIn {
    try Self.decode(DewCheckIn.self, try await send(request("GET", "/v1/me", token: token)))
  }

  /// `PATCH /v1/me {name?, pictureUrl?}`.
  public func updateProfile(name: String? = nil, pictureURL: URL? = nil, setupFinished: Bool? = nil, token: String) async throws -> DewUser {
    struct Body: Encodable { let name: String?; let pictureUrl: String?; let setupFinished: Bool? }
    struct Response: Decodable { let user: DewUser }
    let body = Body(name: name, pictureUrl: pictureURL?.absoluteString, setupFinished: setupFinished)
    let data = try await send(json("PATCH", "/v1/me", token: token, body: body))
    return try Self.decode(Response.self, data).user
  }

  /// `DELETE /v1/me` → 204: the account, its sign-ins, sessions, synced records and reports.
  public func deleteAccount(token: String) async throws {
    _ = try await send(request("DELETE", "/v1/me", token: token))
  }

  // MARK: Cloud sync

  /// `DELETE /v1/sync` (Reset account: every synced record goes).
  /// `sealing`: the caller seals (the Mac), so it may reset a sealed account; without it a sealed account answers 426.
  public func clearSync(sealing: Bool = false, token: String) async throws {
    var r = request("DELETE", "/v1/sync", token: token)
    if sealing { r.setValue("1", forHTTPHeaderField: DewAPIClient.sealingHeader) }
    _ = try await send(r)
  }

  // MARK: Billing (each answers 404 `billing_off` while billing is off for the account)






  // MARK: Plumbing

  public func request(_ method: String, _ path: String, token: String? = nil, body: Data? = nil) -> URLRequest {
    var r = URLRequest(url: config.api(path))
    r.httpMethod = method
    if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
    r.httpBody = body
    return r
  }

  func json(_ method: String, _ path: String, token: String? = nil, body: some Encodable) throws -> URLRequest {
    let data: Data
    do { data = try JSONEncoder().encode(body) } catch { throw DewAPIError.invalidInput("Couldn't encode the request.") }
    return request(method, path, token: token, body: data)
  }

  /// Sends; any status outside 2xx is an error carrying the server's message.
  public func send(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await callTransport { try await transport.send(request) }
    try Self.check(data, response)
    return data
  }

  static func check(_ data: Data, _ response: HTTPURLResponse) throws {
    guard (200..<300).contains(response.statusCode) else {
      throw DewAPIError.response(status: response.statusCode, data: data, retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
    }
  }

  func callTransport<T: Sendable>(_ body: () async throws -> T) async throws -> T {
    do { return try await body() } catch { throw DewAPIError.from(error) }
  }

  static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
    do { return try JSONDecoder().decode(T.self, from: data) } catch { throw DewAPIError.decoding("\(T.self): \(error)") }
  }
}

/// The client's transport: every request passes `admit` first. One to a model (`AIModelRequestRecognizer`) must name a
/// feature that's on, checked again here: the switch may have turned off since the request was made.
struct AIGatedTransport: DewHTTPTransport {
  let base: any DewHTTPTransport
  let gate: AIGate

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    try admit(request)
    return try await base.send(request)
  }

  func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
    try admit(request)
    return try await base.lines(request)
  }

  func admit(_ request: URLRequest) throws {
    guard let feature = try AIModelRequests.recognizer?.feature(of: request) else { return }
    if let refusal = gate.refusal(feature) { throw refusal }
  }
}
