import Combine
import ConvexMobile
import Foundation

/// Live sync's doorbell: one Convex query (`live:doorbell {token}`) subscribed with
/// Convex's own Swift client (`ConvexMobile`, which keeps the WebSocket, reconnects and resubscribes). Convex runs the
/// query again, and sends the new answer, whenever the account's sync row changes: a push from another Mac rings here
/// within the same second, and an idle Mac costs no function calls.
///
/// A refused token ends it (`onRefused`); another error resubscribes after a backoff (1 s to a minute). The service polls
/// while it isn't connected.
@MainActor
public final class ConvexDoorbell {
  public struct Ring: Sendable, Equatable, Decodable {
    public var epoch: Int
    public var seq: Int

    public init(epoch: Int, seq: Int) {
      self.epoch = epoch
      self.seq = seq
    }

    private enum Keys: String, CodingKey { case epoch, seq }

    /// Convex numbers are doubles (`12` may come as `12.0`).
    public init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: Keys.self)
      epoch = Int(try c.decode(Double.self, forKey: .epoch))
      seq = Int(try c.decode(Double.self, forKey: .seq))
    }
  }

  public let deployment: URL
  public let query: String
  private let token: String
  public var onRing: (@MainActor (Ring) -> Void)?
  /// The token was refused: the doorbell stops (the app checks in, which signs out if it must).
  public var onRefused: (@MainActor () -> Void)?
  /// Connected and answered, or not (the service polls meanwhile).
  public var onConnectedChange: (@MainActor (Bool) -> Void)?

  private var client: ConvexClient?
  private var subscription: AnyCancellable?
  private var socketState: AnyCancellable?
  private var retry: Task<Void, Never>?
  private var attempt = 0
  private var answered = false
  private var socketUp = false
  public private(set) var isConnected = false {
    didSet { if oldValue != isConnected { onConnectedChange?(isConnected) } }
  }

  public init(deployment: URL, query: String, token: String) {
    self.deployment = deployment
    self.query = query
    self.token = token
  }

  public func start() {
    guard client == nil else { return }
    let client = ConvexClient(deploymentUrl: deployment.absoluteString)
    self.client = client
    socketState = client.watchWebSocketState().receive(on: DispatchQueue.main).sink { [weak self] state in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.socketUp = state == .connected
        self.isConnected = self.socketUp && self.answered
      }
    }
    subscribe()
  }

  public func stop() {
    retry?.cancel()
    retry = nil
    subscription?.cancel()
    subscription = nil
    socketState?.cancel()
    socketState = nil
    client = nil
    answered = false
    socketUp = false
    isConnected = false
  }

  private func subscribe() {
    guard let client else { return }
    subscription = client.subscribe(to: query, with: ["token": token], yielding: Ring.self)
      .receive(on: DispatchQueue.main)
      .sink(receiveCompletion: { [weak self] completion in
        MainActor.assumeIsolated {
          guard let self, case .failure(let error) = completion else { return }
          self.failed(error)
        }
      }, receiveValue: { [weak self] ring in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.attempt = 0
          self.answered = true
          self.isConnected = self.socketUp
          self.onRing?(ring)
        }
      })
  }

  private func failed(_ error: ClientError) {
    answered = false
    isConnected = false
    subscription = nil
    if Self.isRefusal(error) {
      stop()
      onRefused?()
      return
    }
    attempt += 1
    let delay = Self.backoff(attempt: attempt)
    retry = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      self?.subscribe()
    }
  }

  /// The query's `requireSession` refused the token (`lib/errors.ts`: a 401 or 403 in the error).
  nonisolated static func isRefusal(_ error: ClientError) -> Bool {
    let text: String
    switch error {
    case .ConvexError(let data): text = data
    case .ServerError(let msg): text = msg
    case .InternalError: return false
    }
    return text.contains("\"status\":401") || text.contains("\"status\":403") || text.contains("unauthorized")
  }

  /// 1, 2, 4… seconds, up to a minute, with up to a quarter more at random.
  nonisolated static func backoff(attempt: Int) -> Duration {
    let base = min(60.0, pow(2.0, Double(max(0, attempt - 1))))
    return .milliseconds(Int(base * 1000 * Double.random(in: 1...1.25)))
  }
}
