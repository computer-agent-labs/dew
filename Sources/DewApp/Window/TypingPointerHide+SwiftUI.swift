import AppKit
import ObjectiveC
import SwiftUI

/// The pointer hidden while typing, kept from stopping SwiftUI's hover on macOS 27.
///
/// On macOS 27, once the pointer is hidden until it moves (`NSCursor.setHiddenUntilMouseMoves(true)`, which every text
/// field calls as a key is typed) and then moves, SwiftUI's `.onHover` stops answering in every window of the app until
/// the app is deactivated: no sidebar row, title ⋯ or button hovers again. A standalone SwiftUI app does the same, so
/// it's SwiftUI's or macOS's, not Dew's (E2E probes on macOS 27.2.1: `ui/title bar double-click` after the mini-window's
/// ⌄ list; a bare `.onHover` window, in Dew and on its own). Hidden with `NSCursor.hide()` and shown again on the next
/// move, it looks the same and hover keeps working (the same probes). AppKit's own text views make the call, so it's
/// swapped for the app at launch.
///
/// Today's app only: the AppKit app's hover is its own tracking areas, which this doesn't touch.
@MainActor enum TypingPointerHide {
  private static var installed = false
  /// Our `NSCursor.hide()` is in force (one, balanced by `show`).
  private static var hidden = false
  /// Watches the pointer while it's hidden (`hide`).
  private static var watch: Timer?
  private static var observers: [NSObjectProtocol] = []

  /// Swaps `+[NSCursor setHiddenUntilMouseMoves:]` for `hide` / `show`, once, on macOS 27 and later.
  static func install() {
    guard !installed else { return }
    installed = true
    guard #available(macOS 27, *),
          let system = class_getClassMethod(NSCursor.self, #selector(NSCursor.setHiddenUntilMouseMoves(_:))),
          let ours = class_getClassMethod(NSCursor.self, #selector(NSCursor.dewSetHiddenUntilMouseMoves(_:)))
    else { return }
    method_exchangeImplementations(system, ours)
  }

  /// Hidden until the pointer next moves, anywhere, or Dew stops being the active app.
  ///
  /// The move is read from where the pointer is, 60 times a second while it's hidden, not from events: AppKit hands
  /// moves only to windows that ask for them, and the window server shows the system's hidden pointer on any move at all.
  static func hide() {
    guard !hidden else { return }
    hidden = true
    NSCursor.hide()
    let start = NSEvent.mouseLocation
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
      MainActor.assumeIsolated { if NSEvent.mouseLocation != start { show() } }
    }
    // Common modes: menus, drags and live resizes run their own loops.
    RunLoop.main.add(timer, forMode: .common)
    watch = timer
    // Another app in front, or a menu opening: shown at once.
    let center = NotificationCenter.default
    for name in [NSApplication.didResignActiveNotification, NSMenu.didBeginTrackingNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { show() }
      })
    }
  }

  /// Shown again, if this hid it.
  static func show() {
    guard hidden else { return }
    hidden = false
    NSCursor.unhide()
    watch?.invalidate()
    watch = nil
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
  }
}

extension NSCursor {
  /// `setHiddenUntilMouseMoves(_:)` once `TypingPointerHide.install` swapped it in (macOS 27).
  @objc class func dewSetHiddenUntilMouseMoves(_ flag: Bool) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { flag ? TypingPointerHide.hide() : TypingPointerHide.show() }
    } else {
      Task { @MainActor in flag ? TypingPointerHide.hide() : TypingPointerHide.show() }
    }
  }
}
