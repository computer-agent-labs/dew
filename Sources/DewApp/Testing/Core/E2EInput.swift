import AppKit
import Carbon.HIToolbox

/// Synthetic input that goes through the real AppKit paths.
///
/// Default delivery is `NSApp.postEvent(_:atStart:)`: events enter the app's event queue, so local NSEvent
/// monitors (shortcut pipeline, sidebar drag engine), tracking loops (`nextEvent(matching:)`) and
/// `-[NSApplication sendEvent:]` (→ SwiftUI / Chromium) all see them. `.send` dispatches directly with
/// `NSApp.sendEvent` which BYPASSES local monitors (kept for comparison / special cases).
///
/// Caveat for product code: `NSEvent.mouseLocation` and `NSEvent.pressedMouseButtons` reflect
/// the hardware and do not change for synthetic events — drag/hover engines must use the event's own
/// `locationInWindow` / type instead, or E2E results are meaningless.
@MainActor
enum E2EInput {
  enum Delivery: String, Sendable { case post, send }
  enum Button: Sendable { case left, right, middle }

  static var delivery: Delivery = .post
  /// Count of events injected (for diagnostics).
  static private(set) var injected = 0
  /// Recent injected events (monotonic time, keyboard or not): the runner uses them to tell whether a failing step
  /// depended on the foreground (key / mouse input needs the app active and the window key).
  static private(set) var dispatchLog: [(ns: UInt64, keyboard: Bool)] = []

  static func dispatch(_ event: NSEvent, via: Delivery? = nil) {
    injected += 1
    let keyboard = [.keyDown, .keyUp, .flagsChanged].contains(event.type)
    dispatchLog.append((e2eNowNs(), keyboard))
    if dispatchLog.count > 20_000 { dispatchLog.removeFirst(10_000) }
    E2EVirtualPointer.track(event)
    switch via ?? delivery {
    case .post: NSApp.postEvent(event, atStart: false)
    case .send: NSApp.sendEvent(event)
    }
  }

  static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

  /// Hardware mouse events carry increasing event numbers; code de-duplicating on `eventNumber` (e.g. a drag engine
  /// ignoring a repeated mouse-up) would otherwise see every synthetic event as the same one.
  private static var eventCounter = Int(Int32.max / 2) + Int.random(in: 0..<100_000)
  static func nextEventNumber() -> Int { eventCounter += 1; return eventCounter }

  /// Lets the run loop drain posted events (a posted event is handled on the next run-loop pass).
  static func settle(_ seconds: TimeInterval = 0.016) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
  }

  // MARK: Mouse

  static func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = [],
                         clickCount: Int = 1, pressure: Float = 1) -> NSEvent? {
    NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: now, windowNumber: window.windowNumber,
                       context: nil, eventNumber: nextEventNumber(), clickCount: clickCount, pressure: pressure)
  }

  static func move(to point: NSPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = [], via: Delivery? = nil) async {
    if let e = mouseEvent(.mouseMoved, at: point, in: window, modifiers: modifiers, clickCount: 0, pressure: 0) { dispatch(e, via: via) }
    await settle()
  }

  /// Moves the pointer the way a person does: the real cursor goes to `point` too, then a mouseMoved is posted there.
  ///
  /// Use it for hover. AppKit re-checks its tracking areas against the hardware cursor after it handles a mouse event,
  /// so a posted move alone hovers a nested NSHostingView (sidebar rows in their NSTableView cells) only until that
  /// re-check sends it mouseExited at the real cursor's position (measured: entered at the posted point, exited at the
  /// cursor's). The window-sized root hosting view doesn't notice (the real cursor stays inside it), which is why tile
  /// and toast hover seemed to work with posted moves. Warping needs no permission but only works while the app is
  /// active; background runs never move the user's cursor: the posted event moves the test's own pointer there
  /// (`E2EVirtualPointer`: the pointer location, tracking-area events, the window under it).
  static func hover(to point: NSPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) async {
    if NSApp.isActive, !E2EBackground.enabled, let primary = NSScreen.screens.first {
      let screen = window.convertPoint(toScreen: point)
      CGWarpMouseCursorPosition(CGPoint(x: screen.x, y: primary.frame.maxY - screen.y))
    }
    await move(to: point, in: window, modifiers: modifiers)
  }

  /// Posts flagsChanged for each modifier going down (true) or up, like hardware does around a modified click.
  static func modifierTransitions(_ modifiers: NSEvent.ModifierFlags, down: Bool, in window: NSWindow, via: Delivery? = nil) {
    let mods = modifiers.intersection([.command, .shift, .option, .control])
    guard !mods.isEmpty else { return }
    var current: NSEvent.ModifierFlags = down ? [] : mods
    let order = down ? modifierKeyCodes : modifierKeyCodes.reversed()
    for (flag, code) in order where mods.contains(flag) {
      if down { current.insert(flag) } else { current.remove(flag) }
      if let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: current, timestamp: now, windowNumber: window.windowNumber,
                                  context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) {
        dispatch(e, via: via)
      }
    }
  }

  static func click(at point: NSPoint, in window: NSWindow, button: Button = .left, modifiers: NSEvent.ModifierFlags = [],
                    clickCount: Int = 1, holdFor: TimeInterval = 0.05, via: Delivery? = nil) async {
    modifierTransitions(modifiers, down: true, in: window, via: via)
    defer { modifierTransitions(modifiers, down: false, in: window, via: via) }
    await move(to: point, in: window, modifiers: modifiers, via: via)
    for n in 1...max(1, clickCount) {
      switch button {
      case .left, .right:
        let (down, up): (NSEvent.EventType, NSEvent.EventType) = button == .left ? (.leftMouseDown, .leftMouseUp) : (.rightMouseDown, .rightMouseUp)
        if let e = mouseEvent(down, at: point, in: window, modifiers: modifiers, clickCount: n) { dispatch(e, via: via) }
        await settle(holdFor)
        if let e = mouseEvent(up, at: point, in: window, modifiers: modifiers, clickCount: n, pressure: 0) { dispatch(e, via: via) }
      case .middle:
        // NSEvent(cgEvent:) of a fresh Quartz event loses the window; round-trip an AppKit event instead and set the
        // button number (2 = middle) on its CGEvent, which keeps windowNumber + locationInWindow.
        for type in [NSEvent.EventType.otherMouseDown, .otherMouseUp] {
          guard let base = mouseEvent(type, at: point, in: window, modifiers: modifiers, clickCount: n, pressure: type == .otherMouseDown ? 1 : 0),
                let cg = base.cgEvent else { continue }
          cg.setIntegerValueField(.mouseEventButtonNumber, value: 2)
          if let e = NSEvent(cgEvent: cg) { dispatch(e, via: via) }
          await settle(type == .otherMouseDown ? holdFor : 0.016)
        }
      }
      await settle(0.03)
    }
    await settle(0.03)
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

  /// Scroll-wheel event at a window point. Built by retyping an AppKit mouse event's CGEvent (keeps windowNumber and
  /// locationInWindow; a fresh Quartz scroll event would be window-less and dropped). `precise` = trackpad-style pixels.
  /// `momentum`: Quartz momentum phase (1 begin, 2 continue, 3 end), as after a trackpad fling.
  static func scroll(dx: CGFloat = 0, dy: CGFloat, at point: NSPoint, in window: NSWindow, precise: Bool = true,
                     phase: NSEvent.Phase = [], momentum: Int64? = nil, via: Delivery? = nil) {
    guard let base = mouseEvent(.mouseMoved, at: point, in: window, clickCount: 0, pressure: 0), let cg = base.cgEvent else { return }
    cg.type = .scrollWheel
    let lines = { (v: CGFloat) -> Int64 in Int64((v / 10).rounded(.towardZero)) }
    cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: precise ? lines(dy) : Int64(dy.rounded()))
    cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: precise ? lines(dx) : Int64(dx.rounded()))
    cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy.rounded()))
    cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx.rounded()))
    cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(dy))
    cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(dx))
    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
    if !phase.isEmpty { cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
    if let momentum { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum) }
    if let e = NSEvent(cgEvent: cg) { dispatch(e, via: via) }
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

  // MARK: Keyboard

  struct Key: Sendable, Equatable {
    var keyCode: UInt16
    var characters: String
    var charactersIgnoringModifiers: String
    var impliedModifiers: NSEvent.ModifierFlags = []

    static let returnKey = Key(keyCode: UInt16(kVK_Return), characters: "\r", charactersIgnoringModifiers: "\r")
    static let tab = Key(keyCode: UInt16(kVK_Tab), characters: "\t", charactersIgnoringModifiers: "\t")
    static let space = Key(keyCode: UInt16(kVK_Space), characters: " ", charactersIgnoringModifiers: " ")
    static let delete = Key(keyCode: UInt16(kVK_Delete), characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}")
    static let forwardDelete = fn(UInt16(kVK_ForwardDelete), NSDeleteFunctionKey)
    static let escape = Key(keyCode: UInt16(kVK_Escape), characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}")
    static let upArrow = arrow(UInt16(kVK_UpArrow), NSUpArrowFunctionKey)
    static let downArrow = arrow(UInt16(kVK_DownArrow), NSDownArrowFunctionKey)
    static let leftArrow = arrow(UInt16(kVK_LeftArrow), NSLeftArrowFunctionKey)
    static let rightArrow = arrow(UInt16(kVK_RightArrow), NSRightArrowFunctionKey)
    static let home = fn(UInt16(kVK_Home), NSHomeFunctionKey)
    static let end = fn(UInt16(kVK_End), NSEndFunctionKey)
    static let pageUp = fn(UInt16(kVK_PageUp), NSPageUpFunctionKey)
    static let pageDown = fn(UInt16(kVK_PageDown), NSPageDownFunctionKey)

    private static func fn(_ code: UInt16, _ scalar: Int) -> Key {
      let s = String(Character(UnicodeScalar(UInt32(scalar))!))
      return Key(keyCode: code, characters: s, charactersIgnoringModifiers: s, impliedModifiers: [.function])
    }
    private static func arrow(_ code: UInt16, _ scalar: Int) -> Key {
      var k = fn(code, scalar); k.impliedModifiers = [.function, .numericPad]; return k
    }

    /// US-ANSI mapping for printable characters (uppercase / shifted symbols imply ⇧).
    static func character(_ c: Character) -> Key? {
      let s = String(c)
      if let code = usBase[s] { return Key(keyCode: code, characters: s, charactersIgnoringModifiers: s) }
      if let base = usShifted[s], let code = usBase[base] {
        return Key(keyCode: code, characters: s, charactersIgnoringModifiers: s, impliedModifiers: [.shift])
      }
      let lower = s.lowercased()
      if lower != s, let code = usBase[lower] {
        return Key(keyCode: code, characters: s, charactersIgnoringModifiers: s, impliedModifiers: [.shift])
      }
      return nil
    }

    static let usBase: [String: UInt16] = [
      "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
      "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
      "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
      "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, " ": 49, "`": 50,
    ]
    static let usShifted: [String: String] = [
      "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", "_": "-", "+": "=",
      "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]
  }

  private static let modifierKeyCodes: [(NSEvent.ModifierFlags, UInt16)] = [
    (.command, UInt16(kVK_Command)), (.shift, UInt16(kVK_Shift)), (.option, UInt16(kVK_Option)), (.control, UInt16(kVK_Control)),
  ]

  static func keyEvent(_ type: NSEvent.EventType, key: Key, modifiers: NSEvent.ModifierFlags, in window: NSWindow, isRepeat: Bool = false) -> NSEvent? {
    let flags = modifiers.union(key.impliedModifiers)
    // With ⌘/⌃ the "characters" of a letter stay the base letter (AppKit behaviour for shortcuts).
    var chars = key.characters
    var ignoring = key.charactersIgnoringModifiers
    if flags.contains(.shift), key.characters.count == 1, let c = key.characters.first, c.isLetter {
      chars = c.uppercased(); ignoring = c.uppercased()
    }
    if flags.contains(.control), let c = chars.unicodeScalars.first, c.isASCII, CharacterSet.letters.contains(c) {
      chars = String(UnicodeScalar(UInt8(c.value & 0x1f)))   // ⌃a → U+0001
    }
    return NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: now, windowNumber: window.windowNumber,
                            context: nil, characters: chars, charactersIgnoringModifiers: ignoring, isARepeat: isRepeat,
                            keyCode: key.keyCode)
  }

  static func flagsChanged(_ flags: NSEvent.ModifierFlags, keyCode: UInt16, in window: NSWindow) -> NSEvent? {
    NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: now, windowNumber: window.windowNumber,
                     context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)
  }

  /// Press and release one key. Modifier keys get their own flagsChanged events (like real hardware).
  static func press(_ key: Key, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow, hold: TimeInterval = 0.03,
                    via: Delivery? = nil) async {
    let mods = modifiers.intersection([.command, .shift, .option, .control])
    var current: NSEvent.ModifierFlags = []
    for (flag, code) in modifierKeyCodes where mods.contains(flag) {
      current.insert(flag)
      if let e = flagsChanged(current, keyCode: code, in: window) { dispatch(e, via: via) }
    }
    if let e = keyEvent(.keyDown, key: key, modifiers: modifiers, in: window) { dispatch(e, via: via) }
    await settle(hold)
    if let e = keyEvent(.keyUp, key: key, modifiers: modifiers, in: window) { dispatch(e, via: via) }
    for (flag, code) in modifierKeyCodes.reversed() where mods.contains(flag) {
      current.remove(flag)
      if let e = flagsChanged(current, keyCode: code, in: window) { dispatch(e, via: via) }
    }
    await settle(0.02)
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

  private init(window: NSWindow, position: NSPoint) { self.window = window; self.position = position }

  /// Mouse-down at `point` (after a move there) and a short human hold.
  static func begin(at point: NSPoint, in window: NSWindow, hold: TimeInterval = 0.12, modifiers: NSEvent.ModifierFlags = []) async -> E2EDragGesture {
    await E2EInput.move(to: point, in: window, modifiers: modifiers)
    if let e = E2EInput.mouseEvent(.leftMouseDown, at: point, in: window, modifiers: modifiers) { E2EInput.dispatch(e) }
    await E2EInput.settle(hold)
    return E2EDragGesture(window: window, position: point)
  }

  /// Drags to `target` over `duration` at `hz` (ease-in-out, real-time paced). `onStep` runs after each event.
  func move(to target: NSPoint, duration: TimeInterval = 0.3, hz: Double = 120,
            onStep: (@MainActor (NSPoint) async -> Void)? = nil) async {
    let start = position
    let frames = max(1, Int(duration * hz))
    let t0 = E2EInput.now
    for f in 1...frames {
      var t = Double(f) / Double(frames)
      t = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
      let p = NSPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t)
      if let e = E2EInput.mouseEvent(.leftMouseDragged, at: p, in: window) { E2EInput.dispatch(e); events += 1 }
      position = p
      if let onStep { await onStep(p) }
      let wait = t0 + Double(f) / hz - E2EInput.now
      if wait > 0 { await E2EInput.settle(wait) } else { await Task.yield() }
    }
  }

  /// Holds still (re-posting the current position so hover logic settles).
  func hover(_ seconds: TimeInterval) async {
    if let e = E2EInput.mouseEvent(.leftMouseDragged, at: position, in: window) { E2EInput.dispatch(e); events += 1 }
    await E2EInput.settle(seconds)
  }

  func release(hold: TimeInterval = 0.08) async {
    guard !released else { return }
    await E2EInput.settle(hold)
    if let e = E2EInput.mouseEvent(.leftMouseUp, at: position, in: window, pressure: 0) { E2EInput.dispatch(e) }
    released = true
    await E2EInput.settle(0.08)
  }
}
