#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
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
