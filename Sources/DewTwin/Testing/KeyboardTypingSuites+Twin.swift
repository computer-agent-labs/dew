#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The twin's side of KeyboardTypingSuites' ⌘T first-commit check (today's is KeyboardTypingSuites+SwiftUI.swift): the
// first Core Animation commit after ⌘T opened the command bar (`TwinCommandBarCommits.firstCommit`, kept under E2E) held
// the bar, shown and laid out, and the main card already showing the New Page it opened with, with no pass of the root or
// the sidebar's rows left for a later commit. Before, the key's handler laid out only the bar, and the page came a
// commit later (two screen updates ~100-160 ms apart, where today's app has one).
//
// Keys queued behind ⌘T can all be handled before that commit, and each marks the bar for layout too, so a commit with
// typed keys and the bar left for layout can't say whose layout is pending: that round is reported unattributable (not
// checked, logged), never passed. A bar left unlaid with no key typed before the commit fails.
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
    if first.isWhole && first.showsItsNewPage { return .recorded(problem: nil) }
    if first.typedOverBar && first.showsItsNewPage { return .unattributable(first.summary) }
    return .recorded(problem: first.summary)
  }
}

// CommandBarCloseSuites: the twin's rows only ever laid out the rows whose page changed, with or without
// DEW_COMMAND_CLOSE_OLD=1, so the old arm's "every row in view" check is today's renderer only.
extension CommandTrackSuites {
  static var closeOldArmLaysOutEveryRow: Bool { false }
}
