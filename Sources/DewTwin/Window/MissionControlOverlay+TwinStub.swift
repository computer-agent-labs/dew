import AppKit
import DewCore

// The Mission Control overlay's view in the twin until it's drawn in AppKit: what MissionControlOverlays
// (MissionControlOverlay.swift) puts on a window, showing nothing; it keeps its lines (E2E) and goes when asked.

/// The overlay over a window's content, empty for now.
final class MissionControlOverlayView: NSView {
  init(info: MissionControlOverlayInfo, lines: MissionControlOverlayLines, cornerRadius: CGFloat) {
    self.lines = lines
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// What it says now (E2E).
  private(set) var lines: MissionControlOverlayLines

  func update(info: MissionControlOverlayInfo, lines: MissionControlOverlayLines) { self.lines = lines }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func fadeIn() {}

  func fadeOutAndRemove(animated: Bool) { removeFromSuperview() }
}
