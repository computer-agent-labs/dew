import AppKit
import DewCore
import SwiftUI

/// The sidebar (`ShellGeometry.sidebar` / `sidebarPanel`): docked, the column on the frame below the top bar's left
/// segment; floating, a panel over the page card (from hidden, in focus mode or not, it
/// comes out as a pop-over instead of moving the page), with its own left segment in line with the top
/// bar's, on the frame's glass (or the frame colour), its shadow on the page.
///
/// Always mounted: hidden is a place, past the window's left edge, not a removal. Showing or hiding animates one offset
/// of this view, so the header, the workspace column, the applets, the page list and its card move as one. It used to
/// be inserted when shown and removed when hidden, sliding in as an insertion transition: every peek rebuilt the whole
/// sidebar, and children built in a later pass (the applets' lazy grid) skipped the transition and landed in place
/// before the panel arrived. Docked and floating are one view too: locking the panel moves the same column, its list
/// and scroll position, into the docked place. Hiding a docked column slides the column out as it is; it takes the
/// panel's place only when next revealed, while still off screen.
/// Only the `ShellGeometry` fields `SidebarContainer` reads: horizontal window resizes and split-panel drags leave this
/// value equal, letting SwiftUI skip `SidebarContainer.body` and `SidebarView.body`.
struct SidebarLayout: Equatable {
  var shown: Bool
  var floating: Bool
  var floatingPanel: CGRect
  var floatingColumn: CGRect
  var dockedColumn: CGRect
  var topBarMinY: CGFloat
  var topBarMaxY: CGFloat
  var rowTop: CGFloat
  var cornerRadius: CGFloat
  /// On the window's right (`ShellGeometry.Input.sidebarOnRight`): mirrored, hidden past the right edge.
  var onRight: Bool
  var windowWidth: CGFloat

  init(geometry: ShellGeometry) {
    shown = geometry.input.sidebarVisible
    floating = geometry.sidebarPanel != nil
    floatingPanel = geometry.floatingSidebarPanel
    floatingColumn = geometry.floatingSidebarColumn
    dockedColumn = geometry.dockedSidebarColumn
    topBarMinY = geometry.topBar.minY
    topBarMaxY = geometry.topBar.maxY
    rowTop = TopBarView.rowTop(geometry)
    cornerRadius = geometry.sidebarPanelCornerRadius
    onRight = geometry.input.sidebarOnRight
    windowWidth = geometry.input.windowSize.width
  }
}

struct SidebarContainer: View {
  let layout: SidebarLayout
  @Environment(AppState.self) private var app

  enum Placement { case docked, floating }
  /// The placement it had when last on screen. Hidden, it keeps it: a docked column slides out as the column, not
  /// turning into the panel on the way (hiding it makes the sidebar floating in the same change).
  @State private var shownPlacement: Placement?
  /// On screen at the last update: a reveal swaps the kept placement for the new one at once, still off screen; on
  /// screen (locking the panel) the swap animates.
  @State private var wasShown = true
  /// Hidden and done sliding out: out of the keyboard loop.
  @State private var parked = false

  var body: some View {
    let shown = layout.shown
    let current: Placement = layout.floating ? .floating : .docked
    let placement = shown ? current : (shownPlacement ?? current)
    let panel: CGRect? = placement == .floating ? layout.floatingPanel : nil
    let column = placement == .floating ? layout.floatingColumn : layout.dockedColumn
    let frame = panel ?? column
    let onRight = layout.onRight
    VStack(spacing: 0) {
      if let panel, onRight {
        // On the right the stoplights stay on the strip's left; the panel heads with the sidebar's buttons, exactly
        // where the strip has them at its right end (`TopBarSidebarSegment`).
        let inset = panel.minY - layout.topBarMinY
        TopBarLeftSegment(width: panel.width, rowTop: layout.rowTop - inset,
                          height: layout.topBarMaxY - panel.minY, minX: panel.minX, floating: true, editable: shown,
                          parts: .sidebarButtons(outset: layout.windowWidth - panel.maxX))
          .animationWrapper(.fastSnap, value: app.preferences.buttonLayout)
          .transition(.opacity)
      } else if let panel {
        // The stoplights and the toggle exactly where the top bar has them on the band under the panel, the sidebar's
        // row ("Your buttons") at the panel's end.
        let inset = panel.minY - layout.topBarMinY
        // Customizable only while shown: hidden, it stays mounted off screen, and the strip's row is the one in sight.
        TopBarLeftSegment(width: panel.width, rowTop: layout.rowTop - inset,
                          height: layout.topBarMaxY - panel.minY, minX: panel.minX, floating: true, editable: shown)
          // The row's buttons glide to a new layout (a drop changes it outside `withAnimation`, `ButtonEditing.dragEnded`).
          .animationWrapper(.fastSnap, value: app.preferences.buttonLayout)
          // Locking the panel hands the header to the top bar's over the docked column, whose stoplights move to
          // `stoplightsInset`: this one fades out on its way there, so the two never show apart (and the other way).
          .transition(.opacity.combined(with: .offset(x: app.isFullScreen ? 0
            : TopBarLeftSegment.stoplightsInset - TopBarLeftSegment.cardStoplightsInset)))
      }
      // Its side from the geometry it's laid out with (a view input, so the mirror follows every change of it).
      SidebarView(onRight: onRight)
        .frame(width: column.width, height: column.height)
    }
    // The panel's fig light's system zoom button: laid from here, which stays while the panel's header comes and goes.
    .nativeZoomButtonHost()
    // Not clipped: the docked column's applets reach 1 pt above it, and the panel's insets keep its rows off its corners.
    .frame(width: frame.width, height: frame.height, alignment: .top)
    .uiAnchor("sidebar")
    .background {
      if panel != nil { FloatingSidebarBackground(cornerRadius: layout.cornerRadius) }
    }
    .background {
      if panel != nil { FloatingSidebarShadow(cornerRadius: layout.cornerRadius, windowCornerRadius: app.layout.windowCornerRadius) }
    }
    .offset(y: frame.minY)
    .transaction(value: placement) { if !wasShown { $0.animation = nil } }
    // Hidden: past the window's edge (its own side's), its shadow too, where no click or hover reaches it (while it
    // slides out it still takes the clicks on it, as a removed one did during its transition).
    .offset(x: shown ? frame.minX : onRight ? layout.windowWidth + FloatingSidebarShadow.reach
      : -(frame.maxX + FloatingSidebarShadow.reach))
    // The max glass twin: the hidden panel's live glass off while it waits past the window's edge (MaxGlassView.parked).
    .environment(\.maxGlassParked, parked && !shown)
    .environment(\.sidebarShown, shown)
    .dewToolTipsHidden(!shown)
    // The page list's rows are in hosting views of their own, which the environment doesn't reach. Only with the
    // pointer still on the sidebar: one that left a hover-revealed panel for a top bar button keeps that button's
    // tooltip (the panel hides 0.1 s after the pointer leaves it, inside the tooltip's wait).
    .onChange(of: shown) { _, shown in
      guard !shown, let window = app.window else { return }
      let pointer = window.mouseLocationOutsideOfEventStream
      let height = window.contentView?.bounds.height ?? window.frame.height
      if frame.contains(CGPoint(x: pointer.x, y: height - pointer.y)) { DewToolTipCenter.shared.dismissAll() }
    }
    .disabled(parked && !shown)
    .accessibilityHidden(!shown)
    .onAppear {
      wasShown = shown
      shownPlacement = shown ? current : nil
    }
    .onChange(of: current) { _, current in
      if shown { shownPlacement = current }
    }
    .onChange(of: shown) { _, shown in
      wasShown = shown
      if shown {
        shownPlacement = current
        return
      }
      // What a removed sidebar used to end: a page's rename field, the clean-up hover.
      app.sidebar.renamingTabID = nil
      app.sidebar.hoveringCleanUp = false
      app.sidebar.hoveringLockDropArea = false
      app.sidebar.hoveringLockDropTooltip = false
    }
    .task(id: shown) {
      guard !shown else { parked = false; return }
      // After the slide out (`.fastSnap`, or `.slowSmooth` with focus mode).
      try? await Task.sleep(for: .milliseconds(600))
      if !Task.isCancelled { parked = true }
    }
  }
}

private struct SidebarShownKey: EnvironmentKey {
  static let defaultValue = true
}

extension EnvironmentValues {
  /// The sidebar these views are in is on screen (false while it's hidden past the window's edge, `SidebarContainer`):
  /// popovers anchored in it wait, tooltips close, repeating animations pause. True outside the sidebar.
  var sidebarShown: Bool {
    get { self[SidebarShownKey.self] }
    set { self[SidebarShownKey.self] = newValue }
  }
}

/// Left panel: workspace column (44 pt + 8) and tab column (applets, the workspace title, tab list with a
/// 5 pt bottom fade, the crash note or update card, then the player card). Drawn directly on the frame colour, or on the floating panel
/// (`SidebarContainer`). The tab column lists the current workspace.
struct SidebarView: View {
  /// The sidebar is on the window's right (`ShellGeometry.Input.sidebarOnRight`): mirrored.
  var onRight = false
  @Environment(AppState.self) private var app

  var body: some View {
    // Settings › Advanced › Experimental › "Classic sidebar" off: no column; the workspaces drop under the title
    // (`WorkspaceRowController`), and the column lists the current workspace.
    let row = app.workspaceRow.isOn
    // On the right, mirrored: the workspace tiles on the window's outer edge, the list beside the page
    // (2026-11-24). The rows inside keep reading left to right.
    HStack(alignment: .top, spacing: 0) {
      if !row, !onRight {
        WorkspaceListView()
          .frame(width: Metrics.workspaceTilePitch)
          .padding(.trailing, 8)
      }
      // One place for the column in both modes, so switching the setting never rebuilds the page list under it. Two
      // fingers sideways move it between workspaces with the row on, as between desktop Spaces (`WorkspaceSwipe`).
      if let workspace = app.currentWorkspace {
        // The player card is the window's, not a workspace's: under the column, so it stays put while the column
        // swipes between workspaces or lists a hovered one (`NowPlayingSlot`).
        VStack(spacing: 0) {
          WorkspaceSwipeCarousel(swipe: app.workspaceRow.swipe, workspace: workspace)
          NowPlayingSlot()
          // The workspace row has no column to end with the All workspaces tile: it sits in the sidebar's bottom-left
          // corner instead, the "+" with its create menu in the bottom-right one (after Arc's: out of the
          // row), and the special workspaces between them (out of the row too), as one group centred in the
          // bar: they come and go, and there will be more than one.
          if row {
            WorkspaceRowBottomBar()
          }
        }
        .animationWrapper(.fastSnap, value: app.nowPlaying.cardID)
        .padding(onRight ? .leading : .trailing, 8)
        .padding(.bottom, 8)
      } else if row {
        // No workspace at all: the column's "+" was the way to make one.
        VStack(alignment: .leading) {
          NewWorkspaceButton(hasWorkspaces: false, pinned: true)
          Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        Spacer()
      }
      if !row, onRight {
        WorkspaceListView()
          .frame(width: Metrics.workspaceTilePitch)
          .padding(.leading, 8)
      }
    }
    .padding(onRight ? .trailing : .leading, 8)
    .padding(.top, 1 + (row ? TabColumnView.rowTopExtra : 0))
    .coordinateSpace(name: WorkspaceRowSpace.name)
    .background { WorkspaceSidebarAnchor(controller: app.workspaceRow) }
    // The sidebar's own space, behind its parts: a click there is on empty chrome (`EmptyChromeClick`).
    .background { EmptyChromeClickArea() }
    .overlay(alignment: .topLeading) {
      // Its own view: the row opening or closing re-renders only it, not the sidebar.
      if row { WorkspaceRowPlacement(controller: app.workspaceRow) }
    }
    // The applets reach 1 pt above the frame (centred on the first workspace tile): the pointer on them is in the sidebar.
    .onGeometryChange(for: CGRect.self, of: { g in
      var frame = g.frame(in: .global)
      frame.origin.y -= 2
      frame.size.height += 2
      return frame
    }) { app.sidebar.frameInWindow = $0 }
    .onDisappear {
      app.sidebar.frameInWindow = nil
    }
  }


}

struct TabColumnView: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app

  /// From the applets to the title's pill, and from that pill to the first page's (more than between pages,
  /// which are 4 pt apart). The title's icon is as far from the pinned pages above it as from the hairline or the first
  /// locked page's icon under it, as you see them: 33 pt each. The pill numbers differ because what shows differs: the
  /// icon's top is 10 pt inside the title's pill, its bottom 12 pt; a page's icon starts 11 pt inside its pill; the
  /// hairline is a line. Before: 16 pt above the pill, 12 to a locked page, 13 to the line.
  static let appletsToTitle: CGFloat = 23
  static let titleToFirstPage: CGFloat = 10
  /// With the workspace row on, the column starts this much lower under the top bar (`SidebarView`), so the top bar's
  /// buttons are about half as far from the pinned pages as the title is: 17 pt from the sidebar button's glyph to the
  /// tiles, 12 from Ask Dew's pill.
  static let rowTopExtra: CGFloat = 3
  /// The workspace's hairline (`WorkspaceActionsRow`, the list's row since 2026-11-11) sits between them: 10 pt under
  /// the title's pill, so the line in the middle of its 22 pt is 21 pt under the pill (33 pt under the title's icon, as
  /// above), and its 22 pt 8 pt above the first row's pill (Clear's hover pill as far from it as the title's is from the
  /// row). With a Locked section (`LockedSection`) the title is followed by its first page instead, at
  /// `titleToFirstPage`, and the hairline comes after its last one.
  static let titleToActions: CGFloat = 21 - WorkspaceActionsRow.height / 2
  static let actionsToFirstPage: CGFloat = 8
  /// The room under the title's pill, to the list: 10 pt to the hairline or to Main's label (next to a Side section);
  /// 10 pt less the row's own 2 pt above its pill to a first locked page, or to the New Page button of a workspace
  /// without pages (it has no hairline). From the model, so it doesn't change when a drag brings Main's label.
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
  /// With Classic sidebar on, the hairline with Tidy and Clear is a view above the list (`WorkspaceActionsRow`); never
  /// over the Agents hub's: its rows are threads, which neither tidies nor clears.
  static func showsActionsAboveList(_ workspace: Workspace, app: AppState) -> Bool {
    !app.preferences.lockedSectionEnabled && !workspace.isAgents
  }
  /// No footer under the column (sync went, as auto-sync does it; ⌘ went to the top bar, then into Lazy Search): what's
  /// last in it ends level with the workspace column's last tile (All workspaces, under Shared with me). The column ends 8 pt above the sidebar's
  /// bottom (`SidebarView`), the tiles 10 pt above it (7 pt under the workspace column and their 3 pt padding). A pinned
  /// New Page row's pill is 2 pt inside its 40 pt row, so it's level as it is; a card takes the other 2 pt.
  static let bottomInset: CGFloat = 10 - 8

  var body: some View {
    let showsApplets = app.actions.showsApplets(in: workspace)
    // With the workspace row there's no first workspace tile to centre on.
    let row = app.workspaceRow.isOn
    // The player card under the column is the sidebar's last then, and takes the inset (`NowPlayingSlot`).
    let cardInset = row || app.nowPlaying.cardID != nil ? 0 : Self.bottomInset
    VStack(alignment: .leading, spacing: 0) {
      if showsApplets {
        // Centred on the first workspace tile (2026-10-01): both columns start level and an applet is taller than
        // a workspace tile (42 vs 38 pt), so the applets start 2 pt above the tile's top (1 pt above this view's frame,
        // see `SidebarView`).
        AppletsSectionView(workspace: workspace)
          .padding(.top, row ? 0 : (Metrics.workspaceTileSize - AppletGrid.tileHeight) / 2)
          .padding(.bottom, Self.appletsToTitle)
      }
      // Back above the first page (2026-10-01), at a page row's size (its pill; the rows below are 40 pt with the
      // pill 2 pt down). Without applets it's centred on the first workspace tile, like the applets (36 pt to its 38).
      // Isolated in `TabColumnTitleBlock` so `titleToList` (which reads primary/secondary/folder/locked tab state) does
      // not invalidate `TabColumnView`, `AppletsSectionView`, or `TabListTable.updateNSView` on every tab create/close.
      TabColumnTitleBlock(workspace: workspace, showsApplets: showsApplets, row: row)
      if Self.showsActionsAboveList(workspace, app: app) {
        // With Classic sidebar on, as before the Locked section: Arc's hairline with Tidy's broom and Clear at its end
        // (2026-11-07), between the title and the pages, above the list.
        // (Its own room under it, `WorkspaceActionsRow.roomBelow`, is the 8 pt above the first page's pill.)
        WorkspaceActionsRow(workspace: workspace)
      }
      // The list: the Locked section, Arc's hairline with Tidy's broom and Clear at its end (2026-11-07; the
      // list's row since 2026-11-11), the New Page button, the pages.
      // Its pages fade out over their last 5 pt (`TabListContainerView`), above a pinned New Page row too. It reaches
      // into the column's margins (the rows stay on the column's edges), so a selected page's shadow isn't cut off.
      TabListTable(workspace: workspace)
        .padding(.horizontal, -TabListContainerView.bleed)
        // Pointer action: sidebar-drop
        .onDrop(of: [.url, .fileURL], isTargeted: nil) { providers in
          // Agents' pages are its threads': a link dropped there opens nothing.
          guard !workspace.isAgents else { return false }
          for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
              guard let url else { return }
              Task { @MainActor in app.actions.createTab(in: workspace, url: url, switchToTab: true) }
            }
          }
          return true
        }
      // The note after a crash shows here until acted on (`CrashNoteCard`); then a downloaded update waits here until the
      // restart (`UpdateReadyCard`); otherwise a tip strip docks here (`SidebarTipCardView`). One card at a time.
      if let note = app.crashNote {
        CrashNoteCard(note: note, act: { showReport in app.actOnCrashNote(note, showReport: showReport) },
                      report: { app.reportCrashNote(note) })
          .padding(.top, 8)
          .padding(.bottom, cardInset)
      } else if let version = app.readyUpdateVersion {
        UpdateReadyCard(version: version, dewAgentChats: app.library.dewAgentRunningThreadCount) { app.updater?.restartToUpdate() }
          .padding(.top, 8)
          .padding(.bottom, cardInset)
      } else if let tip = app.hints?.footerCard, tip.windowNumber == app.window?.windowNumber {
        SidebarTipCardView(
          model: tip,
          gotIt: { app.hints?.footerCardDismissed(tip.token) },
          turnOffTips: { app.hints?.turnOffTips(in: app) })
          .padding(.top, 8)
          .padding(.bottom, cardInset)
          .transition(.opacity)
      }
    }
    // The tour's sidebar step rings the parts, top to bottom.
    .hintAnchor(.sidebarParts)
    .animationWrapper(.fastSnap, value: app.readyUpdateVersion)
    .animationWrapper(.fastSnap, value: app.crashNote)
  }
}

/// Title row plus its `titleToList` spacing, isolated from `TabColumnView.body` so creating/closing/locking pages
/// doesn't re-evaluate `TabColumnView`, `AppletsSectionView`, or `TabListTable.updateNSView`.
private struct TabColumnTitleBlock: View {
  let workspace: Workspace
  let showsApplets: Bool
  let row: Bool
  @Environment(AppState.self) private var app

  var body: some View {
    Group {
      if row {
        WorkspaceRowTitleView(workspace: workspace)
          .hintAnchor(.workspaceRow, when: !app.workspaceRow.isInteractive)
      } else {
        WorkspaceTitleView(workspace: workspace)
      }
    }
    .padding(.top, showsApplets || row ? 0 : (Metrics.workspaceTileSize - Metrics.tabPillHeight) / 2)
    .padding(.bottom, TabColumnView.showsActionsAboveList(workspace, app: app)
      ? TabColumnView.titleToActions
      : TabColumnView.titleToList(of: workspace))
  }
}

/// Workspace column: tiles (38 pt in a 44 pt pitch), "+" button, special workspaces pinned at
/// the bottom. Tiles are drag sources (reorder) and drop targets (tabs → move to workspace).
struct WorkspaceListView: View {
  @Environment(AppState.self) private var app

  var body: some View {
    let visible = app.drawnWorkspaces
    let regular = visible.filter { !$0.isSpecial }
    let special = visible.filter(\.isSpecial)
    let projected = app.sidebar.workspaceDrag?.projected(regular) ?? regular
    let liveFrames = app.sidebar.dropFramesLive
    VStack(spacing: 0) {
      ScrollView(.vertical, showsIndicators: false) {
        VStack(spacing: 0) {
          ForEach(Array(projected.enumerated()), id: \.element.id) { index, ws in
            WorkspaceTileButton(workspace: ws, number: app.sidebar.showWorkspaceNumbers && index < 9 ? index + 1 : nil)
          }
          NewWorkspaceButton(hasWorkspaces: !regular.isEmpty)
            .padding(.vertical, 1)
        }
        // Tips point at the workspaces: the tiles and the "+" under them.
        .hintAnchor(.workspaceRow)
        .padding(.vertical, -3)
        .padding(.horizontal, 3)
        .animationWrapper(.easeInOut(duration: 0.1), value: projected.map(\.id))
      }
      .padding(.horizontal, -3)
      // E2E: the column as it is now, outside a drag too (`SidebarUIState.e2eDropFrames`).
      .e2eFrame("sidebar.workspaceColumn")
      // The visible part of the scrolling column: tiles scrolled out of it keep frames inside the window (under the
      // special tiles / below the column) but can't be clicked or dropped on. Followed during a drag only
      // (`SidebarUIState.dropFramesLive`).
      .background(GeometryReader { g in
        Color.clear
          .onAppear { app.sidebar.dropFrames.workspaceListViewport = g.frame(in: .global) }
          .onChange(of: liveFrames ? g.frame(in: .global) : nil) { _, f in
            SidebarDropFrameClosures.runs &+= 1
            if let f { app.sidebar.dropFrames.workspaceListViewport = f }
          }
      })
      Spacer(minLength: 0)
      VStack(spacing: 0) {
        ForEach(special) { ws in
          WorkspaceTileButton(workspace: ws, number: nil, inScrollingList: false)
        }
        // The column's last tile, in the sidebar's bottom-left corner (after Arc's Library button
        // there): every workspace with its pages.
        AllWorkspacesButton()
      }
    }
    .padding(.bottom, 7)
  }
}

/// Runs of the workspace column's drop-frame closures on a layout or scroll since launch (perf harness: none while the
/// column scrolls with no drag on, `SidebarUIState.dropFramesLive`).
enum SidebarDropFrameClosures {
  @MainActor static var runs = 0
}

/// The two buttons in the sidebar's bottom corners with the workspace row on (All workspaces, the "+" with its create
/// menu): a quarter bigger than the row's 28 pt cells (2026-11-15), their chips' corners with them.
enum SidebarCornerButton {
  static let scale: CGFloat = 1.25
  static let cell: CGFloat = WorkspaceRowSlots.cell * scale
  static let radius: CGFloat = WorkspaceRowSlots.cellRadius * scale
}

/// A special workspace (Quick on the left, then Shared with me) in the sidebar's bottom bar with the workspace
/// row on, between All workspaces and the "+" (out of the row): the row's tile at the row's size, in a
/// cell the corner buttons' size. A click goes to it, a page dropped on it moves there, and it has the tiles' menu; it
/// isn't dragged (the special workspaces keep their place).
struct SidebarBottomWorkspaceButton: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @State private var hovering = false

  var body: some View {
    let liveFrames = app.sidebar.dropFramesLive
    Button {
      app.pickWorkspace(workspace)
    } label: {
      // The row's own tile, at the row's size (it matches the workspaces' icons), centred in the
      // corner buttons' cell so the bar keeps one line.
      WorkspaceRowIcon(workspace: workspace, isSelected: workspace === app.currentWorkspace, isHovered: hovering,
                       isDropTarget: workspace.liveState.isTabDropTarget, isDragPlaceholder: false)
        .frame(width: WorkspaceRowSlots.cell, height: WorkspaceRowSlots.cell)
        .e2eFrame("sidebar.bottomWorkspace.tile.\(workspace.id.uuidString)")
        .frame(width: SidebarCornerButton.cell, height: SidebarCornerButton.cell)
        // The whole cell takes the click (its chip is clear at rest), as the buttons beside it.
        .contentShape(Rectangle())
    }
    // Pressed as a tile in the row is.
    .buttonStyle(WorkspaceRowPressStyle())
    .dewPointerStyle(.link)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .dewToolTip([tooltip], side: .above)
    // Pointer action: workspace-menu
    .contextMenu { WorkspaceContextMenuContent(workspace: workspace) }
    .accessibilityLabel(accessibilityLabel)
    .accessibilityAddTraits(workspace === app.currentWorkspace ? [.isButton, .isSelected] : .isButton)
    .hintAnchor(.quickButton, when: workspace.isQuick)
    .hintAnchor(.agentsHubButton, when: workspace.isAgents)
    .hintAnchor(.sharedWithMeButton, when: workspace.isSharedWithMe)
    .e2eFrame("sidebar.bottomWorkspace.\(workspace.id.uuidString)")
    .background(GeometryReader { g in
      Color.clear
        .onAppear { app.sidebar.dropFrames.bottomBarWorkspaces[workspace.id] = g.frame(in: .global) }
        .onChange(of: liveFrames ? g.frame(in: .global) : nil) { _, f in
          if let f { app.sidebar.dropFrames.bottomBarWorkspaces[workspace.id] = f }
        }
    })
    .onDisappear { app.sidebar.dropFrames.bottomBarWorkspaces[workspace.id] = nil }
  }

  private var tooltip: DewToolTip {
    let number = WorkspaceRowSlots.numbers(app)[workspace.id]
    return DewToolTip(workspace.displayTitle, shortcut: number.map { app.keycaps(.goToWorkspace($0 - 1)) } ?? [])
  }

  /// Its name, and what its tile's mark says: Agents' ✋ (an agent waits on the person) or its working state, else unread.
  private var accessibilityLabel: String {
    var parts = [workspace.displayTitle]
    if workspace.agentsNeedYou { parts.append("an agent needs you") }
    if workspace.isAgents, !workspace.isGrayedOut { parts.append("working") }
    if workspace.showBadge, !workspace.agentsNeedYou { parts.append("unread") }
    return parts.joined(separator: ", ")
  }
}

/// The workspace column's last tile: opens the Workspaces sheet (`WorkspaceOverviewModalView`). Quiet at rest as "+" is,
/// on the frame's hover chip under the pointer and while the sheet is up.
struct AllWorkspacesButton: View {
  /// In the sidebar's bottom-left corner (`SidebarCornerButton`); else a workspace tile's size.
  var compact = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var hovering = false

  var body: some View {
    // Lit in the window the sheet is up in (the key one), not in every window's sidebar.
    // Check modal state first so closed sheets don't subscribe this button to `app.isKeyWindow`.
    let isOpen = app.commandSystem?.env.modals.modal == .workspaceOverview && app.isKeyWindow
    let lit = (hovering && !app.sidebar.isDragging) || isOpen
    Button {
      app.commandSystem?.env.run(.showAllWorkspaces)
    } label: {
      ZStack {
        RoundedRectangle(cornerRadius: compact ? SidebarCornerButton.radius : 10, style: .continuous)
          .foregroundColor(lit ? palette.frameHighlight : .clear)
        // A box stuffed with pages, its lid up on the pile (2026-11-14): lit, the lid lifts and the pages hop.
        ClutterBoxGlyph(open: lit, size: compact ? 20 * SidebarCornerButton.scale : 22)
          .foregroundStyle(.secondary)
          .opacity(lit ? 1 : 0.5)
      }
      .frame(width: compact ? SidebarCornerButton.cell : Metrics.workspaceTileSize,
             height: compact ? SidebarCornerButton.cell : Metrics.workspaceTileSize)
      // The whole tile takes the click (its chip is clear at rest), as a workspace's tile does.
      .contentShape(Rectangle())
    }
    .buttonStyle(BouncyButtonStyle.workspace)
    .dewPointerStyle(.link)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .accessibilityLabel("All workspaces")
    .dewToolTip([DewToolTip("All workspaces", shortcut: app.keycaps(.showAllWorkspaces))], side: .trailing)
    .uiAnchor("sidebar.allWorkspaces")
    // Tips' "The bird's-eye view" points at it.
    .hintAnchor(.allWorkspacesButton)
    .padding(compact ? 0 : 3)
  }
}

/// A tile + its interactions: click → go to workspace, drag → reorder, tab drop target, context menu.
struct WorkspaceTileButton: View {
  let workspace: Workspace
  let number: Int?
  /// Regular tiles scroll with the column (their frames are clipped to its viewport); special tiles are pinned.
  var inScrollingList = true
  @Environment(AppState.self) private var app

  var body: some View {
    let drag = app.sidebar.workspaceDrag
    let isDropTarget = workspace.liveState.isTabDropTarget
    let liveFrames = app.sidebar.dropFramesLive
    Button {
      app.pickWorkspace(workspace)
    } label: {
      WorkspaceTileView(workspace: workspace,
                        isSelected: workspace === app.currentWorkspace,
                        isDropTarget: isDropTarget,
                        isDragPlaceholder: drag?.draggingWorkspace === workspace,
                        number: number)
        .frame(width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize)
        .contentShape(Rectangle())
        // Pointer action: workspace-drag
        .gesture(DragGesture(minimumDistance: 10).onChanged { value in
          guard !workspace.isSpecial else { return }
          if !app.sidebar.isDragging { realignFramesForPickUp(pointerInTile: value.location) }
          app.dragController.beginWorkspaceDrag(workspace)
        })
    }
    .buttonStyle(BouncyButtonStyle.workspace)
    // Only an icon on the tile: VoiceOver reads the workspace's name.
    .accessibilityLabel(workspace.displayTitle)
    // On the button, the element a client outside the app finds and clicks: inside its label (the tile's drawing, also
    // the ⌘ switcher's and the drag preview's) a Button's one element took it, if at all, and the switcher's copy too.
    .accessibilityIdentifier("workspaceTile.\(workspace.id.uuidString)")
    // The pointing hand on every tile: a click on the current one still acts (closes the right panel without a side
    // page, clears the badge).
    .dewPointerStyle(.link)
    // The tour's Workspaces step rings the tile of the workspace to go back to; Quick's tip points at Quick's tile.
    .hintAnchor(.homeWorkspaceTile, of: workspace.id)
    .hintAnchor(.quickButton, when: workspace.isQuick)
    .hintAnchor(.agentsHubButton, when: workspace.isAgents)
    .hintAnchor(.sharedWithMeButton, when: workspace.isSharedWithMe)
    // Inside the padding: the tip sits by the tile.
    .dewToolTip([tooltip], side: .trailing)
    // E2E: the tile as it is now, outside a drag too (`SidebarUIState.e2eDropFrames`), without the press's bounce.
    .e2eFrame("sidebar.workspaceTile.\(workspace.id.uuidString)")
    .padding(3)
    // Pointer action: workspace-menu
    .contextMenu { WorkspaceContextMenuContent(workspace: workspace) }
    // Registered as it appears; followed through layout and scroll during a drag only (`SidebarUIState.dropFramesLive`),
    // and once as one starts.
    .background(GeometryReader { g in
      Color.clear
        .onAppear { register(g.frame(in: .global)) }
        .onChange(of: liveFrames ? g.frame(in: .global) : nil) { _, f in
          SidebarDropFrameClosures.runs &+= 1
          if let f { register(f) }
        }
    })
    .onDisappear {
      app.sidebar.dropFrames.workspaces[workspace.id] = nil
      app.sidebar.dropFrames.scrollingWorkspaceIDs.remove(workspace.id)
    }
  }

  private func register(_ frame: CGRect) {
    app.sidebar.dropFrames.workspaces[workspace.id] = frame.insetBy(dx: 3, dy: 3)
    if inScrollingList { app.sidebar.dropFrames.scrollingWorkspaceIDs.insert(workspace.id) }
  }

  /// Picked up with the frames not followed (no drag was on): they show the column as it was before any scroll since.
  /// The drag's first event is tracked before SwiftUI writes them again (`DragController.beginWorkspaceDrag`), so this
  /// tile's real place, from the pointer, moves the scrolling ones by that scroll first
  /// (`SidebarDropFrames.realignScrolling`). `pointerInTile`: the drag's location in the tile (its 38 pt label).
  private func realignFramesForPickUp(pointerInTile: CGPoint) {
    guard !app.sidebar.dropFramesLive, inScrollingList, let window = app.window, let content = window.contentView,
          let event = NSApp.currentEvent, event.type == .leftMouseDragged, event.window === window else { return }
    // Window top-left (SwiftUI's `.global` here), as the frames are.
    let pointerY = content.bounds.height - event.locationInWindow.y
    app.sidebar.dropFrames.realignScrolling(pickedUp: workspace.id, actualMinY: pointerY - pointerInTile.y)
  }

  private var tooltip: DewToolTip {
    if workspace.isQuick { return DewToolTip(workspace.displayTitle, shortcut: app.keycaps(.goToQuick)) }
    return DewToolTip(workspace.displayTitle, shortcut: number.map { app.keycaps(.goToWorkspace($0 - 1)) } ?? [])
  }
}

struct NewWorkspaceButton: View {
  let hasWorkspaces: Bool
  /// Not in the scrolling column (the workspace row's sidebar with no workspace yet): its drop target never scrolls away.
  var pinned = false
  @Environment(AppState.self) private var app
  /// Its own, as the "+" drop target's owner: going away, it clears only its own (`unregisterNewWorkspaceButton`).
  @State private var owner = UUID()

  var body: some View {
    let highlighted = app.sidebar.tabDrag?.hoveredTarget == .newWorkspaceButton
    let liveFrames = app.sidebar.dropFramesLive
    Button {
      app.actions.createWorkspace(title: "", icon: "", editTitle: true)
    } label: {
      WorkspaceCreateButtonView(isHighlighted: highlighted, hasWorkspaces: hasWorkspaces)
        .frame(width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize)
        // The whole tile takes the click (its chip is clear at rest), as a workspace's tile does.
        .contentShape(Rectangle())
    }
    .buttonStyle(BouncyButtonStyle.workspace)
    .dewPointerStyle(.link)
    .accessibilityLabel(hasWorkspaces ? "New workspace" : "Create your first workspace")
    .dewToolTip([DewToolTip("\(hasWorkspaces ? "New" : "Create your first") workspace", shortcut: app.keycaps(.createWorkspace))],
                side: .trailing)
    .uiAnchor("sidebar.newWorkspace")
    // E2E: the column's "+" as it is now, outside a drag too (`SidebarUIState.e2eDropFrames`).
    .e2eFrame(pinned ? "sidebar.newWorkspaceButton.pinned" : "sidebar.newWorkspaceButton")
    .padding(3)
    .background(GeometryReader { g in
      Color.clear
        .onAppear { app.sidebar.dropFrames.registerNewWorkspaceButton(g.frame(in: .global).insetBy(dx: 3, dy: 3), pinned: pinned, owner: owner) }
        // Followed during a drag only, as the tiles are (`SidebarUIState.dropFramesLive`).
        .onChange(of: liveFrames ? g.frame(in: .global) : nil) { _, f in
          SidebarDropFrameClosures.runs &+= 1
          if let f { app.sidebar.dropFrames.registerNewWorkspaceButton(f.insetBy(dx: 3, dy: 3), pinned: pinned, owner: owner) }
        }
    })
    .onDisappear { app.sidebar.dropFrames.unregisterNewWorkspaceButton(owner: owner) }
  }
}

/// Workspace tile / header context menu.
struct WorkspaceContextMenuContent: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app

  var body: some View {
    if workspace.isQuick {
      // Quick's name, icon and settings are Dew's, and it's never archived or deleted.
      Text(workspace.titleWithIcon())
      Divider()
      Button("Organize") { AppExtras.appChat?.organize(workspace, in: app) }
        .disabled(AppExtras.appChat?.canOrganize(workspace, in: app) != true)
      Button("Clear") { app.actions.confirmClearWorkspace(workspace) }
        .disabled(!workspace.tabs.contains(where: LockedSection.isClearTarget))
      Divider()
      Button("Show All Workspaces") { app.commandSystem?.env.run(.showAllWorkspaces) }
    } else if workspace.isAgents {
      // Agents' name, icon and settings are Dew's too, and it's never archived or deleted. Its
      // pages are threads' chats: no Clear.
      Text(workspace.titleWithIcon())
      Divider()
      Button("Show All Workspaces") { app.commandSystem?.env.run(.showAllWorkspaces) }
    } else {
      settings
    }
  }

  @ViewBuilder private var settings: some View {
    Text("Settings for \(workspace.titleWithIcon())")
    Divider()
    Button("Rename") { app.actions.goToWorkspace(workspace); workspace.liveState.editingAttribute = .title }
    Button("Change Icon") { app.actions.goToWorkspace(workspace); workspace.liveState.editingAttribute = .icon }
    Button("More Settings") { app.actions.goToWorkspace(workspace); workspace.liveState.editingAttribute = .settings }
    Divider()
    Button("Clean up") { app.actions.confirmClearWorkspace(workspace) }
      .disabled(!workspace.tabs.contains(where: LockedSection.isClearTarget))
    if workspace.closesWhenEmpty {
      Button("Delete") { app.actions.deleteWorkspace(workspace) }.disabled(workspace.isBuiltIn)
    } else {
      Button("Archive") { app.actions.archiveWorkspace(workspace) }.disabled(workspace.isBuiltIn)
      // Deleting outright, with Undo in its toast (as the one-off workspace's Delete above), in the danger colour. Not
      // for a built-in one (the tour's Playground): a coloured item doesn't dim when disabled.
      if !workspace.isBuiltIn {
        Button(role: .destructive) { app.actions.deleteWorkspace(workspace) } label: {
          Text("Delete").foregroundStyle(Color.mildDanger)
        }
      }
    }
    Divider()
    // The Workspaces sheet: every workspace with its pages (`WorkspaceOverviewModalView`).
    Button("Show All Workspaces") { app.commandSystem?.env.run(.showAllWorkspaces) }
  }
}

/// Placeholder overlay (drag visuals live in the floating preview panel and in the rows themselves).
struct SidebarDragOverlay: View {
  let geometry: ShellGeometry
  var body: some View { EmptyView() }
}

/// Bottom controls for workspace-row mode, isolated so `WorkspaceRowSlots.special(app)` doesn't invalidate `SidebarView`.
private struct WorkspaceRowBottomBar: View {
  @Environment(AppState.self) private var app

  var body: some View {
    HStack(spacing: 0) {
      AllWorkspacesButton(compact: true)
      Spacer(minLength: 0)
      HStack(spacing: 4) {
        ForEach(WorkspaceRowSlots.special(app)) { SidebarBottomWorkspaceButton(workspace: $0) }
      }
      Spacer(minLength: 0)
      SidebarCreateButton()
    }
    .padding(.top, 6)
  }
}

/// The workspace row at its frame under the title; only taking clicks while it's out.
/// Reads `Palette` only while `controller.isVisible` so closed rows don't re-evaluate on Magic flips.
private struct WorkspaceRowPlacement: View {
  let controller: WorkspaceRowController
  @Environment(Palette.self) private var palette

  var body: some View {
    let frame = controller.rowFrame
    let visible = controller.isVisible
    let colors: WorkspaceRowView.Colors? = visible ? {
      let dark = palette.resolvedColorScheme == .dark
      return WorkspaceRowView.Colors(
        surface: NSColor(palette.background), highlight: .white, dark: dark,
        glassOpacity: palette.glassFrame ? palette.frameGlassFillOpacity(dark: dark) : nil)
    }() : nil
    WorkspaceRowHost(controller: controller, colors: colors)
      .frame(width: max(1, frame.width), height: max(WorkspaceRowController.rowHeight, frame.height))
      .hintAnchor(.workspaceRow, when: controller.isInteractive)
      .allowsHitTesting(visible)
      .accessibilityHidden(!controller.isInteractive)
      // Laid out there (not offset: an offset platform view's frame and its drawing can part).
      .padding(.leading, frame.minX)
      .padding(.top, frame.minY)
  }
}

/// `EmptyChromeClickNSView` behind SwiftUI: a click past every control drawn over it is on empty chrome.
private struct EmptyChromeClickArea: NSViewRepresentable {
  func makeNSView(context: Context) -> EmptyChromeClickNSView { EmptyChromeClickNSView() }
  func updateNSView(_ view: EmptyChromeClickNSView, context: Context) {}
}
