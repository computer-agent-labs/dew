import CryptoKit
import Foundation

/// "Continue with Apple": Apple's web flow for the Services ID `com.example.backend.web` with `response_mode=form_post`
/// to the registered redirect; the app intercepts that post (it never leaves the Mac) and hands the ID token to Dew's
/// server, which checks it with Apple's keys, its audience and the nonce.
public enum AppleSignInResponse {
  public struct Identity: Equatable, Sendable {
    public var idToken: String
    /// Only on the first authorisation (Apple's `user` field).
    public var name: String?
    /// The raw nonce whose hash went into the authorize URL (the server checks the token carries it).
    public var nonce: String?
  }

  /// A fresh nonce (Apple's and Google's): its SHA-256 (hex) goes into the authorize URL and comes back in the token, the
  /// raw value goes to the server with the token. A token picked up on its own can't be replayed without it.
  public static func makeNonce() -> (raw: String, hash: String) {
    let raw = GoogleSignIn.makeVerifier()
    return (raw, SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined())
  }

  /// Parses the intercepted `application/x-www-form-urlencoded` body (`code`, `id_token`, optional `user`).
  public static func parse(formBody: Data) -> Identity? {
    guard let body = String(data: formBody, encoding: .utf8) else { return nil }
    var fields: [String: String] = [:]
    for pair in body.split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
      guard let key = parts.first else { continue }
      let raw = parts.count > 1 ? parts[1] : ""
      fields[key] = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? raw
    }
    guard let idToken = fields["id_token"], idToken.split(separator: ".").count == 3 else { return nil }
    return Identity(idToken: idToken, name: fields["user"].flatMap(name(fromUserJSON:)))
  }

  /// The JWT payload's claims, unverified (the server verifies; the app only reads them for display and tests).
  public static func claims(ofJWT token: String) -> [String: Any]? {
    let segments = token.split(separator: ".")
    guard segments.count >= 2 else { return nil }
    var payload = String(segments[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while payload.count % 4 != 0 { payload += "=" }
    guard let data = Data(base64Encoded: payload) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  /// `{"name": {"firstName": …, "lastName": …}}` → "First Last".
  static func name(fromUserJSON json: String) -> String? {
    guard let data = json.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let name = object["name"] as? [String: Any] else { return nil }
    let full = [name["firstName"] as? String, name["lastName"] as? String].compactMap { $0 }.joined(separator: " ")
      .trimmingCharacters(in: .whitespaces)
    return full.isEmpty ? nil : full
  }
}

/// "Continue with Google": authorization code + PKCE (`openid email profile`), redirect to the client's reverse-DNS
/// scheme, code exchange for Google's ID token, which Dew's server verifies (signature, audience, expiry).
public struct GoogleSignIn: Sendable {
  public let config: DewBackendConfig
  let transport: any DewHTTPTransport

  public init(config: DewBackendConfig, transport: any DewHTTPTransport = URLSessionDewTransport()) {
    self.config = config
    self.transport = transport
  }

  public static func makeVerifier() -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    return base64URL(Data(bytes))
  }

  public static func challenge(for verifier: String) -> String {
    base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
  }

  static func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  public func authorizeURL(state: String, verifier: String, nonceHash: String) -> URL {
    var components = URLComponents(url: config.googleAuthorizeURL, resolvingAgainstBaseURL: false)!
    components.queryItems = [
      URLQueryItem(name: "client_id", value: config.googleClientID),
      URLQueryItem(name: "redirect_uri", value: DewBackendConfig.googleRedirectURI),
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "scope", value: "openid profile email"),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "nonce", value: nonceHash),
      URLQueryItem(name: "code_challenge", value: Self.challenge(for: verifier)),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
    ]
    return components.url!
  }

  /// The `code` of the redirect, after checking its `state`.
  public static func code(fromRedirect url: URL, state: String) throws -> String {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == DewBackendConfig.googleRedirectScheme,
          components.host == nil, components.path == "/oauthredirect" else {
      throw DewAPIError.invalidInput("Google sign-in didn't finish in your browser. Please try again.")
    }
    let items = components.queryItems ?? []
    if let error = items.first(where: { $0.name == "error" })?.value {
      throw DewAPIError.invalidInput(error == "access_denied" ? "Google sign-in was cancelled." : "Google sign-in didn't work. Please try again.")
    }
    guard items.first(where: { $0.name == "state" })?.value == state,
          let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
      throw DewAPIError.invalidInput("Google sign-in returned an unexpected answer.")
    }
    return code
  }

  /// Code → Google's ID token (for the server).
  public func idToken(code: String, verifier: String) async throws -> String {
    var form = URLComponents()
    form.queryItems = [
      URLQueryItem(name: "code", value: code),
      URLQueryItem(name: "client_id", value: config.googleClientID),
      URLQueryItem(name: "redirect_uri", value: DewBackendConfig.googleRedirectURI),
      URLQueryItem(name: "grant_type", value: "authorization_code"),
      URLQueryItem(name: "code_verifier", value: verifier),
    ] + (config.googleClientSecret.map { [URLQueryItem(name: "client_secret", value: $0)] } ?? [])
    var tokenRequest = URLRequest(url: config.googleTokenURL)
    tokenRequest.httpMethod = "POST"
    tokenRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    tokenRequest.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    struct Token: Decodable { let id_token: String? }
    let token: Token = try await decode(try await sendOK(tokenRequest))
    guard let idToken = token.id_token, !idToken.isEmpty else { throw DewAPIError.invalidInput("Google sign-in didn't work. Please try again.") }
    return idToken
  }

  private func sendOK(_ request: URLRequest) async throws -> Data {
    let (data, response): (Data, HTTPURLResponse)
    do { (data, response) = try await transport.send(request) } catch { throw DewAPIError.from(error) }
    guard response.statusCode == 200 else {
      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      let message = (object?["error_description"] as? String) ?? (object?["error"] as? String)
      throw DewAPIError.http(status: response.statusCode, message: message.map { "Google: \($0)" })
    }
    return data
  }

  private func decode<T: Decodable>(_ data: Data) async throws -> T {
    do { return try JSONDecoder().decode(T.self, from: data) } catch { throw DewAPIError.decoding("google: \(error)") }
  }
}
