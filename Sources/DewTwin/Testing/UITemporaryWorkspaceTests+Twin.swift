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

/// A pane's page host driven by hand ("browser host: queued creation…"): `update(tab)` is a host's update for `tab` into
/// the one container (`view`), as a pane's host is reused for another page; `dismantle()` the container going.
struct E2EPageHostRace {
  let view: BrowserContainerView
  let update: @MainActor (BrowserTab) -> Void
  let dismantle: @MainActor () -> Void
}
