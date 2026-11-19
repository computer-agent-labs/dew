import AppKit
import DewCore

// The overlay's views are in MissionControlOverlay+SwiftUI.swift (today's app) and, in the AppKit twin,
// Sources/DewTwin/Window/MissionControlOverlay+Twin.swift: `MissionControlOverlayView` (`init(info:lines:cornerRadius:)`,
// `lines`, `update(info:lines:)`, `fadeIn()`, `fadeOutAndRemove(animated:)`) and the window's blur.

/// What a window's Mission Control overlay shows (nil from `MissionControlOverlays.info`: none on that window).
struct MissionControlOverlayInfo {
  let palette: Palette
  /// The window's workspace (a mini-window: its page's), for the second line.
  let workspace: Workspace?
  /// Turns the light blur over the window's content on or off. It's drawn in the window's own root
  /// (`MissionControlBlurLayer`): a blur on the frame view, where the card is, sees nothing under it.
  var setBlur: (Bool) -> Void = { _ in }
}

/// Dew's windows say "Dew is here" in Mission Control when "Group windows by application" is off, so they're easy to
/// find among other apps' thumbnails. Thumbnails are the windows' live content, so the overlay is drawn in each window,
/// on top of everything in it, from Mission Control opening until it closes.
///
/// How it knows (no API tells an app that Mission Control is open):
/// - SkyLight's window-server notification 1508 (private, looked up at run time) comes when Mission Control opens and when
///   it closes, and on app switches, full screen and the like. It costs nothing in between: no timer runs while idle.
/// - On each one, and again shortly after (`MissionControlOverlayMachine.confirmDelays`), the window list (public, no
///   permission needed) says whether Mission Control's windows are on screen (`MissionControlDetector`).
/// - While it's shown, the list is read 15 times a second: Dew's windows growing back to their frames mean it's closing,
///   so the overlay fades as the zoom back starts. A click that makes a Dew window key, sleep or the screen locking hide
///   it too.
/// - Without the SkyLight symbol (a later macOS), it never shows.
@MainActor
final class MissionControlOverlays {
  static let shared = MissionControlOverlays()

  /// SkyLight's notification type for a change in the system's window overview (probed 2026-11-17 on 15.7.7, 26.6.2 and
  /// 27.2.1; the other types from 0 to 2000 either don't come for Mission Control or only on 27).
  static let skyLightNotification: UInt32 = 1508
  /// Dev and test launches: the overlay shows on every window, Mission Control or not (screenshots, E2E).
  static let forcedKey = "MissionControlOverlayForced"

  /// What a window's overlay shows; nil: no overlay on it (not a browser window or mini-window, the sign-in card). Set by
  /// `AppDelegate` for the open account data.
  var info: ((NSWindow) -> MissionControlOverlayInfo?)?
  /// SkyLight's notification is registered.
  private(set) var isAvailable = false
  /// Shown on every window whatever Mission Control does (dev and test only).
  var forced = false {
    didSet { if forced != oldValue { forced ? show() : hide() } }
  }
  /// Window-list checks so far (E2E).
  private(set) var checkCount = 0
  /// E2E: what happened, with times, while `recordsEvents` is on (off otherwise: nothing is kept).
  var recordsEvents = false { didSet { events.removeAll() } }
  private(set) var events: [String] = []
  private func note(_ event: @autoclosure () -> String) {
    guard recordsEvents else { return }
    events.append(String(format: "%.3f ", CACurrentMediaTime()) + event())
    if events.count > 400 { events.removeFirst(events.count - 400) }
  }

  private var started = false
  private var machine = MissionControlOverlayMachine()
  private var overlays: [ObjectIdentifier: MissionControlOverlayView] = [:]
  private var pendingChecks: [DispatchWorkItem] = []
  private var openTimer: Timer?
  private var lastSizes: [Int: CGSize] = [:]
  private var lastSizesAt: CFTimeInterval = 0
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []

  var isShown: Bool { !overlays.isEmpty }

  /// The overlay on `window`, if it shows one (E2E).
  func overlay(on window: NSWindow) -> MissionControlOverlayView? { overlays[ObjectIdentifier(window)] }

  func start(devOrTest: Bool) {
    guard !started else { return }
    started = true
    isAvailable = Self.registerSkyLight()
    if !isAvailable { NSLog("MissionControlOverlays: SkyLight's notification is unavailable; no Mission Control overlay") }
    let nc = NotificationCenter.default
    let ws = NSWorkspace.shared.notificationCenter
    /// `body` gets the notification's window, if its object is one.
    func on(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor @Sendable (NSWindow?) -> Void) {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { note in
        let window = note.object as? NSWindow
        MainActor.assumeIsolated { body(window) }
      }
      observers.append((center, token))
    }
    // A click on one of Dew's thumbnails ends Mission Control and makes that window key.
    on(nc, NSWindow.didBecomeKeyNotification) { [weak self] window in
      guard let self else { return }
      if self.forced { self.show(); return }   // forced: windows that came up since get it too
      guard let window, self.overlays[ObjectIdentifier(window)] != nil else { return }
      self.note("a window with the overlay became key")
      self.apply(self.machine.ended(at: CACurrentMediaTime()))
    }
    // Forced: windows that come on screen since get it too.
    on(nc, NSWindow.didChangeOcclusionStateNotification) { [weak self] _ in if self?.forced == true { self?.show() } }
    on(nc, NSWindow.willCloseNotification) { [weak self] window in
      guard let window else { return }
      self?.removeOverlay(from: window, animated: false)
    }
    for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
      on(ws, name) { [weak self] _ in
        guard let self, !self.forced else { return }
        self.note("\(name.rawValue)")
        self.apply(self.machine.reset())
      }
    }
    if devOrTest, UserDefaults.standard.bool(forKey: Self.forcedKey) { forced = true }
  }

  /// What it sees now, for a failing test's log: the window list's Dock and WindowManager windows, its reading, Dew's
  /// windows that qualify.
  func diagnostics() -> String {
    let list = (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? [])
      .compactMap(WindowServerWindow.init(info:))
    let screens = MissionControlDetector.screenFrames(NSScreen.screens.map(\.frame))
    let system = list.filter { $0.owner == "Dock" || $0.owner == "WindowManager" }
      .map { "\($0.owner) L\($0.layer) \(Int($0.bounds.minX)),\(Int($0.bounds.minY)) \(Int($0.bounds.width))x\(Int($0.bounds.height))" }
    return "available=\(isAvailable) checks=\(checkCount) grouping=\(MissionControlGrouping.read()) shown=\(machine.isShown) "
      + "closing=\(machine.isClosing) state=\(MissionControlDetector.state(of: list, screens: screens)) screens=\(screens) "
      + "eligible=\(eligibleWindows(onActiveSpace: true).count)/\(eligibleWindows(onActiveSpace: false).count) system=\(system)"
  }

  // MARK: Detection

  /// The window server changed something: check now and a little after.
  fileprivate func windowServerChanged() {
    guard !forced else { return }
    note("window server changed")
    pendingChecks.forEach { $0.cancel() }
    pendingChecks = MissionControlOverlayMachine.confirmDelays.map { delay in
      let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.check() } }
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
      return item
    }
  }

  private func check() {
    guard !forced else { return }
    let windows = eligibleWindows(onActiveSpace: true)
    guard !windows.isEmpty else {
      note("check: no windows")
      apply(machine.reset())
      updateOpenChecks()
      return
    }
    let grouping = MissionControlGrouping.read()
    // Grouping on and nothing showing: nothing to do, not even the window list.
    if grouping, !machine.wantsOpenChecks { return }
    checkCount += 1
    let list = (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? [])
      .compactMap(WindowServerWindow.init(info:))
    let state = MissionControlDetector.state(of: list, screens: MissionControlDetector.screenFrames(NSScreen.screens.map(\.frame)))
    var sizes: [Int: CGSize] = [:]
    var growing = false
    for window in windows {
      guard let entry = list.first(where: { $0.number == window.windowNumber }) else { continue }
      sizes[window.windowNumber] = entry.bounds.size
      if MissionControlCloseDetector.isGrowing(previous: lastSizes[window.windowNumber], current: entry.bounds.size) { growing = true }
    }
    let now = CACurrentMediaTime()
    let settled = MissionControlCloseDetector.isSettled(previous: lastSizes, current: sizes, interval: now - lastSizesAt)
    lastSizes = sizes
    lastSizesAt = now
    note("check \(state) grouping=\(grouping) growing=\(growing) settled=\(settled) shown=\(machine.isShown) closing=\(machine.isClosing) sizes=\(sizes.values.map { "\(Int($0.width))x\(Int($0.height))" })")
    if growing, machine.isShown { apply(machine.ended(at: now)) }
    apply(machine.observed(state, groupingOn: grouping, at: now, settled: settled))
    updateOpenChecks()
  }

  private func updateOpenChecks() {
    if machine.wantsOpenChecks {
      guard openTimer == nil else { return }
      let timer = Timer(timeInterval: MissionControlOverlayMachine.openCheckInterval, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.check() }
      }
      RunLoop.main.add(timer, forMode: .common)
      openTimer = timer
    } else {
      openTimer?.invalidate()
      openTimer = nil
      lastSizes = [:]
    }
  }

  private func apply(_ change: MissionControlOverlayMachine.Change) {
    if change != .none { note("\(change)") }
    switch change {
    case .show: show()
    case .hide: hide()
    case .none: break
    }
  }

  /// Browser windows and mini-windows Mission Control shows: visible, not minimized, not full screen (a full-screen window
  /// is a Space of its own, in the Spaces bar), on the current Spaces (forced: any Space, for background test runs).
  private func eligibleWindows(onActiveSpace: Bool) -> [NSWindow] {
    NSApp.windows.filter { window in
      (window is MainWindow || window is MiniWindow) && window.isVisible && !window.isMiniaturized
        && !window.styleMask.contains(.fullScreen) && (!onActiveSpace || window.isOnActiveSpace) && info?(window) != nil
    }
  }

  // MARK: Showing

  private func show() {
    let windows = eligibleWindows(onActiveSpace: !forced)
    for window in windows {
      // On the window's frame view, over the content view.
      guard let info = info?(window), let contentView = window.contentView, let frameView = contentView.superview else { continue }
      let lines = MissionControlOverlayLines.lines(windowCount: windows.count, workspaceTitle: info.workspace?.displayTitle)
      if let existing = overlays[ObjectIdentifier(window)] {
        existing.update(info: info, lines: lines)
        existing.fadeIn()
        continue
      }
      let view = MissionControlOverlayView(info: info, lines: lines, cornerRadius: WindowCorners.radius(of: window))
      view.frame = contentView.frame
      view.autoresizingMask = [.width, .height]
      frameView.addSubview(view, positioned: .above, relativeTo: nil)
      overlays[ObjectIdentifier(window)] = view
      view.fadeIn()
    }
  }

  private func hide() {
    for view in overlays.values { view.fadeOutAndRemove(animated: true) }
    overlays.removeAll()
  }

  private func removeOverlay(from window: NSWindow, animated: Bool) {
    guard let view = overlays.removeValue(forKey: ObjectIdentifier(window)) else { return }
    view.fadeOutAndRemove(animated: animated)
  }

  // MARK: SkyLight

  private typealias NotifyProc = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?) -> Void
  private typealias RegisterNotifyProc = @convention(c) (NotifyProc, UInt32, UnsafeMutableRawPointer?) -> Int32

  private static func registerSkyLight() -> Bool {
    guard let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
          let symbol = dlsym(sky, "SLSRegisterNotifyProc") else { return false }
    let register = unsafeBitCast(symbol, to: RegisterNotifyProc.self)
    let proc: NotifyProc = { _, _, _, _ in
      DispatchQueue.main.async { MainActor.assumeIsolated { MissionControlOverlays.shared.windowServerChanged() } }
    }
    return register(proc, skyLightNotification, nil) == 0
  }
}

extension AppServices {
  /// `MissionControlOverlays.info`: a browser window's (not on the sign-in card) or a mini-window's.
  func missionControlOverlayInfo(for window: NSWindow) -> MissionControlOverlayInfo? {
    if window is MainWindow {
      guard let app = windows.open.first(where: { $0.window === window }), windows.controller(of: app)?.showsSignInCard != true else { return nil }
      return MissionControlOverlayInfo(palette: app.palette, workspace: app.currentWorkspace,
                                       setBlur: { [weak app] on in app?.missionControlBlur = on })
    }
    if window is MiniWindow, let controller = miniWindows.controller(for: window) {
      return MissionControlOverlayInfo(palette: controller.app.palette, workspace: controller.tab?.workspace,
                                       setBlur: { [weak controller] on in controller?.state.missionControlBlur = on })
    }
    return nil
  }
}
