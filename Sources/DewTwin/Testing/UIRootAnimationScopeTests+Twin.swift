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
