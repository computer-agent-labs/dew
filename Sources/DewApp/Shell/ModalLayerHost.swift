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
/// window). A page's own cards aren't here: they show over the page, in its card layer (`PageCards`).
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

  var body: some View {
    ZStack(alignment: .topLeading) {
      if !app.requiresSignIn, app.cards.windowTop != nil {
        GeometryReader { proxy in
          let geometry = ShellGeometry(ShellGeometry.Input(app: app, size: proxy.size))
          let motion = ShellMotionValues(geo: geometry, app: app)
          ModalLayer(geometry: geometry)
            .dewToolTipLayer(.modal)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            // The root's `.transaction` override for a focus-mode toggle doesn't reach here: its curve, innermost, as there.
            .animationWrapper(.slowSmooth, value: app.focus.focusMode)
            // Not keyed to the window's key state: the whole-root animations switch turns `peekInRoot` on.
            .modifier(ShellAnimations(values: motion))
        }
      }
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

/// Takes clicks and hover only while one of the window's modals shows.
final class ModalLayerHostingView: NSHostingView<ModalLayerRoot> {
  var showsModal: () -> Bool = { false }
  /// Layout passes of the modal layer (perf harness: what the root's `SidebarCellCounters.rootLayouts` no longer counts).
  static var layouts = 0

  /// The window's modal layer for `app` (`MainWindowController`, outside any SwiftUI update); nil with
  /// `DEW_PEEK_IN_ROOT=1`.
  @MainActor static func make(app: AppState) -> ModalLayerHostingView? {
    guard !AppState.peekInRoot else { return nil }
    let view = ModalLayerHostingView(rootView: ModalLayerRoot(app: app))
    view.sizingOptions = []
    view.safeAreaRegions = []
    view.showsModal = { [weak app] in
      guard let app else { return false }
      return !app.requiresSignIn && app.cards.windowTop != nil
    }
    return view
  }

  override func layout() {
    super.layout()
    Self.layouts += 1
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    showsModal() ? super.hitTest(point) : nil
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
