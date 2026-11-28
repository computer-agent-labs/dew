#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The twin's side of UIModalLayerHostTests' placement and find bar checks (today's is UIModalLayerHostTests+SwiftUI.swift): the Peek's
// find bar (`TwinFindBar`) is a view inside the modal layer (`ModalLayerHostingView`) that slides in on its own layer in
// Core Animation (`TwinPeek.updateFind`), so the layer needn't lay out for it (0 layer layouts is right here). The checks
// are what counts in the twin: the slide lays out no root (0 root layouts), and the bar is drawn in the modal layer,
// slid in: shown, at the top of its clip (y 0), and on screen where its frame is (the slide over).
extension UISuites {
  /// The twin's modal layer (`ModalLayerHostingView`, an AppKit view whose layout never lays out the root): in its root,
  /// not beside it in the frame view (the frame-view layer is for SwiftUI's sake), and under the command layer
  /// (`TwinModalLayer`) when one is up; none of its own with `DEW_PEEK_IN_ROOT=1` (`inRoot`).
  @MainActor
  static func expectModalLayerPlaced(_ ctx: E2EContext, content: NSView, frameView: NSView, inRoot: Bool) throws {
    let layer = ModalLayerHostingView.find(in: content)
    ctx.expect((layer != nil) == !inRoot, inRoot ? "no modal layer of its own in the root arm" : "the modal layer has its own view in the root")
    ctx.expect(!frameView.subviews.contains { $0 !== content && ModalLayerHostingView.find(in: $0) != nil },
               "no modal layer beside the root")
    if let layer, let parent = layer.superview,
       let command = parent.subviews.first(where: { $0 is TwinModalLayer }),
       let l = parent.subviews.firstIndex(of: layer), let c = parent.subviews.firstIndex(of: command) {
      ctx.expect(l < c, "the modal layer is under the command layer", "\(l) vs \(c)")
    }
  }

  @MainActor
  static func expectFindBarInModalLayer(_ ctx: E2EContext, window: NSWindow, layerLayouts: Int, rootLayouts: Int) {
    ctx.expect(rootLayouts == 0, "the Peek's find bar doesn't lay out the root",
               "\(rootLayouts) root layouts, \(layerLayouts) layer layouts")
    func findBar(in view: NSView) -> TwinFindBar? {
      if let found = view as? TwinFindBar { return found }
      for subview in view.subviews {
        if let found = findBar(in: subview) { return found }
      }
      return nil
    }
    let layer = window.contentView.flatMap { ModalLayerHostingView.find(in: $0) }
    let bar = layer.flatMap { findBar(in: $0) }
    let shown = bar.map { !$0.isHiddenOrHasHiddenAncestor } ?? false
    ctx.expect(shown, "the find bar is drawn in the modal layer",
               "\(layer == nil ? "no modal layer" : bar == nil ? "no find bar in it" : "bar hidden"), \(layerLayouts) layer layouts")
    guard let bar else { return }
    // On screen where its frame is: the slide's additive motion is over (its presentation at its model position).
    let behind = bar.layer.map { abs(($0.presentation() ?? $0).position.y - $0.position.y) } ?? .nan
    ctx.expect(bar.frame.minY == 0 && behind < 0.5, "the find bar slid in to the top of its clip",
               "frame y \(bar.frame.minY), drawn \(behind) pt from it")
  }
}
