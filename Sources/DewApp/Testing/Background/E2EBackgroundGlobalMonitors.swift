#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import ObjectiveC

/// Background mode (`--e2e-background`): global event monitors (`NSEvent.addGlobalMonitorForEvents`) hear nothing.
///
/// A global monitor hears real input sent to other apps. In a background run that's the person's, or a foreground run's
/// beside it: DewPopover's (a click in another app closes a transient popover; Dew's only global monitor) closed a
/// background test's open popover whenever a foreground test clicked anywhere on the Mac. Here every global monitor is
/// installed as asked, so `NSEvent.removeMonitor` takes it away as before, but its handler is never called; what it
/// would have heard is counted (`dropped`). A background test's own input is app-local (`NSApp.postEvent`) and never
/// reached a global monitor anyway. Real runs are untouched.
@MainActor
enum E2EBackgroundGlobalMonitors {
  /// Events global monitors heard and didn't pass on (their handlers run on the main thread).
  nonisolated(unsafe) private(set) static var dropped = 0
  private(set) static var installed = false

  static func install() {
    guard TestLaunch.isBackground, !installed else { return }
    guard let original = class_getClassMethod(NSEvent.self, NSSelectorFromString("addGlobalMonitorForEventsMatchingMask:handler:")),
          let replacement = class_getClassMethod(NSEvent.self, #selector(NSEvent.e2eBackground_addGlobalMonitor(matching:handler:))) else {
      E2EBackground.log("global monitors: no +[NSEvent addGlobalMonitorForEventsMatchingMask:handler:], left as it is")
      return
    }
    method_exchangeImplementations(original, replacement)
    installed = true
  }

  fileprivate nonisolated static func drop() { dropped += 1 }
}

extension NSEvent {
  /// Reached through AppKit's selector (exchanged); its own name reaches AppKit's, with a handler that only counts.
  @objc(e2eBackground_addGlobalMonitorForEventsMatchingMask:handler:)
  fileprivate class func e2eBackground_addGlobalMonitor(matching mask: NSEvent.EventTypeMask,
                                                        handler: @escaping (NSEvent) -> Void) -> Any? {
    e2eBackground_addGlobalMonitor(matching: mask) { _ in E2EBackgroundGlobalMonitors.drop() }
  }
}
