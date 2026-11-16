import AppKit
import DewCore

// The twin's side of KeyboardTypingSuites' ⌘T first-commit check (today's is KeyboardTypingSuites+SwiftUI.swift): the
// first Core Animation commit after ⌘T opened the command bar (`TwinCommandBarCommits.firstCommit`, kept under E2E) held
// the bar, shown and laid out, and the main card already showing the New Page it opened with, with no pass of the root or
// the sidebar's rows left for a later commit. Before, the key's handler laid out only the bar, and the page came a
// commit later (two screen updates ~100-160 ms apart, where today's app has one).
extension CommandTrackSuites {
  /// nil when ⌘T's first commit held the bar and its New Page together; else what it held.
  @MainActor
  static func commandBarFirstCommitProblem(session: UUID) -> String? {
    guard let first = TwinCommandBarCommits.firstCommit, first.session == session else {
      return "no commit recorded for the opening"
    }
    return first.isWhole && first.newPage ? nil : first.summary
  }
}
