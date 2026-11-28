#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Darwin
import DewCore
import ObjectiveC
import QuartzCore

/// A hidden-display run consumes an operator-provisioned display. It never creates, arranges or switches one.
@MainActor
final class E2EHiddenDisplay {
  private(set) static var current: E2EHiddenDisplay?
  /// Any `--e2e-hidden-display=` (an empty or repeated one too, so a bad request is refused, never run as plain background).
  static let requested = TestLaunch.arguments.contains { $0.hasPrefix("--\(hiddenDisplaySwitch)=") }
  private static let hiddenDisplaySwitch = "e2e-hidden-display"
  private let displayID: CGDirectDisplayID
  private let frame: CGRect
  private let bounds: CGRect
  private let baseline: DisplayState
  private let output: URL
  private let bundlePrefix = Bundle.main.bundleURL.resolvingSymlinksInPath().path + "/Contents/"
  private let mousePolicy = NSMapTable<NSWindow, NSNumber>.weakToStrongObjects()
  let proofSeconds: TimeInterval
  private var shown = false
  private var stopping = false

  /// The value of `--<key>=<value>` given exactly once, read through `TestLaunch` (a build without the harness has none).
  private static func argument(_ key: String) -> String? {
    let prefix = "--\(key)="
    let matches = TestLaunch.arguments.filter { $0.hasPrefix(prefix) }
    guard matches.count == 1 else { return nil }
    return String(matches[0].dropFirst(prefix.count))
  }

  private static func uuid(_ id: CGDirectDisplayID) -> UUID? {
    guard let value = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
    return UUID(uuidString: CFUUIDCreateString(nil, value) as String)
  }

  private static func id(_ screen: NSScreen) -> CGDirectDisplayID? {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
  }

  /// What the run relies on: the online displays and their bounds, the primary, and the dedicated display's state, bounds,
  /// mode and visible frame (the frame windows are fitted to).
  private struct DisplayState: Equatable {
    var topology: [CGDirectDisplayID: CGRect]
    var primary: CGDirectDisplayID
    var active: Bool
    var mirrored: Bool
    var bounds: CGRect
    var mode: [Double]  // mode id, width, height, pixel width, pixel height, refresh rate
    var visibleFrame: CGRect

    /// Each item that differs from `baseline`, with both values.
    func changes(from baseline: DisplayState) -> [String] {
      var changes: [String] = []
      func note(_ name: String, _ was: Any, _ now: Any) { changes.append("\(name) \(was) -> \(now)") }
      if topology != baseline.topology {
        note("online displays", baseline.topology.sorted { $0.key < $1.key }, topology.sorted { $0.key < $1.key })
      }
      if primary != baseline.primary { note("primary", baseline.primary, primary) }
      if active != baseline.active { note("dedicated active", baseline.active, active) }
      if mirrored != baseline.mirrored { note("dedicated mirrored", baseline.mirrored, mirrored) }
      if bounds != baseline.bounds { note("dedicated bounds", baseline.bounds, bounds) }
      if mode != baseline.mode { note("dedicated mode", baseline.mode, mode) }
      if visibleFrame != baseline.visibleFrame { note("dedicated visible frame", baseline.visibleFrame, visibleFrame) }
      return changes
    }
  }

  /// Nil when any part can't be read: that is a stop, as a change is.
  private static func state(of display: CGDirectDisplayID) -> DisplayState? {
    let topology = displays()
    guard !topology.isEmpty, let mode = CGDisplayCopyDisplayMode(display),
          let screen = NSScreen.screens.first(where: { id($0) == display }) else { return nil }
    return DisplayState(topology: topology, primary: CGMainDisplayID(), active: CGDisplayIsActive(display) != 0,
                        mirrored: CGDisplayIsInMirrorSet(display) != 0, bounds: CGDisplayBounds(display),
                        mode: [Double(mode.ioDisplayModeID), Double(mode.width), Double(mode.height),
                               Double(mode.pixelWidth), Double(mode.pixelHeight), mode.refreshRate],
                        visibleFrame: screen.visibleFrame)
  }

  private static func displays() -> [CGDirectDisplayID: CGRect] {
    var displays: [CGDirectDisplayID] = Array(repeating: 0, count: 32)
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success,
          Int(count) < displays.count else { return [:] }
    return Dictionary(uniqueKeysWithValues: displays.prefix(Int(count)).map { ($0, CGDisplayBounds($0)) })
  }

  static func refuse(_ reason: String) -> Never {
    if let path = argument("e2e-output"), path.hasPrefix("/") {
      try? (reason + "\n").write(to: URL(fileURLWithPath: path).appendingPathComponent("hidden-display-blocked"),
                                 atomically: true, encoding: .utf8)
    }
    NSLog("background test waits: %@", reason)
    exit(75)
  }

  private init(id: CGDirectDisplayID, screen: NSScreen, bounds: CGRect, baseline: DisplayState, output: URL,
               proofSeconds: TimeInterval) {
    displayID = id
    frame = screen.visibleFrame
    self.bounds = bounds
    self.baseline = baseline
    self.output = output
    self.proofSeconds = proofSeconds
  }

  static func install() {
    guard E2EBackground.enabled, E2EBackground.spaceID == nil,
          Bundle.main.bundleIdentifier == "com.dewbrowser.macos.dev.hiddendisplay",
          let path = argument("e2e-output"), path.hasPrefix("/"),
          let target = argument(hiddenDisplaySwitch).flatMap(UUID.init(uuidString:)),
          let baseline = argument("e2e-primary-display").flatMap(UUID.init(uuidString:)),
          let proofMs = argument("e2e-display-proof-ms").flatMap(UInt32.init), proofMs > 0 else {
      refuse("invalid display request or background app identity")
    }
    let primary = CGMainDisplayID()
    let topology = displays()
    guard uuid(primary) == baseline, let screen = NSScreen.screens.first(where: {
      $0.localizedName == "Dew hidden display" && id($0).flatMap(uuid) == target
    }), let id = id(screen), id != primary, CGDisplayIsActive(id) != 0, CGDisplayIsInMirrorSet(id) == 0,
       let bounds = topology[id], !bounds.isEmpty, topology[primary] != nil,
       topology.allSatisfy({ $0.key == id || !$0.value.intersects(bounds) }) else {
      refuse("dedicated secondary display is missing, mirrored, overlapping or primary")
    }
    guard let baseline = state(of: id), baseline.topology == topology, baseline.primary == primary,
          baseline.visibleFrame == screen.visibleFrame else {
      refuse("dedicated display state unreadable or changing")
    }

    let output = URL(fileURLWithPath: path, isDirectory: true)
    let isolation = E2EHiddenDisplay(id: id, screen: screen, bounds: bounds, baseline: baseline, output: output,
                                     proofSeconds: Double(proofMs) / 1000)
    current = isolation
    let pairs: [(Selector, Selector)] = [
      (#selector(NSWindow.setFrame(_:display:)), #selector(NSWindow.hiddenDisplay_setFrame(_:display:))),
      (#selector(NSWindow.setFrame(_:display:animate:)), #selector(NSWindow.hiddenDisplay_setFrame(_:display:animate:))),
      (#selector(NSWindow.setFrameOrigin(_:)), #selector(NSWindow.hiddenDisplay_setFrameOrigin(_:))),
      (#selector(NSWindow.setFrameTopLeftPoint(_:)), #selector(NSWindow.hiddenDisplay_setFrameTopLeftPoint(_:))),
      (#selector(setter: NSWindow.ignoresMouseEvents), #selector(NSWindow.hiddenDisplay_setIgnoresMouseEvents(_:))),
    ]
    for (original, replacement) in pairs {
      guard let a = class_getInstanceMethod(NSWindow.self, original),
            let b = class_getInstanceMethod(NSWindow.self, replacement) else {
        refuse("window isolation hooks unavailable")
      }
      method_exchangeImplementations(a, b)
    }
    // AppKit also posts this without any display change (window 3, beside a front Dew): the run stops only when what it
    // relies on changed (check), and every notice is logged with what it found.
    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                            object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { isolation.screenParametersChanged() }
    }
    // Quartz's own notice carries what changed, so a change that reverts before a check can read it still stops the run.
    let registered = CGDisplayRegisterReconfigurationCallback({ display, flags, _ in
      let raw = flags.rawValue
      if Thread.isMainThread {
        MainActor.assumeIsolated { E2EHiddenDisplay.current?.reconfigured(display, raw) }
      } else {
        DispatchQueue.main.async { MainActor.assumeIsolated { E2EHiddenDisplay.current?.reconfigured(display, raw) } }
      }
    }, nil)
    guard registered == .success else { refuse("display reconfiguration notices unavailable") }
    // An activation stops the run at once; sampling focus later could miss one that main's hand-back
    // (E2EBackgroundFront) already undid. The 0.1 s check stays as the backstop.
    NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { isolation.stop("background app took foreground focus") }
    }
    for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { isolation.check() }
      }
    }
    NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { isolation.stop("background window received keyboard focus") }
    }
    let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
      MainActor.assumeIsolated { isolation.check() }
    }
    RunLoop.main.add(timer, forMode: .common)
    isolation.check()
    do {
      try "display=\(id) primary=\(primary)\n".write(to: output.appendingPathComponent("hidden-display-ready"),
                                                      atomically: true, encoding: .utf8)
    } catch {
      refuse("cannot record the display check")
    }
  }

  /// Move before ordering. Test-requested sizes must fit at their original size.
  func fitted(_ rect: CGRect) -> CGRect {
    if rect.isEmpty { return rect }
    guard rect.width <= frame.width, rect.height <= frame.height else {
      stop("window is too large for the dedicated display")
    }
    let point = CGPoint(x: min(max(rect.minX, frame.minX), frame.maxX - rect.width),
                        y: min(max(rect.minY, frame.minY), frame.maxY - rect.height))
    return CGRect(origin: point, size: rect.size)
  }

  func place(_ window: NSWindow) {
    let target = fitted(window.frame)
    if window.frame.origin != target.origin { window.setFrameOrigin(target.origin) }
  }

  /// Hardware input passes through. The virtual pointer still follows the app's own mouse policy.
  func makeClickThrough(_ window: NSWindow) {
    if mousePolicy.object(forKey: window) == nil {
      rememberMousePolicy(window.ignoresMouseEvents, for: window)
    }
    window.hiddenDisplay_setIgnoresMouseEvents(true)
  }

  fileprivate func rememberMousePolicy(_ ignores: Bool, for window: NSWindow) {
    mousePolicy.setObject(NSNumber(value: ignores), forKey: window)
  }

  func ignoresVirtualMouseEvents(_ window: NSWindow) -> Bool {
    mousePolicy.object(forKey: window)?.boolValue ?? window.ignoresMouseEvents
  }

  /// A hidden window is revealed only when both coordinate systems locate it on the dedicated display.
  func mayReveal(_ window: NSWindow) -> Bool {
    guard window.windowNumber > 0, window.ignoresMouseEvents, window.isOnActiveSpace, frame.contains(window.frame),
          let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber)) as? [[String: Any]],
          let entry = info.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue == window.windowNumber }),
          (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == getpid(),
          let raw = entry[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: raw), !rect.isEmpty, bounds.contains(rect) else { return false }
    return Self.state(of: displayID) == baseline && !NSApp.isActive
  }

  private func isOurWindow(_ info: [String: Any]) -> Bool {
    guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { return false }
    if pid == getpid() { return true }
    var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
    return String(cString: path).hasPrefix(bundlePrefix)
  }

  /// One line in display-notices.tsv and the app's background log.
  private func notice(_ kind: String, _ text: String) {
    let line = "\(e2eNowNs())\t\(kind)\t\(text)\n"
    E2EBackground.log("hidden display " + String(line.dropLast()))
    let file = output.appendingPathComponent("display-notices.tsv")
    if let handle = try? FileHandle(forWritingTo: file) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: Data(line.utf8))
    } else {
      try? line.write(to: file, atomically: true, encoding: .utf8)
    }
  }

  private func screenParametersChanged() {
    guard !stopping else { return }
    // One snapshot both logs and decides, so a change seen here can't pass because a later read is back
    let now = Self.state(of: displayID)
    let found = now.map { $0.changes(from: baseline) }
    notice("screen-parameters", found.map { $0.isEmpty ? "unchanged" : $0.joined(separator: "; ") } ?? "unreadable")
    guard let changes = found else { stop("display state unreadable") }
    guard changes.isEmpty else { stop("display layout changed: " + changes.joined(separator: "; ")) }
    check()
  }

  private static let flagNames: [(CGDisplayChangeSummaryFlags, String)] = [
    (.beginConfigurationFlag, "begin"), (.movedFlag, "moved"), (.setMainFlag, "setMain"), (.setModeFlag, "setMode"),
    (.addFlag, "add"), (.removeFlag, "remove"), (.enabledFlag, "enabled"), (.disabledFlag, "disabled"),
    (.mirrorFlag, "mirror"), (.unMirrorFlag, "unMirror"), (.desktopShapeChangedFlag, "desktopShapeChanged"),
  ]
  /// A real change to the dedicated display or the primary, even one undone before the next check.
  private static let fatalFlags: CGDisplayChangeSummaryFlags = [.addFlag, .removeFlag, .enabledFlag, .disabledFlag,
                                                                .mirrorFlag, .unMirrorFlag, .movedFlag, .setModeFlag,
                                                                .setMainFlag]

  /// `CGDisplayRegisterReconfigurationCallback`: every call is logged with its flags; the begin call only announces one.
  fileprivate func reconfigured(_ display: CGDirectDisplayID, _ raw: UInt32) {
    guard !stopping else { return }
    let flags = CGDisplayChangeSummaryFlags(rawValue: raw)
    let names = Self.flagNames.filter { flags.contains($0.0) }.map(\.1).joined(separator: ",")
    let role = display == displayID ? "dedicated" : display == baseline.primary ? "primary" : "other"
    notice("reconfiguration", "\(role) \(display) \(names.isEmpty ? "none" : names) (0x\(String(raw, radix: 16)))")
    if role != "other", !flags.isDisjoint(with: Self.fatalFlags) {
      stop("display reconfigured: \(role) display \(display) \(names)")
    }
  }

  func check() {
    guard !stopping else { return }
    guard let now = Self.state(of: displayID) else { stop("display state unreadable") }
    let changes = now.changes(from: baseline)
    guard changes.isEmpty else { stop("display layout changed: " + changes.joined(separator: "; ")) }
    guard !NSApp.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() else {
      stop("background app took foreground focus")
    }
    if NSApp.windows.contains(where: { $0.isVisible && $0.alphaValue > 0 && !frame.contains($0.frame) }) {
      stop("an AppKit window moved outside the dedicated display")
    }
    if NSApp.windows.contains(where: { $0.isVisible && $0.alphaValue > 0 && !$0.ignoresMouseEvents }) {
      stop("a background window accepted physical pointer input")
    }
    guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { stop("WindowServer window bounds unavailable") }
    let alertOwners: Set<String> = ["UserNotificationCenter", "SecurityAgent", "coreautha",
                                    "universalAccessAuthWarn", "CoreServicesUIAgent", "Dictation"]
    if windows.contains(where: { ($0[kCGWindowOwnerName as String] as? String).map(alertOwners.contains) == true }) {
      stop("a system alert appeared during display isolation")
    }
    for window in windows where isOurWindow(window) {
      guard let alpha = window[kCGWindowAlpha as String] as? NSNumber else { stop("no WindowServer alpha") }
      if alpha.doubleValue == 0 { continue }
      guard let raw = window[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: raw), !rect.isEmpty, bounds.contains(rect) else {
        stop("a background window reached another display")
      }
      if !shown {
        shown = true
        do {
          try "display=\(displayID) pid=\(getpid())\n".write(to: output.appendingPathComponent("hidden-display-window"),
                                                              atomically: true, encoding: .utf8)
        } catch { stop("cannot record verified window placement") }
      }
    }
  }

  func finish() {
    check()
    guard shown else { stop("no background window was verified") }
  }

  func stop(_ reason: String) -> Never {
    stopping = true
    for window in NSApp.windows { window.alphaValue = 0; window.ignoresMouseEvents = true }
    CATransaction.flush()
    Self.refuse(reason)
  }
}


extension NSWindow {
  @MainActor @objc fileprivate func hiddenDisplay_setIgnoresMouseEvents(_ ignores: Bool) {
    E2EHiddenDisplay.current?.rememberMousePolicy(ignores, for: self)
    hiddenDisplay_setIgnoresMouseEvents(true)
  }

  @MainActor @objc fileprivate func hiddenDisplay_setFrame(_ frame: CGRect, display: Bool) {
    hiddenDisplay_setFrame(E2EHiddenDisplay.current?.fitted(frame) ?? frame, display: display)
  }

  @MainActor @objc fileprivate func hiddenDisplay_setFrame(_ frame: CGRect, display: Bool, animate: Bool) {
    hiddenDisplay_setFrame(E2EHiddenDisplay.current?.fitted(frame) ?? frame, display: display, animate: animate)
  }

  @MainActor @objc fileprivate func hiddenDisplay_setFrameOrigin(_ point: CGPoint) {
    let target = E2EHiddenDisplay.current?.fitted(CGRect(origin: point, size: frame.size)).origin ?? point
    hiddenDisplay_setFrameOrigin(target)
  }

  @MainActor @objc fileprivate func hiddenDisplay_setFrameTopLeftPoint(_ point: CGPoint) {
    if let display = E2EHiddenDisplay.current {
      let target = display.fitted(CGRect(x: point.x, y: point.y - frame.height, width: frame.width, height: frame.height))
      hiddenDisplay_setFrameTopLeftPoint(CGPoint(x: target.minX, y: target.maxY))
    } else {
      hiddenDisplay_setFrameTopLeftPoint(point)
    }
  }
}
