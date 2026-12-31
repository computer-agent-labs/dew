import Foundation

/// Chats and agents' pages in any workspace. Their own tabs stay in Dew's store of them (`Workspace.agentsWorkspaceId`,
/// a workspace no window shows): what a sidebar has is a row that points at one, by its address (`dew://agent-thread/<id>`,
/// `dew://agent-page/<id>`). Closing the row closes nothing it points at: the chat is still in Ask Dew's list, the page
/// still its chat's. The same chat may have a row in more than one workspace.
///
/// - A chat's row, in Main, shows its chat there. The page opened beside it is a row of its own in Side, attached to the
///   chat's (`BrowserTab.attachedToID`), so it comes and goes with the chat as any pair does; the sidebar draws only the chat.
/// - An agent's page opened in Main has a row like any page's.
extension BrowserLibrary {
  /// The agent's page `tab` points at, while it's still there.
  public func agentPage(pointedBy tab: BrowserTab) -> BrowserTab? {
    DewPage.agentPageID(tab.url).flatMap(self.tab(withID:))
  }

  /// The page a pane shows for `tab`: the agent's page it points at, else itself.
  public func shownPage(_ tab: BrowserTab) -> BrowserTab { agentPage(pointedBy: tab) ?? tab }

  /// The chat `tab` shows: its own tab, or a row pointing at it.
  public func chat(shownBy tab: BrowserTab) -> AgentThread? {
    guard tab.dewPage == .agentThread else { return nil }
    return agentThread(tab: tab.id) ?? DewPage.agentThreadID(tab.url).flatMap(agentThread(_:))
  }
}

extension BrowserTab {
  /// A sidebar's row for an agent's chat or page. It stays in Main: the Side it has is Ask Dew, or beside its chat.
  public var pointsAtAgents: Bool { workspace?.isAgents != true && (dewPage == .agentThread || dewPage == .agentPage) }
}

extension BrowserLibrary {
  /// The chat the active window shows in Main: none while a favorite covers it.
  public var chatInMain: UUID? { activeFavorite == nil ? currentWorkspace?.chatInMain : nil }
}

extension Workspace {
  /// The row of chat `id` here.
  public func chatRow(of id: UUID) -> BrowserTab? {
    guard !isAgents else { return nil }
    return tabs.first { !$0.displayInSideView && !$0.liveState.pendingDeletion && DewPage.agentThreadID($0.url) == id }
  }

  /// The row pointing at agent's page `id` in Main here.
  public func agentPageRow(of id: UUID) -> BrowserTab? {
    guard !isAgents else { return nil }
    return tabs.first { !$0.displayInSideView && !$0.liveState.pendingDeletion && DewPage.agentPageID($0.url) == id }
  }

  /// The side page `main`'s row draws with it (`attachedSide(of:)`); none for a chat's: its row is the chat alone.
  public func drawnSide(of main: BrowserTab) -> BrowserTab? {
    main.dewPage == .agentThread ? nil : attachedSide(of: main)
  }

  /// The chat in Main here, nil while a page shows (`BrowserLibrary.chatInMain`: what the window shows).
  public var chatInMain: UUID? { isAgents ? nil : DewPage.agentThreadID(primaryTab?.url) }
}

extension BrowserActions {
  /// Where a chat or an agent's page opens: the workspace the window shows; from a private one (no agent works there),
  /// the person's last ordinary one.
  private var workspaceForChats: Workspace? {
    if let current = library.currentWorkspace, !current.isAgents, !current.isPrivate { return current }
    return library.regularVisibleWorkspaces.filter { !$0.isPrivate && !$0.isPlayground }
      .max { ($0.liveState.lastAccessed ?? .distantPast) < ($1.liveState.lastAccessed ?? .distantPast) }
  }

  // MARK: Chats

  /// Chat `id` in Main of the window's workspace, with a row there: the one it has, else the empty New Page shown becomes
  /// it (it's asked from there), else a new one.
  @discardableResult
  public func openChatInMain(_ id: UUID) -> Bool {
    guard library.agentThread(id) != nil, let workspace = workspaceForChats else { return false }
    let row: BrowserTab
    if let kept = workspace.chatRow(of: id) {
      row = kept
    } else if workspace === library.currentWorkspace, library.activeFavorite == nil, let empty = workspace.primaryTab,
              empty.isFreshNewPage, !empty.pinned {
      empty.liveState.goesWhenLeft = false
      // An extension's tab behind it goes: the chat holds none.
      empty.liveState.keptForExtension = false
      fx.unload(empty)
      removeSubtab(empty, canUndo: false)
      empty.url = DewPage.agentThreadURL(id)
      row = empty
    } else {
      guard let made = createTab(in: workspace, url: DewPage.agentThreadURL(id), placement: .sectionEdge) else { return false }
      row = made
    }
    goToTab(row)
    workspace.liveState.focusedOn = .primary
    if workspace === library.currentWorkspace { fx.didActivate(row) }
    markAgentThreadRead(id)
    noteAgentThreadUse(id)
    return true
  }

  // MARK: Agents' pages

  /// Agent's page `page` beside its chat, which is in Main (opened there first if it isn't).
  @discardableResult
  public func openAgentPageBeside(_ page: BrowserTab) -> Bool {
    guard page.dewPage != .agentThread, let thread = library.agentThread(owning: page) else { return false }
    if library.chatInMain != thread.id { openChatInMain(thread.id) }
    guard let workspace = library.currentWorkspace, let chat = workspace.chatRow(of: thread.id), workspace.primaryTab === chat else { return false }
    let address = DewPage.agentPageURL(page.id)
    let side: BrowserTab
    if let kept = workspace.attachedSide(of: chat) {
      side = kept
      let another = side.url != address
      side.url = address
      noteAccessed(side, nowAnotherPage: another)
    } else {
      guard let made = createTab(in: workspace, url: address, displayInSideView: true, placement: .end) else { return false }
      made.attachedToID = chat.id
      side = made
    }
    followPair(from: nil, to: chat, in: workspace)
    if !showsSidePage { fx.setSplitScreen(open: true) }
    workspace.liveState.focusedOn = .secondary
    fx.didActivate(side)
    hints.signal(.agentThreadSideOpened)
    return true
  }

  /// Back to the chat alone, its pages in its card: the page beside it goes, still its chat's.
  public func closeAgentPageBeside(in workspace: Workspace) {
    guard let chat = workspace.primaryTab, chat.dewPage == .agentThread, let side = workspace.attachedSide(of: chat) else { return }
    letGoOfSide(side, in: workspace)
  }

  /// The window's right panel is open on a side page.
  private var showsSidePage: Bool {
    fx.rightPanelShown.map { $0.showing && $0.view == .sideWebView } ?? fx.isSplitScreenOpen
  }

  private func letGoOfSide(_ side: BrowserTab, in workspace: Workspace) {
    let shown = workspace.secondaryTab === side
    if shown {
      workspace.liveState.beforePair = nil
      if workspace.liveState.focusedOn == .secondary { workspace.liveState.focusedOn = .primary }
      workspace.secondaryTab = workspace.liveState.lastLooseSide.flatMap { workspace.secondaryTabs.contains($0) ? $0 : nil }
      if workspace === library.currentWorkspace, showsSidePage {
        fx.restoreRightPanel(RightPanelShown(showing: false, view: .sideWebView))
      }
    }
    removingTab(side, userInitiated: false, canUndo: false)
  }

  /// Agent's page `page` in Main of the window's workspace, with a row of its own; the same one each time.
  @discardableResult
  public func openAgentPageInMain(_ page: BrowserTab) -> Bool {
    guard page.dewPage != .agentThread, page.workspace?.isAgents == true, let workspace = workspaceForChats else { return false }
    // Beside its chat here: that row goes, the page is never in both panes.
    if let side = workspace.secondaryTab, DewPage.agentPageID(side.url) == page.id { letGoOfSide(side, in: workspace) }
    guard let row = workspace.agentPageRow(of: page.id)
      ?? createTab(in: workspace, url: DewPage.agentPageURL(page.id), placement: .sectionEdge) else { return false }
    goToTab(row)
    workspace.liveState.focusedOn = .primary
    if workspace === library.currentWorkspace { fx.didActivate(row) }
    return true
  }

  // MARK: Rows that go

  /// A chat's row is closing: the page beside it goes with it (never left as a side page on its own).
  func chatRowCloses(_ row: BrowserTab) {
    guard let workspace = row.workspace, !workspace.isAgents, row.dewPage == .agentThread,
          let side = workspace.attachedSide(of: row) else { return }
    letGoOfSide(side, in: workspace)
  }

  /// A closed row goes back into the workspace it was closed in (`canMove` keeps rows from going to another one).
  func rowMayReturn(_ row: BrowserTab, to workspace: Workspace) -> Bool {
    (row.dewPage == .agentThread || row.dewPage == .agentPage) && row.liveState.pendingDeletion && !workspace.isAgents && !workspace.isPrivate
  }

  /// Undoing the close of `row` has nothing to put back: what it points at has another row in `workspace` now (that row), or
  /// is gone (`.some(nil)`). Nil: it goes back.
  func rowHasReturned(_ row: BrowserTab, in workspace: Workspace) -> BrowserTab?? {
    guard !workspace.isAgents else { return nil }
    if let id = DewPage.agentThreadID(row.url) {
      if let other = workspace.chatRow(of: id) { return .some(other) }
      return library.agentThread(id) == nil ? .some(nil) : nil
    }
    if let id = DewPage.agentPageID(row.url) {
      if let other = workspace.agentPageRow(of: id) { return .some(other) }
      return library.tab(withID: id) == nil ? .some(nil) : nil
    }
    return nil
  }

  /// Chat `thread` or agent's page `page` is gone for good: every row pointing at it goes, without Undo.
  func dropRows(thread: UUID? = nil, page: UUID? = nil) {
    for workspace in library.workspaces + library.archivedWorkspaces where !workspace.isAgents {
      for tab in workspace.tabs where !tab.liveState.pendingDeletion {
        let gone = thread.map { DewPage.agentThreadID(tab.url) == $0 } ?? page.map { DewPage.agentPageID(tab.url) == $0 } ?? false
        guard gone else { continue }
        if tab.displayInSideView { letGoOfSide(tab, in: workspace) } else {
          chatRowCloses(tab)
          // The person's pages under it stay: no Undo brings them back.
          for child in tab.childTabs where !child.liveState.pendingDeletion { removeSubtab(child, canUndo: false) }
          removingTab(tab, userInitiated: false, canUndo: false)
        }
      }
    }
  }

  /// A chat's row that closed as the chat was archived by hand, for Undo.
  struct ClosedChatRow {
    var chat: UUID
    var workspace: UUID
    var wasShown: Bool
  }

  /// The chats and agents' pages that have a row in a sidebar.
  var chatsWithRows: Set<UUID> { pointedAt(DewPage.agentThreadID) }
  var pagesWithRows: Set<UUID> { pointedAt(DewPage.agentPageID) }

  private func pointedAt(_ id: (URL?) -> UUID?) -> Set<UUID> {
    Set(library.workspaces.filter { !$0.isAgents }.flatMap(\.tabs).filter { !$0.liveState.pendingDeletion }.compactMap { id($0.url) })
  }

  func closeRows(ofChats ids: [UUID]) -> [ClosedChatRow] {
    var closed: [ClosedChatRow] = []
    for id in ids {
      for workspace in library.workspaces where !workspace.isAgents && workspace.chatRow(of: id) != nil {
        closed.append(ClosedChatRow(chat: id, workspace: workspace.id, wasShown: workspace.chatInMain == id))
      }
      dropRows(thread: id)
    }
    return closed
  }

  func reopenRows(_ rows: [ClosedChatRow]) {
    for row in rows where library.agentThread(row.chat) != nil {
      guard let workspace = library.workspaces.first(where: { $0.id == row.workspace }), workspace.chatRow(of: row.chat) == nil else { continue }
      _ = createTab(in: workspace, url: DewPage.agentThreadURL(row.chat), placement: .sectionEdge)
      if row.wasShown, workspace === library.currentWorkspace { openChatInMain(row.chat) }
    }
  }

  /// Chat `old` is part of chat `new` now: its rows are that chat's.
  public func repointRows(from old: UUID, to new: UUID) {
    for workspace in library.workspaces + library.archivedWorkspaces {
      guard let row = workspace.chatRow(of: old) else { continue }
      if let kept = workspace.chatRow(of: new) {
        if workspace.primaryTab === row { setPrimary(kept, in: workspace) }
        chatRowCloses(row)
        removingTab(row, userInitiated: false, canUndo: false)
      } else {
        row.url = DewPage.agentThreadURL(new)
        if workspace === library.currentWorkspace, workspace.primaryTab === row { fx.didActivate(row) }
      }
    }
  }

  /// At launch: rows whose chat or page isn't here any more (deleted while the app was another build) go.
  public func dropRowsWithNothingBehind() {
    for workspace in library.workspaces where !workspace.isAgents {
      for tab in workspace.tabs {
        if let id = DewPage.agentThreadID(tab.url), library.agentThread(id) == nil { dropRows(thread: id) }
        if let id = DewPage.agentPageID(tab.url), library.tab(withID: id) == nil { dropRows(page: id) }
      }
    }
  }
}
