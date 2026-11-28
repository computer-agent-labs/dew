#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// Today's side of UIRootAnimationScopeTests' dim check (the twin's is UIRootAnimationScopeTests+Twin.swift): the
// not-key dim (`KeyWindowDim`) is a SwiftUI view in the root's hosting view, so its fade lays that host out.
extension UISuites {
  /// What the dim check needs from before the key change: nothing here (the root's layouts are counted by the test).
  @MainActor
  static func keyDimFadeMark() -> Int { 0 }

  /// The dim still changes in the root's hosting view: it lays out, on the dim's frames only.
  @MainActor
  static func expectKeyDimFaded(_ ctx: E2EContext, since mark: Int, rootLayouts: Int, name: String) {
    ctx.expect(rootLayouts >= 1, "the dim still fades in the window's root host (\(name))", "\(rootLayouts) root layouts")
  }
}

// Today's side of `RootAnimationScope.parts`' frames: SwiftUI writes a moving view's frame on every frame of the motion,
// so its frame now is where it's shown.
extension RootAnimationScope {
  static func shown(_ frame: NSRect, of view: NSView) -> NSRect { frame }
}
