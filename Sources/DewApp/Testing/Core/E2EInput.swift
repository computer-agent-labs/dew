#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// The tests' name for `WindowInput`, with the gestures only they use.
typealias E2EInput = WindowInput

@MainActor
extension WindowInput {
  /// Recent injected events (monotonic time, keyboard or not): the runner uses them to tell whether a failing step
  /// depended on the foreground (key / mouse input needs the app active and the window key).
  static private(set) var dispatchLog: [(ns: UInt64, keyboard: Bool, timestamp: TimeInterval)] = []

  /// Starts `dispatchLog`.
  static func logDispatches() {
    onDispatch = { event in
      let keyboard = [.keyDown, .keyUp, .flagsChanged].contains(event.type)
      dispatchLog.append((e2eNowNs(), keyboard, event.timestamp))
      if dispatchLog.count > 20_000 { dispatchLog.removeFirst(10_000) }
    }
  }

  /// Moves the pointer the way a person does: the real cursor goes to `point` too, then a mouseMoved is posted there.
  ///
  /// Use it for hover. AppKit re-checks its tracking areas against the hardware cursor after it handles a mouse event,
  /// so a posted move alone hovers a nested NSHostingView (sidebar rows in their NSTableView cells) only until that
  /// re-check sends it mouseExited at the real cursor's position (measured: entered at the posted point, exited at the
  /// cursor's). The window-sized root hosting view doesn't notice (the real cursor stays inside it), which is why tile
  /// and toast hover seemed to work with posted moves. Warping needs no permission. It happens while the app is active,
  /// or behind because the test put it there (`ActivationWatch.isBehindOnPurpose`: an inactive app's hover follows the
  /// real pointer too, and without the warp a foreground run's hover with Dew behind never happened), never once
  /// someone else took the front; background runs never move the user's cursor: the posted event moves the test's own
  /// pointer there (`E2EVirtualPointer`: the pointer location, tracking-area events, the window under it).
  ///
  /// Typing hides the pointer until it moves (`NSCursor.setHiddenUntilMouseMoves`: Lazy Search's arrows, any text field),
  /// and a warp isn't a move: hidden, the pointer reached no hover for the rest of the run (measured on a test Mac: a
  /// spec typing in the bar failed every later hover spec). It's shown first, as a person's next move would.
  /// Where the window server gives the real pointer to another app's window (macOS 27's Notification Center over the
  /// main display, an alert), Dew sees no hover at all: that spot is noted (`coveredSpots`) and a failing test is ENV.
  static func hover(to point: NSPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) async {
    if NSApp.isActive || ActivationWatch.isBehindOnPurpose, !E2EBackground.enabled, let primary = NSScreen.screens.first {
      NSCursor.setHiddenUntilMouseMoves(false)
      let screen = window.convertPoint(toScreen: point)
      E2ERealInput.warp(CGPoint(x: screen.x, y: primary.frame.maxY - screen.y))
      noteCoveredSpot(screen)
    }
    await move(to: point, in: window, modifiers: modifiers)
  }

  /// Where the real pointer rests when a foreground test starts: the middle of the menu-bar strip of the screen the
  /// test's window is on (the main display's when there's no window), where no Dew view has a tracking area and neither
  /// the Dock nor a hot corner reacts. A click doesn't move the real pointer and a hover leaves it where it went, so
  /// without this a test began wherever the previous test, or the previous launch, left it, and a view that appeared
  /// under it took the hover (the command bar's highlight on its third row, Peek's keep button already under the
  /// pointer so its tooltip never started). It's the window's own screen because real-pointer moves start from here in
  /// a straight line: parked on the main display with the window on another one, the line to the window crossed its top
  /// strip from the side and hovered what it passed (the workspace chip, before a pill's pickup or edge scroll). From
  /// the window's own screen the way in is the same as on a Mac with one display. When that spot is under the window (a
  /// display with no menu bar of its own, as with "Displays have separate Spaces" off, which the window fills to the
  /// top, or the window full screen there), it parks on the main display's menu bar instead. A posted move to the key
  /// window at the same spot ends the hover the old spot had, as `hover` keeps the warp and the posted event together.
  /// Like `hover`, it moves the real pointer only while Dew is in front or behind because a test put it there, never
  /// once someone else took the front (a foreground run on a person's Mac they switched away from). Background runs
  /// never move it (their pointer is `E2EVirtualPointer`). Returns where the pointer was, what was under it and the
  /// screen it was parked on, or nil when it was there already or wasn't moved.
  static func parkRealPointer() async -> String? {
    guard NSApp.isActive || ActivationWatch.isBehindOnPurpose, !E2EBackground.enabled,
          let primary = NSScreen.screens.first else { return nil }
    let window = (NSApp.keyWindow ?? NSApp.mainWindow).flatMap { $0.isVisible ? $0 : nil }
    func spot(on screen: NSScreen) -> NSPoint { NSPoint(x: screen.frame.midX, y: screen.frame.maxY - 4) }
    var screen = window?.screen ?? primary
    var covered: NSScreen?
    if let window, screen != primary, window.frame.contains(spot(on: screen)) {
      covered = screen
      screen = primary
    }
    let was = NSEvent.mouseLocation
    let park = spot(on: screen)
    guard hypot(was.x - park.x, was.y - park.y) > 2 else { return nil }
    let under = windowDescription(at: was)
    NSCursor.setHiddenUntilMouseMoves(false)
    // CG's global space: top-left origin, the main display's.
    E2ERealInput.warp(CGPoint(x: park.x, y: primary.frame.maxY - park.y))
    if let window {
      await move(to: window.convertPoint(fromScreen: park), in: window)
    }
    var which = screen == primary ? "the main display" : "\(screen.localizedName) \(NSStringFromRect(screen.frame))"
    if let covered { which += " (the window covers the top of \(covered.localizedName) \(NSStringFromRect(covered.frame)))" }
    return "(\(Int(was.x)), \(Int(was.y))) over \(under); parked on \(which)"
  }

  /// The window under a screen point, for logs: Dew's own by its class (never a title: pages name them), another app's
  /// by its owner.
  private static func windowDescription(at screen: NSPoint) -> String {
    let number = NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0)
    guard number > 0 else { return "no window" }
    if let window = NSApp.window(withWindowNumber: number) { return "Dew's \(Swift.type(of: window))" }
    let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(number)) as? [[String: Any]])?.first
    return "\(info?[kCGWindowOwnerName as String] as? String ?? "another app")'s window"
  }

  /// Hover spots whose window, to the window server, is another app's ("<owner> at (x, y)"), oldest first.
  static private(set) var coveredSpots: [String] = []

  private static func noteCoveredSpot(_ screen: NSPoint) {
    let number = NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0)
    guard number > 0, NSApp.window(withWindowNumber: number) == nil else { return }
    let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(number)) as? [[String: Any]])?.first
    guard (info?[kCGWindowOwnerPID as String] as? Int32) != ProcessInfo.processInfo.processIdentifier else { return }
    let owner = info?[kCGWindowOwnerName as String] as? String ?? "window \(number)"
    coveredSpots.append("\(owner) at (\(Int(screen.x)), \(Int(screen.y)))")
  }

  enum Easing: Sendable { case linear, easeInOut }

  /// Presses at `from`, moves along a straight path to `to` with events at `hz` spaced in real time, releases.
  /// Mirrors a human drag: a short hold before moving, a small initial jitter past the drag threshold, and a pause
  /// before release. Returns the number of drag events posted.
  @discardableResult
  static func drag(from: NSPoint, to: NSPoint, in window: NSWindow, duration: TimeInterval = 0.45, hz: Double = 120,
                   holdBeforeMove: TimeInterval = 0.12, holdAtEnd: TimeInterval = 0.12, easing: Easing = .easeInOut,
                   modifiers: NSEvent.ModifierFlags = [], via: Delivery? = nil,
                   onStep: (@MainActor (Int, NSPoint) async -> Void)? = nil) async -> Int {
    await dragPath([from, to], in: window, duration: duration, hz: hz, holdBeforeMove: holdBeforeMove, holdAtEnd: holdAtEnd,
                   easing: easing, modifiers: modifiers, via: via, onStep: onStep)
  }

  /// Multi-segment drag through `points` (first = press, last = release).
  @discardableResult
  static func dragPath(_ points: [NSPoint], in window: NSWindow, duration: TimeInterval = 0.6, hz: Double = 120,
                       holdBeforeMove: TimeInterval = 0.12, holdAtEnd: TimeInterval = 0.12, easing: Easing = .easeInOut,
                       modifiers: NSEvent.ModifierFlags = [], via: Delivery? = nil,
                       onStep: (@MainActor (Int, NSPoint) async -> Void)? = nil) async -> Int {
    guard let start = points.first, let end = points.last else { return 0 }
    await move(to: start, in: window, modifiers: modifiers, via: via)
    if let e = mouseEvent(.leftMouseDown, at: start, in: window, modifiers: modifiers) { dispatch(e, via: via) }
    await settle(holdBeforeMove)
    // Segment lengths for time allocation.
    var lengths: [CGFloat] = []
    for i in 1..<max(points.count, 2) where i < points.count { lengths.append(hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)) }
    let total = max(lengths.reduce(0, +), 1)
    let frames = max(2, Int(duration * hz))
    let interval = 1.0 / hz
    var posted = 0
    let t0 = now
    for f in 1...frames {
      var t = Double(f) / Double(frames)
      if easing == .easeInOut { t = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2 }
      // Locate point at arc length t*total.
      var target = t * Double(total)
      var p = end
      for (i, len) in lengths.enumerated() {
        if target <= Double(len) || i == lengths.count - 1 {
          let k = len > 0 ? CGFloat(min(1, target / Double(len))) : 1
          p = NSPoint(x: points[i].x + (points[i + 1].x - points[i].x) * k, y: points[i].y + (points[i + 1].y - points[i].y) * k)
          break
        }
        target -= Double(len)
      }
      if let e = mouseEvent(.leftMouseDragged, at: p, in: window, modifiers: modifiers) { dispatch(e, via: via); posted += 1 }
      if let onStep { await onStep(f, p) }
      // Real-time pacing: sleep until the next frame boundary.
      let next = t0 + Double(f) * interval
      let wait = next - now
      if wait > 0 { await settle(wait) } else { await Task.yield() }
    }
    await settle(holdAtEnd)
    if let e = mouseEvent(.leftMouseUp, at: end, in: window, modifiers: modifiers, pressure: 0) { dispatch(e, via: via) }
    await settle(0.05)
    return posted
  }

  /// Smooth scroll of `total` points over `duration` at `hz` (real-time paced).
  /// `phases` adds trackpad gesture phases (began/changed/ended); off by default (phase-less precise deltas are
  /// applied directly by NSScrollView, like a smooth-scrolling mouse).
  static func smoothScroll(dy total: CGFloat, at point: NSPoint, in window: NSWindow, duration: TimeInterval = 1.0, hz: Double = 120,
                           phases: Bool = false, via: Delivery? = nil) async {
    let frames = max(1, Int(duration * hz))
    let per = total / CGFloat(frames)
    let t0 = now
    for f in 1...frames {
      scroll(dy: per, at: point, in: window, phase: phases ? (f == 1 ? .began : .changed) : [], via: via)
      let wait = t0 + Double(f) / hz - now
      if wait > 0 { await settle(wait) } else { await Task.yield() }
    }
    if phases { scroll(dy: 0, at: point, in: window, phase: .ended, via: via) }
  }

  /// Press and release one key at once (`NSApp.sendEvent`, no yield): presses sent back to back are all handled before
  /// any timer or task of the app runs between them, as two quick presses arriving while the main thread is busy.
  static func pressNow(_ key: Key, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
    let mods = modifiers.intersection([.command, .shift, .option, .control])
    var current: NSEvent.ModifierFlags = []
    for (flag, code) in modifierKeyCodes where mods.contains(flag) {
      current.insert(flag)
      if let e = flagsChanged(current, keyCode: code, in: window) { dispatch(e, via: .send) }
    }
    if let e = keyEvent(.keyDown, key: key, modifiers: modifiers, in: window) { dispatch(e, via: .send) }
    if let e = keyEvent(.keyUp, key: key, modifiers: modifiers, in: window) { dispatch(e, via: .send) }
    for (flag, code) in modifierKeyCodes.reversed() where mods.contains(flag) {
      current.remove(flag)
      if let e = flagsChanged(current, keyCode: code, in: window) { dispatch(e, via: .send) }
    }
  }

  /// Press a character key ("j", "K", "/") optionally with modifiers.
  static func press(_ character: Character, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow, via: Delivery? = nil) async {
    guard let k = Key.character(character) else { return }
    await press(k, modifiers: modifiers, in: window, via: via)
  }

  /// Types text key by key (printable US characters; others are skipped) with `interval` between keys.
  static func type(_ text: String, in window: NSWindow, interval: TimeInterval = 0.012, via: Delivery? = nil) async {
    for c in text {
      if c == "\n" { await press(.returnKey, in: window, via: via) }
      else if let k = Key.character(c) { await press(k, in: window, hold: 0.008, via: via) }
      await settle(interval)
    }
  }

  /// ⌘V into `view` as the Edit menu does it: the menu's Paste is checked with the view (`validateUserInterfaceItem`) and
  /// sent to it only when that turns it on. False when Paste is off, as a person's ⌘V would beep. The menu would look
  /// for the view through the key window, which a background run's window isn't, so the view is named instead.
  @discardableResult
  static func menuPaste(into view: NSView) -> Bool {
    let paste = #selector(NSText.paste(_:))
    let item = NSApp.mainMenu?.items.lazy.compactMap { $0.submenu?.items.first { $0.action == paste } }.first
      ?? NSMenuItem(title: "Paste", action: paste, keyEquivalent: "v")
    guard let validator = view as? NSUserInterfaceValidations, validator.validateUserInterfaceItem(item) else { return false }
    return NSApp.sendAction(paste, to: view, from: item)
  }
}

/// An interactive mouse drag made of posted events with real-time pacing, for drags whose target is only known once
/// the drag is in flight (e.g. the split-screen drop target appears after pick-up):
///   let g = await E2EDragGesture.begin(at: p, in: w); await g.move(to: q); …; await g.release()
@MainActor
final class E2EDragGesture {
  let window: NSWindow
  private(set) var position: NSPoint
  private(set) var events = 0
  private(set) var released = false
  /// Held on the drag's moves and its release from now on (⌥ as the page is let go), as each mouse event reports them.
  var modifiers: NSEvent.ModifierFlags = []

  private init(window: NSWindow, position: NSPoint) { self.window = window; self.position = position }

  /// Gestures whose button is down: a test that fails, times out or is canceled between `begin` and `release` never
  /// lets go, so the runner does after every test (`releaseLeftovers`), and the next test's clicks aren't drags.
  private static var down: [E2EDragGesture] = []

  /// Mouse-down at `point` (after a move there) and a short human hold.
  static func begin(at point: NSPoint, in window: NSWindow, hold: TimeInterval = 0.12, modifiers: NSEvent.ModifierFlags = []) async -> E2EDragGesture {
    await E2EInput.move(to: point, in: window, modifiers: modifiers)
    return await press(at: point, in: window, hold: hold, modifiers: modifiers)
  }

  /// `begin`, but `ready` is asked after the move there and right before the mouse-down, with no await between them:
  /// false presses nothing and returns nil. For a press on something that can move under a still pointer (a list row
  /// while the list scrolls): the move's turn lets the app run, so what was read before it can be stale.
  static func begin(at point: NSPoint, in window: NSWindow, hold: TimeInterval = 0.12, modifiers: NSEvent.ModifierFlags = [],
                    onlyIf ready: @MainActor () -> Bool) async -> E2EDragGesture? {
    await E2EInput.move(to: point, in: window, modifiers: modifiers)
    guard ready() else { return nil }
    return await press(at: point, in: window, hold: hold, modifiers: modifiers)
  }

  private static func press(at point: NSPoint, in window: NSWindow, hold: TimeInterval, modifiers: NSEvent.ModifierFlags) async -> E2EDragGesture {
    let gesture = E2EDragGesture(window: window, position: point)
    if let e = E2EInput.mouseEvent(.leftMouseDown, at: point, in: window, modifiers: modifiers) { E2EInput.dispatch(e) }
    down.append(gesture)
    await E2EInput.settle(hold)
    return gesture
  }

  /// Lets go of every gesture still down (mouse-up where it is, at once). Returns how many there were.
  @discardableResult
  static func releaseLeftovers() -> Int {
    let left = down
    down = []
    for g in left where !g.released { g.releaseNow() }
    return left.count
  }

  private func releaseNow() {
    if let e = E2EInput.mouseEvent(.leftMouseUp, at: position, in: window, modifiers: modifiers, pressure: 0) { E2EInput.dispatch(e) }
    released = true
    Self.down.removeAll { $0 === self }
  }

  /// Drags to `target` over `duration` at `hz` (ease-in-out, real-time paced). `onStep` runs after each event.
  func move(to target: NSPoint, duration: TimeInterval = 0.3, hz: Double = 120,
            onStep: (@MainActor (NSPoint) async -> Void)? = nil) async {
    let start = position
    let frames = max(1, Int(duration * hz))
    let t0 = E2EInput.now
    for f in 1...frames {
      // Let go already (by the runner, after a test that timed out but whose body still runs): no drag without a button.
      guard !released else { return }
      var t = Double(f) / Double(frames)
      t = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
      let p = NSPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t)
      if let e = E2EInput.mouseEvent(.leftMouseDragged, at: p, in: window, modifiers: modifiers) { E2EInput.dispatch(e); events += 1 }
      position = p
      if let onStep { await onStep(p) }
      let wait = t0 + Double(f) / hz - E2EInput.now
      if wait > 0 { await E2EInput.settle(wait) } else { await Task.yield() }
    }
  }

  /// Holds still (re-posting the current position so hover logic settles).
  func hover(_ seconds: TimeInterval) async {
    guard !released else { return }
    if let e = E2EInput.mouseEvent(.leftMouseDragged, at: position, in: window, modifiers: modifiers) { E2EInput.dispatch(e); events += 1 }
    await E2EInput.settle(seconds)
  }

  func release(hold: TimeInterval = 0.08) async {
    guard !released else { return }
    await E2EInput.settle(hold)
    guard !released else { return }
    releaseNow()
    await E2EInput.settle(0.08)
  }
}
