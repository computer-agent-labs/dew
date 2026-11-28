#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// Today's side of UICommandLayerTests' placement check (the twin's is UICommandLayerTests+Twin.swift): the command
// modals' layer is a hosting view of its own (`CommandLayerHostingView`) the window's controller puts beside the root in
// the frame view, under the toasts' layer (`CommandLayer.install`).
extension UISuites {
  /// The command layer where this arm puts it: beside the root under the toasts' layer, and the bar's layout-at-once
  /// going to it; none beside the root with `DEW_COMMAND_LAYER_IN_ROOT=1` (`inRoot`).
  @MainActor
  static func expectCommandLayerPlaced(_ ctx: E2EContext, content: NSView, frameView: NSView, system: CommandSystem, inRoot: Bool) {
    // Access `modalHostingView` first so lazy overlay layers install on demand when `!inRoot`.
    let modalHost = system.modalHostingView
    let layer = frameView.subviews.first { $0 is CommandLayerHostingView }
    ctx.expect(inRoot ? layer == nil : layer != nil, inRoot ? "no command layer beside the root" : "the command modals have their own layer beside the root")
    if let layer, let toasts = frameView.subviews.first(where: { $0 is ToastHostingView }),
       let l = frameView.subviews.firstIndex(of: layer), let t = frameView.subviews.firstIndex(of: toasts) {
      ctx.expect(l < t, "the command layer is under the toasts' layer")
    }
    if !inRoot { ctx.expect(modalHost === layer, "the bar's layout-at-once goes to this window's layer") }
  }
}
