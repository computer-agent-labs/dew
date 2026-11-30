import Foundation

/// Where the sidebar sits in every window (Settings › General › Look "Sidebar", `dew settings sidebar-position`).
/// One app-wide choice, this Mac's only (not synced): each window keeps its own
/// sidebar width, shown or hidden and docked or floating (`LayoutState`). Left is the sidebar as it always was; right
/// mirrors it, the workspace tiles on the window's outer edge.
public enum SidebarPlacement: String, Sendable, CaseIterable, Codable {
  case left, right

  /// What Settings and the command bar call it.
  public var title: String {
    switch self {
    case .left: return "Left"
    case .right: return "Right"
    }
  }

  /// The sidebar's column is on the window's right edge.
  public var isRight: Bool { self == .right }
}
