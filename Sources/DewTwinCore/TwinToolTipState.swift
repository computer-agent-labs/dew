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

  /// `DewToolTipModifier.shouldShow`.
  public func shouldShow(rows: [DewToolTip], hidden: Bool, showWhen: Bool? = nil) -> Bool {
    (showWhen ?? session.hovering) && session.ready && !session.expired && !rows.isEmpty && !hidden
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

  /// Gone with no hover change (hidden, its window moved it from under the pointer).
  public func dismiss() { DewToolTipCenter.shared.dismiss(session) }

  /// The control is gone.
  public func end() { session.end() }

  // The centre's bubble handling.
  public static func fadeOut(_ window: NSWindow) { DewToolTipCenter.shared.fadeOut(window) }
  public static func flushFading() { DewToolTipCenter.shared.flushFading() }
  public static func gate(_ window: NSWindow, _ layer: DewToolTipLayer) -> Bool { DewToolTipCenter.shared.gate(window, layer) }
}
