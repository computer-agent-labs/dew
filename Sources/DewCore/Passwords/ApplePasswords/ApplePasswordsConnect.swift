import Foundation
import Observation

/// Connecting Apple Passwords, once per Mac: Dew asks Apple's Passwords helper for a code (macOS shows it in its own
/// panel), the person types it in Dew's dialog, and Dew checks it. The dialog shows `step`; nothing changes until the
/// code checks out, so Cancel leaves the person's choice as it was.
@MainActor @Observable
public final class ApplePasswordsConnect {
  public enum Step: Equatable, Sendable {
    /// Asking the helper for a code (macOS's panel isn't up yet).
    case asking
    /// macOS shows the code: Dew waits for the person to type it.
    case enterCode
    case checking
    /// The code typed didn't match. The helper's code is used up, so macOS shows a new one: type that.
    case wrongCode
    /// The helper is missing, quit or didn't answer: Try again asks for a code anew.
    case notAnswering
    case connected
    case cancelled
  }

  public private(set) var step: Step = .asking
  private let store: ApplePasswordsStore
  /// The person's code is checked only once a request for it has been answered, and one check at a time.
  private var work: Task<Void, Never>?

  public init(store: ApplePasswordsStore) {
    self.store = store
  }

  /// E2E: pairing with a stand-in for Apple's helper, which has no SRP of its own: the code request, and the session a
  /// code gives (throwing `ApplePasswordsClient.Failure.wrongCode` for a wrong one).
  public struct Pairing: Sendable {
    public var requestCode: @Sendable () async throws -> Void
    public var verify: @Sendable (String) async throws -> ApplePasswordsSession
    public init(requestCode: @escaping @Sendable () async throws -> Void,
                verify: @escaping @Sendable (String) async throws -> ApplePasswordsSession) {
      self.requestCode = requestCode
      self.verify = verify
    }
  }
  public static var e2ePairing: Pairing?

  /// Asks for a code (also Try again after `notAnswering`).
  public func start() {
    guard step != .connected, step != .cancelled else { return }
    step = .asking
    let pairing = Self.e2ePairing
    run { [store] in
      if let pairing { try await pairing.requestCode() } else { try await store.client.requestCode() }
      return .enterCode
    }
  }

  /// Checks a 6-digit code. Anything else isn't sent.
  public func submit(_ code: String) {
    guard step == .enterCode || step == .wrongCode, code.count == 6, code.allSatisfy(\.isASCIIDigit) else { return }
    step = .checking
    let pairing = Self.e2ePairing
    run { [store] in
      do {
        let session = if let pairing { try await pairing.verify(code) } else { try await store.client.verify(code: code) }
        await store.connected(session)
        return .connected
      } catch ApplePasswordsClient.Failure.wrongCode {
        // A new code for the next try: macOS replaces its panel's.
        if let pairing { try await pairing.requestCode() } else { try await store.client.requestCode() }
        return .wrongCode
      }
    }
  }

  public func cancel() {
    work?.cancel()
    work = nil
    if step != .connected { step = .cancelled }
  }

  /// Waits for the step under way (tests).
  public func settle() async { await work?.value }

  private func run(_ body: @escaping @Sendable () async throws -> Step) {
    work?.cancel()
    work = Task { @MainActor [weak self] in
      let next: Step
      do { next = try await body() } catch { next = .notAnswering }
      guard let self, !Task.isCancelled, self.step != .cancelled else { return }
      self.step = next
    }
  }
}

private extension Character {
  var isASCIIDigit: Bool { isASCII && isNumber }
}
