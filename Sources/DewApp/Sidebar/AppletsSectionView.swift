import DewCore
import SwiftUI

/// Applets (the "Tiles" design, 2026-09-30): up to six pinned pages above the first page, in rows of three favicon
/// tiles in the page-row language (10 pt corners, the open one in the selection tint): the outer tiles on a selected
/// page's edges, the tiles as wide as they'd be inset to the page favicons' edge, the rest of the width shared equally
/// between them (2026-10-01). Four share one row of four while each tile stays as wide as it is tall, five or six go
/// back to rows of three (2026-10-01; `AppletGrid`).
/// With no applet, one dashed "Add applets +" box that says a page can be dragged there too (2026-10-14); then one
/// dashed "+" place after the last applet while their last row has room (it opens the applet picker;
/// `AppletGrid.places`): otherwise pages are pinned by dragging or from the page menu (2026-09-30). One applet spans
/// two columns, the "+" stays at the row's end (2026-10-14). While a page that can be pinned is dragged, the whole set
/// is its drop area, outlined as Main's and Side's are; the "+" keeps its place empty, so nothing moves. Shown in every
/// workspace (`BrowserActions.showsApplets(in:)`): the shared set, or the workspace's own when it has its own profile
/// (2026-09-30). A private workspace shows the shared set only to open (2026-10-15): no "+" (its place stays empty, so
/// the tiles sit where they do elsewhere), no Unpin, and nothing when the set is empty. Dragged narrower than the
/// narrowest sidebar, the columns that no longer fit hide and the rest grow to fill the row
/// (`AppletGrid.shownColumns`).
struct AppletsSectionView: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  /// A swipe's preview of another workspace's column: no drop frame (it would replace the real section's).
  @Environment(\.sidebarPreview) private var preview
  /// `AppletGrid.shownColumns` for the section's width, set only when it changes (not on every resize frame); the grid's
  /// places follow it too, so which tiles show and where change together.
  @State private var shownColumns: Int?
  /// `AppletGrid.fitsFourInARow` for the section's width, set only when it changes (four in a row of four have no "+").
  @State private var fitsFour = true

  var body: some View {
    if preview {
      previewBody
    } else {
      interactiveBody
    }
  }

  /// A swipe preview's applets: the exact same tiles and layout at rest, without buttons, drags, hovers, tooltips,
  /// menus or observations of live drag/badge/active-applet/palette state.
  @ViewBuilder
  private var previewBody: some View {
    let applets = app.library.applets(for: workspace)
    Group {
      if applets.isEmpty {
        AppletAddBoxPreview()
      } else {
        let places = AppletGrid.places(applets: applets.count, fitsFour: fitsFour)
        let showPlus = places > applets.count && app.actions.editsApplets(in: workspace)
        AppletGridLayout(shownColumns: shownColumns) {
          ForEach(Array(applets.enumerated()), id: \.element.id) { index, tab in
            let shown = AppletGrid.isShown(place: index, places: places, shownColumns: shownColumns)
            TabFaviconView(tab: tab, size: 18, cornerRadius: 3.8)
              .frame(maxWidth: .infinity)
              .frame(height: AppletGrid.tileHeight)
              .background { AppletTileSurface(tint: .clear) }
              .opacity(shown ? 1 : 0)
          }
          if showPlus {
            let shown = AppletGrid.isShown(place: applets.count, places: places, shownColumns: shownColumns)
            Image(systemName: "plus")
              .font(.system(size: 13, weight: .regular))
              .foregroundStyle(Color.primary.opacity(0.28))
              .frame(maxWidth: .infinity)
              .frame(height: AppletGrid.tileHeight)
              .background(AppletDashedShape(highlighted: false))
              .opacity(shown ? 1 : 0)
          } else if places > applets.count {
            Color.clear
          }
        }
      }
    }
    .onGeometryChange(for: Int?.self) { AppletGrid.shownColumns(width: $0.size.width) } action: { shownColumns = $0 }
    .onGeometryChange(for: Bool.self) { AppletGrid.fitsFourInARow(width: $0.size.width) } action: { fitsFour = $0 }
  }

  @ViewBuilder
  private var interactiveBody: some View {
    // While a tile of this set is dragged, the set as it would be with the tile at its place.
    let applets = app.sidebar.appletDrag.map { $0.projected(app.library.applets(for: workspace)) } ?? app.library.applets(for: workspace)
    let isDropTarget = app.sidebar.tabDrag?.hoveredTarget == .applets
    // A page being dragged that this set can take (none in a private workspace: it only opens the shared set).
    let dragging = app.sidebar.tabDrag.map { session in
      workspace.editableAppletScope.map { session.draggingTab.workspace?.editableAppletScope == $0 } == true
        && app.actions.canPinAsApplet(session.draggingTab)
    } ?? false
    Group {
      if applets.isEmpty {
        AppletAddBox(dragging: dragging, isDropTarget: isDropTarget, ownProfile: workspace.appletScope != .shared) {
          openPicker()
        }
          .uiAnchor("applets.add")
      } else {
        // Rows of three; four places share a row of four while they fit (`AppletGrid`, 2026-10-01).
        let room = applets.count < BrowserLibrary.maxApplets
        // The place after the applets while their last row has room (`AppletGrid.places`): the "+", empty while anything
        // is dragged in the sidebar (a page, one that can't be pinned too, a tile or a workspace) and in a private
        // workspace.
        let places = AppletGrid.places(applets: applets.count, fitsFour: fitsFour)
        let showPlus = places > applets.count && !app.sidebar.isDragging && app.actions.editsApplets(in: workspace)
        // ⌥-hold badges number the current workspace's set.
        let badged = app.commandSystem?.env.keyboard.appletBadgePlaces ?? []
        let numbered = workspace.appletScope == app.currentWorkspace?.appletScope ? badged : []
        AppletGridLayout(shownColumns: shownColumns) {
          ForEach(Array(applets.enumerated()), id: \.element.id) { index, tab in
            let shown = AppletGrid.isShown(place: index, places: places, shownColumns: shownColumns)
            // A hidden tile has no badge (nor its E2E frame).
            AppletTile(tab: tab, workspace: workspace, number: shown && numbered.contains(index) ? index + 1 : nil,
                       isDragPlaceholder: app.sidebar.appletDrag?.draggingApplet === tab)
              .appletPlace(shown: shown, e2eID: "applets.tile.\(index)")
          }
          if showPlus {
            AppletSlot { openPicker() }
              .appletPlace(shown: AppletGrid.isShown(place: applets.count, places: places, shownColumns: shownColumns),
                           e2eID: "applets.slot.0")
          } else if places > applets.count {
            Color.clear
              .allowsHitTesting(false)
          }
        }
        .overlay {
          // A dragged page is pinned anywhere over the set: one outline around all of it.
          if dragging && room {
            AppletDropOutline(isDropTarget: isDropTarget, cornerRadius: Metrics.tabRowCornerRadius + 3)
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
    .onGeometryChange(for: Bool.self) { AppletGrid.fitsFourInARow(width: $0.size.width) } action: { fitsFour = $0 }
    .background(GeometryReader { g in
      Color.clear
        .onAppear { if !preview { app.sidebar.dropFrames.applets = g.frame(in: .global) } }
        .onChange(of: g.frame(in: .global)) { _, f in if !preview { app.sidebar.dropFrames.applets = f } }
    })
    .onDisappear { if !preview { app.sidebar.dropFrames.applets = nil } }
    .uiAnchor("applets")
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
      // No tooltip either: a still pointer gets no exit as the column goes.
      .dewToolTipsHidden(!shown)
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
    // This window's open applet (more windows: the library's is the active window's).
    let active = app.activeApplet === tab && workspace === app.currentWorkspace
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
    let lit: Double = active ? 0.28 : (hovered && !app.sidebar.isDragging ? 0.14 : 0)
    // Magic with nothing lending a colour: the open one plain glass, as a page's pill (`Palette.neutralSelection`), the
    // hovered one hover's glass. `palette.accent` is read only while the tile is lit: resting tiles draw `.clear` and skip
    // Magic's redraws.
    let fill: Color = lit == 0 ? .clear
      : !palette.plainGlassSelection ? appletTint(app, palette).opacity(lit)
      : active ? palette.neutralSelection?.tile ?? .clear : palette.frameHighlight
    Button { app.actions.goToApplet(tab) } label: {
      TabFaviconView(tab: tab, size: 18, cornerRadius: 3.8)
        .frame(maxWidth: .infinity)
        .frame(height: AppletGrid.tileHeight)
        .background { AppletTileSurface(tint: fill) }
        .overlay(alignment: .bottomTrailing) {
          if let number {
            ShortcutNumberBadge(number: number)
              .e2eFrame("applets.number.\(number)")
              .transition(.opacity.combined(with: .scale(scale: 0.8)))
          }
        }
        .contentShape(shape)
        .opacity(isDragPlaceholder ? 0.35 : 1)
        // Pointer action: applet-drag
        .gesture(DragGesture(minimumDistance: 10).onChanged { _ in app.dragController.beginAppletDrag(tab) })
    }
    .buttonStyle(BouncyButtonStyle(scale: 0.95))
    // Pointer action: none — the hover look
    .onHover { hovered = $0 }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered || active)
    .dewToolTip(tab.titleForTabRow)
    // Only a favicon on the tile: VoiceOver reads the page's name.
    .accessibilityLabel(tab.titleForTabRow)
    // A page's place in the sidebar, by its id as its row's is (`tabRow.<id>`), for clients outside the app.
    .accessibilityIdentifier("appletTile.\(tab.id.uuidString)")
    // Pointer action: applet-menu
    .contextMenu {
      // Not from a private workspace (`BrowserActions.editsApplets(in:)`).
      if app.actions.editsApplets(in: workspace) {
        Button { app.actions.unpinApplet(tab, otherwise: workspace) } label: { Label("Unpin", systemImage: "pin.slash") }
      }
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

/// The dashed outline of the "+" and the empty set's box (muted foreground at ~20 %, the app's dash colour); solid while
/// hovered.
private struct AppletDashedShape: View {
  let highlighted: Bool

  var body: some View {
    RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
      .strokeBorder(Color.primary.opacity(highlighted ? 0.32 : 0.2), style: StrokeStyle(lineWidth: 1, dash: highlighted ? [] : [3, 3]))
  }
}

/// Where a dragged page is pinned, around the whole set or on the empty set's box: Main's and Side's drop area
/// (`PageDropOutline`, 2026-10-14) in the applets' tint, lit while the page is over it.
private struct AppletDropOutline: View {
  let isDropTarget: Bool
  var cornerRadius = Metrics.tabRowCornerRadius
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    PageDropOutline(color: appletTint(app, palette), isLit: isDropTarget, cornerRadius: cornerRadius)
  }
}

/// A free place: "+" opens the applet picker.
private struct AppletSlot: View {
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: "plus")
        .font(.system(size: 13, weight: .regular))
        .foregroundStyle(Color.primary.opacity(hovered ? 0.5 : 0.28))
        .frame(maxWidth: .infinity)
        .frame(height: AppletGrid.tileHeight)
        .background(AppletDashedShape(highlighted: hovered))
        .contentShape(Rectangle())
    }
    .buttonStyle(BouncyButtonStyle(scale: 0.95))
    // Pointer action: none — the hover look
    .onHover { hovered = $0 }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
    .dewToolTip("Add a pinned page")
    .accessibilityLabel("Add a pinned page")
  }
}

/// No applet yet: one dashed box, "Add applets +" over "or drag a page here to pin it" (say pages can be
/// dragged there too); narrower, the second line's short form, then "Add applets +", then only the "+" (like a narrow page
/// row's title). While a page that can be pinned is dragged, it's the page's drop area (`AppletDropOutline`).
private struct AppletAddBox: View {
  let dragging: Bool
  let isDropTarget: Bool
  /// The workspace has its own profile, so its own applets.
  let ownProfile: Bool
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      let plus = Image(systemName: "plus").font(.system(size: 12, weight: .regular))
      let add = HStack(spacing: 6) {
        Text("Add pinned pages")
        plus
      }
      ViewThatFits(in: .horizontal) {
        VStack(spacing: 1) {
          add
          Text("or drag a page here to pin it").font(.system(size: 11))
        }
        VStack(spacing: 1) {
          add
          Text("or drag a page here").font(.system(size: 11))
        }
        add
        plus
      }
      .font(.system(size: 13))
      .foregroundStyle(Color.primary.opacity(hovered || isDropTarget ? 0.6 : 0.38))
      .frame(maxWidth: .infinity)
      .frame(height: AppletGrid.tileHeight)
      .background {
        if dragging { AppletDropOutline(isDropTarget: isDropTarget) } else { AppletDashedShape(highlighted: hovered) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(BouncyButtonStyle(scale: 0.98))
    // Pointer action: none — the hover look
    .onHover { hovered = $0 }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
    .dewToolTip(ownProfile ? "Pin pages for this workspace (it has its own profile, so its own pinned pages)"
                           : "Pin pages at the top of the sidebar, one click away")
  }
}

/// Read-only empty applets box for swipe previews (matches `AppletAddBox` at rest with zero interactive overhead).
private struct AppletAddBoxPreview: View {
  var body: some View {
    let plus = Image(systemName: "plus").font(.system(size: 12, weight: .regular))
    let add = HStack(spacing: 6) {
      Text("Add pinned pages")
      plus
    }
    ViewThatFits(in: .horizontal) {
      VStack(spacing: 1) {
        add
        Text("or drag a page here to pin it").font(.system(size: 11))
      }
      VStack(spacing: 1) {
        add
        Text("or drag a page here").font(.system(size: 11))
      }
      add
      plus
    }
    .font(.system(size: 13))
    .foregroundStyle(Color.primary.opacity(0.38))
    .frame(maxWidth: .infinity)
    .frame(height: AppletGrid.tileHeight)
    .background(AppletDashedShape(highlighted: false))
  }
}
