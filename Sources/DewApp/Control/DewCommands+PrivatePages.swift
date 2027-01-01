import AppKit
import DewCore

/// Private (incognito) pages are the person's alone: no `dew` command reads one, whoever runs it. A command on a private
/// page is refused (`refusePrivatePage`, through `tab`), a window showing one has no screenshot, `dew project` leaves
/// them out, and `dew tabs`, `dew status`, `dew ui state`, `dew windows` and `dew workspaces` count private pages and
/// workspaces without naming them. Commands
/// run in-process (the app's own) aren't held to it. A command that picks on a page meets it through `tab`; one that
/// would drive a whole workspace refuses a private one itself (`privateWorkspaceRefusal`).
extension DewCommands {
  /// What a command on a private page answers.
  static let privatePageRefusal = "That page is private (incognito)"
  /// What a command that would drive a whole private workspace answers.
  static let privateWorkspaceRefusal = "That workspace is private (incognito)"
  /// What stands for a private page's title, and a private workspace's name, where they're counted.
  static let privatePageName = "private page"
  static let privateWorkspaceName = "private workspace"
  /// What stands for another agent's page's title.
  static let anotherPageName = "another agent's page"

  /// A command from outside the app: a socket's caller, or an agent's tool.
  static var holdsPrivatePages: Bool { caller != nil || forAgentTool }
  /// The same but for Dew Agent's own step: a private workspace has no name or id for it, and can't be changed by it.
  static var holdsPrivateWorkspaces: Bool { holdsPrivatePages && !isDewAgentCall }

  /// Whether `summary`'s page is private: in a private workspace or off the record, or a favorite shown in one
  /// (`TabRuntime.dewAgentIsOff`).
  static func isPrivatePage(_ summary: TabSummary, app: AppState) -> Bool {
    summary.isPrivate || (app.findTab(summary.id).map { app.runtime.dewAgentIsOff(on: $0) } ?? false)
  }

  /// Whether page `id` is another agent's to this caller (a session's, a Dew Agent chat's), so it reads neither its title,
  /// its address nor its id, open in Main or not.
  func isAnotherAgentsPage(_ id: UUID, app: AppState) -> Bool {
    guard let tab = app.findTab(id), tab.workspace?.isAgents == true else { return false }
    if (try? refuseOtherThreadsPage(id)) == nil { return true }
    // Dew Agent (which `refuseOtherThreadsPage` leaves to its own checks): only its chat's thread's.
    return Self.isDewAgentCall && Self.threadPages?.chatThread.map({ app.library.agentThread(owning: tab)?.id == $0 }) != true
  }

  /// What stands for the title of a page this caller may only count, nil for one it may read.
  func hiddenPageName(_ summary: TabSummary, app: AppState) -> String? {
    if Self.holdsPrivatePages, Self.isPrivatePage(summary, app: app) { return Self.privatePageName }
    return isAnotherAgentsPage(summary.id, app: app) ? Self.anotherPageName : nil
  }

  /// Refuses a private page to a command from outside the app.
  func refusePrivatePage(_ summary: TabSummary) throws {
    guard Self.holdsPrivatePages else { return }
    let app = try app
    guard Self.isPrivatePage(summary, app: app) else { return }
    throw Failure(Self.privatePageRefusal, code: 3)
  }

  /// Refuses a picture of `state`'s window while it shows a private page or a private workspace.
  func refusePrivateWindow(_ state: AppState) throws {
    guard Self.holdsPrivatePages else { return }
    let showsPrivate = state.currentWorkspace?.isPrivate == true || state.windowVisibleTabs.contains { state.runtime.dewAgentIsOff(on: $0) }
    if showsPrivate { throw Failure(Self.privatePageRefusal, code: 3) }
  }

  /// A private page's `dew tabs` row, or that of another agent's page open in a workspace: its number alone, counted,
  /// never its title, address or id.
  static func privateTabRow(number: Int?, anotherAgents: Bool = false) -> (row: [String], data: [String: Any]) {
    var data: [String: Any] = [anotherAgents ? "anotherAgent" : "private": true]
    if let number { data["number"] = number }
    return ([number.map(String.init) ?? "", "", anotherAgents ? anotherPageName : privatePageName, "", ""], data)
  }

  /// A workspace's name as a command from outside the app may read it: a private one's is left out.
  static func shownWorkspaceName(_ workspace: Workspace?) -> String? {
    guard let workspace else { return nil }
    return holdsPrivatePages && workspace.isPrivate ? privateWorkspaceName : workspace.displayTitle
  }
}
