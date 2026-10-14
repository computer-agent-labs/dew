import DewCore
import SwiftUI

/// Applets (request and design pick "Tiles", 2026-09-30): up to six pinned pages above the first page, in rows
/// of three favicon tiles in the page-row language (10 pt corners, the open one in the selection tint): the outer tiles
/// on a selected page's edges, the tiles as wide as they'd be inset to the page favicons' edge, the rest of the width
/// shared equally between them (2026-10-01). Four share one row of four while each tile stays as wide as it is
/// tall, five or six go back to rows of three (2026-10-01; `AppletGrid`).
/// With no applet, one dashed "Add applets +" box; then one dashed "+" place after the last applet, in the first row only
/// (it opens the applet picker): from three applets on, pages are pinned by dragging or from the page menu
/// (2026-09-30). While a page that can be pinned is dragged, the next place shows as a dashed drop slot (a fourth beside
/// three in a row of four); when it would start a row, the tiles' outline is the drop zone (a new row would move the
/// list under the pointer). Shown in every workspace but private ones (`BrowserActions.showsApplets(in:)`): the shared set, or the
/// workspace's own when it has its own profile (2026-09-30). Dragged narrower than the narrowest sidebar, the
/// columns that no longer fit hide and the rest grow to fill the row (`AppletGrid.shownColumns`).
struct AppletsSectionView: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  /// `AppletGrid.shownColumns` for the section's width, set only when it changes (not on every resize frame); the grid's
  /// places follow it too, so which tiles show and where change together.
  @State private var shownColumns: Int?

  var body: some View {
    // While a tile of this set is dragged, the set as it would be with the tile at its place.
    let applets = app.sidebar.appletDrag.map { $0.projected(app.library.applets(for: workspace)) } ?? app.library.applets(for: workspace)
    let isDropTarget = app.sidebar.tabDrag?.hoveredTarget == .applets
    // A page being dragged that this set can take.
    let dragging = app.sidebar.tabDrag.map { session in
      session.draggingTab.workspace?.appletScope == workspace.appletScope && app.actions.canPinAsApplet(session.draggingTab)
    } ?? false
    Group {
      if applets.isEmpty {
        AppletAddBox(isDropTarget: isDropTarget, ownProfile: workspace.appletScope != .shared) { openPicker() }
          .e2eFrame("applets.add")
      } else {
        // Rows of three; four places share a row of four while they fit (`AppletGrid`, 2026-10-01).
        let room = applets.count < BrowserLibrary.maxApplets
        let showPlus = !dragging && app.sidebar.appletDrag == nil && applets.count < 3
        // The grid's width as laid out (read while a page is dragged; whether four fit in a row decides its place).
        let width = app.sidebar.dropFrames.applets?.width ?? 0
        // Not in a column that no longer fits (the tiles' outline is the drop zone then).
        let showDropSlot = dragging && room && AppletGrid.dropSlotKeepsRows(applets: applets.count, width: width)
          && AppletGrid.isShown(place: applets.count, shownColumns: shownColumns)
        // ⌥-hold badges number the current workspace's set.
        let badged = app.commandSystem?.env.keyboard.appletBadgePlaces ?? []
        let numbered = workspace.appletScope == app.currentWorkspace?.appletScope ? badged : []
        AppletGridLayout(shownColumns: shownColumns) {
          ForEach(Array(applets.enumerated()), id: \.element.id) { index, tab in
            let shown = AppletGrid.isShown(place: index, shownColumns: shownColumns)
            // A hidden tile has no badge (nor its E2E frame).
            AppletTile(tab: tab, workspace: workspace, number: shown && numbered.contains(index) ? index + 1 : nil,
                       isDragPlaceholder: app.sidebar.appletDrag?.draggingApplet === tab)
              .appletPlace(shown: shown, e2eID: "applets.tile.\(index)")
          }
          if showPlus {
            AppletSlot(isDropTarget: false) { openPicker() }
              .appletPlace(shown: AppletGrid.isShown(place: applets.count, shownColumns: shownColumns), e2eID: "applets.slot.0")
          } else if showDropSlot {
            AppletSlot(isDropTarget: isDropTarget, showsPlus: false) {}
              .allowsHitTesting(false)
              .e2eFrame("applets.dropSlot")
          }
        }
        .overlay {
          // The next place would start a row: the tiles' outline is the drop zone.
          if dragging && room && !showDropSlot {
            AppletDropOutline(isDropTarget: isDropTarget)
              .padding(-3)
              .allowsHitTesting(false)
              .e2eFrame("applets.dropZone")
          }
        }
        .animationWrapper(.fastSnap, value: applets.map(\.id))
      }
    }
    .animationWrapper(.easeInOut(duration: 0.12), value: dragging)
    .onGeometryChange(for: Int?.self) { AppletGrid.shownColumns(width: $0.size.width) } action: { shownColumns = $0 }
    .background(GeometryReader { g in
      Color.clear
        .onAppear { app.sidebar.dropFrames.applets = g.frame(in: .global) }
        .onChange(of: g.frame(in: .global)) { _, f in app.sidebar.dropFrames.applets = f }
    })
    .onDisappear { app.sidebar.dropFrames.applets = nil }
    .e2eFrame("applets")
  }

  private func openPicker() {
    guard app.actions.appletPlacesLeft(in: workspace) > 0 else { return }
    app.commandSystem?.env.modals.present(.appletPicker)
  }
}

/// Lays the applets' places out by `AppletGrid`: rows of three, four sharing one row while they fit, so a resize across
/// that width moves the fourth tile between the first row and a row of its own.
private struct AppletGridLayout: Layout {
  /// The section's `AppletGrid.shownColumns`.
  let shownColumns: Int?

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? 247
    return CGSize(width: width, height: AppletGrid.height(places: subviews.count, width: width))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (frame, subview) in zip(AppletGrid.frames(places: subviews.count, width: bounds.width, shownColumns: shownColumns), subviews) {
      subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
    }
  }
}

private extension View {
  /// One of the grid's places, tagged `e2eID` for E2E tests. In a column that no longer fits (`AppletGrid.shownColumns`)
  /// it's gone and out of reach (pointer, keyboard focus, accessibility), and tagged apart so a test never clicks it (it
  /// still holds its place in the layout). Columns come and go at once, as a page's title does (a
  /// fade-out and the others growing into place looked weird).
  func appletPlace(shown: Bool, e2eID: String) -> some View {
    opacity(shown ? 1 : 0)
      .allowsHitTesting(shown)
      .disabled(!shown)
      .accessibilityHidden(!shown)
      .e2eFrame(shown ? e2eID : e2eID + ".hidden")
  }
}

/// The tint of an open page (`TabRowView.tabColor`): the accent in Magic mode, else the main section's colour.
@MainActor
private func appletTint(_ app: AppState, _ palette: Palette) -> Color {
  app.preferences.colorScheme == .magic ? palette.accent : sidebarSectionColor(.main, palette: palette)
}

/// One applet: its favicon on a tile; the open applet takes the selection tint, hovering adds half of it. While ⌥ is
/// held, its ⌥ number in the tile's bottom-right corner, like the workspace tiles' ⌘ numbers. Dragged (10 pt), it moves
/// to another place of its set, like a workspace tile (2026-10-01); its place shows it faded meanwhile.
private struct AppletTile: View {
  let tab: BrowserTab
  let workspace: Workspace
  /// ⌥-hold number badge (1…6) or nil.
  let number: Int?
  /// This tile is being dragged: its place shows it faded.
  let isDragPlaceholder: Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var hovered = false

  var body: some View {
    let active = app.library.activeApplet === tab && workspace === app.currentWorkspace
    let tint = appletTint(app, palette)
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
    let lit = active ? 0.28 : (hovered && !app.sidebar.isDragging ? 0.14 : 0)
    Button { app.actions.goToApplet(tab) } label: {
      TabFaviconView(tab: tab, size: 18, cornerRadius: 3.8)
        .frame(maxWidth: .infinity)
        .frame(height: AppletGrid.tileHeight)
        .background { AppletTileSurface(tint: tint.opacity(lit)) }
        .overlay(alignment: .bottomTrailing) {
          if let number {
            ShortcutNumberBadge(number: number)
              .e2eFrame("applets.number.\(number)")
              .transition(.opacity.combined(with: .scale(scale: 0.8)))
          }
        }
        .contentShape(shape)
        .opacity(isDragPlaceholder ? 0.35 : 1)
        .gesture(DragGesture(minimumDistance: 10).onChanged { _ in app.dragController.beginAppletDrag(tab) })
    }
    .buttonStyle(BouncyButtonStyle(scale: 0.95))
    .onHover { hovered = $0 }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered || active)
    .dewPointerStyle(active ? nil : .link)
    .help(tab.titleForTabRow)
    .contextMenu {
      Button { app.actions.unpinApplet(tab, otherwise: workspace) } label: { Label("Unpin", systemImage: "pin.slash") }
      Button { app.runtime.reload(tab) } label: { Label("Reload", systemImage: "arrow.clockwise") }
        .disabled(!tab.liveState.hasBrowser)
      Button { app.effects.unload(tab) } label: { Label("Free (unload)", systemImage: "bolt.fill") }
        .disabled(!tab.liveState.hasBrowser)
      Divider()
      Button { copyLink() } label: { Label("Copy Link", systemImage: "link") }
        .disabled(tab.url == nil)
    }
  }

  private func copyLink() {
    guard let url = tab.url else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.absoluteString, forType: .string)
  }
}

/// The tile under the pointer while an applet is dragged to another place: its favicon on the tile, lit like a hovered
/// one, as wide as the grid's tiles (the drag panel hangs it 20 pt below its top edge, the cursor on its middle).
struct AppletDragPreviewView: View {
  let tab: BrowserTab
  let width: CGFloat
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    TabFaviconView(tab: tab, size: 18, cornerRadius: 3.8)
      .frame(width: width, height: AppletGrid.tileHeight)
      .background { AppletTileSurface(tint: appletTint(app, palette).opacity(0.14)) }
      .padding(.top, 20)
  }
}

/// An applet's tile: a light chip in the applets' emboss (`EmbossedEdges`, the design of 2026-09-30, on the
/// selected pages' pills too). The chip takes `tint` (the open applet's selection tint, half of it on hover). 10 pt
/// corners (the page rows').
private struct AppletTileSurface: View {
  let tint: Color
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
    ZStack {
      shape.fill(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.42))
      shape.fill(tint)
    }
    .embossed()
  }
}

/// The dashed outline of a free place (muted foreground at ~50 %, the app's dash colour); solid while hovered or while a
/// page is dragged over the section.
private struct AppletDashedShape: View {
  let highlighted: Bool
  let isDropTarget: Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
    let tint = appletTint(app, palette)
    shape
      .fill(isDropTarget ? tint.opacity(0.15) : .clear)
      .overlay(shape.strokeBorder(isDropTarget ? tint : Color.primary.opacity(highlighted ? 0.32 : 0.2),
                                  style: StrokeStyle(lineWidth: 1, dash: highlighted || isDropTarget ? [] : [3, 3])))
  }
}

/// The drop zone around full tiles while a page is dragged: a dashed outline, lit in the tint when the page is over it.
private struct AppletDropOutline: View {
  let isDropTarget: Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius + 3, style: .continuous)
    let tint = appletTint(app, palette)
    shape
      .fill(isDropTarget ? tint.opacity(0.12) : .clear)
      .overlay(shape.strokeBorder(isDropTarget ? tint : Color.primary.opacity(0.25),
                                  style: StrokeStyle(lineWidth: 1, dash: isDropTarget ? [] : [3, 3])))
  }
}

/// A free place: "+" opens the applet picker.
private struct AppletSlot: View {
  let isDropTarget: Bool
  /// "+" (opens the picker); a drop slot shows a pin.
  var showsPlus = true
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: showsPlus ? "plus" : "pin")
        .font(.system(size: showsPlus ? 13 : 12, weight: .regular))
        .foregroundStyle(Color.primary.opacity(hovered || isDropTarget ? 0.5 : 0.28))
        .frame(maxWidth: .infinity)
        .frame(height: AppletGrid.tileHeight)
        .background(AppletDashedShape(highlighted: hovered, isDropTarget: isDropTarget))
        .contentShape(Rectangle())
    }
    .buttonStyle(BouncyButtonStyle(scale: 0.95))
    .onHover { hovered = $0 }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
    .help("Add an applet")
  }
}

/// No applet yet: one dashed box, "Add applets +" (only the "+" when the words don't fit, like a narrow page row's title).
private struct AppletAddBox: View {
  let isDropTarget: Bool
  /// The workspace has its own profile, so its own applets.
  let ownProfile: Bool
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      let plus = Image(systemName: "plus").font(.system(size: 12, weight: .regular))
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 6) {
          Text("Add applets")
          plus
        }
        plus
      }
      .font(.system(size: 13))
      .foregroundStyle(Color.primary.opacity(hovered ? 0.6 : 0.38))
      .frame(maxWidth: .infinity)
      .frame(height: AppletGrid.tileHeight)
      .background(AppletDashedShape(highlighted: hovered, isDropTarget: isDropTarget))
      .contentShape(Rectangle())
    }
    .buttonStyle(BouncyButtonStyle(scale: 0.98))
    .onHover { hovered = $0 }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
    .help(ownProfile ? "Pin web apps for this workspace (it has its own profile, so its own applets)"
                     : "Pin web apps above your pages, in every workspace")
  }
}
