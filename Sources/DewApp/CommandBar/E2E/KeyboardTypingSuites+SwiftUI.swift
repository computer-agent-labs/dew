import AppKit
import DewCore
import SwiftUI

// Today's side of KeyboardTypingSuites' ⌘T first-commit check (the twin's is KeyboardTypingSuites+Twin.swift): SwiftUI
// ships ⌘T's bar and its New Page in one transaction (its hosting views update before Core Animation's commit), so
// there's nothing to check from inside the app here; the screen check is "⌘T's first frame has the New Page".
extension CommandTrackSuites {
  /// nil when ⌘T's first commit held the bar and its New Page together (always, in today's app).
  @MainActor
  static func commandBarFirstCommitProblem(session: UUID) -> String? { nil }
}
