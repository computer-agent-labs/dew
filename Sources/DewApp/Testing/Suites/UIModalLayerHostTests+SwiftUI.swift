#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// Today's side of UIModalLayerHostTests' placement and find bar checks (the twin's are UIModalLayerHostTests+Twin.swift):
// the modal layer is a hosting view of its own the window's controller puts beside the root in the frame view, under the
// command layer (`ModalLayer.install`), and the Peek's find bar is a SwiftUI view in it (`ModalLayerHostingView`),
// so its slide lays that host out.
extension UISuites {
  /// The modal layer where this arm puts it: beside the root under the command layer; none of its own with
  /// `DEW_PEEK_IN_ROOT=1` (`inRoot`).
  @MainActor
  static func expectModalLayerPlaced(_ ctx: E2EContext, content: NSView, frameView: NSView, inRoot: Bool) throws {
    if !inRoot {
      // Overlay layers install independently on first demand; trigger modal & command layers here to verify z-order.
      if let app = (NSApp.delegate as? AppDelegate)?.appState {
        app.ensureOverlayLayer?(.modal)
        app.ensureOverlayLayer?(.command)
      }
      let layer = try ctx.unwrap(ModalLayerHostingView.find(in: frameView), "the modal layer")
      let command = try ctx.unwrap(frameView.subviews.first { $0 is CommandLayerHostingView }, "the command layer")
      let (l, c) = (frameView.subviews.firstIndex(of: layer) ?? .max, frameView.subviews.firstIndex(of: command) ?? -1)
      ctx.expect(layer.superview === frameView && l < c, "the modal layer sits beside the root, under the command layer", "\(l) vs \(c)")
    }
    ctx.expect((ModalLayerHostingView.find(in: frameView) != nil) == !inRoot,
               inRoot ? "no modal layer of its own in the root arm" : "the modal layer has its own hosting view")
  }

  /// The Peek's find bar opened in the modal layer: the layer's hosting view laid out for it, and the root not (made in
  /// the root's update, the layer laid it out each time: 28).
  @MainActor
  static func expectFindBarInModalLayer(_ ctx: E2EContext, window: NSWindow, layerLayouts: Int, rootLayouts: Int) {
    ctx.expect(rootLayouts <= 3, "the Peek's find bar doesn't lay out the root", "\(rootLayouts) root layouts")
    ctx.expect(layerLayouts >= 1, "the find bar is laid out in the modal layer", "\(layerLayouts) layer layouts")
  }
}
