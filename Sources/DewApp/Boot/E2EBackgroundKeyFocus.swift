import AppKit
import ObjectiveC

/// Background mode: a Dew panel taking key leaves the Mac's keyboard with the app in front.
///
/// A `.nonactivatingPanel` (DewPopover's panel, mini-windows, Quick Search) made key while Dew is inactive takes the
/// Mac's key focus without activating Dew: `-[NSWindow becomeKeyWindow]` calls `-[NSApplication
/// _stealKeyFocusWithOptions:]`, AppKit's one call of `CPSStealKeyFocusReturningID` for a window, and
/// `-[NSWindow resignKeyWindow]` gives it back through `-[NSApplication _releaseKeyFocus]`. In a background run the
/// user's typing went to the test Dew while one of its popovers was open.
///
/// In background mode both are replaced: the steal reports success without asking the window server, and its release
/// does nothing. AppKit's own bookkeeping runs as before (the panel becomes key inside Dew, `isActive` reads true
/// while it is, both reset on resign), so the keys a run posts (app-local) still reach the panel.
///
/// Self-check: after any non-activating panel becomes key, the window server's key-focus process
/// (`CPSGetKeyFocusProcess`) must not be Dew while its front process (`CPSGetFrontProcess`) is another app. A macOS
/// update that takes the key focus some other way is caught there, whatever AppKit calls; so is a window server that
/// can't be asked any more (the check would be off). The runner fails the test it happened in (`drainLeaks`). Methods
/// that are gone or changed shape are reported too (`installProblem`), and checked by the self-test
/// `background: a panel taking key leaves the Mac's keyboard with the app in front`.
@MainActor
enum E2EBackgroundKeyFocus {
  /// Why the replacement isn't in place (nil when it is, or outside background mode).
  private(set) static var installProblem: String?
  private(set) static var installed = false
  /// Steals answered without the window server.
  private(set) static var intercepted = 0
  /// Steals answered and not yet released.
  private static var held = 0
  private static var leaks: [String] = []
  /// Checks 0.2 s after a panel became key, not run yet: the runner waits for them, so none lands in the next test.
  private static var delayedChecks: [Task<Void, Never>] = []

  static func install() {
    guard !installed, installProblem == nil, !watching else { return }
    watch()
    // The self-check's own check: with the replacement left out, its self-test and the runner must fail.
    if ProcessInfo.processInfo.arguments.contains("--e2e-background-keep-key-focus-steal") {
      installProblem = "left out (--e2e-background-keep-key-focus-steal)"
      return
    }
    let app: AnyClass = NSApplication.self
    let steal = NSSelectorFromString("_stealKeyFocusWithOptions:"), release = NSSelectorFromString("_releaseKeyFocus")
    guard let stealMethod = class_getInstanceMethod(app, steal), let releaseMethod = class_getInstanceMethod(app, release) else {
      installProblem = "AppKit has no -[NSApplication _stealKeyFocusWithOptions:] or -_releaseKeyFocus"
      return
    }
    // int (id, SEL, unsigned) and int (id, SEL): the replacements below assume a 32-bit (or narrower) integer result.
    let small: Set<String> = ["i", "I", "s", "S", "c", "C"], integer = small.union(["l", "L", "q", "Q"])
    func type(_ copy: UnsafeMutablePointer<CChar>) -> String { defer { free(copy) }; return String(cString: copy) }
    let stealShape = (type(method_copyReturnType(stealMethod)), method_getNumberOfArguments(stealMethod),
                      method_copyArgumentType(stealMethod, 2).map(type) ?? "")
    let releaseShape = (type(method_copyReturnType(releaseMethod)), method_getNumberOfArguments(releaseMethod))
    guard small.contains(stealShape.0), stealShape.1 == 3, integer.contains(stealShape.2),
          small.contains(releaseShape.0), releaseShape.1 == 2 else {
      installProblem = "AppKit's key-focus methods changed shape: steal \(stealShape), release \(releaseShape)"
      return
    }
    let stealBlock: @convention(block) (AnyObject, UInt32) -> Int32 = { _, _ in
      MainActor.assumeIsolated { intercepted += 1; held += 1 }
      return 0
    }
    method_setImplementation(stealMethod, imp_implementationWithBlock(stealBlock))
    let originalRelease = unsafeBitCast(method_getImplementation(releaseMethod), to: (@convention(c) (AnyObject, Selector) -> Int32).self)
    let releaseBlock: @convention(block) (AnyObject) -> Int32 = { object in
      let ours = MainActor.assumeIsolated { () -> Bool in
        guard held > 0 else { return false }
        held -= 1
        return true
      }
      if ours { return 0 }
      return originalRelease(object, release)
    }
    method_setImplementation(releaseMethod, imp_implementationWithBlock(releaseBlock))
    installed = true
    E2EBackground.log("key focus: -[NSApplication _stealKeyFocusWithOptions:] / -_releaseKeyFocus replaced")
  }

  private static var watching = false
  /// The self-check: every non-activating panel becoming key, whether or not the replacement is in place.
  private static func watch() {
    watching = true
    NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
      guard let window = note.object as? NSWindow, window.styleMask.contains(.nonactivatingPanel) else { return }
      MainActor.assumeIsolated {
        check(window, at: "as it became key")
        delayedChecks.append(Task { @MainActor [weak window] in
          try? await Task.sleep(for: .milliseconds(200))
          if let window, window.isKeyWindow { check(window, at: "0.2 s after it became key") }
        })
      }
    }
  }

  // As AppKit asks: CPSGetKeyFocusProcess(ProcessSerialNumber *, Boolean *) (its menu tracking) and
  // CPSGetFrontProcess(ProcessSerialNumber *) (its window ordering), each then _CPSEqualProcess against kCurrentProcess.
  private typealias KeyFocusProcess = @convention(c) (UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt8>) -> Int32
  private typealias FrontProcess = @convention(c) (UnsafeMutablePointer<UInt32>) -> Int32
  private typealias EqualProcess = @convention(c) (UnsafePointer<UInt32>, UnsafePointer<UInt32>) -> UInt8
  private static let lookup = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
  private static let keyFocusProcess = dlsym(lookup, "CPSGetKeyFocusProcess").map { unsafeBitCast($0, to: KeyFocusProcess.self) }
  private static let frontProcess = dlsym(lookup, "_CPSGetFrontProcess").map { unsafeBitCast($0, to: FrontProcess.self) }
  private static let equalProcess = dlsym(lookup, "_CPSEqualProcess").map { unsafeBitCast($0, to: EqualProcess.self) }
  private static let current: [UInt32] = [0, 2]   // kCurrentProcess

  /// The Mac's keyboard, as the window server sees it.
  enum Keyboard: Equatable {
    /// Dew is the front process (macOS gave it the front): its own keyboard.
    case dewInFront
    /// Another app is in front and has it.
    case withFrontApp
    /// Another app is in front and Dew has it: the person's typing goes to Dew.
    case leaked
    /// The window server can't be asked (why).
    case unknown(String)
  }

  /// Who has the Mac's keyboard and who's in front, both from the window server. Not `NSWorkspace.frontmostApplication`,
  /// which updates late: when macOS hands Dew the front, it still names the app before for a moment while the key focus
  /// is already Dew's. The key focus is read first, so Dew taking the front between the two reads isn't a leak.
  static func keyboard() -> Keyboard {
    guard let keyFocusProcess, let frontProcess, let equalProcess else {
      return .unknown("no CPSGetKeyFocusProcess, _CPSGetFrontProcess or _CPSEqualProcess")
    }
    var focus: [UInt32] = [0, 0], front: [UInt32] = [0, 0], flag: UInt8 = 0
    let focusError = keyFocusProcess(&focus, &flag)
    guard focusError == 0 else { return .unknown("CPSGetKeyFocusProcess returned \(focusError)") }
    let frontError = frontProcess(&front)
    guard frontError == 0 else { return .unknown("CPSGetFrontProcess returned \(frontError)") }
    if equalProcess(front, current) & 1 == 1 { return .dewInFront }
    return equalProcess(focus, current) & 1 == 1 ? .leaked : .withFrontApp
  }

  /// The app in front, for messages (`NSWorkspace`, which can lag: never for deciding).
  static var frontAppName: String {
    guard let front = NSWorkspace.shared.frontmostApplication,
          front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return "the app in front" }
    return front.bundleIdentifier ?? "pid \(front.processIdentifier)"
  }

  private static func check(_ window: NSWindow, at moment: String) {
    let what = "\(NSStringFromClass(type(of: window))) #\(window.windowNumber)"
    switch keyboard() {
    case .dewInFront, .withFrontApp: break
    case .leaked:
      leaks.append("\(what) took the Mac's keyboard from \(frontAppName) \(moment)" + (installProblem.map { " (\($0))" } ?? ""))
    case .unknown(let why):
      leaks.append("\(what) became key \(moment), and the window server can't be asked who has the Mac's keyboard (\(why)): "
                   + "the check is off" + (installProblem.map { "; the replacement isn't in place either (\($0))" } ?? ""))
    }
  }

  /// Leaks since the last call (the runner fails the test they happened in), after the delayed checks still to run
  /// (0.2 s at most), so a panel made key at a test's end is that test's.
  static func drainLeaks() async -> [String] {
    while !delayedChecks.isEmpty {
      let waiting = delayedChecks
      delayedChecks = []
      for check in waiting { await check.value }
    }
    defer { leaks = [] }
    return leaks
  }
}
