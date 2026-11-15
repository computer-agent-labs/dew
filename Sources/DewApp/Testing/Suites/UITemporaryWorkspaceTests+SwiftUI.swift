import AppKit
import DewCore
import SwiftUI

extension UISuites {
  /// Today's pane host (`E2EPageHostRace`): a `BrowserHostView` per page, all on one container and one coordinator, as
  /// SwiftUI reuses the container for another page.
  @MainActor func pageHostRace(runtime: TabRuntime, frame: CGRect) -> E2EPageHostRace {
    let view = BrowserContainerView(frame: frame)
    let coordinator = BrowserHostView.Coordinator()
    return E2EPageHostRace(view: view, update: { tab in
      BrowserHostView(tab: tab, runtime: runtime, contentFrame: frame, cornerRadius: 0).updateBrowser(in: view, coordinator: coordinator)
    }, dismantle: {
      BrowserHostView.dismantleNSView(view, coordinator: coordinator)
    })
  }
}

/// A pane's page host driven by hand ("browser host: queued creation…"): `update(tab)` is a host's update for `tab` into
/// the one container (`view`), as a pane's host is reused for another page; `dismantle()` the container going.
struct E2EPageHostRace {
  let view: BrowserContainerView
  let update: @MainActor (BrowserTab) -> Void
  let dismantle: @MainActor () -> Void
}
