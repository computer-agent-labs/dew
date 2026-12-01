import AppKit

/// A tint colour on AppKit's controls: the property SwiftUI's `.tint(color)` sets.
@MainActor
enum Accent {
  /// A switch's "on" track in `color`: SwiftUI's `Toggle(...).toggleStyle(.switch).tint(color)` is an NSSwitch
  /// underneath (its `PlatformSwitch`), and its tint is that switch's track colour, `trackColor`, which AppKit's header
  /// doesn't list (measured on macOS 27: a tinted SwiftUI switch's NSSwitch reads the tint back). Setting that property
  /// tints AppKit's own switch, its look and motion its own. Where a macOS has no such property (macOS 15), the switch
  /// keeps the Mac's accent in a key window, as a tinted SwiftUI switch did there; nothing is redrawn by hand.
  static func apply(_ color: NSColor?, to toggle: NSSwitch) {
    guard toggle.responds(to: NSSelectorFromString("setTrackColor:")) else { return }
    if let current = toggle.value(forKey: "trackColor") as? NSColor, let color, current == color { return }
    toggle.setValue(color, forKey: "trackColor")
  }
}
