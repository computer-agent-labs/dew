import AppKit
import DewCore

// The twin's side of KeyboardTypingSuites' ⌘T first-commit check (today's is KeyboardTypingSuites+SwiftUI.swift): the
// first Core Animation commit after ⌘T opened the command bar (`TwinCommandBarCommits.firstCommit`, kept under E2E) held
// the bar, shown and laid out, and the main card already showing the New Page it opened with, with no pass of the root or
// the sidebar's rows left for a later commit. Before, the key's handler laid out only the bar, and the page came a
// commit later (two screen updates ~100-160 ms apart, where today's app has one).
//
// The bar counts as laid out when it was at the commit, or when the first key typed after ⌘T reached its field (keys
// queued behind ⌘T are all handled before that commit, and each marks the bar for its own layout: the typing's next
// update, not the opening's; `TwinCommandBarCommits`). A bar left unlaid by anything else still fails.
//
// The New Page is the window's own: New Page's backdrop in a regular window, the incognito New Page (no backdrop, no
// wallpaper) in an incognito one, so the check holds in whichever workspace the test runs.
extension CommandTrackSuites {
  /// The opening `session`'s first commit as recorded; `.unavailable` when the twin records none in this run (a perf
  /// run's `--e2e-frames=off`, without `DEW_TWIN_COUNTS=1`: no observer is installed there).
  @MainActor
  static func commandBarFirstCommit(session: UUID) -> CommandBarFirstCommit {
    guard TwinCommandBarCommits.records else {
      return .unavailable("the twin's first-commit trace is off in this run (--e2e-frames=off)")
    }
    guard let first = TwinCommandBarCommits.firstCommit, first.session == session else { return .pending }
    return .recorded(problem: first.isWhole && first.showsItsNewPage ? nil : first.summary)
  }
}
