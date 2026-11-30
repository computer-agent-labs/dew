import Foundation

/// The Agents workspace's sidebar (the hub): a projection of its threads
/// inside the tab list's rows, in place of Main and Side. Ordinary workspaces' rows don't change.
///
/// Top to bottom: Agents at work (the live wall); New chat (lit while its chat, not asked anything yet, is in the middle:
/// `AgentHub.showsNewChat`; that chat has no row of its own until its first question); Chats (threads not running: done, idle, waiting on the person, newest first); Working
/// (running now); Archived, folded at the very bottom with its count. A thread with pages of its own (`AgentThread.folderID`)
/// is its folder's row with its chat's tab first on the card, then its pages; one without is its chat's row. The
/// sections follow the threads' states and times, never where a page was dropped.
extension SidebarRowsBuilder {
  /// The hub's threads by section, newest first, and its pages that are no thread's.
  static func hubBase(for workspace: Workspace) -> HubBase {
    var hub = HubBase()
    hub.archivedOpen = workspace.liveState.archivedThreadsOpen
    let shown = AgentHub.threads(in: workspace)
    // New chat's own chat has no row until its first question; its tab isn't a loose page either.
    let listed = shown.filter { !AgentHub.isNewChat($0, in: workspace) }
    hub.chats = listed.filter { $0.hubSection == .chats }
    hub.working = listed.filter { $0.hubSection == .working }
    // The latest archived first, whatever happened in them before.
    hub.archived = shown.filter { $0.hubSection == .archived }.sorted {
      ($0.archivedAt ?? .distantPast, $0.latestAt, $0.id.uuidString) > ($1.archivedAt ?? .distantPast, $1.latestAt, $1.id.uuidString)
    }
    hub.loose = AgentHub.loosePages(in: workspace, threads: shown)
    return hub
  }

  /// The hub's rows (`HubBase`), with the drag projection applied inside a thread's folder: a page moves only among its
  /// thread's pages (`AgentHub.accepts`).
  static func hubRows(_ hub: HubBase, in workspace: Workspace, drag: TabDragSession?) -> [SidebarRow] {
    // Agents at work first, then New chat.
    var rows: [SidebarRow] = [.init(kind: .liveWall), .init(kind: .newChat)]
    func add(_ thread: AgentThread) {
      guard let tab = thread.tabID.flatMap({ id in workspace.tabs.first { $0.id == id } }) else { return }
      guard let folder = thread.folderID.flatMap(workspace.folder(withID:)) else {
        rows.append(.init(kind: .tab(tab, section: .main)))
        return
      }
      rows.append(.init(kind: .folder(folder)))
      let pages = projected(AgentHub.pages(of: folder, chat: tab, in: workspace), .main, drag: drag)
      // A closed folder shows only its page shown in a pane, peeking out (as Main's folders do).
      let card = folder.isCollapsed ? pages.filter { $0 === workspace.primaryTab || $0 === workspace.secondaryTab } : pages
      for (i, page) in card.enumerated() {
        rows.append(.init(kind: .tab(page, section: page.displayInSideView ? .side : .main),
                          card: .init(top: i == 0, bottom: i == card.count - 1, tinted: !folder.isCollapsed)))
      }
    }
    let loose = projected(hub.loose, .main, drag: drag)
    if !hub.chats.isEmpty || !loose.isEmpty {
      rows.append(.init(kind: .hubHeader(.chats, count: hub.chats.count)))
      hub.chats.forEach(add)
      rows += loose.map { .init(kind: .tab($0, section: $0.displayInSideView ? .side : .main)) }
    }
    if !hub.working.isEmpty {
      rows.append(.init(kind: .hubHeader(.working, count: hub.working.count)))
      hub.working.forEach(add)
    }
    // Shown once any thread is archived (by hand or by the 7-day sweep), folded until opened; open, its threads'
    // chats and folders, their pages reachable.
    if !hub.archived.isEmpty {
      rows.append(.init(kind: .hubHeader(.archived, count: hub.archived.count)))
      if hub.archivedOpen { hub.archived.forEach(add) }
    }
    return rows
  }
}

/// The hub's threads and pages as its sidebar shows them, for its rows, its keys and its drops.
@MainActor
public enum AgentHub {
  /// The threads with their chat's tab in `workspace` (the hub), newest first (`AgentThread.latestAt`, then id).
  public static func threads(in workspace: Workspace) -> [AgentThread] {
    guard workspace.isAgents, let library = workspace.library else { return [] }
    let ids = Set(workspace.tabs.map(\.id))
    return library.agentThreads.filter { $0.tabID.map { ids.contains($0) } == true }
      .sorted { ($0.latestAt, $0.id.uuidString) > ($1.latestAt, $1.id.uuidString) }
  }

  /// `thread` is the hub's New chat before its first question (`AgentThread.isUnstartedHubChat`): nothing live in its
  /// chat either (words, a setup run in it: `BrowserLibrary.agentThreadIsLive`), and no page opened under its
  /// chat (a page there keeps its row, so the page has one too).
  public static func isNewChat(_ thread: AgentThread, in workspace: Workspace) -> Bool {
    guard thread.isUnstartedHubChat, workspace.library?.agentThreadIsLive?(thread.id) != true else { return false }
    guard let chat = thread.tabID else { return true }
    return !workspace.tabs.contains { $0.parent?.id == chat }
  }

  /// New chat's row is lit: the hub's middle shows a chat nothing was asked in yet (`isNewChat`). A window's setup pane
  /// over it is the window's to check.
  public static func showsNewChat(in workspace: Workspace) -> Bool {
    guard workspace.isAgents, let library = workspace.library, let primary = workspace.primaryTab,
          let thread = library.agentThread(owning: primary), thread.tabID == primary.id else { return false }
    return isNewChat(thread, in: workspace)
  }

  /// How long away from the hub makes going back to it select New chat: half a day.
  public static let awayAge: TimeInterval = 12 * 60 * 60

  /// Going into the hub now selects New chat: no window has shown it since launch, or none for `awayAge`
  /// (`WorkspaceLiveState.hubLeftAt`). Back sooner, it shows the chat it showed.
  public static func wantsNewChat(_ workspace: Workspace, now: Date) -> Bool {
    guard workspace.isAgents else { return false }
    guard let left = workspace.liveState.hubLeftAt else { return true }
    return now.timeIntervalSince(left) >= awayAge
  }

  /// A thread's folder's pages as its card lists them: its chat's tab (and subpages) first, always, then the others in their order, the one shown beside the chat too (it keeps its
  /// folder in the split screen, `BrowserTab.folderID`). Subpages under a closed page aren't listed.
  public static func pages(of folder: PageFolder, chat: BrowserTab, in workspace: Workspace) -> [BrowserTab] {
    let members = workspace.tabs.filter { tab in
      let root = tab.parent ?? tab
      return (root === chat || root.folderID == folder.id) && tab.parent?.collapseChildren != true
    }
    let first = members.filter { ($0.parent ?? $0) === chat }
    return first + members.filter { ($0.parent ?? $0) !== chat }
  }

  /// The hub's pages in no thread's folder, as they're listed. Its live wall's page isn't one: the "Agents at work" row
  /// stands for it.
  static func loosePages(in workspace: Workspace, threads: [AgentThread]) -> [BrowserTab] {
    let chats = Set(threads.compactMap(\.tabID))
    let folders = Set(threads.compactMap(\.folderID).filter { workspace.folder(withID: $0) != nil })
    return workspace.tabs.filter { tab in
      let root = tab.parent ?? tab
      return !chats.contains(root.id) && !(root.folderID.map { folders.contains($0) } ?? false)
        && tab.parent?.collapseChildren != true && !NativePages.isLive(root.url)
    }
  }

  /// The hub's one live wall page (`dew://agents/live`), if it has one; `except` isn't counted.
  public static func liveWall(in workspace: Workspace, except: BrowserTab? = nil) -> BrowserTab? {
    guard workspace.isAgents else { return nil }
    return workspace.tabs.first { $0 !== except && NativePages.isLive($0.url) && !$0.liveState.pendingDeletion }
  }

  // MARK: Keys

  /// What ↑ / ↓ go through in the hub: its rows' chats and pages as they show, top to bottom. A thread's folder row is its
  /// chat (`AgentThread.tabID`); a closed folder's pages, and Archived while it's folded, aren't in it.
  public static func navigationItems(in workspace: Workspace) -> [BrowserTab] {
    guard let library = workspace.library else { return [] }
    var out: [BrowserTab] = []
    for row in SidebarRowsBuilder.rows(for: workspace, drag: nil) {
      let item: BrowserTab?
      switch row.kind {
      case .folder(let folder):
        item = library.agentThread(folder: folder.id)?.tabID.flatMap { id in workspace.tabs.first { $0.id == id } }
      case .tab(let page, _):
        // A closed folder's peeking page is its folder's: the folder's row stands for it.
        item = row.card?.tinted == false ? nil : page
      default:
        item = nil
      }
      if let item, !out.contains(where: { $0 === item }) { out.append(item) }
    }
    return out
  }

  /// The item the hub's keys start from: the page beside its chat when the side pane has the focus, else the main pane's
  /// (a thread's chat, or a page).
  public static func current(in workspace: Workspace) -> BrowserTab? {
    workspace.liveState.focusedOn == .secondary ? (workspace.secondaryTab ?? workspace.primaryTab) : workspace.primaryTab
  }

  // MARK: Drops

  /// A page dragged in the hub's list lands only among its own thread's pages, under its chat's tab: no drop merges
  /// threads, moves a chat, or reorders the sections (they follow the threads' states). Over another workspace's tile it
  /// leaves as any page does (`DragController`'s other targets).
  public static func accepts(_ dragged: BrowserTab, over target: BrowserTab, above: Bool, library: BrowserLibrary) -> Bool {
    guard dragged !== target, dragged.dewPage != .agentThread, !target.displayInSideView, !dragged.displayInSideView,
          let thread = library.agentThread(owning: target), thread.folderID != nil,
          library.agentThread(owning: dragged)?.id == thread.id else { return false }
    // Never above the chat's tab: it stays first.
    if target.id == thread.tabID { return !above }
    return true
  }

  /// The whole drag over `target`: every page it moves, the selection's too, is a page of the
  /// target's thread (never a chat, never a side page), and no folder or divider is dragged. The hover's check and the
  /// drop's (`TabDropResolver.dropOnList`) are this one.
  public static func accepts(_ session: TabDragSession, over target: BrowserTab, above: Bool, library: BrowserLibrary) -> Bool {
    guard !session.movesGroup else { return false }
    let moving = [session.draggingTab] + session.roots
    return moving.allSatisfy { accepts($0, over: target, above: above, library: library) }
  }
}
