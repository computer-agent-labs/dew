import AppKit
import CoreImage
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

/// Touch ID inside Dew's own view, with no macOS sheet: the lock of Settings › Passwords & AutoFill's lists shows the
/// sensor's glyph (`view`) and waits for a touch (`evaluate`). macOS asks through the glyph because the evaluation runs on
/// the context the glyph's `LAAuthenticationView` holds (LocalAuthenticationEmbeddedUI). Each wait is one session: a
/// context can't be evaluated again after a touch, so the lock asks for a new one (`PasswordsAuthenticating
/// .embeddedTouchID()`) each time it arms.
@MainActor
protocol EmbeddedTouchID: AnyObject, Sendable {
  /// What the lock shows while it waits: the system's glyph, live (it shakes on a finger it doesn't know).
  var view: NSView { get }
  /// Waits for a touch until it's recognised, fails or is stopped.
  func evaluate(reason: String) async -> EmbeddedTouchIDResult
  /// Ends the wait (the lock was hidden or left its window): `evaluate` returns `.stopped`.
  func stop()
}

enum EmbeddedTouchIDResult: Equatable {
  /// A finger the Mac knows.
  case unlocked
  /// Touch ID gave up (too many unknown fingers, locked out, or the sensor went away): the account password is the way in.
  case usePassword
  /// Ended without an answer (Dew went to the background, the lock was hidden): the lock waits again when it shows.
  case stopped
}

/// The system's: `LAPolicy.deviceOwnerAuthenticationWithBiometrics` on the context of an `LAAuthenticationView`.
@MainActor
final class SystemEmbeddedTouchID: EmbeddedTouchID {
  /// Only where Touch ID can answer now: a sensor (not a closed lid with no Touch ID keyboard), a finger enrolled, and not
  /// locked out. Elsewhere the lock asks with the system's sheet (`.deviceOwnerAuthentication`).
  static func make() -> SystemEmbeddedTouchID? {
    let context = LAContext()
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
    return SystemEmbeddedTouchID(context: context)
  }

  private let context: LAContext
  let view: NSView

  private init(context: LAContext) {
    self.context = context
    view = TouchIDGlyph(content: LAAuthenticationView(context: context, controlSize: .regular))
  }

  func evaluate(reason: String) async -> EmbeddedTouchIDResult {
    let result: (Bool, LAError.Code?) = await withCheckedContinuation { continuation in
      context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { ok, error in
        continuation.resume(returning: (ok, (error as? LAError)?.code))
      }
    }
    if result.0 { return .unlocked }
    return Self.outcome(of: result.1)
  }

  /// What an error means for the lock. Touch ID's own failures send the person to the password; the rest (Dew went to
  /// the background, the context was invalidated, a cancel) only end this wait.
  nonisolated static func outcome(of code: LAError.Code?) -> EmbeddedTouchIDResult {
    switch code {
    case .authenticationFailed?, .biometryLockout?, .biometryNotAvailable?, .biometryNotEnrolled?, .passcodeNotSet?,
         .biometryDisconnected?, .biometryNotPaired?, .userFallback?:
      return .usePassword
    default:
      return .stopped
    }
  }

  func stop() { context.invalidate() }
}

/// The Touch ID glyph in the lock (50 pt): `content` (the system's live glyph, or E2E's stand-in) drawn in Dew's accent,
/// its shape kept.
@MainActor
final class TouchIDGlyph: NSView {
  static let size: CGFloat = 50
  private let content: NSView

  /// The accent the glyph is drawn in (the lock sets it from the palette).
  var tint: NSColor = .controlAccentColor { didSet { if tint != oldValue { needsLayout = true } } }
  private var shownTint: (NSColor, NSAppearance.Name)?

  init(content: NSView) {
    self.content = content
    super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
    wantsLayer = true
    layerUsesCoreImageFilters = true
    // Design exception R4: the system's Touch ID glyph is round; the clip keeps its view's square edge out (platform
    // owner: LocalAuthenticationEmbeddedUI).
    layer?.cornerRadius = Self.size / 2
    layer?.masksToBounds = true
    addSubview(content)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel("Touch ID")
    ViewAnchors.tag(self, "passwords.lock.touchID")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    content.frame = bounds
    let appearance = effectiveAppearance
    guard shownTint?.0 != tint || shownTint?.1 != appearance.name else { return }
    shownTint = (tint, appearance.name)
    // Every drawn pixel becomes the accent at its own coverage: the glyph's shape in Dew's colour.
    // Core Image works in linear light: the bias is the accent's linear sRGB (an sRGB value there came out pale).
    var rgb = (r: CGFloat(0), g: CGFloat(0), b: CGFloat(0))
    appearance.performAsCurrentDrawingAppearance {
      let c = tint.usingColorSpace(.extendedSRGB) ?? .black
      // Extended: a P3 accent can fall outside sRGB (below 0), which Core Image's extended working space keeps.
      func linear(_ v: CGFloat) -> CGFloat {
        let a = abs(v)
        return (a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)) * (v < 0 ? -1 : 1)
      }
      rgb = (linear(c.redComponent), linear(c.greenComponent), linear(c.blueComponent))
    }
    let filter = CIFilter(name: "CIColorMatrix")
    filter?.setDefaults()
    filter?.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputRVector")
    filter?.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputGVector")
    filter?.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBVector")
    filter?.setValue(CIVector(x: rgb.r, y: rgb.g, z: rgb.b, w: 0), forKey: "inputBiasVector")
    contentFilters = filter.map { [$0] } ?? []
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
