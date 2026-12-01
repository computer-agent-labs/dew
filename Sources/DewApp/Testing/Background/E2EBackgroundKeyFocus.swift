#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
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
/// (`CPSGetKeyFocusProcess`) must not be Dew while the front app (`CPSGetFrontProcess`, from LaunchServices) is another
/// app. A macOS update that takes the key focus some other way is caught there, whatever AppKit calls; so is a macOS
/// without those calls (the check would be off). The runner fails the test it happened in (`drainLeaks`). Methods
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
    if TestLaunch.has("e2e-background-keep-key-focus-steal") {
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
        if held == 0 { leaveAsReleased() }
        return true
      }
      if ours { return 0 }
      return originalRelease(object, release)
    }
    method_setImplementation(releaseMethod, imp_implementationWithBlock(releaseBlock))
    installed = true
    E2EBackground.log("key focus: -[NSApplication _stealKeyFocusWithOptions:] / -_releaseKeyFocus replaced")
  }

  /// Dew as a real release leaves it. While a stolen focus is held AppKit counts Dew active, so a window made key then
  /// (a popover handing the key back to its window as it closes) stays recorded as Dew's key window after the release,
  /// with `isKeyWindow` false; AppKit then takes the next click in that window as one in the app's key window and never
  /// asks `acceptsFirstMouse`. Really behind another app, Dew keeps no such window: deactivated, once nothing holds the
  /// focus again. On the next turn, outside AppKit's `resignKeyWindow`, which calls the release.
  ///
  /// A background run still counts Dew as in front (`PanelKeyboard.frontOverride`): the deactivation resigns the
  /// browser window that was key to Dew (dimmed, its toasts faded), so on the next turn it's told it's key again, as
  /// `ensureForeground` tells it. AppKit keeps no key window, so the next click still asks `acceptsFirstMouse`.
  private static func leaveAsReleased() {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        guard held == 0, keyboard() == .withFrontApp else { return }
        let looksKey = PanelKeyboard.frontOverride == true
          ? NSApp.windows.filter { ($0.windowController as? MainWindowController)?.app.isKeyWindow == true }.map(\.windowNumber) : []
        NSApp.deactivate()
        guard !looksKey.isEmpty else { return }
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            guard PanelKeyboard.frontOverride == true, NSApp.keyWindow == nil else { return }
            for window in NSApp.windows where looksKey.contains(window.windowNumber) && window.isVisible {
              guard let controller = window.windowController as? MainWindowController, !controller.app.isKeyWindow else { continue }
              controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            }
          }
        }
      }
    }
  }

  private static var watching = false
  /// The self-check: every non-activating panel becoming key, whether or not the replacement is in place.
  private static func watch() {
    watching = true
    NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
      guard let window = note.object as? NSWindow, window.styleMask.contains(.nonactivatingPanel) else { return }
      MainActor.assumeIsolated {
        // Named now: the later check doesn't need the window (it may be gone by then).
        let what = "\(NSStringFromClass(type(of: window))) #\(window.windowNumber)"
        let first = keyboard()
        // A leak or an unsettled answer as it becomes key is left to the check 0.2 s on: E2EBackgroundFront handing the
        // front back to the Finder reaches LaunchServices before the window server moves the key focus, so for a moment
        // both reads say leaked. A real steal lasts as long as the panel is key.
        let firstReport: String? = switch first {
        case .dewInFront, .withFrontApp, .unsettled: nil
        case .leaked, .unknown: report(first, what, at: "as it became key")
        }
        if case .unknown = first, let firstReport { leaks.append(firstReport) }   // the check is off: at once
        delayedChecks.append(Task { @MainActor [weak window] in
          try? await Task.sleep(for: .milliseconds(200))
          if window?.isKeyWindow == true {
            if let later = report(keyboard(), what, at: "0.2 s after it became key", last: true) { leaks.append(later) }
            return
          }
          // No longer key (or gone): a leak as it became key stands; an unsettled one fails only if macOS still can't say.
          switch first {
          case .leaked: if let firstReport { leaks.append(firstReport) }
          case .unsettled:
            let now = keyboard()
            switch now {
            case .unsettled, .unknown: if let later = report(now, what, at: "0.2 s after it became key", last: true) { leaks.append(later) }
            case .dewInFront, .withFrontApp, .leaked: break
            }
          case .dewInFront, .withFrontApp, .unknown: break
          }
        })
      }
    }
  }

  // As AppKit asks: CPSGetKeyFocusProcess(ProcessSerialNumber *, Boolean *) (its menu tracking; the window server) and
  // CPSGetFrontProcess(ProcessSerialNumber *) (its window ordering; LaunchServices' front app), each then
  // _CPSEqualProcess against kCurrentProcess.
  private typealias KeyFocusProcess = @convention(c) (UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt8>) -> Int32
  private typealias FrontProcess = @convention(c) (UnsafeMutablePointer<UInt32>) -> Int32
  private typealias EqualProcess = @convention(c) (UnsafePointer<UInt32>, UnsafePointer<UInt32>) -> UInt8
  private static let lookup = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
  private static let keyFocusProcess = dlsym(lookup, "CPSGetKeyFocusProcess").map { unsafeBitCast($0, to: KeyFocusProcess.self) }
  private static let frontProcess = dlsym(lookup, "_CPSGetFrontProcess").map { unsafeBitCast($0, to: FrontProcess.self) }
  private static let equalProcess = dlsym(lookup, "_CPSEqualProcess").map { unsafeBitCast($0, to: EqualProcess.self) }
  private static let current: [UInt32] = [0, 2]   // kCurrentProcess

  /// The Mac's keyboard: who has it (the window server) against the app in front (LaunchServices).
  enum Keyboard: Equatable {
    /// Dew is the front app (macOS gave it the front): its own keyboard.
    case dewInFront
    /// Another app is in front and has it.
    case withFrontApp
    /// Another app is in front and Dew has it: the person's typing goes to Dew.
    case leaked
    /// Can't be told right now (why): a call returned an error (e.g. no front app for a moment after it quit), or the
    /// front app changed between the reads. A moment later decides.
    case unsettled(String)
    /// This macOS doesn't have the calls (why): the check is off.
    case unknown(String)
  }

  /// Who has the Mac's keyboard and who's in front. Not `NSWorkspace.frontmostApplication`, which updates late: when
  /// macOS hands Dew the front, it still names the app before for a moment while the key focus is already Dew's. The
  /// front app (LaunchServices) and the key focus (the window server) don't change together, so the front is read before
  /// and after the key focus: Dew in front at either is Dew's own keyboard, two different front apps are unsettled, and
  /// a leak counts only when a second read says so too (E2EBackgroundFront handing the front back to the Finder lands in
  /// LaunchServices before the window server moves the key focus).
  static func keyboard() -> Keyboard {
    guard let keyFocusProcess, let frontProcess, let equalProcess else {
      return .unknown("no CPSGetKeyFocusProcess, _CPSGetFrontProcess or _CPSEqualProcess")
    }
    func isDew(_ process: [UInt32]) -> Bool { equalProcess(process, current) & 1 == 1 }
    func read() -> Keyboard {
      var before: [UInt32] = [0, 0], focus: [UInt32] = [0, 0], after: [UInt32] = [0, 0], flag: UInt8 = 0
      let beforeError = frontProcess(&before)
      guard beforeError == 0 else { return .unsettled("CPSGetFrontProcess returned \(beforeError)") }
      let focusError = keyFocusProcess(&focus, &flag)
      guard focusError == 0 else { return .unsettled("CPSGetKeyFocusProcess returned \(focusError)") }
      let afterError = frontProcess(&after)
      guard afterError == 0 else { return .unsettled("CPSGetFrontProcess returned \(afterError)") }
      if isDew(before) || isDew(after) { return .dewInFront }
      guard equalProcess(before, after) & 1 == 1 else { return .unsettled("the front app changed while it was asked") }
      return isDew(focus) ? .leaked : .withFrontApp
    }
    let first = read()
    return first == .leaked ? read() : first
  }

  /// `keyboard()`, asked again 0.2 s later when it's unsettled (the self-test's).
  static func settledKeyboard() async -> Keyboard {
    let first = keyboard()
    guard case .unsettled = first else { return first }
    try? await Task.sleep(for: .milliseconds(200))
    return keyboard()
  }

  /// The app in front, for messages (`NSWorkspace`, which can lag: never for deciding).
  static var frontAppName: String {
    guard let front = NSWorkspace.shared.frontmostApplication,
          front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return "the app in front" }
    return front.bundleIdentifier ?? "pid \(front.processIdentifier)"
  }

  /// What `result` fails the test with for the panel `what` (nil: nothing; an unsettled answer only on the `last` try).
  private static func report(_ result: Keyboard, _ what: String, at moment: String, last: Bool = false) -> String? {
    let replacement = installProblem.map { "; the replacement isn't in place either (\($0))" } ?? ""
    switch result {
    case .dewInFront, .withFrontApp: return nil
    case .leaked:
      return "\(what) took the Mac's keyboard from \(frontAppName) \(moment)" + (installProblem.map { " (\($0))" } ?? "")
    case .unknown(let why):
      return "\(what) became key \(moment), and this macOS can't be asked who has the Mac's keyboard (\(why)): the check is off" + replacement
    case .unsettled(let why):
      return last ? "\(what) became key, and \(moment) who has the Mac's keyboard still can't be told (\(why))" + replacement : nil
    }
  }

  /// Leaks since the last call (the runner fails the test they happened in), after the delayed checks pending now
  /// (0.2 s at most), so a panel made key at a test's end is that test's. Checks scheduled meanwhile go to the next call.
  static func drainLeaks() async -> [String] {
    let waiting = delayedChecks
    delayedChecks = []
    for check in waiting { await check.value }
    defer { leaks = [] }
    return leaks
  }
}
