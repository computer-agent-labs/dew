#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Darwin
import DewCore

/// Environment guards: foreground/key-window preconditions, ghost-window key tracking,
/// crash-report scanning, process/window census.
@MainActor
final class E2EEnvironment {
  /// Windows created by the runner or the app shell (never considered Chromium "ghost" windows).
  private var knownWindows = Set<ObjectIdentifier>()
  /// `intentional` = made key by the engine's own activate() → makeChromeLastActive.
  private(set) var ghostKeyEvents: [(time: Date, className: String, title: String, intentional: Bool)] = []
  /// Details (frame, alpha, level, call stack) of the first few ghost-key events, for engine debugging.
  private(set) var ghostKeyDetails: [String] = []
  /// Times the app stopped being active, with the app that took over (another agent's app, SecurityAgent, …).
  private(set) var focusLosses: [(time: Date, frontmost: String)] = []
  /// Same losses on the monotonic clock, with the time the app became active again (nil while still inactive).
  private(set) var focusIntervals: [FocusInterval] = []
  /// Monotonic times the per-step foreground guard let a step run while the app was inactive (`--e2e-allow-inactive`).
  private(set) var inactiveGuardRuns: [UInt64] = []
  private var observer: NSObjectProtocol?
  private var resignObserver: NSObjectProtocol?
  private var activeObserver: NSObjectProtocol?
  private var hideObserver: NSObjectProtocol?
  private var otherAppObserver: NSObjectProtocol?

  struct FocusInterval {
    var startNs: UInt64
    var endNs: UInt64?
    var frontmost: String
    /// The app was frontmost again when sampled: whoever took the front gave it back before the check.
    var ownApp = false
    /// Dew gave the front away itself (`noteHandingFront`, a hide, a mini-window handing the keyboard back): not another
    /// app taking it. Ends as soon as any app but the one it went to comes in front.
    var handedOff = false
    var handedTo: pid_t?
  }

  /// Dew is about to give the front away itself: the next resign within `handOffNs` is its own doing.
  static func noteHandingFront() { handingFrontNs = e2eNowNs() }
  private static var handingFrontNs: UInt64?
  private static let handOffNs: UInt64 = 500_000_000
  /// The last other app macOS brought in front since Dew was last active, and when. Its notice and Dew's resign come in
  /// either order, so a hand-off's target can be announced before the resign that opens the stretch.
  private var lastActivation: (app: NSRunningApplication, ns: UInt64)?

  init() {
    observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
      let window = note.object as? NSWindow
      guard let window else { return }
      MainActor.assumeIsolated { self?.windowBecameKey(window) }
    }
    resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.appResigned() }
    }
    activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.appBecameActive() }
    }
    hideObserver = NotificationCenter.default.addObserver(forName: NSApplication.willHideNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { Self.noteHandingFront() }
    }
    otherAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated { if let app { self?.appActivated(app) } }
    }
  }

  private func appResigned() {
    if let last = backgroundActive.indices.last, backgroundActive[last].endNs == nil { backgroundActive[last].endNs = e2eNowNs() }
    // The frontmost app is updated asynchronously; sample it shortly after.
    let when = Date()
    let index = focusIntervals.count
    let now = e2eNowNs()
    // MiniWindowRegistry's own resign observer, which ends the hand-back, is added later, so it runs after this one.
    let handedOff = MiniWindowRegistry.handingKeyboardBack || Self.handingFrontNs.map { now &- $0 < Self.handOffNs } == true
    Self.handingFrontNs = nil
    // The app it went to, when its notice came first: only one announced within the hand-off's window.
    let handedTo = handedOff ? lastActivation.flatMap { now &- $0.ns < Self.handOffNs ? $0.app.processIdentifier : nil } : nil
    lastActivation = nil
    focusIntervals.append(FocusInterval(startNs: now, endNs: nil, frontmost: "?", handedOff: handedOff, handedTo: handedTo))
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
      MainActor.assumeIsolated {
        let front = self.frontmostAppDescription
        self.focusLosses.append((when, front))
        if self.focusIntervals.indices.contains(index) {
          self.focusIntervals[index].frontmost = front
          self.focusIntervals[index].ownApp = NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        }
      }
    }
  }

  /// Another app came in front while Dew was behind: after a hand-off, the first is the app Dew gave the front to; any
  /// other one after it took the front from that app, which starts a loss of its own.
  private func appActivated(_ app: NSRunningApplication) {
    let pid = app.processIdentifier, now = e2eNowNs()
    guard pid != ProcessInfo.processInfo.processIdentifier else { lastActivation = nil; return }
    lastActivation = (app, now)
    guard let last = focusIntervals.indices.last, focusIntervals[last].endNs == nil, focusIntervals[last].handedOff else { return }
    guard let handedTo = focusIntervals[last].handedTo else { focusIntervals[last].handedTo = pid; return }
    guard pid != handedTo else { return }
    focusIntervals[last].endNs = now
    // The app the notice names: `frontmostApplication` can still be the one before it.
    focusIntervals.append(FocusInterval(startNs: now, endNs: nil, frontmost: Self.describe(app)))
  }

  private func appBecameActive() {
    lastActivation = nil
    if let last = focusIntervals.indices.last, focusIntervals[last].endNs == nil { focusIntervals[last].endNs = e2eNowNs() }
    noteBackgroundActive()
  }

  /// Background mode only: the stretches Dew was the active app after all (macOS gave it the front: the app in front
  /// quit and nothing else was there), monotonic ns; an open one has no end. A test that ran then didn't run in the
  /// background (`E2EBackgroundFront` gives the front back; this says when it didn't, or not at once).
  private(set) var backgroundActive: [(startNs: UInt64, endNs: UInt64?)] = []

  /// Opens a stretch when Dew is the frontmost app now (background mode).
  func noteBackgroundActive() {
    // macOS's own answer (`realIsActive`: not what `--e2e-screenshots-appear-active` makes Dew's reads say), not the
    // frontmost app, which updates later (`appResigned`).
    guard E2EBackground.enabled, backgroundActive.last.map({ $0.endNs != nil }) ?? true, E2EScreenshotsAppearActive.realIsActive else { return }
    backgroundActive.append((e2eNowNs(), nil))
  }

  /// Ms of `from...to` Dew was the active app in background mode.
  func backgroundActiveMs(from: UInt64, to: UInt64) -> Double {
    backgroundActive.reduce(0) { sum, stretch in
      let lo = max(stretch.startNs, from), hi = min(stretch.endNs ?? to, to)
      return hi > lo ? sum + Double(hi - lo) / 1e6 : sum
    }
  }

  func registerOwnWindow(_ window: NSWindow) { knownWindows.insert(ObjectIdentifier(window)) }

  /// Chromium/CEF-owned native windows (ghost CefWindows, bubbles, widgets). Heuristic by class name, with an optional
  /// engine hook for exact answers.
  func isEngineOwned(_ window: NSWindow) -> Bool {
    if knownWindows.contains(ObjectIdentifier(window)) { return false }
    if let hook = E2EDrivers.engineIntrospection { return hook.isEngineOwnedWindow(window) }
    let name = NSStringFromClass(type(of: window))
    return name.contains("NativeWidgetMac") || name.contains("BrowserNativeWidget") || name.hasPrefix("Cef") || name.contains("Chrome")
  }

  private var previousKeyDescription = "none"
  private func windowBecameKey(_ window: NSWindow) {
    defer { previousKeyDescription = "\(NSStringFromClass(type(of: window))) '\(window.title)'" }
    if isEngineOwned(window) {
      let symbols = Thread.callStackSymbols
      let intentional = symbols.prefix(40).contains { $0.contains("makeChromeLastActive") }
      ghostKeyEvents.append((Date(), NSStringFromClass(type(of: window)), window.title, intentional))
      if ghostKeyDetails.count < 3 || (!intentional && ghostKeyDetails.count < 6) {
        let stack = symbols.prefix(28).map { String($0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ")) }
        ghostKeyDetails.append("\(NSStringFromClass(type(of: window))) frame=\(window.frame) alpha=\(window.alphaValue) level=\(window.level.rawValue) visible=\(window.isVisible) previousKey=\(previousKeyDescription)\n  " + stack.joined(separator: "\n  "))
      }
      e2eLog.warning("engine-owned window became key: \(NSStringFromClass(type(of: window)), privacy: .public)")
    }
  }

  var frontmostAppDescription: String { Self.describe(NSWorkspace.shared.frontmostApplication) }

  static func describe(_ app: NSRunningApplication?) -> String {
    "\(app?.localizedName ?? "?") (\(app?.bundleIdentifier ?? "?"), pid \(app?.processIdentifier ?? 0))"
  }

  /// Brings the app and `window` to the front and waits until it is key. Throws ENV-BLOCKED if the system refuses
  /// (another app / SecurityAgent frontmost); FAIL if an engine-owned window holds key instead.
  func ensureForeground(_ window: NSWindow, timeout: TimeInterval = 3) async throws {
    registerOwnWindow(window)
    if E2EBackground.enabled {
      // Never activate or pull the user to our Space: run inactive (failures count as ENV, like --e2e-allow-inactive).
      if !window.isVisible { window.orderFront(nil) }
      // A background run counts as Dew in front (`PanelKeyboard.frontOverride`, set at launch): the window brought forward
      // is then the key one to Dew. Shown behind another app, it starts non-key (`showAndRestoreFullScreen`: dimmed,
      // toasts faded and not clickable) and AppKit never makes it key here, so the controllers hear what bringing it
      // forward would tell them, and only that: the window that was key to Dew resigns, then this one becomes key. A test
      // that puts Dew behind (`frontOverride = false`) keeps the windows as AppKit has them.
      if PanelKeyboard.frontOverride == true, let controller = window.windowController as? MainWindowController,
         !controller.app.isKeyWindow {
        for other in NSApp.windows where other !== window {
          guard let was = other.windowController as? MainWindowController, was.app.isKeyWindow else { continue }
          was.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: other))
        }
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
      }
      try checkForeground(window, context: "in background mode (never activated)")
      return
    }
    let deadline = Date().addingTimeInterval(timeout)
    var attempt = 0
    while Date() < deadline {
      if NSApp.isActive && window.isKeyWindow && window.isVisible { return }
      if attempt % 10 == 0 {
        NSApp.unhide(nil)
        NSApp.activate()
        if !NSApp.isActive { NSRunningApplication.current.activate(options: [.activateAllWindows]) }
        // Both asks above are cooperative (macOS 14+): an app the test itself put in front (Finder, after `activate()` or
        // `NSApp.hide`) never yields to them, so every later test would read ENV. From the second round on, take it.
        if !NSApp.isActive, attempt > 0 { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
      }
      attempt += 1
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    try checkForeground(window, context: "after activation attempts")
  }

  /// `--e2e-allow-inactive`: when another process (system alert, another agent's app) keeps the app from activating,
  /// run anyway while our window is on screen: posted mouse events still reach it (web content accepts first mouse);
  /// keyboard input does not. Passing tests count; failures in that state are reported as ENV-BLOCKED.
  var allowInactive = false
  private(set) var ranInactive = 0

  /// Other-process modal alerts on screen (CGWindowList metadata only — no Screen Recording needed).
  static func systemAlertsOnScreen() -> [String] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
    let owners = ["UserNotificationCenter", "SecurityAgent", "coreautha", "universalAccessAuthWarn", "CoreServicesUIAgent"]
    return list.compactMap { w in
      guard let owner = w[kCGWindowOwnerName as String] as? String, owners.contains(owner) else { return nil }
      return owner
    }
  }

  /// Per-step guard: app active + `window` key. Throws ENV-BLOCKED or FAIL (ghost key) — never silently continues.
  func checkForeground(_ window: NSWindow, context: String) throws {
    if NSApp.isActive && window.isKeyWindow { return }
    // A popover of the window has the keyboard (Dew's own popovers are its child windows and take it, as a field in them
    // needs): still the window's.
    if NSApp.isActive, let key = NSApp.keyWindow, key.parent === window, String(describing: type(of: key)).contains("Popover") { return }
    if allowInactive, window.isVisible {
      if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
      ranInactive += 1
      inactiveGuardRuns.append(e2eNowNs())
      return
    }
    if let key = NSApp.keyWindow, isEngineOwned(key) {
      throw E2EFailure(description: "engine-owned window \(NSStringFromClass(type(of: key))) is key \(context) (ghost key-steal)")
    }
    if !NSApp.isActive {
      throw E2EEnvBlocked(description: "app not active \(context); frontmost: \(frontmostAppDescription)")
    }
    throw E2EEnvBlocked(description: "test window not key \(context); key window: \(NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "none")")
  }

  // MARK: Window census

  struct WindowCensus: Codable, Sendable {
    var total: Int
    var visible: Int
    var engineOwned: Int
    var engineOwnedVisible: Int
    var classes: [String: Int]
  }

  func windowCensus() -> WindowCensus {
    var classes: [String: Int] = [:]
    var engine = 0, engineVisible = 0, visible = 0
    for w in NSApp.windows {
      classes[NSStringFromClass(type(of: w)), default: 0] += 1
      if w.isVisible { visible += 1 }
      if isEngineOwned(w) { engine += 1; if w.isVisible && w.alphaValue > 0.01 { engineVisible += 1 } }
    }
    return WindowCensus(total: NSApp.windows.count, visible: visible, engineOwned: engine, engineOwnedVisible: engineVisible, classes: classes)
  }

  // MARK: Crash reports

  static let diagnosticReports = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)

  /// Dew (and helper) crash/hang reports modified after `since`, belonging to this process or its helpers
  /// (other Dew builds write reports with the same name).
  static func crashReports(since: Date, ownPID: Int32 = ProcessInfo.processInfo.processIdentifier) -> [URL] {
    allCrashReports(since: since).filter { url in
      guard let text = try? String(contentsOf: url, encoding: .utf8), let nl = text.firstIndex(of: "\n"),
            let body = try? JSONSerialization.jsonObject(with: Data(text[text.index(after: nl)...].utf8)) as? [String: Any] else { return true }
      let pid = (body["pid"] as? NSNumber)?.int32Value, parent = (body["parentPid"] as? NSNumber)?.int32Value
      return pid == ownPID || parent == ownPID
    }
  }

  static func allCrashReports(since: Date) -> [URL] {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(at: diagnosticReports, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
    return items.filter { url in
      let name = url.lastPathComponent
      guard name.hasPrefix("Dew"), ["ips", "crash", "hang", "spin", "diag"].contains(url.pathExtension) else { return false }
      let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
      return m >= since
    }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }
}

// MARK: - Process metrics (browser process + Chromium helpers)

/// NUL-terminated C buffer → String.
func cString(_ buf: [CChar]) -> String {
  String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

enum E2EProcess {
  struct Sample: Codable, Sendable {
    var pid: Int32
    var name: String
    /// Chromium process type from `--type=` (gpu-process, renderer, utility…); "" for the browser process.
    var type: String = ""
    /// `--utility-sub-type=` (e.g. network.mojom.NetworkService) for utility processes.
    var subType: String = ""
    var residentBytes: UInt64
    var footprintBytes: UInt64
    var cpuNs: UInt64
  }

  struct Snapshot: Codable, Sendable {
    var time: Double
    var processes: [Sample]
    var residentBytes: UInt64 { processes.reduce(0) { $0 + $1.residentBytes } }
    var footprintBytes: UInt64 { processes.reduce(0) { $0 + $1.footprintBytes } }
    var cpuNs: UInt64 { processes.reduce(0) { $0 + $1.cpuNs } }
    var helperCount: Int { max(0, processes.count - 1) }

    /// phys_footprint (MB) and count per process class: main, gpu, renderer, utility (network/storage/audio…), other.
    /// Footprint is not double-counted across processes the way RSS (shared pages) is.
    func footprintByClass(mainPID: Int32 = getpid()) -> [String: (mb: Double, count: Int)] {
      var out: [String: (mb: Double, count: Int)] = [:]
      for p in processes {
        let cls: String
        if p.pid == mainPID { cls = "main" }
        else if p.type == "gpu-process" { cls = "gpu" }
        else if p.type == "renderer" { cls = "renderer" }
        else if p.type == "utility" { cls = "utility" }
        else { cls = "other" }
        let cur = out[cls] ?? (0, 0)
        out[cls] = (cur.mb + Double(p.footprintBytes) / 1_048_576, cur.count + 1)
      }
      return out
    }
  }

  private static let timebase: mach_timebase_info_data_t = {
    var tb = mach_timebase_info_data_t()
    mach_timebase_info(&tb)
    return tb
  }()

  static func name(of pid: pid_t) -> String {
    var buf = [CChar](repeating: 0, count: 256)
    proc_name(pid, &buf, UInt32(buf.count))
    return cString(buf)
  }

  static func children(of pid: pid_t) -> [pid_t] {
    let n = proc_listchildpids(pid, nil, 0)
    guard n > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(n) * 2 + 16)
    let got = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return Array(pids.prefix(Int(max(0, got)))).filter { $0 > 0 }
  }

  static func sample(_ pid: pid_t) -> Sample? {
    var info = rusage_info_v4()
    let rc = withUnsafeMutablePointer(to: &info) { ptr in
      ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard rc == 0 else { return nil }
    let ticks = info.ri_user_time + info.ri_system_time
    let ns = ticks * UInt64(timebase.numer) / UInt64(max(1, timebase.denom))
    let args = arguments(of: pid)
    func value(_ key: String) -> String { args.first { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) } ?? "" }
    return Sample(pid: pid, name: name(of: pid), type: value("--type="), subType: value("--utility-sub-type="),
                  residentBytes: info.ri_resident_size, footprintBytes: info.ri_phys_footprint, cpuNs: ns)
  }

  /// argv of a same-user process via sysctl(KERN_PROCARGS2).
  static func arguments(of pid: pid_t) -> [String] {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
    let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
    var i = MemoryLayout<Int32>.size
    while i < size && buf[i] != 0 { i += 1 }        // executable path
    while i < size && buf[i] == 0 { i += 1 }        // padding
    var out: [String] = []
    while out.count < Int(argc) && i < size {
      let start = i
      while i < size && buf[i] != 0 { i += 1 }
      out.append(String(decoding: buf[start..<i], as: UTF8.self))
      i += 1
    }
    return out
  }

  /// This process plus all descendants (Chromium helpers are children of the browser process).
  static func snapshot(root: pid_t = getpid()) -> Snapshot {
    var out: [Sample] = []
    var queue = [root]
    var seen = Set<pid_t>()
    while let p = queue.popLast() {
      guard seen.insert(p).inserted else { continue }
      if let s = sample(p) { out.append(s) }
      queue.append(contentsOf: children(of: p))
    }
    return Snapshot(time: ProcessInfo.processInfo.systemUptime, processes: out)
  }

  /// Process start time (kinfo_proc p_starttime) as seconds since 1970.
  static func startTime(of pid: pid_t = getpid()) -> Double? {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return nil }
    let tv = info.kp_proc.p_un.__p_starttime
    return Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6
  }
}
