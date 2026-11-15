import AppKit

/// One control's tooltip state for the AppKit twin's tooltips: today's `DewToolTipSession` and
/// `DewToolTipCenter` (timing, warm windows, dismissal on clicks, keys, scrolls and window moves), behind a public face
/// for the app module. The twin draws the bubble (`TwinToolTip`); everything about when it shows is today's.
@MainActor
public final class TwinToolTipState {
  private let session = DewToolTipSession()

  public init() {}

  /// The pointer came over the control or left it (`DewToolTipModifier.hoverChanged`).
  public func hover(_ inside: Bool, kind: DewToolTipKind, layer: DewToolTipLayer, inLane: Bool, hidden: Bool) {
    session.kind = kind
    session.layer = layer
    session.inLane = inLane
    session.hover(inside && !hidden)
  }

  // Observable: reading these in a `TwinObservation` follows them.
  public var hovering: Bool { session.hovering }
  public var ready: Bool { session.ready }
  public var expired: Bool { session.expired }
  public var instant: Bool { session.instant }
  public var retries: Int { session.retries }

  /// `DewToolTipModifier.shouldShow`: `rowHovered` false (the list row it's in has lost the list's hover) keeps it down.
  public func shouldShow(rows: [DewToolTip], hidden: Bool, showWhen: Bool? = nil, rowHovered: Bool? = nil) -> Bool {
    (showWhen ?? session.hovering) && session.ready && !session.expired && !rows.isEmpty && !hidden && rowHovered != false
  }

  public var presented: Bool {
    get { session.presented }
    set { session.presented = newValue }
  }

  public var closeNow: (() -> Void)? {
    get { session.closeNow }
    set { session.closeNow = newValue }
  }

  public var leftPointer: ((ObjectIdentifier) -> Bool)? {
    get { session.leftPointer }
    set { session.leftPointer = newValue }
  }

  /// The pointer is on the control itself (`DewToolTipAnchor.Coordinator.pointerIsOnAnchor`): which of two bubbles stays.
  public var pointerIsOver: (() -> Bool)? {
    get { session.pointerIsOver }
    set { session.pointerIsOver = newValue }
  }

  /// One bubble at a time (`DewToolTipCenter.mayPresent`): this one is about to show while another is up. False: the
  /// other's control has the pointer and this one's doesn't, so this one doesn't show; true: the others go.
  public func mayPresent() -> Bool { DewToolTipCenter.shared.mayPresent(session) }

  /// Gone with no hover change (hidden, its window moved it from under the pointer).
  public func dismiss() { DewToolTipCenter.shared.dismiss(session) }

  /// The control is gone.
  public func end() { session.end() }

  /// Why the last tooltip refused to show or went (`DewToolTipCenter.lastRefusal`, which the E2E tests print).
  public static func refuse(_ why: String) { DewToolTipCenter.shared.lastRefusal = why }

  /// Hidden-desktop test runs (`--e2e-background`): other windows aren't asked what's over a control (`DewToolTipAnchor`).
  public static var hiddenDesktopTest: Bool { DewToolTipCenter.hiddenDesktopTest }

  // The centre's bubble handling.
  public static func fadeOut(_ window: NSWindow) { DewToolTipCenter.shared.fadeOut(window) }
  public static func flushFading() { DewToolTipCenter.shared.flushFading() }
  public static func gate(_ window: NSWindow, _ layer: DewToolTipLayer) -> Bool { DewToolTipCenter.shared.gate(window, layer) }
}
