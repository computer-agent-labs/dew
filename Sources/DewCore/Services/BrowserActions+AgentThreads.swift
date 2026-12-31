import Foundation

/// Agents' threads in the Agents workspace.
extension BrowserActions {
  /// Keeps a new thread and gives it its tab in the hub (`dew://agent-thread/<id>`). Both are written in the
  /// same batch. A thread kept already keeps its tab; nil when it has
  /// none.
  @discardableResult
  public func openAgentThread(_ thread: AgentThread) -> BrowserTab? {
    if let kept = library.agentThread(thread.id) { return kept.tabID.flatMap(library.tab(withID:)) }
    let hub = ensureAgents()
    var thread = thread
    let tab = createTab(in: hub, url: thread.url, placement: .sectionTop, title: thread.displayTitle)
    thread.tabID = tab?.id
    library.addAgentThread(thread)
    return tab
  }

  // MARK: Folders

  /// The thread becomes a folder in the hub, its chat's tab first in it: once it takes an
  /// action (at its card or its dispatch; opening a page counts) or before a second page is attached to it. Named as the
  /// thread ("Dew Agent · Fix login bug"), and its name follows the thread's (`setAgentThreadTitle`). Done once: a thread with
  /// its folder gets that folder back. One the person removed (Remove Folder, Keep Pages) is made again for its next page,
  /// so its pages never lose their sign-ins. Nil for a thread that isn't kept, is archived, or has no chat in the hub.
  @discardableResult
  public func promoteAgentThread(_ id: UUID) -> PageFolder? {
    guard let thread = library.agentThread(id), thread.archivedAt == nil,
          let chat = thread.tabID.flatMap(library.tab(withID:)), let hub = chat.workspace, hub.isAgents else { return nil }
    if let folder = thread.folderID.flatMap(hub.folder(withID:)) { return folder }
    let folder = PageFolder(name: thread.displayTitle)
    hub.insertFolder(folder)
    // The folder shows where its first page is: the chat's place (`FolderLayout.normalize`).
    if chat.displayInSideView { toggleTabInSideView(chat, userInitiated: false) }
    chat.setMembership(FolderMembership(folderID: folder.id))
    FolderLayout.normalize(hub)
    library.updateAgentThread(id) { $0.folderID = folder.id }
    return folder
  }

  /// A page the thread opened in the hub (`dew open` as its Dew Agent, an answer's link, a page its pages opened): into its
  /// folder, at the end, made first when it has none. Before the page's browser is made, so it starts in the thread's
  /// sign-ins (`Workspace.profileKind(forPage:)`). Pages elsewhere stay where they are.
  public func placeInAgentThread(_ page: BrowserTab, thread id: UUID) {
    guard let folder = promoteAgentThread(id), let hub = folder.workspace, page.workspace === hub else { return }
    move([page], into: folder)
    hints.agentSignal(.agentThreadOpenedPage)
  }

  /// A page the thread opens (an answer's link): in its folder in the hub, in the background. Nil when the thread isn't
  /// kept, or the sign-ins it browses with are gone (`BrowserLibrary.agentThreadProfileIsMissing`: nothing opens there
  /// until they're replaced).
  @discardableResult
  public func openInAgentThread(_ url: URL, thread id: UUID) -> BrowserTab? {
    guard let thread = library.agentThread(id), !library.agentThreadProfileIsMissing(thread), promoteAgentThread(id) != nil,
          let tab = createTab(in: ensureAgents(), url: url, switchToTab: false, placement: .sectionTop) else { return nil }
    placeInAgentThread(tab, thread: id)
    return tab
  }

  /// A page `source` opened (a popup kept as a page, ⇧-click's page in the other pane) in the hub: in `source`'s thread's
  /// folder, with its sign-ins: a popup inherits its opener's. A subpage is in its page's folder already.
  public func inheritAgentThread(_ page: BrowserTab, from source: BrowserTab?) {
    guard let source, page.parent == nil, page.workspace?.isAgents == true, source.workspace === page.workspace,
          let thread = library.agentThread(owning: source) else { return }
    // An archived thread's folder is kept as it is (it isn't unarchived): the page goes in with its sign-ins.
    if thread.archivedAt != nil {
      guard let hub = page.workspace, let folder = thread.folderID.flatMap(hub.folder(withID:)) else { return }
      if page.displayInSideView { page.setMembership(FolderMembership(folderID: folder.id)) } else { move([page], into: folder) }
      return
    }
    if page.displayInSideView {
      // The other pane's page keeps its folder there (as a page shown beside the chat does).
      if let folder = promoteAgentThread(thread.id) { page.setMembership(FolderMembership(folderID: folder.id)) }
    } else {
      placeInAgentThread(page, thread: thread.id)
    }
  }

  // MARK: Opening

  /// A tab of Dew's store of chats asked for (a notice, a command, an earlier build's link): a chat in Main of the window's
  /// workspace, an agent's page beside its chat. False for a tab from anywhere else.
  @discardableResult
  public func openInHub(_ tab: BrowserTab, click: Bool = false) -> Bool {
    guard tab.workspace?.isAgents == true else { return false }
    if let thread = library.agentThread(tab: tab.id) {
      if click, thread.archivedAt != nil { unarchiveAgentThreads([thread.id]) }
      return openAgentThreadChat(thread.id)
    }
    return showBesideThread(tab) || openAgentPageInMain(tab)
  }

  /// A thread's chat asked for by name (a notification, a card, a job's worker): on the side, the page the person is on
  /// staying; the one Main shows already gets the keyboard there. From a private workspace, where Ask Dew is off, in Main of
  /// the person's last ordinary one.
  @discardableResult
  public func openAgentThreadChat(_ id: UUID) -> Bool {
    guard library.agentThread(id) != nil else { return false }
    guard let workspace = library.currentWorkspace, !workspace.isPrivate, !workspace.isAgents else { return openChatInMain(id) }
    if library.chatInMain == id { workspace.liveState.focusedOn = .primary } else { fx.showChat(id) }
    markAgentThreadRead(id)
    noteAgentThreadUse(id)
    return true
  }

  /// The person used thread `id` (its chat opened in the hub, or used in a panel: opened, focused, typed in, sent from,
  /// scrolled, a card answered): its idle time starts over, on the archive's
  /// clock, which counts from the person's last use. Callers check it's the person's act.
  public func noteAgentThreadUse(_ id: UUID) {
    let now = agentClock()
    library.updateAgentThread(id) { $0.usedAt = now }
  }

  /// An agent's page asked for from its chat: beside the chat while that's in Main, else in Main, its chat staying on the
  /// side it was asked from. False for a page that's no thread's, or the chat itself.
  @discardableResult
  public func showBesideThread(_ page: BrowserTab) -> Bool {
    guard page.dewPage != .agentThread, let thread = library.agentThread(owning: page) else { return false }
    return library.chatInMain == thread.id ? openAgentPageBeside(page) : openAgentPageInMain(page)
  }

  // MARK: Archive and delete

  /// Archives threads: by hand (a row's menu in the hub or the panel's list) or by the automatic
  /// sweep (`sweepAgentThreads`). Their pending work stops or is refused first (`onAgentThreadsStopping`: a run stopped, a
  /// card answered as refused), so an archived thread is never working or waiting. Then each goes to Archived with its
  /// folder: its transcript and pages are kept, its pages unloaded, not closed (but one a row still points at); the hub's
  /// panes move off it (`stepHubOff`). By hand, its rows in the sidebar close with it, back with Undo; when Dew or an agent
  /// archives it, a row the person has stays. Every panel showing it goes to its list and no workspace resumes it
  /// (`BrowserLibrary.onAgentThreadsLeft`). `announce`: a toast with Undo, which brings them back to Chats. An empty thread
  /// (`AgentThread.isEmpty`: nothing ever happened in it) is deleted instead, with nothing to undo: Archived is only for
  /// chats with something in them.
  public func archiveAgentThreads(_ ids: [UUID], automatically: Bool = false, announce: Bool = true) {
    let leaving = ids.compactMap { library.agentThread($0) }.filter { $0.archivedAt == nil }
    let hub = library.workspaces.first(where: \.isAgents)
    let empty = leaving.filter(agentThreadIsDiscardable)
    // The hub moves off the whole batch at once, so deleting the empty ones never shows one about to be archived.
    if let hub, !empty.isEmpty { stepHubOff(Set(leaving.map(\.id)), in: hub) }
    for thread in empty { deleteAgentThread(thread.id) }
    let threads = leaving.filter { thread in !empty.contains { $0.id == thread.id } }
    guard !threads.isEmpty else {
      if announce, !automatically, !empty.isEmpty {
        fx.present(toast: .init(title: empty.count == 1 ? "Empty chat removed" : "\(empty.count) empty chats removed", icon: "trash"))
      }
      return
    }
    let archiving = threads.map(\.id)
    onAgentThreadsStopping?(archiving)
    let now = agentClock()
    let rows = announce && !automatically ? closeRows(ofChats: archiving) : []
    let pointedAt = pagesWithRows
    if let hub { stepHubOff(Set(archiving), in: hub) }
    for id in archiving {
      library.updateAgentThread(id) {
        $0.archivedAt = now
        $0.state = .idle
        $0.runID = nil
        $0.pendingRequest = nil
      }
      if let hub { for page in agentThreadPages(id, in: hub) where !pointedAt.contains(page.id) { fx.unload(page) } }
    }
    guard announce else { return }
    let title = threads.count == 1 ? "Chat archived" : "\(threads.count) chats archived"
    let subtitle: String? = automatically ? "Untouched for 24 hours" : threads.count == 1 ? threads[0].displayTitle : nil
    // Unknown: unarchiving threads reaches their pages and folders in Agents.
    fx.registerUndo(title: title, menuName: threads.count == 1 ? "Archive Chat" : "Archive Chats", stack: false, scope: .unknown, undo: { [weak self] in
      self?.unarchiveAgentThreads(archiving)
      self?.reopenRows(rows)
    }, cleanup: nil)
    fx.present(toast: .init(title: title, subtitle: subtitle, icon: "archivebox.fill", showsUndo: true))
  }

  /// Mark as done on a thread's chat in the hub (its row's ✓, its menu's item, the keys) or on its folder (✓, Mark Folder
  /// as Done…): the thread is archived (its run stopped, its pages unloaded, a toast with Undo),
  /// never its chat's tab closed. Already archived: nothing more to do. False for a tab or folder that's no thread's
  /// chat or folder in the hub, which is marked as done as any page or folder is.
  @discardableResult
  public func markAgentThreadDone(chat tab: BrowserTab? = nil, folder: PageFolder? = nil) -> Bool {
    let thread: AgentThread?
    if let tab {
      guard tab.workspace?.isAgents == true, tab.dewPage == .agentThread else { return false }
      thread = library.agentThread(tab: tab.id)
    } else if let folder {
      guard folder.workspace?.isAgents == true else { return false }
      thread = library.agentThread(folder: folder.id)
    } else {
      thread = nil
    }
    guard let thread else { return false }
    archiveAgentThreads([thread.id])
    return true
  }

  /// Back from Archived to Chats (its row's menu or click, an Undo, a question asked in it). Its time starts over
  /// (`AgentThread.usedAt`), so the next sweep doesn't archive it again at once.
  public func unarchiveAgentThreads(_ ids: [UUID]) {
    let now = agentClock()
    for id in ids where library.agentThread(id)?.archivedAt != nil {
      library.updateAgentThread(id) {
        $0.archivedAt = nil
        $0.usedAt = now
      }
    }
  }

  /// The automatic sweep, on `agentClock`: at launch, when Dew comes to the front, and at the next
  /// deadline (`nextAgentSweep`). Threads whose last use or transcript activity is over 24 hours old archive; working and
  /// needs-you ones never (`AgentThread.isDueForArchive`), nor one with a row in a sidebar: the person keeps it open. `announce` (Dew in front): its toast with Undo. The ids archived.
  @discardableResult
  public func sweepAgentThreads(announce: Bool) -> [UUID] {
    let now = agentClock()
    let kept = chatsWithRows
    let due = library.agentThreads.filter { $0.isDueForArchive(now: now) && !kept.contains($0.id) }.map(\.id)
    archiveAgentThreads(due, automatically: true, announce: announce)
    return due
  }

  /// A second past the earliest idle deadline. Check again within one archive interval even if all
  /// threads are working or waiting now, since they get a fresh deadline when they stop.
  public func nextAgentSweep(after now: Date) -> Date {
    let latest = now.addingTimeInterval(AgentThread.autoArchiveAge)
    let soonest = library.agentThreads.compactMap(\.archiveDeadline).map { $0.addingTimeInterval(1) }.filter { $0 > now }.min()
    return soonest.map { min($0, latest) } ?? latest
  }

  /// Asks before a thread is deleted (the confirmation Mark Folder as Done uses): for good, no Undo.
  public func confirmDeleteAgentThread(_ id: UUID) {
    guard let thread = library.agentThread(id) else { return }
    let pages = library.workspaces.first(where: \.isAgents).map { hub in
      agentThreadPages(id, in: hub).filter { $0.dewPage != .agentThread }.count
    } ?? 0
    var message = "**\(thread.displayTitle)** will be deleted"
    message += pages == 0 ? "." : ", with its \(pages == 1 ? "page" : "\(pages) pages")."
    message += " This can't be undone."
    fx.present(confirmation: .init(
      title: "Delete this chat?", message: message, icon: "trash",
      buttons: [
        .init(title: "Delete", style: .danger) { [weak self] in
          self?.deleteAgentThread(id)
          self?.fx.dismissModal()
        },
        .init(title: "Cancel", style: .cancel) { [weak self] in self?.fx.dismissModal() },
      ]))
  }

  /// Deletes a thread (its row's menu, after `confirmDeleteAgentThread`): its work stops first, then the thread, its chat's
  /// tab, its folder and its pages go, without Undo and without a place in Recent Pages. Every panel showing it goes to
  /// its list (`BrowserLibrary.onAgentThreadsLeft`), and the hub's panes move off it.
  /// `retire`: taken back on every Mac for good (`BrowserLibrary.removeAgentThread`); live sync's removals don't.
  public func deleteAgentThread(_ id: UUID, retire: Bool = true) {
    guard let thread = library.agentThread(id) else { return }
    onAgentThreadsStopping?([id])
    let hub = library.workspaces.first(where: \.isAgents)
    if let hub { stepHubOff([id], in: hub) }
    let pages = hub.map { agentThreadPages(id, in: $0) } ?? []
    dropRows(thread: id)
    library.removeAgentThread(id, retire: retire)
    // The copies of files the person attached in its chat go with it (archived ones stay: they can come back), and so
    // do the copies of what the person sent an outside agent in it.
    DewExtras.core?.removeChatFiles(id)
    keepingRecentlyClosed {
      for page in pages where page.workspace != nil && !page.liveState.pendingDeletion {
        removingTab(page, userInitiated: false, canUndo: false)
      }
    }
    if let hub, let folder = thread.folderID.flatMap(hub.folder(withID:)) { hub.removeFolder(folder) }
  }

  /// Empty as saved (`AgentThread.isEmpty`), with no page under its chat (a PDF opened over it), nothing live in its
  /// chat and no turns kept for it elsewhere (`DewCoreExtras.chatKeepsTurns`: a question its row hadn't saved yet):
  /// deleted rather than archived, with nothing to undo.
  func agentThreadIsDiscardable(_ thread: AgentThread) -> Bool {
    let hub = library.workspaces.first(where: \.isAgents)
    return thread.isEmpty && agentThreadIsLive?(thread.id) != true
      && !(hub.map { agentThreadPages(thread.id, in: $0).contains { $0.dewPage != .agentThread } } ?? false)
      && DewExtras.core?.chatKeepsTurns(thread.id) != true
  }

  /// At launch: this Mac's hub chats nobody asked anything in go, quietly and for good (older builds' New chat kept
  /// one at once, and it stayed as an empty row). Only a discardable one that is New chat's kind
  /// (`AgentThread.isUnstartedHubChat`): never a named, worked-in or archived chat, a job's worker, or one with pages.
  @discardableResult
  public func removeEmptyHubChats() -> [UUID] {
    let hub = library.workspaces.first(where: \.isAgents)
    let empty = library.agentThreads.filter { $0.isUnstartedHubChat && agentThreadIsDiscardable($0) }.map(\.id)
    guard !empty.isEmpty else { return [] }
    // The hub moves off them all at once, as an archive does (`archiveAgentThreads`).
    if let hub { stepHubOff(Set(empty), in: hub) }
    for id in empty { deleteAgentThread(id) }
    return empty
  }

  /// A thread's pages in the hub: its chat's tab, its folder's pages and their subpages.
  public func agentThreadPages(_ id: UUID, in hub: Workspace) -> [BrowserTab] {
    hub.tabs.filter { library.agentThread(owning: $0)?.id == id }
  }

  /// The hub shows in no window, but it keeps a main and a side page as every workspace does: threads leaving it
  /// (archived, deleted) aren't left as those.
  func stepHubOff(_ ids: Set<UUID>, in hub: Workspace) {
    func leaving(_ tab: BrowserTab?) -> Bool { tab.flatMap { library.agentThread(owning: $0) }.map { ids.contains($0.id) } ?? false }
    if leaving(hub.secondaryTab) { setSecondary(nil, in: hub) }
    if hub.secondaryTab == nil { hub.liveState.focusedOn = .primary }
    if leaving(hub.primaryTab) { setPrimary(nil, in: hub) }
  }

  // MARK: Names and reads

  /// A thread's words, and whose they are (`AgentThread.titleSource`): its tab's title and its folder's name
  /// ("Dew Agent · <words>") follow, unless the person named the folder themselves (its name isn't the thread's any more).
  /// The question's words, Dew Agent's name (`applyDewAgentThreadName`) and the person's renames all come here.
  public func setAgentThreadTitle(_ id: UUID, _ title: String, source: AgentThread.TitleSource = .person) {
    let words = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !words.isEmpty, let before = library.agentThread(id) else { return }
    let oldName = before.displayTitle
    library.updateAgentThread(id) {
      $0.title = words
      $0.titleSource = source
    }
    guard let thread = library.agentThread(id) else { return }
    if let tab = thread.tabID.flatMap(library.tab(withID:)), tab.title != thread.displayTitle { tab.title = thread.displayTitle }
    if let folder = thread.folderID.flatMap({ library.workspace(withID: Workspace.agentsWorkspaceId)?.folder(withID: $0) }),
       folder.name == oldName {
      folder.name = thread.displayTitle
    }
  }

  /// Dew Agent's name for a thread, asked when its rename revision was `revision`: taken
  /// only while the thread's words are still the question's and the person hasn't renamed it since, whatever it's
  /// called now (renamed away and back counts). Whether it was taken.
  @discardableResult
  public func applyDewAgentThreadName(_ id: UUID, _ words: String, askedAt revision: Int) -> Bool {
    guard let thread = library.agentThread(id), thread.wantsDewAgentName, thread.renameRevision == revision else { return false }
    setAgentThreadTitle(id, words, source: .dewAgent)
    return true
  }

  /// The person renamed a thread's chat or its folder: its words are theirs now and for good (a person's rename wins),
  /// without the agent's name if they kept it; any name Dew Agent was asked for before is dropped.
  func agentThreadRenamedByPerson(_ id: UUID, as name: String) {
    guard let thread = library.agentThread(id) else { return }
    let prefix = "\(thread.agentName) · "
    let words = name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
    library.updateAgentThread(id) { $0.renameRevision += 1 }
    setAgentThreadTitle(id, words, source: .person)
  }

  /// The person has seen its latest answer (its chat drawn): its unread dot goes.
  public func markAgentThreadRead(_ id: UUID) {
    guard library.agentThread(id)?.isUnread == true else { return }
    library.updateAgentThread(id) { $0.readAt = Date() }
  }
}
