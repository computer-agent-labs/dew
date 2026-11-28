import Foundation
import XCTest
@testable import DewCore

/// Test factories (`UserData.make`, `Workspace.make`,
/// `BrowserTab.make`).
@MainActor
enum Fixture {
  static func library() -> BrowserLibrary { BrowserLibrary() }

  @discardableResult
  static func workspace(_ title: String, in library: BrowserLibrary, id: UUID = UUID()) -> Workspace {
    let ws = Workspace(id: id, title: title)
    library.addToWorkspaces(ws)
    return ws
  }

  @discardableResult
  static func sharedWithMe(in library: BrowserLibrary) -> Workspace {
    workspace(Workspace.sharedWithMeTitle, in: library, id: Workspace.sharedWithMeWorkspaceId)
  }

  @discardableResult
  static func tab(_ url: String, title: String = "", in workspace: Workspace, parent: BrowserTab? = nil) -> BrowserTab {
    let u = URL(string: url)!
    let t = BrowserTab(url: u, title: title.isEmpty ? (u.host() ?? "") : title)
    workspace.addToTabs(t)
    t.parent = parent
    return t
  }

  /// A shelf (or, with `parent`, a folder on one) holding these bookmarks (title, address), in order, after what's there.
  @discardableResult
  static func shelf(_ title: String, _ pages: [(String, String)] = [], parent: String? = nil, source: String? = "chrome",
                    in library: BrowserLibrary) -> ShelfItem {
    let folder = ShelfItem(parentID: parent, sortKey: Double(library.shelfChildren(of: parent).count + 1), kind: .folder, title: title,
                           source: source)
    library.addShelfItems([folder] + pages.enumerated().map { n, page in
      ShelfItem(parentID: folder.id, sortKey: Double(n), kind: .page, title: page.0, url: URL(string: page.1)!, source: source)
    })
    return folder
  }
}

/// What breaks the subpage rule in `workspace`: in each section's list a subpage sits in its own
/// page's run (the sidebar reads families off the order: a subpage shows under the nearest page of its own above it), and
/// its page is a page of its own in this workspace, in its section and folder.
@MainActor
func runBreaks(_ workspace: Workspace) -> [String] {
  func name(_ t: BrowserTab?) -> String { t.map { $0.title ?? "?" } ?? "nothing" }
  var breaks: [String] = []
  for (section, list) in [("Main", workspace.primaryTabs), ("Side", workspace.secondaryTabs)] {
    var root: BrowserTab?
    for tab in list {
      guard let parent = tab.parent else { root = tab; continue }
      if parent !== root { breaks.append("\(section): \(name(tab)), \(name(parent))'s subpage, shows under \(name(root))") }
    }
  }
  for tab in workspace.tabs {
    guard let parent = tab.parent else { continue }
    if parent.workspace !== workspace { breaks.append("\(name(tab))'s page is in another workspace") }
    if parent.parent != nil { breaks.append("\(name(tab)) two levels deep") }
    if parent.displayInSideView != tab.displayInSideView {
      breaks.append("\(name(tab))'s page is in another section")
    }
    if parent.membership != tab.membership { breaks.append("\(name(tab))'s page is in another folder") }
  }
  return breaks
}

/// Fails when `workspace` breaks the subpage rule (`runBreaks`), naming `what` and showing the order (`S:` a side page,
/// `p>c` c a subpage of p).
@MainActor
func assertRuns(_ workspace: Workspace, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
  let breaks = runBreaks(workspace)
  let order = workspace.tabs.map { t in
    (t.displayInSideView ? "S:" : "") + (t.parent.map { "\($0.title ?? "?")>" } ?? "") + (t.title ?? "?")
  }.joined(separator: " ")
  XCTAssertTrue(breaks.isEmpty, "\(what): \(breaks.joined(separator: "; ")) — \(order)", file: file, line: line)
}
