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
  static func skipReason(_ test: E2ETestCase) -> String? {
    guard enabled else { return nil }
    let n = test.name.lowercased()
    // Either spelling ("auto picture in picture: …"), for a test with a page to play a video in: one that only names it (a
    // Settings switch) shows no float.
    let pip = n.replacingOccurrences(of: "-", with: " ").contains("picture in picture") || n.contains(" pip")
      || n.contains("pip:") || n.contains("meet-like")
    if pip, test.requirements.contains(.fixtures) {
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
    /// Its restore poll is running (`restoreWhenOnTestDesktop`); it stops while the window is ordered out.
    var restoring = false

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
    spacesOfAll = { numbers in
      ((copySpaces(connection, 0x7, numbers.map { NSNumber(value: $0) } as CFArray)?.takeRetainedValue() as? [NSNumber]) ?? []).map(\.uint64Value)
    }
    move = { window in
      let number = window.windowNumber
      guard number > 0 else { return }
      moveFn(connection, [NSNumber(value: number)] as CFArray, targetDesktop(window) ?? space)
      moved.insert(number)
      note(window, "move")
      if enabled { movedAt[number] = Date().timeIntervalSince1970 }   // a dev copy logs nothing
    }
    installWindowHooks()
    if enabled {
      for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
          nonisolated(unsafe) let window = note.object as? NSWindow   // posted on the main queue, read there
          MainActor.assumeIsolated {
            guard let window else { return }
            let f = window.frame
            E2EBackground.note(window, "frame \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")
          }
        }
      }
    }
    // Invariant, every 50 ms: no visible window of this process on any desktop but the test desktop. Catches windows
    // ordered in by paths that bypass the hooks, and any window AppKit / the window server put back elsewhere.
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
      MainActor.assumeIsolated {
        sweepAll()
      }
    }
  }

  // MARK: Escapes (diagnostics)

  nonisolated(unsafe) private static var spacesOfAll: (([Int]) -> [UInt64])?
  /// When each window was last moved to the test desktop, and the last few things done to it (`note`), for the log.
  nonisolated(unsafe) private static var movedAt: [Int: Double] = [:]
  nonisolated(unsafe) private static var recent: [Int: [String]] = [:]
  /// Windows of this process the window server has on screen (a desktop a screen shows), since when.
  nonisolated(unsafe) private static var onScreen: [Int: Double] = [:]
  nonisolated(unsafe) private static var sweepTicks = 0
  nonisolated(unsafe) private static var sweepNanos: [UInt64] = []
  nonisolated(unsafe) private static var listNanos: [UInt64] = []

  @MainActor fileprivate static func note(_ window: NSWindow, _ what: String) {
    let number = window.windowNumber
    guard enabled, number > 0 else { return }
    recent[number] = (recent[number] ?? []).suffix(4) + [String(format: "%.3f ", Date().timeIntervalSince1970) + what]
  }

  private static func since(_ start: Double?, _ now: Double) -> String {
    start.map { String(format: "%.0f ms", ($0 > now ? 0 : now - $0) * 1000) } ?? "never"
  }

  /// Once a second: logs each window of this process the window server has on screen (the test desktop is never shown,
  /// so any such window is on someone's screen), with what was last done to it. A check apart from the sweep's own.
  @MainActor private static func watchEscapes() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let start = DispatchTime.now().uptimeNanoseconds
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    var shown: [Int: [String: Any]] = [:]
    for info in list where (info[kCGWindowOwnerPID as String] as? Int32) == pid {
      if let number = info[kCGWindowNumber as String] as? Int { shown[number] = info }
    }
    listNanos.append(DispatchTime.now().uptimeNanoseconds - start)
    let now = Date().timeIntervalSince1970
    for (number, info) in shown where onScreen[number] == nil {
      onScreen[number] = now
      let window = NSApp.window(withWindowNumber: number)
      log("escape: on screen layer=\(info[kCGWindowLayer as String] as? Int ?? -1) \(window.map(describe) ?? "#\(number) (no NSWindow)") "
          + "moved \(since(movedAt[number], now)) ago; recent: \(recent[number] ?? [])")
    }
    for (number, start) in onScreen where shown[number] == nil {
      onScreen[number] = nil
      log("escape over: #\(number) after at most \(since(start, now))")
    }
  }

  private static func costs(_ nanos: [UInt64]) -> String {
    let us = nanos.map { Double($0) / 1000 }.sorted()
    guard let max = us.last else { return "none" }
    return String(format: "avg %.0f µs, p95 %.0f µs, max %.0f µs", us.reduce(0, +) / Double(us.count), us[us.count * 95 / 100], max)
  }

  /// A window moved onto a screen with a hidden desktop of its own (`useDesktop(_:for:)`) lands on that screen's shown
  /// desktop: checked at once, not at the next sweep. Only once there's such a screen, so other runs go on as before.
  @MainActor private static func checkWindowsAsTheyMove() {
    for name in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
        nonisolated(unsafe) let window = note.object as? NSWindow   // posted on the main queue, read there
        MainActor.assumeIsolated {
          window.map { sweep($0, movedAreHome: false, active: devCopy ? activeSpace?() : nil) }
        }
      }
    }
  }

  /// The sweep, every 50 ms. The windows already moved are checked with the window server in one call for each
  /// desktop they belong on (the test desktop, or a screen's own: `useDesktop(_:for:)`), and one by one only when that
  /// finds any of them elsewhere. Transparent ones too: the window server can put a moved window back on the desktop in
  /// front (the engine's ghost, once attached to its window, did), and nothing in the window shows it. Nothing is
  /// checked while a dev copy's person is on its desktop: nothing is held then.
  @MainActor private static func sweepAll() {
    let active = devCopy ? activeSpace?() : nil
    let windows = NSApp.windows.filter { $0.isVisible && $0.windowNumber > 0 }
    var settled: [UInt64: [Int]] = [:]
    if let spaceID, !(devCopy && active == spaceID) {
      for w in windows where moved.contains(w.windowNumber) && hidden.object(forKey: w) == nil {
        settled[targetDesktop(w) ?? spaceID, default: []].append(w.windowNumber)
      }
    }
    let start = DispatchTime.now().uptimeNanoseconds
    var home = Set<Int>()
    for (desktop, numbers) in settled {
      let spaces = spacesOfAll?(numbers) ?? []
      if !spaces.isEmpty && spaces.allSatisfy({ $0 == desktop }) { home.formUnion(numbers) }
    }
    if enabled { sweepNanos.append(DispatchTime.now().uptimeNanoseconds - start) }   // a dev copy logs nothing
    for w in windows { sweep(w, movedAreHome: home.contains(w.windowNumber), active: active) }
    sweepTicks += 1
    guard enabled else { return }
    if sweepTicks % 20 == 0 { watchEscapes() }
    if sweepTicks % 200 == 0 {
      let count = settled.values.map(\.count).reduce(0, +)
      log("sweep cost over 10 s: the moved windows' desktops (\(home.count) of \(count) home now, "
          + "\(settled.count) call(s) a tick): \(costs(sweepNanos)); "
          + "the window list, once a second: \(costs(listNanos))")
      sweepNanos.removeAll()
      listNanos.removeAll()
    }
  }

  /// One window of the sweep: a visible one off the desktop it belongs on is hidden, moved there, and shown once it's
  /// there. `movedAreHome`: the window server has this moved window where it belongs.
  @MainActor private static func sweep(_ w: NSWindow, movedAreHome: Bool, active: UInt64?) {
    guard w.isVisible, w.windowNumber > 0 else { return }
    if let saved = hidden.object(forKey: w) {  // already hidden, waiting to arrive (restoreWhenOnTestDesktop)
      if !holds(w, active: active) { release(w, "sweep: no longer held") }  // the person came to a dev copy's desktop
      else if !saved.restoring, !ordering.contains(ObjectIdentifier(w)) {
        // Ordered out while held, which stops its restore, then shown again without an order-in of its own (a child
        // window shown with its parent): moved, and its restore started again. Not while it's being shown
        // (`showOnTestDesktop`, whose order-in can post a move that runs this): that starts its restore itself.
        log("sweep: a held window is shown again → move \(describe(w))")
        move?(w)
        restoreWhenOnTestDesktop(w, attempt: 0)
      }
      return
    }
    if !holds(w, active: active) { return }  // a dev copy's menu, or anything while its desktop is in use
    let wasMoved = moved.contains(w.windowNumber)
    if wasMoved && movedAreHome { return }
    if onTestDesktop(w) { moved.insert(w.windowNumber); return }
    if wasMoved {
      log("sweep: a moved window is off the test desktop → \(w.alphaValue == 0 ? "move" : "hide+move") \(describe(w)); "
          + "recent: \(recent[w.windowNumber] ?? [])")
    }
    if w.alphaValue == 0 {
      // Transparent windows (the engine's ghost / Chrome windows) are moved too: windows Chrome attaches to them
      // (e.g. the extension install dialog) open on their parent's desktop.
      move?(w)
      return
    }
    if !wasMoved { log("sweep: visible off the test desktop → hide+move \(describe(w))") }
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

  @MainActor fileprivate static func orderedOut(_ window: NSWindow) {
    note(window, "out")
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
  /// it visible again only once the window server reports it on that desktop. `again`: even if it was moved already.
  @MainActor fileprivate static func showOnTestDesktop(_ window: NSWindow, again: Bool = false, _ orderIn: () -> Void) {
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
    guard let move, !ordering.contains(id), again || !moved.contains(window.windowNumber),
          holds(window, active: devCopy ? activeSpace?() : nil) else {
      note(window, "order in, passed on")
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
      note(window, "restored")
      return release(window, "restore (attempt \(attempt)) alpha→\(saved.alpha)")
    }
    // A dev copy's window no longer held: the person came to its desktop, or it's on every desktop (`DesktopHold`).
    if !holds(window, active: devCopy ? activeSpace?() : nil) { return release(window, "restore: no longer held") }
    if attempt % 10 == 9 { move?(window) }
    saved.restoring = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak window] in
      MainActor.assumeIsolated {
        guard let window else { return }
        // Ordered out meanwhile: the next order-in, or the sweep once it's shown again, starts it again.
        guard window.isVisible else { hidden.object(forKey: window)?.restoring = false; return }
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
    E2EBackground.note(child, "attached to #\(windowNumber)")
    E2EBackground.note(self, "child #\(child.windowNumber) attached")
    // The child is ordered in with its parent: keep it invisible until it is on the test desktop too. Moved there again
    // if it was already, when the parent is shown: attaching a window that's on the test desktop to a shown window puts
    // it on the desktop in front (the engine orders a page's ghost in, then attaches it to its window). Attached to a
    // window not shown yet, it's left as it is: the sweep checks it once the parent shows.
    E2EBackground.showOnTestDesktop(child, again: isVisible) { e2eBackground_addChildWindow(child, ordered: place) }
  }

  @MainActor @objc fileprivate func e2eBackground_setAlphaValue(_ alpha: CGFloat) {
    if E2EBackground.interceptAlpha(self, alpha) { return e2eBackground_setAlphaValue(0) }
    e2eBackground_setAlphaValue(alpha)
  }

  @MainActor @objc fileprivate func e2eBackground_orderOut(_ sender: Any?) {
    E2EBackground.orderedOut(self)
    e2eBackground_orderOut(sender)
  }

  @MainActor @objc fileprivate func e2eBackground_orderFrontRegardless() {
    E2EBackground.showOnTestDesktop(self) { e2eBackground_orderFrontRegardless() }
  }
}
