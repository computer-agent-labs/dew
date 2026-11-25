import Foundation

/// HTTP transport for Dew's server: `URLSession` in the app, a fake in tests.
public protocol DewHTTPTransport: Sendable {
  /// The whole response (any status; the client decides what counts as success).
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
  /// The response body as a stream of lines (server-sent events). Blank lines may be dropped.
  func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>)
}

public struct URLSessionDewTransport: DewHTTPTransport {
  let session: URLSession

  public init(session: URLSession = URLSessionDewTransport.makeSession()) {
    self.session = session
  }

  /// Own session (not `URLSession.shared`): default cookie storage, 60 s idle timeout.
  public static func makeSession() -> URLSession {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 60
    configuration.timeoutIntervalForResource = 60 * 30
    return URLSession(configuration: configuration)
  }

  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw DewAPIError.transport("No HTTP response") }
    return (data, http)
  }

  public func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse else { throw DewAPIError.transport("No HTTP response") }
    let stream = AsyncThrowingStream<String, any Error> { continuation in
      let task = Task {
        do {
          for try await line in bytes.lines { continuation.yield(line) }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
    return (http, stream)
  }
}

/// A backend failure, with text fit for the UI: it says what happened.
/// Billing's own words for a stop the server sent (out of credits, a model on a paid plan), from the private side
/// (`@objc(DewBillingWordsPrivate)` in `Private/`, found by name at run time; docs/public-repo.md). Apart from
/// `DewExtras` so the iOS app, which shares this file, finds it too. Nil in a public build.
public protocol DewBillingWords: AnyObject {
  static func describe(_ error: DewAPIError) -> String?
}

private let dewBillingWords = NSClassFromString("DewBillingWordsPrivate") as? any DewBillingWords.Type

public enum DewAPIError: Error, Equatable, LocalizedError, Sendable {
  case notSignedIn
  /// Non-2xx answer. `message` is the server's `{"error": {"message"}}` (written for people) or a short body excerpt.
  case http(status: Int, message: String?)
  case decoding(String)
  case transport(String)
  case invalidInput(String)
  /// Settings › AI has the feature off, or "AI" itself (nil): nothing was sent.
  case aiOff(AIFeature?)
  /// The server's `ai_history`: the model's provider refused the chat's own history (thinking it made, replayed where it
  /// no longer holds). Asking again sends the same history, so only a new chat goes on.
  case aiHistory
  /// The server's `ai_busy`: the model's provider was busy or failing, after the server's own quick retries; asked again
  /// later (`retryAfter`, seconds, the server's `Retry-After`) it may answer. Never a day's limit (`daily_limit`).
  case aiBusy(retryAfter: TimeInterval?)

  public var errorDescription: String? {
    switch self {
    case .notSignedIn: return "You're not signed in to Dew."
    case .http(let status, let message):
      if let message, !message.isEmpty { return message }
      return "Dew answered with an error (\(status))."
    case .decoding: return "Dew sent an answer this version doesn't understand."
    case .transport(let reason): return "Couldn't reach Dew (\(reason))."
    case .invalidInput(let reason): return reason
    case .aiOff(let feature?): return "\(feature.title) is off in Settings › AI."
    case .aiOff(nil): return "AI is off in Settings › AI."
    case .aiHistory: return "This chat can't go on. Start a new chat to keep going."
    case .aiBusy: return "Dew Agent is busy right now. Try again in a moment."
    }
  }

  /// 401/403: the token was refused.
  public var isUnauthorized: Bool {
    if case .http(let status, _) = self { return status == 401 || status == 403 }
    return self == .notSignedIn
  }

  public static func from(_ error: any Error) -> DewAPIError {
    if let error = error as? DewAPIError { return error }
    if let error = error as? URLError { return .transport(error.localizedDescription) }
    return .transport(String(describing: error))
  }

  /// A non-2xx answer: `.aiHistory` for the server's `ai_history`, `.aiBusy` for its `ai_busy` (with its `Retry-After`),
  /// else `.http` with the server's message.
  static func response(status: Int, data: Data, retryAfter: String? = nil) -> DewAPIError {
    let code = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any])?["code"] as? String
    if status == 400, code == "ai_history" { return .aiHistory }
    if code == "ai_busy" { return .aiBusy(retryAfter: retryAfter.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }) }
    return .http(status: status, message: serverMessage(data))
  }

  /// `{"error": {"message"}}` (Dew), `{"error": "…"}`, or the first 200 characters of the body.
  static func serverMessage(_ data: Data) -> String? {
    if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      if let text = object["error"] as? String { return text }
      if let text = object["message"] as? String { return text }
      if let nested = object["error"] as? [String: Any], let text = nested["message"] as? String { return text }
    }
    guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
          !text.hasPrefix("<") else { return nil }
    return String(text.prefix(200))
  }
}
