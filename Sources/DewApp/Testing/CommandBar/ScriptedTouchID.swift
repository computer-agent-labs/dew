#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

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
  /// Glyphs touched at a size macOS's own view doesn't run at: its size on screen, then the one macOS draws for its
  /// control size. A real sensor's wait at any other size is canceled at once ("View did layout with invalid
  /// dimensions"), which the stand-in alone would never show. Specs check it's empty.
  private(set) var sizeMismatches: [String] = []
  /// The words each wait was asked with. macOS's own throws on an empty one (`LAContext.evaluatePolicy`), ending Dew:
  /// specs check none is.
  private(set) var reasons: [String] = []

  func authenticate(reason: String) async -> Bool {
    sheetReasons.append(reason)
    return passwordAnswer
  }

  var canUseEmbeddedTouchID: Bool { available }
  /// Background runs: the stand-in answers whether or not Dew is in front.
  var embeddedTouchIDNeedsFront: Bool { false }

  func embeddedTouchID(controlSize: NSControl.ControlSize) -> (any EmbeddedTouchID)? {
    guard available else { return nil }
    let session = Session(size: TouchIDGlyph.size(for: controlSize))
    session.controlSize = controlSize
    session.onEvaluate = { [weak self] in self?.reasons.append($0) }
    current = session
    started += 1
    return session
  }

  /// A finger Touch ID doesn't know, short of giving up: macOS adds its shake to its live view (keyed `shake`), which Dew
  /// swaps for its own (`DewAuthenticationView`); the wait goes on.
  func wrongFinger() {
    let shake = CAKeyframeAnimation(keyPath: "position.x")
    shake.values = [0, 10, -10, 10, 0]
    shake.isAdditive = true
    shake.duration = 0.35
    current?.liveLayer?.add(shake, forKey: DewShake.key)
  }

  /// The card's Touch ID strip in `window` is the single "Use Password" row (Touch ID gave up): no glyph in it at all.
  static func showsPasswordRow(in window: NSWindow?) -> Bool {
    func find(_ view: NSView) -> TouchIDCardPart? {
      if let part = view as? TouchIDCardPart, !part.isHiddenOrHasHiddenAncestor { return part }
      return view.subviews.lazy.compactMap(find).first
    }
    func glyphs(_ view: NSView) -> Int { (view is TouchIDGlyph ? 1 : 0) + view.subviews.map(glyphs).reduce(0, +) }
    guard let part = window?.contentView.flatMap(find) else { return false }
    return part.gaveUp && glyphs(part) == 0
  }

  /// A touch on the waiting glyph: false is Touch ID giving up (too many unknown fingers).
  func touch(recognized: Bool) {
    if let current, let mismatch = current.sizeMismatch() { sizeMismatches.append(mismatch) }
    current?.answer(recognized ? .unlocked : .usePassword)
  }

  /// The size macOS lays out its own Touch ID view at for `controlSize` (an `LAAuthenticationView` made, never asked:
  /// no prompt, no sensor needed).
  static func systemSize(_ controlSize: NSControl.ControlSize) -> CGSize {
    if let size = systemSizes[controlSize] { return size }
    let size = LAAuthenticationView(context: LAContext(), controlSize: controlSize).fittingSize
    systemSizes[controlSize] = size
    return size
  }
  private static var systemSizes: [NSControl.ControlSize: CGSize] = [:]

  @MainActor
  final class Session: EmbeddedTouchID {
    let view: NSView
    private var continuation: CheckedContinuation<EmbeddedTouchIDResult, Never>?
    private var answered: EmbeddedTouchIDResult?
    private(set) var isWaiting = false
    var controlSize: NSControl.ControlSize = .small
    var onEvaluate: ((String) -> Void)?

    /// The live glyph, drawn unlike Dew's resting `touchid` symbol (smaller, bolder), as macOS's own is: a glyph shown
    /// at rest that isn't a copy of the live one looks different here too. E2E has no sensor.
    /// Like macOS's, it starts empty and paints its glyph a moment after the wait starts (`paintDelay`).
    init(size: CGFloat) {
      let image = LiveImage()
      picture = NSImage(systemSymbolName: "touchid", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size * 0.55, weight: .bold).applying(.init(paletteColors: [.systemRed])))
      image.imageScaling = .scaleNone
      image.wantsLayer = true
      self.image = image
      view = TouchIDGlyph(content: image, size: size)
    }
    private let image: NSImageView
    private let picture: NSImage?
    /// The live glyph's own layer, where macOS's view takes its shake.
    var liveLayer: CALayer? { image.layer }
    /// As macOS's view in Dew: its layer swaps macOS's shake for Dew's.
    private final class LiveImage: NSImageView {
      override func makeBackingLayer() -> CALayer { DewAuthenticationView.ShakeSwappingLayer() }
    }
    static let paintDelay: TimeInterval = 0.3

    func evaluate(reason: String) async -> EmbeddedTouchIDResult {
      onEvaluate?(reason)
      if let answered { return answered }
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(Self.paintDelay))
        guard let self else { return }
        self.image.image = self.picture
      }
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

    /// Its glyph's size on screen, where macOS's own view would sit, against the size macOS lays that view out at; nil
    /// when they match (or it isn't on screen to measure).
    func sizeMismatch() -> String? {
      guard view.window != nil else { return nil }
      let shown = view.convert(view.bounds, to: nil).size
      let system = ScriptedTouchIDAuthenticator.systemSize(controlSize)
      guard system.width > 0, system.height > 0 else { return nil }
      guard abs(shown.width - system.width) > 0.5 || abs(shown.height - system.height) > 0.5 else { return nil }
      return "\(shown.width)×\(shown.height) pt on screen, macOS draws \(system.width)×\(system.height)"
    }
  }
}
