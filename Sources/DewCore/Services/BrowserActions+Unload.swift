import AppKit
import Foundation

extension BrowserActions {
  /// Free (unload), the person's own (a page's menu, a select-mode selection's, a favorite's, Free page's keys, a pinned
  /// page's Mark as done keys): a page a pane shows leaves
  /// it first, so nothing makes it again, and nothing takes its place. The pane shows what it shows with no page (the
  /// main pane the empty workspace's backdrop, Side its home); the page stays in its list, unloaded. The main page of a
  /// pair takes its attached side page with it, and the pair's split screen closes (`letGoOfAttached`); the open
  /// favorite closes without bringing back the page under it, which would load a page nobody asked for, and a favorite is
  /// back at its home address (`sendFavoriteHome`). The keyboard
  /// goes to the pane still showing a page. Every other unload (automatic suspension, closing, archiving, a profile move)
  /// leaves the selection as it is, so a workspace still goes back to the page used last.
  /// `sideGoes`: whether an attached side page is unloaded with its main page (Task Manager's: only one it named); one
  /// that isn't still leaves Side with the pair.
  /// `undoable`: one Undo step puts the pages that left a pane back in it, loaded again (`putBack`); none when no pane
  /// changed (pages freed from the list only stay unloaded). Not Task Manager's, which asked on its card. `stackUndo`
  /// joins the step before (a selection's pages marked as done, with its pinned ones freed). True when it registered one.
  /// `byPerson`: off, the page was taken away (its extension unloaded): no Undo, and a favorite keeps the address and name
  /// it had.
  /// `closesPinned`: the person closed them (⌘W, D), so a pinned one is back at its pinned address too
  /// (`sendPinnedPageHome`), as a favorite is, and the Undo, there now even when no pane changed, brings its page back.
  /// A pair closes together, so its attached side page goes to its own pinned address with it. Without `closesPinned`
  /// (the page's menu, Free page's keys), without an Undo, or closed by an agent's input (`AgentInput`), a pinned page
  /// stays where it was.
  @discardableResult
  public func unloadByHand(_ pages: [BrowserTab], sideGoes: (BrowserTab) -> Bool = { _ in true }, undoable: Bool = true,
                           stackUndo: Bool = false, byPerson: Bool = true, closesPinned: Bool = false) -> Bool {
    let keyboard = keyboardPage()
    var unloads: [BrowserTab] = []
    var spots: [FreedSpot] = []
    var left: [LeftPage] = []
    let sendsHome = closesPinned && byPerson && undoable && !AgentInput.isActive
    func add(_ page: BrowserTab) { if !unloads.contains(where: { $0 === page }) { unloads.append(page) } }
    for page in pages {
      add(page)
      fx.closePeekQuietly(of: page, comesBack: false)
      if let side = leavePanes(page, spots: &spots), sideGoes(side) {
        fx.closePeekQuietly(of: side, comesBack: false)
        add(side)
      }
    }
    for page in unloads {
      fx.unload(page)
      if byPerson { sendFavoriteHome(page) }
      if sendsHome, let was = sendPinnedPageHome(page) { left.append(was) }
    }
    var sidebarWorkspaces: [Workspace] = []
    for spot in spots where !sidebarWorkspaces.contains(where: { $0 === spot.workspace }) {
      sidebarWorkspaces.append(spot.workspace)
    }
    for workspace in sidebarWorkspaces { fx.showSidebarAfterUnload(in: workspace) }
    guard undoable, byPerson, !spots.isEmpty || !left.isEmpty else { return false }
    // The page that had the keyboard goes back last, so it has it again.
    let ordered = spots.filter { $0.page !== keyboard } + spots.filter { $0.page === keyboard }
    let one = unloads.count == 1
    fx.registerUndo(title: one ? "Page freed" : "Pages freed", menuName: one ? "Free Page" : "Free Pages", stack: stackUndo,
                    scope: .pages(unloads, in: spots.map(\.workspace)),
                    undo: { [weak self] in
                      // First, so the pane loads the page it had.
                      for page in left { page.bringBack() }
                      self?.putBack(ordered)
                    }, cleanup: nil)
    return true
  }

  /// The page a pinned tab was on when it was closed, for its Undo: the address, and the name and icon that went with it.
  struct LeftPage {
    let tab: BrowserTab
    let home: URL
    let url: URL?, title: String?, faviconURL: URL?, faviconImage: NSImage?, faviconAccentColor: RGBA?
    /// A name a visit to that page gave (`BrowserTab.takeVisitName`): it went with the page. The person's own stays.
    let visitName: String?, visitAddress: String?

    @MainActor init(_ tab: BrowserTab, home: URL) {
      self.tab = tab
      self.home = home
      url = tab.url
      title = tab.title
      faviconURL = tab.faviconURL
      faviconImage = tab.liveState.faviconImage
      faviconAccentColor = tab.liveState.faviconAccentColor
      visitName = tab.overriddenTitleFromVisit ? tab.overriddenTitle : nil
      visitAddress = tab.overriddenTitleFromVisit ? tab.overriddenTitleAddress : nil
    }

    /// Open again now, or on another page: it stays there.
    @MainActor func bringBack() {
      guard !tab.liveState.hasBrowser, tab.url == home else { return }
      tab.url = url
      tab.title = title
      tab.faviconURL = faviconURL
      tab.liveState.faviconImage = faviconImage
      tab.liveState.faviconAccentColor = faviconAccentColor
      guard let visitName, tab.overriddenTitle == nil else { return }
      tab.overriddenTitle = visitName
      tab.overriddenTitleAddress = visitAddress
      tab.overriddenTitleFromVisit = true
    }
  }

  /// A pinned page the person closed is at its pinned address again: it opens there next time. The page it had gone to
  /// leaves nothing on its row: the row takes the name history has for the pinned page (none for an incognito page, or
  /// one never recorded: its address), and keeps the icon only within the same site. Nil when it was there already, a
  /// pinned address given or imported without its last slash included.
  private func sendPinnedPageHome(_ tab: BrowserTab) -> LeftPage? {
    guard tab.pinned, !tab.isFavorite, tab.canGoBackToPinnedURL, let home = tab.pinnedURL, let url = tab.url,
          ShelfItem.addressKey(home) != ShelfItem.addressKey(url) else { return nil }
    let was = LeftPage(tab, home: home)
    tab.url = home
    tab.title = tab.isPrivatePage ? nil : fx.lastTitle(for: home)
    if url.host() != home.host() {
      tab.faviconURL = nil
      tab.liveState.faviconImage = nil
      tab.liveState.faviconAccentColor = nil
    }
    return was
  }

  /// Where a page freed by hand was shown, for its Undo: the main pane (the attached side page follows it), Side, or the
  /// open favorite, with the page under it and whether the window then in front had it open (else another window did).
  struct FreedSpot {
    enum Pane { case main, side, favorite(under: BrowserTab?, inFrontWindow: Bool) }
    let page: BrowserTab
    let workspace: Workspace
    let pane: Pane
  }

  /// The page with the keyboard in the window in front: its open favorite, or its focused pane's page.
  private func keyboardPage() -> BrowserTab? {
    if let favorite = library.activeFavorite { return favorite }
    guard let workspace = library.currentWorkspace else { return nil }
    return workspace.liveState.focusedOn == .secondary ? workspace.secondaryTab : workspace.primaryTab
  }

  /// Undo of a Free by hand: each page back in the pane it left, which loads it again. One closed, moved to another
  /// workspace or put away with its workspace (archived, deleted) since stays where it is: the steps that did that have
  /// their own Undo. The window in front stays on its workspace: another workspace's page goes back in its own panes (the
  /// window showing it shows it), as a favorite open in another window opens there again.
  func putBack(_ spots: [FreedSpot]) {
    for spot in spots {
      let page = spot.page, workspace = spot.workspace
      guard library.contains(workspace), workspace.archivedTimestamp == nil, !page.liveState.pendingDeletion else { continue }
      let inFront = workspace === library.currentWorkspace
      switch spot.pane {
      case .favorite(let under, let inFrontWindow):
        guard page.isFavorite, page.favoriteScope == workspace.favoriteScope else { continue }
        // The page it was open over, back under it, as it was (its pair's Side was left as it is).
        if workspace.primaryTab == nil, let under, under.workspace === workspace, !under.liveState.pendingDeletion,
           !under.displayInSideView {
          setPrimary(under, in: workspace, followsPair: false)
        }
        if inFrontWindow, inFront {
          goToFavorite(page)
        } else {
          _ = fx.reopenFavoriteInOtherWindow(page, showing: workspace)
        }
      case .main:
        guard page.workspace === workspace, !page.displayInSideView else { continue }
        if inFront {
          goToTab(page)
        } else {
          // `followPair` runs only for the window in front's workspace: its attached side page goes back by hand.
          setPrimary(page, in: workspace)
          if let side = workspace.attachedSide(of: page), !side.liveState.pendingDeletion { setSecondary(side, in: workspace) }
        }
      case .side:
        guard page.workspace === workspace, page.displayInSideView else { continue }
        // Back already with its main page, beside it.
        if workspace.secondaryTab === page { continue }
        if inFront { goToTab(page) } else { setSecondary(page, in: workspace) }
      }
    }
  }

  /// `page` stops being shown or selected in the window's workspace: returns the side page attached to it when it was
  /// that workspace's main page (it goes too). Each pane it left goes in `spots`, for the Undo.
  private func leavePanes(_ page: BrowserTab, spots: inout [FreedSpot]) -> BrowserTab? {
    if page.isFavorite {
      let workspace: Workspace
      let inFrontWindow: Bool
      if library.activeFavorite === page, let current = library.currentWorkspace {
        library.activeFavorite = nil
        workspace = current
        inFrontWindow = true
      } else if let shown = fx.closeFavoriteInOtherWindow(page) {
        // Open in another window (its right-click doesn't make it the active one): it closes onto no page there too.
        workspace = shown
        inFrontWindow = false
      } else {
        return nil
      }
      spots.append(FreedSpot(page: page, workspace: workspace, pane: .favorite(under: workspace.primaryTab, inFrontWindow: inFrontWindow)))
      if let under = workspace.primaryTab { workspace.liveState.unloadedMain = under }
      setPrimary(nil, in: workspace)
      settleKeyboard(in: workspace)
      return nil
    }
    guard let workspace = page.workspace else { return nil }
    var attached: BrowserTab?
    if workspace.primaryTab === page {
      attached = workspace.attachedSide(of: page)
      spots.append(FreedSpot(page: page, workspace: workspace, pane: .main))
      workspace.liveState.unloadedMain = page
      setPrimary(nil, in: workspace)
      // Another window's workspace: `followPair` runs only for the active window's, so Side lets go of the pair's page
      // here, or that window would go on showing it, and make it again.
      if let attached, workspace.secondaryTab === attached { setSecondary(nil, in: workspace) }
    }
    if workspace.secondaryTab === page {
      spots.append(FreedSpot(page: page, workspace: workspace, pane: .side))
      workspace.liveState.unloadedSide = page
      setSecondary(nil, in: workspace)
    }
    settleKeyboard(in: workspace)
    return attached
  }

  /// The keyboard goes to the pane that still shows a page: Side, beside an empty main pane, so ⌘W and the page
  /// commands reach the page that has the keys; the main page, beside an empty Side.
  private func settleKeyboard(in workspace: Workspace) {
    let mainShown = workspace.primaryTab != nil || (workspace === library.currentWorkspace && library.activeFavorite != nil)
    let sideShown = workspace.secondaryTab != nil && workspace === library.currentWorkspace
      && fx.rightPanelShown == RightPanelShown(showing: true, view: .sideWebView)
    if !mainShown, sideShown, let side = workspace.secondaryTab {
      workspace.liveState.focusedOn = .secondary
      fx.didActivate(side)
    } else if workspace.liveState.focusedOn == .secondary, workspace.secondaryTab == nil {
      workspace.liveState.focusedOn = .primary
    }
  }
}
