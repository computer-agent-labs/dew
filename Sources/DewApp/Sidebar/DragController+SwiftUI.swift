import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of DragController (DragController.swift): the drag previews and the panel that carries them, and the
// rows' drag source. Kept apart so the AppKit twin shares the drag logic and draws its own.

extension DragController {
  func showPanel(for subject: PreviewSubject, in window: NSWindow) {
    let size: CGSize
    let cursorOffsetFromTop: CGFloat
    let view: AnyView
    switch subject {
    case .tab(let session):
      // Sized by the preview's layout so the badge, the stacked card and the shadows stay inside the panel.
      let rowWidth = TabDragPreviewLayout.rowWidth(sidebarWidth: app.layout.savedLeftPanelWidth)
      size = TabDragPreviewLayout.panelSize(rowWidth: rowWidth)
      cursorOffsetFromTop = TabDragPreviewLayout.cursorOffsetFromTop
      view = AnyView(TabDragPreviewView(session: session, width: rowWidth))
    case .folder(let session, let title, let icon, let fallback, let open):
      // The folder's or divider's row card, the stack and its pages' count.
      let rowWidth = TabDragPreviewLayout.rowWidth(sidebarWidth: app.layout.savedLeftPanelWidth)
      size = TabDragPreviewLayout.panelSize(rowWidth: rowWidth)
      cursorOffsetFromTop = TabDragPreviewLayout.cursorOffsetFromTop
      view = AnyView(FolderDragPreviewView(session: session, title: title, icon: icon, fallback: fallback, open: open,
                                                   width: rowWidth))
    case .workspace(let ws):
      size = CGSize(width: max(Metrics.workspaceTileSize + 20, 190), height: 175)
      cursorOffsetFromTop = 18
      view = AnyView(WorkspaceDragPreviewView(workspace: ws))
    case .applet(let tab):
      // The tile as wide as it is in the grid; the panel leaves room for its shadow.
      let applets = tab.appletScope.map { app.library.applets(in: $0) } ?? []
      let place = applets.firstIndex(of: tab) ?? 0
      let width = app.sidebar.dropFrames.applets.map { section -> CGFloat in
        let places = AppletGrid.places(applets: applets.count, width: section.width)
        return AppletGrid.frames(places: places, width: section.width).dropFirst(place).first?.width ?? 72
      } ?? 72
      size = CGSize(width: width + 40, height: AppletGrid.tileHeight + 40)
      cursorOffsetFromTop = 20 + AppletGrid.tileHeight / 2
      view = AnyView(AppletDragPreviewView(tab: tab, width: width))
    }
    // One panel for the app's lifetime: creating a window per drag cost several ms at drag start.
    let panel = reusablePanel ?? DragPreviewPanel()
    reusablePanel = panel
    // In the window's appearance, not the Mac's: a workspace tile dragged out of a dark window (Dark theme, Magic on a
    // dark page, incognito) on a light Mac had dark glyphs over its dark tint.
    let scheme = app.palette.resolvedColorScheme
    panel.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    panel.show(AnyView(view.environment(app).environment(app.palette).environment(\.colorScheme, scheme).sidebarAnimationPolicy(app)),
               size: size, cursorOffsetFromTop: cursorOffsetFromTop)
    panel.orderFront(nil)
    self.panel = panel
  }
}

/// Today's drag preview panel: the preview in SwiftUI, in the shared panel (`DragPreviewPanelBase`, DragController.swift)
/// that follows the cursor and plays the gulp into a closed folder.
final class DragPreviewPanel: DragPreviewPanelBase {
  private let hosting = NSHostingView(rootView: AnyView(EmptyView()))
  /// The preview's size while it's swallowed by a closed folder, in the SwiftUI arm (`stepScale`).
  private let scale = GulpScale()

  override init() {
    super.init()
    hosting.sizingOptions = []
    install(hosting)
  }

  func show(_ content: AnyView, size: NSSize, cursorOffsetFromTop: CGFloat) {
    prepareShow(size: size, cursorOffsetFromTop: cursorOffsetFromTop)
    let anchor = UnitPoint(x: 0.5, y: size.height > 0 ? cursorOffsetFromTop / size.height : 0.5)
    hosting.rootView = AnyView(GulpScaled(scale: scale, anchor: anchor) {
      content.frame(width: size.width, height: size.height, alignment: .top)
    })
  }

  /// Drops the preview (and the drag session it references) once hidden.
  override func clear() { hosting.rootView = AnyView(EmptyView()) }

  /// The SwiftUI arm's steps rescale the preview's SwiftUI.
  override func stepScaleChanged() { scale.value = stepScale }
}

/// The drag preview's size, shrunk as a closed folder swallows it in the SwiftUI arm (`DragPreviewPanelBase.stepGulp`).
@MainActor
@Observable
private final class GulpScale { var value: CGFloat = 1 }

private struct GulpScaled<Content: View>: View {
  let scale: GulpScale
  let anchor: UnitPoint
  @ViewBuilder let content: Content
  var body: some View { content.scaleEffect(scale.value, anchor: anchor) }
}

/// Starts a tab drag from a row (apply to the row's button LABEL, like the old `.drag(item:)`).
struct TabDragSourceModifier: ViewModifier {
  let tab: BrowserTab
  @Environment(AppState.self) private var app
  func body(content: Content) -> some View {
    // Pointer action: page-drag, page-drag-pair, page-drag-to-workspace, page-drag-lock, page-drag-split, page-drag-applets, page-drag-new-workspace, page-drag-out
    content.gesture(DragGesture(minimumDistance: 10).onChanged { _ in
      app.dragController.beginTabDrag(tab)
    })
  }
}

extension View {
  func tabDragSource(_ tab: BrowserTab) -> some View { modifier(TabDragSourceModifier(tab: tab)) }
}
