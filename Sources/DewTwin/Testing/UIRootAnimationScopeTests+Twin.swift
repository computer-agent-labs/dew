#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The twin's side of UIRootAnimationScopeTests' dim check (today's is UIRootAnimationScopeTests+SwiftUI.swift): the
// not-key dim (`TwinRootView.KeyDim`) fades its own layer's opacity in Core Animation, so the root never lays out for it
// (0 root layouts is right here). The check is that the fade ran: the dim's opacity changed with the key state, on an
// animation when Allow Animations is on (`AnimationPolicy.app`, as the fade is gated), at once when it's off.
extension UISuites {
  /// The dim's counts before the key change.
  @MainActor
  static func keyDimFadeMark() -> TwinRootView.KeyDim.Counts { TwinRootView.KeyDim.counts }

  @MainActor
  static func expectKeyDimFaded(_ ctx: E2EContext, since mark: TwinRootView.KeyDim.Counts, rootLayouts: Int, name: String) {
    let now = TwinRootView.KeyDim.counts
    let changes = now.changes - mark.changes, fades = now.fades - mark.fades
    if AnimationPolicy.app.enabled {
      ctx.expect(fades >= 1, "the dim still fades, on its own layer (\(name))",
                 "\(fades) opacity animations of \(changes) changes, \(rootLayouts) root layouts")
    } else {
      ctx.expect(changes >= 1, "the dim still changes, on its own layer, at once with animations off (\(name))",
                 "\(changes) changes, \(rootLayouts) root layouts")
    }
  }
}

// The twin's side of `RootAnimationScope.parts`' frames (today's is UIRootAnimationScopeTests+SwiftUI.swift): the shell's
// motions run in Core Animation (`TwinLayerMotion`), so a view's frame is its end frame from the motion's first turn and
// what's on screen is its layers' presentation. The frame as shown: the view's layer (or the nearest one above it)
// through the presentation tree to the root's, across (the parts' x edges and width, all the test reads; y stays the
// frame's).
extension RootAnimationScope {
  static func shown(_ frame: NSRect, of view: NSView) -> NSRect {
    var holder: NSView? = view
    while let v = holder, v.layer == nil { holder = v.superview }
    guard let layer = holder?.layer, let root = view.window?.contentView?.layer,
          let shownLayer = layer.presentation(), let shownRoot = root.presentation() else { return frame }
    let model = layer.convert(layer.bounds, to: root)
    let now = shownLayer.convert(shownLayer.bounds, to: shownRoot)
    guard model.width > 0 else { return frame }
    let scale = now.width / model.width
    return NSRect(x: frame.minX + (now.minX - model.minX) + (frame.minX - model.minX) * (scale - 1), y: frame.minY,
                  width: frame.width * scale, height: frame.height)
  }
}
