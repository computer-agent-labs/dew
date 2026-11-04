import Foundation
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
    workspace("Shared with me", in: library, id: Workspace.sharedWithMeWorkspaceId)
  }

  @discardableResult
  static func tab(_ url: String, title: String = "", in workspace: Workspace, parent: BrowserTab? = nil) -> BrowserTab {
    let u = URL(string: url)!
    let t = BrowserTab(url: u, title: title.isEmpty ? (u.host() ?? "") : title)
    workspace.addToTabs(t)
    t.parent = parent
    return t
  }
}
