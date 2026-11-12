import AppKit

/// The pointing hand over a view (`dewPointerStyle(.link)`) through a cursor-update tracking area, not a cursor rect:
/// every frame change of a view with cursor rects made the window rebuild them all, and with hundreds of sidebar rows
/// that was one long frame in each slide (the shell-perf runs: about 12 times today's cursor-rect invalidations).
@MainActor
final class TwinPointer: NSResponder {
  private let wants: () -> Bool

  /// Puts the area on `view` (it follows the view's visible rect by itself); `wants` says whether the hand shows now.
  init(on view: NSView, wants: @escaping () -> Bool = { true }) {
    self.wants = wants
    super.init()
    view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInActiveApp, .inVisibleRect], owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func cursorUpdate(with event: NSEvent) {
    (wants() ? NSCursor.pointingHand : NSCursor.arrow).set()
  }
}
