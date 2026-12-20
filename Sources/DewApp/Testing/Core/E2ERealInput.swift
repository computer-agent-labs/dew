#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CoreGraphics
import DewCore

/// The harness's one way to send input through the window server: a `CGEvent` posted at the HID or session level, a
/// warp of the cursor, the cursor tied back to the mouse. That input isn't the test's own: it moves the Mac's one pointer
/// and keyboard state, which a background run shares with whoever else uses the Mac (a person, a foreground run, other
/// background runs). So background mode posts none of it: a call here posts nothing, returns false and is noted, and
/// the runner fails the test it came from ("a test that posts real input needs .foreground", which background mode
/// doesn't run). Every other run posts as asked. `make lint` keeps the window server's posting calls in this file.
///
/// Code with another way to do the same (a click routed to the window the window server names, an accessibility press)
/// asks `canPost` first and takes it in background mode. The one test that must post in background mode, a ⌘ held for
/// the whole Mac (held-input), does so inside `allowingInBackground`, which needs `--e2e-background-real-input`.
enum E2ERealInput {
  /// `--e2e-background-real-input`: lets the held-input suite's background test press ⌘ for the whole Mac. `run-e2e.sh`
  /// passes it itself only in a background run that has the Mac to itself (`DEW_E2E_EXCLUSIVE=1`, a test Mac's exclusive
  /// run) and refuses it otherwise; the test still refuses while any other Dew runs.
  static let backgroundSwitch = TestLaunch.has("e2e-background-real-input")

  private static let lock = NSLock()
  nonisolated(unsafe) private static var optedIn = false
  nonisolated(unsafe) private static var refused: [String] = []

  /// Whether a post now would reach the window server: outside background mode, or inside `allowingInBackground`.
  static var canPost: Bool {
    lock.withLock { !E2EBackground.enabled || optedIn }
  }

  /// Posts `event` to the window server at `tap`. False when there's no event, or in background mode (noted for the
  /// runner).
  @discardableResult
  static func post(_ event: CGEvent?, tap: CGEventTapLocation = .cghidEventTap,
                   file: StaticString = #fileID, line: UInt = #line) -> Bool {
    guard let event else { return false }
    guard allowed("a \(describe(event.type)) event", file, line) else { return false }
    event.post(tap: tap)
    return true
  }

  /// Moves the Mac's cursor to `point` (CG's global space: top-left origin, the main display's) with no event.
  @discardableResult
  static func warp(_ point: CGPoint, file: StaticString = #fileID, line: UInt = #line) -> Bool {
    guard allowed("a cursor warp", file, line) else { return false }
    CGWarpMouseCursorPosition(point)
    return true
  }

  /// Ties the cursor back to the mouse after a warp (the window server holds it still for a moment otherwise).
  @discardableResult
  static func associateMouse(file: StaticString = #fileID, line: UInt = #line) -> Bool {
    guard allowed("the cursor tied back to the mouse", file, line) else { return false }
    CGAssociateMouseAndMouseCursorPosition(1)
    return true
  }

  /// Runs `body` with background mode's refusal lifted: only with `--e2e-background-real-input` (ENV without it).
  @MainActor
  static func allowingInBackground<T>(_ body: @MainActor () async throws -> T) async throws -> T {
    guard backgroundSwitch else {
      throw E2EEnvBlocked(description: "posts real input in background mode: needs --e2e-background-real-input, which a run "
                          + "passes only when it has the Mac to itself")
    }
    lock.withLock { optedIn = true }
    defer { lock.withLock { optedIn = false } }
    return try await body()
  }

  /// What background mode refused since the last call, oldest first ("<what> at <file>:<line>"), and forgets it.
  static func takeRefusals() -> [String] {
    lock.withLock {
      defer { refused = [] }
      return refused
    }
  }

  private static func allowed(_ what: String, _ file: StaticString, _ line: UInt) -> Bool {
    if canPost { return true }
    let note = "\(what) at \(file):\(line)"
    lock.withLock { refused.append(note) }
    e2eLog.notice("⚠︎ background mode: real input not posted: \(note, privacy: .public)")
    return false
  }

  private static func describe(_ type: CGEventType) -> String {
    switch type {
    case .mouseMoved: "mouse move"
    case .leftMouseDown, .rightMouseDown, .otherMouseDown: "mouse down"
    case .leftMouseUp, .rightMouseUp, .otherMouseUp: "mouse up"
    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: "mouse drag"
    case .keyDown: "key down"
    case .keyUp: "key up"
    case .flagsChanged: "modifier key"
    case .scrollWheel: "scroll"
    default: "CGEvent type \(type.rawValue)"
    }
  }
}
