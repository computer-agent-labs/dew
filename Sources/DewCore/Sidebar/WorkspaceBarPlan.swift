import Foundation

/// What the sidebar's bottom bar shows between its two corners: the current workspace with those around it
/// (`WorkspaceRing.around`), then the person's own buttons, everything one even step apart from corner to corner. As the
/// sidebar narrows the workspaces leave one at a time, the farthest from the current one first and never the current one;
/// then the person's buttons fold into the "…", the last first.
public struct WorkspaceBarPlan: Equatable, Sendable {
  /// From one icon's middle to the next, at least: the current one's 28 pt tile clear of the icons beside it.
  public static let leastStep: CGFloat = 30

  /// The workspaces shown, by how many steps from the current one, left to right.
  public var workspaces: [Int]
  /// How many of the person's buttons show, from the first.
  public var own: Int
  /// The rest are in the "…", after them.
  public var folds: Bool

  /// Everything in the bar, the "…" too.
  public var count: Int { workspaces.count + own + (folds ? 1 : 0) }

  /// - Parameters:
  ///   - offsets: the workspaces around the current one (0 is the current).
  ///   - width: from the left corner's outer edge to the right one's, each `corner` wide.
  public init(offsets: [Int], own: Int, width: CGFloat, corner: CGFloat) {
    let places = Self.places(width: width, corner: corner)
    var shown = offsets.sorted()
    // The one behind goes before the one ahead, as far away.
    while shown.count + own > places, shown.count > 1,
          let far = shown.filter({ $0 != 0 }).max(by: { (abs($0), $0 < 0 ? 1 : 0) < (abs($1), $1 < 0 ? 1 : 0) }) {
      shown.removeAll { $0 == far }
    }
    workspaces = shown
    folds = shown.count + own > places
    self.own = folds ? max(0, places - shown.count - 1) : own
  }

  /// How many icons fit between the corners `leastStep` apart.
  public static func places(width: CGFloat, corner: CGFloat) -> Int {
    max(1, Int((width - corner) / leastStep) - 1)
  }
}
