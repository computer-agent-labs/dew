#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// E2E's Touch ID: the glyph is the `touchid` symbol (no sensor on a test Mac), and the test answers each wait itself
/// (`touch`), or sees it stopped. `available` false stands in for a Mac without Touch ID.
@MainActor
final class ScriptedTouchIDAuthenticator: PasswordsAuthenticating {
  var available = true
  /// The sheet's answer (the password way in).
  var passwordAnswer = true
  private(set) var sheetReasons: [String] = []
  /// Waits started, and the one waiting now.
  private(set) var started = 0
  private(set) var current: Session?

  func authenticate(reason: String) async -> Bool {
    sheetReasons.append(reason)
    return passwordAnswer
  }

  var canUseEmbeddedTouchID: Bool { available }
  /// Background runs: the stand-in answers whether or not Dew is in front.
  var embeddedTouchIDNeedsFront: Bool { false }

  func embeddedTouchID() -> (any EmbeddedTouchID)? {
    guard available else { return nil }
    let session = Session()
    current = session
    started += 1
    return session
  }

  /// A touch on the waiting glyph: false is Touch ID giving up (too many unknown fingers).
  func touch(recognised: Bool) {
    current?.answer(recognised ? .unlocked : .usePassword)
  }

  @MainActor
  final class Session: EmbeddedTouchID {
    let view: NSView
    private var continuation: CheckedContinuation<EmbeddedTouchIDResult, Never>?
    private var answered: EmbeddedTouchIDResult?
    private(set) var isWaiting = false

    init() {
      let stand = NSImageView()
      stand.image = NSImage(systemSymbolName: "touchid", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 40, weight: .regular))
      stand.imageScaling = .scaleProportionallyUpOrDown
      view = TouchIDGlyph(content: stand)
    }

    func evaluate(reason: String) async -> EmbeddedTouchIDResult {
      if let answered { return answered }
      isWaiting = true
      let result = await withCheckedContinuation { continuation = $0 }
      isWaiting = false
      return result
    }

    func answer(_ result: EmbeddedTouchIDResult) {
      guard answered == nil else { return }
      answered = result
      continuation?.resume(returning: result)
      continuation = nil
    }

    func stop() { answer(.stopped) }
  }
}
