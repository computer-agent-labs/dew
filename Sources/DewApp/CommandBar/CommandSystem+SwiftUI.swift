import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of CommandSystem (CommandSystem.swift): kept apart so the AppKit twin compiles
// the rest without SwiftUI.

extension CommandSystem {
  /// Lays a command bar out once, detached from any window (`warmUpLazySearchViews`).
  func layOutLazySearchOnce(_ model: LazySearchModel) {
    let host = NSHostingView(rootView: LazySearchView(model: model, isWarmUp: true)
      .environment(\.commandImageCache, imageCache)
      .frame(width: ModalLayout.dimensions(for: .lazySearch(LazySearchRequest())).width ?? 822))
    host.frame = CGRect(x: 0, y: 0, width: 822, height: 600)
    host.layoutSubtreeIfNeeded()
  }

  /// Put above the window content (below toasts): backdrop + current modal (Lazy Search, alerts, …), in its own hosting
  /// view (`CommandModalLayerHost`). Only with `DEW_COMMAND_LAYER_IN_ROOT=1`: the main window's controller makes the
  /// layer beside the root otherwise (`CommandLayer`).
  func modalLayer(windowSize: CGSize, topBarHeight: CGFloat) -> some View {
    CommandModalLayerHost(system: self, windowSize: windowSize, topBarHeight: topBarHeight)
  }

  /// Right-panel "Shortcuts cheat sheet" (`SideViewKind.cheatSheet`); needs `Palette` in the environment.
  /// - Parameter kept: a kept cheat sheet's choices (`KeptCheatSheet`); nil: a new sheet's own.
  func cheatSheetView(kept: CheatSheetModel? = nil) -> some View {
    CommandCheatSheetView(env: env, kept: kept).environment(\.commandImageCache, imageCache)
  }
}
