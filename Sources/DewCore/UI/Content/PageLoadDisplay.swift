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
    loadState.isLoading && mainContentLoadedAt != nil && navigationPendingSince == nil
  }

  /// The pill's fill, 0…1 (`TabLiveState.LoadState.progress` until the page looks loaded).
  public static func progress(loadState: TabLiveState.LoadState, mainContentLoadedAt: Date?, navigationPendingSince: Date?) -> Double {
    looksLoaded(loadState: loadState, mainContentLoadedAt: mainContentLoadedAt, navigationPendingSince: navigationPendingSince) ? 1 : loadState.progress
  }

  /// The top bar shows Stop (else Reload).
  public static func showsStop(loadState: TabLiveState.LoadState, mainContentLoadedAt: Date?, navigationPendingSince: Date?) -> Bool {
    loadState.isLoading && !looksLoaded(loadState: loadState, mainContentLoadedAt: mainContentLoadedAt, navigationPendingSince: navigationPendingSince)
  }
}

public extension TabLiveState {
  /// The page's pill fill (`PageLoadDisplay.progress`).
  var displayedLoadProgress: Double {
    PageLoadDisplay.progress(loadState: loadState, mainContentLoadedAt: mainContentLoadedAt, navigationPendingSince: navigationPendingSince)
  }

  /// The top bar's reload button shows Stop (`PageLoadDisplay.showsStop`).
  var displaysLoading: Bool {
    PageLoadDisplay.showsStop(loadState: loadState, mainContentLoadedAt: mainContentLoadedAt, navigationPendingSince: navigationPendingSince)
  }
}
