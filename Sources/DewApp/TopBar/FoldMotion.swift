import AppKit
import DewCore

/// When a move's folds go on its curve, each covered or uncovered by an edge passing over it: buttons into the row's "…"
/// and back out (`TitlePill.merges`), pinned extensions under the Extensions button's edge, Back, Forward and Reload
/// under the title's (design rule M14's cut).
@MainActor
enum FoldMotion {
  /// The move's own curve, when its folds go on it: animations on and no Reduce Motion (design rules M1, M7). Nil: they go
  /// at once.
  static func slides(_ motion: Animation?) -> Animation? {
    guard let motion, AnimationPolicy.app.enabled, !Motion.reduceMotion else { return nil }
    return motion
  }

  /// Turned back while still on its way out where the last move left it (not shown, yet drawn): it comes back from where
  /// it's drawn, its motion under way kept and the new one added on top, never set at once to its old place first,
  /// which stops the move and jumps it there (design rule M6).
  static func turnedBack(_ view: NSView, shown: Bool) -> Bool { !shown && !view.isHidden && !view.frame.isEmpty }
}
