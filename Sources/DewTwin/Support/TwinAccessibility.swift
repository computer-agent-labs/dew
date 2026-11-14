import AppKit

/// What SwiftUI leaves out of the accessibility tree that an AppKit view keeps: a control that isn't drawn. SwiftUI
/// drops a view at opacity 0 (the page rows' hover buttons, a faded-out top bar button); AppKit only drops hidden ones,
/// so the twin's tree had 594 nodes against today's 216 (accessibility dumps, 14 Nov).
@MainActor
enum TwinAccessibility {
  /// Drawn: not hidden (with its ancestors), and neither it nor its layer faded out.
  static func isDrawn(_ view: NSView) -> Bool {
    !view.isHiddenOrHasHiddenAncestor && view.alphaValue > 0.01 && (view.layer?.opacity ?? 1) > 0.01
  }
}
