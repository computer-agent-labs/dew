import AppKit

/// The modifier keys of the last click in the app's windows (pages included), for the link it opened
/// (`TabRuntime.linkClickModifiers`): Chromium tells how a link opens (a ⌘-click: a background page), not every key that
/// was held, and a ⌘⌥-click opens it in Peek. A page opens the link a moment after the click, when ⌥ may be up already.
@MainActor
final class LinkClickModifiers {
  static let shared = LinkClickModifiers()
  /// How long after its click a link still counts as opened by it.
  static let clickWindow: TimeInterval = 1

  private var last: (flags: NSEvent.ModifierFlags, time: TimeInterval)?
  private var monitor: Any?

  private init() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
      nonisolated(unsafe) let e = event
      MainActor.assumeIsolated { self?.last = (e.modifierFlags, e.timestamp) }
      return event
    }
  }

  /// The keys held at the last click while its link may still be opening, with the keys held now.
  func current() -> NSEvent.ModifierFlags {
    guard let last, ProcessInfo.processInfo.systemUptime - last.time < Self.clickWindow else { return NSEvent.modifierFlags }
    return last.flags.union(NSEvent.modifierFlags)
  }
}
