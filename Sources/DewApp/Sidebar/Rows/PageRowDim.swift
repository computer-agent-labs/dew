import AppKit
import DewCore

/// How a page's icon and title look on a row or pill that isn't the shown page's: a step quieter, so the page you're on
/// stands out in a long list. Whether the page is loaded never changes its look.
enum PageRowDim {
  /// The icon's opacity: its own colors, never grayed. An agent thread's icon carries its own state (gray at rest, the
  /// accent working or waiting), so it isn't dimmed.
  static func icon(lit: Bool, thread: Bool = false) -> CGFloat { lit || thread ? 1 : 0.7 }
  /// The title's ink: a text level, not an opacity of the words (design rule C9).
  static func ink(lit: Bool) -> NSColor { lit ? .textPrimary : .textSecondary }
}
