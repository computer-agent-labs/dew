#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  /// The twin's pane host (`E2EPageHostRace`): the page cards' and window hosts' `TwinPageAttach`, in a pane's role, on
  /// one container for every page. Each update is told whether the page shows here from the tab's state then, as a
  /// card has it stored from its last read.
  @MainActor func pageHostRace(runtime: TabRuntime, frame: CGRect) -> E2EPageHostRace {
    let view = BrowserContainerView(frame: frame)
    let attach = TwinPageAttach(container: view, role: .pane)
    return E2EPageHostRace(view: view, update: { tab in
      attach.update(tab, runtime: runtime, owned: attach.shows(tab), frame: frame)
    }, dismantle: {
      attach.dismantle()
    })
  }
}
