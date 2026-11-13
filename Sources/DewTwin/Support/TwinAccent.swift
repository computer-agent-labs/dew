import AppKit

/// SwiftUI's `.tint(color)` on AppKit's controls, as today's app gets it.
@MainActor
enum TwinAccent {
  /// A switch's "on" track in `color`: SwiftUI's `Toggle(...).toggleStyle(.switch).tint(color)` is an NSSwitch underneath
  /// (its `PlatformSwitch`), and its tint is that switch's track colour, `trackColor`, which AppKit's header doesn't
  /// list (measured on macOS 27: a tinted SwiftUI switch's NSSwitch reads the tint back). Setting the same property gives
  /// today's look and motion from AppKit's own switch. Where a macOS has no such property (before macOS 26), the switch
  /// keeps the Mac's accent: not reachable on any Mac we run (all on macOS 27), so it isn't redrawn by hand.
  static func apply(_ color: NSColor?, to toggle: NSSwitch) {
    guard toggle.responds(to: NSSelectorFromString("setTrackColor:")) else {
      TwinStub.notBuilt("switch tint before macOS 26 (NSSwitch has no trackColor): not reachable on any Mac we run (all on macOS 27)")
      return
    }
    if let current = toggle.value(forKey: "trackColor") as? NSColor, let color, current == color { return }
    toggle.setValue(color, forKey: "trackColor")
  }
}
