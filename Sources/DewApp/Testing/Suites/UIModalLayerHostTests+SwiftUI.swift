import AppKit
import DewCore
import SwiftUI

// Today's side of UIModalLayerHostTests' find bar check (the twin's is UIModalLayerHostTests+Twin.swift): the Peek's
// find bar is a SwiftUI view in the modal layer's hosting view (`ModalLayerHostingView`), so its slide lays that host out.
extension UISuites {
  /// The Peek's find bar opened in the modal layer: the layer's hosting view laid out for it. (`rootLayouts`: the root's
  /// layout passes over the same step, which the twin's side checks; logged here with the step's metrics.)
  @MainActor
  static func expectFindBarInModalLayer(_ ctx: E2EContext, window: NSWindow, layerLayouts: Int, rootLayouts: Int) {
    ctx.expect(layerLayouts >= 1, "the find bar is laid out in the modal layer", "\(layerLayouts) layer layouts")
  }
}
