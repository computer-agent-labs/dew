import DewCore
import SwiftUI

/// The main window's toast stack in its own `NSHostingView`, drawn over the window's root view.
///
/// Inside the root hosting view every toast change (posted, dismissed, a download's progress, the hover fan-out) ran the
/// root's layout, hover hit-testing and display-list passes over the whole shell;
/// here that work stays proportional to the stack. The look and motion are the same: full window, the stack at the bottom
/// centre, fading with the window's key state on the root's curve (easeInOut 0.2 s). The view takes clicks and hover only
/// on a card or the "Clear all" capsule (`ToastHitArea`); beside them they reach what's under it, as before.
/// `DEW_TOASTS_IN_ROOT=1` keeps the stack in the root (`AppState.toastsInRoot`).
///
/// The layer's hosting view is not in the root's view tree: a hosting view anywhere inside it (as a representable's view,
/// or inside a plain view that is one) still laid out the root on every toast change, one root layout per progress write
/// (the toast layer test on a test Mac, 16 Nov; SwiftUI's `AppKitPlatformViewHost` invalidating the root's layout). So
/// this representable is only an anchor in the root: it puts the hosting view in the window's frame view, just above the
/// root hosting view (the content view), keeps its frame on the content view's, and hands it the root's colour scheme and
/// animation policy. With the layer there, the root doesn't lay out for a toast (0 for 120 writes).
struct ToastLayerHost: NSViewRepresentable {
  let app: AppState
  let windowSize: CGSize
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy

  private func root(_ hitArea: ToastHitBox) -> ToastLayerRoot {
    ToastLayerRoot(app: app, windowSize: windowSize, colorScheme: colorScheme, animationPolicy: animationPolicy, hitArea: hitArea)
  }

  func makeCoordinator() -> ToastHitBox { ToastHitBox() }

  func makeNSView(context: Context) -> ToastLayerAnchor {
    let host = ToastHostingView(rootView: root(context.coordinator))
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.hitArea = context.coordinator
    host.isShown = { [weak app] in app?.isKeyWindow == true }
    return ToastLayerAnchor(host: host)
  }

  func updateNSView(_ anchor: ToastLayerAnchor, context: Context) {
    anchor.host.rootView = root(context.coordinator)
    anchor.placeHost()
  }

  static func dismantleNSView(_ anchor: ToastLayerAnchor, coordinator: ToastHitBox) {
    anchor.host.removeFromSuperview()
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: ToastLayerAnchor, context: Context) -> CGSize? { windowSize }
}

/// `ToastLayerHost`'s view in the root: draws nothing and takes no click. It keeps the toast layer's hosting view in its
/// window's frame view, right above the content view and on its frame (the root lays it out at the window's size, so a
/// resize or full screen reaches it), and takes the layer out when it leaves the window.
final class ToastLayerAnchor: NSView {
  let host: ToastHostingView

  init(host: ToastHostingView) {
    self.host = host
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    placeHost()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    placeHost()
  }

  /// Above the content view in its frame view, on its frame; out of the window when the anchor is.
  func placeHost() {
    guard let content = window?.contentView, let frameView = content.superview else {
      host.removeFromSuperview()
      return
    }
    if host.superview !== frameView {
      frameView.addSubview(host, positioned: .above, relativeTo: content)
    }
    if host.frame != content.frame { host.frame = content.frame }
  }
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

  /// The toast layer in `view`'s tree (the window's frame view), if it has one (tests).
  static func find(in view: NSView) -> ToastHostingView? {
    if let host = view as? ToastHostingView { return host }
    for subview in view.subviews {
      if let host = find(in: subview) { return host }
    }
    return nil
  }
}
