import DewCore
import SwiftUI

/// The main window's UI-track modals (`ModalLayer`: Peek, the pages' questions and prompts, pop-ups, What's New, the
/// agents' questions, the setup preview) in their own `NSHostingView`, placed where the layer sits in the window's root
/// view (as `CommandModalLayerHost` does for the command modals and `ToastLayerHost` for the toasts).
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
/// focus-mode toggle's curve) to the shell geometry it's drawn with: a Peek follows the cards behind it as they move.
///
/// While no modal shows the view takes no click or hover; while one shows it takes them all (the backdrop covers the
/// window), except over the shown sidebar under a page's question (`ModalLayer.clickThrough`) beside its card
/// (`ModalCardArea`), as in the root.
/// `DEW_PEEK_IN_ROOT=1` keeps the layer in the root (`AppState.peekInRoot`).
struct ModalLayerHost: NSViewRepresentable {
  let app: AppState
  let geometry: ShellGeometry
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy

  private func root(_ cards: ModalCardBox) -> ModalLayerRoot {
    ModalLayerRoot(app: app, geometry: geometry, colorScheme: colorScheme, animationPolicy: animationPolicy, cards: cards)
  }

  func makeCoordinator() -> ModalCardBox { ModalCardBox() }

  func makeNSView(context: Context) -> ModalLayerHostingView {
    let view = ModalLayerHostingView(rootView: root(context.coordinator))
    view.sizingOptions = []
    view.safeAreaRegions = []
    view.geometry = geometry
    view.cards = context.coordinator
    view.clickThrough = { [weak app, weak view] in
      guard let app, let modal = app.modals.current else { return nil }
      guard let geometry = view?.geometry else { return .zero }
      return ModalLayer.clickThrough(modal, geometry: geometry, app: app)
    }
    return view
  }

  func updateNSView(_ view: ModalLayerHostingView, context: Context) {
    view.geometry = geometry
    view.rootView = root(context.coordinator)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: ModalLayerHostingView, context: Context) -> CGSize? {
    geometry.input.windowSize
  }
}

/// `ModalLayerHost`'s root view: what the root drew for the layer (`ModalLayer` with its tooltip layer), with the
/// environment the modals read forwarded.
struct ModalLayerRoot: View {
  let app: AppState
  let geometry: ShellGeometry
  let colorScheme: ColorScheme
  let animationPolicy: AnimationPolicy
  let cards: ModalCardBox

  var body: some View {
    let motion = ShellMotionValues(geo: geometry, app: app)
    ModalLayer(geometry: geometry)
      .dewToolTipLayer(.modal)
      .frame(width: geometry.input.windowSize.width, height: geometry.input.windowSize.height, alignment: .topLeading)
      .coordinateSpace(.named(ModalCardArea.coordinateSpace))
      .onPreferenceChange(ModalCardArea.Key.self) { [cards] rects in
        MainActor.assumeIsolated { cards.rects = rects }
      }
      // The root's `.transaction` override for a focus-mode toggle doesn't reach here: its curve, innermost, as there.
      .animationWrapper(.slowSmooth, value: app.focus.focusMode)
      // Not keyed to the window's key state: the whole-root animations switch turns `peekInRoot` on.
      .modifier(ShellAnimations(values: motion))
      .environment(app)
      .environment(app.palette)
      .environment(app.library)
      .environment(\.colorScheme, colorScheme)
      .environment(\.animationPolicy, animationPolicy)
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
  /// The shell's geometry the layer was last drawn with.
  var geometry: ShellGeometry?
  /// Layout passes of the modal layer (perf harness: what the root's `SidebarCellCounters.rootLayouts` no longer counts).
  static var layouts = 0

  override func layout() {
    super.layout()
    Self.layouts += 1
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let through = clickThrough() else { return nil }
    if !through.isEmpty {
      var local = convert(point, from: superview)
      if !isFlipped { local.y = bounds.height - local.y }
      if through.contains(local), !cards.rects.contains(where: { $0.contains(local) }) { return nil }
    }
    return super.hitTest(point)
  }

  /// The modal layer in `view`'s tree (the window's content view), if it has one (tests).
  static func find(in view: NSView) -> ModalLayerHostingView? {
    if let host = view as? ModalLayerHostingView { return host }
    for subview in view.subviews {
      if let host = find(in: subview) { return host }
    }
    return nil
  }
}
