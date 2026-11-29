#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import ObjectiveC
import QuartzCore

/// `--e2e-background[=--e2e-space=<ManagedSpaceID>]`: automated runs while someone uses the Mac.
/// - The app never activates itself (`open -g` launch; activation calls are skipped), so focus stays with the person.
/// - With `--e2e-space`, every window of the process is moved to that desktop (Space) BEFORE it is first ordered in
///   (NSWindow ordering is intercepted), plus a sweep for anything that got through — so nothing appears on the
///   person's desktop. Uses SkyLight's SLSMoveWindowsToManagedSpace on the process's own windows (dev/test only).
/// - Tests that would switch Spaces (HTML fullscreen) or show a window on every desktop (video PiP) are reported ENV.
/// Posted input stays app-local (`NSApp.postEvent`), so it never reaches other apps. Posted mouse events move the test's
/// own pointer (`E2EVirtualPointer`), so hover and scroll work without the real screen.
/// - Trackpad haptics are skipped (`Haptics.perform`): they reach the real trackpad from any desktop, so a background
///   run's drag tests would make it vibrate under the person's hand.
/// - A key nothing takes doesn't beep (`NSResponder.noResponder(for:)`): the person would hear the alert sound of a key
///   no app accepts. A posted key often has no field to go to in an inactive app. Text views calling `NSBeep()`
///   themselves (⌫ in an empty field) still beep.
/// - The clipboard and the find pasteboard are this process's own (`NSPasteboard.general`, `.find`; Chromium asks for
///   the same ones). The real ones are shared across the Mac: tests copying would overwrite what the person copied, and
///   runs side by side would read each other's text.
enum E2EBackground {
  static let enabled = TestLaunch.isBackground

  /// Target Space (ManagedSpaceID) for all windows, from `--e2e-space=<id>`, or a dev copy's `--dev-space=<id>` (the
  /// windows' placement alone: none of the rest of background mode).
  static let spaceID: UInt64? = TestLaunch.backgroundSpace ?? TestLaunch.devSpace
  /// A dev copy's `--dev-space`: windows are held for its desktop only while the person is elsewhere, and its menus not
  /// while it's the active app (`DesktopHold`), so its menus' submenus, popovers and tooltips open as in any copy.
  static let devCopy = TestLaunch.backgroundSpace == nil && TestLaunch.devSpace != nil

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

  // MARK: The clipboard

  /// The Mac's real clipboard, kept only so a test can see nothing wrote to it (`changeCount`): what's on it is the user's.
  nonisolated(unsafe) private(set) static var systemClipboard: NSPasteboard?
  nonisolated(unsafe) fileprivate static var privatePasteboards: [NSPasteboard.Name: NSPasteboard] = [:]

  @MainActor private static func installPrivatePasteboards() {
    systemClipboard = NSPasteboard.general
    let process = ProcessInfo.processInfo.processIdentifier
    for name in [NSPasteboard.Name.general, .find] {
      privatePasteboards[name] = NSPasteboard(name: NSPasteboard.Name("com.dewbrowser.macos.e2e.\(process).\(name.rawValue)"))
    }
    let type: AnyClass = NSPasteboard.self
    for (original, replacement) in [("generalPasteboard", #selector(NSPasteboard.e2eBackground_general)),
                                    ("pasteboardWithName:", #selector(NSPasteboard.e2eBackground_pasteboard(name:)))] {
      if let a = class_getClassMethod(type, NSSelectorFromString(original)), let b = class_getClassMethod(type, replacement) {
        method_exchangeImplementations(a, b)
      }
    }
    // The pasteboard server keeps a named pasteboard until it's released.
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
      for pasteboard in privatePasteboards.values { pasteboard.releaseGlobally() }
    }
  }

  // MARK: Keeping every window on the test desktop

  /// Diagnostics: /tmp/dew-e2e-background-<pid>.log (every hide / move / restore).
  nonisolated(unsafe) private static var logHandle: FileHandle? = {
    let path = "/tmp/dew-e2e-background-\(ProcessInfo.processInfo.processIdentifier).log"
    FileManager.default.createFile(atPath: path, contents: nil)
    return FileHandle(forWritingAtPath: path)
  }()
  static func log(_ s: @autoclosure () -> String) {
    guard enabled, let h = logHandle else { return }   // a dev copy's `--dev-space` writes no log file
    h.write((String(format: "%.3f ", Date().timeIntervalSince1970) + s() + "\n").data(using: .utf8)!)
  }
  private static func describe(_ w: NSWindow) -> String {
    "#\(w.windowNumber) \(NSStringFromClass(type(of: w))) \(Int(w.frame.width))x\(Int(w.frame.height)) alpha=\(w.alphaValue) visible=\(w.isVisible) onActive=\(w.isOnActiveSpace) spaces=\(spacesOf?(w.windowNumber) ?? []) active=\(activeSpace?() ?? 0)"
  }

  private typealias MainConnection = @convention(c) () -> Int32
  private static let skyLightPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"

  /// This process's main WindowServer connection (SkyLight's SLSMainConnectionID, CGSMainConnectionID), looked up by
  /// name at run time; nil when it can't be had. Also how macOS 15's key-focus log lines name the app (the ui click
  /// specs' keyboard check, KeyFocusLog).
  nonisolated static func mainConnection() -> Int32? {
    guard let sky = dlopen(skyLightPath, RTLD_NOW), let symbol = dlsym(sky, "SLSMainConnectionID") else { return nil }
    let id = unsafeBitCast(symbol, to: MainConnection.self)()
    return id > 0 ? id : nil
  }
  private typealias MoveWindowsToSpace = @convention(c) (Int32, CFArray, UInt64) -> Void
  private typealias ActiveSpace = @convention(c) (Int32) -> UInt64
  private typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
  nonisolated(unsafe) private static var spacesOf: ((Int) -> [UInt64])?
  /// Original opacity / mouse handling of windows kept invisible until they are on the test desktop.
  @MainActor private final class HiddenWindow {
    var alpha: CGFloat
    let ignoresMouse: Bool
    var deadline: DispatchTime?

    init(_ window: NSWindow) {
      alpha = window.alphaValue
      ignoresMouse = window.ignoresMouseEvents
    }
  }
  @MainActor private static let hidden = NSMapTable<NSWindow, HiddenWindow>.weakToStrongObjects()
  nonisolated(unsafe) private static var move: (@MainActor (NSWindow) -> Void)?
  /// Hidden desktops of other screens (`useDesktop(_:for:)`), by display: a window framed on one of them goes there.
  nonisolated(unsafe) private static var displayDesktops: [CGDirectDisplayID: UInt64] = [:]

  /// Windows framed on `display` go to `space`, that screen's own hidden desktop, instead of the test desktop on the main
  /// display: a test Mac's 2x screen (`PixelScreen`, `--e2e-pixel-display` / `--e2e-pixel-space`). Moved to the test
  /// desktop, a window takes the main display's scale; on its own screen's hidden desktop it keeps that screen's, and no
  /// screen shows it either.
  @MainActor static func useDesktop(_ space: UInt64, for display: CGDirectDisplayID) {
    guard enabled, spaceID != nil, displayDesktops[display] != space else { return }
    if displayDesktops.isEmpty { checkWindowsAsTheyMove() }
    displayDesktops[display] = space
    log("windows framed on display \(display) go to its hidden desktop \(space)")
  }

  /// The desktops `window` is on, as the window server has it (empty outside background mode's test desktop).
  @MainActor static func desktops(of window: NSWindow) -> [UInt64] { spacesOf?(window.windowNumber) ?? [] }

  /// Hidden by background mode until the window server has it on the desktop it belongs on (`restoreWhenOnTestDesktop`).
  @MainActor static func isHeldHidden(_ window: NSWindow) -> Bool { hidden.object(forKey: window) != nil }
  nonisolated(unsafe) private static var activeSpace: (() -> UInt64)?
  nonisolated(unsafe) private static var moved = Set<Int>()

  /// Call first thing in main (before any window exists, and before the engine hooks NSWindow subclasses).
  /// Beeps for keys nothing took that background mode kept quiet (E2E: the beep can't be heard from inside).
  @MainActor private(set) static var silencedBeeps = 0
  @MainActor fileprivate static func silenceBeep() { silencedBeeps += 1 }

  /// Gives the front back when macOS hands it to Dew (`E2EBackgroundFront`).
  @MainActor private(set) static var front: E2EBackgroundFront?

  /// The App Nap hold for the whole run (`holdOffAppNap`), kept so it's never ended.
  nonisolated(unsafe) private static var awake: NSObjectProtocol?

  /// App Nap held off: an inactive app whose windows are all on a desktop that isn't shown is napped about half a minute
  /// in, and its timers are coalesced to half a second and more, so every `Task.sleep` a test paces input with
  /// (`E2EInput.drag`'s 8 ms steps) takes that long: a docked-row drag of 0.8 s took 7.7 s, then 28 s, then 59 s, and
  /// `ui/your buttons: a space dropped into the docked row…` ran out of its 150 s. The test desktop stands for the one
  /// in front (as for occlusion, `E2EVirtualPointer`), where a person's Dew isn't napped.
  @MainActor private static func holdOffAppNap() {
    awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                  reason: "E2E background run: the test desktop stands for the one in front")
  }

  @MainActor static func install() {
    log("install enabled=\(enabled) spaceID=\(spaceID.map(String.init) ?? "nil") args=\(ProcessInfo.processInfo.arguments.dropFirst().joined(separator: " "))")
    E2EVirtualPointer.install()
    if E2EHiddenDisplay.requested && !enabled {
      E2EHiddenDisplay.install()  // records a refusal and exits before any windows can be created
    }
    if enabled {
      if let a = class_getInstanceMethod(NSResponder.self, #selector(NSResponder.noResponder(for:))),
         let b = class_getInstanceMethod(NSResponder.self, #selector(NSResponder.e2eBackground_noResponder(for:))) {
        method_exchangeImplementations(a, b)
      }
      installPrivatePasteboards()
      holdOffAppNap()   // the test desktop isn't napped, as the one in front isn't
      E2EBackgroundKeyFocus.install()   // a panel taking key leaves the Mac's keyboard with the app in front
      E2EBackgroundGlobalMonitors.install()   // other apps' real input (a foreground run's clicks) reaches no handler
      if !E2EBackgroundFront.keepsFront {
        let front = E2EBackgroundFront.live()
        self.front = front
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated { front.appBecameActive() }
        }
      }
    }
    if E2EHiddenDisplay.requested {
      guard installWindowHooks() else { E2EHiddenDisplay.refuse("window ordering hooks unavailable") }
      E2EHiddenDisplay.install()
      return
    }
    guard let space = spaceID else { return }
    guard let sky = dlopen(skyLightPath, RTLD_NOW), let connection = mainConnection(),
          let moveSym = dlsym(sky, "SLSMoveWindowsToManagedSpace") else {
      // No way to keep windows off the person's desktop: refuse to show any (the run reports it).
      NSLog("E2EBackground: SkyLight symbols unavailable; windows can't be moved to space %llu", space)
      return
    }
    let moveFn = unsafeBitCast(moveSym, to: MoveWindowsToSpace.self)
    if let activeSym = dlsym(sky, "SLSGetActiveSpace") {
      let active = unsafeBitCast(activeSym, to: ActiveSpace.self)
      activeSpace = { active(connection) }
    }
    guard let spacesSym = dlsym(sky, "SLSCopySpacesForWindows") else {
      NSLog("E2EBackground: SLSCopySpacesForWindows unavailable; windows can't be verified on space %llu", space)
      return
    }
    let copySpaces = unsafeBitCast(spacesSym, to: CopySpacesForWindows.self)
    spacesOf = { number in
      ((copySpaces(connection, 0x7, [NSNumber(value: number)] as CFArray)?.takeRetainedValue() as? [NSNumber]) ?? []).map(\.uint64Value)
    }
    move = { window in
      let number = window.windowNumber
      guard number > 0 else { return }
      moveFn(connection, [NSNumber(value: number)] as CFArray, targetDesktop(window) ?? space)
      moved.insert(number)
    }
    installWindowHooks()
    // Invariant, every 50 ms: no visible window of this process on any desktop but the test desktop. Catches windows
    // ordered in by paths that bypass the hooks, and any window AppKit / the window server put back elsewhere.
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
      MainActor.assumeIsolated {
        for w in NSApp.windows { sweep(w) }
      }
    }
  }

  /// A window moved onto a screen with a hidden desktop of its own (`useDesktop(_:for:)`) lands on that screen's shown
  /// desktop: checked at once, not at the next sweep. Only once there's such a screen, so other runs go on as before.
  @MainActor private static func checkWindowsAsTheyMove() {
    for name in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
        nonisolated(unsafe) let window = note.object as? NSWindow   // posted on the main queue, read there
        MainActor.assumeIsolated { window.map(sweep) }
      }
    }
  }

  /// One window of the sweep: a visible one off the desktop it belongs on is hidden, moved there, and shown once it's there.
  @MainActor private static func sweep(_ w: NSWindow) {
    guard w.isVisible, w.windowNumber > 0 else { return }
    let active = devCopy ? activeSpace?() : nil
    if hidden.object(forKey: w) != nil {  // already hidden, waiting to arrive (restoreWhenOnTestDesktop)
      if !holds(w, active: active) { release(w, "sweep: no longer held") }  // the person came to a dev copy's desktop
      return
    }
    if !holds(w, active: active) { return }  // a dev copy's menu, or anything while its desktop is in use
    if moved.contains(w.windowNumber) && w.alphaValue == 0 { return }  // transparent and already moved
    if onTestDesktop(w) { moved.insert(w.windowNumber); return }
    if w.alphaValue == 0 {
      // Transparent windows (the engine's ghost / Chrome windows) are moved too: windows Chrome attaches to them
      // (e.g. the extension install dialog) open on their parent's desktop.
      move?(w)
      return
    }
    log("sweep: visible off the test desktop → hide+move \(describe(w))")
    hide(w)
    move?(w)
    restoreWhenOnTestDesktop(w, attempt: 0)
  }

  @discardableResult
  @MainActor private static func installWindowHooks() -> Bool {
    // Order-in, attached child windows, fading and reorder after an order-out.
    let pairs: [(Selector, Selector)] = [
      (#selector(NSWindow.order(_:relativeTo:)), #selector(NSWindow.e2eBackground_order(_:relativeTo:))),
      (#selector(NSWindow.orderFront(_:)), #selector(NSWindow.e2eBackground_orderFront(_:))),
      (#selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(NSWindow.e2eBackground_makeKeyAndOrderFront(_:))),
      (#selector(NSWindow.orderFrontRegardless), #selector(NSWindow.e2eBackground_orderFrontRegardless)),
      (#selector(NSWindow.addChildWindow(_:ordered:)), #selector(NSWindow.e2eBackground_addChildWindow(_:ordered:))),
      (#selector(setter: NSWindow.alphaValue), #selector(NSWindow.e2eBackground_setAlphaValue(_:))),
      (#selector(NSWindow.orderOut(_:)), #selector(NSWindow.e2eBackground_orderOut(_:))),
    ]
    return pairs.map { swizzle($0.0, with: $0.1) }.allSatisfy { $0 }
  }

  fileprivate static func orderedOut(_ window: NSWindow) {
    moved.remove(window.windowNumber)
  }

  /// Whether `window` waits, invisible, until it's on the test desktop (`DesktopHold`): always in background mode.
  @MainActor private static func holds(_ window: NSWindow, active: UInt64?) -> Bool {
    guard let spaceID else { return true }
    return DesktopHold.holds(devCopy: devCopy, level: window.level.rawValue, joinsAllSpaces: joinsAllSpaces(window),
                             desktop: spaceID, active: active, appActive: NSApp.isActive)
  }

  /// A dev copy's window on every desktop (Chromium's Picture in Picture): never on the dev desktop alone, so it's
  /// taken as placed (`DesktopHold`). Background mode keeps holding it.
  @MainActor private static func joinsAllSpaces(_ window: NSWindow) -> Bool {
    devCopy && window.collectionBehavior.contains(.canJoinAllSpaces)
  }

  /// The hidden desktop of the screen `window` is framed on (`useDesktop(_:for:)`); nil for the main display's test desktop.
  @MainActor private static func targetDesktop(_ window: NSWindow) -> UInt64? {
    guard !displayDesktops.isEmpty,
          let number = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
    return displayDesktops[number.uint32Value]
  }

  /// On the desktop it belongs on: its screen's hidden desktop (`useDesktop(_:for:)`), else the test desktop.
  @MainActor private static func onTestDesktop(_ window: NSWindow) -> Bool {
    guard let spacesOf, let target = targetDesktop(window) ?? spaceID else { return false }
    let spaces = spacesOf(window.windowNumber)
    return !spaces.isEmpty && spaces.allSatisfy { $0 == target }
  }

  /// Setter hook: while `window` waits to arrive on the test desktop, remember the requested alpha instead.
  @MainActor fileprivate static func interceptAlpha(_ window: NSWindow, _ alpha: CGFloat) -> Bool {
    guard !applyingSaved, let saved = hidden.object(forKey: window) else { return false }
    saved.alpha = alpha
    return true
  }

  nonisolated(unsafe) private static var applyingSaved = false

  @MainActor private static func hide(_ window: NSWindow) {
    if hidden.object(forKey: window) == nil { hidden.setObject(HiddenWindow(window), forKey: window) }
    applyingSaved = true  // our own 0 must not replace the remembered alpha
    window.alphaValue = 0
    applyingSaved = false
    if let display = E2EHiddenDisplay.current {
      display.makeClickThrough(window)
    } else {
      window.ignoresMouseEvents = true
    }
  }

  nonisolated(unsafe) private static var ordering = Set<ObjectIdentifier>()

  /// Orders `window` in fully transparent and click-through, commits that (a window only reaches the window server
  /// when the transaction is flushed — before that it has no Space to move), moves it to the test desktop, and makes
  /// it visible again only once the window server reports it on that desktop.
  @MainActor fileprivate static func showOnTestDesktop(_ window: NSWindow, _ orderIn: () -> Void) {
    let id = ObjectIdentifier(window)
    if let display = E2EHiddenDisplay.current, !ordering.contains(id) {
      ordering.insert(id)
      defer { ordering.remove(id) }
      hide(window)
      display.place(window)
      orderIn()
      CATransaction.flush()
      let deadline = DispatchTime.now() + display.proofSeconds
      hidden.object(forKey: window)?.deadline = deadline
      revealOnHiddenDisplay(window, display: display, deadline: deadline)
      return
    }
    guard let move, !ordering.contains(id), !moved.contains(window.windowNumber), holds(window, active: devCopy ? activeSpace?() : nil) else {
      return orderIn()
    }
    ordering.insert(id)
    defer { ordering.remove(id) }
    log("show: before \(describe(window))")
    hide(window)
    orderIn()
    CATransaction.flush()
    move(window)
    log("show: after order-in+move \(describe(window))")
    restoreWhenOnTestDesktop(window, attempt: 0)
  }

  @MainActor private static func revealOnHiddenDisplay(_ window: NSWindow, display: E2EHiddenDisplay, deadline: DispatchTime) {
    guard let saved = hidden.object(forKey: window), saved.deadline == deadline else { return }
    if window.isVisible, display.mayReveal(window) {
      hidden.removeObject(forKey: window)
      window.alphaValue = saved.alpha
      return
    }
    // A panel can be ordered at zero size. Start the proof interval once it has something to show.
    let nextDeadline = window.frame.isEmpty ? DispatchTime.now() + display.proofSeconds : deadline
    guard DispatchTime.now() < nextDeadline else { display.stop("ordered window did not reach the dedicated display") }
    saved.deadline = nextDeadline
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak window] in
      MainActor.assumeIsolated {
        guard let window, window.isVisible else { return }  // A new order-in gets a fresh proof interval.
        revealOnHiddenDisplay(window, display: display, deadline: nextDeadline)
      }
    }
  }

  /// Gives a held window back its opacity and mouse handling.
  @MainActor private static func release(_ window: NSWindow, _ why: String) {
    guard let saved = hidden.object(forKey: window) else { return }
    log("\(why): \(describe(window))")
    hidden.removeObject(forKey: window)
    window.alphaValue = saved.alpha
    window.ignoresMouseEvents = saved.ignoresMouse
  }

  /// Restores opacity / mouse handling once the window is on the test desktop (checked with the window server). Until
  /// then it stays invisible and click-through; the move is retried every 100 ms.
  @MainActor private static func restoreWhenOnTestDesktop(_ window: NSWindow, attempt: Int) {
    guard let saved = hidden.object(forKey: window) else { return }
    if window.windowNumber > 0, onTestDesktop(window) {
      moved.insert(window.windowNumber)
      return release(window, "restore (attempt \(attempt)) alpha→\(saved.alpha)")
    }
    // A dev copy's window no longer held: the person came to its desktop, or it's on every desktop (`DesktopHold`).
    if !holds(window, active: devCopy ? activeSpace?() : nil) { return release(window, "restore: no longer held") }
    if attempt % 10 == 9 { move?(window) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak window] in
      MainActor.assumeIsolated {
        guard let window, window.isVisible else { return }  // ordered out meanwhile: the next order-in handles it
        restoreWhenOnTestDesktop(window, attempt: attempt + 1)
      }
    }
  }

  private static func swizzle(_ original: Selector, with replacement: Selector) -> Bool {
    guard let a = class_getInstanceMethod(NSWindow.self, original), let b = class_getInstanceMethod(NSWindow.self, replacement) else { return false }
    method_exchangeImplementations(a, b)
    return true
  }
}

extension NSResponder {
  /// The end of the responder chain: AppKit beeps for a key nothing took. In background mode it doesn't.
  @objc fileprivate func e2eBackground_noResponder(for eventSelector: Selector) {
    if eventSelector == #selector(NSResponder.keyDown(with:)) {
      MainActor.assumeIsolated { E2EBackground.silenceBeep() }
      return
    }
    e2eBackground_noResponder(for: eventSelector)
  }
}

extension NSPasteboard {
  @objc fileprivate class func e2eBackground_general() -> NSPasteboard {
    E2EBackground.privatePasteboards[.general]!
  }

  // Calls the original implementation (the selectors were exchanged).
  @objc fileprivate class func e2eBackground_pasteboard(name: NSPasteboard.Name) -> NSPasteboard {
    E2EBackground.privatePasteboards[name] ?? e2eBackground_pasteboard(name: name)
  }
}

extension NSWindow {
  // Each replacement calls the original implementation (the selectors were exchanged).
  @MainActor @objc fileprivate func e2eBackground_order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    if place == .out {
      E2EBackground.orderedOut(self)
      return e2eBackground_order(place, relativeTo: otherWin)
    }
    E2EBackground.showOnTestDesktop(self) { e2eBackground_order(place, relativeTo: otherWin) }
  }

  @MainActor @objc fileprivate func e2eBackground_orderFront(_ sender: Any?) {
    E2EBackground.showOnTestDesktop(self) { e2eBackground_orderFront(sender) }
  }

  @MainActor @objc fileprivate func e2eBackground_makeKeyAndOrderFront(_ sender: Any?) {
    if E2EHiddenDisplay.current != nil {
      orderFrontRegardless()
    } else {
      E2EBackground.showOnTestDesktop(self) { e2eBackground_makeKeyAndOrderFront(sender) }
    }
  }

  @MainActor @objc fileprivate func e2eBackground_addChildWindow(_ child: NSWindow?, ordered place: NSWindow.OrderingMode) {
    // macOS's own completion list under a text field (SafariPlatformSupport) adds a nil child: passed on as it is (taken
    // as non-optional, describing it crashed the app mid-test).
    guard let child else { return e2eBackground_addChildWindow(nil, ordered: place) }
    // The child is ordered in with its parent: keep it invisible until it is on the test desktop too.
    E2EBackground.showOnTestDesktop(child) { e2eBackground_addChildWindow(child, ordered: place) }
  }

  @MainActor @objc fileprivate func e2eBackground_setAlphaValue(_ alpha: CGFloat) {
    if E2EBackground.interceptAlpha(self, alpha) { return e2eBackground_setAlphaValue(0) }
    e2eBackground_setAlphaValue(alpha)
  }

  @objc fileprivate func e2eBackground_orderOut(_ sender: Any?) {
    E2EBackground.orderedOut(self)
    e2eBackground_orderOut(sender)
  }

  @MainActor @objc fileprivate func e2eBackground_orderFrontRegardless() {
    E2EBackground.showOnTestDesktop(self) { e2eBackground_orderFrontRegardless() }
  }
}
