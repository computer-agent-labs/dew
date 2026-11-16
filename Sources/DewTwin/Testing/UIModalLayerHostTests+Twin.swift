import AppKit
import DewCore

// The twin's side of UIModalLayerHostTests' find bar check (today's is UIModalLayerHostTests+SwiftUI.swift): the Peek's
// find bar (`TwinFindBar`) is a view inside the modal layer (`ModalLayerHostingView`) that slides in on its own layer in
// Core Animation (`TwinPeek.updateFind`), so the layer needn't lay out for it (0 layer layouts is right here). The check
// is that the bar is drawn in the modal layer: one is in the layer's view tree, shown.
extension UISuites {
  @MainActor
  static func expectFindBarInModalLayer(_ ctx: E2EContext, window: NSWindow, layerLayouts: Int) {
    func findBar(in view: NSView) -> TwinFindBar? {
      if let found = view as? TwinFindBar { return found }
      for subview in view.subviews {
        if let found = findBar(in: subview) { return found }
      }
      return nil
    }
    let layer = window.contentView.flatMap { ModalLayerHostingView.find(in: $0) }
    let shown = layer.flatMap { findBar(in: $0) }.map { !$0.isHiddenOrHasHiddenAncestor } ?? false
    ctx.expect(shown, "the find bar is drawn in the modal layer",
               "\(layer == nil ? "no modal layer" : "layer found"), \(layerLayouts) layer layouts")
  }
}
