import Foundation

/// What the sidebar's bottom bar shows between its two corners: every workspace in the person's order while they all fit,
/// else the current one with those around it (`WorkspaceRing.bar`), then the person's own buttons, everything one even step
/// apart from corner to corner, but two workspaces alone, which stand together in the middle (`lefts`). As the sidebar
/// narrows the workspaces leave one at a time, before the icons get close (`roomyStep`), the farthest from the current one
/// first and never the current one; then the person's buttons fold into the "…", the last first, only when the icons would
/// touch (`leastStep`).
public struct WorkspaceBarPlan: Equatable, Sendable {
  /// From one icon's middle to the next, at least, while a workspace beside the current one shows: half a 28 pt tile clear
  /// between two. Five fit at the default sidebar width, the current one and one more at the narrowest.
  public static let roomyStep: CGFloat = 42
  /// The least for the person's own buttons, which they chose to keep there: the current one's 28 pt tile clear of the
  /// icons beside it.
  public static let leastStep: CGFloat = 30

  /// The workspaces shown, each as its steps from the current one, left to right.
  public var workspaces: [Int]
  /// How many of the person's buttons show, from the first.
  public var own: Int
  /// The rest are in the "…", after them.
  public var folds: Bool

  /// Everything in the bar, the "…" too.
  public var count: Int { workspaces.count + own + (folds ? 1 : 0) }

  /// - Parameters:
  ///   - offsets: the workspaces around the current one (0 is the current), in the order they stand in while all of them
  ///     fit. Once one leaves, the rest stand by their steps: the one before the current on its left, the next on its right.
  ///   - width: from the left corner's outer edge to the right one's, each `corner` wide.
  public init(offsets: [Int], own: Int, width: CGFloat, corner: CGFloat) {
    let roomy = Self.places(width: width, corner: corner, step: Self.roomyStep)
    let places = Self.places(width: width, corner: corner, step: Self.leastStep)
    var shown = offsets.sorted()
    // The one behind goes before the one ahead, as far away.
    while shown.count + own > roomy, shown.count > 1,
          let far = shown.filter({ $0 != 0 }).max(by: { (abs($0), $0 < 0 ? 1 : 0) < (abs($1), $1 < 0 ? 1 : 0) }) {
      shown.removeAll { $0 == far }
    }
    workspaces = shown.count == offsets.count ? offsets : shown
    folds = shown.count + own > places
    self.own = folds ? max(0, places - shown.count - 1) : own
  }

  /// Whether `own` of the person's own fit with their spaces counted: the spaces go before a workspace would, and with only
  /// the current one, before the buttons fold.
  public static func spacesFit(offsets: [Int], own: Int, width: CGFloat, corner: CGFloat) -> Bool {
    offsets.count + own <= places(width: width, corner: corner, step: offsets.count > 1 ? roomyStep : leastStep)
  }

  /// Each icon's left edge from the left corner's, left to right: one even step from corner to corner. Two workspaces and
  /// nothing else are a pair in the middle instead, as close as four would be and never under `roomyStep` while there's room.
  public static func lefts(workspaces: Int, others: Int = 0, width: CGFloat, corner: CGFloat) -> [CGFloat] {
    let count = workspaces + others, span = width - corner
    var step = span / CGFloat(count + 1)
    if workspaces == 2, others == 0 { step = min(step, max(span / 5, roomyStep)) }
    let first = (span - step * CGFloat(count - 1)) / 2
    return (0..<count).map { first + CGFloat($0) * step }
  }

  /// How many icons fit between the corners `step` apart.
  private static func places(width: CGFloat, corner: CGFloat, step: CGFloat) -> Int {
    max(1, Int((width - corner) / step) - 1)
  }
}
