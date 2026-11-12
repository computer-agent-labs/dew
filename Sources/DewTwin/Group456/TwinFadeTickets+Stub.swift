import AppKit

/// Each part's fade asks, until they're counted: every ticket is current, so a delayed hide always runs.
struct TwinFadeTickets {
  mutating func take(_ part: AnyObject) -> Int { 0 }

  func isCurrent(_ ticket: Int, for part: AnyObject) -> Bool { true }
}

extension NSView {
  /// The subview holding `view`: none yet, so clicks land where AppKit puts them.
  func twinChild(holding view: NSView) -> NSView? { nil }

  /// A click past the parts on their way out: none yet.
  func twinHitSubviews(_ point: NSPoint, skipping going: (NSView) -> Bool) -> NSView? { nil }
}
