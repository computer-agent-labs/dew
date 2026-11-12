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

/// Borderless, non-activating floating panel that follows the cursor.
final class DragPreviewPanel: NSPanel {
  private let hosting = NSHostingView(rootView: AnyView(EmptyView()))
  /// The preview's size while it's swallowed by a closed folder (`gulp`).
  private let scale = GulpScale()
  /// Bumped by each `show` and `gulp`: a gulp's end hides only the preview it was for.
  private var generation = 0
  private var gulpTask: Task<Void, Never>?

  init() {
    super.init(contentRect: NSRect(origin: .zero, size: NSSize(width: 190, height: 175)),
               styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
    isFloatingPanel = true
    level = .floating
    collectionBehavior.insert(.fullScreenAuxiliary)
    hidesOnDeactivate = true
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    ignoresMouseEvents = true
    // No window fade: a reused panel's orderOut otherwise ran a ~0.5 s synchronous fade at every drop.
    animationBehavior = .none
    hosting.sizingOptions = []
    contentView = hosting
  }

  /// Distance from the panel's top edge down to the cursor (see `follow`).
  private var cursorOffsetFromTop: CGFloat = 18

  func show(_ content: AnyView, size: NSSize, cursorOffsetFromTop: CGFloat) {
    generation += 1
    gulpTask?.cancel()
    gulpTask = nil
    scale.value = 1
    alphaValue = 1
    self.cursorOffsetFromTop = cursorOffsetFromTop
    if frame.size != size { setContentSize(size) }
    let anchor = UnitPoint(x: 0.5, y: size.height > 0 ? cursorOffsetFromTop / size.height : 0.5)
    hosting.rootView = AnyView(GulpScaled(scale: scale, anchor: anchor) {
      content.frame(width: size.width, height: size.height, alignment: .top)
    })
  }

  /// Swallowed by a closed folder (the drop-in, `FolderDropIn`): the preview shrinks into the folder's icon (`target`,
  /// on screen, read at each frame), faster as it goes; whole until the last stretch, where it fades. Then hidden.
  func gulp(into target: @escaping @MainActor @Sendable () -> CGPoint?, duration: TimeInterval, landsAt: Double,
            landed: @escaping @MainActor @Sendable () -> Void) {
    generation += 1
    let current = generation
    let origin = frame.origin
    let cursor = CGPoint(x: frame.midX, y: frame.maxY - cursorOffsetFromTop)
    gulpTask?.cancel()
    gulpTask = Task { @MainActor [weak self] in
      var end = target() ?? cursor
      // Its own clock, a frame at most per step: the drop's own work (the list rebuilt) can hold the main thread for a few
      // frames, and the gulp waits instead of jumping ahead.
      var elapsed = 0.0
      var last: Double?
      var hasLanded = false
      defer { if !hasLanded { landed() } }
      while !Task.isCancelled {
        guard let panel = self, panel.generation == current else { return }
        let now = CACurrentMediaTime()
        elapsed += min(now - (last ?? now), 1.0 / 60)
        last = now
        let t = min(1, elapsed / duration)
        if let point = target() { end = point }
        // Drawn in: slow at first, quickening into the icon.
        let e = t * t
        panel.setFrameOrigin(NSPoint(x: origin.x + (end.x - cursor.x) * e, y: origin.y + (end.y - cursor.y) * e))
        panel.scale.value = 1 - 0.88 * e
        panel.alphaValue = t < 0.6 ? 1 : max(0, 1 - (t - 0.6) / 0.4)
        if t >= landsAt && !hasLanded {
          hasLanded = true
          landed()
        }
        if t >= 1 {
          panel.orderOut(nil)
          panel.clear()
          panel.alphaValue = 1
          panel.scale.value = 1
          return
        }
        try? await Task.sleep(for: .milliseconds(8))
      }
    }
  }

  /// Drops the preview (and the drag session it references) once hidden.
  func clear() { hosting.rootView = AnyView(EmptyView()) }
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  /// Preview centred horizontally on the cursor, hanging down from it: the panel's top edge is `cursorOffsetFromTop`
  /// above the cursor (a tab row's vertical midpoint on the cursor, like the old `mouse − (w/2, h − 18)`).
  func follow(_ screenPoint: CGPoint) {
    setFrameOrigin(NSPoint(x: screenPoint.x - frame.width / 2, y: screenPoint.y - frame.height + cursorOffsetFromTop))
  }
}

/// The drag preview's size, shrunk as a closed folder swallows it (`DragPreviewPanel.gulp`).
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
    content.gesture(DragGesture(minimumDistance: 10).onChanged { _ in
      app.dragController.beginTabDrag(tab)
    })
  }
}

extension View {
  func tabDragSource(_ tab: BrowserTab) -> some View { modifier(TabDragSourceModifier(tab: tab)) }
}
