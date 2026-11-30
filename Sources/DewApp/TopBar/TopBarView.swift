import AppKit
import DewCore
import SwiftUI

/// Top bar: 48 pt (13 top, 30 row, 5 bottom: centred on the cards' band below the 8 pt margin).
/// Left segment = sidebar
/// width when the sidebar is visible (stoplights, sidebar toggle, clean-up, Lazy Search), then the URL row:
/// back/forward, the title pill, and the right cluster (focus mode, Dew Agent, downloads, split screen).
///
/// Hidden top bar (auto-hide / focus mode, not revealed): only the URL row goes (old `:228-230`: opacity 0, no hits);
/// the left segment stays over a visible docked sidebar and comes and goes with it (`ShellGeometry.showsTopBarLeftSegment`).
/// A revealed floating sidebar doesn't change the strip: its panel has its own left segment (`SidebarContainer`).
/// Hidden parts are left out rather than faded: their AppKit chrome (window drag, hover tracking) would otherwise
/// still react over the page.
///
/// Unified top bar (request, 2026-09-29): the URL row sits on the main card's toolbar band (`ShellGeometry`,
/// `PaneCard`), coloured like the page's top, and takes the band's appearance; the row is centred on the band.
/// With the sidebar hidden the left segment sits on the band too. In split screen each card's band has its own row for
/// its own page (2026-09-29): the main one ends inside the main card; the side one has the side page's back /
/// forward and title pill (copy link, reload), then the right-hand buttons.
///
/// The right-hand buttons are on the right panel's band while it is open, and back on the main one when it closes
/// (2026-09-29). Both places end 15 pt from the window's right edge, so the buttons keep one view and never move: opening
/// or closing the panel only swaps the band under them, with no slide across and no fade.
/// Only the `ShellGeometry` fields `TopBarView` reads: resizing a single-pane window leaves this value equal, letting
/// SwiftUI skip `TopBarView.body` on every live-resize frame.
struct TopBarLayout: Equatable {
  var leftSegmentWidth: CGFloat?
  var showsLeftSegment: Bool
  var showsMainSegment: Bool
  var sidebarPanelShown: Bool
  var rowTop: CGFloat
  var sideRowWidth: CGFloat?
  var dockedColumnMaxX: CGFloat
  var edgeToEdge: Bool
  var margin: CGFloat
  /// The sidebar on the window's right (`ShellGeometry.Input.sidebarOnRight`), and its docked column's segment
  /// (`topBarSidebarSegmentWidth`).
  var sidebarOnRight: Bool
  var sidebarSegmentWidth: CGFloat?
  var showsSidebarSegment: Bool

  init(geometry: ShellGeometry) {
    leftSegmentWidth = geometry.topBarLeftSegmentWidth
    showsLeftSegment = geometry.showsTopBarLeftSegment
    showsMainSegment = geometry.showsTopBarMainSegment
    sidebarPanelShown = geometry.sidebarPanelShown
    rowTop = TopBarView.rowTop(geometry)
    if geometry.sideCard != nil, !geometry.input.rightPanelOverlay {
      // To the docked right sidebar's column, which has its own segment, else to the window's edge.
      let end = geometry.topBarSidebarSegmentWidth != nil ? geometry.cardsMaxX - geometry.margin : geometry.input.windowSize.width
      sideRowWidth = max(0, end - geometry.mainCard.maxX)
    } else {
      sideRowWidth = nil
    }
    dockedColumnMaxX = geometry.dockedSidebarColumn.maxX
    edgeToEdge = geometry.input.edgeToEdge
    margin = geometry.margin
    sidebarOnRight = geometry.input.sidebarOnRight
    sidebarSegmentWidth = geometry.topBarSidebarSegmentWidth
    showsSidebarSegment = geometry.showsTopBarSidebarSegment
  }
}

struct TopBarView: View {
  let layout: TopBarLayout
  @Environment(AppState.self) private var app

  /// Space between a card's edge and the controls on its band (the right cluster's 15 pt from the window edge, less the
  /// 8 pt margin).
  static let cardInset: CGFloat = 7
  /// Space between a page's title pill and the right-hand buttons.
  static let buttonsSpacing: CGFloat = 30

  /// The floating sidebar's panel was on screen before this update (read while laying out the one that docks it).
  @State private var panelWasShown = false
  /// How the left segment comes and goes (`TopBarLeftSegmentMotion`), kept in a box written while the body runs: a
  /// state write in the toggle's turn re-ran the bar without animation, which finished the segment's arrival at once
  /// and turned its leaving into the new state's way.
  @State private var segmentWays = TopBarLeftSegmentMotion.Box()

  var body: some View {
    let sidebarVisible = layout.leftSegmentWidth != nil
    // The way it arrives: this update's, from the update that brings it until it goes. The way it leaves: the last
    // update's that showed it (a removed view keeps getting its parents' environment while it leaves).
    let ways = segmentWays.update(now: leftSegmentWay(docked: sidebarVisible), shown: layout.showsLeftSegment)
    let rowTop = layout.rowTop
    let onRight = layout.sidebarOnRight
    HStack(spacing: 0) {
      // With the sidebar on the right it's the stoplights alone (none in full screen).
      if layout.showsLeftSegment, !(onRight && app.isFullScreen) {
        // Over a docked sidebar it heads the column, on the frame; without one it sits on the main card's band. Under the
        // floating panel, which has its own, it keeps only its width (so the URL row stays put): its controls would show
        // through the panel's glass, and be found twice.
        let covered = layout.sidebarPanelShown && !onRight
        TopBarLeftSegment(width: layout.leftSegmentWidth, rowTop: rowTop, editable: !covered, parts: onRight ? .stoplights : .all)
          .modifier(TopBarLeftBandModifier(onMainBand: !sidebarVisible))
          .opacity(covered ? 0 : 1)
          .allowsHitTesting(!covered)
          .accessibilityHidden(covered)
          .nativeZoomButtonActive(!covered)
          .transition(.asymmetric(insertion: .modifier(active: TopBarLeftSegmentMotion.Arrival(progress: 0),
                                                       identity: TopBarLeftSegmentMotion.Arrival(progress: 1)),
                                  removal: .modifier(active: TopBarLeftSegmentMotion.Departure(progress: 0),
                                                     identity: TopBarLeftSegmentMotion.Departure(progress: 1))))

      }
      if layout.showsMainSegment {
        // Isolated in `TopBarMainSegments` so tab switches, Magic band recolours, and Peek open/close do not
        // re-evaluate `TopBarView` or a docked `TopBarLeftSegment` (stoplights, sidebar buttons, window chrome).
        TopBarMainSegments(sidebarVisible: sidebarVisible, rowTop: rowTop, sideRowWidth: layout.sideRowWidth, onRight: layout.sidebarOnRight,
                           rightColumnDocked: layout.sidebarSegmentWidth != nil, sidebarPanelShown: layout.sidebarPanelShown)
          // On the row as a whole, the view this `if` adds and removes: on its children the layout came and went with the
          // default fade instead, the page running over fading icons (370d6f36e).
          .transition(TopBarWipe.transition(fullScreen: app.isFullScreen, edgeToEdge: layout.edgeToEdge))
      }
      // A sidebar on the right, docked and shown: its buttons (the toggle on the outer edge) head its column on the frame.
      if layout.showsSidebarSegment, let width = layout.sidebarSegmentWidth {
        if !layout.showsMainSegment { Spacer(minLength: 0) }
        TopBarLeftSegment(width: width, rowTop: rowTop, parts: .sidebarButtons(outset: 0))
          .transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    // The window's top margin, above the cards, drags and zooms the window wherever the segments don't: a hidden top bar
    // (auto-hide, focus mode), a Peek, above a floating sidebar's panel. The window server moves the window from none of
    // the title-bar strip (`RootHostingView.opaqueRectForWindowMoveWhenInTitlebar`). Behind the segments, never over a card.
    .frame(maxHeight: .infinity, alignment: .top)
    .background(alignment: .top) {
      if layout.margin > 0 {
        TopBarWindowChrome(onHover: { _ in }, alwaysShowTopBar: !app.preferences.enableAutoHideTopBar, identifier: "topbar.dragStrip.margin")
          .frame(height: layout.margin)
      }
    }
    // How the left segment comes and goes, decided when it does: a transition is kept from when the view came, and
    // set on the segment itself it wouldn't reach it. One key each way: the arrival's modifier never sees the leaving
    // way change (an environment change in an unanimated update finished the arrival).
    .environment(\.topBarLeftSegmentArriving, ways.arriving)
    .environment(\.topBarLeftSegmentLeaving, ways.leaving)
    // The fig light's system zoom button: laid from here, the strip, which stays while the left segment comes and goes.
    .nativeZoomButtonHost()
    // The page's row follows the left segment's buttons when full screen takes the stoplights away or brings them back.
    .animationWrapper(.fastSnap, value: app.isFullScreen)
    // "Your buttons": the bars' buttons glide to a new layout, whatever changed it (a drop changes it outside
    // `withAnimation`, `ButtonEditing.dragEnded`).
    .animationWrapper(.fastSnap, value: app.preferences.buttonLayout)
    .onAppear { panelWasShown = layout.sidebarPanelShown }
    .onChange(of: layout.sidebarPanelShown) { _, shown in panelWasShown = shown }
  }

  /// How the left segment comes and goes now (`TopBarLeftSegmentMotion`): heading a docked sidebar, with the sidebar's own
  /// slide (the stoplights stay over the column, and the card's edge never passes under them); on the main card's band,
  /// wiped by the page's top edge as the bar's other rows are; heading a sidebar shown without the top bar, sliding out to
  /// the left. Shown only now over the column the floating panel docks into (the top bar hidden, or coming back as focus
  /// mode ends), it takes over from the panel's header, which fades out on its way to the docked stoplights
  /// (`SidebarContainer`): it fades in on the same way.
  private func leftSegmentWay(docked: Bool) -> TopBarLeftSegmentMotion.Way {
    if docked, panelWasShown {
      return .handoff(shift: app.isFullScreen ? 0 : TopBarLeftSegment.cardStoplightsInset - TopBarLeftSegment.stoplightsInset,
                      slide: -(layout.dockedColumnMaxX + FloatingSidebarShadow.reach))
    }
    if docked { return .slide(-(layout.dockedColumnMaxX + FloatingSidebarShadow.reach)) }
    return layout.showsMainSegment ? .wipe(TopBarWipe.range(fullScreen: app.isFullScreen, edgeToEdge: layout.edgeToEdge)) : .moveLeading
  }

  /// The side page's pill's least room in split screen, before the buttons after it fold.
  static let sidePillReserve: CGFloat = 120

  /// The row's top in the strip: centred on the band below the top margin (13 pt; 9 edge to edge).
  static func rowTop(_ geometry: ShellGeometry) -> CGFloat {
    geometry.margin + (Metrics.topBarHeight - geometry.margin - Metrics.topBarRowHeight) / 2
  }
}

/// A page title's words' width at the bar's 13 pt medium, measured once per title (the last one kept): what the side page's
/// title asks for when a right sidebar's row may fold (`SidebarRowFold`), so a layout or a slide never measures it again.
@MainActor enum TitleWordsWidth {
  /// The last few titles (the main page's and the side page's pills both ask).
  private static var known: [String: CGFloat] = [:]

  static func of(_ text: String) -> CGFloat {
    if let width = known[text] { return width }
    let width = ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width)
    if known.count >= 8 { known.removeAll(keepingCapacity: true) }
    known[text] = width
    return width
  }
}

/// What the side page's title asks for (`SidebarRowFold.need`) and the room the row last had for it: a plain reference,
/// not watched by SwiftUI, so writing it re-renders nothing.
@MainActor final class SideTitleNeed {
  /// The side pill's room with no buttons after it, the buttons' width with each count folded, and the row's whole with
  /// its "…" (for the project in it alone).
  struct Fit: Equatable {
    var room: CGFloat
    var widths: [CGFloat]
    var withOverflow: CGFloat
    /// How much wider Ask Dew's key is with its words (nil: not in the row).
    var dewAgentWords: CGFloat?

    /// The steps for a pill with a project button `project` wide whole and as its icon (`SidebarRowFold.steps`).
    func steps(project: Project?) -> [CGFloat] {
      SidebarRowFold.steps(rowWidths: widths, rowWithOverflow: withOverflow, project: project.map { ($0.whole, $0.icon) },
                           dewAgentWords: dewAgentWords)
    }

    /// How many fold for a title needing `need` in a pill with its own `parts` and its project button.
    func folded(need: CGFloat, parts: CGFloat, project: Project?) -> Int {
      SidebarRowFold.folded(room: room, need: SidebarRowFold.pillNeed(parts: parts, titleNeed: need, reserve: TopBarView.sidePillReserve),
                            widths: steps(project: project))
    }
  }

  /// A local page's project button: whole and as its icon.
  struct Project: Equatable {
    var whole: CGFloat
    var icon: CGFloat
  }

  var need = SidebarRowFold.titleWords
  /// The side pill's own parts: `TitleBarPill.minimumWidth` without the title's least or a breadcrumb (the side pill
  /// shows none), and the favicon with its 4 pt.
  var parts: CGFloat = 0
  /// Its project button, nil without one.
  var project: Project?
  var fit: Fit?

  /// A new need, new parts or a new project button, the row re-rendered (`refolds`) only when that changes how many fold.
  func take(need value: CGFloat? = nil, parts newParts: CGFloat? = nil, project newProject: Project?? = nil, refolds: Binding<Int>) {
    let newNeed = value ?? need, newParts = newParts ?? parts, nextProject = newProject ?? project
    guard newNeed != need || newParts != parts || nextProject != project else { return }
    let changes = fit.map {
      (nextProject == nil) != (project == nil)
        || $0.folded(need: newNeed, parts: newParts, project: nextProject) != $0.folded(need: need, parts: parts, project: project)
    } ?? true
    need = newNeed
    parts = newParts
    project = nextProject
    if changes { refolds.wrappedValue &+= 1 }
  }
}

/// The side card's row's buttons as one row (`SidebarRowFold`): how many fold and whether the side page's pill has a
/// project button (it folds first). Plain values, handed to the views that draw them, so SwiftUI compares them as they
/// are and draws those views again only when they change (arrays of buttons in their place made the right-hand buttons
/// and the sidebar's row run their bodies again on every update of the bar: a toggle cost 25 ms more of the main thread).
struct SideRowFold: Equatable {
  var count: Int
  var project: Bool
  /// Ask Dew's words are its first step (its key in the row, `SidebarRowFold.steps`).
  var dewAgentWords = false

  /// What it makes of the buttons as they are: the right-hand ones that show, the sidebar's row's, what the one "…"
  /// lists, and how the project button shows.
  @MainActor func split(_ app: AppState) -> SideRowSplit {
    let split = SidebarRowFold.split([BarButtons.shown(.topBar, app: app), BarButtons.shown(.sidebar, app: app)], folding: count,
                                     project: project, dewAgentWords: dewAgentWords)
    return SideRowSplit(cluster: split.shown[0], row: split.shown[1], folded: split.folded, project: split.project,
                        compactDewAgent: split.compactDewAgent)
  }
}

/// `SideRowFold.split`: the right-hand buttons that show, the sidebar's row's, and what its one "…" lists.
struct SideRowSplit: Equatable {
  var cluster: [ButtonLayout.Item]
  var row: [ButtonLayout.Item]
  var folded: [ButtonLayout.Item]
  /// The side page's project button (nil without one); folded, it's in the row's "…" too.
  var project: ProjectFold?
  /// Ask Dew's key shows its glyph, not its words.
  var compactDewAgent = true

  /// The row has its "…": a button or the project folded.
  var hasOverflow: Bool { !folded.isEmpty || project == .folded }
}

/// Reads the side page's title and keeps what it asks for (measured once per title) in `need`: nothing drawn, so a title
/// change re-renders this alone (not the side pill's parts, `SidePillPartsProbe`), and the row (`refolds`) only when the
/// new need changes the row's fold.
private struct SideTitleNeedProbe: View {
  let need: SideTitleNeed
  @Binding var refolds: Int
  @Environment(AppState.self) private var app

  var body: some View {
    let tab = app.splitScreenShowsSideTab ? app.currentWorkspace?.secondaryTab : nil
    let now = SidebarRowFold.need(titleWidth: TitleWordsWidth.of(tab?.drawnTitle ?? ""))
    Color.clear
      .onAppear { need.take(need: now, refolds: $refolds) }
      .onChange(of: now) { _, value in need.take(need: value, refolds: $refolds) }
  }
}

/// Reads what the side pill shows besides its title (its controls and buttons: `TitleBarPill.minimumWidth`) and keeps its
/// own parts in `need`, as `SideTitleNeedProbe` does the title's.
private struct SidePillPartsProbe: View {
  let need: SideTitleNeed
  @Binding var refolds: Int
  @Environment(AppState.self) private var app

  var body: some View {
    let tab = app.splitScreenShowsSideTab ? app.currentWorkspace?.secondaryTab : nil
    let parts = tab.map { tab in
      let crumb = app.layout.leftPanelFloatingEnabled && app.focus.focusModeCache != true && tab.workspace != nil
      return TitleBarPill.minimumWidth(tab: tab, side: true, app: app) - ButtonFit.titleMinimum
        - (crumb ? ButtonFit.breadcrumbMinimum : 0) + 19
    } ?? 0
    // Its project button (not in `minimumWidth` for a side pill: it folds with the row, `SidebarRowFold.steps`).
    let project = tab.flatMap { TitleBarPill.projectWidths(tab: $0, app: app) }.map { SideTitleNeed.Project(whole: $0.whole, icon: $0.icon) }
    Color.clear
      .onAppear { need.take(parts: parts, project: .some(project), refolds: $refolds) }
      .onChange(of: parts) { _, value in need.take(parts: value, refolds: $refolds) }
      .onChange(of: project) { _, value in need.take(project: .some(value), refolds: $refolds) }
  }
}

/// Applies the main card's toolbar band tint to `TopBarLeftSegment` only when it sits on the main card's band
/// (sidebar hidden); while docked over the sidebar it reads neither `displayedPrimaryTab` nor `palette`.
private struct TopBarLeftBandModifier: ViewModifier {
  let onMainBand: Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  func body(content: Content) -> some View {
    content.toolbarBand(onMainBand ? PaneToolbarTint.main(app, palette: palette) : nil)
  }
}

/// The main URL row + right-hand buttons (and split-screen side row), isolated from `TopBarView` so tab switches,
/// Magic band recolours, and Peek open/close don't re-evaluate `TopBarView` or a docked `TopBarLeftSegment`.
private struct TopBarMainSegments: View {
  let sidebarVisible: Bool
  let rowTop: CGFloat
  let sideRowWidth: CGFloat?
  /// The sidebar on the right: with a docked column (`rightColumnDocked`) the cluster ends the card's inset before its
  /// segment; otherwise the sidebar's buttons end the cluster (under its floating panel, only their room).
  var onRight = false
  var rightColumnDocked = false
  var sidebarPanelShown = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  /// What the side page's pill asks for besides the bar's own layout (its title's need, its own parts), kept by
  /// `SideTitleNeedProbe` where SwiftUI doesn't watch it; `titleFolds` re-renders the bar only when a change of those
  /// flips the sidebar's row fold.
  @State private var sideTitleNeed = SideTitleNeed()
  @State private var titleFolds = 0

  var body: some View {
    let mainTint = PaneToolbarTint.main(app, palette: palette)
    // Behind a Peek the page's row hides: its card shrinks and blurs under the Peek, which has its own buttons. The
    // sidebar's stay. At once, not faded: each frame of a fade had AppKit work out the window's drag regions again,
    // ~50 ms of dropped frames per Peek on a real profile.
    let peek = ModalLayer.peekShown(app)
    let sideWidth = sideRowWidth
    // The page's row, then the right-hand buttons: they get what the row leaves at its least, and fold when it's
    // short (`TopBarRowLayout`).
    TopBarRowLayout {
      // Split screen: the main page's row; otherwise the focused page's (the main one). With the right-hand buttons
      // after it, it keeps its least room ("Your buttons": the title at its least, the pill's own buttons folded),
      // worked out by the row itself from what its pill shows (`TopBarMainSegment.minimumExtra`).
      TopBarMainSegment(tab: sideWidth == nil ? app.focusedTab : app.mainPaneTab,
                        minimumExtra: sideWidth == nil ? (sidebarVisible ? TopBarView.cardInset : 0) + TopBarView.buttonsSpacing : nil)
        .toolbarBand(mainTint)
        // Starting at the main card's edge (a sidebar to its left), the row keeps off it like it keeps off the right one.
        .padding(.leading, sidebarVisible ? TopBarView.cardInset : 0)
        .padding(.trailing, sideWidth == nil ? TopBarView.buttonsSpacing : TopBarView.cardInset)
        .padding(.top, rowTop)
        .padding(.bottom, Metrics.topBarHeight - rowTop - Metrics.topBarRowHeight)
        .background(chrome("topbar.dragStrip"))
        // A main card narrower than the row (a small window with a wide sidebar and split screen) cuts the row off rather
        // than pushing the whole bar past the window's edges, stoplights and right-hand buttons with it.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .opacity(peek ? 0 : 1)
        .allowsHitTesting(!peek)
      // The right-hand buttons. In split screen they end the side card's row, after the side page's back / forward and
      // title pill, or an extension's side panel's icon and name (nothing before them over another side view: downloads…).
      // Beside the side page with a right sidebar's buttons at the end: everything after the side page's title as one row
      // with one "…" (`sideRowSplit`).
      let rowFold = sideRowFold(sideWidth: sideWidth)
      let split = rowFold?.split(app)
      HStack(spacing: TopBarView.buttonsSpacing) {
        if sideWidth != nil {
          Group {
            if app.splitScreenShowsSideTab, let sideTab = app.currentWorkspace?.secondaryTab {
              TopBarNavigation(tab: sideTab, side: true, showsWorkspace: false, project: split?.project)
            } else if let id = app.rightPanel.extensionSidePanelID, app.rightPanel.showing, let extensions = app.extensions {
              extensions.sidePanelTitle(id)
            } else {
              Color.clear
            }
          }
          // A narrow panel cuts the pill off rather than pushing the buttons off their place; the side page's pill keeps
          // its least room, and the buttons after it fold first.
          .frame(minWidth: app.splitScreenShowsSideTab ? TopBarView.sidePillReserve : 0, maxWidth: .infinity, alignment: .leading)
          .clipped()
          .transition(.opacity)
        }
        TopBarRightButtons(rowFold: rowFold)
          .layoutPriority(1)
        // A right sidebar not docked and shown: its buttons end the cluster (under its floating panel, only their room).
        if onRight, !rightColumnDocked {
          let covered = sidebarPanelShown
          TopBarLeftSegment(width: nil, rowTop: 0, editable: !covered, rowFold: rowFold, parts: .inlineSidebarButtons)
            .background {
              if sideWidth != nil {
                SideTitleNeedProbe(need: sideTitleNeed, refolds: $titleFolds)
                SidePillPartsProbe(need: sideTitleNeed, refolds: $titleFolds)
              }
            }
            // 10 pt after the right-hand buttons; with none showing (all in the "…"), the pill's 30 pt before it.
            .padding(.leading, split?.cluster.isEmpty == true ? -TopBarView.buttonsSpacing : 10 - TopBarView.buttonsSpacing)
            .opacity(covered ? 0 : 1)
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            .layoutPriority(1)
        }
      }
      .frame(height: Metrics.topBarRowHeight)
      .toolbarBand(sideWidth == nil ? mainTint : PaneToolbarTint.side(app, palette: palette))
      .padding(.leading, sideWidth == nil ? 0 : ShellGeometry.handleColumn + TopBarView.cardInset)
      // Before a right sidebar's docked column (which heads with its own buttons): the card's inset.
      .padding(.trailing, onRight && rightColumnDocked ? TopBarView.cardInset : 15)
      .padding(.top, rowTop)
      .padding(.bottom, Metrics.topBarHeight - rowTop - Metrics.topBarRowHeight)
      .frame(width: sideWidth)
      .background(chrome("topbar.dragStrip.right"))
      .opacity(peek ? 0 : 1)
      .allowsHitTesting(!peek)
    }
  }

  /// A right sidebar hidden in split screen, the side page showing: the right-hand buttons and the sidebar's row as one row
  /// with one "…" (`SidebarRowFold`), worked out with the bar's layout from what shows; nil otherwise (each folds on its
  /// own, as while customizing, where each place's "…" lists that place's buttons to edit). The pill's room: the side
  /// row's (from the handle's column and the card's inset to 15 pt before the window's edge) less the 30 pt after the pill
  /// and the toggle; the buttons take theirs with 10 pt after each group that shows. The pill's parts and its title's need
  /// come from `sideTitleNeed`, which SwiftUI doesn't watch: this reads neither the title nor the side page's controls.
  private func sideRowFold(sideWidth: CGFloat?) -> SideRowFold? {
    guard let sideWidth, onRight, !rightColumnDocked, app.splitScreenShowsSideTab, !app.buttonEditing.isEditing else { return nil }
    let sections = [BarButtons.shown(.topBar, app: app), BarButtons.shown(.sidebar, app: app)]
    let button = Metrics.topBarButtonMaxWidth
    // Ask Dew in the row: its key with its glyph here (its words are a step of their own, `dewAgentWords`).
    func measure(_ shown: [[ButtonLayout.Item]], _ overflow: Bool) -> CGFloat {
      let cluster = TopBarRightButtons.width(ButtonFold(shown: shown[0], folded: []))
      let row = shown[1].reduce(CGFloat(0)) {
        $0 + ($1.isSpace ? ButtonSpaceSlot.barWidth : $1 == .builtIn(.dewAgent) ? DewAgentKeyWidth.glyph : button)
      } + (overflow ? button : 0)
      let parts = shown[1].count + (overflow ? 1 : 0)
      return (cluster > 0 ? cluster + 10 : 0) + (parts > 0 ? row + CGFloat(parts - 1) * 5 + 10 : 0)
    }
    let widths = SidebarRowFold.widths(sections, measure: measure)
    let room = sideWidth - ShellGeometry.handleColumn - TopBarView.cardInset - 15 - TopBarView.buttonsSpacing - button
    let dewAgent = sections[1].contains(.builtIn(.dewAgent))
    let fit = SideTitleNeed.Fit(room: room, widths: widths, withOverflow: measure(sections, true),
                                dewAgentWords: dewAgent ? DewAgentKeyWidth.words - DewAgentKeyWidth.glyph : nil)
    sideTitleNeed.fit = fit
    _ = titleFolds
    let project = sideTitleNeed.project
    return SideRowFold(count: fit.folded(need: sideTitleNeed.need, parts: sideTitleNeed.parts, project: project), project: project != nil,
                       dewAgentWords: dewAgent)
  }

  /// The URL row's (`topbar.dragStrip`) and the right-hand buttons' (`topbar.dragStrip.right`) window chrome.
  private func chrome(_ identifier: String) -> some View {
    TopBarWindowChrome(onHover: { _ in }, alwaysShowTopBar: !app.preferences.enableAutoHideTopBar,
                       setAlwaysShowTopBar: { on in
                         app.preferences.enableAutoHideTopBar = !on
                         app.layout.autoHideTopBar = !on
                       }, identifier: identifier, customizeButtons: { [app] in app.customizeButtons() })
  }
}

/// Left segment: stoplights (hidden in full screen), `sidebar.left`, then the sidebar's row at the segment's end over a
/// sidebar ("Your buttons", `ButtonLayout.sidebar`): by default Lazy Search alone, as main has it (the
/// Command Line (⌘K) is Lazy Search's "Search all Dew Commands" row, and Clear sits on the workspace's own row,
/// `WorkspaceActionsRow`). The person's own buttons and any built-in moved here join it; what doesn't fit folds into
/// its "…" (`ButtonFold`, picked as the row is laid out). Dragged narrower than the narrowest sidebar (letting go there
/// hides it), its buttons hide when they no longer fit instead of spilling onto the page's row, as a page's title does
/// (report, 2026-10-13). The stoplights and the sidebar toggle stay: the segment grows past the sidebar to keep them,
/// pushing the page's row along.
struct TopBarLeftSegment: View {
  let width: CGFloat?
  /// Row top in the strip (`TopBarView.rowTop`), in line with the URL row.
  let rowTop: CGFloat
  /// The segment's height: the strip's, or less in the floating sidebar's panel (which starts below the window's top).
  var height: CGFloat = Metrics.topBarHeight
  /// The segment's left edge in the window (the floating sidebar's panel starts inside it).
  var minX: CGFloat = 0
  /// Heads the floating sidebar's panel (`SidebarContainer`), over the main card.
  var floating = false
  /// Customizable ("Your buttons"): not the strip's segment while the floating panel covers it (the panel's is), nor the
  /// panel's while it's hidden (still mounted off screen): the two would register the same drop area.
  var editable = true
  /// At the right-hand cluster's end (`.inlineSidebarButtons`) beside the side page: the row's buttons that show and the
  /// one "…" for both groups, just before Lazy Search (`TopBarMainSegments.sideRowSplit`), the toggle always out. A plain
  /// value, so this re-renders only when it changes.
  var rowFold: SideRowFold?
  /// What it holds: everything (the sidebar on the left), or, with the sidebar on the right, the stoplights alone at the
  /// strip's left end and the sidebar's buttons at its right end (`TopBarView`, the floating panel's header).
  var parts: Parts = .all

  enum Parts: Equatable {
    case all
    case stoplights
    /// Mirrored: the sidebar's row, then its toggle on the outer edge. `outset`: from the segment's right edge to the
    /// window's (the floating panel's inset), so the toggle sits where the strip's does.
    case sidebarButtons(outset: CGFloat)
    /// Mirrored, as buttons only (no band, padding or window chrome of its own): the end of the right-hand cluster while
    /// a right sidebar isn't docked and shown.
    case inlineSidebarButtons

    var hasStoplights: Bool { !isMirrored }
    var hasButtons: Bool { self != .stoplights }
    var isMirrored: Bool {
      switch self {
      case .sidebarButtons, .inlineSidebarButtons: return true
      case .all, .stoplights: return false
      }
    }
  }
  /// The stoplights' distance from the window's left edge over a docked sidebar, on the frame.
  static let stoplightsInset: CGFloat = 15
  /// Their distance on the main card's band (the sidebar hidden) and on the floating panel over it: the space the
  /// split-screen glyph, the bar's last, leaves at the window's right edge, so the bar's two ends match
  /// (2026-10-15). Its button ends 15 pt from the edge, the 23 pt symbol is centred in the 35 pt button (6 pt) and its
  /// ink stops 2 pt inside the symbol's frame. The panel's stoplights stay on the band's when it slides over them.
  static let cardStoplightsInset: CGFloat = 23
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var showingOverflow = false
  /// The side page's project card, from the row's "…" (`projectTab`).
  @State private var showingProjectCard = false
  private var sidebarVisible: Bool { width != nil }

  /// Customizing the buttons, in this segment.
  private var isEditing: Bool { editable && app.buttonEditing.isEditing }

  /// Space before the stoplights. In full screen (no stoplights) the sidebar toggle starts at `stoplightsInset`: its
  /// glyph then sits as far in as the split-screen one.
  private var leading: CGFloat {
    let onFrame = sidebarVisible && !floating
    return (onFrame || app.isFullScreen ? Self.stoplightsInset : Self.cardStoplightsInset) - minX
  }

  /// Mirrored (the sidebar's buttons on the right): the toggle 15 pt in from the window's right edge, where the
  /// right-hand cluster's last button ends, over the docked column, on a card's band or on the floating panel.
  private var mirroredTrailing: CGFloat {
    guard case .sidebarButtons(let outset) = parts else { return Metrics.appMargin }
    return Self.stoplightsInset - outset
  }

  var body: some View {
    if parts == .inlineSidebarButtons {
      buttons
    } else {
      segment
    }
  }

  private var segment: some View {
    AtLeastWidthLayout(width: width) {
      HStack(spacing: 10) {
        if parts.hasStoplights, !app.isFullScreen {
          TrafficLightsView().padding(.trailing, 5)
        }
        if parts.hasButtons { buttons }
      }
      .padding(.leading, parts.isMirrored ? Metrics.appMargin : leading)
      .padding(.trailing, parts.isMirrored ? mirroredTrailing : Metrics.appMargin)
      .padding(.top, rowTop)
      .padding(.bottom, height - rowTop - Metrics.topBarRowHeight)
    }
    .frame(height: height, alignment: .leading)
    // Entering or leaving full screen takes the stoplights away or brings them back: the buttons after them glide.
    .animationWrapper(.fastSnap, value: app.isFullScreen)
    // Hovering the header only keeps an already shown sidebar open. It
    // never reveals a hidden floating sidebar: the left edge does that (EdgeRevealController), which also hides it
    // again; a sidebar opened from here stayed open for good.
    .background(TopBarWindowChrome(onHover: { _ in }, alwaysShowTopBar: !app.preferences.enableAutoHideTopBar, setAlwaysShowTopBar: { on in
      app.preferences.enableAutoHideTopBar = !on
      app.layout.autoHideTopBar = !on
    }, identifier: parts.isMirrored ? "topbar.dragStrip.sidebar" : "topbar.dragStrip.left",
       customizeButtons: { [app] in app.customizeButtons() }))
  }

  /// The buttons after the stoplights: the sidebar toggle, then the row's at the segment's end over a sidebar (on the
  /// band, after it).
  @ViewBuilder
  private var buttons: some View {
    let editing = isEditing
    let items = BarButtons.shown(.sidebar, app: app)
    let mirrored = parts.isMirrored
    // Worked out once per update (`SideRowFold.split`).
    let split = rowFold?.split(app)
    HStack(spacing: 10) {
      if !mirrored { toggle }
      // Left out when empty: it would still take the spacing before it.
      if !items.isEmpty || editing || split?.hasOverflow == true {
        // The spacer and the row as one: one gap after the toggle, not one either side of a spacer with nothing to
        // take (the narrowest sidebar's row is Ask Dew and Lazy Search, whole, in what's left). Mirrored (the sidebar
        // on the right), the spacer follows the row, the toggle last.
        HStack(spacing: 0) {
          if sidebarVisible, !mirrored { Spacer(minLength: 0) }
          // On the main card's band (the sidebar hidden) it folds as it would over the sidebar shown: it never takes the
          // page's row's room. Only as wide as its buttons there: a `.frame(maxWidth:)` took all of
          // that room, and the page's back button sat where the hidden sidebar would end, alone mid-bar (2026-11-26).
          // At the right-hand cluster's end (a right sidebar not docked) it takes only its buttons' room, next to them, or
          // shows what the side page's pill leaves it, with the right-hand buttons' "…" (`rowFold`, `SidebarRowFold`).
          AtMostWidthLayout(width: sidebarVisible || parts == .inlineSidebarButtons ? nil : bandRoom) {
            row(items, editing: editing, split: split)
          }
          // Offered all the room after the toggle (the spacer takes what's left), so it folds only when short of it.
          .layoutPriority(1)
          if sidebarVisible, mirrored { Spacer(minLength: 0) }
        }
        // Over the sidebar the spacer is in here: as the toggle's, so the toggle keeps its whole width before the spacer
        // takes any. On the band (no spacer) the row goes before the toggle, as it did.
        .layoutPriority(sidebarVisible ? 0 : 1)
      }
      if mirrored { toggle }
    }
    // The whole row takes drops while customizing (left of the first: before it).
    .background {
      if editing { ButtonEditingProbe { app.buttonEditing.setBarProbe($0, present: $1, for: .sidebar) } }
    }
    .e2eFrame("topbar.sidebarRow")
  }

  /// The sidebar's toggle (`sidebar.left`, or `sidebar.right` with the sidebar on the right).
  private var toggle: some View {
    Button {
      let wasShowing = app.layout.showLeftPanel
      withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) }
      if wasShowing && !app.layout.showLeftPanel && !app.focus.focusMode {
        app.actions.hints.signal(.sidebarHidden)
      }
    } label: {
      Image(systemName: parts.isMirrored ? "sidebar.right" : "sidebar.left")
    }
    .buttonStyle(TopBarButtonStyle())
    .dewToolTip([DewToolTip(sidebarToggleTitle, shortcut: app.keycaps(.toggleLeftPanel))])
    // Pointer action: sidebar-toggle-menu
    .contextMenu {
      Menu("Sidebar Position") {
        ForEach(SidebarPlacement.allCases, id: \.self) { placement in
          Button {
            app.sidebarPlacement = placement
          } label: {
            if placement == app.layout.sidebarPlacementShown { Label(placement.title, systemImage: "checkmark") } else { Text(placement.title) }
          }
        }
      }
    }
    .accessibilityIdentifier("topbar.sidebarToggle")
    .uiAnchor("topbar.sidebarToggle")
    // (The tour asks for a closed sidebar back here: `TourScript.openSidebar`.)
    .hintAnchor(.sidebarToggle)
  }

  /// The row's buttons as wide as the room lets them be: the first variant that fits (`ButtonFold`), its "…" listing the
  /// rest. Narrower than the narrowest sidebar, the ones with no room hide instead, with no "…". Beside the side page
  /// (`split`) the one fold decided with the right-hand buttons, its "…" just before Lazy Search (the same views, so
  /// coming to it or leaving it glides).
  private func row(_ items: [ButtonLayout.Item], editing: Bool, split: SideRowSplit?) -> some View {
    let folds = split != nil || (width ?? .infinity) >= Metrics.sidebarMinWidth
    let variants = split.map { [ButtonFold(shown: $0.row, folded: $0.folded, compactDewAgent: $0.compactDewAgent)] }
      ?? ButtonFold.variants(items, dewAgentWords: true)
    return ViewThatFits(in: .horizontal) {
      ForEach(variants) { fold in
        HStack(spacing: 5) {
          ForEach(Self.entries(fold, more: folds, projectFolded: split?.project == .folded,
                               before: split == nil ? nil : .builtIn(.lazySearch)), id: \.self) { item in
            if let item {
              rowButton(item)
                .editableButton(item, in: .sidebar, app: app, id: "sidebar.\(item.id)", enabled: editable)
                .environment(\.dewAgentButtonCompact, fold.compactDewAgent)
            } else {
              overflowButton(fold.folded, projectTab: split?.project == .folded ? app.currentWorkspace?.secondaryTab : nil)
            }
          }
        }
      }
    }
    // While customizing: an empty row is still somewhere to drop (a button wide), and the outline is drawn inside the
    // buttons' own frame, so nothing moves or grows.
    .frame(minWidth: editing && items.isEmpty ? 44 : nil, minHeight: editing && items.isEmpty ? Metrics.topBarButtonHeight : nil)
    .overlay {
      if editing { ButtonEditing.outline }
    }
  }

  /// `fold`'s buttons in order with its "…" (nil) when it has one and `more`: just before `before`, else at the end.
  static func entries(_ fold: ButtonFold, more: Bool, projectFolded: Bool = false, before: ButtonLayout.Item?) -> [ButtonLayout.Item?] {
    var entries: [ButtonLayout.Item?] = fold.shown
    if more, !fold.folded.isEmpty || projectFolded { entries.insert(nil, at: before.flatMap { fold.shown.firstIndex(of: $0) } ?? entries.endIndex) }
    return entries
  }

  /// The row's "…", listing `folded` (and `projectTab`'s project, folded there beside the side page).
  private func overflowButton(_ folded: [ButtonLayout.Item], projectTab: BrowserTab? = nil) -> some View {
    Button { showingOverflow.toggle() } label: { Image(systemName: "ellipsis") }
      .buttonStyle(TopBarButtonStyle())
      .dewToolTip([DewToolTip("More buttons")])
      .accessibilityLabel("More buttons")
      .accessibilityIdentifier("topbar.overflow.sidebar")
      .e2eFrame("topbar.overflow.sidebar")
      .uiAnchors(ButtonLayout.anchorIDs(folded))
      .dewPopover(isPresented: $showingOverflow, arrowEdge: .bottom) {
        ButtonOverflowList(app: app, items: folded, place: .sidebar, project: projectTab,
                           openProject: { showingProjectCard = true }) { showingOverflow = false }
          .inWindowAppearance()
      }
      .localProjectCard(tab: projectTab, isPresented: $showingProjectCard)
  }

  /// One of the row's buttons: Lazy Search as it always was here, Ask Dew on its raised key (its default place since
  /// 2026-11-26; its words since 2026-11-28), any other as `TopBarItemButton`.
  @ViewBuilder private func rowButton(_ item: ButtonLayout.Item) -> some View {
    if item == .builtIn(.dewAgent) {
      TopBarDewAgentButton(raised: true)
    } else if item == .builtIn(.lazySearch) {
      Button { app.openCommandBar?(CommandBarRequest(mode: .search)) } label: {
        Image(systemName: "magnifyingglass")
      }
      .buttonStyle(TopBarButtonStyle())
      .dewToolTip([DewToolTip("Lazy Search", shortcut: app.keycaps(.lazySearch))])
      .accessibilityIdentifier("topbar.lazySearch")
      .uiAnchor("topbar.lazySearch")
      .hintAnchor(.lazySearchButton)
    } else {
      TopBarItemButton(item: item)
    }
  }

  /// The row's room on the band: what it would have over the sidebar at its saved width, after the window's buttons, the
  /// toggle and their spacing (from the window's metrics, not measured).
  private var bandRoom: CGFloat {
    let lights = app.isFullScreen ? 0 : CGFloat(3) * Metrics.stoplightSize + 2 * Metrics.stoplightSpacing + 5 + 10
    return max(0, app.layout.savedLeftPanelWidth - Self.stoplightsInset - lights - Metrics.topBarButtonMaxWidth - 10 - Metrics.appMargin)
  }

  private var sidebarToggleTitle: String {
    let layout = app.layout
    let name = layout.sidebarOnRight ? "sidebar" : "left panel"
    if layout.showLeftPanel { return !app.focus.focusMode && layout.leftPanelFloatingEnabled ? "Lock \(name)" : "Hide \(name)" }
    return "Show \(name)"
  }
}

/// Lays its content out `width` wide (as proposed when nil), or as wide as the content needs when that's more.
private struct AtLeastWidthLayout: Layout {
  let width: CGFloat?

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = subviews.first?.sizeThatFits(ProposedViewSize(width: width ?? proposal.width, height: proposal.height)) ?? .zero
    return CGSize(width: max(width ?? 0, size.width), height: size.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

/// Offers its content at most `width` (what's proposed when nil) and is as wide as the content then is: unlike
/// `.frame(maxWidth:)`, which takes all of the room up to it whatever the content needs.
private struct AtMostWidthLayout: Layout {
  let width: CGFloat?

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let room = width.map { min(proposal.width ?? $0, $0) } ?? proposal.width
    return subviews.first?.sizeThatFits(ProposedViewSize(width: room, height: proposal.height)) ?? .zero
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

/// Ask Dew, in the sidebar's row by default or in the top bar's cluster: the tour's anchor, its tooltips, and its lit
/// look while the chat shows or the page is being reworded. In the sidebar's row (`raised`) it says "Ask Dew" on a
/// raised glass key, next to Lazy Search (picked from real-app captures:
/// words only"); where the row is too narrow for the words (`dewAgentButtonCompact`, the narrowest sidebar), its glyph on
/// the same key. Among the top bar's buttons it's its glyph, as theirs are.
struct TopBarDewAgentButton: View {
  var raised = false
  @Environment(\.toolbarInk) private var ink
  @Environment(\.dewAgentButtonCompact) private var compact
  @Environment(AppState.self) private var app

  var body: some View {
    // `dew.sparkle.filled` in Dew Agent's colour while the chat shows or the page is being reworded (then it pulses); the
    // words in Dew Agent's colour then. Hidden with Ask Dew off in Settings › AI (`BarButtons.applies`).
    let dewAgentActive = app.rightPanel.showing && app.rightPanel.sideViewType == .assistant
    let rewording = app.mainPaneTab?.liveState.isDewAgentRewording == true
    let lit = dewAgentActive || rewording
    let tint = lit ? ink?.accent(.dewAgent) ?? .dewAgent : ink?.icon ?? .secondary
    let symbol = DewImage.symbol(lit ? .dewAgentFilled : .dewAgent).pulsing(rewording, intensity: .strong)
    Group {
      if raised {
        Button { app.commandSystem?.env.run(.toggleAssistant) } label: {
          Group {
            if compact {
              symbol.font(.system(size: Metrics.dewAgentKeyGlyphSize))
            } else {
              Text("Ask Dew").font(.system(size: 13, weight: .medium)).pulsing(rewording, intensity: .soft)
            }
          }
          .foregroundColor(tint)
        }
        .buttonStyle(DewAgentKeyStyle(inset: compact ? Metrics.dewAgentKeyGlyphInset : Metrics.dewAgentKeyWordsInset))
      } else {
        Button { app.commandSystem?.env.run(.toggleAssistant) } label: {
          symbol.foregroundColor(tint)
        }
        .buttonStyle(TopBarButtonStyle())
        .hintAnchor(.dewAgentButton)
      }
    }
    // On its key the words already say "Ask Dew": the tooltip invites a question instead (2026-11-29).
    .dewToolTip(raised ? [DewToolTip("Questions? Just ask Dew", shortcut: app.keycaps(.toggleAssistant))]
                : [DewToolTip("Ask Dew", shortcut: app.keycaps(.toggleAssistant)), DewToolTip("Reword page/selection")])
    .accessibilityLabel("Ask Dew")
    .accessibilityIdentifier("topbar.dewAgent")
    .e2eFrame("topbar.dewAgent")
    .uiAnchor("topbar.dewAgent")
  }
}

private struct DewAgentButtonCompactKey: EnvironmentKey { static let defaultValue = false }

/// Ask Dew's key's width in the sidebar's row (`DewAgentKeyStyle`): its words or its glyph and the key's insets, worked
/// out, not measured (the side card's one row decides its fold from them, `SidebarRowFold`).
@MainActor enum DewAgentKeyWidth {
  static let words = ceil(("Ask Dew" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width)
    + 2 * Metrics.dewAgentKeyWordsInset
  static let glyph = Metrics.dewAgentKeyGlyphSize + 2 * Metrics.dewAgentKeyGlyphInset
}

extension EnvironmentValues {
  /// Ask Dew's key shows its glyph, not its words (`ButtonFold.compactDewAgent`).
  var dewAgentButtonCompact: Bool {
    get { self[DewAgentButtonCompactKey.self] }
    set { self[DewAgentButtonCompactKey.self] = newValue }
  }
}

/// Ask Dew's key in the sidebar's row: the page rows' raised key (recipe 3: the emboss plus `KeyEdge`'s
/// bottom), glass at the frame's level (design rule G13: a control doesn't step up), its light full white in light (design rule G14: a neutral
/// face), `Metrics.dewAgentKeyHeight` tall at radius 8, centred in the row's 28. Hovered, a light wash over it (Dew Agent's
/// suggestion chips'); pressed, flat, the emboss and the key's side gone, springing back as a page row does. No 1.2×
/// hover of the top bar's glyphs: a word grows past its key. Tips ring the key itself (`.hintAnchor` on it).
// A raised key on a button, not only a selected row (design rule G14): picked for Ask Dew from
// real-app captures beside the keycap and the plain words.
private struct DewAgentKeyStyle: ButtonStyle {
  let inset: CGFloat

  func makeBody(configuration: Configuration) -> some View {
    DewAgentKey(configuration: configuration, inset: inset)
  }

  private struct DewAgentKey: View {
    let configuration: Configuration
    let inset: CGFloat
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
      let pressed = configuration.isPressed
      let dark = colorScheme == .dark
      let radius = Metrics.dewAgentKeyCornerRadius
      let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
      configuration.label
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, inset)
        .frame(height: Metrics.dewAgentKeyHeight)
        .background {
          EmbossedCardBackground(cornerRadius: radius, stepsUp: false, embossed: !pressed, raisedKey: true, peak: dark ? nil : 1)
            .overlay(shape.fill(Color.primary.opacity(hovering && !pressed ? (dark ? 0.08 : 0.05) : 0)))
            .allowsHitTesting(false)
        }
        .contentShape(shape)
        .hintAnchor(.dewAgentButton)
        .frame(height: Metrics.topBarButtonHeight)
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : StandardButtonStyle.disabledOpacity)
        // Pointer action: none — the hover look
        .onHover { hovering = $0 }
        .animationWrapper(.easeInOut(duration: 0.1), value: hovering)
        .animationWrapper(pressed ? .easeOut(duration: 0.06) : .spring(response: 0.22, dampingFraction: 0.82), value: pressed)
        .dewButtonPointer(enabled: isEnabled)
    }
  }
}

/// The page's row and the right-hand buttons after it (`TopBarView`): the buttons get what the row leaves at its least
/// (`MainRowMinimum`), never less than all of them folded into their "…", so they're never pushed off the window; the
/// row takes the rest, cut off when it's less than its least (as main had it). Decided as the bar is laid out: the
/// least is the row's own (`TopBarMainSegment`), so what the pill shows never re-runs the bar.
struct TopBarRowLayout: Layout {
  /// The bar's height (both rows are laid out that tall), so asking measures nothing; the width proposed, or the two
  /// side by side when none is.
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    CGSize(width: proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width }, height: Metrics.topBarHeight)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard subviews.count == 2 else {
      var x = bounds.minX
      for view in subviews {
        let size = view.sizeThatFits(ProposedViewSize(width: nil, height: bounds.height))
        view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(size))
        x += size.width
      }
      return
    }
    let row = subviews[0], buttons = subviews[1]
    // Measured once: offered less than all of them folded, the buttons still take that much, their least
    // (`FirstFittingWidth`).
    let room = max(0, bounds.width - row[MainRowMinimum.self])
    let width = min(bounds.width, buttons.sizeThatFits(ProposedViewSize(width: room, height: bounds.height)).width)
    buttons.place(at: CGPoint(x: bounds.maxX - width, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
    row.place(at: bounds.origin, proposal: ProposedViewSize(width: max(0, bounds.width - width), height: bounds.height))
  }
}

/// The page's row's least width beside the right-hand buttons (`TopBarRowLayout`): 0 without them (split screen).
struct MainRowMinimum: LayoutValueKey {
  static let defaultValue: CGFloat = 0
}

/// One view sized to the first of `widths` that fits the width it's offered (the last when none does, the first when it's
/// asked for its own), as `ViewThatFits` sizes itself from its variants' ideal widths; as tall as a bar's button.
/// `TopBarRightButtons` shows the variant of that width in it.
struct FirstFittingWidth: Layout {
  let widths: [CGFloat]

  /// The first of `widths` no wider than `room` (a hair over still fits: the room handed back is that width), else the
  /// last; the first when no width is offered.
  static func pick(_ widths: [CGFloat], room: CGFloat?) -> Int {
    guard let room else { return 0 }
    return widths.firstIndex { $0 <= room + 0.01 } ?? max(0, widths.count - 1)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    CGSize(width: widths.isEmpty ? 0 : widths[Self.pick(widths, room: proposal.width)], height: Metrics.topBarButtonHeight)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
  }
}

/// Back/forward + title pill (`TopBar.swift`), for the main page. The right cluster follows it in `TopBarView`.
struct TopBarMainSegment: View {
  let tab: BrowserTab?
  /// With the right-hand buttons after it: its edges beside the pill, whose least width it adds
  /// (`TitleBarPill.minimumWidth`), for `TopBarRowLayout`. Nil without them.
  var minimumExtra: CGFloat?
  @Environment(AppState.self) private var app

  var body: some View {
    Group {
      if let tab {
        TopBarNavigation(tab: tab, side: false)
      } else {
        Spacer()
      }
    }
    .frame(height: Metrics.topBarRowHeight)
    // Read here, not in `TopBarView`: what the pill shows (back / forward, a video, the passwords key…) re-runs this row
    // alone (as 28458834c kept the title gap to the pill).
    .layoutValue(key: MainRowMinimum.self, value: minimumExtra.flatMap { extra in
      tab.map { extra + TitleBarPill.minimumWidth(tab: $0, side: false, app: app) }
    } ?? 0)
  }
}

/// Right cluster (`TopBar.swift`): focus mode, Dew Agent, downloads, the side page's button, in the person's order with their
/// own buttons among them ("Your buttons", `Preferences.buttonLayout`), and any built-in moved here from the title bar.
/// At the end of the main row, or of the side card's row while the right panel is open (`TopBarView`). A gap sets
/// downloads and the side page's button off from what's before them, as the fixed cluster had it. When the row is short
/// of room the last-placed fold into a "…" at the end (`ButtonFold`, chosen as the row is laid out: `TopBarView` gives
/// the cluster what the page's row leaves). A right-click offers "Customize Buttons"; while customizing (`ButtonEditing`)
/// it's laid out as at rest, and a drop zone even when empty.
struct TopBarRightButtons: View {
  /// Beside the side page with a right sidebar's buttons after them (`SideRowFold`): the ones that show, decided with
  /// the sidebar's row, whose "…" lists the rest; nil: they fold on their own, into their own "…".
  var rowFold: SideRowFold? = nil
  @Environment(\.toolbarInk) private var ink
  @Environment(AppState.self) private var app

  /// Between the cluster's groups, and before its "…".
  static let groupSpacing: CGFloat = 8
  /// The line between downloads and what follows it in its group.
  static let dividerWidth: CGFloat = 1

  var body: some View {
    let editing = app.buttonEditing.isEditing
    let items = BarButtons.shown(.topBar, app: app)
    // The first that fits, the most buttons first (`ButtonFold`): picked from the room the cluster is given, as
    // `ViewThatFits` picks (the first whose width fits, else the last), but here, as the title pill picks its own.
    // `ViewThatFits` kept every variant it didn't show alive and unplaced (at ±2^44 pt), and one it switched to in an
    // animated update (the layout changing as the window widened) slid in from there for seconds: the buttons stayed
    // off the window, "…" and all, until something drew them again (the pixel census, 24 Nov: after a narrow window
    // went back to 1200 pt, until light or dark changed). Picked here, the variant is a new view (its `id`), at its
    // place at once, and the one it replaces goes at once (`.identity`); one that stays (a download starting) glides.
    // Beside the side page with a right sidebar's buttons after them (`shown`), the one fold decided with them, nothing in
    // its own "…": the same view as all of them out, so coming to it or leaving it glides.
    let variants = rowFold.map { [ButtonFold(shown: $0.split(app).cluster, folded: [])] } ?? ButtonFold.variants(items)
    let widths = variants.map(Self.width)
    FirstFittingWidth(widths: widths) {
      GeometryReader { proxy in
        let fold = variants[FirstFittingWidth.pick(widths, room: proxy.size.width)]
        cluster(fold)
          .id(fold.id)
          .transition(.identity)
          .frame(width: proxy.size.width, height: proxy.size.height)
      }
    }
    // Empty while customizing, still somewhere to drop (a button wide); the outline inside the buttons' own frame.
    .frame(minWidth: editing && items.isEmpty ? 44 : nil, minHeight: editing && items.isEmpty ? Metrics.topBarButtonHeight : nil)
    .overlay {
      if editing { ButtonEditing.outline }
    }
    .background {
      if editing { ButtonEditingProbe { app.buttonEditing.setBarProbe($0, present: $1, for: .topBar) } }
    }
    .e2eFrame("topbar.buttons")
    // Pointer action: button-right-click
    .contextMenu { Button("Customize Buttons") { app.customizeButtons() } }
  }

  /// `cluster(fold)`'s width as its layout gives it: a button (`TopBarButtonStyle`, the "…" too) or a space each, the
  /// line after downloads, and the spacing between the groups and before the "…".
  static func width(_ fold: ButtonFold) -> CGFloat {
    let groups = BarButtons.groups(fold.shown)
    var width: CGFloat = 0
    for group in groups {
      for (index, item) in group.enumerated() {
        width += item.isSpace ? ButtonSpaceSlot.barWidth : Metrics.topBarButtonMaxWidth
        if item == .builtIn(.downloads), index < group.count - 1 { width += dividerWidth }
      }
    }
    let dots = fold.folded.isEmpty ? 0 : 1
    if dots == 1 { width += Metrics.topBarButtonMaxWidth }
    return width + CGFloat(max(0, groups.count + dots - 1)) * groupSpacing
  }

  /// The cluster with `fold`'s buttons out and the rest in its "…".
  private func cluster(_ fold: ButtonFold) -> some View {
    HStack(spacing: Self.groupSpacing) {
      ForEach(Array(BarButtons.groups(fold.shown).enumerated()), id: \.offset) { _, group in
        HStack(spacing: 0) {
          ForEach(Array(group.enumerated()), id: \.element) { index, item in
            home(item)
              .editableButton(item, in: .topBar, app: app, id: "topBar.\(item.id)")
            if item == .builtIn(.downloads), index < group.count - 1 {
              Divider().frame(width: Self.dividerWidth).padding(.vertical, 5).opacity(0.5)
            }
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      if !fold.folded.isEmpty { TopBarOverflowButton(folded: fold.folded) }
    }
  }

  /// A button as the top bar draws it: its own built-ins as they always were, anything else as `TopBarItemButton`.
  @ViewBuilder private func home(_ item: ButtonLayout.Item) -> some View {
    switch item {
    case .builtIn(.focusMode):
      Button {
        // Animated like the command's (`setFocusMode`): with the sidebar already hidden nothing else animates it.
        let toast = withFocusModeToggle { app.focus.toggleFocusMode() }
        if app.focus.focusMode { app.actions.hints.signal(.focusModeEntered) }
        // The toast on the next turn, out of the slide's first frame (`AppState.showToastSoon`).
        DispatchQueue.main.async { MainActor.assumeIsolated { app.toasts.post(toast) } }
      } label: {
        // Its ink changes with the band it's on as split screen opens and its symbol as focus mode turns on, inside
        // the shell's slide: drawn by Core Animation (`LayerSymbol`), not redrawn on every frame of it.
        LayerSymbol(name: app.focus.focusMode ? "target" : "circle.circle", color: ink?.icon ?? Color.secondary,
                    font: .system(size: Metrics.topBarSymbolSize))
      }
      .accessibilityLabel(app.focus.focusMode ? "Leave focus mode" : "Enter focus mode")
      .buttonStyle(TopBarButtonStyle())
      .dewToolTip([DewToolTip("\(app.focus.focusMode ? "Leave" : "Enter") focus mode", shortcut: app.focus.focusMode ? app.keycaps(Shortcut(.escape, .command)) : app.keycaps(.focusMode))])
      .accessibilityIdentifier("topbar.focusMode")
      .e2eFrame("topbar.focusMode")
      .hintAnchor(.focusModeButton)
    case .builtIn(.dewAgent):
      TopBarDewAgentButton()
    case .builtIn(.downloads):
      DownloadsGlyph()
        .e2eFrame("topbar.downloads")
    case .builtIn(.splitScreen):
      Button { app.toggleSplitScreen() } label: {
        Image(systemName: "sidebar.right")
      }
      .buttonStyle(TopBarButtonStyle())
      .disabled(app.currentWorkspace == nil)
      .dewToolTip([DewToolTip("\(app.rightPanel.showing ? "Close" : "Open") side page", shortcut: app.keycaps(.toggleRightPanel))])
      .accessibilityIdentifier("topbar.splitScreen")
      .uiAnchor("topbar.splitScreen")
    default:
      TopBarItemButton(item: item)
    }
  }
}

/// The right-hand buttons' "…" (`TopBarRightButtons`): the ones the row has no room for, as a list, like Chrome's. Whether
/// its list is open is its own: the "…" goes with its fold (a new one comes with the next), and a popover closed with its
/// anchor doesn't say so (`DewPopover`), so the next "…" would open its list unasked.
private struct TopBarOverflowButton: View {
  let folded: [ButtonLayout.Item]
  @Environment(AppState.self) private var app
  @State private var showingOverflow = false

  var body: some View {
    Button { showingOverflow.toggle() } label: { Image(systemName: "ellipsis") }
      .buttonStyle(TopBarButtonStyle())
      .dewToolTip([DewToolTip("More buttons")])
      .accessibilityLabel("More buttons")
      .accessibilityIdentifier("topbar.overflow.topBar")
      .e2eFrame("topbar.overflow.topBar")
      // Folded into the "…", a built-in's guide anchor is on the "…".
      .uiAnchors(ButtonLayout.anchorIDs(folded))
      .dewPopover(isPresented: $showingOverflow, arrowEdge: .bottom) {
        ButtonOverflowList(app: app, items: folded, place: .topBar) { showingOverflow = false }
          .inWindowAppearance()
      }
  }
}

/// One page's navigation: back / forward and its title pill. The main row has it for the main page; in split screen the
/// side card's row has it for the side page.
struct TopBarNavigation: View {
  let tab: BrowserTab
  /// The side page's row.
  let side: Bool
  /// The workspace breadcrumb in the pill (the main row's only).
  var showsWorkspace = true
  /// The project button as the side card's row decides it (`TitleBarPill.project`).
  var project: ProjectFold? = nil

  /// Back / forward are in the pill, at its left (as in the mini-window).
  var body: some View {
    TitleBarPill(tab: tab, side: side, showsWorkspace: showsWorkspace, project: project)
      .animationWrapper(.interactiveSpring(), value: tab.liveState.canGoBack)
  }
}

/// Back / forward (only when available; "back" also returns to the opener of a page opened from another page),
/// click navigates, holding 0.5 s opens the history menu (`RecentTabHistoryMenu`).
struct BackForwardButtons: View {
  let tab: BrowserTab
  /// The side page's (tooltips and shortcuts "in side").
  let side: Bool
  /// A mini-window's pill (its own identifiers).
  var miniWindow = false
  @Environment(AppState.self) private var app
  @State private var hoverBack = false
  @State private var hoverForward = false
  @State private var pressBack = false
  @State private var pressForward = false

  var body: some View {
    let canBack = app.runtime.canGoBack(tab)
    let canForward = tab.liveState.canGoForward
    if canBack || canForward {
      HStack(spacing: 0) {
        if canBack {
          Image(systemName: "chevron.left")
            .modifier(TopBarGlyph(hovering: hoverBack, pressed: pressBack))
            .overlay(surface(forward: false))
            .dewToolTip([DewToolTip(side ? "Go back in side" : "Go back", shortcut: side ? app.keycaps(.goBackInSideView) : app.keycaps(.goBack))],
                        externalHover: hoverBack)
            .transition(.scale.combined(with: .opacity))
            .accessibilityIdentifier(identifier("back"))
            .e2eFrame(identifier("back"))
        }
        if canForward {
          Image(systemName: "chevron.left")
            .rotationEffect(.degrees(180))
            .modifier(TopBarGlyph(hovering: hoverForward, pressed: pressForward))
            .overlay(surface(forward: true))
            .dewToolTip([DewToolTip(side ? "Go forward in side" : "Go forward", shortcut: side ? app.keycaps(.goForwardInSideView) : app.keycaps(.goForward))],
                        externalHover: hoverForward)
            .transition(.scale.combined(with: .opacity))
            .accessibilityIdentifier(identifier("forward"))
            .e2eFrame(identifier("forward"))
        }
      }
      .frame(height: 30)
    }
  }

  /// Its clicks, its hold (the history menu), its hover, the pointing hand and its press (in the
  /// main window and the mini-windows). Over the glyph, outside its scaling.
  private func surface(forward: Bool) -> TopBarHistoryButtonSurface {
    let pressed = forward ? $pressForward : $pressBack
    let hovered = forward ? $hoverForward : $hoverBack
    return TopBarHistoryButtonSurface(onHover: { hovered.wrappedValue = $0 },
                                      onClick: { if forward { app.runtime.goForward(tab) } else { app.runtime.goBack(tab) } },
                                      onLongPress: { view, event in HistoryMenu.show(tab: tab, forward: forward, app: app, in: view, event: event) },
                                      pointer: true, onPress: { pressed.wrappedValue = $0 })
  }

  private func identifier(_ button: String) -> String {
    miniWindow ? "miniWindow.\(button)" : side ? "topbar.side.\(button)" : "topbar.\(button)"
  }
}

/// The TopBarButtonStyle look for glyphs whose clicks are handled by an AppKit overlay.
struct TopBarGlyph: ViewModifier {
  @Environment(\.toolbarInk) private var ink
  let hovering: Bool
  /// Held down: it shrinks under the pointer, springing back when let go.
  var pressed = false
  func body(content: Content) -> some View {
    content
      .font(.system(size: Metrics.topBarSymbolSize))
      .frame(maxWidth: Metrics.topBarButtonMaxWidth, maxHeight: Metrics.topBarButtonHeight)
      .frame(minWidth: 28)
      .foregroundColor(ink?.icon ?? .secondary)
      .scaleEffect(pressed ? 0.9 : hovering ? 1.2 : 1)
      .animationWrapper(.interactiveSpring(), value: hovering)
      .animationWrapper(pressed ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3), value: pressed)
      .contentShape(Rectangle())
  }
}

/// Title bar pill (`TitleBar.swift`): 30 pt, drawn straight on the card's band in its appearance — no fill, no outline
/// (2026-09-29); left: back / forward
/// (in the pill, as in the mini-window); centre: [workspace
/// breadcrumb when the sidebar floats] + favicon + title (or URL mode); icon buttons
/// (24 pt, body bold, secondary@50 % → accent@80 %): reload/stop (hover only), PiP (video), copy link; focus
/// indicator; click → command bar "edit link". An incognito page's pill has the "Incognito" tag at its far left, in the
/// summarize button's place (the mockup's "In the top bar", moved off the title; 3A: no summarize
/// button there, Dew Agent being off in incognito).
struct TitleBarPill: View {
  @Environment(\.toolbarInk) private var ink
  let tab: BrowserTab
  /// The side page's pill (side accent, tooltips and shortcuts "in side").
  let side: Bool
  /// The workspace breadcrumb while the sidebar floats (the main row's only: split screen shows one workspace).
  var showsWorkspace = true
  /// A mini-window's pill (`MiniWindowHeaderView`): the workspace breadcrumb always (`showsWorkspace`), no focus
  /// indicator, summary or translator (they act on the main window).
  var miniWindow = false
  /// The title is struck through (the mini-window's Done hovered).
  var strikethrough = false
  /// How a local page's project button shows when something outside decides it (the side page's pill beside a right
  /// sidebar's buttons, `SidebarRowFold`: folded, it's in the row's "…"); nil: whole, or as the main row's pill picks.
  var project: ProjectFold? = nil
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var hoveringButtons = false
  /// Back / forward's width at the pill's left (the title keeps clear of them).
  @State private var navigationWidth: CGFloat = 0
  @State private var hoveringTitle: HoverZone?
  /// The title held down: it presses in.
  @State private var pressingTitle = false
  @State private var showingSitePreferences = false
  /// The pill's and its title's leading edges (window points), for the empty part of the row (`publishTitleGap`). Not
  /// `@State`: the body never reads them, and a state write on every frame the pill moves (a sidebar slide, focus mode,
  /// split screen) made SwiftUI run the pill's body again each frame.
  @State private var edges = TitleEdges()

  final class TitleEdges {
    var pillMinX: CGFloat?
    var titleMinX: CGFloat?
    /// The title's frame (window, top-left), the side page's only: its row comes off it when the address is dragged.
    var title: CGRect?
  }

  enum HoverZone { case left, center, right }
  private let iconWidth: CGFloat = 24

  @State private var showingOverflow = false
  /// The project's card, opened from the "…" while the project button is in it.
  @State private var showingProjectCard = false

  /// The right-hand buttons ("Your buttons", `Preferences.buttonLayout`): the title bar's in the person's order, with
  /// `fold`'s out (the rest in a "…" at the end). Reload only while the pill or its title is hovered (never while customizing: its chip is in the
  /// editor's Shown when needed), and the ones that only show when they apply (Picture in Picture, passwords, translate)
  /// just before Copy link, or last without it. The person's own buttons and the top bar's built-ins moved here are on
  /// the main row's pill only: a command acts on the main window's page, not the side page's or a mini-window's. So are
  /// the workspace's pinned extensions, right before Copy link (after the ones that come and go, so those never move
  /// them), or last without it.
  /// `project`: how the project button shows (`ProjectFold`): folded, it's out of the row, in the "…" (the main row's) or
  /// the row's beside the side page.
  private func rightButtons(_ fold: ButtonFold?, project: ProjectFold, hovered: Bool? = nil) -> [PillButton] {
    var situational = Self.situational(tab: tab, miniWindow: miniWindow, app: app)
      .filter { $0 != .project || project != .folded }.map(PillButton.builtIn)
    let shown = fold.map { Set($0.shown) }
    var b: [PillButton] = []
    for item in app.preferences.buttonLayout.titleBar where shown?.contains(item) != false || item == .builtIn(.reload) {
      switch item {
      case .builtIn(.reload): if hovered ?? (hoveringButtons || hoveringTitle != nil), !isEditing { b.append(.builtIn(.reload)) }
      case .builtIn(.copyLink):
        b += situational
        situational = []
        if extensionPlaces > 0 { b.append(.extensions) }
        b.append(.builtIn(.copyLink))
      case .builtIn(.backForward): break
      case .builtIn(let other): if showsOwnButtons, BarButtons.applies(other, app: app) { b.append(.other(other)) }
      case .command(let id): if showsOwnButtons, BarButtons.runs(id, app: app) { b.append(.command(id)) }
      case .space(let n): if showsOwnButtons { b.append(.space(n)) }
      case .unknown: break
      }
    }
    let extensions: [PillButton] = extensionPlaces > 0 && !b.contains(.extensions) ? [.extensions] : []
    // A pill that doesn't fold its own buttons has a "…" for its project alone, when it decides that itself (`project`
    // nil: not the side card's row, whose "…" it is in then).
    let more = fold.map { !$0.folded.isEmpty || project == .folded } ?? (project == .folded && self.project == nil)
    return Self.spacedOut(b + situational + extensions) + (more ? [.overflow] : [])
  }

  /// Spaces only between two buttons (reload, hidden while the pointer is away, can leave one first).
  private static func spacedOut(_ buttons: [PillButton]) -> [PillButton] {
    var out: [PillButton] = []
    for button in buttons {
      if button.isSpace, out.last?.isSpace ?? true { continue }
      out.append(button)
    }
    while out.last?.isSpace == true { out.removeLast() }
    return out
  }

  /// The icons the workspace's pinned extensions take in the main row's pill (`ExtensionPillLayout`); 0 elsewhere.
  private var extensionPlaces: Int { showsOwnButtons ? Self.extensionPlaceCount(app) : 0 }

  static func extensionPlaceCount(_ app: AppState) -> Int {
    guard let extensions = app.extensions, let ws = app.currentWorkspace else { return 0 }
    return extensions.pillLayout(in: ws.id).places
  }

  /// The main row's pill: the person's own buttons, and the editor's (`ButtonEditing`).
  private var showsOwnButtons: Bool { !side && !miniWindow }

  /// The bars are being customized, and this is the main row's pill.
  private var isEditing: Bool { showsOwnButtons && app.buttonEditing.isEditing }

  /// Picture in Picture, passwords, translate and the local page's project, while they apply.
  private static func situational(tab: BrowserTab, miniWindow: Bool, app: AppState) -> [TitleButton] {
    var b: [TitleButton] = []
    // A page served from this Mac: its project, first, next to the title.
    if !miniWindow, projectLabel(tab: tab, app: app) != nil { b.append(.project) }
    if tab.liveState.pageWidthFitFactor != nil { b.append(.widthFit) }
    if tab.liveState.hasVideo { b.append(.pip) }
    if app.passwords?.showsKeyButton(tabID: tab.id) == true { b.append(.passwords) }
    // `.translator`: while its popover shows, while Dew Agent rewords the page, or on a page in another language.
    if !miniWindow, AppExtras.topBar?.showsTranslator(on: tab, app: app) == true {
      b.append(.translator)
    }
    return b
  }

  /// The project button's label on a local page (`LocalProjectChip`), nil when it shows none.
  static func projectLabel(tab: BrowserTab, app: AppState) -> LocalProjectChip.Label? {
    app.localProjects.state(for: tab.url).flatMap { LocalProjectChip.label($0.state, run: app.localProjects.servers.run(for: $0.state)) }
  }

  /// A situational button's room: an icon's, or the project button's label (its mark alone at `.icon`).
  static func situationalWidth(_ button: TitleButton, tab: BrowserTab, app: AppState, iconWidth: CGFloat,
                               project: ProjectFold = .whole) -> CGFloat {
    guard button == .project, let label = projectLabel(tab: tab, app: app) else { return iconWidth }
    return LocalProjectChip.width(project == .icon ? label.iconOnly : label, errors: app.localProjects.errors.count(for: tab))
  }

  /// The project button's whole and icon-only widths on `tab`, nil without one (`SidebarRowFold.steps`).
  static func projectWidths(tab: BrowserTab, app: AppState) -> (whole: CGFloat, icon: CGFloat)? {
    guard let label = projectLabel(tab: tab, app: app) else { return nil }
    let errors = app.localProjects.errors.count(for: tab)
    return (LocalProjectChip.width(label, errors: errors), LocalProjectChip.width(label.iconOnly, errors: errors))
  }

  /// The title bar's buttons the main pill may fold, in the layout's order: copy link, the person's own while they run,
  /// the top bar's built-ins moved here while they apply. Not reload: it shows only while the pointer is on the title
  /// bar, taking its room from the title then, so nothing folds or comes back as the pointer comes and goes.
  static func foldable(_ app: AppState) -> [ButtonLayout.Item] {
    ButtonLayout.spacedOut(app.preferences.buttonLayout.titleBar.filter { item in
      switch item {
      case .builtIn(.copyLink): return true
      case .builtIn(.reload), .builtIn(.backForward): return false
      case .builtIn(let b): return BarButtons.applies(b, app: app)
      case .command(let id): return BarButtons.runs(id, app: app)
      case .space: return true
      case .unknown: return false
      }
    })
  }

  /// The pill's least width before the right-hand buttons beside it fold (`TopBarView`): its controls, the title at its
  /// least, the buttons that never fold, and the "…" its own fold into. From what it shows, never measured.
  static func minimumWidth(tab: BrowserTab, side: Bool, app: AppState) -> CGFloat {
    let iconWidth: CGFloat = 24
    // Back and forward hidden ("Your buttons") take no room.
    let navigation = !app.preferences.buttonLayout.contains(.backForward) ? 0
      : CGFloat((app.runtime.canGoBack(tab) ? 1 : 0) + (tab.liveState.canGoForward ? 1 : 0)) * Metrics.topBarButtonMaxWidth
    let left = CGFloat(1 + (showsFocusIndicator(tab: tab, side: side, miniWindow: false, app: app) ? 1 : 0)) * iconWidth
      + (app.runtime.isPrivate(tab) ? IncognitoTag.width + IncognitoTag.leading : 0) + navigation
    let crumb = app.layout.leftPanelFloatingEnabled && app.focus.focusModeCache != true && tab.workspace != nil
    // The project button at its least: in the "…" (the main row's own, or the row's beside the side page).
    let buttons = situational(tab: tab, miniWindow: false, app: app)
    let right = buttons.filter { $0 != .project }.reduce(0) { $0 + situationalWidth($1, tab: tab, app: app, iconWidth: iconWidth) }
      + (!foldable(app).isEmpty || (!side && buttons.contains(.project)) ? iconWidth : 0)
      + (side ? 0 : CGFloat(extensionPlaceCount(app)) * iconWidth)
    return left + 10 + ButtonFit.titleMinimum + (crumb ? ButtonFit.breadcrumbMinimum : 0) + right
  }

  enum TitleButton: Hashable { case reload, pip, passwords, translator, copyLink, widthFit, project }

  /// A built-in, one moved here from the top bar, one of the person's own, a space, the workspace's pinned extensions,
  /// or the "…" of the ones that folded.
  enum PillButton: Hashable {
    case builtIn(TitleButton)
    case other(ButtonLayout.BuiltIn)
    case command(CommandID)
    case space(Int)
    case extensions
    case overflow

    var isSpace: Bool {
      if case .space = self { return true }
      return false
    }

    /// Its place in the layout; nil for the ones that only show when they apply, and the "…".
    var item: ButtonLayout.Item? {
      switch self {
      case .builtIn(.reload): return .builtIn(.reload)
      case .builtIn(.copyLink): return .builtIn(.copyLink)
      case .builtIn: return nil
      case .other(let b): return .builtIn(b)
      case .command(let id): return .command(id)
      case .space(let n): return .space(n)
      case .extensions, .overflow: return nil
      }
    }
  }

  /// Opens the main row pill's "Settings for <site>" popover for the page whose id is the object (E2E runs only).
  static let showSiteSettings = Notification.Name("dew.titleBar.showSiteSettings")

  var body: some View {
    Group {
      if showsOwnButtons {
        // The first that fits, the most buttons first ("Your buttons", `ButtonFold`): picked from the room the pill is laid
        // out in, as `ViewThatFits` picks (the first whose ideal width fits, else the last), but here. `ViewThatFits`
        // keeps every variant it doesn't show alive and unplaced, and one it switched to while the shell animated (the
        // docked sidebar coming back as a small window widened) had its frames animated in from there, ±2^44 pt: the
        // title's click area 2^45 pt wide and the pill's views off the window for a moment. Picked here, the variant is a
        // new view (its `id`), at its place at once, and the one it replaces goes at once (`.identity`); the pill itself
        // still moves with the shell.
        // The widths worked out here, once per update of the pill: a resize step, which runs the reader again, only compares.
        // A local page's project button goes first: to its icon, then into the "…" (`ProjectFold.pillSteps`).
        let variants = ButtonFold.variants(Self.foldable(app))
        let hasProject = !miniWindow && Self.projectLabel(tab: tab, app: app) != nil
        let steps = ProjectFold.pillSteps(variants: variants.count, project: hasProject)
        let titleRoom = hasProject ? projectTitleRoom : ButtonFit.titleMinimum
        let widths = steps.map { step in
          idealWidth(variants[step.variant], project: step.project ?? .whole,
                     title: step.project == .whole || step.project == .icon ? titleRoom : ButtonFit.titleMinimum)
        }
        GeometryReader { proxy in
          let step = steps[widths.firstIndex { $0 <= proxy.size.width } ?? steps.count - 1]
          let fold = variants[step.variant]
          pill(fold, project: step.project ?? .whole)
            // Keyed on the buttons' fold alone: the project button's step changes in place (a new pill for it closed an open
            // project card or site popover and lost the hover as a resize crossed a step).
            .id(fold.id)
            .transition(.identity)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
        }
        // As `ViewThatFits` was: the pill's height, and its first variant's width when asked for its own.
        .frame(idealWidth: widths.first)
        .frame(height: 30)
      } else if project == nil, !miniWindow, Self.projectLabel(tab: tab, app: app) != nil {
        // The side page's pill deciding its own project button (the side card's row doesn't: a sidebar docked, or on the
        // left): to its icon, then into a "…" of its own, before its title has less than its least (as the main row's).
        let steps: [ProjectFold] = [.whole, .icon, .folded]
        let titleRoom = projectTitleRoom
        let widths = steps.map { p in
          leftControlsWidth + 10 + (p == .folded ? ButtonFit.titleMinimum : titleRoom) + (showsCrumb ? ButtonFit.breadcrumbMinimum : 0)
            + rightButtonsWidth(rightButtons(nil, project: p, hovered: false), project: p)
        }
        GeometryReader { proxy in
          let step = steps[widths.firstIndex { $0 <= proxy.size.width } ?? steps.count - 1]
          pill(nil, project: step)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
        }
        .frame(idealWidth: widths.first)
        .frame(height: 30)
      } else {
        pill(nil, project: project ?? .whole)
      }
    }
    .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minX }) { edges.pillMinX = $0; publishTitleGap() }
    .modifier(MiniWindowPillHover(on: miniWindow, hovering: hoveringTitle == .center, pressing: pressingTitle))
    // Pointer action: none — the hover look
    .modifier(PillHover(appKit: miniWindow, pointer: false) { hoveringButtons = $0 })
    .dewToolTip([DewToolTip(side ? "Replace current page in side" : "Replace current page", icon: "magnifyingglass",
                            shortcut: app.keycaps(side ? .editSidePageLink : .editMainPageLink))],
                externalHover: miniWindow ? hoveringButtons : nil,
                // On the title, which a click opens to replace the page; not on the pill's 5 pt edges, which only light it
                // (crossing one on the way to a button flashed it).
                showWhen: hoveringTitle == .center)
    .animationWrapper(app.preferences.showURLInTitleBar ? .slowSmooth : .fastSnap, value: hoveringTitle)
    // Reload comes and goes on the same curve. The title's hover is its AppKit handle's (`PageAddressHandle`) and the
    // pill's is SwiftUI's, so the two change in separate updates: keyed on the title's alone, reload came in one step
    // whenever the pill's hover landed first.
    .animationWrapper(app.preferences.showURLInTitleBar ? .slowSmooth : .fastSnap, value: hoveringButtons)
    // Pointer action: top-bar-menu
    .contextMenu {
      Button("Copy link" + (side ? " (side)" : "")) { copyLink() }
      Button("Edit link" + (side ? " (side)" : "")) { app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id))) }
      Divider()
      Button("Settings for \(tab.url?.host() ?? "this website")") { showingSitePreferences = true }
        .disabled(tab.url?.host() == nil || app.commandSystem?.sitePreferences == nil)
      Divider()
      Menu("Preferences") {
        Toggle("Always show top bar", isOn: Binding(get: { !app.preferences.enableAutoHideTopBar }, set: {
          app.preferences.enableAutoHideTopBar = !$0
          app.layout.autoHideTopBar = !$0
        }))
        Toggle("Show website address", isOn: Binding(get: { app.preferences.showURLInTitleBar }, set: { app.preferences.showURLInTitleBar = $0 }))
      }
      if showsOwnButtons {
        Divider()
        Button("Customize Buttons") { app.customizeButtons() }
      }
    }
    // Pointed at the whole top bar, opened from its menu: its buttons' clicks go through.
    .dewPopover(isPresented: $showingSitePreferences, arrowEdge: .bottom, anchorClickPassesThrough: true) {
      if let host = tab.url?.host(), let commands = app.commandSystem {
        commands.sitePreferencesPopover(host: host, isSideTab: side, privateProfile: app.privateProfile(of: tab),
                                        pageProfile: app.pageProfile(of: tab), pageURL: tab.url, tabID: tab.id)
          // In the window's light or dark, not the page band's.
          .inWindowAppearance()
          .environment(palette)
          .accessibilityIdentifier("topbar.sitePreferences")
          .e2eFrame("topbar.sitePreferences")
      }
    }
    // "Settings for <site>" without its menu, for E2E runs only: the main row's pill of the page the notification names.
    .onReceive(NotificationCenter.default.publisher(for: Self.showSiteSettings)) { note in
      if UIAnchors.underE2E, showsOwnButtons, note.object as? UUID == tab.id { showingSitePreferences = true }
    }
    .onChange(of: tab.url?.host()) { showingSitePreferences = false }
    .onChange(of: tab.id) { showingSitePreferences = false }
    // Where drops land in the title bar, and while customizing, its outline (the main row's pill).
    .background {
      if isEditing { ButtonEditingProbe { app.buttonEditing.setBarProbe($0, present: $1, for: .titleBar) } }
    }
    .overlay {
      if isEditing { ButtonEditing.outline }
    }
    // The pill is a group of its own: set on a container that isn't an element, SwiftUI gives the id to every element
    // inside it over its own, and the pinned extensions (here since 2026-11-26), Copy link and the rest lost theirs.
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("topbar.titleBar")
    .e2eFrame(miniWindow ? "miniWindow.titleBar.\(tab.id.uuidString)" : side ? "topbar.side.titleBar" : "topbar.titleBar")
  }

  /// A coding agent's run thread with the composer's header: its header already says its title, so
  /// the bar doesn't say it again.
  private var titleInThreadHeader: Bool {
    guard tab.dewPage == .agentThread,
          let thread = app.library.agentThread(tab: tab.id), thread.kind == .outside else { return false }
    return AppExtras.topBar?.threadHasRun(thread.id) == true
  }

  /// "…" at the title's 13 pt medium: a breadcrumb's name at its least.
  static let ellipsisWidth = ceil(("…" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width)

  /// The title's least room while its project button is whole or its icon (`ProjectFold`): its favicon and its own words
  /// (measured once per title), at most `ButtonFit.titleMinimum`'s. A short title leaves the button out where a long one
  /// takes its room (the title first, "any appropriate minimum").
  private var projectTitleRoom: CGFloat {
    let words = app.preferences.showURLInTitleBar ? TitleWordsWidth.of(tab.url?.host() ?? "") : TitleWordsWidth.of(tab.drawnTitle ?? "")
    return 16 + 4 + min(words, ButtonFit.titleMinimum - 20)
  }

  /// With the sidebar hidden by choice, the workspace leads the title (`pill`).
  private var showsCrumb: Bool {
    showsWorkspace && (miniWindow || (app.layout.leftPanelFloatingEnabled && app.focus.focusModeCache != true)) && tab.workspace != nil
  }

  /// The right-hand buttons' room in `pill`: a space slot or an icon each.
  private func rightButtonsWidth(_ buttons: [PillButton], project: ProjectFold) -> CGFloat {
    buttons.reduce(0) { total, button in
      if button.isSpace { return total + ButtonSpaceSlot.pillWidth }
      if button == .extensions { return total + CGFloat(extensionPlaces) * iconWidth }
      if case .builtIn(let b) = button { return total + Self.situationalWidth(b, tab: tab, app: app, iconWidth: iconWidth, project: project) }
      return total + iconWidth
    }
  }

  /// `pill(fold)`'s ideal width, as its layout gives it: the left controls' room, the title at its ideal and the right
  /// buttons' room (the row's two `Spacer`s at their least), with the row's 5 pt spacing. Without reload, which shows
  /// only while the pill is hovered: hovering never folds the pill's buttons again, and reload takes the title's room
  /// (`ButtonFit`). Counted, a pill near a fold point swapped its variant under the pointer, which lost the hover.
  /// `title`: the title's least (`ButtonFit.titleMinimum`; its own while the project button is out, `projectTitleRoom`).
  private func idealWidth(_ fold: ButtonFold, project: ProjectFold, title: CGFloat = ButtonFit.titleMinimum) -> CGFloat {
    leftControlsWidth + 10 + title + (showsCrumb ? ButtonFit.breadcrumbMinimum : 0)
      + rightButtonsWidth(rightButtons(fold, project: project, hovered: false), project: project)
  }

  /// The pill with `fold`'s buttons out (all of the layout's, for a pill that doesn't fold), the project button as
  /// `project` says.
  private func pill(_ fold: ButtonFold?, project: ProjectFold) -> some View {
    let rightButtons = rightButtons(fold, project: project)
    let crumb = showsCrumb
    return ZStack {
      HStack(spacing: 5) {
        // As wide as the left side's controls, so the title stays clear of them (centred while there is room).
        Spacer(minLength: leftControlsWidth)
        HStack(spacing: 0) {
          // With the sidebar hidden by choice, the workspace leads the title. Not because focus mode floated a docked
          // sidebar (`focusModeCache`): the title stays as it was before focus mode, with no name sliding in as the bar
          // goes or comes back (2026-11-11).
          // It stays in the row, at no width while it doesn't show, so hiding or showing the sidebar grows or shrinks
          // it on the slide's curve and the favicon and title are pushed along. Faded in or out where it ends up, the
          // title slid under its "/". Its own width while it shrinks to nothing (`fixedSize`), so its name isn't cut to
          // "…" on the way.
          if showsWorkspace, let ws = tab.workspace {
            Button { withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true } } label: {
              HStack(spacing: 4) {
                // Glyphs in a 20 pt box, images 16 pt with r4.
                WorkspaceIconOrGlyph(workspace: ws, glyphSize: 13 * 4 / 3) {
                  SidebarIconView(icon: ws.workspaceIcon, font: .body.weight(.medium), size: ws.workspaceIcon.isIconLike ? 20 : 16,
                                  imageCornerRadius: 4)
                }
                // Short of room its name goes to "…" and no further, the slash whole: the title has the room first (its
                // `.layoutPriority(1)`), and squeezed past its least the breadcrumb drew a stroke ("☆ |").
                Text(ws.title ?? "").font(.system(.body).weight(.medium)).lineLimit(1)
                  .frame(minWidth: crumb ? Self.ellipsisWidth : nil)
                Text("/").font(.system(size: 15, weight: .medium)).fixedSize().padding(.horizontal, 1)
              }
              .foregroundColor(.primary.opacity(ink?.textOpacity(hoveringTitle != nil ? 0.7 : 0.5) ?? (hoveringTitle != nil ? 0.7 : 0.5)))
            }
            .buttonStyle(PressShrinkButtonStyle(scale: 0.95))
            .dewPointerStyle(.link)
            .frame(height: 30)
            .fixedSize(horizontal: !crumb, vertical: false)
            .frame(width: crumb ? nil : 0, alignment: .leading)
            .clipped()
            .opacity(crumb ? 1 : 0)
            .allowsHitTesting(crumb)
            .accessibilityHidden(!crumb)
            // The 5 pt before the favicon, a part of its own: as the row's spacing it was, it's taken off before the crumb
            // and the title share a short row (inside the crumb, the crumb got 5 pt less of it).
            Color.clear.frame(width: crumb ? 5 : 0, height: 0)
          }
          HStack(spacing: 4) {
            if !titleInThreadHeader {
              TabFaviconView(tab: tab, lit: true)
                .saturation(strikethrough ? 0.2 : 1)
                .animationWrapper(.easeInOut(duration: 0.2).delay(strikethrough ? 0.2 : 0), value: strikethrough)
              if !app.preferences.showURLInTitleBar, let title = tab.drawnTitle {
                // A thread's chat: "Dew Agent · " as quiet as the workspace's breadcrumb, its words read
                // first.
                let agentName = tab.dewPage == .agentThread ? app.library.agentThread(tab: tab.id)?.agentName : nil
                threadTitleText(title, agentName: agentName,
                                prefixColor: .primary.opacity(ink?.textOpacity(0.5) ?? 0.5))
                  .lineLimit(1)
                  .font(.system(.body).weight(.medium))
                  .foregroundColor(.primary.opacity(ink?.textOpacity(hoveringTitle != nil ? 1 : 0.8) ?? (hoveringTitle != nil ? 1 : 0.8)))
                  .contentAnimatedStrikethrough(strikethrough, color: Color.primary.opacity(0.7))
                  .e2eFrame("\(miniWindow ? "miniWindow" : "topbar").titleWords.\(tab.id.uuidString)")
              } else {
                URLTitle(url: tab.url, hovering: hoveringTitle == .center)
                  .contentAnimatedStrikethrough(strikethrough, color: Color.primary.opacity(0.7))
              }
            }
          }
          // Held: the title presses in; the click area over it (`titleClickArea`) stays put.
          .pressShrink(pressingTitle, scale: 0.97)
          // The part of the address that carries the page (`addressHandle`): the favicon and the title.
          .anchorPreference(key: PageAddressAnchors.self, value: .bounds) { PageAddressAnchors(title: $0) }
          // Carried off by its title: it has left the bar, as the row it became (`DragController.beginAddressDrag`).
          .opacity(!miniWindow && app.sidebar.addressDragTabID == tab.id ? 0 : 1)
          .animationWrapper(.fastSnap, value: app.sidebar.addressDragTabID == tab.id)
          // Short of room, the title first: the breadcrumb's name shrinks to "…" before the title gives up any of its
          // words (the title wins); an even share cut both.
          .layoutPriority(1)
        }
        // Faded on the band, unless its colour is a mid-tone the faded text doesn't read on (`ToolbarInk.strong`).
        .opacity(ink?.textOpacity(0.8) ?? 0.8)
        // Where the title starts: an agent's marker label may use the row up to there (`AgentEdgeLabel`).
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minX }) { edges.titleMinX = $0; publishTitleGap() }
        .onGeometryChange(for: CGRect?.self, of: { miniWindow ? nil : $0.frame(in: .global) }) { edges.title = $0 }
        .e2eFrame("\(miniWindow ? "miniWindow" : "topbar").title.\(tab.id.uuidString)")
        // Its ideal is its least when the pill's variants are tried (`idealWidth(_:)`): a variant fits when its buttons
        // leave the title that much.
        .frame(idealWidth: ButtonFit.titleMinimum + (crumb ? ButtonFit.breadcrumbMinimum : 0))
        Spacer(minLength: rightButtonsWidth(rightButtons, project: project))
      }
      .frame(height: 30)
      HStack(alignment: .top, spacing: 0) {
        if app.preferences.buttonLayout.contains(.backForward) {
          // While customizing, as it is, to hide (it stays at the left). A page with nowhere to go back or forward to
          // draws none: its chip is in the editor's Shown when needed.
          BackForwardButtons(tab: tab, side: side, miniWindow: miniWindow)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { navigationWidth = $0 }
            .editableButton(.builtIn(.backForward), in: .titleBar, app: app, id: "titleBar.backForward",
                            enabled: isEditing && showsNavigation)
        }
        // Pointer action: none — the hover look
        Color.clear.frame(width: 5).contentShape(Rectangle())
          .modifier(PillHover(appKit: miniWindow, pointer: false) { hoverZone(.left, $0) })
        if showFocusIndicator {
          Image(systemName: showsTyping ? "text.cursor" : (side ? "rectangle.righthalf.inset.fill" : "rectangle.lefthalf.inset.fill"))
            .foregroundColor(ink?.accent(side ? palette.accentAlt : palette.accent) ?? (side ? palette.accentAlt : palette.accent))
            .font(.system(size: 15, weight: .semibold))
            .frame(width: iconWidth, height: 30)
            .dewToolTip([DewToolTip(showsTyping ? "Currently typing" : "Currently focused")])
        }
        if showsIncognitoTag {
          IncognitoTag()
            .padding(.leading, IncognitoTag.leading)
            .frame(height: 30)
        }
        titleClickArea
        ForEach(rightButtons, id: \.self) { button in
          pillButton(button, folded: fold?.folded ?? [], project: project)
        }
        // Pointer action: none — the hover look
        Color.clear.frame(width: 5).contentShape(Rectangle())
          .modifier(PillHover(appKit: miniWindow, pointer: false) { hoverZone(.right, $0) })
      }
      .layoutPriority(-1)
    }
    // Over everything in the pill: the address's room (the title's click area), the title inside it carrying the page.
    .overlayPreferenceValue(PageAddressAnchors.self) { anchors in
      if showsAddressHandle, let titleAnchor = anchors.title, let areaAnchor = anchors.area {
        GeometryReader { g in
          let area = g[areaAnchor], title = g[titleAnchor]
          // A little past the title's ends.
          let span = (title.minX - 6 - area.minX)...(max(title.minX - 6, title.maxX + 6) - area.minX)
          addressHandle(pageSpan: span).frame(width: area.width, height: area.height).offset(x: area.minX, y: area.minY)
        }
      }
    }
  }

  /// The page's title is its handle in the main window's bars (2026-11-25): not while customizing the buttons, not
  /// in Agents. A mini-window's title has one that carries no page: a drag anywhere on it moves the window.
  private var showsAddressHandle: Bool { miniWindow || (!isEditing && tab.workspace?.isAgents != true) }

  /// The page's address as its handle, over the title's click area: a click anywhere on it edits the link, as the
  /// button under it does; a drag from the title (`pageSpan`, x in the area) carries the page off as its row to the
  /// other pane (`PageAddressHandleNSView`), a drag from beside the title moves the window, as the bar's empty space
  /// does.
  private func addressHandle(pageSpan: ClosedRange<CGFloat>) -> some View {
    PageAddressHandle(pageSpan: pageSpan,
                      onHover: { hoverZone(.center, $0) },
                      onClick: { editLink() },
                      // A mini-window's title carries no page: the drag moves the window.
                      onDrag: { miniWindow ? false : app.dragController.beginAddressDrag(tab, from: edges.title) },
                      onPress: { pressingTitle = $0 },
                      // A link's mini-window opened behind drags by its title at once.
                      acceptsFirstClick: miniWindow)
  }

  /// The left title-bar button `.summary` (Dew Agent "Summarize"); New Pages only while they have a report. Never on an
  /// incognito page: Dew Agent is off there, so the button could only say so (2026-10-12).
  /// The left-hand controls' width (back / forward, the focus indicator, the summary button, the incognito tag): the
  /// title keeps clear of them.
  private var leftControlsWidth: CGFloat {
    CGFloat(1 + (showFocusIndicator ? 1 : 0)) * iconWidth
      + (showsIncognitoTag ? IncognitoTag.width + IncognitoTag.leading : 0)
      // Hidden ("Your buttons"), back and forward leave no gap.
      + (showsNavigation && app.preferences.buttonLayout.contains(.backForward) ? navigationWidth : 0)
  }

  /// The row between the left-hand controls and the title, for an agent's marker label on the card's edge. Not a
  /// mini-window's (its page has no card).
  private func publishTitleGap() {
    guard !miniWindow, let pillMinX = edges.pillMinX, let titleMinX = edges.titleMinX else { return }
    let leading = pillMinX + leftControlsWidth + 5
    AgentPresence.shared.setTitleGap(titleMinX > leading ? leading...titleMinX : nil, for: tab.id)
  }

  private var showsIncognitoTag: Bool { app.runtime.isPrivate(tab) }

  /// Back or forward shows (`BackForwardButtons`): with neither, it draws nothing and reports no new width, so the last
  /// measured one would keep the title off centre.
  private var showsNavigation: Bool { app.runtime.canGoBack(tab) || tab.liveState.canGoForward }

  /// On the focused page's pill only (split screen has one per pane).
  private var showFocusIndicator: Bool { Self.showsFocusIndicator(tab: tab, side: side, miniWindow: miniWindow, app: app) }

  static func showsFocusIndicator(tab: BrowserTab, side: Bool, miniWindow: Bool, app: AppState) -> Bool {
    guard !miniWindow, let ws = tab.workspace, ws.liveState.focusedOn != .app, (ws.liveState.focusedOn == .secondary) == side else { return false }
    return app.splitScreenShowsSideTab || (tab.liveState.displaysEditableFocused && app.showsTypingIndicator)
  }

  /// "Currently typing": the page's field is being typed in, unless Classic with single keys off hides it
  /// (`CommandSettings.showsTypingIndicator`). Split screen then keeps its pane icon.
  private var showsTyping: Bool { tab.liveState.displaysEditableFocused && app.showsTypingIndicator }

  /// The title: a click edits the address. The pointing hand, and the title presses in while held (
  /// both windows); a mini-window's pill, its address bar, also fills while hovered (the main window's stays bare,
  /// 2026-09-29).
  /// The title's click: the link in the command bar, to edit or replace.
  private func editLink() {
    app.commandSystem?.env.recordSuggestionSignal?(.addressChecked, tab.id)
    app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id)))
  }

  private var titleClickArea: some View {
    Button { editLink() } label: {
      Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
    }
    .buttonStyle(PressReportingButtonStyle { pressingTitle = $0 })
    // Where the page's handle goes (`addressHandle`).
    .anchorPreference(key: PageAddressAnchors.self, value: .bounds) { PageAddressAnchors(area: $0) }
    // Gone while held: no let-go comes.
    .onDisappear { pressingTitle = false }
    .accessibilityLabel("Edit address")
    // The title's room ("Your buttons": it keeps `ButtonFit.titleMinimum` before buttons fold).
    .e2eFrame("\(miniWindow ? "miniWindow" : side ? "topbar.side" : "topbar").titleArea")
    // Pointer action: none — the hover look
    .modifier(PillHover(appKit: miniWindow) { hoverZone(.center, $0) })
    .dewPointerStyle(.link)
  }

  /// The pointer came onto or left one of the pill's zones. Leaving clears only that zone: the exit from one can come
  /// after the enter on the next (the tooltip went with a late exit from an edge).
  private func hoverZone(_ zone: HoverZone, _ inside: Bool) {
    if inside {
      hoveringTitle = zone
    } else if hoveringTitle == zone {
      hoveringTitle = nil
    }
  }

  /// One of the pill's buttons: its own (`iconButton`), a top-bar built-in moved here (it runs its command), one of the
  /// person's own, a space, or the "…" listing `folded`. The ones in the layout are editable while customizing.
  @ViewBuilder private func pillButton(_ button: PillButton, folded: [ButtonLayout.Item], project: ProjectFold) -> some View {
    switch button {
    case .builtIn(.project):
      LocalProjectChip(tab: tab, side: side, iconOnly: project == .icon)
        .frame(width: Self.situationalWidth(.project, tab: tab, app: app, iconWidth: iconWidth, project: project), height: 30)
    case .builtIn(let b):
      if showsOwnButtons, let item = button.item {
        iconButton(b).editableButton(item, in: .titleBar, app: app, id: "titleBar.\(item.id)")
      } else {
        iconButton(b)
      }
    case .other(let b):
      TitleBarIconButton(glyph: BarButtons.liveIcon(b, app: app), layer: b == .focusMode, accent: side ? palette.accentAlt : palette.accent,
                         highlighted: b == .focusMode && app.focus.focusMode, action: { BarButtons.run(.builtIn(b), app: app) })
        .frame(width: iconWidth, height: 30)
        .accessibilityLabel(b.title)
        .accessibilityIdentifier("topbar.button.\(b.rawValue)")
        .e2eFrame("topbar.button.\(b.rawValue)")
        // A built-in moved into the pill keeps its guide anchor.
        .uiAnchors(b.anchorID.map { [$0] } ?? [])
        .dewToolTip([BarButtons.toolTip(b, app: app)])
        .editableButton(.builtIn(b), in: .titleBar, app: app, id: "titleBar.\(b.rawValue)")
    case .command(let id):
      let env = app.commandSystem?.env
      let row = env?.row(id)
      TitleBarIconButton(glyph: BarButtons.icon(id, row: row), accent: side ? palette.accentAlt : palette.accent, action: { env?.run(id) })
        .disabled(row?.disabled ?? true)
        .opacity(row?.disabled ?? true ? 0.5 : 1)
        .frame(width: iconWidth, height: 30)
        .accessibilityLabel(BarButtons.title(.command(id), app: app))
        .accessibilityIdentifier("topbar.button.own.\(id.rawValue)")
        .e2eFrame("topbar.button.own.\(id.rawValue)")
        .dewToolTip([DewToolTip(BarButtons.title(.command(id), app: app), shortcut: row.flatMap { env?.rowShortcutStrings(id, row: $0) } ?? [])])
        .editableButton(.command(id), in: .titleBar, app: app, id: "titleBar.\(ButtonLayout.Item.command(id).id)")
    case .space(let n):
      ButtonSpaceSlot(width: ButtonSpaceSlot.pillWidth, height: 30)
        .editableButton(.space(n), in: .titleBar, app: app, id: "titleBar.\(ButtonLayout.Item.space(n).id)")
    case .extensions:
      if let extensions = app.extensions, let ws = app.currentWorkspace {
        extensions.pillCluster(workspaceID: ws.id).fixedSize()
      }
    case .overflow:
      TitleBarIconButton(icon: "ellipsis", accent: palette.accent, highlighted: showingOverflow, action: { showingOverflow.toggle() })
        .frame(width: iconWidth, height: 30)
        .accessibilityLabel("More buttons")
        .accessibilityIdentifier(side ? "topbar.side.overflow.titleBar" : "topbar.overflow.titleBar")
        .e2eFrame(side ? "topbar.side.overflow.titleBar" : "topbar.overflow.titleBar")
        .uiAnchors(ButtonLayout.anchorIDs(folded))
        .dewToolTip([DewToolTip("More buttons")])
        .dewPopover(isPresented: $showingOverflow, arrowEdge: .bottom) {
          ButtonOverflowList(app: app, items: folded, place: .titleBar, project: project == .folded ? tab : nil,
                             openProject: { showingProjectCard = true }) { showingOverflow = false }
            .inWindowAppearance()
        }
        .localProjectCard(tab: tab, isPresented: $showingProjectCard)
    }
  }

  private func iconButton(_ button: TitleButton) -> some View {
    let info: (icon: String, tip: DewToolTip, action: () -> Void) = {
      switch button {
      case .reload:
        // Reload once the page's main content is in, as its pill is full; `isLoading` is unchanged.
        let loading = tab.liveState.displaysLoading
        return (loading ? "xmark" : "arrow.clockwise",
                DewToolTip(loading ? "Stop loading" : "Reload page", shortcut: app.keycaps(.reloadPage)),
                { loading ? app.runtime.stop(tab) : app.runtime.reload(tab, byPerson: true) })
      case .widthFit:
        let title = DewToolTip.pageWidthFitTitle(tab.liveState.pageWidthFitFactor ?? 1)
        return ("arrow.left.and.right", DewToolTip(title, shortcut: app.keycaps(.zoomReset)),
                { app.zoom(tab.id, .reset) })
      case .pip:
        return (tab.liveState.isInPictureInPicture ? "pip.exit" : "pip.enter",
                DewToolTip("Toggle Picture-in-Picture", shortcut: side ? app.keycaps(.togglePipInSidePage) : app.keycaps(.togglePipInMainPage)),
                { app.togglePictureInPicture(of: tab) })
      case .passwords:
        return ("key.fill", DewToolTip(app.passwords?.pendingSave(tabID: tab.id) != nil ? "Save password" : "Passwords"),
                { app.passwords?.keyButtonAction(tabID: tab.id) })
      case .translator:
        // As Translate page: refused with Reword and translate off, and its page is focused first (the popover is the
        // focused page's).
        return ("character.bubble.fill", DewToolTip("Translate"), { AppExtras.topBar?.translate(tab, app: app) })
      case .copyLink:
        return ("link", DewToolTip(side ? "Copy link in side" : "Copy link", shortcut: side ? app.keycaps(.copyLinkSidePage) : app.keycaps(.copyLinkMainPage)),
                { copyLink() })
      case .project:
        // Drawn as `LocalProjectChip` (`pillButton`), never as an icon.
        return ("chevron.left.forwardslash.chevron.right", DewToolTip("This page's project"), {})
      }
    }()
    return TitleBarIconButton(icon: info.icon, accent: side ? palette.accentAlt : palette.accent,
                              highlighted: button == .translator || button == .widthFit || (button == .pip && tab.liveState.isInPictureInPicture),
                              tip: [info.tip], appKitHover: miniWindow, action: info.action)
      .accessibilityLabel(Text(verbatim: info.tip.title), isEnabled: button == .widthFit)
      .accessibilityHint(button == .widthFit ? info.tip.title : "")
      .frame(width: iconWidth, height: 30)
      .e2eFrame("\(miniWindow ? "miniWindow" : side ? "topbar.side" : "topbar").button.\(info.icon)")
      .transition(.opacity)
  }

  private func copyLink() {
    guard let url = tab.url else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.absoluteString, forType: .string)
    app.commandSystem?.env.recordSuggestionSignal?(.addressChecked, tab.id)
    app.toasts.post(Toast(title: "Copied link", text: url.host() ?? url.absoluteString, icon: "link", iconColorRole: side ? .accentAlt : .accent))
  }
}

extension DewToolTip {
  static func pageWidthFitTitle(_ factor: Double) -> String {
    let percent = factor.formatted(.percent.precision(.fractionLength(0...2)))
    return "Page fitted to \(percent). Click for Actual Size."
  }
}

private struct TitleBarIconButton: View {
  @Environment(\.toolbarInk) private var ink
  /// An SF Symbol (the pill's own buttons), or any icon (`glyph`: one of the person's own commands, an emoji among them,
  /// or a top-bar built-in moved here).
  var icon = ""
  var glyph: IconSpec?
  /// Drawn by Core Animation (`LayerSymbol`): focus mode's, whose symbol and ink change inside the shell's slide.
  var layer = false
  let accent: Color
  var highlighted = false
  /// Its tooltip, when it shows one of its own (a pill's built-ins: reload, Picture in Picture, passwords, translate,
  /// copy link); the others' is laid on from outside.
  var tip: [DewToolTip]?
  /// Its hover from AppKit (a mini-window's pill, `PillHover`), the tooltip's with it.
  var appKitHover = false
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    if let tip {
      button.dewToolTip(tip, externalHover: appKitHover ? hovering : nil)
    } else {
      button
    }
  }

  @ViewBuilder private var button: some View {
    let ink = hovering || highlighted ? self.ink?.accent(accent, opacity: 0.8) ?? accent.opacity(0.8) : self.ink?.icon ?? .secondary
    Button(action: action) {
      Group {
        if layer, case .symbol(let name) = glyph {
          LayerSymbol(name: name, color: ink, font: .body.bold())
        } else if let glyph {
          IconGlyph(icon: glyph, font: .body.bold(), size: glyph.isIconLike ? nil : 16, imageCornerRadius: 3)
        } else {
          Image(systemName: icon)
        }
      }
        .font(.body.bold())
        // At rest in the top bar's icon ink (it was secondary at 50 %, under 2:1 even on white); the accent, or the band's
        // ink on a band the accent doesn't read on (`ToolbarInk.accent`).
        .foregroundColor(ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }
    .buttonStyle(PressShrinkButtonStyle())
    .dewPointerStyle(.link)
    // Pointer action: none — the hover look
    .modifier(PillHover(appKit: appKitHover) { hovering = $0 })
  }
}

/// The title pill's hover, the whole pill's, a zone's or a button's: SwiftUI's in the main window; in a mini-window
/// AppKit's (`MiniWindowHoverSurface`), as the header's buttons have it there: SwiftUI's hover can go dead for a whole
/// mini-window while AppKit's tracking areas still hear the pointer. Not in the main window, where the floating sidebar
/// can lie over the pill in the same view and an AppKit area under it would still hear the pointer.
private struct PillHover: ViewModifier {
  let appKit: Bool
  /// The pointing hand, over a button or the title (a zone that only lights has none). Without it the surface goes
  /// behind (a tracking area hears the pointer there too), so the whole pill's never lies over back and forward's
  /// AppKit surfaces, which take their own clicks.
  var pointer = true
  let onHover: @MainActor (Bool) -> Void

  func body(content: Content) -> some View {
    if appKit, pointer {
      content.overlay(MiniWindowHoverSurface(onHover: onHover))
    } else if appKit {
      content.background(MiniWindowHoverSurface(pointer: false, onHover: onHover))
    } else {
      // Pointer action: none — the hover look
      content.onHover { onHover($0) }
    }
  }
}

/// A mini-window's title pill (its address bar) hovered: a quiet fill, a little stronger while held. Nothing on the
/// main window's.
private struct MiniWindowPillHover: ViewModifier {
  let on: Bool
  let hovering: Bool
  let pressing: Bool

  func body(content: Content) -> some View {
    let fill: Double = on && hovering ? (pressing ? 0.1 : 0.06) : 0
    content.background {
      Color.primary.opacity(fill)
        .smoothCornerRadius(Metrics.tabActionCornerRadius)
        .animationWrapper(.easeInOut(duration: 0.1), value: fill)
    }
  }
}

/// A top-bar button's press (2026-10-29): its label shrinks while held and springs back; the area that takes
/// the click stays its full size.
struct PressShrinkButtonStyle: ButtonStyle {
  var scale: CGFloat = 0.85

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .pressShrink(configuration.isPressed, scale: scale)
      .contentShape(Rectangle())
      .dewButtonPointer()
  }
}

extension View {
  /// Shrinks to `scale` while `pressed`, springing back when let go (`BouncyButtonStyle`'s springs).
  func pressShrink(_ pressed: Bool, scale: CGFloat) -> some View {
    scaleEffect(pressed ? scale : 0.9999)
      .animationWrapper(pressed ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3), value: pressed)
  }
}

/// No look of its own: reports the button held down (true) and let go, for a press drawn elsewhere.
struct PressReportingButtonStyle: ButtonStyle {
  let pressed: @MainActor (Bool) -> Void

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.onChange(of: configuration.isPressed) { _, isPressed in pressed(isPressed) }
      .dewButtonPointer()
  }
}

/// The "Incognito" tag on an incognito page's title pill (the mockup's `.tag`, Ink glass colours): the hat and glasses
/// and the word, 21 pt high, r5, fig at 16 % under light fig text.
struct IncognitoTag: View {
  /// Its space from the control before it.
  static let leading: CGFloat = 2
  static let symbolWidth: CGFloat = 13
  static let fontSize: CGFloat = 11.5
  /// Its width: 7 pt on each side, the symbol, 5 pt, the word (the pill keeps the title clear of it).
  static let width: CGFloat = {
    let word = ("Incognito" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]).width
    return 7 + symbolWidth + 5 + ceil(word) + 7
  }()

  var body: some View {
    HStack(spacing: 5) {
      DewImage.symbol(.incognito)
        .font(.system(size: 12.5))
        .frame(width: Self.symbolWidth)
      Text("Incognito")
        .font(.system(size: Self.fontSize, weight: .semibold))
        .lineLimit(1)
        .fixedSize()
    }
    .foregroundStyle(InkGlass.tagText)
    .padding(.horizontal, 7)
    .frame(width: Self.width, height: 21)
    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(InkGlass.tag))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("topbar.incognitoTag")
  }
}

/// URL mode ("Show website address", `TitleBar.urlTitleBar`): authority emphasised, scheme hidden unless hovering,
/// path at 60 %, query/fragment at 62.5 % of that.
private struct URLTitle: View {
  @Environment(\.toolbarInk) private var ink
  let url: URL?
  let hovering: Bool

  var body: some View {
    if let url, let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      HStack(spacing: 0) {
        if hovering, let scheme = comps.scheme { Text("\(scheme)://").foregroundColor(.primary.opacity(ink?.textOpacity(0.6) ?? 0.6)) }
        Text(comps.host ?? "").fontWeight(.medium).foregroundColor(.primary.opacity(ink?.textOpacity(0.8) ?? 0.8))
        if !comps.path.isEmpty && comps.path != "/" {
          Text(comps.path).foregroundColor(.primary.opacity(ink?.textOpacity(0.6) ?? 0.6)).truncationMode(.middle)
        }
        if let q = comps.query { Text("?\(q)").foregroundColor(.primary.opacity(ink?.textOpacity(0.6 * 0.625) ?? 0.6 * 0.625)) }
        if let f = comps.fragment { Text("#\(f)").foregroundColor(.primary.opacity(ink?.textOpacity(0.6 * 0.625) ?? 0.6 * 0.625)) }
      }
      .lineLimit(1)
      .font(.body)
    } else {
      Text(url?.absoluteString ?? "").lineLimit(1)
    }
  }
}

/// Downloads glyph (`DownloadProgressBar.swift`): arrow.down.circle with a 25×2 progress bar (track gray, fill accent)
/// while downloads run; toggles the Downloads side view. Its bar reads `DownloadsModel.glyphProgress`, written at most 4
/// times a second, not each download's bytes: it isn't laid out again on every engine tick (with
/// `DEW_DOWNLOADS_GLYPH_EVERY_TICK=1` it reads them live, as before).
struct DownloadsGlyph: View {
  @Environment(\.toolbarInk) private var ink
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let _ = DownloadsModel.glyphBodies += 1
    let showingDownloads = app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
    Button {
      app.toggleSideView(.downloadManager)
    } label: {
      VStack(spacing: 2) {
        Image(systemName: showingDownloads && app.currentWorkspace?.secondaryTabs.isEmpty == false ? "globe" : "arrow.down.circle")
        if let progress = DownloadsModel.glyphEveryTick ? app.downloads.aggregateProgress : app.downloads.glyphProgress {
          ZStack(alignment: .leading) {
            Capsule().fill(Color.gray.opacity(0.4)).frame(width: 25, height: 2)
            Capsule().fill(ink?.accent(palette.accent) ?? palette.accent).frame(width: 25 * progress, height: 2)
              .e2eFrame("topbar.downloads.progress")
          }
        }
      }
    }
    .buttonStyle(TopBarButtonStyle())
    .dewToolTip([DewToolTip(showingDownloads ? "Hide downloads" : "Show downloads")])
    .accessibilityIdentifier("topbar.downloads")
    .e2eFrame("topbar.downloads")
  }
}

/// The top bar's rows leave and arrive by a wipe, not a fade: clipped from the top down to the page's top edge, which
/// moves with the card's band (`PaneCard`), so a control is never drawn over the page, and the edge passes over the row
/// as the page grows into the bar or gives it back (the page ran over the fading icons).
nonisolated struct TopBarWipe: ViewModifier, Animatable {
  /// Shown from the top down to this (points).
  var visible: CGFloat
  /// Where the wipe ends: shown whole from here on (no clip at rest).
  var full: CGFloat

  var animatableData: CGFloat {
    get { visible }
    set { visible = newValue }
  }

  func body(content: Content) -> some View {
    // Only the clip moves: the row's layout is never touched (a frame `full` tall laid it out a point taller than the
    // bar, which sat it half a point higher at rest), and nothing in it is laid out again on a frame of the wipe.
    content.clipShape(TopBarLeftSegmentCut(below: visible >= full ? .infinity : max(0, visible)))
  }

  /// Gone: where the band's edge rests without the bar, the card's margin and its 1 pt outline (in a window 9 pt; in full
  /// screen 0, focus mode taking the card edge to edge, outline and all); there: the whole bar. The cut and the band's edge move on one
  /// spring between the same ends, so they're one line on every frame (1 pt in a window ran 8 (1 − p) pt above the edge,
  /// a strip of empty band under half-cut controls).
  /// `edgeToEdge`: full-screen focus mode now (a revealed bar there ends at the bar's height, the card having no outline).
  @MainActor static func range(fullScreen: Bool, edgeToEdge: Bool = false) -> ClosedRange<CGFloat> {
    (fullScreen ? 0 : ShellGeometry.margin + 1)...(Metrics.topBarHeight + (edgeToEdge ? 0 : 1))
  }

  @MainActor static func transition(fullScreen: Bool, edgeToEdge: Bool = false) -> AnyTransition {
    let range = range(fullScreen: fullScreen, edgeToEdge: edgeToEdge)
    return .modifier(active: TopBarWipe(visible: range.lowerBound, full: range.upperBound),
                     identity: TopBarWipe(visible: range.upperBound, full: range.upperBound))
  }
}

/// The top bar's left segment coming (`Arrival`) or going (`Departure`), `progress` 0 → 1 to its place, in the way the
/// environment says (`TopBarView.leftSegmentWay`).
nonisolated enum TopBarLeftSegmentMotion {
  enum Way: Equatable, Sendable {
    /// With a docked sidebar's slide, this far.
    case slide(CGFloat)
    /// Wiped like the bar's rows.
    case wipe(ClosedRange<CGFloat>)
    /// Out past the leading edge.
    case moveLeading
    /// Taking over from the floating panel's header: fades in from `shift`; leaves with the docked sidebar's slide.
    case handoff(shift: CGFloat, slide: CGFloat)
  }

  /// The ways kept between the bar's updates, written while its body runs (no state write, no second update).
  @MainActor final class Box {
    /// The way it came, from the update that brought it; nil while it's gone.
    var arrived: Way?
    /// The way it would leave: the last update's that showed it.
    var leaving: Way = .moveLeading

    /// Records this update (`now`: its way; `shown`: the segment is in it) and gives the ways to lay out with.
    func update(now: Way, shown: Bool) -> (arriving: Way, leaving: Way) {
      if shown {
        if arrived == nil { arrived = now }
        leaving = now
      } else {
        arrived = nil
      }
      return (arrived ?? now, leaving)
    }
  }

  nonisolated struct Arrival: ViewModifier, Animatable {
    var progress: CGFloat
    @Environment(\.topBarLeftSegmentArriving) private var way

    var animatableData: CGFloat {
      get { progress }
      set { progress = newValue }
    }

    func body(content: Content) -> some View { TopBarLeftSegmentMotion.apply(content, way: way, progress: progress, arriving: true) }
  }

  nonisolated struct Departure: ViewModifier, Animatable {
    var progress: CGFloat
    @Environment(\.topBarLeftSegmentLeaving) private var way

    var animatableData: CGFloat {
      get { progress }
      set { progress = newValue }
    }

    func body(content: Content) -> some View { TopBarLeftSegmentMotion.apply(content, way: way, progress: progress, arriving: false) }
  }

  /// One chain for every way, only its values differ: a `switch` over the ways made each a branch of its own, and a
  /// way changing while the segment shows (the sidebar docking or leaving) rebuilt the whole segment.
  nonisolated static func apply<V: View>(_ content: V, way: Way, progress: CGFloat, arriving: Bool) -> some View {
    let away = 1 - progress
    var shift: CGFloat = 0, widths: CGFloat = 0, alpha: CGFloat = 1, below = CGFloat.infinity
    switch way {
    case .slide(let distance):
      shift = away * distance
    case .wipe(let range):
      below = range.lowerBound + progress * (range.upperBound - range.lowerBound)
    case .moveLeading:
      widths = away
    case .handoff(let from, let slide):
      if arriving {
        alpha = progress
        shift = away * from
      } else {
        shift = away * slide
      }
    }
    return content
      .clipShape(TopBarLeftSegmentCut(below: below))
      .opacity(alpha)
      .offset(x: shift)
      .visualEffect { [widths] effect, proxy in effect.offset(x: -widths * proxy.size.width) }
  }
}

/// Everything above `below` points from the top (nothing cut when infinite), reaching well past the other edges: the
/// segment's wipe, without laying it out again.
/// Not animatable itself (it follows the segment's progress): interpolated between a cut and none (infinite), it
/// would pass through values that aren't numbers.
nonisolated struct TopBarLeftSegmentCut: Shape {
  var below: CGFloat

  var animatableData: EmptyAnimatableData {
    get { EmptyAnimatableData() }
    set {}
  }

  func path(in rect: CGRect) -> Path {
    let reach: CGFloat = 4000
    let height = below.isFinite ? max(0, below) : rect.height + reach
    return Path(CGRect(x: rect.minX - reach, y: rect.minY - reach, width: rect.width + 2 * reach, height: reach + height))
  }
}

private struct TopBarLeftSegmentArrivingKey: EnvironmentKey {
  static let defaultValue = TopBarLeftSegmentMotion.Way.moveLeading
}

private struct TopBarLeftSegmentLeavingKey: EnvironmentKey {
  static let defaultValue = TopBarLeftSegmentMotion.Way.moveLeading
}

extension EnvironmentValues {
  var topBarLeftSegmentArriving: TopBarLeftSegmentMotion.Way {
    get { self[TopBarLeftSegmentArrivingKey.self] }
    set { self[TopBarLeftSegmentArrivingKey.self] = newValue }
  }

  var topBarLeftSegmentLeaving: TopBarLeftSegmentMotion.Way {
    get { self[TopBarLeftSegmentLeavingKey.self] }
    set { self[TopBarLeftSegmentLeavingKey.self] = newValue }
  }
}

/// Where a pill's address handle goes (`TitleBarPill.addressHandle`): the title's click area, and the title in it (favicon
/// and words).
private struct PageAddressAnchors: PreferenceKey {
  var title: Anchor<CGRect>?
  var area: Anchor<CGRect>?
  static let defaultValue = PageAddressAnchors()
  static func reduce(value: inout PageAddressAnchors, nextValue: () -> PageAddressAnchors) {
    let next = nextValue()
    value.title = value.title ?? next.title
    value.area = value.area ?? next.area
  }
}

/// A thread's name as a `Text` (`AgentThreadTitle` draws it in AppKit): the agent's name and " · " in `prefixColor`, its
/// words in the colour the view gives the text, so the words read first.
private func threadTitleText(_ name: String, agentName: String?, prefixColor: Color = .secondary) -> Text {
  let shown = AgentThreadTitle.shown(name, agentName: agentName)
  guard let agentName, let parts = AgentThreadTitle.parts(shown, agentName: agentName) else { return Text(verbatim: shown) }
  return Text("\(Text(verbatim: parts.prefix).foregroundColor(prefixColor))\(Text(verbatim: parts.words))")
}
