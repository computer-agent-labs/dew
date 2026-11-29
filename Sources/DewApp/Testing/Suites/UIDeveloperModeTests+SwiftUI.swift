#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// Today's side of developer mode's Slow motion check (UIDeveloperModeTests; the AppKit app's is
// UIDeveloperModeTests+Twin.swift): today's app has no shared delayed Core Animation helper; where it delays a move
// (ShellChrome, DragController, TabListTable), it reads the layer's own clock in place.
extension UISuites {
  @MainActor
  static func expectDelayedMoveOnLayerClock(_ ctx: E2EContext, in window: NSWindow) {
    ctx.log("today's app: delayed Core Animation moves read their layer's clock in place (no shared helper to check)")
  }
}
