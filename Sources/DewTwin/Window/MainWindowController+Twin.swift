import AppKit
import DewCore

// The twin's side of MainWindowController (MainWindowController+SwiftUI.swift's, in AppKit): the window's root is the
// twin's shell view (`TwinRootView`), and the shell's motion goes through `TwinMotion`.

extension MainWindowController {
  /// The twin draws its own `KeyDim` inside `TwinRootView` rather than an external `CommandLayer` hosting view.
  static let usesExternalCommandLayer = false

  /// Warms the twin's card shadow slices off-main once AppKit is running (called right before `CefInitialize` so
  /// RenderBox/Metal setup overlaps engine boot without touching `NSScreen.main` before `app.run()`).
  static func warmLaunchShadowSlices() {
    TwinCardShadow.warmUpSlices()
    TwinSymbolOutlines.warmUp()
  }

  /// The window's content: the whole shell (`TwinRootView`).
  static func makeRootView(app: AppState) -> NSView {
    // The cards' shadow slices start drawing off the main thread now, before the shell is built (RenderBox's first
    // picture costs 110-320 ms; made ahead, the first layout finds them).
    TwinCardShadow.warmUpSlices()
    // In-app snapshots draw the twin's glass as today's capture draws SwiftUI's (`TwinInAppGlassCapture`).
#if DEW_E2E
    TwinInAppGlassCapture.install()
#endif
    // Today's marks (only with DEW_LAUNCH_MARKS=1): the twin has no root value apart from its view, so the value
    // is "made" as the view starts and the view ("hosting") once it's made.
    LaunchMarks.mark("root.rootValueMade")
    // The needs-you cards' own layer, in the root, made on demand (`ensureOverlayLayer(.corner)`).
    if makeCornerLayer == nil { makeCornerLayer = { root, _, _ in (root as? TwinRootView)?.installCornerLayer() } }
    // Pages' permission cards and agents' boxes go to that layer, as in today's app.
    ModalPresenter.hasCorner = true
    // No outside agent's prompt is answered in its thread view until its answers are ported: its card keeps them.
    NeedsYou.chatAnswersPrompts = false
    let root = TwinRootView(app: app)
    LaunchMarks.mark("root.hostingMade")
    return root
  }

  /// None: the twin's toast layer is in its root (`TwinRootView.toastLayer`, an AppKit view whose layout never lays out
  /// the root; today's frame-view layer is for SwiftUI's sake, see TwinRootView's toast note).
  static func makeToastLayer(above root: NSView, relativeTo anchor: NSView? = nil, app: AppState) -> ToastHostingView? { nil }

  /// None: the twin's command modals and its not-key dim are in its root (`TwinModalLayer`, `TwinRootView.keyDim`), AppKit
  /// views whose layout never lays out the root; the frame-view layer is for SwiftUI's sake, as the toast layer is.
  /// The bar's layout-at-once still reaches the twin's layer: it sets `AppState.commandLayerView` itself.
  static func makeCommandLayer(above root: NSView, relativeTo anchor: NSView? = nil, app: AppState) -> NSView? { nil }

  /// None: the twin's Peek, pages' questions and pop-ups are in its root (`TwinShellModalLayer`, its
  /// `ModalLayerHostingView`), AppKit views whose layout never lays out the root; the frame-view layer is for SwiftUI's
  /// sake (a hosting view held in the root's tree shared the root's updates).
  static func makeModalLayer(above root: NSView, relativeTo anchor: NSView? = nil, app: AppState) -> NSView? { nil }

  /// Runs `body` with the shell's animations off (a live resize follows the window's edge instead of a spring).
  func withoutShellAnimation(_ body: () -> Void) {
    TwinMotion.withoutAnimations(body)
  }
}
