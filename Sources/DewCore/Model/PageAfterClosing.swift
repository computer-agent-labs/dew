import Foundation

/// Settings › Pages & Links › "When closing a page": what its pane shows once the page on screen is marked as done,
/// either the page next to it in the list (default: `.nextInList`), or the page that was on screen before it
/// (`.lastVisited`).
public enum PageAfterClosing: String, Sendable, CaseIterable, Codable {
  case nextInList = "next-in-list"
  case lastVisited = "last-visited"

  /// As Settings' menu lists it.
  public var title: String {
    switch self {
    case .nextInList: "Next in the list"
    case .lastVisited: "Last visited page"
    }
  }
}
