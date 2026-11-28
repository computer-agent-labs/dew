#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The twin's side of UICommandLayerTests' placement check (today's is UICommandLayerTests+SwiftUI.swift): the twin's
// command modals and its not-key dim stay in its root (`TwinModalLayer`, `TwinRootView.KeyDim`), AppKit views whose
// layout never lays out the root, so the point (typing in the bar lays out the layer, not the root) holds there with
// no layer beside the root; the rest of the test (root and layer layouts per key, a click beside, VoiceOver, the
// captures) runs as today's own-layer arm. `DEW_COMMAND_LAYER_IN_ROOT=1` changes nothing in the twin.
extension UISuites {
  /// The twin's command layer: in the root, not beside it in the frame view; under the toasts' layer; and the bar's
  /// layout-at-once going to it in either arm.
  @MainActor
  static func expectCommandLayerPlaced(_ ctx: E2EContext, content: NSView, frameView: NSView, system: CommandSystem, inRoot: Bool) {
    func find(in view: NSView) -> TwinModalLayer? {
      if let layer = view as? TwinModalLayer { return layer }
      for subview in view.subviews {
        if let found = find(in: subview) { return found }
      }
      return nil
    }
    let layer = find(in: content)
    ctx.expect(layer != nil, "the command modals have their own layer in the twin's root")
    ctx.expect(!frameView.subviews.contains { $0 !== content && find(in: $0) != nil }, "no command layer beside the root")
    if let layer, let parent = layer.superview, let toasts = ToastHostingView.find(in: content), toasts.superview === parent,
       let l = parent.subviews.firstIndex(of: layer), let t = parent.subviews.firstIndex(of: toasts) {
      ctx.expect(l < t, "the command layer is under the toasts' layer")
    }
    ctx.expect(system.modalHostingView === layer, "the bar's layout-at-once goes to this window's layer")
  }
}
