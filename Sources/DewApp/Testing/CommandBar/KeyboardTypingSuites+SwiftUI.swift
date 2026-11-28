#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// Today's side of KeyboardTypingSuites' ⌘T first-commit check (the twin's is KeyboardTypingSuites+Twin.swift): SwiftUI
// ships ⌘T's bar and its New Page in one transaction (its hosting views update before Core Animation's commit), and
// nothing records the commits from inside the app here: the check is the twin's only. The screen check, "⌘T's first
// frame has the New Page", covers both apps.
extension CommandTrackSuites {
  /// Not recorded in today's app.
  @MainActor
  static func commandBarFirstCommit(session: UUID) -> CommandBarFirstCommit {
    .unavailable("today's app records no commits (one SwiftUI transaction; the screen check covers it)")
  }
}

// CommandBarCloseSuites: in today's app DEW_COMMAND_CLOSE_OLD=1 lays out every row in view on the bar's close.
extension CommandTrackSuites {
  static var closeOldArmLaysOutEveryRow: Bool { true }
}
