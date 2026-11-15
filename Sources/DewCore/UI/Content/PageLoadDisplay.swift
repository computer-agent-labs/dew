import Foundation

/// What the page's pill in the sidebar (Dew's loading bar) and the top bar's Stop / Reload show for a load
/// (done when it looks done): the load's progress until the page's main content is in
/// (`mainContentLoadedAt`: its document reached DOMContentLoaded), then done: the pill full and Reload back, while
/// leftovers (an ad, an image that never finishes) keep loading quietly.
///
/// Display only: `loadState`, `isLoading` and everything that waits on them (Magic mode and the top bar's colours,
/// history, Dew Agent) keep their meaning and timing.
public enum PageLoadDisplay {
  /// Loading, with its main content in and no new navigation on its way (the previous document's content doesn't count
  /// while the next page's navigation hasn't committed).
  public static func looksLoaded(loadState: TabLiveState.LoadState, mainContentLoadedAt: Date?, navigationPendingSince: Date?) -> Bool {
    looksLoaded(isLoading: loadState.isLoading, mainContentLoadedAt: mainContentLoadedAt, navigationPendingSince: navigationPendingSince)
  }

  /// `looksLoaded(loadState:…)` from the load's phase alone (`TabLiveState.isLoading`).
  public static func looksLoaded(isLoading: Bool, mainContentLoadedAt: Date?, navigationPendingSince: Date?) -> Bool {
    isLoading && mainContentLoadedAt != nil && navigationPendingSince == nil
  }

  /// The pill's fill, 0…1 (`TabLiveState.LoadState.progress` until the page looks loaded).
  public static func progress(loadState: TabLiveState.LoadState, mainContentLoadedAt: Date?, navigationPendingSince: Date?) -> Double {
    looksLoaded(loadState: loadState, mainContentLoadedAt: mainContentLoadedAt, navigationPendingSince: navigationPendingSince) ? 1 : loadState.progress
  }

  /// The top bar shows Stop (else Reload).
  public static func showsStop(loadState: TabLiveState.LoadState, mainContentLoadedAt: Date?, navigationPendingSince: Date?) -> Bool {
    showsStop(isLoading: loadState.isLoading, mainContentLoadedAt: mainContentLoadedAt, navigationPendingSince: navigationPendingSince)
  }

  /// `showsStop(loadState:…)` from the load's phase alone: Stop and Reload don't depend on the progress.
  public static func showsStop(isLoading: Bool, mainContentLoadedAt: Date?, navigationPendingSince: Date?) -> Bool {
    isLoading && !looksLoaded(isLoading: isLoading, mainContentLoadedAt: mainContentLoadedAt, navigationPendingSince: navigationPendingSince)
  }
}

public extension TabLiveState {
  /// The page's pill fill (`PageLoadDisplay.progress`). Reads the progress only while it shows: once the page looks
  /// loaded, the load's further steps leave the pill alone.
  var displayedLoadProgress: Double {
    PageLoadDisplay.looksLoaded(isLoading: isLoading, mainContentLoadedAt: mainContentLoadedAt, navigationPendingSince: navigationPendingSince)
      ? 1 : loadState.progress
  }

  /// The top bar's reload button shows Stop (`PageLoadDisplay.showsStop`), from the load's phase alone: the button
  /// doesn't update at each progress step.
  var displaysLoading: Bool {
    PageLoadDisplay.showsStop(isLoading: isLoading, mainContentLoadedAt: mainContentLoadedAt, navigationPendingSince: navigationPendingSince)
  }
}
