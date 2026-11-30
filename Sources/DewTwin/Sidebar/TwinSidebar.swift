import AppKit
import DewCore

/// The sidebar (Sidebar/SidebarView.swift's `SidebarContainer`, `SidebarView` and `TabColumnView`, in AppKit): docked on
/// the frame, its column 8 pt in from the window's left edge; the workspace column (44 pt + 8), then the page column: the
/// workspace's title, its actions row, and the page list, 8 pt off the column's right and bottom edges. The list is
/// today's (`TabListController` and `TabListContainerView`, made as `TabListTable` makes them); only its rows are the
/// twin's. Hidden, it slides past the window's left edge on the shell's animation.
///
/// Floating (`sidebarPanel`), it's a panel over the page: the frame's glass in the window's corner style with a 1 pt
/// primary 5 % outline and its shadow outside it only, the column inside it below the panel's header. Hidden, it keeps the
/// placement it had on screen (a docked column slides out as the column), and sits past the window's left edge, its
/// shadow too; a placement change while hidden doesn't animate.
///
/// Built so far: the docked column and the floating panel, the workspace column's tiles, the applets, the workspace's
/// title and actions row, the page list, the floating panel's header, the player card, the update card and the crash
/// note. The page column lists the current workspace.
@MainActor
final class TwinSidebar: NSView {
  /// Its controls are in the accessibility tree only while it shows (`place`).
  private var accessibilityShown = false
  override func isAccessibilityElement() -> Bool { false }
  /// The page list with them, as today's once VoiceOver has it built (probed: a scroll area, its table, the
  /// rows and their cells, in them the page, folder and New Page buttons); the pinned New Page row's and stuck labels'
  /// copies stay out (`TwinAnchoredCopy`).
  override func accessibilityChildren() -> [Any]? {
    guard accessibilityShown else { return [] }
    return super.accessibilityChildren()
  }
  private let app: AppState
  private let controller: TabListController
  private let list: TabListContainerView
  private let workspaceTitle: TwinWorkspaceTitle
  private let workspaceColumn: TwinWorkspaceColumn
  private let actionsRow: TwinWorkspaceActions
  /// The page column's parts as one frame (`TabColumnView`'s `.hintAnchor(.sidebarParts)`): the tour's sidebar step
  /// rings them, top to bottom.
  private let hintParts = HintAnchorSpot()
  private var lockedObservation: TwinObservation?
  private let applets: TwinApplets
  private var observation: TwinObservation?
  private var cardObservation: TwinObservation?
  private var workspaceID: UUID?
  /// The floating panel's glass and outline, and its shadow on the page.
  private let panelBackground: TwinFloatingPanel
  private let panelShadow = TwinCardShadow(style: .floatingSidebar)
  /// The panel's header: the stoplights, the toggle and Lazy Search.
  private let panelHeader: TwinPanelHeader
  private var headerShown: Bool?
  private enum Placement { case docked, floating }
  /// `SidebarContainer`'s placement when last on screen, and whether it was on screen at the last placing.
  private var shownPlacement: Placement?
  private var wasShown = true
  /// Where the column is inside this view (below a floating panel's header).
  private var columnRect = CGRect.zero
  /// On the window's right (`ShellGeometry.Input.sidebarOnRight`): mirrored, the workspace tiles on the outer edge.
  private var onRight = false
  /// The player card under the column, and one on its way out.
  private var nowPlaying: TwinNowPlayingCard?
  private var shownCardID: UUID?
  /// "Update ready" under the list while a downloaded update waits for the restart, or the note after a crash before it.
  private var updateCard: NSView?
  private var shownCard: String?
  /// The curve the next layout's moves run on (a card coming, going or growing), nil otherwise.
  private var layoutMotion: Animation?
  /// Dragged narrower than its narrowest (its divider, down to nothing): what doesn't fit is cut at the column's edge on
  /// the page's side (the mask; the left one with the sidebar on the right), kept through the slide away when let go
  /// there, until it's shown again. Only that edge: the applets reach above the column, which stays as it is.
  private var clipsNarrow = false
  private let narrowMask: CALayer = {
    let mask = CALayer()
    mask.backgroundColor = NSColor.black.cgColor
    return mask
  }()
  /// Room the mask leaves past its other edges (the top, the bottom and the window's).
  private static let narrowMaskOutset: CGFloat = 40
  /// On screen (not hidden past the window's edge).
  var isShownOnScreen: Bool { wasShown }
  /// `.disabled(parked && !shown)`: 0.6 s after it slid away (`.fastSnap`, or `.slowSmooth` with focus mode) its controls
  /// leave the keyboard loop (`TwinSidebar.isParked(_:)`), and the keyboard focus leaves them.
  private(set) var isParked = false
  private var parkWork: DispatchWorkItem?

  /// Whether `view` is in a sidebar parked past the window's edge (no keyboard focus for it).
  static func isParked(_ view: NSView) -> Bool {
    var next = view.superview
    while let ancestor = next {
      if let sidebar = ancestor as? TwinSidebar { return sidebar.isParked }
      next = ancestor.superview
    }
    return false
  }

  /// Sliding out: past the edge it's going to, and the slide's turn (a later one, or showing again, makes its end a
  /// no-op).
  private var slidingOut: (to: CGRect, generation: Int)?
  private var slideOutGeneration = 0
  private static let slideKeyPath = "sublayerTransform.translation.x"

  /// Moves the sidebar to `target`. Sliding out, its frame stays where it shows and what's in it is translated past the
  /// edge on the render server (`sublayerTransform`, as today's side card slides); the frame goes there once the slide
  /// is over. Set past the edge at once, as the other motions here are, every label in it drew blank for the whole
  /// slide (a view outside the window draws nothing: its `visibleRect` is empty) while the images kept theirs: closing
  /// left only icons (with the sidebar on the left too). Shown again mid-slide, it comes back from where it shows on
  /// the new motion.
  private func move(to target: CGRect, shown: Bool, animation: Animation?) {
    guard let layer else { return TwinLayerMotion.set(self, frame: target, animation: animation) }
    if !shown, wasShown || slidingOut != nil {
      if let out = slidingOut, out.to == target { return }
      if let animation, AnimationPolicy.app.enabled, target.size == frame.size, target.minY == frame.minY {
        slideOutGeneration &+= 1
        let generation = slideOutGeneration
        slidingOut = (target, generation)
        TwinLayerMotion.set(layer, Self.slideKeyPath, to: target.minX - frame.minX, animation: animation)
        let motion = animation.caAnimation(keyPath: Self.slideKeyPath, in: layer)
        let seconds = motion.duration / Double(motion.speed == 0 ? 1 : motion.speed)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.05) { [weak self] in
          guard let self, self.slidingOut?.generation == generation else { return }
          self.endSlideOut()
        }
        return
      }
    }
    if slidingOut != nil {
      slidingOut = nil
      TwinLayerMotion.set(layer, Self.slideKeyPath, to: 0, animation: shown ? animation : nil)
    }
    TwinLayerMotion.set(self, frame: target, animation: animation)
  }

  /// The slide out is over (or cut short): the frame past the edge, no translation, in one transaction (nothing moves on
  /// screen).
  private func endSlideOut() {
    guard let out = slidingOut, let layer else { return }
    slidingOut = nil
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    TwinLayerMotion.set(layer, Self.slideKeyPath, to: 0, animation: nil)
    TwinLayerMotion.set(self, frame: out.to, animation: nil)
    CATransaction.commit()
  }

  /// Sliding out it takes no clicks: its frame still stands where it showed.
  override func hitTest(_ point: NSPoint) -> NSView? {
    slidingOut == nil ? super.hitTest(point) : nil
  }

  private func setParked(_ parked: Bool) {
    parkWork?.cancel()
    parkWork = nil
    guard parked else {
      // Every glass in the sidebar turns its backdrop on now, before the slide in (today's `maxGlassParked`).
      if isParked { isParked = false; NotificationCenter.default.post(name: TwinMaxGlass.parkingDidChange, object: self) }
      isParked = false
      return
    }
    let work = DispatchWorkItem { [weak self] in
      guard let self, !self.wasShown else { return }
      self.isParked = true
      // Every glass in the parked sidebar turns its backdrop off (`TwinMaxGlassView`, today's `maxGlassParked`).
      NotificationCenter.default.post(name: TwinMaxGlass.parkingDidChange, object: self)
      if let window = self.window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: self) {
        window.makeFirstResponder(nil)
      }
    }
    parkWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
  }
  private var hoverArea: NSTrackingArea?
  /// How far a hidden panel goes past the window's edge (`FloatingSidebarShadow.reach`).
  static let shadowReach: CGFloat = 48
  /// The workspace row option (Group2): the swipe view that carries the column (its views move into its live column), the
  /// title that drops the row, and the row over the column at the controller's frame. Made while the option is on.
  private var swipeView: TwinWorkspaceSwipeView?
  private var rowTitle: TwinWorkspaceRowTitle?
  private var rowView: TwinWorkspaceRowView?
  /// Where the column's views are laid out from: the swipe view's live column with the row on, else this view.
  private var columnHost: NSView { swipeView?.live ?? self }
  private var columnOrigin: CGPoint { swipeView?.frame.origin ?? .zero }
  /// With the workspace row on, its corners under the column (SidebarView's bottom `HStack`): All workspaces in the
  /// bottom-left one, the "+" with its create menu in the bottom-right one (after Arc's: out of the row).
  /// Made while the option is on; shown while there's a workspace.
  private var cornerAllWorkspaces: TwinAllWorkspacesButton?
  private var cornerCreate: SidebarCreateButton?
  /// The special workspaces (Shared with me) between the two corners, as one centred group (`SidebarBottomWorkspaceButton`,
  /// 2026-11-16): they come and go, and there may be more than one.
  private var bottomWorkspaces: [TwinSidebarBottomWorkspaceButton] = []
  private var bottomObservation: TwinObservation?
  /// This window has a workspace to list (`updateWorkspace`): the corner buttons show only then.
  private var hasWorkspace = false
  /// The workspace row on with no workspace yet (SidebarView's `else if row`): the column's "+" was the way to make one, so
  /// a pinned "+" sits at the column's top-left. Made while it shows.
  private var pinnedPlus: TwinPinnedNewWorkspaceButton?

  init(app: AppState) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("sidebar.init", launchTally) }
    self.app = app
    controller = TabListController(app: app, palette: app.palette)
    let (scroll, table) = Self.makeList(controller)
    let (sideScroll, sideTable) = Self.makeList(controller)
    list = TabListContainerView(scroll: scroll, sideScroll: sideScroll)
    workspaceTitle = TwinWorkspaceTitle(app: app)
    workspaceColumn = TwinWorkspaceColumn(app: app)
    actionsRow = TwinWorkspaceActions(app: app)
    applets = TwinApplets(app: app)
    panelBackground = TwinFloatingPanel(app: app)
    panelHeader = TwinPanelHeader(app: app)
    controller.table = table
    controller.sideTable = sideTable
    controller.container = list
    // The list's pointer area is the container's, not its tables' (today's `trackPointer(in: container)`): while a switch
    // holds a table's rows its `visibleRect` is empty (`TabListNSTableView.holdsContent`), which emptied a table's area.
    controller.trackPointer(in: list)
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(panelShadow)
    addSubview(panelBackground)
    addSubview(workspaceColumn)
    addSubview(applets)
    addSubview(hintParts)
    HintAnchors.tag(hintParts, .sidebarParts)
    addSubview(workspaceTitle)
    addSubview(actionsRow)
    addSubview(list)
    addSubview(panelHeader)
    // (The window's list is `app.dragController.tabList` once it's laid out: `layout()`.)
    TabListController.listen(controller)  // `tabRow.row.<page>` from this window's list (UIAnchors.resolvers)
    E2EViewFramesTwin.anchor(self, "sidebar")  // today's uiAnchor sidebar on SidebarContainer
    observation = TwinObservation(value: { [weak self] in self?.readListed() ?? Listed() }, changed: { [weak self] _ in
      self?.updateWorkspace()
    })
    // What the layout places (the row, the applets' room, the fixed Tidy and Clear row and the room under the title, which
    // follow the Locked section's setting and what's in the list), read here and kept: `layout()` reads only `shown`.
    shown = readShown()
    lockedObservation = TwinObservation(value: { [weak self] in self?.readShown() ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = self.readShown()
      self.needsLayout = true
    })
    cardObservation = TwinObservation(read: { [weak self] in
      _ = self?.app.nowPlaying.cardID
      _ = self?.app.nowPlaying.tab?.id
      _ = self?.app.readyUpdateVersion
      _ = self?.app.services.updateCardState
      _ = self?.app.services.updateCardAnswering
      _ = self?.app.crashNote
      _ = self?.app.hints?.footerCard
    }, changed: { [weak self] _ in
      self?.updateNowPlaying()
      self?.updateUpdateCard()
    })
    // As the window opens: in place, no entrance.
    updateNowPlaying(animated: false)
    updateUpdateCard(animated: false)
    updateWorkspace()
    E2EViewFramesTwin.tag(self, "sidebar")
    // A link or a file dropped on the page list from another app (or a page) opens it as a page (`TabListTable`'s
    // `.onDrop(of: [.url, .fileURL])`).
    // Pointer action: sidebar-drop
    registerForDraggedTypes([.URL, .fileURL])
  }

  // MARK: Links and files dropped on the list

  /// Over the page list: a copy (no lit target, as today's `isTargeted: nil`).
  private func externalDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard accessibilityShown, !list.isHiddenOrHasHiddenAncestor else { return [] }
    let point = convert(sender.draggingLocation, from: nil)
    return list.convert(list.bounds, to: self).contains(point) ? .copy : []
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { externalDrop(sender) }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { externalDrop(sender) }

  /// Each link or file a page in the listed workspace, shown.
  // Pointer action: sidebar-drop
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard externalDrop(sender) != [] else { return false }
    let workspace = Self.columnWorkspace(app)
    // Agents' pages are its threads': a link dropped there opens nothing.
    guard workspace?.isAgents != true else { return false }
    let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
    for url in urls { app.actions.createTab(in: workspace, url: url, switchToTab: true) }
    return true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The page list's row pass waiting for the next turn (`TabListController.scheduleRebuild`) runs now: a key opening the
  /// command bar with a new page (⌘T) puts the page's row in the same commit as the bar (`TwinRootView.catchUpForCommandBar`).
  func flushPendingRows() { controller.flushPendingRebuild() }

  /// A row pass is waiting (the command bar's commit lines, `TwinCommandBarCommits`).
  var hasPendingRows: Bool { controller.hasPendingRebuild }

  /// SidebarView's `titleToActions`: the title's pill 10 pt above the line's 22 pt row (the line 21 pt under the pill, 33
  /// under the title's icon), or Main's label next to a Side section.
  static let titleToActions: CGFloat = 21 - 22 / 2
  /// SidebarView's `titleToFirstPage`: the title's pill 10 pt above a first locked page's (33 pt icon to icon).
  static let titleToFirstPage: CGFloat = 10
  /// SidebarView's `appletsToTitle` and `actionsToFirstPage`: the gaps Tips' line from the workspaces crosses the sidebar
  /// in (`HintPresenter.clearHeight`). The applets 23 pt above the title's pill, so its icon is 33 pt under the pinned
  /// pages, as far as from the line or the first locked page's icon under it (2026-11-29).
  static let appletsToTitle: CGFloat = 23
  static let actionsToFirstPage: CGFloat = 8
  /// SidebarView's `rowTopExtra`: with the workspace row on, the column 3 pt lower under the top bar (the buttons about
  /// half as far from the pinned pages as the title is; 2026-11-29).
  static let rowTopExtra: CGFloat = 3

  /// SidebarView's `titleToList(of:)`: the room under the title's pill to the list. 10 pt to the line or to Main's
  /// label (next to a Side section); 10 pt less the row's own 2 pt above its pill to a first locked page, or to the New
  /// Page button of a workspace without pages, or to its unused New Page in the button's place. From the model, so it
  /// doesn't change when a drag brings Main's label.
  static func titleToList(of workspace: Workspace) -> CGFloat {
    let toRow = titleToFirstPage - (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2
    // The hub's list starts with New chat, as far from the title as an empty workspace's New Page.
    if workspace.isAgents { return toRow }
    let hasMain = !workspace.primaryTabs.isEmpty || !workspace.folders.isEmpty
    let hasSide = !workspace.secondaryTabs.isEmpty
    // An empty workspace's unused New Page is in its button's place, as far from the title (`loneFreshNewPage`).
    if !hasMain && !hasSide || SidebarRowsBuilder.showsLoneFreshNewPage(workspace) { return toRow }
    if hasMain && hasSide { return titleToActions }
    return LockedSection.isShown(in: workspace) ? toRow : titleToActions
  }

  /// The workspace the page column lists: the current one.
  static func columnWorkspace(_ app: AppState) -> Workspace? { app.currentWorkspace }

  /// Which workspaces the column lists and the row option (`updateWorkspace` hands them to the column's views).
  private struct Listed: Equatable {
    var current: UUID?
    var column: UUID?
    var rowOn = false
  }

  private func readListed() -> Listed {
    Listed(current: app.currentWorkspace?.id, column: Self.columnWorkspace(app)?.id, rowOn: app.workspaceRow.isOn)
  }

  /// What `layout()` reads, read in its observation (`lockedObservation`) and kept.
  private struct Shown: Equatable {
    var rowOn = false
    var rowFrame = CGRect.zero
    /// The applets show, and how many there are (their grid's height).
    var showsApplets = false
    var appletCount = 0
    /// The Locked section (Classic sidebar off), and then the room under the title to the list.
    var lockedSection = false
    var titleToList: CGFloat = 10  // `titleToActions`
    /// Full screen (the floating panel's header has no stoplights' room to slide from).
    var fullScreen = false
  }

  private var shown = Shown()

  private func readShown() -> Shown {
    let workspace = Self.columnWorkspace(app)
    // With Classic sidebar on, the line with Tidy and Clear is a row above the list, never over the Agents hub's
    // (`TabColumnView.showsActionsAboveList`): its rows are threads, which neither tidies nor clears.
    // The hub's title then keeps `titleToList` from its list, as with the Locked section.
    let locked = app.preferences.lockedSectionEnabled || workspace?.isAgents == true
    var shown = Shown(rowOn: app.workspaceRow.isOn, rowFrame: app.workspaceRow.rowFrame, lockedSection: locked)
    shown.fullScreen = app.isFullScreen
    if let workspace, app.actions.showsApplets(in: workspace) {
      shown.showsApplets = true
      shown.appletCount = app.library.applets(for: workspace).count
    }
    // (What `titleToList` reads matters only with the Locked section, as today's body reads it only then.)
    if locked { shown.titleToList = workspace.map { Self.titleToList(of: $0) } ?? Self.titleToActions }
    return shown
  }

  private func updateWorkspace() {
    shown = readShown()
    hasWorkspace = app.currentWorkspace != nil
    if let workspace = Self.columnWorkspace(app) {
      SwitchCost.measure("sidebar.update") {
        controller.setWorkspace(workspace)
        // Here, as today's `TabListTable.updateNSView`: the window's current workspace changed with the list's own staying
        // (a page clicked in a workspace listed on hover becomes current; a swipe's hand-over), and the rows in view take
        // it from their cells (`rowsTakeCurrentWorkspace`; `Listed.current` wakes this).
        controller.rowsTakeCurrentWorkspace(app.currentWorkspace)
      }
      applets.show(workspace)
      // Its line: another workspace's while it's listed (nil is the current one's).
      actionsRow.workspace = workspace === app.currentWorkspace ? nil : workspace
    }
    syncRow()
    syncPinnedPlus()
    needsLayout = true
    finishListSwitch()
  }

  /// A workspace switch holds the list's rows until the list is laid out at the new workspace's size, where its kept row
  /// views are given the rows in view where it ends up (`TabListController.setWorkspace` → `finishSwitchScroll`). Today's
  /// list is laid out in the same pass as its `updateNSView` (SwiftUI lays out the representable right after updating
  /// it), so nothing else runs while the rows are held. The twin's switch comes in the update cycle's flush, and the
  /// window's own layout came only after the rest of the flush, its constraint pass and, after a run loop's exit, the next
  /// event: a held table tiled or scrolled in between (a long list scrolled far down taking a short one's rows, the pinned
  /// New Page row or the Side section's top moving) put every row view out of its empty visible rect and into the reuse
  /// queue, so none was given its new row in place and every row in view left the window and joined it again
  /// (UISidebarSwitchRowsTests, the long and short workspaces: 114 joined over 6 switches). So the column is laid out
  /// here, as today's is, from what `shown` now holds; nothing when no switch is waiting or the list has no window (the
  /// switch's own next-turn finish covers that).
  private func finishListSwitch() {
    guard window != nil, controller.tables.contains(where: { ($0 as? TabListNSTableView)?.holdsContent == true }) else { return }
    layoutSubtreeIfNeeded()
  }

  /// `else if row { NewWorkspaceButton(hasWorkspaces: false, pinned: true) }`: only with the row on and no workspace; gone,
  /// it lets go of the "+" drop target (its `viewDidMoveToWindow`).
  private func syncPinnedPlus() {
    let wanted = app.workspaceRow.isOn && app.currentWorkspace == nil
    guard wanted != (pinnedPlus != nil) else { return }
    if wanted {
      let plus = TwinPinnedNewWorkspaceButton(app: app)
      addSubview(plus, positioned: .below, relativeTo: panelHeader)
      pinnedPlus = plus
    } else {
      pinnedPlus?.removeFromSuperview()
      pinnedPlus = nil
    }
  }

  /// `DEW_WS_COLUMN_KEPT=1`: with the workspace row on, the workspace column stays in the window hidden, as before.
  /// Off (the default): it leaves the window while the row is on and comes back when it's turned off, as today's sidebar
  /// has no column with the row on (`SidebarView`'s `if !row { WorkspaceListView() }`).
  static let workspaceColumnKept = ProcessInfo.processInfo.environment["DEW_WS_COLUMN_KEPT"] == "1"

  /// The workspace row option: on, the column's views (applets to the list, and the update card) move into the swipe view's
  /// live column and the row's title takes the workspace title's place, the row lying over the column; off, back here.
  /// The workspace column leaves the window while the row is on (`workspaceColumnKept`).
  private func syncRow() {
    let on = app.workspaceRow.isOn
    guard on != (swipeView != nil) else { return }
    let row: WorkspaceRowController = app.workspaceRow
    let column: [NSView] = [applets, actionsRow, list] + (updateCard.map { [$0] } ?? [])
    if on {
      // The column's title leaves below: its settings popover closes first, quietly, or AppKit's close for the move would
      // cancel a new workspace still being named; the row's title shows them again (`anchorWillLeave`).
      workspaceTitle.settingsAnchorWillLeave()
      let swipe = TwinWorkspaceSwipeView(app: app, swipe: row.swipe)
      let title = TwinWorkspaceRowTitle(app: app)
      let view = TwinWorkspaceRowView()
      addSubview(swipe, positioned: .above, relativeTo: workspaceColumn)
      for part in column { swipe.live.addSubview(part) }
      swipe.live.addSubview(title, positioned: .below, relativeTo: actionsRow)
      workspaceTitle.removeFromSuperview()
      addSubview(view, positioned: .below, relativeTo: panelHeader)
      swipeView = swipe
      rowTitle = title
      rowView = view
      row.sidebarAnchor = self
      row.swipe.view = swipe
      view.install(app: app, controller: row)
      row.view = view
      let all = TwinAllWorkspacesButton(app: app, compact: true)
      let create = SidebarCreateButton(app: app)
      create.sidebarShown = wasShown
      addSubview(all, positioned: .below, relativeTo: panelHeader)
      addSubview(create, positioned: .below, relativeTo: panelHeader)
      cornerAllWorkspaces = all
      cornerCreate = create
      bottomObservation = TwinObservation(value: { [weak self] in self?.readBottomWorkspaces() ?? [] }, changed: { [weak self] _ in
        self?.syncBottomWorkspaces()
      })
      syncBottomWorkspaces()
      if !Self.workspaceColumnKept {
        // Hidden first, as `layout()` hides it with the row on: its "+" lets go of the drop target and its tiles' reported
        // frames go (`TwinWorkspaceColumn.isHidden`); then out of the window, with its tiles, layers and tracking areas.
        workspaceColumn.isHidden = true
        workspaceColumn.removeFromSuperview()
      }
    } else {
      // Back where it was made (just above the panel's background, under the rest), before the column's views come back;
      // `layout()` shows it.
      if workspaceColumn.superview !== self { addSubview(workspaceColumn, positioned: .above, relativeTo: panelBackground) }
      // Gone: the create menu closes and the "+" lets go of its drop target (its `viewDidMoveToWindow`).
      cornerAllWorkspaces?.removeFromSuperview()
      cornerCreate?.removeFromSuperview()
      cornerAllWorkspaces = nil
      cornerCreate = nil
      bottomObservation?.cancel()
      bottomObservation = nil
      for button in bottomWorkspaces { button.stop(); button.removeFromSuperview() }
      bottomWorkspaces = []
      rowView?.uninstall()
      rowView?.removeFromSuperview()
      swipeView?.uninstall()
      if row.swipe.view === swipeView { row.swipe.view = nil }
      for part in column { addSubview(part, positioned: .below, relativeTo: panelHeader) }
      // The same for the row's title, before the column's comes back and shows them.
      rowTitle?.settingsAnchorWillLeave()
      addSubview(workspaceTitle, positioned: .below, relativeTo: actionsRow)
      rowTitle?.removeFromSuperview()
      swipeView?.removeFromSuperview()
      swipeView = nil
      rowTitle = nil
      rowView = nil
    }
  }

  /// Places the sidebar (SidebarContainer's body): docked, its column; floating, the panel; hidden, past the window's left
  /// edge with its shadow, keeping the placement it had on screen.
  func place(_ geometry: ShellGeometry, motion: Animation?) {
    let shown = geometry.input.sidebarVisible
    // Its side from the geometry it's laid out with (SidebarContainer's `onRight`).
    let onRight = geometry.input.sidebarOnRight
    self.onRight = onRight
    let current: Placement = geometry.sidebarPanel == nil ? .docked : .floating
    let placement = shown ? current : (shownPlacement ?? current)
    // `.transaction(value: placement)`: a placement swapped while off screen doesn't animate.
    let placementChanged = placement != (shownPlacement ?? placement)
    // The slide in from past the edge keeps its curve; only what the new placement changes (its frame, its panel) is put
    // there at once, off screen, first: the twin dropped the whole motion and the sidebar popped in where today's slides.
    let slide = motion
    let motion = placementChanged && !wasShown ? nil : motion
    let panel: CGRect? = placement == .floating ? geometry.floatingSidebarPanel : nil
    let column = placement == .floating ? geometry.floatingSidebarColumn : geometry.dockedSidebarColumn
    let frame = panel ?? column
    placeHeader(geometry, panel: panel, motion: motion)
    panelHeader.panelShown = shown && panel != nil
    // Hidden: past the window's edge (its own side's), its shadow too.
    let hiddenX = onRight ? geometry.input.windowSize.width + Self.shadowReach : -(frame.maxX + Self.shadowReach)
    let x = shown ? frame.minX : hiddenX
    if placementChanged && !wasShown {
      endSlideOut()
      TwinLayerMotion.set(self, frame: CGRect(x: hiddenX, y: frame.minY, width: frame.width, height: frame.height), animation: nil)
    }
    move(to: CGRect(x: x, y: frame.minY, width: frame.width, height: frame.height), shown: shown, animation: slide)
    // Below the narrowest width the parts at their fixed sizes no longer fit: the workspace row's corners, the applets and
    // the title stuck out of the narrow column over the page while dragging it shut (report, 30 Nov).
    if shown { clipsNarrow = placement == .docked && frame.width < Metrics.sidebarMinWidth }
    if clipsNarrow {
      let outset = Self.narrowMaskOutset
      let cut = CGRect(x: onRight ? 0 : -outset, y: -outset, width: frame.width + outset, height: frame.height + 2 * outset)
      if layer?.mask !== narrowMask {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        narrowMask.frame = cut
        CATransaction.commit()
        layer?.mask = narrowMask
      }
      // On the sidebar's own curve: the release's spring widens it while it slides away.
      TwinLayerMotion.set(narrowMask, frame: cut, animation: slide)
    } else if layer?.mask === narrowMask {
      layer?.mask = nil
    }
    columnRect = CGRect(x: column.minX - frame.minX, y: column.minY - frame.minY, width: column.width, height: column.height)
    // Moved without a new size (hidden past the window's edge, shown again, or docked to floating at one width): no
    // layout comes, so the sidebar's frame is reported here, as today's app's global frame follows its offset.
    reportFrame()
    let radius = geometry.sidebarPanelCornerRadius
    panelBackground.isHidden = panel == nil
    panelShadow.isHidden = panel == nil
    if panel != nil {
      let local = CGRect(origin: .zero, size: frame.size)
      panelBackground.cornerRadius = radius
      TwinLayerMotion.set(panelBackground, frame: local, animation: motion)
      panelShadow.frame = local
      // `FloatingSidebarShadow`'s room: the inset to the window's left and bottom edges, round its rounded corner, where
      // the shadow fades to nothing (design rule G9).
      let inset = ShellGeometry.floatingSidebarInset
      panelShadow.show([TwinCardShadow.Card(rect: local, cornerRadius: radius, coverRadius: radius)],
                       fade: TwinShadowFade(leading: inset, bottom: inset, cornerRadius: app.layout.windowCornerRadius), animation: motion)
    }
    isHidden = false
    // Today's sidebar is no element of its own: its controls sit straight in the window's tree;
    // slid away, it shows none.
    accessibilityShown = shown
    // `onChange(of: shown)`.
    if wasShown != shown {
      setParked(!shown)
      if !shown {
        // `place` runs in the window's layout: what hiding changes runs just after it (`onChange(of: shown)`), so nothing
        // it reads joins that layout's tracking.
        let pointerOn = window.map { frameContainsPointer($0) } ?? false
        DispatchQueue.main.async { [weak self] in
          guard let self, !self.wasShown else { return }
          if pointerOn { DewToolTipCenter.shared.dismissAll() }
          self.app.sidebar.renamingTabID = nil
          self.app.sidebar.hoveringCleanUp = false
          self.app.sidebar.hoveringLockDropArea = false
          self.app.sidebar.hoveringLockDropTooltip = false
          // No exit comes when the sidebar slides away from under a still pointer: it would come back grown.
          self.nowPlaying?.setHovering(false)
        }
      }
    }
    wasShown = shown
    // `sidebarShown`: the create menu waits for the sidebar and goes with it.
    cornerCreate?.sidebarShown = shown
    if !shown {
      cornerCreate?.resetHover()
      cornerAllWorkspaces?.resetHover()
      for button in bottomWorkspaces { button.resetHover() }
    }
    if shown { shownPlacement = current }
    // SidebarView's frame and the column in it move on the change's curve (locking or floating the panel on screen), with
    // the panel's own frame: not at their end while it morphs. Only when what's inside changes (its size, the column's
    // place in it, the placement): a slide only moves the sidebar, and laying its whole subtree out again on every shell
    // layout was most of the toggle's one commit (a symbolicated trace: place 9 of layoutShell's 15 ms).
    let inside = InsideKey(size: frame.size, column: columnRect, placement: placement, onRight: onRight)
    if inside != laidInside {
      laidInside = inside
      relayout(motion)
    }
    // A slide lays nothing out inside: the applets' and the pinned "+"'s drop frames follow the sidebar here.
    applets.reportDropFrame()
    pinnedPlus?.reportDropFrameSoon()
  }

  /// What the sidebar's insides are laid out for: a change lays them out again, a slide alone doesn't.
  private struct InsideKey: Equatable {
    var size: CGSize
    var column: CGRect
    var placement: Placement
    var onRight: Bool
  }
  private var laidInside: InsideKey?

  /// `TopBarLeftSegment(floating: true)` heads the panel. Locking the panel hands the header to the top bar's over the
  /// docked column, whose stoplights sit 8 pt further left: this one fades out on its way there (and in from there).
  private func placeHeader(_ geometry: ShellGeometry, panel: CGRect?, motion: Animation?) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("sidebar.header", launchTally) }
    let shows = panel != nil
    if let panel {
      let inset = panel.minY - geometry.topBar.minY
      let height = max(0, geometry.topBar.maxY - panel.minY)
      panelHeader.place(rowTop: TwinTopBar.rowTop(geometry) - inset, minX: panel.minX, mirrored: onRight,
                        outset: geometry.input.windowSize.width - panel.maxX)
      panelHeader.frame = CGRect(x: 0, y: 0, width: panel.width, height: height)
    }
    guard shows != headerShown else { return }
    let first = headerShown == nil
    headerShown = shows
    panelHeader.isHidden = false
    // On the right it only fades (`.transition(.opacity)`): no stoplights to hand over.
    let away = shown.fullScreen || onRight ? 0 : TwinTopBar.stoplightsInset - TwinTopBar.cardStoplightsInset
    let animation = first ? nil : motion
    TwinLayerMotion.set(panelHeader.layer!, "opacity", to: shows ? 1 : 0, animation: animation)
    TwinLayerMotion.replace(panelHeader.layer!, "transform.translation.x", to: shows ? 0 : away, animation: animation)
    // Gone from the keyboard and the pointer once it's out.
    panelHeader.isHiddenWhenOut = !shows
  }

  /// `NowPlayingSlot`: the window's page of the moment's card slides up from the bottom edge, fading in, and pushes the
  /// list up; another page's slides in as a new one; gone, it slides back down (fastSnap, with the column).
  private func updateNowPlaying(animated: Bool = true) {
    let controller = app.nowPlaying!
    let id = controller.card != nil && controller.tab != nil ? controller.cardID : nil
    guard id != shownCardID else { return }
    shownCardID = id
    let motion = animated ? AnimationPolicy.app(.fastSnap) : nil
    if let old = nowPlaying {
      nowPlaying = nil
      old.onHeightChange = nil
      let drop = old.frame.offsetBy(dx: 0, dy: old.frame.height + 8 + TwinSidebar.cardBottomInset)
      TwinLayerMotion.set(old, frame: drop, animation: motion)
      TwinLayerMotion.set(old.layer!, "opacity", to: 0, animation: motion)
      DispatchQueue.main.asyncAfter(deadline: .now() + (motion == nil ? 0 : 0.6)) { [weak old] in
        guard let old, old.layer?.opacity == 0 else { return }
        old.removeFromSuperview()
      }
    }
    if let id, let tab = controller.tab {
      let card = TwinNowPlayingCard(app: app, tab: tab, cardID: id)
      card.onHeightChange = { [weak self] motion in self?.relayout(motion) }
      addSubview(card)
      nowPlaying = card
      // From below its place, faded out.
      let place = cardFrame(card)
      card.frame = place.offsetBy(dx: 0, dy: place.height + 8 + TwinSidebar.cardBottomInset)
      card.layer?.opacity = 0
      card.layoutSubtreeIfNeeded()
      TwinLayerMotion.set(card.layer!, "opacity", to: 1, animation: motion)
    }
    relayout(motion)
  }

  /// `TabColumnView`'s card: the note after a crash (not built yet), else a downloaded update's card until the restart,
  /// else the tip strip a compact hint docks here (`SidebarTipCardView`, this window's only). One card at a time. It
  /// pushes the list up and takes the bottom place, sliding up from the bottom edge and fading in (fastSnap); the tip
  /// strip fades in and out in place (`.transition(.opacity)`).
  private func updateUpdateCard(animated: Bool = true) {
    let note = app.crashNote
    let version = note == nil ? app.readyUpdateVersion : nil
    let tip = note == nil && version == nil ? app.hints?.footerCard.flatMap { card in
      card.windowNumber == app.window?.windowNumber ? card : nil
    } : nil
    let key = note.map { "note:\($0.kind):\($0.runLaunchedAt.timeIntervalSince1970)" } ?? version.map { "update:\($0)" }
      ?? tip.map { "tip:\($0.token)" }
    // The same tip just learned: its ✓ fills in place.
    if let tip, let card = updateCard as? TwinSidebarTipCard { card.setMastered(tip.mastered) }
    guard key != shownCard else { return }
    shownCard = key
    let motion = animated ? AnimationPolicy.app(.fastSnap) : nil
    if let old = updateCard {
      updateCard = nil
      // (The tip strip only fades.)
      if !(old is TwinSidebarTipCard) {
        TwinLayerMotion.set(old, frame: old.frame.offsetBy(dx: 0, dy: old.frame.height + 8), animation: motion)  // in its own host
      }
      TwinLayerMotion.set(old.layer!, "opacity", to: 0, animation: motion)
      DispatchQueue.main.asyncAfter(deadline: .now() + (motion == nil ? 0 : 0.6)) { [weak old] in old?.removeFromSuperview() }
    }
    let tipCard: NSView? = tip.map { model in
      TwinSidebarTipCard(app: app, model: model,
                         gotIt: { [weak app] in app?.hints?.footerCardDismissed(model.token) },
                         turnOffTips: { [weak app] in if let app { app.hints?.turnOffTips(in: app) } })
    }
    if let card: NSView = note.map({ TwinCrashNoteCard(app: app, note: $0) }) ?? version.map({ TwinUpdateReadyCard(app: app, version: $0) }) ?? tipCard {
      columnHost.addSubview(card)
      updateCard = card
      let place = updateCardFrame(below: columnBottom)
      card.frame = place.offsetBy(dx: -columnOrigin.x, dy: (card is TwinSidebarTipCard ? 0 : place.height + 8) - columnOrigin.y)
      card.layer?.opacity = 0
      card.layoutSubtreeIfNeeded()
      TwinLayerMotion.set(card.layer!, "opacity", to: 1, animation: motion)
    }
    relayout(motion)
  }

  /// The page column's bottom: above the player card's slot (8 pt over the card), else the slot's bottom.
  private var columnBottom: CGFloat {
    if let card = nowPlaying { return cardFrame(card).minY - 8 }
    let c = columnRect.width > 0 ? columnRect : bounds
    return slotBottom(c)
  }

  /// The corner buttons show (the workspace row on, with a workspace).
  /// What the bottom bar's special workspaces show, read under observation: which, and each one's name, news and whether
  /// it's the current one (its accessibility).
  private struct BottomWorkspace: Equatable {
    var id: UUID
    var title: String
    var badge: Bool
    var current: Bool
    /// Agents: an agent waits on the person, or a chat works (its label says them).
    var needsYou = false
    var working = false
  }

  private func readBottomWorkspaces() -> [BottomWorkspace] {
    WorkspaceRowSlots.special(app).map {
      BottomWorkspace(id: $0.id, title: $0.displayTitle, badge: $0.showBadge, current: $0 === app.currentWorkspace,
                      needsYou: $0.agentsNeedYou, working: $0.isAgents && !$0.isGrayedOut)
    }
  }

  /// One button per special workspace this window draws, kept by id, in their order.
  private func syncBottomWorkspaces() {
    let special = WorkspaceRowSlots.special(app)
    var old = Dictionary(bottomWorkspaces.map { ($0.workspace.id, $0) }, uniquingKeysWith: { first, _ in first })
    var next: [TwinSidebarBottomWorkspaceButton] = []
    for workspace in special {
      let button = old.removeValue(forKey: workspace.id) ?? {
        let made = TwinSidebarBottomWorkspaceButton(app: app, workspace: workspace)
        addSubview(made, positioned: .below, relativeTo: panelHeader)
        return made
      }()
      button.refreshAccessibility()
      next.append(button)
    }
    for gone in old.values { gone.stop(); gone.removeFromSuperview() }
    bottomWorkspaces = next
    needsLayout = true
  }

  private var showsCorners: Bool { cornerAllWorkspaces != nil && hasWorkspace }

  /// Where the column and the player card under it end: 6 pt above the workspace row's corner buttons (their 35 pt row,
  /// `SidebarCornerButton.cell`, on the column's 8 pt bottom margin), else the margin.
  /// The page column's left edge and width in `c` (SidebarView's HStack): 8 pt in, after the workspace column (44 pt + 8)
  /// on the left; mirrored with the sidebar on the right, the workspace column on the window's outer edge
  /// (2026-11-24), 8 pt in from it.
  private func pageColumn(_ c: CGRect) -> (left: CGFloat, width: CGFloat) {
    let tiles: CGFloat = shown.rowOn ? 0 : Metrics.workspaceTilePitch + 8
    let left = c.minX + 8 + (onRight ? 0 : tiles)
    return (left, max(0, c.maxX - 8 - (onRight ? tiles : 0) - left))
  }

  private func slotBottom(_ c: CGRect) -> CGFloat {
    showsCorners ? c.maxY - 8 - SidebarCornerButton.cell - 6 : c.maxY - 8
  }

  /// The update card, at the column's bottom (2 pt over it, level with the last workspace tile, with no player card and
  /// no workspace row).
  private func updateCardFrame(below bottom: CGFloat) -> CGRect {
    let c = columnRect.width > 0 ? columnRect : bounds
    let (left, width) = pageColumn(c)
    let inset = shown.rowOn || nowPlaying != nil ? 0 : Self.cardBottomInset
    let height = (updateCard as? TwinCrashNoteCard)?.height(for: width)
      ?? (updateCard as? TwinSidebarTipCard).map { TwinSidebarTipCard.height($0.model, width: width) } ?? TwinUpdateReadyCard.height
    return CGRect(x: left, y: bottom - inset - height, width: width, height: height)
  }

  /// Under the list, the slot's room above it: 8 pt, level with the last workspace tile (2 pt over the column's
  /// 8 pt bottom margin) without the workspace row.
  static let cardBottomInset: CGFloat = 10 - 8

  private func cardFrame(_ card: TwinNowPlayingCard) -> CGRect {
    let c = columnRect.width > 0 ? columnRect : bounds
    let (left, width) = pageColumn(c)
    let inset = shown.rowOn ? 0 : Self.cardBottomInset
    let h = card.height
    return CGRect(x: left, y: slotBottom(c) - inset - h, width: width, height: h)
  }

  /// The column again, now, on `motion` (the card and the list above it together).
  private func relayout(_ motion: Animation?) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("sidebar.relayout", launchTally) }
    layoutMotion = motion
    needsLayout = true
    layoutSubtreeIfNeeded()
    layoutMotion = nil
  }

  private func frameContainsPointer(_ window: NSWindow) -> Bool {
    let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
    return bounds.contains(pointer)
  }

  // SidebarView's `onHover` and its frame (2 pt taller at the top: the applets reach above it).
  // One area for the sidebar's life (`.inVisibleRect` follows its size by itself): an area made again on a resize was
  // never entered (the pointer was already on it), so the pointer leaving sent no exit and `hoveringLeftPanel` stayed
  // on (as the player card's, 867e962dc).
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard hoverArea == nil else { return }
    // Pointer action: none — notes the pointer is over the sidebar
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    hoverArea = area
  }

  // Pointer action: none — notes the pointer is over the sidebar
  override func mouseEntered(with event: NSEvent) { app.layout.hoveringLeftPanel = true }
  // Pointer action: none — notes the pointer is over the sidebar
  override func mouseExited(with event: NSEvent) { app.layout.hoveringLeftPanel = false }

  /// A click on the sidebar's own space (its margins, between its parts; a control or the list takes its own): empty
  /// chrome, which under Modern leaves the page's field (`EmptyChromeClick`; today's `EmptyChromeClickNSView`).
  // Pointer action: empty-chrome-click
  override func mouseDown(with event: NSEvent) {
    // Pointer action: empty-chrome-click
    guard event.clickCount == 1, let window else { return super.mouseDown(with: event) }
    EmptyChromeClick.clicked(in: window)
  }

  /// `onDisappear`: the window's sidebar gone, it has no frame.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window == nil else { return }
    app.sidebar.frameInWindow = nil
  }

  private func reportFrame() {
    guard window != nil else { return }
    var frame = convert(columnRect, to: nil)
    // The window's top-left coordinates, as SwiftUI's global frame.
    frame.origin.y = (window?.contentView?.bounds.height ?? 0) - frame.maxY
    frame.origin.y -= 2
    frame.size.height += 2
    if app.sidebar.frameInWindow != frame { app.sidebar.frameInWindow = frame }
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("sidebar.ownLayout", launchTally) }
    super.layout()
    let c = columnRect.width > 0 ? columnRect : bounds
    // SidebarView: 8 pt in, 1 pt down (and `rowTopExtra` more with the workspace row on); the workspace column 44 pt + 8 (no column with the workspace row on).
    let shown = self.shown
    let row = shown.rowOn
    let (left, columnWidth) = pageColumn(c)
    workspaceColumn.isHidden = row
    // The column: WorkspaceListView's ScrollView, 3 pt wider each side than its 44 pt (`.padding(.horizontal, -3)`), from
    // 1 pt below the top to the bottom; its tiles 6 pt in (the VStack's 3 and the button's 3), so 11 pt from the
    // sidebar's left, and the first tile's top at the column's (the VStack's −3 cancels the button's 3).
    // On the right, the same 8 pt in from the column's right edge.
    let tilesX = onRight ? c.maxX - 8 - Metrics.workspaceTilePitch - 3 : c.minX + 8 - 3
    TwinLayerMotion.set(workspaceColumn, frame: CGRect(x: tilesX, y: c.minY + 1, width: Metrics.workspaceTilePitch + 6,
                                                       height: c.height - 1), animation: layoutMotion)
    // (1 pt down, and `rowTopExtra` more with the workspace row on.)
    let top = c.minY + 1 + (row ? Self.rowTopExtra : 0)
    var y: CGFloat = top
    // The workspace row on: the column's views are in the swipe view, which is the column above the player card
    // (`WorkspaceSwipeCarousel` around `TabColumnView`); their frames are from its corner. The row over it at its frame.
    var o = CGPoint.zero
    if let swipeView {
      let end = nowPlaying.map { cardFrame($0).minY - 8 } ?? slotBottom(c)
      let frame = CGRect(x: left, y: y, width: columnWidth, height: max(0, end - y))
      // Moved (docked ↔ floating): the title reports again, so the controller's row frame follows (it adds this origin).
      if swipeView.frame.origin != frame.origin { rowTitle?.needsLayout = true }
      swipeView.frame = frame
      o = swipeView.frame.origin
      rowView?.frame = shown.rowFrame
    }
    // Tips' frame for the column's parts: from its top to the player card (or the slot's end), the column's width.
    let partsEnd = nowPlaying.map { cardFrame($0).minY - 8 } ?? slotBottom(c)
    hintParts.frame = CGRect(x: left, y: top, width: columnWidth, height: max(0, partsEnd - top))
    hintParts.isHidden = !hasWorkspace
    // TabColumnView: the applets (when shown) and 23 pt, the title (36), then with Classic sidebar on 10 pt, the actions row
    // (22) and 8 − 2 pt to the list (its rows' pills are 2 pt inside them); with the Locked section, `titleToList` to the
    // list.
    if shown.showsApplets {
      // Centred on the first workspace tile (42 pt to its 38: 2 pt above the tile's top), 23 pt above the title.
      applets.isHidden = false
      y += row ? 0 : (Metrics.workspaceTileSize - AppletGrid.tileHeight) / 2
      let h = TwinApplets.height(width: columnWidth, count: shown.appletCount)
      TwinLayerMotion.set(applets, frame: CGRect(x: left - o.x, y: y - o.y, width: columnWidth, height: h), animation: layoutMotion)
      y += h + Self.appletsToTitle
    } else {
      applets.isHidden = true
      if !row { y += (Metrics.workspaceTileSize - Metrics.tabPillHeight) / 2 }
    }
    TwinLayerMotion.set(workspaceTitle, frame: CGRect(x: left - o.x, y: y - o.y, width: columnWidth, height: Metrics.tabPillHeight),
                        animation: layoutMotion)
    rowTitle?.frame = workspaceTitle.frame
    y += Metrics.tabPillHeight
    // With the Locked section (Classic sidebar off) the line is the list's row (`.actions`), and the title keeps
    // `titleToList` from the list; with it on, as before: 10 pt to the fixed row above the list.
    let lockedSection = shown.lockedSection
    // No workspace at all (SidebarView's `if let workspace … else`): no page column (title, line, list, card), only the
    // row's pinned "+" or nothing. (`hasWorkspace` is kept by `updateWorkspace`; the column's workspace is nil only then.)
    let lists = hasWorkspace
    workspaceTitle.isHidden = !lists
    rowTitle?.isHidden = !lists
    list.isHidden = !lists
    updateCard?.isHidden = !lists
    actionsRow.isHidden = lockedSection || !lists
    if lockedSection {
      y += shown.titleToList
    } else {
      y += Self.titleToActions
      TwinLayerMotion.set(actionsRow, frame: CGRect(x: left - o.x, y: y - o.y, width: columnWidth, height: 22), animation: layoutMotion)
      // `actionsToFirstPage` (8 pt) under the 22 pt row, less the first row's 2 pt above its pill (it was 4: the list sat
      // 4 pt high).
      y += 22 + Self.actionsToFirstPage - (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2
    }
    let bleed = TabListContainerView.bleed
    // The workspace row's corners: All workspaces at the column's left, the "+" at its right, on the bottom margin.
    let side = SidebarCornerButton.cell
    let cornerY = c.maxY - 8 - side
    if let all = cornerAllWorkspaces {
      all.isHidden = !showsCorners
      TwinLayerMotion.set(all, frame: CGRect(x: left, y: cornerY, width: side, height: side), animation: layoutMotion)
    }
    if let create = cornerCreate {
      create.isHidden = !showsCorners
      TwinLayerMotion.set(create, frame: CGRect(x: left + columnWidth - side, y: cornerY, width: side, height: side), animation: layoutMotion)
    }
    // The special workspaces between them, one group 4 pt apart, centred in the room the two corners leave.
    if !bottomWorkspaces.isEmpty {
      let count = CGFloat(bottomWorkspaces.count)
      let group = count * side + (count - 1) * 4
      var x = left + side + (columnWidth - 2 * side - group) / 2
      for button in bottomWorkspaces {
        button.isHidden = !showsCorners
        TwinLayerMotion.set(button, frame: CGRect(x: x, y: cornerY, width: side, height: side), animation: layoutMotion)
        x += side + 4
      }
    }
    // No workspace with the row on: the "+" with its 3 pt padding at the top-left, 8 pt in and at the column's top
    // (SidebarView's leading `VStack`).
    if let plus = pinnedPlus {
      let x = onRight ? c.maxX - 8 - Metrics.workspaceTilePitch : c.minX + 8
      plus.frame = CGRect(x: x, y: top, width: Metrics.workspaceTilePitch, height: Metrics.workspaceTilePitch)
    }
    // The player card under the list, 8 pt below it.
    var bottom = slotBottom(c)
    if let card = nowPlaying {
      let place = cardFrame(card)
      card.layoutMotion = layoutMotion
      TwinLayerMotion.set(card, frame: place, animation: layoutMotion)
      card.layoutSubtreeIfNeeded()
      card.layoutMotion = nil
      bottom = place.minY - 8
    }
    if let card = updateCard {
      let place = updateCardFrame(below: bottom)
      TwinLayerMotion.set(card, frame: place.offsetBy(dx: -o.x, dy: -o.y), animation: layoutMotion)
      bottom = place.minY - 8
    }
    TwinLayerMotion.set(list, frame: CGRect(x: left - bleed - o.x, y: y - o.y, width: columnWidth + 2 * bleed, height: max(0, bottom - y)),
                        animation: layoutMotion)
    registerList()
    reportFrame()
  }

  /// The list becomes the window's (`app.dragController.tabList`) once it has its place, as today's `TabListTable` does
  /// when SwiftUI first lays the sidebar out. Made with the window, before that, its clip is 0 pt tall: Tips, asking
  /// whether the list overflows as the new window's first page opens, heard yes and opened Clear's hint ("Clean slate")
  /// for a window that hasn't one page too many.
  private var listRegistered = false
  private func registerList() {
    guard !listRegistered, list.frame.height > 0 else { return }
    listRegistered = true
    list.layoutSubtreeIfNeeded()
    app.dragController.tabList = controller
  }

  /// `TabListTable.makeList`: a scroll view and its table, both driven by `controller`.
  private static func makeList(_ controller: TabListController) -> (NSScrollView, NSTableView) {
    let scroll = NSScrollView()
    scroll.contentView = TabListClipView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = NSEdgeInsets(top: 0, left: TabListContainerView.bleed, bottom: 0, right: TabListContainerView.bleed)
    scroll.verticalScrollElasticity = .allowed
    let table = TabListNSTableView()
    // A dragged page's edge scroll reads the rows, not the frame a re-tile mid-fade leaves stale (TabListController's
    // `scrollRoomHeight`; today's table reads its frame, as main's).
    table.scrollsByRows = true
    // The table, its rows and cells, and the scroll area round it in the accessibility tree, as today's (the same
    // `TabListNSTableView`, not flattened; probed: ScrollArea > Table > Row > Cell > the row's buttons).
    table.wantsLayer = true
    table.headerView = nil
    table.backgroundColor = .clear
    table.intercellSpacing = .zero
    table.selectionHighlightStyle = .none
    table.gridStyleMask = []
    table.style = .plain
    table.usesAutomaticRowHeights = false
    table.focusRingType = .none
    table.allowsEmptySelection = true
    table.allowsColumnSelection = false
    let column = NSTableColumn(identifier: .init("rows"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.dataSource = controller
    table.delegate = controller
    scroll.documentView = table
    return (scroll, table)
  }
}

/// SidebarView.swift's `NewWorkspaceButton(hasWorkspaces: false, pinned: true)`, in AppKit: with the workspace row on and no
/// workspace yet, the "+" tile (`NewWorkspaceTile`, "Create your first workspace", `workspace.create`) in its 3 pt padding.
/// A click (or VoiceOver's press) makes a workspace and edits its name; a page dragged over it lights it. It owns the "+"
/// drop target, pinned (it never scrolls), while it's on screen, and lets go of it only while it's still its own. Its
/// tooltip ("Create your first workspace" and ⌘'s keys, on its right) is made on first hover.
@MainActor
final class TwinPinnedNewWorkspaceButton: NSView {
  private let app: AppState
  private let tile = NewWorkspaceTile()
  private var tip: TwinToolTip?
  /// Its own, as the "+" drop target's owner (`registerNewWorkspaceButton`).
  private let owner = UUID()
  private var registeredFrame: CGRect?
  private var dropFramePending = false
  private var observation: TwinObservation?
  /// `SidebarUIState.dropFramesLive` as last seen, and a drag that can use the frame just started: it's written once,
  /// moved or not.
  private var framesLive = false
  private var writeOnce = false

  /// What the tile shows, read in the observation: the palette's colours, `isHighlighted` (a dragged page
  /// over the "+"), `app.sidebar.isDragging`, and the sidebar showing (`.pulsing(pulse && sidebarShown)`); and whether
  /// its drop frame follows (`dropFramesLive`).
  private struct Shown: Equatable {
    var colors = NewWorkspaceTile.Colors()
    var highlighted = false
    var sidebarDragging = false
    var sidebarVisible = false
    var framesLive = false
    init() {}
    @MainActor init(_ app: AppState) {
      colors = NewWorkspaceTile.Colors(app.palette)
      highlighted = app.sidebar.tabDrag?.hoveredTarget == .newWorkspaceButton
      sidebarDragging = app.sidebar.isDragging
      sidebarVisible = app.layout.sidebarVisible
      framesLive = app.sidebar.dropFramesLive
    }
  }

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(tile)
    tile.action = { [weak app] in app?.actions.createWorkspace(title: "", icon: "", editTitle: true) }
    tile.onFirstHover = { [weak self] event in self?.makeTip(event) }
    // E2E: the "+" as it is now, outside a drag too (today's `.e2eFrame("sidebar.newWorkspaceButton.pinned")`, read by
    // `AppState.e2eDropFrames`).
    E2EViewFramesTwin.tag(tile, "sidebar.newWorkspaceButton.pinned")
    observation = TwinObservation(value: { [weak self] in self.map { Shown($0.app) } ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      let shown = Shown(self.app)
      self.show(shown)
      if shown.framesLive, !self.framesLive { self.writeOnce = true }
      self.framesLive = shown.framesLive
      // The sidebar sliding in or away moves it: its frame again once it's been placed (during a drag).
      self.reportDropFrameSoon()
    })
    show(Shown(app))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// `hasWorkspaces: false`: the pulse, its half chip and the accent "+".
  private func show(_ shown: Shown) {
    tile.show(NewWorkspaceTile.Shown(colors: shown.colors, pulse: true, pulsing: shown.sidebarVisible,
                                     highlighted: shown.highlighted, sidebarDragging: shown.sidebarDragging))
  }

  /// `.dewToolTip([…], side: .trailing)`, made as the pointer first comes onto it.
  private func makeTip(_ event: NSEvent) {
    guard tip == nil else { return }
    let made = TwinToolTip(on: tile, app: app, side: .trailing) { [weak self] in
      guard let self else { return [] }
      return [DewToolTip("Create your first workspace", shortcut: self.app.keycaps(.createWorkspace))]
    }
    tip = made
    made.mouseEntered(with: event)
  }

  override func layout() {
    super.layout()
    // `.padding(3)` round the 38 pt tile.
    tile.frame = bounds.insetBy(dx: 3, dy: 3)
    reportDropFrameSoon()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { unregisterDropFrame() } else { reportDropFrameSoon() }
  }

  /// The geometry reader's `onAppear` / `onChange`, on the next turn (never inside a layout: `dropFrames` is app state):
  /// the tile's frame (the padding's, inset by 3) in the window's top-left coordinates. Written as it appears; after
  /// that only while `SidebarUIState.dropFramesLive` (a drag, or `DEW_DROP_FRAMES_ALWAYS=1`) when it moved, and once as
  /// the drag starts (as the column's: `SidebarDropFrameClosures.runs`).
  func reportDropFrameSoon() {
    guard !dropFramePending else { return }
    dropFramePending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.dropFramePending = false
      let live = self.app.sidebar.dropFramesLive
      let once = self.writeOnce && live
      self.writeOnce = false
      let appeared = self.registeredFrame != nil
      guard live || !appeared, let window = self.window, let content = window.contentView else { return }
      let r = self.tile.convert(self.tile.bounds, to: nil)
      let frame = CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
      guard !appeared || once || frame != self.registeredFrame
              || self.app.sidebar.dropFrames.newWorkspaceButtonOwner != self.owner else { return }
      if appeared { SidebarDropFrameClosures.runs &+= 1 }
      self.registeredFrame = frame
      self.app.sidebar.dropFrames.registerNewWorkspaceButton(frame, pinned: true, owner: self.owner)
    }
  }

  /// `onDisappear`: it clears the target only while it's still its own.
  private func unregisterDropFrame() {
    registeredFrame = nil
    guard app.sidebar.dropFrames.newWorkspaceButtonOwner == owner else { return }
    app.sidebar.dropFrames.unregisterNewWorkspaceButton(owner: owner)
  }
}
