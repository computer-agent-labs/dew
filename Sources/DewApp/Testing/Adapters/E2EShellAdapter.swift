#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `E2EShellDriving` over AppState. Registered by the runner when no other shell
/// driver is registered. It READS model state/geometry and, for setup only, calls the same `BrowserActions` the
/// commands use; everything a test verifies as user behaviour is driven with posted NSEvents.
@MainActor
final class E2EShellAdapter: E2EShellDriving {
  private weak var delegate: AppDelegate?
  init(appDelegate: AppDelegate) { delegate = appDelegate }

  var app: AppState? { delegate?.appState }
  private var library: BrowserLibrary? { app?.library }

  var e2eMainWindow: NSWindow? { delegate?.mainWindowController?.window }

  func e2eWaitUntilReady() async {
    for _ in 0..<400 {
      if app != nil, let w = e2eMainWindow, w.isVisible, app?.dragController.tabList?.table != nil { return }
      try? await Task.sleep(nanoseconds: 25_000_000)
    }
  }

  // MARK: Snapshots

  static func snapshot(_ t: BrowserTab) -> E2ETabSnapshot {
    E2ETabSnapshot(id: t.id.uuidString, title: t.overriddenTitle ?? t.title ?? "", url: t.url, parentID: t.parent?.id.uuidString,
                   area: t.displayInSideView ? .side : .main, isLocked: t.locked,
                   isLoading: t.liveState.isLoading)
  }

  static func snapshots(_ library: BrowserLibrary) -> [E2EWorkspaceSnapshot] {
    library.workspaces.enumerated().map { i, ws in
      E2EWorkspaceSnapshot(id: ws.id.uuidString, title: ws.title ?? "", isSpecial: ws.isSpecial,
                           tabs: ws.tabs.filter { !$0.liveState.pendingDeletion }.map(snapshot),
                           primaryTabID: ws.primaryTab?.id.uuidString, secondaryTabID: ws.secondaryTab?.id.uuidString,
                           pendingDeletionInList: ws.tabs.filter { $0.liveState.pendingDeletion }.count, index: i)
    }
  }

  func e2eWorkspaces() -> [E2EWorkspaceSnapshot] { library.map(Self.snapshots) ?? [] }
  func e2eCurrentWorkspaceID() -> String? { library?.currentWorkspace?.id.uuidString }
  func e2eActiveTabID() -> String? { app?.mainPaneTab?.id.uuidString }

  func e2eTreeContext() -> E2ETreeContext {
    var c = E2ETreeContext()
    // The Locked section's order only with it on (Classic sidebar off); main's "Keep locked pages on top" otherwise.
    let section = app?.preferences.lockedSectionEnabled ?? false
    c.checksLockedSection = section
    c.orderedLockedTabList = !section && (app?.preferences.orderedLockedTabList ?? false)
    if let list = app?.dragController.tabList, list.table != nil, app?.sidebar.tabDrag == nil {
      c.renderedTabRows = list.rows.compactMap { $0.tab?.id.uuidString }
      c.renderedWorkspaceID = library?.currentWorkspace?.id.uuidString
    }
    return c
  }

  func e2eReloadPersistedWorkspaces() async -> [E2EWorkspaceSnapshot]? {
    guard let app else { return nil }
    await app.session.waitForWrites()   // flush + wait for the write-behind actor
    guard let disk = try? SessionStore.loadLibrary(from: app.database) else { return nil }
    return Self.snapshots(disk)
  }

  /// Current workspace id as persisted (relaunch checks).
  func persistedCurrentWorkspaceID() -> String? {
    guard let app, let disk = try? SessionStore.loadLibrary(from: app.database) else { return nil }
    return disk.currentWorkspace?.id.uuidString
  }

  /// The window's modals (prompts, popups) then the command system's modal (Lazy Search, alerts, "Quitting Dew?").
  func e2ePresentedModalIDs() -> [String] {
    var ids = app?.modals.all.map(\.id) ?? []
    if let modal = app?.commandSystem?.env.modals.modal {
      ids.append(modal == .quitting ? "cmd.Quitting Dew?" : "cmd.\(modal)")
    }
    return ids
  }

  // MARK: Setup actions (same use cases as the commands)

  private func workspace(_ id: String?) -> Workspace? {
    guard let id else { return library?.currentWorkspace }
    return UUID(uuidString: id).flatMap { library?.workspace(withID: $0) }
  }
  func tab(_ id: String) -> BrowserTab? { UUID(uuidString: id).flatMap { library?.tab(withID: $0) } }

  func e2eCreateWorkspace(title: String) async -> String {
    guard let app else { return "" }
    return app.actions.createWorkspace(title: title, icon: "star", goTo: false).id.uuidString
  }

  func e2eSelectWorkspace(id: String) async {
    guard let app, let ws = workspace(id) else { return }
    app.actions.goToWorkspace(ws)
    await settle(0.1)
  }

  func e2eCreateTab(url: URL, workspaceID: String?, parentID: String?, select: Bool) async -> String {
    guard let app else { return "" }
    let parent = parentID.flatMap(tab)
    let t = app.actions.createTab(in: workspace(workspaceID), url: url, switchToTab: select, parent: parent, placement: parent == nil ? .end : .nextToOpener)
    await settle(0.02)
    return t?.id.uuidString ?? ""
  }

  func e2eCreateTabs(urls: [URL], parents: [Int?], workspaceID: String) async -> [String] {
    guard let app, let ws = workspace(workspaceID) else { return [] }
    var made: [BrowserTab] = []
    for (i, url) in urls.enumerated() {
      let parent = i < parents.count ? parents[i].map { made[$0] } : nil
      if let t = app.actions.createTab(in: ws, url: url, switchToTab: false, parent: parent, placement: parent == nil ? .end : .nextToOpener) { made.append(t) }
    }
    return made.map(\.id.uuidString)   // no settling: callers wait for what they need (perf measures the actions alone)
  }

  func e2eCloseTabs(ids: [String]) async {
    guard let app else { return }
    for id in ids { if let t = tab(id) { app.actions.removeTab(t, userInitiated: false, canUndo: false) } }
  }

  func e2eDeleteWorkspace(id: String) async {
    guard let app, let ws = workspace(id) else { return }
    app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false)
    await settle(0.05)
  }

  func e2eLiveBrowserCount() -> Int? {
    guard let library else { return nil }
    return library.allTabs.filter(\.isLoaded).count
  }

  func e2eOpenMiniWindow(tabID: String) async {
    guard let app, let t = tab(tabID) else { return }
    app.effects.openMiniWindows(for: [t])
    await settle(0.3)
  }

  func e2eSelectTab(id: String) async {
    guard let app, let t = tab(id) else { return }
    app.actions.goToTab(t)
    await settle(0.15)   // displayed-tab debounce is 0.1 s
  }

  func e2eCloseTab(id: String) async {
    guard let app, let t = tab(id) else { return }
    app.actions.removeTab(t)
    await settle()
  }

  func e2eUndo() async {
    app?.undo()
    await settle()
  }

  func e2eBrowser(tabID: String) -> (any BrowserHandle)? {
    if tabID.hasPrefix("popup:"), let raw = Int(tabID.dropFirst(6)), let app {
      for m in presentedModals(app) { if case .popup(let b, _) = m, b.id.rawValue == raw { return b } }
      return nil
    }
    guard let app, let t = tab(tabID) else { return nil }
    return app.runtime.browser(for: t)
  }

  func e2eHTMLFullscreenWindow(tabID: String) -> NSWindow? {
    guard let app else { return nil }
    return app.services.windows.open.lazy.flatMap(\.htmlFullscreenWindows)
      .first { $0.tab.id == UUID(uuidString: tabID) && !$0.state.isEnding }?.window
  }

  func e2ePageView(tabID: String) -> NSView? {
    guard let root = e2eBrowser(tabID: tabID)?.view else { return nil }
    func find(_ v: NSView) -> NSView? {
      if NSStringFromClass(type(of: v)).contains("MockPageView") { return v }
      for s in v.subviews { if let f = find(s) { return f } }
      return nil
    }
    return find(root) ?? root
  }

  // MARK: Geometry (window coordinates, y up)

  /// Window frames from the top left (DragController's topLeftPoint space) → AppKit window coords. nil when the rect is
  /// past the window's left edge: a hidden sidebar is laid out there (`SidebarContainer`). Above or below the window is
  /// kept (a tile scrolled out of the workspace column, which the tests scroll back into sight).
  private func windowRect(fromTopLeft f: CGRect) -> NSRect? {
    guard let window = e2eMainWindow, let content = window.contentView else { return nil }
    let bounds = content.convert(content.bounds, to: nil)
    guard f.maxX > bounds.minX else { return nil }
    return NSRect(x: f.minX, y: bounds.height - f.maxY, width: f.width, height: f.height)
  }

  private func rowIndex(_ tabID: String) -> Int? {
    // O(1): scans of every row per lookup (O(n²) when a test asks for all rows' frames) ran inside the frame-timed
    // perf loops and were measured as sidebar hitches.
    guard let list = app?.dragController.tabList, list.table != nil, let id = UUID(uuidString: tabID) else { return nil }
    return list.rowIndex(ofTab: id)
  }

  func e2eSidebarRowFrame(tabID: String) -> NSRect? {
    // The row's table: the Main part's or the Side section's (`TabListContainerView`).
    guard let list = app?.dragController.tabList, let i = rowIndex(tabID), let (table, row) = list.place(ofRow: i) else { return nil }
    let r = table.rect(ofRow: row)
    var visible = table.visibleRect
    // Not under its section's label stuck on the part's top edge.
    if let labelBottom = list.stuckLabelBottom(in: table), labelBottom > visible.minY {
      visible.size.height = max(0, visible.maxY - labelBottom)
      visible.origin.y = labelBottom
    }
    guard visible.contains(NSPoint(x: r.midX, y: r.midY)) else { return nil }
    let frame = table.convert(r.intersection(visible), to: nil)
    // A hidden sidebar is laid out past the window's left edge.
    guard frame.maxX > 0 else { return nil }
    return frame
  }

  /// Why `e2eSidebarRowFrame` has no frame, for a failing wait: the list's workspace, the row's index and place, its
  /// table's visible part and whether the table is held through a switch.
  func e2eSidebarRowDiagnosis(tabID: String) -> String {
    guard let list = app?.dragController.tabList else { return "no tab list" }
    let shown = list.workspace.map { $0 === library?.currentWorkspace ? "the current workspace" : "another workspace" } ?? "none"
    guard let i = rowIndex(tabID) else { return "the list shows \(shown); the row isn't in it" }
    guard let (table, row) = list.place(ofRow: i) else { return "the list shows \(shown); row \(i) has no table" }
    let held = (table as? TabListNSTableView)?.holdsContent == true
    return "the list shows \(shown); row \(i) at \(NSStringFromRect(table.rect(ofRow: row))), visible \(NSStringFromRect(table.visibleRect))"
      + "\(held ? ", held through a switch" : ""), in a window \(table.window != nil)"
  }

  /// The column's drop frames as they are now (`SidebarUIState.e2eDropFrames`).
  private var liveDropFrames: SidebarDropFrames? { app?.e2eDropFrames(in: e2eMainWindow) }

  func e2eWorkspaceTileFrame(workspaceID: String) -> NSRect? {
    guard let id = UUID(uuidString: workspaceID), let f = liveDropFrames?.workspaces[id] else { return nil }
    return windowRect(fromTopLeft: f)
  }

  /// Visible part of the scrolling workspace column (window coordinates).
  func e2eWorkspaceListViewport() -> NSRect? {
    liveDropFrames?.workspaceListViewport.flatMap(windowRect(fromTopLeft:))
  }

  /// The on-screen part of a workspace tile (nil when scrolled out of the column).
  func e2eVisibleWorkspaceTileFrame(workspaceID: String) -> NSRect? {
    guard let id = UUID(uuidString: workspaceID), let f = liveDropFrames?.visibleWorkspaceFrame(id) else { return nil }
    return windowRect(fromTopLeft: f)
  }

  func debugDropFrames() -> String {
    guard let app, let content = e2eMainWindow?.contentView else { return "" }
    let f = app.sidebar.dropFrames
    return "content \(content.bounds.size) isFlipped=\(content.isFlipped) tiles(topLeft) \(f.workspaces.values.map { "\($0)" }) plus \(String(describing: f.newWorkspaceButton))"
  }

  func e2eSplitDropTargetFrame() -> NSRect? { app?.sidebar.dropFrames.splitScreen.flatMap(windowRect(fromTopLeft:)) }
  func e2eNewWorkspaceButtonFrame() -> NSRect? { liveDropFrames?.newWorkspaceButton.flatMap(windowRect(fromTopLeft:)) }
  /// The applets section of the current workspace's column (window coordinates).
  func e2eAppletsFrame() -> NSRect? { app?.sidebar.dropFrames.applets.flatMap(windowRect(fromTopLeft:)) }

  func e2eSidebarScrollView() -> NSScrollView? { app?.dragController.tabList?.table?.enclosingScrollView }

  func e2eRevealTab(id: String) async {
    guard let list = app?.dragController.tabList, let i = rowIndex(id) else { return }
    list.scrollRowToVisible(i)
    await settle(0.03)
  }

  func e2eDragProjection() -> E2EDragProjection? {
    guard let d = app?.sidebar.tabDrag else { return nil }
    var target: String?
    if case .workspace(let id) = d.hoveredTarget { target = id.uuidString }
    return E2EDragProjection(draggedTabIDs: d.selectedTabs.map { $0.id.uuidString }, anchorTabID: d.draggedPosition?.tab.id.uuidString,
                             above: d.draggedPosition?.above ?? false, indent: d.draggedIsSubTab, targetWorkspaceID: target,
                             outsideWindow: d.isOutsideWindow)
  }

  /// Haptics the sidebar drags have fired since launch.
  func dragHapticCount() -> Int { app?.dragController.hapticCount ?? 0 }

  /// Hovered non-row target of the in-flight drag ("workspace", "splitScreen", "newWorkspaceButton", …).
  func dragHoveredTarget() -> String? {
    guard let t = app?.sidebar.tabDrag?.hoveredTarget else { return nil }
    switch t {
    case .workspace: return "workspace"
    case .splitScreen: return "splitScreen"
    case .newWorkspaceButton: return "newWorkspaceButton"
    case .emptyArea: return "emptyArea"
    case .createPage: return "createPage"
    case .lockedSection: return "lockedSection"
    case .sideLockedSection: return "sideLockedSection"
    case .applets: return "applets"
    case .folder: return "folder"
    }
  }

  func e2ePresentedPopupTabID() -> String? {
    guard let app else { return nil }
    for m in presentedModals(app).reversed() { if case .popup(let b, _) = m { return "popup:\(b.id.rawValue)" } }
    return nil
  }

  /// The main window's modals, then each mini-window's (a popped-out page's popup shows there).
  private func presentedModals(_ app: AppState) -> [ModalPresenter.Modal] {
    app.modals.all + app.effects.miniWindowTabs.flatMap { app.effects.miniWindows.modals(for: $0.id)?.all ?? [] }
  }

  func e2eMiniWindow(tabID: String) -> NSWindow? {
    NSApp.windows.first { ($0.windowController as? MiniWindowController)?.tab?.id.uuidString == tabID && $0.isVisible }
  }

  func e2eFlushPersistence() async { app?.session.flushSynchronously() }

  // MARK: Drag through the UI track's hook (fallback / comparison only)

  func e2eSimulateDrag(tabID: String, path: [NSPoint]) async -> Bool {
    guard let app, let t = tab(tabID), let content = e2eMainWindow?.contentView else { return false }
    let topLeft = path.map { p -> CGPoint in let c = content.convert(p, from: nil); return CGPoint(x: c.x, y: content.bounds.height - c.y) }
    app.dragController.simulateDrag(tab: t, path: topLeft)
    await settle(0.15)
    return true
  }

  private func settle(_ s: TimeInterval = 0.05) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
}

extension AppState {
  /// The workspace column's drop frames as they are now, for the tests' helpers. Outside a drag the app keeps the frames
  /// it had (`SidebarUIState.dropFramesLive`: a scroll or resize since leaves them where they were, and
  /// `workspaceRowSettingChanged` may have emptied them), so the column's tiles, the column and its "+" are read from
  /// their tagged views (`.e2eFrame`), which follow every layout and scroll. During a drag, and with `--e2e-frames=off`
  /// (no tagged views), the app's own frames; the workspace row's tiles are the row's own. Window top-left
  /// coordinates, as the app's are.
  func e2eDropFrames(in window: NSWindow?) -> SidebarDropFrames {
    var frames = sidebar.dropFrames
    guard !sidebar.dropFramesLive, E2EViewFrames.enabled, let window, let content = window.contentView else { return frames }
    let height = content.bounds.height
    func tagged(_ id: String) -> CGRect? {
      E2EViewFrames.frame(id, in: window, pastLeftEdge: true).map { CGRect(x: $0.minX, y: height - $0.maxY, width: $0.width, height: $0.height) }
    }
    // The tagged views are inside the tiles' and the "+"'s 3 pt padding, as their registered frames are. Regular tiles
    // scroll with the column; special ones are pinned under it.
    for ws in drawnWorkspaces {
      guard let tile = tagged("sidebar.workspaceTile.\(ws.id.uuidString)") else { continue }
      frames.workspaces[ws.id] = tile
      if !ws.isSpecial { frames.scrollingWorkspaceIDs.insert(ws.id) }
    }
    if let column = tagged("sidebar.workspaceColumn") { frames.workspaceListViewport = column }
    if frames.newWorkspaceButton != nil,
       let plus = tagged(frames.newWorkspaceButtonPinned ? "sidebar.newWorkspaceButton.pinned" : "sidebar.newWorkspaceButton") {
      frames.newWorkspaceButton = plus
    }
    return frames
  }
}
