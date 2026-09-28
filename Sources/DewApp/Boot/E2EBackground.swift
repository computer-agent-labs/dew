import AppKit
import ObjectiveC
import QuartzCore

/// `--e2e-background[=--e2e-space=<ManagedSpaceID>]`: automated runs while the Mac is in use.
/// - The app never activates itself (`open -g` launch; activation calls are skipped), so focus stays with the user.
/// - With `--e2e-space`, every window of the process is moved to that desktop (Space) BEFORE it is first ordered in
///   (NSWindow ordering is intercepted), plus a sweep for anything that got through — so nothing appears on the
///   user's desktop. Uses SkyLight's SLSMoveWindowsToManagedSpace on the process's own windows (dev/test only).
/// - Tests that would switch Spaces (HTML fullscreen) or show a window on every desktop (video PiP) are reported ENV.
/// Posted input stays app-local (`NSApp.postEvent`), so it never reaches other apps.
enum E2EBackground {
  static let enabled = ProcessInfo.processInfo.arguments.contains("--e2e-background")

  /// Target Space (ManagedSpaceID) for all windows, from `--e2e-space=<id>`.
  static let spaceID: UInt64? = ProcessInfo.processInfo.arguments
    .first { $0.hasPrefix("--e2e-space=") }
    .flatMap { UInt64($0.dropFirst("--e2e-space=".count)) }

  /// Why a test is not run in background mode (nil = run it).
  static func skipReason(testName: String) -> String? {
    guard enabled else { return nil }
    let n = testName.lowercased()
    if n.contains("picture-in-picture") || n.contains(" pip") || n.contains("pip:") || n.contains("meet-like") {
      return "background mode (--e2e-background): Picture-in-Picture windows appear on every desktop"
    }
    if n.contains("fullscreen") || n.contains("full screen") {
      return "background mode (--e2e-background): fullscreen switches Spaces"
    }
    return nil
  }

  // MARK: Keeping every window on the test desktop

  private typealias MainConnection = @convention(c) () -> Int32
  private typealias MoveWindowsToSpace = @convention(c) (Int32, CFArray, UInt64) -> Void
  private typealias ActiveSpace = @convention(c) (Int32) -> UInt64
  nonisolated(unsafe) private static var move: ((Int) -> Void)?
  nonisolated(unsafe) private static var activeSpace: (() -> UInt64)?
  nonisolated(unsafe) private static var moved = Set<Int>()

  /// Call first thing in main (before any window exists, and before the engine hooks NSWindow subclasses).
  @MainActor static func install() {
    guard enabled, let space = spaceID else { return }
    guard let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
          let connSym = dlsym(sky, "SLSMainConnectionID"), let moveSym = dlsym(sky, "SLSMoveWindowsToManagedSpace") else {
      // No way to keep windows off the user's desktop: refuse to show any (the run reports it).
      NSLog("E2EBackground: SkyLight symbols unavailable; windows can't be moved to space %llu", space)
      return
    }
    let connection = unsafeBitCast(connSym, to: MainConnection.self)()
    let moveFn = unsafeBitCast(moveSym, to: MoveWindowsToSpace.self)
    if let activeSym = dlsym(sky, "SLSGetActiveSpace") {
      let active = unsafeBitCast(activeSym, to: ActiveSpace.self)
      activeSpace = { active(connection) }
    }
    move = { number in
      guard number > 0 else { return }
      moveFn(connection, [NSNumber(value: number)] as CFArray, space)
      moved.insert(number)
    }
    // Ordering a window in goes through one of these (nested calls are passed through).
    swizzle(#selector(NSWindow.order(_:relativeTo:)), with: #selector(NSWindow.e2eBackground_order(_:relativeTo:)))
    swizzle(#selector(NSWindow.orderFront(_:)), with: #selector(NSWindow.e2eBackground_orderFront(_:)))
    swizzle(#selector(NSWindow.makeKeyAndOrderFront(_:)), with: #selector(NSWindow.e2eBackground_makeKeyAndOrderFront(_:)))
    swizzle(#selector(NSWindow.orderFrontRegardless), with: #selector(NSWindow.e2eBackground_orderFrontRegardless))
    // Sweep: windows ordered in by paths that bypass the hooks.
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
      MainActor.assumeIsolated {
        for w in NSApp.windows where w.isVisible && !moved.contains(w.windowNumber) && !restoring.contains(ObjectIdentifier(w)) {
          let alpha = w.alphaValue, ignores = w.ignoresMouseEvents
          w.alphaValue = 0
          w.ignoresMouseEvents = true
          move?(w.windowNumber)
          restoreWhenMoved(w, alpha: alpha, ignoresMouse: ignores, attempt: 0)
        }
      }
    }
  }

  nonisolated(unsafe) private static var ordering = Set<ObjectIdentifier>()

  nonisolated(unsafe) private static var restoring = Set<ObjectIdentifier>()

  /// Orders `window` in fully transparent and click-through, commits that (a window only reaches the window server
  /// when the transaction is flushed — before that it has no Space to move), moves it to the test desktop, and makes
  /// it visible again only once it has left the desktop the user is looking at.
  fileprivate static func showOnTestDesktop(_ window: NSWindow, _ orderIn: () -> Void) {
    let id = ObjectIdentifier(window)
    guard let move, !ordering.contains(id), !moved.contains(window.windowNumber) else { return orderIn() }
    ordering.insert(id)
    defer { ordering.remove(id) }
    let alpha = window.alphaValue, ignores = window.ignoresMouseEvents
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    orderIn()
    CATransaction.flush()
    move(window.windowNumber)
    restoreWhenMoved(window, alpha: alpha, ignoresMouse: ignores, attempt: 0)
  }

  /// Restores opacity / mouse handling once the window is on the test desktop or the user is looking at that desktop.
  /// A window that doesn't leave the user's desktop stays invisible and click-through (the sweep retries the move).
  private static func restoreWhenMoved(_ window: NSWindow, alpha: CGFloat, ignoresMouse: Bool, attempt: Int) {
    let id = ObjectIdentifier(window)
    restoring.insert(id)
    let userOnTestDesktop = activeSpace?() == spaceID
    if !window.isOnActiveSpace || userOnTestDesktop {
      window.alphaValue = alpha
      window.ignoresMouseEvents = ignoresMouse
      restoring.remove(id)
      return
    }
    if attempt % 10 == 9 { move?(window.windowNumber) }
    if attempt > 300 {  // ~3 s: give up on showing it; it stays invisible on the user's desktop
      NSLog("E2EBackground: window %ld didn't leave the user's desktop; left invisible", window.windowNumber)
      restoring.remove(id)
      return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak window] in
      MainActor.assumeIsolated {
        guard let window else { restoring.remove(id); return }
        restoreWhenMoved(window, alpha: alpha, ignoresMouse: ignoresMouse, attempt: attempt + 1)
      }
    }
  }

  private static func swizzle(_ original: Selector, with replacement: Selector) {
    guard let a = class_getInstanceMethod(NSWindow.self, original), let b = class_getInstanceMethod(NSWindow.self, replacement) else { return }
    method_exchangeImplementations(a, b)
  }
}

extension NSWindow {
  // Each replacement calls the original implementation (the selectors were exchanged).
  @objc fileprivate func e2eBackground_order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    if place == .out { return e2eBackground_order(place, relativeTo: otherWin) }
    E2EBackground.showOnTestDesktop(self) { e2eBackground_order(place, relativeTo: otherWin) }
  }

  @objc fileprivate func e2eBackground_orderFront(_ sender: Any?) {
    E2EBackground.showOnTestDesktop(self) { e2eBackground_orderFront(sender) }
  }

  @objc fileprivate func e2eBackground_makeKeyAndOrderFront(_ sender: Any?) {
    E2EBackground.showOnTestDesktop(self) { e2eBackground_makeKeyAndOrderFront(sender) }
  }

  @objc fileprivate func e2eBackground_orderFrontRegardless() {
    E2EBackground.showOnTestDesktop(self) { e2eBackground_orderFrontRegardless() }
  }
}
