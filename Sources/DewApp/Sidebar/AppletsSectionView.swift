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
/// workspace's own when it has its own profile (2026-09-30).
struct AppletsSectionView: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  /// The grid's width as laid out (whether four tiles fit in a row decides where a dragged page can go).
  @State private var width: CGFloat?

  static let tileHeight = AppletGrid.tileHeight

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
        let showDropSlot = dragging && room && AppletGrid.dropSlotKeepsRows(applets: applets.count, width: width ?? 0)
        // ⌥-hold badges number the current workspace's set.
        let badged = app.commandSystem?.env.keyboard.appletBadgePlaces ?? []
        let numbered = workspace.appletScope == app.currentWorkspace?.appletScope ? badged : []
        AppletGridLayout {
          ForEach(Array(applets.enumerated()), id: \.element.id) { index, tab in
            AppletTile(tab: tab, workspace: workspace, number: numbered.contains(index) ? index + 1 : nil,
                       isDragPlaceholder: app.sidebar.appletDrag?.draggingApplet === tab)
              .e2eFrame("applets.tile.\(index)")
          }
          if showPlus {
            AppletSlot(isDropTarget: false) { openPicker() }
              .e2eFrame("applets.slot.0")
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
    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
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
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? 247
    return CGSize(width: width, height: AppletGrid.height(places: subviews.count, width: width))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (frame, subview) in zip(AppletGrid.frames(places: subviews.count, width: bounds.width), subviews) {
      subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
    }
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
        .frame(height: AppletsSectionView.tileHeight)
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
    .pointerStyle(active ? nil : .link)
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
    .background(GeometryReader { g in
      Color.clear
        .onAppear { app.sidebar.dropFrames.appletTiles[tab.id] = g.frame(in: .global) }
        .onChange(of: g.frame(in: .global)) { _, f in app.sidebar.dropFrames.appletTiles[tab.id] = f }
    })
    .onDisappear { app.sidebar.dropFrames.appletTiles[tab.id] = nil }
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
      .frame(width: width, height: AppletsSectionView.tileHeight)
      .background { AppletTileSurface(tint: appletTint(app, palette).opacity(0.14)) }
      .padding(.top, 20)
  }
}

/// An applet's tile: a light chip; a 0.75 pt light just inside the edge
/// from the bottom-right corner, up the right side and along the top to the top-left corner (fading in and out at its
/// ends), 1.2 pt around the top-right corner; and a very soft shadow outside the chip only, shifted down and a little
/// right (none on the top edge; clipped to the outside so it doesn't show through the translucent chip). The chip takes
/// `tint` (the open applet's selection tint, half of it on hover). 10 pt corners (the page rows').
private struct AppletTileSurface: View {
  let tint: Color
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
    ZStack {
      shape.fill(Color.black.opacity(dark ? 0.45 : 0.10))
        .blur(radius: 1.5)
        .offset(x: 0.75, y: 1.25)
        .mask {
          Rectangle().padding(-8)
            .overlay(shape.fill(Color.black).blendMode(.destinationOut))
            .compositingGroup()
        }
      shape.fill(Color.white.opacity(dark ? 0.06 : 0.42))
      shape.fill(tint)
      let peak = dark ? 0.2 : 0.9
      // The light: even up the right side and along the top, fading out inside the two corners it ends in. Drawn as its
      // own line with linear / radial shading (an angular-gradient mask rendered differently on screen than off screen).
      AppletLightPath(radius: Metrics.tabRowCornerRadius, inset: 0.375)
        .stroke(LinearGradient(stops: [
          .init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(peak * 0.85), location: 0.09),
          .init(color: .white.opacity(peak), location: 0.75), .init(color: .white.opacity(peak * 0.85), location: 0.9),
          .init(color: .white.opacity(peak * 0.25), location: 1),
        ], startPoint: .topLeading, endPoint: .bottomTrailing), style: StrokeStyle(lineWidth: 0.75, lineCap: .round))
      // A touch thicker around the top-right corner.
      AppletLightPath(radius: Metrics.tabRowCornerRadius, inset: 0.6, cornerOnly: true)
        .stroke(RadialGradient(colors: [.white.opacity(peak), .white.opacity(0)], center: .topTrailing, startRadius: 4, endRadius: 12),
                style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
    }
  }
}

/// The tile's inner light line (start at the bottom-right corner, stop at the top-left one): from the middle of the
/// bottom-right corner's curve, up the right side, around the top-right corner, along the top, to the middle of the
/// top-left corner's curve; `cornerOnly`: just the top-right corner's curve (the slight thickening).
private struct AppletLightPath: Shape {
  var radius: CGFloat
  var inset: CGFloat
  var cornerOnly = false

  func path(in rect: CGRect) -> Path {
    let r = rect.insetBy(dx: inset, dy: inset)
    let cr = max(0, min(radius - inset, r.width / 2, r.height / 2))
    var p = Path()
    let topRight = CGPoint(x: r.maxX - cr, y: r.minY + cr)
    if cornerOnly {
      p.addArc(center: topRight, radius: cr, startAngle: .degrees(10), endAngle: .degrees(-100), clockwise: true)
      return p
    }
    p.addArc(center: CGPoint(x: r.maxX - cr, y: r.maxY - cr), radius: cr, startAngle: .degrees(45), endAngle: .degrees(0), clockwise: true)
    p.addLine(to: CGPoint(x: r.maxX, y: r.minY + cr))
    p.addArc(center: topRight, radius: cr, startAngle: .degrees(0), endAngle: .degrees(-90), clockwise: true)
    p.addLine(to: CGPoint(x: r.minX + cr, y: r.minY))
    p.addArc(center: CGPoint(x: r.minX + cr, y: r.minY + cr), radius: cr, startAngle: .degrees(-90), endAngle: .degrees(-135), clockwise: true)
    return p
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
        .frame(height: AppletsSectionView.tileHeight)
        .background(AppletDashedShape(highlighted: hovered, isDropTarget: isDropTarget))
        .contentShape(Rectangle())
    }
    .buttonStyle(BouncyButtonStyle(scale: 0.95))
    .onHover { hovered = $0 }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
    .help("Add an applet")
  }
}

/// No applet yet: one dashed box, "Add applets +".
private struct AppletAddBox: View {
  let isDropTarget: Bool
  /// The workspace has its own profile, so its own applets.
  let ownProfile: Bool
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Text("Add applets")
        Image(systemName: "plus").font(.system(size: 12, weight: .regular))
      }
      .font(.system(size: 13))
      .foregroundStyle(Color.primary.opacity(hovered ? 0.6 : 0.38))
      .frame(maxWidth: .infinity)
      .frame(height: AppletsSectionView.tileHeight)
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
