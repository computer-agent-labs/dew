import DewCore
import SwiftUI

/// The main window's toast stack in its own `NSHostingView`, placed where the stack sits in the window's root view (as
/// `CommandModalLayerHost` does for the command modals).
///
/// Inside the root hosting view every toast change (posted, dismissed, a download's progress, the hover fan-out) ran the
/// root's layout, hover hit-testing and display-list passes over the whole shell;
/// here that work stays proportional to the stack. The look and motion are the same: full window, the stack at the bottom
/// centre, fading with the window's key state on the root's curve (easeInOut 0.2 s). The view takes clicks and hover only
/// on a card or the "Clear all" capsule (`ToastHitArea`); beside them they reach what's under it, as before.
/// `DEW_TOASTS_IN_ROOT=1` keeps the stack in the root (`AppState.toastsInRoot`).
struct ToastLayerHost: NSViewRepresentable {
  let app: AppState
  let windowSize: CGSize
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy

  private func root(_ hitArea: ToastHitBox) -> ToastLayerRoot {
    ToastLayerRoot(app: app, windowSize: windowSize, colorScheme: colorScheme, animationPolicy: animationPolicy, hitArea: hitArea)
  }

  func makeCoordinator() -> ToastHitBox { ToastHitBox() }

  func makeNSView(context: Context) -> ToastHostingView {
    let view = ToastHostingView(rootView: root(context.coordinator))
    view.sizingOptions = []
    view.safeAreaRegions = []
    view.hitArea = context.coordinator
    view.isShown = { [weak app] in app?.isKeyWindow == true }
    return view
  }

  func updateNSView(_ view: ToastHostingView, context: Context) {
    view.rootView = root(context.coordinator)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: ToastHostingView, context: Context) -> CGSize? { windowSize }
}

/// `ToastLayerHost`'s root view: what the root drew for the stack, with the environment the stack reads forwarded (the
/// app, its palette and library, colour scheme, animation policy).
struct ToastLayerRoot: View {
  let app: AppState
  let windowSize: CGSize
  let colorScheme: ColorScheme
  let animationPolicy: AnimationPolicy
  let hitArea: ToastHitBox

  var body: some View {
    ToastStackView()
      .frame(width: windowSize.width, height: windowSize.height, alignment: .bottom)
      .opacity(app.isKeyWindow ? 1 : 0)
      // The root animates its key-window dimming on this curve; its transaction doesn't reach another hosting view.
      .animationWrapper(.easeInOut(duration: 0.2), value: app.isKeyWindow)
      .coordinateSpace(.named(ToastHitArea.coordinateSpace))
      .onPreferenceChange(ToastHitArea.Key.self) { [hitArea] rects in
        MainActor.assumeIsolated { hitArea.rects = rects }
      }
      .environment(app)
      .environment(app.palette)
      .environment(app.library)
      .environment(\.colorScheme, colorScheme)
      .environment(\.animationPolicy, animationPolicy)
      .ignoresSafeArea()
  }
}

/// The toast layer's hit area: the frames `ToastHitArea.Key` reports (top-left origin, the layer's coordinate space).
/// Written from the layer's SwiftUI graph, read by its hosting view's hit test; not observed, so it draws nothing.
@MainActor
final class ToastHitBox {
  var rects: [CGRect] = []
}

/// Takes clicks and hover only inside the stack's cards and "Clear all" capsule (`hitArea`, in its own coordinates,
/// top-left origin); elsewhere it's transparent, so the page, the sidebar and the shell's controls under it get them.
final class ToastHostingView: NSHostingView<ToastLayerRoot> {
  var hitArea = ToastHitBox()
  /// The stack is drawn (the window is key): hidden at opacity 0 in a window behind, it takes no click there, as in the
  /// root, where SwiftUI hit-tests no fully transparent view.
  var isShown: () -> Bool = { true }
  /// Layout passes of the toast layer (perf harness: what the root's `SidebarCellCounters.rootLayouts` no longer counts).
  static var layouts = 0

  override func layout() {
    super.layout()
    Self.layouts += 1
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let rects = hitArea.rects
    guard !rects.isEmpty, isShown() else { return nil }
    var local = convert(point, from: superview)
    if !isFlipped { local.y = bounds.height - local.y }
    guard rects.contains(where: { $0.contains(local) }) else { return nil }
    return super.hitTest(point)
  }

  /// The toast layer in `view`'s tree (the window's content view), if it has one (tests).
  static func find(in view: NSView) -> ToastHostingView? {
    if let host = view as? ToastHostingView { return host }
    for subview in view.subviews {
      if let host = find(in: subview) { return host }
    }
    return nil
  }
}
