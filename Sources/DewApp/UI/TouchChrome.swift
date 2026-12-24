import AppKit
import DewCore
import DewEngine
import os

/// Whether the last pointing input was a finger on a touch display (`TouchChrome`), observable: the current page row
/// shows the actions hover shows while it is (`TabRow`).
@MainActor @Observable
final class TouchMode {
  static let shared = TouchMode()
  /// Posted when finger mode starts or ends (views that don't observe lay out again).
  static let didChange = Notification.Name("DewTouchModeDidChange")
  private(set) var fingerMode = false

  private init() {}

  fileprivate func set(_ on: Bool) {
    guard fingerMode != on else { return }
    fingerMode = on
    TouchChrome.fingerModeNow = on
    NotificationCenter.default.post(name: Self.didChange, object: nil)
    // The page list samples its hover again: none in finger mode, the pointer's once it ends.
    NotificationCenter.default.post(name: AgentHoverPointer.didChange, object: nil)
  }
}

/// A small target a finger's press goes to from up to `fingerReach` points beyond its frame, when it lands on nothing
/// that takes it (`TouchChrome`). Nothing is drawn bigger, and the mouse hits only the frame.
@MainActor
protocol FingerTarget: NSView {
  var fingerReach: CGFloat { get }
}

extension FingerTarget {
  var fingerReach: CGFloat { FingerReach.reach }
}

/// A view with a hold of its own (Back and Forward's history menu): a finger's hold there is the view's, not
/// `TouchChrome`'s menu or pick-up.
@MainActor
protocol OwnsTouchHold: NSView {}

/// A touch display's finger on Dew's own views. A Mac without one sends no direct touches, so nothing here changes what
/// its mouse or trackpad does. AppKit gives a plain view a finger only as an emulated mouse: a tap is a move, a press and a release,
/// a drag a mouse drag, and nothing hovers or right-clicks. Taps go on through that emulation, so every view's own mouse
/// handling stays as it is; this adds only what AppKit doesn't give:
/// - Finger mode (`FingerSequence`): a recognizer on each window (`TouchChromeRecognizer`) sees every finger and never
///   takes a tap, so which mouse events are a finger's is known. A finger's moves give no hover (dropped here, and
///   `ModalHoverGate` holds back enters), and the views that sample the pointer read none; the next real move gives
///   hover back where the pointer is.
/// - A plain finger drag scrolls: a drag that would pick a sidebar item up (`DragController`, `StripPickup`) doesn't
///   while a finger is down, and the list's own touch scrolling has it.
/// - A hold (0.5 s, under 10 pt): lifted, the item's right-click menu at the finger; moved, the item picked up and
///   carried as a mouse drag carries it. The hold claims the touch, and events of its own stand in for the emulation's.
/// - A swipe in from the hidden sidebar's edge, or down from the hidden top bar's, brings it out
///   (`EdgeRevealController.revealFromTouch`); a finger landing outside puts it away.
/// - A press that lands on nothing that takes it goes to the nearest small target within reach (`FingerTarget`).
@MainActor
enum TouchChrome {
  /// `TouchMode.shared.fingerMode` without observing it (the hover gate and the pointer samplers).
  fileprivate(set) static var fingerModeNow = false
  private static var sequence = FingerSequence()

  // MARK: Windows

  /// Content views that have their recognizer.
  private static let attached = NSHashTable<NSView>.weakObjects()

  /// The window's content gets its recognizer (once): as the browser window is built (`AppDelegate.configure`), as any
  /// window becomes key or main, and on a mouse event in a window whose content doesn't have one yet (a content view
  /// swapped, a window that never became key).
  static func attach(_ window: NSWindow) {
    installWindowWatch()
    guard window is MainWindow || window is MiniWindow, let content = window.contentView, !attached.contains(content) else { return }
    attached.add(content)
    guard !content.gestureRecognizers.contains(where: { $0 is TouchChromeRecognizer }) else { return }
    content.addGestureRecognizer(TouchChromeRecognizer())
  }

  /// The recognizer on `window`'s content (tests drive it).
  static func recognizer(in window: NSWindow) -> NSGestureRecognizer? {
    window.contentView?.gestureRecognizers.first { $0 is TouchChromeRecognizer }
  }

  private static var windowWatches: [NSObjectProtocol] = []
  /// A window made later gets its recognizer as it first becomes key or main.
  private static func installWindowWatch() {
    guard windowWatches.isEmpty else { return }
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
      windowWatches.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
        nonisolated(unsafe) let window = note.object as? NSWindow
        MainActor.assumeIsolated { if let window { attach(window) } }
      })
    }
  }

  // MARK: Fingers (from the recognizer)

  fileprivate static func fingerBegan(at windowPoint: NSPoint, in window: NSWindow, first: Bool) {
    let screen = window.convertPoint(toScreen: windowPoint)
    if first {
      // A hold before this one is over (its own last event may still be on its way).
      if hold == nil { endHold() }
      sendPendingTap()
      sawFingerMouseDown = false
      feedTimer?.cancel()
      feedTimer = nil
      fed = nil
      // The last sequence's quiet is for its own late emulation: this finger's emulation is its own.
      fedQuietUntil = 0
      ownTrace = []
      order.begin()
    }
    order.note("began")
    if sequence.began(at: screen, time: now) { TouchMode.shared.set(true) }
    if first, let app = (window.windowController as? MainWindowController)?.app { app.edgeReveal?.touchLanded(at: windowPoint) }
  }

  /// A finger lifted. With no window (it closed, or the view left it mid-touch) it still counts: only its lift window
  /// goes, having no screen point.
  fileprivate static func fingerEnded(at windowPoint: NSPoint, in window: NSWindow?, canceled: Bool) {
    sequence.ended(at: window?.convertPoint(toScreen: windowPoint), time: now)
    order.note(canceled ? "canceled" : "ended")
    if sequence.down == 0 { order.endSoon() }
  }

  fileprivate static func fingersReset() { if sequence.down > 0 { sequence.reset() } }

  fileprivate static func fingerMoved() { sequence.moved(time: now) }

  /// A finger's lift was missed (`FingerSequence.missedLift`): the hold and every recognizer's fingers go too, so the next
  /// touch is a first one again.
  private static func forgetFingers() {
    // What a hold carried drops where the finger last was; a press it held lets go off every view (`holdEnded`).
    let held = hold != nil
    holdEnded(canceled: true)
    fedEnded(at: nil, release: !held)
    endHold()
    for content in attached.allObjects {
      for r in content.gestureRecognizers { (r as? TouchChromeRecognizer)?.forgetFingers() }
    }
    order.note("missed-lift")
    order.endSoon()
  }

  // MARK: Mouse events

  enum Route: @unchecked Sendable {
    case pass, drop
    case replace(NSEvent)
  }

  /// Every event, as the app sends it (`DewApplication.sendEvent`).
  static func route(_ event: NSEvent) -> Route {
    let type = event.type
    switch type {
    case .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseUp: break
    default: return .pass
    }
    if let window = event.window, let content = window.contentView, !attached.contains(content) { attach(window) }
    if isOwn(event) {
      ownTrace.append("sent:" + short(type))
      // The last of a hold's own events: the hold is over.
      if type == .leftMouseUp || type == .rightMouseUp { holdFeeding = false; holdCarrying = false }
      return .pass
    }
    // A plain move while a finger is down that the emulation couldn't have sent: its lift was missed, and the mouse is
    // the mouse's again.
    if type == .mouseMoved, sequence.missedLift(moveAt: now) { forgetFingers() }
    let screen = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? event.locationInWindow
    let (finger, modeChanged) = sequence.mouse(at: screen, time: now)
    if modeChanged { TouchMode.shared.set(sequence.fingerMode) }
    guard finger else { return .pass }
    order.note(Self.short(type))
    if type == .leftMouseUp { sequence.pressReleased() }
    if hold != nil || holdFeeding { ownTrace.append("finger:" + short(type)) }
    // No hover from a finger: its moves reach no view, no tracking area and no edge reveal.
    if type == .mouseMoved { return .drop }
    // A hold has the touch: its own events stand in for the emulation's.
    if holdFeeding || now < holdQuietUntil, type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp { return .drop }
    // The finger's own events stood in for the emulation's (`fed`): its late ones would press a second time.
    if fed != nil || now < fedQuietUntil, type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp { return .drop }
    switch type {
    case .leftMouseDown:
      sawFingerMouseDown = true
      sequence.pressSeen()
      snapOffset = nil
      if let snapped = snap(event) {
        order.snapped = true
        return .replace(snapped)
      }
      return .pass
    case .leftMouseDragged, .leftMouseUp:
      guard let offset = snapOffset else { return .pass }
      if type == .leftMouseUp { snapOffset = nil }
      return moved(event, by: offset).map { .replace($0) } ?? .pass
    default:
      return .pass
    }
  }

  /// A drag that would pick a sidebar item up doesn't while a finger is down: the list scrolls instead. A hold's pick-up
  /// does.
  static var blocksPickUp: Bool { sequence.down > 0 && !holdCarrying }

  // MARK: Hold

  /// The window and point of a hold the recognizer began (0.5 s still), while it has the touch.
  private static var hold: (window: NSWindow, hold: FingerHold)?
  /// The hold's own events go out: the emulation's are dropped until the last of them is sent.
  private static var holdFeeding = false
  /// Until then (the lift's window after a hold ended), the emulation's left-button events are dropped too: a release it
  /// sends after the hold's own must not land on the menu the hold opened.
  private static var holdQuietUntil: TimeInterval = 0
  /// A hold carries the item: its pick-up isn't blocked.
  private static var holdCarrying = false
  /// The emulation pressed the view under the finger (its mouse-down came).
  private static var sawFingerMouseDown = false

  // MARK: With no emulation

  // AppKit may send no emulated mouse for a touch a gesture recognizer received, and this one, on the window's content,
  // receives every finger. Then the finger's own touches stand in for the emulation, without ever leaving a press down
  // while the finger is: an AppKit control's press runs its own loop until a release, and the finger's lift can't reach
  // the recognizer inside it.
  // - A tap (still, one finger, no hold or edge swipe) clicks at its lift: press and release together, where it landed
  //   (moved to a small target within reach), when no emulated press came by `tapWait` after the lift.
  // - On a resize edge (`SidebarDivider`, `SplitHandle`: Dew's own views, no loop), a press `feedWait` after the finger
  //   landed, a drag per move and the release at the lift, so the edge drags.
  // - Anything else that moved (a list's scroll) clicks nothing.
  // Nothing is posted while the emulation comes, nor on a page, whose own recognizer has its touches.

  /// How long after a finger lands on a resize edge the emulation's press may take before the finger's own goes out.
  static let feedWait: TimeInterval = 0.08
  /// How long after a tap's lift the emulation's press may still come before the tap clicks for itself.
  static let tapWait: TimeInterval = 0.1
  /// A resize edge's press waiting for `feedWait`.
  private static var feedTimer: DispatchWorkItem?
  /// The resize edge being fed: its window, the press's move onto it, and where its last event went (in the window).
  private static var fed: (window: NSWindow, offset: CGVector, last: NSPoint)?
  /// A tap waiting `tapWait` for the emulation, and its click.
  private static var pendingTap: (work: DispatchWorkItem, click: @MainActor () -> Void)?
  /// Until then, the emulation's left-button events are dropped: the finger's own already stood in for them.
  private static var fedQuietUntil: TimeInterval = 0
  /// Sequences the finger's own events stood in for, taps and edge drags (tests).
  private(set) static var fedSequences = 0

  /// The first finger is down at `windowPoint`: on a resize edge, with no emulated press by `feedWait`, its own goes out.
  fileprivate static func feedEdgeIfNoEmulation(at windowPoint: NSPoint, in window: NSWindow) {
    guard !isPage(at: windowPoint, in: window), let snapped = targetAndOffset(at: windowPoint, in: window),
          snapped.target is SidebarDivider || snapped.target is SplitHandle else { return }
    nonisolated(unsafe) let window = window
    let work = DispatchWorkItem {
      MainActor.assumeIsolated {
        feedTimer = nil
        guard sequence.down > 0, fed == nil, !sawFingerMouseDown, hold == nil, window.isVisible else { return }
        let at = shifted(windowPoint, by: snapped.offset)
        fed = (window, snapped.offset, at)
        fedSequences += 1
        order.note("fed")
        post(.leftMouseDown, at: at, in: window)
      }
    }
    feedTimer = work
    DispatchQueue.main.asyncAfter(deadline: .now() + feedWait, execute: work)
  }

  /// A fed edge's finger moved: its drag, unless a hold has the touch (its own events go out then).
  fileprivate static func fedMoved(to windowPoint: NSPoint) {
    guard let current = fed, hold == nil else { return }
    let at = shifted(windowPoint, by: current.offset)
    fed?.last = at
    post(.leftMouseDragged, at: at, in: current.window)
  }

  /// A fed edge's last finger lifted, at `windowPoint` (nil: unknown, a missed lift): its release, there or where its last
  /// event went (an edge reads where it's let go as its new place, so never off every view), unless a hold's end
  /// already let the press go (`release` false). Returns whether the sequence was fed.
  @discardableResult
  fileprivate static func fedEnded(at windowPoint: NSPoint?, release: Bool = true) -> Bool {
    feedTimer?.cancel()
    feedTimer = nil
    guard let current = fed else { return false }
    fed = nil
    fedQuietUntil = now + FingerSequence.liftWindow
    if release { post(.leftMouseUp, at: windowPoint.map { shifted($0, by: current.offset) } ?? current.last, in: current.window, pressure: 0) }
    return true
  }

  /// A tap lifted at `windowPoint`: with no emulated press by `tapWait`, its own click, press and release together.
  fileprivate static func tapLifted(at windowPoint: NSPoint, in window: NSWindow) {
    guard !sawFingerMouseDown, !isPage(at: windowPoint, in: window) else { return }
    let offset = targetAndOffset(at: windowPoint, in: window)?.offset ?? .zero
    nonisolated(unsafe) let window = window
    let click: @MainActor () -> Void = {
      pendingTap = nil
      guard !sawFingerMouseDown, window.isVisible else { return }
      fedSequences += 1
      fedQuietUntil = now + FingerSequence.liftWindow
      order.note("tap")
      if offset != .zero { order.snapped = true }
      let at = shifted(windowPoint, by: offset)
      post(.leftMouseDown, at: at, in: window)
      post(.leftMouseUp, at: at, in: window, pressure: 0)
    }
    let work = DispatchWorkItem { MainActor.assumeIsolated { click() } }
    pendingTap = (work, click)
    DispatchQueue.main.asyncAfter(deadline: .now() + tapWait, execute: work)
  }

  /// A finger landed with a tap still waiting for the emulation: that tap clicks now, before this sequence starts.
  private static func sendPendingTap() {
    guard let pending = pendingTap else { return }
    pending.work.cancel()
    pending.click()
  }

  private static func shifted(_ p: NSPoint, by offset: CGVector) -> NSPoint { NSPoint(x: p.x + offset.dx, y: p.y + offset.dy) }

  /// The emulation's press came, or the finger's own stood in for it.
  private static var pressedByFinger: Bool { sawFingerMouseDown || fed != nil }

  /// A resize edge holds the finger's own press: a hold doesn't start then, since its end would let that press go off
  /// every view, which the edge would read as its new place.
  static var feedingEdge: Bool { fed != nil }

  /// Whether `windowPoint` is on a page, whose touches its own recognizer takes.
  private static func isPage(at windowPoint: NSPoint, in window: NSWindow) -> Bool {
    var view = hit(windowPoint, in: window)
    while let v = view {
      let name = NSStringFromClass(type(of: v))
      if name.contains("DewHostView") || name.contains("WKWebView") { return true }
      view = v.superview
    }
    return false
  }

  fileprivate static func holdBegan(at windowPoint: NSPoint, in window: NSWindow) {
    hold = (window, FingerHold(at: windowPoint))
    holdFeeding = true
    order.hold = "held"
  }

  fileprivate static func holdMoved(to windowPoint: NSPoint) {
    guard var current = hold else { return }
    let step = current.hold.moved(to: windowPoint)
    hold = current
    switch step {
    case .pickUp(let p):
      holdCarrying = true
      order.hold = "carried"
      if !pressedByFinger { post(.leftMouseDown, at: current.hold.start, in: current.window) }
      post(.leftMouseDragged, at: p, in: current.window)
    case .carry(let p):
      post(.leftMouseDragged, at: p, in: current.window)
    default:
      break
    }
  }

  fileprivate static func holdEnded(canceled: Bool) {
    guard let current = hold else { return }
    hold = nil
    holdQuietUntil = now + FingerSequence.liftWindow
    let window = current.window
    switch canceled ? current.hold.canceled() : current.hold.ended() {
    case .drop(let p):
      post(.leftMouseUp, at: p, in: window, pressure: 0)
    case .menu(let p):
      order.hold = "menu"
      // The press the emulation made lets go off the view (no click), then a right-click at the finger: the view's own
      // menu, as the mouse's right-click opens it.
      if pressedByFinger { post(.leftMouseUp, at: Self.away, in: window, pressure: 0) }
      post(.rightMouseDown, at: p, in: window)
      post(.rightMouseUp, at: p, in: window, pressure: 0)
    default:
      if pressedByFinger { post(.leftMouseUp, at: Self.away, in: window, pressure: 0) } else { holdFeeding = false }
    }
  }

  private static func endHold() {
    hold = nil
    holdQuietUntil = 0
    holdFeeding = false
    holdCarrying = false
  }

  /// Whether a hold may start at `windowPoint`: not on a page (its own touch handling has it), a text field, or a view
  /// with a hold of its own.
  static func canHold(at windowPoint: NSPoint, in window: NSWindow) -> Bool {
    let first = hit(windowPoint, in: window)
    var view = first
    guard view != nil else { return false }
    while let v = view {
      // An AppKit control's press runs its own loop until a release, which a held finger's lift can't reach. A table
      // holds its rows, whose own views take the press, so it counts only when the press lands on it.
      if v is NSControl, v === first || !(v is NSTableView) { return false }
      if v is OwnsTouchHold || v is NSText || v is NSScroller { return false }
      let name = NSStringFromClass(type(of: v))
      if name.contains("DewHostView") || name.contains("WKWebView") { return false }
      view = v.superview
    }
    return true
  }

  // MARK: Edge

  /// A finger down at `windowPoint`: the swipe from the hidden sidebar's edge, or the hidden top bar's, it may be.
  fileprivate static func edgeSwipe(at windowPoint: NSPoint, in window: NSWindow) -> (EdgeSwipe, Edge)? {
    guard let app = (window.windowController as? MainWindowController)?.app, let content = window.contentView else { return nil }
    let layout = app.layout
    let size = content.bounds.size
    let yFromTop = size.height - windowPoint.y
    if layout.leftPanelFloatingEnabled, !layout.showLeftPanel, layout.sidebarPlacement != .top, layout.sidebarPlacement != .bottom {
      let inward = layout.sidebarOnRight ? size.width - windowPoint.x : windowPoint.x
      if let swipe = EdgeSwipe(inward: inward, across: yFromTop) { return (swipe, .sidebar) }
    }
    if layout.topBarFloating, !layout.showTopBar, let swipe = EdgeSwipe(inward: yFromTop, across: windowPoint.x) {
      return (swipe, .topBar)
    }
    return nil
  }

  enum Edge { case sidebar, topBar }

  fileprivate static func edgeMeasures(_ edge: Edge, at windowPoint: NSPoint, in window: NSWindow) -> (inward: CGFloat, across: CGFloat) {
    let size = window.contentView?.bounds.size ?? window.frame.size
    let yFromTop = size.height - windowPoint.y
    switch edge {
    case .sidebar:
      let onRight = (window.windowController as? MainWindowController)?.app.layout.sidebarOnRight == true
      return (onRight ? size.width - windowPoint.x : windowPoint.x, yFromTop)
    case .topBar:
      return (yFromTop, windowPoint.x)
    }
  }

  fileprivate static func edgeRevealed(_ edge: Edge, in window: NSWindow) {
    guard let app = (window.windowController as? MainWindowController)?.app else { return }
    order.edge = edge == .sidebar ? "sidebar" : "topBar"
    switch edge {
    case .sidebar: app.edgeReveal?.revealFromTouch()
    case .topBar: app.edgeReveal?.revealTopBarFromTouch()
    }
  }

  // MARK: Small targets

  /// Offsets around a press where small targets are looked for: up to the resize edges' reach.
  private static let probes: [CGVector] = {
    let steps: [CGFloat] = [-12, -6, -3, 0, 3, 6, 12]
    var out: [CGVector] = []
    for dx in steps { for dy in steps where hypot(dx, dy) <= FingerReach.edgeReach { out.append(CGVector(dx: dx, dy: dy)) } }
    return out
  }()
  /// How far the press was moved, for its drags and release.
  private static var snapOffset: CGVector?

  /// A finger's press on nothing that's a small target, near one: the same press at that target's middle.
  private static func snap(_ event: NSEvent) -> NSEvent? {
    guard let window = event.window, let snapped = targetAndOffset(at: event.locationInWindow, in: window),
          snapped.offset != .zero else { return nil }
    snapOffset = snapped.offset
    return moved(event, by: snapped.offset)
  }

  /// The small target a press at `p` reaches, and the move onto it: none when `p` is on one, else to the nearest within
  /// reach.
  private static func targetAndOffset(at p: NSPoint, in window: NSWindow) -> (target: NSView, offset: CGVector)? {
    if let on = target(from: hit(p, in: window)) { return (on, .zero) }
    var found: [NSView] = []
    for d in probes {
      guard let t = target(from: hit(NSPoint(x: p.x + d.dx, y: p.y + d.dy), in: window)),
            !found.contains(where: { $0 === t }) else { continue }
      found.append(t)
    }
    guard !found.isEmpty else { return nil }
    let frames = found.map { (frame: $0.convert($0.bounds, to: nil), reach: ($0 as? FingerTarget)?.fingerReach ?? FingerReach.reach) }
    guard let i = FingerReach.nearest(to: p, in: frames) else { return nil }
    let to = NSPoint(x: frames[i].frame.midX, y: frames[i].frame.midY)
    return (found[i], CGVector(dx: to.x - p.x, dy: to.y - p.y))
  }

  /// The first small target from `view` up, shown.
  private static func target(from view: NSView?) -> NSView? {
    var v = view
    while let at = v {
      if at is FingerTarget { return at.alphaValue > 0.01 ? at : nil }
      v = at.superview
    }
    return nil
  }

  private static func moved(_ event: NSEvent, by offset: CGVector) -> NSEvent? {
    let p = event.locationInWindow
    return NSEvent.mouseEvent(with: event.type, location: NSPoint(x: p.x + offset.dx, y: p.y + offset.dy), modifierFlags: event.modifierFlags,
                              timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
                              clickCount: event.clickCount, pressure: event.pressure)
  }

  // MARK: Helpers

  private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

  /// The front-most view at `windowPoint`.
  static func hit(_ windowPoint: NSPoint, in window: NSWindow) -> NSView? {
    guard let content = window.contentView else { return nil }
    let root = content.superview ?? content
    return root.hitTest(root.superview?.convert(windowPoint, from: nil) ?? windowPoint)
  }

  /// The times the hold's own events carry, each its own: how they're told from the emulation's once posted (an
  /// event's number isn't kept through the queue, and its time only to within a microsecond). The last 32.
  private static var ownTimes: [TimeInterval] = []
  /// Off every view: a press let go here clicks nothing.
  private static let away = NSPoint(x: -20_000, y: -20_000)

  private static func isOwn(_ event: NSEvent) -> Bool { ownTimes.contains { abs($0 - event.timestamp) < 0.000_001 } }

  /// The current sequence's own events, posted and then sent (tests).
  private(set) static var ownTrace: [String] = []

  private static func post(_ type: NSEvent.EventType, at windowPoint: NSPoint, in window: NSWindow, pressure: Float = 1) {
    ownTrace.append("post:" + short(type))
    var time = now
    if let last = ownTimes.last, time < last + 0.000_003 { time = last + 0.000_003 }
    ownTimes = ownTimes.suffix(31) + [time]
    guard let event = NSEvent.mouseEvent(with: type, location: windowPoint, modifierFlags: [], timestamp: time,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: WindowInput.nextEventNumber(),
                                         clickCount: 1, pressure: pressure) else { return }
    NSApp.postEvent(event, atStart: false)
  }

  private static func short(_ type: NSEvent.EventType) -> String {
    switch type {
    case .mouseMoved: "move"
    case .leftMouseDown: "down"
    case .leftMouseDragged: "drag"
    case .leftMouseUp: "up"
    case .rightMouseDown: "rightDown"
    case .rightMouseUp: "rightUp"
    default: "\(type.rawValue)"
    }
  }

  // MARK: The order log

  /// One line per finger sequence (`.keptOnTestBuilds`: in a test build's report log, else
  /// `log stream --level debug --predicate 'category == "touch"'`): in what order AppKit sent the touches and the mouse
  /// events it emulated for them, in ms from the first touch, and what the sequence did (a hold, an edge swipe, a
  /// snapped press). Fixed event names, counts and times only: no places, nothing of a page.
  private static var order = Order()

  @MainActor
  private struct Order {
    private var start: TimeInterval?
    private var steps: [String] = []
    var hold = "none"
    var edge = "none"
    var snapped = false
    private var generation = 0

    mutating func begin() {
      start = TouchChrome.now
      steps = []
      hold = "none"
      edge = "none"
      snapped = false
      generation += 1
    }

    mutating func note(_ step: String) {
      guard let start, steps.count < 48 else { return }
      steps.append("\(step)@\(Int((TouchChrome.now - start) * 1000))")
    }

    /// The line goes out once the lift's window has passed (the emulation's release and moves after the lift).
    mutating func endSoon() {
      let at = generation
      DispatchQueue.main.asyncAfter(deadline: .now() + FingerSequence.liftWindow + 0.05) {
        MainActor.assumeIsolated { TouchChrome.order.flush(at) }
      }
    }

    mutating func flush(_ at: Int) {
      guard at == generation, start != nil else { return }
      let line = "touch order: \(steps.joined(separator: " ")) | hold=\(hold) edge=\(edge) snapped=\(snapped)"
      TouchChrome.log.log(level: .keptOnTestBuilds, "\(line, privacy: .public)")
      TouchChrome.lastOrder = line
      start = nil
    }
  }

  /// The last sequence's line (tests read it).
  private(set) static var lastOrder: String?
  static let log = Logger(subsystem: "com.dewbrowser.macos", category: "touch")
}

/// One per browser window and mini-window, on its content view: sees every direct touch on Dew's own views (and over
/// a page, which its own recognizer has), never taking a tap or a drag from AppKit's mouse emulation or from another
/// recognizer (a list's touch scrolling, a page's). It begins only for a hold: one finger still for 0.5 s on Dew's own
/// view.
@MainActor
final class TouchChromeRecognizer: NSGestureRecognizer, NSGestureRecognizerDelegate {
  static let holdSeconds: TimeInterval = 0.5

  private var contacts: [Int: NSPoint] = [:]
  private var start: NSPoint?
  /// Whether the sequence is still a tap: one finger, under the pick-up distance, no edge swipe revealed.
  private var stillTap = false
  private var holdTimer: DispatchWorkItem?
  private var holding = false
  private var edge: (swipe: EdgeSwipe, edge: TouchChrome.Edge)?
  /// It moved itself to failed, ended or canceled: the reset that follows ends its fingers' sequence. A reset without
  /// one (a mouse event's sequence starting under it: the emulation's press) keeps the fingers still down.
  private var finished = false
  /// Resets that kept fingers down (tests).
  private(set) var keptResets = 0
  /// What the last hold timer did (tests): armed, refused, canceled, fired, or why it didn't begin.
  private(set) var holdTrace: [String] = []

  init() {
    super.init(target: nil, action: nil)
    // Direct touches only (a trackpad's are the mouse's); a mouse event changes nothing here.
    allowedTouchTypes = .direct
    delaysPrimaryMouseButtonEvents = false
    delaysSecondaryMouseButtonEvents = false
    delaysOtherMouseButtonEvents = false
    delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Fingers down now (tests).
  var activeContacts: Int { contacts.count }

  private func key(_ touch: NSTouch) -> Int { (touch.identity as? NSObject)?.hash ?? ObjectIdentifier(touch).hashValue }

  override func touchesBegan(with event: NSEvent) {
    guard let window = view?.window else { return }
    for touch in event.touches(matching: .began, in: view) where touch.type == .direct {
      let p = touch.location(in: nil)
      let first = contacts.isEmpty
      contacts[key(touch)] = p
      TouchChrome.fingerBegan(at: p, in: window, first: first)
      if first {
        start = p
        stillTap = true
        edge = TouchChrome.edgeSwipe(at: p, in: window).map { ($0.0, $0.1) }
        armHold(at: p, in: window)
        // (An edge swipe is the recognizer's own: no press for it. A tap there still clicks at its lift.)
        if edge == nil { TouchChrome.feedEdgeIfNoEmulation(at: p, in: window) }
      } else {
        // Two fingers: no hold, no tap.
        cancelHoldTimer()
        stillTap = false
      }
    }
  }

  override func touchesMoved(with event: NSEvent) {
    guard let window = view?.window else { return }
    for touch in event.touches(matching: .moved, in: view) where touch.type == .direct {
      let k = key(touch)
      guard contacts[k] != nil else { continue }
      let p = touch.location(in: nil)
      contacts[k] = p
      TouchChrome.fingerMoved()
      guard contacts.count == 1 else { continue }
      if holding {
        TouchChrome.holdMoved(to: p)
        if state == .began { state = .changed }
        continue
      }
      TouchChrome.fedMoved(to: p)
      if let start, hypot(p.x - start.x, p.y - start.y) >= FingerHold.pickUpDistance {
        cancelHoldTimer()
        stillTap = false
      }
      if var current = edge {
        let m = TouchChrome.edgeMeasures(current.edge, at: p, in: window)
        let result = current.swipe.moved(inward: m.inward, across: m.across)
        edge = result == .tracking ? current : nil
        if result == .reveal {
          stillTap = false
          TouchChrome.edgeRevealed(current.edge, in: window)
        }
      }
    }
  }

  override func touchesEnded(with event: NSEvent) { end(event, matching: .ended, canceled: false) }
  override func touchesCancelled(with event: NSEvent) { end(event, matching: .cancelled, canceled: true) }

  private func end(_ event: NSEvent, matching phase: NSTouch.Phase, canceled: Bool) {
    // No window to go by (it closed, or the content left it mid-touch): the finger still lifts, or it'd stay down.
    let window = view?.window
    var last: NSPoint?
    for touch in event.touches(matching: phase, in: view) where touch.type == .direct {
      guard contacts.removeValue(forKey: key(touch)) != nil else { continue }
      last = touch.location(in: nil)
      TouchChrome.fingerEnded(at: touch.location(in: nil), in: window, canceled: canceled)
    }
    guard contacts.isEmpty else { return }
    cancelHoldTimer()
    edge = nil
    let tap = !holding && !canceled && stillTap
    stillTap = false
    if holding {
      holding = false
      TouchChrome.holdEnded(canceled: canceled)
      TouchChrome.fedEnded(at: last, release: false)
      finished = true
      state = canceled ? .cancelled : .ended
    } else if TouchChrome.fedEnded(at: last) {
      if state == .possible {
        finished = true
        state = .failed
      }
    } else if tap, let start, let window {
      // The tap's own click, if the emulation sends none.
      TouchChrome.tapLifted(at: start, in: window)
      if state == .possible {
        finished = true
        state = .failed
      }
    } else if state == .possible {
      finished = true
      state = .failed
    }
  }

  /// Its fingers' lifts were missed (`TouchChrome.forgetFingers`): it starts over without them.
  func forgetFingers() {
    contacts = [:]
    start = nil
    stillTap = false
    holding = false
    edge = nil
    cancelHoldTimer()
    // Done with this sequence, so AppKit resets it and the next touch can hold again.
    finished = true
    if state == .possible { state = .failed } else if state == .began || state == .changed { state = .cancelled }
  }

  override func reset() {
    super.reset()
    if !finished, !contacts.isEmpty, !holding {
      keptResets += 1
      return
    }
    finished = false
    if !contacts.isEmpty, holding { TouchChrome.holdEnded(canceled: true) }
    if !contacts.isEmpty { TouchChrome.fingersReset() }
    contacts = [:]
    start = nil
    stillTap = false
    holding = false
    edge = nil
    cancelHoldTimer()
  }

  private func armHold(at p: NSPoint, in window: NSWindow) {
    cancelHoldTimer()
    holdTrace = []
    guard TouchChrome.canHold(at: p, in: window) else { holdTrace.append("refused"); return }
    holdTrace.append("armed")
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated { self?.holdTimerFired() }
    }
    holdTimer = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdSeconds, execute: work)
  }

  private func cancelHoldTimer() {
    if holdTimer != nil { holdTrace.append("canceled") }
    holdTimer?.cancel()
    holdTimer = nil
  }

  private func holdTimerFired() {
    holdTimer = nil
    guard contacts.count == 1, let start, let window = view?.window, state == .possible, !TouchChrome.feedingEdge else {
      holdTrace.append("fired, not begun: fingers=\(contacts.count) start=\(start != nil) state=\(state.rawValue) edge=\(TouchChrome.feedingEdge)")
      return
    }
    holdTrace.append("fired")
    holding = true
    edge = nil
    TouchChrome.holdBegan(at: start, in: window)
    state = .began
  }

  // Only touches are this recognizer's: a finger's emulated mouse events are routed by `TouchChrome.route`, and a mouse's
  // or a trackpad's (its gestures: magnify, rotate, swipe, pressure, scroll) go on as before, never offered to it.
  func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
    switch event.type {
    case .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp,
         .otherMouseDown, .otherMouseDragged, .otherMouseUp, .mouseMoved, .mouseEntered, .mouseExited,
         .scrollWheel, .magnify, .rotate, .swipe, .smartMagnify, .pressure, .beginGesture, .endGesture,
         .tabletPoint, .tabletProximity, .quickLook:
      return false
    default:
      // A touch, under whatever type the system gives it.
      return true
    }
  }

  // A finger's tap and drag stay AppKit's (the emulation, a list's scrolling, a page's own recognizer) until a hold.
  func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool {
    !holding
  }
}

// The small targets a finger's press reaches from beside them: a page row's actions (25 × 24), the shared ✕
// (`DewCloseButton`, 24 × 24), and the two resize edges (8 pt across), which take a finger 12 pt to each side.
extension TabActionButton: FingerTarget {}
extension DewCloseButton: FingerTarget {}
extension SplitHandle: FingerTarget {
  var fingerReach: CGFloat { FingerReach.edgeReach }
}
extension SidebarDivider: FingerTarget {
  var fingerReach: CGFloat { FingerReach.edgeReach }
}
/// Back and Forward hold for their history menu.
extension TopBarHistoryButtonNSView: OwnsTouchHold {}
