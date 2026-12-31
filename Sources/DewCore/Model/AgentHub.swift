import Foundation

/// Dew's own store of agents' chats and pages (`Workspace.isAgents`): never a workspace in the sidebar. A chat is reached
/// from Ask Dew and from its row in a workspace (`BrowserActions.openChatInMain`), its pages from the chat.
@MainActor
public enum AgentHub {
  /// An agent's page's size while nobody is looking at it, always the same: a desktop layout for the agent whatever
  /// window is open or how the page
  /// was last shown (`TabRuntime.syncDetachedSize`, `AppServices.preferredBrowserSize`).
  public static let hiddenPageSize = CGSize(width: 1280, height: 800)

  /// `tab` is a web page in the hub (an agent's: Dew Agent's or an outside agent's), not a chat or another of Dew's pages.
  public static func isAgentPage(_ tab: BrowserTab) -> Bool {
    tab.workspace?.isAgents == true && !tab.isNativePage
  }

  /// Archived chats keep their tabs and folders for restore. Index them once per list, so checking every
  /// page (including subpages and Side) doesn't walk the thread history for each one.
  @MainActor
  struct Archive {
    private var chats: Set<UUID> = []
    private(set) var folders: Set<UUID> = []

    init(in workspace: Workspace) {
      guard workspace.isAgents, let library = workspace.library else { return }
      for thread in library.agentThreads where thread.archivedAt != nil {
        if let chat = thread.tabID { chats.insert(chat) }
        if let folder = thread.folderID { folders.insert(folder) }
      }
    }

    func contains(_ page: BrowserTab) -> Bool {
      guard !chats.isEmpty || !folders.isEmpty else { return false }
      let root = page.parent ?? page
      return chats.contains(root.id) || root.folderID.map(folders.contains) == true
    }
  }

  /// An outside agent's run Dew found no conversation of the agent's for (yet), on this Mac: Activity, not a chat
  /// (`BrowserLibrary.agentThreadIsActivity` says which). Dew Agent's chats never are.
  public static func isActivity(_ thread: AgentThread, library: BrowserLibrary?) -> Bool {
    thread.kind == .outside && !thread.isRemote && library?.agentThreadIsActivity?(thread) == true
  }

  /// An Activity entry's name, when nobody named its thread: its agent's first note (`dew say`, its task),
  /// else the line Dew wrote for it from its pages (its words, `titleSource .dewAgent`), else its pages' titles. Nil for a
  /// chat, or one its agent or the person named.
  public static func activityName(_ thread: AgentThread, library: BrowserLibrary) -> String? {
    let words = thread.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard words.isEmpty || thread.titleSource == .dewAgent, isActivity(thread, library: library) else { return nil }
    let note = library.agentThreadEvents(thread.id).first { $0.kind == .say && $0.author == .agent }
    if let line = note.flatMap({ AgentThread.provisionalTitle($0.text) }) { return line }
    if !words.isEmpty { return words }
    let hub = library.workspaces.first(where: \.isAgents)
    let titles = (hub?.tabs ?? []).compactMap { page -> String? in
      guard page.id != thread.tabID, library.agentThread(owning: page)?.id == thread.id else { return nil }
      let title = page.drawnRowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
      return title.isEmpty ? nil : title
    }
    return titles.isEmpty ? nil : titles.joined(separator: ", ")
  }

  /// `thread` is an empty chat to use again for a new one (`AgentThread.isUnstartedHubChat`): nothing live in it either
  /// (words, a setup run in it: `BrowserLibrary.agentThreadIsLive`), no page opened under it, and no turns kept for it
  /// elsewhere (`DewCoreExtras.chatKeepsTurns`).
  public static func isNewChat(_ thread: AgentThread, in workspace: Workspace) -> Bool {
    guard thread.isUnstartedHubChat, workspace.library?.agentThreadIsLive?(thread.id) != true else { return false }
    if let chat = thread.tabID, workspace.tabs.contains(where: { $0.parent?.id == chat }) { return false }
    return DewExtras.core?.chatKeepsTurns(thread.id) != true
  }

  /// A chat's row's name: the chat's name without "<Agent> · " for every agent, Dew Agent too; an untitled session keeps
  /// its agent's name, and a Dew Agent chat not asked anything yet is "New chat". Its icon says which agent it is.
  public static func rowTitle(_ name: String, agentName: String) -> String {
    if name == agentName, agentName == "Dew Agent" { return "New chat" }
    let prefix = "\(agentName) · "
    guard name.hasPrefix(prefix), name.count > prefix.count else { return name }
    return String(name.dropFirst(prefix.count))
  }
}
