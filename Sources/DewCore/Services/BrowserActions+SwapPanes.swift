import Foundation

/// The two pages shown trade places: the main page goes to the split screen and the side page to Main, in one move. The
/// divider and the panes stay as they are.
extension BrowserActions {
  /// Whether the pages `workspace` shows can trade places: a page in each pane, both the workspace's own (a favorite
  /// stays where it is), neither an agent's chat or page (what shows beside a chat is its own page).
  public func canSwapPanes(in workspace: Workspace) -> Bool {
    guard !workspace.isAgents, let main = workspace.primaryTab, let side = workspace.secondaryTab, main !== side,
          !main.displayInSideView, side.displayInSideView else { return false }
    return [main, side].allSatisfy { $0.workspace === workspace && !$0.isFavorite && !$0.pointsAtAgents && !$0.liveState.pendingDeletion }
  }

  /// Swaps the pages the panes show. Each goes where ⇧→ / ⇧← would put it and notes the trip (`SideTrip`), so swapping
  /// back puts both back where they were, pins and pairs too. Not two of those moves in a row: each pane would show a
  /// third page on the way, and an unused New Page would be pruned as one left behind.
  ///
  /// A pair stays a pair the other way round, and its row stays in its place: the page now in Main takes that place, its
  /// folder and its pin. One that can't turn round (the main page has subpages or is one) is set aside while the pages
  /// are swapped, and is a pair again once they're swapped back.
  ///
  /// The keys go with `focus` (the page grabbed), else stay with the page that had them. One Undo; swapped back right
  /// after, no Undo is left.
  @discardableResult
  public func swapPanes(in workspace: Workspace, focus: BrowserTab? = nil) -> Bool {
    guard canSwapPanes(in: workspace), let main = workspace.primaryTab, let side = workspace.secondaryTab else { return false }
    let focused = focus ?? (workspace.liveState.focusedOn == .secondary ? side : main)
    undoableDrop(in: workspace, title: Self.pagesSwappedTitle) {
      suppressingSidePageMemorySync { swap(main, with: side, in: workspace, focused: focused) }
    }
    return true
  }

  private func swap(_ main: BrowserTab, with side: BrowserTab, in workspace: Workspace, focused: BrowserTab) {
    // The trips that took them where they are now, retraced below, and the ones they start.
    let mainBack = main.liveState.sideTrip.flatMap { $0.toSide ? nil : $0 }
    let sideBack = side.liveState.sideTrip.flatMap { $0.toSide ? $0 : nil }
    var mainTrip = self.sideTrip(of: main, in: workspace)
    let sideTrip = self.sideTrip(of: side, in: workspace)
    let paired = workspace.attachedSide(of: main)
    let turnsPair = paired === side && main.parent == nil && !main.childTabs.contains { !$0.liveState.pendingDeletion }
    // Only a pair set aside is made again on the way back: one that turns round is a pair until it's detached.
    mainTrip.pairedSide = turnsPair ? nil : paired
    let row = main.membership
    mainTrip.pins = unpinGoingToSide(main, withSubpages: true)
    let looseBefore = workspace.liveState.lastLooseSide

    // Out of both panes first: neither is a page left behind (`setPrimary` prunes an unused New Page).
    workspace.primaryTab = nil
    workspace.secondaryTab = nil
    main.displayInSideView = true
    side.displayInSideView = false
    for page in [main, side] {
      if let parent = page.parent {
        if parent.collapseChildren { parent.collapseChildren = false }
        workspace.detach(page)
      }
      for child in page.childTabs {
        child.displayInSideView = page.displayInSideView
        child.liveState.sideTrip = nil
      }
      page.collapseChildren = false
    }
    main.liveState.sideTrip = mainTrip
    side.liveState.sideTrip = sideTrip

    if turnsPair {
      // The pair's row: right where the other page had it, and that one where this one was.
      workspace.reorderTabs(workspace.tabs.map { $0 === main ? side : $0 === side ? main : $0 })
      side.setMembership(row)
      main.setMembership(nil)
      if let pin = mainTrip.pins.first(where: { $0.tab === main }), PinnedSection.canPin(side) {
        side.pinned = true
        side.pinnedURL = sideBack?.pins.first { $0.tab === side }?.url ?? Self.pinnedURL(true, for: side) ?? pin.url
      }
      main.attachedToID = side.id
    } else {
      if let sideBack { repin(sideBack.pins.filter { $0.tab === side || $0.tab?.parent === side }, in: workspace) }
      reorderForPinnedList(side)
      leaveFolderAcrossHairline(side)
      if !(sideBack.map { retrace(side, from: $0, in: workspace) } ?? false) { placeBackInFolder(side) }
      if let mainBack { _ = retrace(main, from: mainBack, in: workspace) }
      if let back = sideBack?.pairedSide, back.displayInSideView, back.attachedToID == nil, canAttach(back, to: side) {
        back.attachedToID = side.id
      }
    }
    FolderLayout.normalize(workspace)

    // The page with the keys last: it's the one used last.
    let toMain = { self.setPrimary(side, in: workspace, followsPair: false) }
    let toSide = { self.setSecondary(main, in: workspace) }
    if focused === side { toSide(); toMain() } else { toMain(); toSide() }
    if workspace.attachedSide(of: side) === main {
      workspace.liveState.lastLooseSide = looseBefore.flatMap { $0 === side || $0 === main ? nil : $0 }
      workspace.liveState.beforePair = workspace.liveState.beforePair ?? .init(panel: fx.rightPanelShown)
    } else {
      workspace.liveState.beforePair = nil
    }
    workspace.liveState.focusedOn = focused === side ? .primary : .secondary
  }
}
