import AppKit
import DewCore
import Observation
import QuartzCore

/// A page switched to in the same workspace (j / k, ↑ / ↓, a row clicked) puts the sidebar's change on screen in its own
/// commit, ahead of the pass's page refresh.
///
/// The switch asks for its refresh on the next turn (`AppState.refreshDisplayedTabs(nextTurn:)`, a main-actor task; the
/// block in the run loop's next slot was tried and didn't land): the panes'
/// pages, the engine's visibility and the new page's attach all run there, and the twin's views (the rows' highlight
/// with them) could be laid out and committed only after that. Today's app has the row's change on screen before its page refresh is done; the twin held it back for the
/// whole pass (60 Hz: the rows changed 28 to 30 ms after the key, today's 12 to 14). Here a block queued as the
/// main pane's page is written (ahead of the refresh's own block, so it runs first) flushes the twin's pending view
/// updates, lays the window out and commits it; the refresh then shows the page and the pass commits again, as before
/// (the page still lands in the input's own pass).
///
/// Only for a page switch: the same workspace in front, a next-turn refresh due and the main pane not showing the page
/// yet. A burst under 0.1 s apart (debounced), a swipe chain (it holds the panes), a background change (100 ms) or a
/// workspace switch commit once, as before. `DEW_TWIN_SWITCH_COMMIT_EARLY=1`: opt back in to the early commit.
@MainActor
final class TwinPageSwitchCommit {
  /// Off by default now that `AppState.refreshDisplayedTabs(nextTurn: true)` runs `applyBeforeCommit` in the same
  /// run-loop turn and `TwinPageCard` wires `app.attachPrimaryBrowserImmediately`: forcing an earlier synchronous
  /// `CATransaction.flush()` before `refreshDisplayedTabs` burned the current 120 Hz vsync slot on the sidebar
  /// highlight alone and pushed the new page onto Frame N+1 (+8.3 ms in `Tab switch -> shown`).
  /// Opt-in diagnostic switch: `DEW_TWIN_SWITCH_COMMIT_EARLY=1`.
  static let isOn = ProcessInfo.processInfo.environment["DEW_TWIN_SWITCH_COMMIT_EARLY"] == "1"

  private weak var app: AppState?
  /// The root whose window commits.
  private weak var host: NSView?
  /// A block is queued for the change being made.
  private var queued = false

  init(app: AppState, host: NSView) {
    self.app = app
    self.host = host
    if Self.isOn { track() }
  }

  /// Watches the main pane's page of the workspace in front. The change is seen as it's about to be written, before the
  /// switch asks for its refresh, so the block queued here runs ahead of the refresh's; it watches again from there.
  private func track() {
    guard let app else { return }
    let workspace = app.currentWorkspace
    let workspaceID = workspace?.id
    withObservationTracking {
      _ = app.currentWorkspace?.id
      _ = workspace?.primaryTab?.id
    } onChange: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.queued else { return }
        self.queued = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
          MainActor.assumeIsolated {
            guard let self else { return }
            self.queued = false
            self.commitIfSwitch(in: workspaceID)
            self.track()
          }
        }
      }
    }
  }

  private func commitIfSwitch(in workspaceID: UUID?) {
    guard let app, let window = host?.window, window.isVisible, !app.isClosed, app.presentationHold == nil,
          app.currentWorkspace?.id == workspaceID, app.nextTurnRefreshPending,
          app.displayedPrimaryTab !== app.mainPaneTab else { return }
    SwitchCost.measure("switch.earlyCommit") {
      TwinUpdateCycle.shared.flush()
      window.layoutIfNeeded()
      window.displayIfNeeded()
      CATransaction.flush()
    }
  }
}
