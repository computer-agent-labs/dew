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
/// The layer sits beside the root hosting view, in the window's frame view right above it, and is made by the window's
/// controller, outside any SwiftUI update. A hosting view made during the root's update (a representable's
/// `makeNSView`, whatever it was put in, even moved out to the frame view) still laid the root out on every toast change,
/// one root layout per progress write (the toast layer test on a test Mac, 16 Nov); made here, none (0 for 120).
@MainActor
enum ToastLayer {
  /// Puts a toast layer above `content` (the window's root hosting view) in its frame view, on its frame.
  static func install(above content: NSView, app: AppState) -> ToastHostingView? {
    guard !AppState.toastsInRoot, let frameView = content.superview else { return nil }
    let hitArea = ToastHitBox()
    let host = ToastHostingView(rootView: ToastLayerRoot(app: app, hitArea: hitArea))
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.hitArea = hitArea
    host.isShown = { [weak app] in app?.isKeyWindow == true }
    host.frame = content.frame
    host.autoresizingMask = [.width, .height]
    host.identifier = .dewLayerOverContent   // the engine asks it what a page's mouse event is over
    frameView.addSubview(host, positioned: .above, relativeTo: content)
    return host
  }
}

/// The toast layer's root view: what the root drew for the stack, with the environment the root gives it (the app, its
/// palette and library, the colour scheme the root prefers, the animation policy).
struct ToastLayerRoot: View {
  let app: AppState
  let hitArea: ToastHitBox

  var body: some View {
    ToastStackView()
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
      .opacity(app.isKeyWindow ? 1 : 0)
      // The root animates its key-window dimming on this curve; its transaction doesn't reach another hosting view.
      .animationWrapper(.easeInOut(duration: 0.2), value: app.isKeyWindow)
      .coordinateSpace(.named(ToastHitArea.coordinateSpace))
      .onPreferenceChange(ToastHitArea.Key.self) { [hitArea] rects in
        MainActor.assumeIsolated { hitArea.rects = rects }
      }
      .environment(\.colorScheme, app.showsWelcomeCard ? app.palette.signInColorScheme : app.palette.resolvedColorScheme)
      .sidebarAnimationPolicy(app)
      .environment(app)
      .environment(app.palette)
      .environment(app.library)
      #if DEW_MAX_GLASS
      .maxGlassHostState(app.maxGlassHost)   // the window's wallpaper state, which the root's environment gives its glass
      #endif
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
