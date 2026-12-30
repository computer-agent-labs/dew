import CoreGraphics

/// Where a window goes: one saved at the last quit (`MainWindowController.restoreFrame`), and one a page is dragged out into.
public enum WindowPlacement {
  /// `saved` fitted into the display it is mostly on: the visible frame it overlaps most (not merely the first it
  /// touches, which moved a window left on a second display with a sliver on the first onto the first); none (that
  /// display is gone) → `fallback`, the main display's. At least `minSize`, at most the display's size, inside it.
  public static func restoredFrame(_ saved: CGRect, displays: [CGRect], fallback: CGRect?, minSize: CGSize) -> CGRect {
    var frame = saved
    guard let visible = display(for: saved, among: displays) ?? fallback else { return frame }
    frame.size.width = min(max(frame.width, minSize.width), visible.width)
    frame.size.height = min(max(frame.height, minSize.height), visible.height)
    frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
    frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
    return frame
  }

  /// How far under a dropped page's window's top edge the pointer is: on its title bar, where it can be dragged on.
  static let dropBelowTop: CGFloat = 14

  /// A window of `size` for a page let go at `point`: hanging down from it as the drag's card does, its title bar under
  /// the pointer (`dropBelowTop`) and centered on it across, then moved only as far as it takes to be whole inside
  /// `visible` (that display's usable area), and no bigger than it.
  /// - Parameters:
  ///   - index: its place among pages let go together: each a step (+20, −44) down from the one before, as mini-windows
  ///     cascade.
  ///   - count: how many were let go together: the first is moved in far enough for the last to fit too, so each title
  ///     bar shows wherever they're let go. The steps get smaller only when the display has no room for all of them.
  public static func droppedFrame(size: CGSize, at point: CGPoint, in visible: CGRect, index: Int = 0, of count: Int = 1) -> CGRect {
    let size = CGSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
    let steps = CGFloat(max(count - 1, 1))
    let across = min(20, (visible.width - size.width) / steps), down = min(44, (visible.height - size.height) / steps)
    let last = CGFloat(count - 1)
    let x = min(max((point.x - size.width / 2).rounded(), visible.minX), visible.maxX - size.width - (across * last).rounded())
    let y = min(max((point.y + dropBelowTop - size.height).rounded(), visible.minY + (down * last).rounded()), visible.maxY - size.height)
    return CGRect(origin: CGPoint(x: x + (across * CGFloat(index)).rounded(), y: y - (down * CGFloat(index)).rounded()), size: size)
  }

  /// The display `frame` overlaps most (by area), nil when it overlaps none.
  public static func display(for frame: CGRect, among displays: [CGRect]) -> CGRect? {
    var best: (frame: CGRect, area: CGFloat)?
    for display in displays {
      let overlap = display.intersection(frame)
      guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
      let area = overlap.width * overlap.height
      if area > (best?.area ?? 0) { best = (display, area) }
    }
    return best?.frame
  }

  /// Whether `MainWindowController.restoreFrame`'s `alreadySized` branch should still apply `expected` to `current`.
  /// Freshly created windows (`earlyShown == nil`) correct any difference from `expected`. Adopted early splash windows
  /// (`earlyShown != nil`) only do so while untouched (`!earlyAdjusted && current == earlyShown`), preserving any move
  /// or resize — including a move away and back — made after the early window appeared.
  public static func shouldApplyExpectedFrame(current: CGRect, expected: CGRect, earlyShown: CGRect?,
                                              earlyAdjusted: Bool = false) -> Bool {
    guard current != expected else { return false }
    if earlyAdjusted { return false }
    if let earlyShown { return current == earlyShown }
    return true
  }
}
