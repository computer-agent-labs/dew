import DewCore
import SwiftUI

/// The main window's UI-track modals (`ModalLayer`: Peek, the pages' questions and prompts, pop-ups, What's New, the
/// agents' questions, the setup preview) in their own `NSHostingView`, beside the window's root view (as `CommandLayer`
/// does for the command modals and `ToastLayer` for the toasts).
///
/// Inside the root hosting view every change in a modal (Peek's eye opening, its find bar, a pop-up's size, a prompt's
/// field) ran the root's layout, hover hit-testing and display-list passes over the whole shell; here that work stays
/// proportional to the modal. The look and motion are the same: the layer
/// is the window's size at its top-left, Peek's own springs run in it, and the cards behind a Peek still shrink in the
/// root. The layer's `.transition(.opacity)` runs only in an animated transaction, as in the root: a present isn't
/// animated, so a prompt still pops in at once. Only what the modals read is forwarded (the app, its palette and library,
/// colour scheme, animation policy), not a copy of the whole environment: a copy taken before an assistive app asked
/// keeps SwiftUI's "no assistive app" state and hides the layer from VoiceOver.
///
/// The root's animations don't reach another hosting view, so the layer applies the same set (`ShellAnimations`, and a
/// focus-mode toggle's curve) to the shell geometry it works out itself from the same state: a Peek follows the cards
/// behind it as they move.
///
/// The layer's hosting view is made by the window's controller (`ModalLayer.install`), outside any SwiftUI update, and
/// sits beside the root in the window's frame view, right under the command layer (Lazy Search opens over a Peek) and
/// over everything the root draws (the theme picker, an extension's pop-up), as it did in the root. A hosting view made
/// during the root's update (a representable's `makeNSView`, as the toast layer found) shares the root's updates
/// wherever it is put, and one made outside it but held in a slot in the root's tree still did: every change in a modal
/// laid the root out too, as many root layouts as layer layouts (Peek's find bar on a test Mac: 28-30 root layouts with
/// either, 28-31 with `DEW_PEEK_IN_ROOT=1`). The inactive window's dim, over the root before, is drawn in the command
/// layer above this one (`WindowDimInCommandLayer`), so a Peek in an inactive window is dimmed as before; the "what's under
/// the pointer" checks hit-test from the frame view, as a click goes.
///
/// While no modal shows the view takes no click or hover; while one shows it takes them all (the backdrop covers the
/// window), except over the shown sidebar under a page's question (`ModalLayer.clickThrough`) beside its card
/// (`ModalCardArea`), as in the root.
/// `DEW_PEEK_IN_ROOT=1` (also on with `DEW_COMMAND_LAYER_IN_ROOT=1` and the ladder) keeps the layer in the root
/// (`AppState.peekInRoot`).
extension ModalLayer {
  /// Puts the modal layer right above `anchor` (or `content`, the window's root hosting view) in its frame view,
  /// on `content`'s frame: under the command and toast layers.
  @MainActor static func install(above content: NSView, relativeTo anchor: NSView? = nil, app: AppState) -> ModalLayerHostingView? {
    guard !AppState.peekInRoot, let frameView = content.superview, let host = ModalLayerHostingView.make(app: app) else { return nil }
    host.frame = content.frame
    host.autoresizingMask = [.width, .height]
    host.identifier = .dewLayerOverContent   // the engine asks it what a page's mouse event is over (Peek's page)
    frameView.addSubview(host, positioned: .above, relativeTo: anchor ?? content)
    return host
  }
}

/// The modal layer's root view: what the root drew for the layer (`ModalLayer` with its tooltip layer), on the shell's
/// geometry worked out as the root does, with the environment the modals read (the app, its palette and library, the
/// colour scheme the root prefers, the animation policy).
struct ModalLayerRoot: View {
  let app: AppState
  let cards: ModalCardBox

  var body: some View {
    ZStack(alignment: .topLeading) {
      if !app.requiresSignIn, app.cards.windowTop != nil {
        GeometryReader { proxy in
          let geometry = ShellGeometry(ShellGeometry.Input(app: app, size: proxy.size))
          let motion = ShellMotionValues(geo: geometry, app: app)
          ModalLayer(geometry: geometry)
            .dewToolTipLayer(.modal)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .coordinateSpace(.named(ModalCardArea.coordinateSpace))
            // The root's `.transaction` override for a focus-mode toggle doesn't reach here: its curve, innermost, as there.
            .animationWrapper(.slowSmooth, value: app.focus.focusMode)
            // Not keyed to the window's key state: the whole-root animations switch turns `peekInRoot` on.
            .modifier(ShellAnimations(values: motion))
        }
      }
    }
    .onPreferenceChange(ModalCardArea.Key.self) { [cards] rects in
      MainActor.assumeIsolated { cards.rects = rects }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .environment(\.colorScheme, app.showsWelcomeCard ? app.palette.signInColorScheme : app.palette.resolvedColorScheme)
    .sidebarAnimationPolicy(app)
    .environment(app)
    .environment(app.palette)
    .environment(app.library)
    .maxGlassHostState(app.maxGlassHost)   // the window's wallpaper state, which the root's environment gives its glass
    .ignoresSafeArea()
  }
}

/// Where a page's question card lies (`PresentedModalView` in `ModalLayer`), in the layer's coordinate space: over the
/// sidebar a click goes through to (`ModalLayer.clickThrough`), the card still takes it, as it did above the backdrop's
/// hole in the root.
enum ModalCardArea {
  static let coordinateSpace = "dew.modalLayer"

  struct Key: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value.append(contentsOf: nextValue()) }
  }
}

/// The frames `ModalCardArea.Key` reports, written from the layer's SwiftUI graph and read by its hit test; not observed.
@MainActor
final class ModalCardBox {
  var rects: [CGRect] = []
}

/// Takes clicks and hover only while a UI-track modal shows, and then not over the part a click goes through to
/// (`clickThrough`, top-left window coordinates; nil: no modal) unless a card lies there (`cards`).
final class ModalLayerHostingView: NSHostingView<ModalLayerRoot> {
  var clickThrough: () -> CGRect? = { nil }
  var cards = ModalCardBox()
  /// Layout passes of the modal layer (perf harness: what the root's `SidebarCellCounters.rootLayouts` no longer counts).
  static var layouts = 0

  /// The window's modal layer for `app` (`MainWindowController`, outside any SwiftUI update); nil with
  /// `DEW_PEEK_IN_ROOT=1`.
  @MainActor static func make(app: AppState) -> ModalLayerHostingView? {
    guard !AppState.peekInRoot else { return nil }
    let cards = ModalCardBox()
    let view = ModalLayerHostingView(rootView: ModalLayerRoot(app: app, cards: cards))
    view.sizingOptions = []
    view.safeAreaRegions = []
    view.cards = cards
    view.clickThrough = { [weak app, weak view] in
      guard let app, !app.requiresSignIn, let modal = app.cards.windowTop else { return nil }
      guard let view else { return .zero }
      let geometry = ShellGeometry(ShellGeometry.Input(app: app, size: view.bounds.size))
      return ModalLayer.clickThrough(modal, geometry: geometry, app: app)
    }
    return view
  }

  override func layout() {
    super.layout()
    Self.layouts += 1
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let through = clickThrough() else { return nil }
    if lets(convert(point, from: superview), through: through) { return nil }
    return super.hitTest(point)
  }

  /// A click at `windowPoint` goes through the modal shown to what's under it (the shown sidebar under a page's
  /// question, beside its card); false with no modal. The root's hover asks it too (`RootHostingView`).
  func letsThrough(windowPoint: NSPoint) -> Bool {
    guard let through = clickThrough() else { return false }
    return lets(convert(windowPoint, from: nil), through: through)
  }

  /// `point` (this view's coordinates) is in `through` and on no card. Rectangles only: no SwiftUI hit test.
  private func lets(_ point: NSPoint, through: CGRect) -> Bool {
    guard !through.isEmpty else { return false }
    var local = point
    if !isFlipped { local.y = bounds.height - local.y }
    return through.contains(local) && !cards.rects.contains { $0.contains(local) }
  }

  /// The modal layer in `view`'s tree (the window's frame view), if it has one (tests).
  static func find(in view: NSView) -> ModalLayerHostingView? {
    if let host = view as? ModalLayerHostingView { return host }
    for subview in view.subviews {
      if let host = find(in: subview) { return host }
    }
    return nil
  }
}
