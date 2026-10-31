import Foundation
import Network

/// "Continue with Apple" in Safari, where Apple offers Touch ID. Apple posts its answer to Dew's server
/// (`POST /auth/apple/return`), which sends the browser on to a listener on this Mac, on the port named in `state`. The
/// server keeps nothing, so an answer can only reach the Mac that approved it; the nonce stays here until the token goes
/// to the server. `state`'s secret keeps a request from anything else out.
@MainActor
public final class AppleBrowserSignIn {
  public typealias Completion = @MainActor (Result<AppleSignInResponse.Identity, any Error>) -> Void

  private let config: DewBackendConfig
  private let nonce = AppleSignInResponse.makeNonce()
  private let secret = GoogleSignIn.makeVerifier()
  private var listener: NWListener?
  private var completion: Completion?
  private var timeout: Task<Void, Never>?

  public init(config: DewBackendConfig) {
    self.config = config
  }

  /// Listens, then hands `open` Apple's page for this sign-in. An answer or `cancel()` calls `completion` once.
  public func start(timeout seconds: TimeInterval = 300, open: @escaping @MainActor (URL) -> Void, completion: @escaping Completion) {
    self.completion = completion
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
    parameters.acceptLocalOnly = true
    guard let listener = try? NWListener(using: parameters) else { return fail("Couldn't start Apple sign-in. Try again, or continue with email.") }
    self.listener = listener
    let secret = secret
    listener.newConnectionHandler = { [weak self] connection in
      connection.start(queue: .global(qos: .userInitiated))
      Self.receive(connection, buffer: Data(), secret: secret) { answer in
        Task { @MainActor in self?.finish(answer) }
      }
    }
    listener.stateUpdateHandler = { [weak self] state in
      Task { @MainActor in
        guard let self, self.completion != nil else { return }
        switch state {
        case .ready:
          guard let port = self.listener?.port?.rawValue,
                let url = self.config.appleBrowserAuthorizeRequestURL(nonceHash: self.nonce.hash, state: "\(port).\(secret)") else {
            return self.fail("Couldn't start Apple sign-in. Try again, or continue with email.")
          }
          open(url)
        case .failed:
          self.fail("Couldn't start Apple sign-in. Try again, or continue with email.")
        default:
          break
        }
      }
    }
    listener.start(queue: .global(qos: .userInitiated))
    self.timeout = Task { [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled else { return }
      self?.fail("Apple sign-in didn't finish in Safari. Try again, or continue with email.")
    }
  }

  public func cancel() { fail("Apple sign-in was cancelled.") }

  /// Safari couldn't be opened, for one.
  public func fail(_ message: String) { finish(.failure(DewAPIError.invalidInput(message))) }

  private func finish(_ answer: Result<AppleSignInResponse.Identity, any Error>) {
    guard let completion else { return }
    self.completion = nil
    timeout?.cancel()
    listener?.cancel()
    listener = nil
    var answer = answer
    if case .success(var identity) = answer {
      identity.nonce = nonce.raw
      answer = .success(identity)
    }
    completion(answer)
  }

  private nonisolated static func receive(_ connection: NWConnection, buffer: Data, secret: String,
                                          answer: @escaping @Sendable (Result<AppleSignInResponse.Identity, any Error>) -> Void) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, _, done, error in
      var buffer = buffer
      if let data { buffer.append(data) }
      if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
        let line = String(decoding: buffer.prefix { $0 != 13 }, as: UTF8.self)
        switch AppleSignInResponse.parseBrowserReturn(requestLine: line, secret: secret) {
        case .some(.success(let identity)):
          respond(connection, status: "200 OK", title: "Back to Dew", text: "Sign-in continues in Dew. You can close this tab.")
          answer(.success(identity))
        case .some(.failure(let error)):
          respond(connection, status: "200 OK", title: "Sign-in didn't finish", text: "Go back to Dew and try again.")
          answer(.failure(error))
        case .none:
          // Not this sign-in's answer (a favicon, a stray request): the sign-in keeps waiting.
          respond(connection, status: "404 Not Found", title: "Dew", text: "Nothing here.")
        }
      } else if done || error != nil || buffer.count > 32 * 1024 {
        connection.cancel()
      } else {
        receive(connection, buffer: buffer, secret: secret, answer: answer)
      }
    }
  }

  /// The script takes the token out of the address Safari remembers.
  private nonisolated static func respond(_ connection: NWConnection, status: String, title: String, text: String) {
    let page = """
      <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title><script>history.replaceState(null, '', '/')</script></head>
      <body style="font-family:-apple-system,sans-serif;max-width:420px;margin:15vh auto;padding:0 24px;color:#111">
      <h1 style="font-size:22px">\(title)</h1><p style="font-size:15px;line-height:1.5;color:#444">\(text)</p></body></html>
      """
    let body = Data(page.utf8)
    let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
  }
}

extension AppleSignInResponse {
  /// The browser's request to the listener: `GET /apple-return?state=<port>.<secret>&id_token=…&user=…`, or `&error=…`.
  /// Nil when it isn't the answer to the sign-in holding `secret`.
  static func parseBrowserReturn(requestLine: String, secret: String) -> Result<Identity, any Error>? {
    let parts = requestLine.split(separator: " ")
    guard parts.count == 3, parts[0] == "GET",
          let components = URLComponents(string: "http://127.0.0.1" + parts[1].replacingOccurrences(of: "+", with: "%20")),
          components.path == "/apple-return" else { return nil }
    let fields = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
    guard fields["state"]?.split(separator: ".").last.map(String.init) == secret else { return nil }
    guard let idToken = fields["id_token"], idToken.split(separator: ".").count == 3 else {
      let cancelled = fields["error"] == "cancelled"
      return .failure(DewAPIError.invalidInput(cancelled ? "Apple sign-in was cancelled." : "Apple sign-in didn't finish. Try again, or continue with email."))
    }
    return .success(Identity(idToken: idToken, name: fields["user"].flatMap(name(fromUserJSON:))))
  }
}
