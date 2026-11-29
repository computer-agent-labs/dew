#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import ObjectiveC

/// Background mode's pointer (`--e2e-background`), so tests that hover and scroll run without taking the Mac's screen.
///
/// The app is inactive there and its windows are on another desktop, so for posted mouse events (`E2EInput`):
/// - the system's pointer is the user's, somewhere on their own desktop: code asking where the pointer is (the sidebar's
///   row hover, a button hovered as it appears) got the user's cursor, and "the window under the pointer" one of the
///   user's windows;
/// - AppKit sends no tracking-area events (entered / exited / moved) for them, so nothing hovers (`.onHover`, tooltips,
///   the sidebar's pointer tracker);
/// - every window reports itself occluded, and hover code ignores occluded windows.
///
/// In background mode those are answered for the pointer the test moves: where its last posted mouse event was, the
/// frontmost of this app's windows there, tracking-area events from its moves (`track`), and the app's visible windows
/// not occluded to the app's own code (the test desktop stands for the desktop in front; Chromium still gets the real
/// answer, `calledFromChromium`). Product code runs unchanged: it gets the same calls and events
/// a person's pointer would give it. Before a test posts a mouse event the pointer is nowhere (off every screen). Real
/// runs are untouched.
///
/// The Mac-wide modifier keys and mouse buttons (`NSEvent.modifierFlags`, `NSEvent.pressedMouseButtons`) are the
/// test's too: what its posted events that pass through `track` hold down (`flagsChanged` for the modifiers, mouse downs
/// without their ups yet for the buttons; `WindowInput.dispatch`, `SyntheticInput.mouse`, `DragController.postDrag`).
/// Events posted around it (`SyntheticInput.key`, `UIScenarios.postKey`, `dew press` to a window that isn't key, raw
/// `sendEvent` clicks) don't change them. The real ones are the person's, or a foreground run's beside it: its held ⌘
/// turned a background test's link click into a ⌘-click, and its drag's held button looked like the background test's
/// own. Limits: the tracking-area events go straight to the areas' owners (no local
/// monitor sees them, `NSApp.currentEvent` isn't them), carry no `userData`, and `.assumeInside` isn't honoured.
@MainActor
enum E2EVirtualPointer {
  /// Screen point (AppKit coordinates, y up).
  nonisolated(unsafe) static var location = NSPoint(x: -100_000, y: -100_000)

  private static var isInstalled = false

  static func install() {
    guard TestLaunch.isBackground, !isInstalled else { return }
    isInstalled = true
    exchange(NSWindow.self, #selector(getter: NSWindow.mouseLocationOutsideOfEventStream),
             #selector(getter: NSWindow.e2ePointer_mouseLocationOutsideOfEventStream), classMethod: false)
    exchange(NSEvent.self, #selector(getter: NSEvent.mouseLocation), #selector(getter: NSEvent.e2ePointer_mouseLocation), classMethod: true)
    exchange(NSWindow.self, #selector(NSWindow.windowNumber(at:belowWindowWithWindowNumber:)),
             #selector(NSWindow.e2ePointer_windowNumber(at:belowWindowWithWindowNumber:)), classMethod: true)
    exchange(NSWindow.self, #selector(getter: NSWindow.occlusionState), #selector(getter: NSWindow.e2ePointer_occlusionState),
             classMethod: false)
    // By name: NSEvent has `modifierFlags` as an instance property too (the event's own, left alone).
    exchange(NSEvent.self, NSSelectorFromString("modifierFlags"), #selector(getter: NSEvent.e2ePointer_modifierFlags), classMethod: true)
    exchange(NSEvent.self, #selector(getter: NSEvent.pressedMouseButtons), #selector(getter: NSEvent.e2ePointer_pressedMouseButtons),
             classMethod: true)
  }

  // MARK: Held keys and buttons

  /// The modifier keys the test's posted `flagsChanged` events hold (the four: ⌘ ⇧ ⌥ ⌃).
  nonisolated(unsafe) static var modifiers: NSEvent.ModifierFlags = []
  /// The mouse buttons its posted mouse downs hold, as `NSEvent.pressedMouseButtons` counts them (bit n: button n).
  nonisolated(unsafe) static var buttons = 0
  /// The window the last of them went down in (where `releaseButtons` lets go).
  private static var buttonsWindow = 0

  private static func hold(_ event: NSEvent) {
    if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) { buttonsWindow = event.windowNumber }
    switch event.type {
    case .flagsChanged: modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
    case .leftMouseDown: buttons |= 1
    case .leftMouseUp: buttons &= ~1
    case .rightMouseDown: buttons |= 1 << 1
    case .rightMouseUp: buttons &= ~(1 << 1)
    case .otherMouseDown: buttons |= 1 << min(event.buttonNumber, 31)
    case .otherMouseUp: buttons &= ~(1 << min(event.buttonNumber, 31))
    default: break
    }
  }

  /// After a test: buttons its posted downs left held (a test that failed mid-click or mid-drag, or posted its own down
  /// with no up), let go with a mouse-up at the pointer in the window they went down in (`WindowInput.dispatch`, as
  /// `E2EDragGesture` lets go), so the app isn't left mid-drag and the next test doesn't start with them. Returns the ones
  /// that were held, and whether ups could be posted (no: their window is gone; the state is cleared all the same).
  @discardableResult
  static func releaseButtons() -> (held: Int, posted: Bool) {
    let held = buttons
    guard held != 0 else { return (0, true) }
    defer { buttons = 0 }
    guard let window = NSApp.window(withWindowNumber: buttonsWindow) else { return (held, false) }
    let point = window.convertPoint(fromScreen: location)
    let ups: [(Int, NSEvent.EventType)] = [(1, .leftMouseUp), (1 << 1, .rightMouseUp)]
      + (2..<32).map { (1 << $0, NSEvent.EventType.otherMouseUp) }
    for (bit, type) in ups where held & bit != 0 {
      guard let up = WindowInput.mouseEvent(type, at: point, in: window, pressure: 0) else { continue }
      guard type == .otherMouseUp, let cg = up.cgEvent else { WindowInput.dispatch(up); continue }
      // Its button number on the Quartz event, as `WindowInput.click(.middle)` does (an AppKit up says 0).
      cg.setIntegerValueField(.mouseEventButtonNumber, value: Int64(bit.trailingZeroBitCount))
      if let other = NSEvent(cgEvent: cg) { WindowInput.dispatch(other) }
    }
    return (held, true)
  }

  // MARK: Moves

  /// A mouse event the test is about to post: the pointer goes to its location, and the tracking areas there get what
  /// AppKit sends for a real pointer's move.
  static func track(_ event: NSEvent) {
    guard TestLaunch.isBackground else { return }
    hold(event)
    guard pointerTypes.contains(event.type),
          let window = NSApp.window(withWindowNumber: event.windowNumber) else { return }
    location = window.convertPoint(toScreen: event.locationInWindow)
    updateTrackingAreas(for: event)
  }

  private static let pointerTypes: Set<NSEvent.EventType> = [
    .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
    .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel,
  ]
  private static let dragTypes: Set<NSEvent.EventType> = [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged]

  /// Tracking areas entered and not exited yet. Held, so no new area can get one's address (and be taken for it) while
  /// it's here; one its view has dropped meanwhile gets no exit, as with AppKit.
  private static var inside: [ObjectIdentifier: (area: NSTrackingArea, view: Weak)] = [:]
  private final class Weak {
    weak var view: NSView?
    init(_ view: NSView) { self.view = view }
  }

  /// `area` is still one of its view's, in a window (an owner removes its areas before it goes, so the owner is alive).
  private static func window(of area: NSTrackingArea, on view: NSView?) -> NSWindow? {
    guard let view, let window = view.window, view.trackingAreas.contains(where: { $0 === area }) else { return nil }
    return window
  }

  /// Like AppKit's tracking (NSTrackingArea.h): areas are geometric (any view of the window under the pointer, whatever
  /// is drawn over it), `.inVisibleRect` areas follow their view's visible part, hidden views' areas are off. The app
  /// counts as in front: `.activeInActiveApp` areas take part, `.activeInKeyWindow` ones in the window that would be
  /// key, `.activeWhenFirstResponder` ones while their view is first responder. While a button is held an area is
  /// entered only with `.enabledDuringMouseDrag` (the others on the mouse-up, or the next move), an entered area is
  /// exited whatever the button, and no area gets moves.
  private static func updateTrackingAreas(for event: NSEvent) {
    let dragging = dragTypes.contains(event.type)
    let windowNumber = windowNumber(at: location, below: 0)
    var now: [ObjectIdentifier: (NSTrackingArea, NSView)] = [:]
    if let window = NSApp.window(withWindowNumber: windowNumber), let root = window.contentView?.superview ?? window.contentView {
      let point = window.convertPoint(fromScreen: location)
      if E2EMotionFrames.isTwin { installMissingAreas(root) }
      collect(root, at: point, in: window, key: wouldBeKeyWindow(), into: &now)
    }
    // Exits first, then entries, then moves (AppKit's order for a move from one area to another).
    for (id, entry) in inside where now[id] == nil {
      inside[id] = nil
      if let window = window(of: entry.area, on: entry.view.view) {
        send(#selector(NSResponder.mouseExited(with:)), .mouseExited, entry.area, in: window, event: event)
        continue
      }
      // An AppKit-app view replaced the area while the pointer was in it (`updateTrackingAreas` making a new one): the
      // replacement takes the hover over, so it carries on inside, or gets the exit the dropped one can't. Without this
      // such a view never heard the pointer leave (a pill, a fanned toast stack, a lit row stayed). Not in today's app
      // (`isAppKitAppView`).
      guard let view = entry.view.view, isAppKitAppView(view), let window = view.window,
            let successor = successor(of: entry.area, on: view) else { continue }
      let key = ObjectIdentifier(successor)
      if now[key] != nil {
        inside[key] = (successor, Weak(view))
      } else {
        send(#selector(NSResponder.mouseExited(with:)), .mouseExited, successor, in: window, event: event)
      }
    }
    for (id, (area, view)) in now where inside[id] == nil {
      if dragging && !area.options.contains(.enabledDuringMouseDrag) { continue }
      inside[id] = (area, Weak(view))
      guard let window = view.window else { continue }
      send(#selector(NSResponder.mouseEntered(with:)), .mouseEntered, area, in: window, event: event)
    }
    guard event.type == .mouseMoved else { return }
    for (id, (area, view)) in now where area.options.contains(.mouseMoved) && inside[id] != nil {
      guard let window = view.window else { continue }
      send(#selector(NSResponder.mouseMoved(with:)), .mouseMoved, area, in: window, event: event)
    }
  }

  /// For a failing background test: where the pointer is, the window under it, the one that would be key, the app's
  /// windows front to back, and the tracking areas it's inside (by their owners' classes; never a title).
  static func describe() -> String {
    func name(_ w: NSWindow?) -> String {
      guard let w else { return "none" }
      return "#\(w.windowNumber) \(Swift.type(of: w)) \(Int(w.frame.minX)),\(Int(w.frame.minY)) \(Int(w.frame.width))x\(Int(w.frame.height))"
    }
    let under = NSApp.window(withWindowNumber: windowNumber(at: location, below: 0))
    let windows = (NSWindow.windowNumbers(options: [.allSpaces]) ?? []).compactMap { NSApp.window(withWindowNumber: $0.intValue) }
      .filter(\.isVisible).prefix(8)
      .map { "\(name($0)) level \($0.level.rawValue)\($0.canBecomeKey ? " key-able" : "") alpha \($0.alphaValue)" }
    let areas = inside.values.compactMap { entry -> String? in
      guard let view = entry.view.view else { return nil }
      return "\(Swift.type(of: entry.area.owner ?? view)) in \(Swift.type(of: view))"
    }
    return "pointer \(Int(location.x)),\(Int(location.y)); under it \(name(under)); would be key \(name(wouldBeKeyWindow())); "
      + "windows [\(windows.joined(separator: "; "))]; inside \(areas.count) areas [\(areas.sorted().joined(separator: ", "))]"
  }

  /// The window that would be key with the app in front: its frontmost visible window that can be key.
  private static func wouldBeKeyWindow() -> NSWindow? {
    for number in NSWindow.windowNumbers(options: [.allSpaces]) ?? [] {
      if let w = NSApp.window(withWindowNumber: number.intValue), w.isVisible, w.canBecomeKey { return w }
    }
    return nil
  }

  /// The area that replaced `area` on its view: the one with the same owner, options and rect, else the view's only one
  /// with that owner and options. Nil when that's ambiguous (a SwiftUI host's many hover areas share owner and options),
  /// so a host that rebuilds its areas never has the hover handed to the wrong one.
  private static func successor(of area: NSTrackingArea, on view: NSView) -> NSTrackingArea? {
    let same = view.trackingAreas.filter {
      $0 !== area && ($0.owner as AnyObject?) === (area.owner as AnyObject?) && $0.options == area.options
    }
    return same.first(where: { $0.rect == area.rect }) ?? (same.count == 1 ? same[0] : nil)
  }

  /// AppKit's tracking pass for the views that have no area yet: it asks a view to `updateTrackingAreas()` when the view's
  /// visible part changes (shown, placed, laid out), and on a desktop that isn't the one in front that pass didn't reach
  /// views that came or showed after the window did (the AppKit app's sidebar divider, a menu's rows, the player card):
  /// they had no area and no posted move ever hovered them. Only the AppKit app's own views are asked, each once.
  private static func installMissingAreas(_ view: NSView) {
    guard !view.isHidden else { return }
    if view.trackingAreas.isEmpty, isAppKitAppView(view), !asked.contains(view) {
      asked.add(view)
      view.updateTrackingAreas()
    }
    for sub in view.subviews { installMissingAreas(sub) }
  }
  private static let asked = NSHashTable<NSView>.weakObjects()

  /// A view the two passes above touch: in the AppKit app only, one of its own classes, not the system's (AppKit's), the
  /// engine's, or SwiftUI's or built on it. Never in today's app: there, its hovers stopped (rows, popovers, the create menu never
  /// lit), its views wanting a new entry for each area they swap in. Each class is classified once (every view is asked on
  /// every posted move).
  private static func isAppKitAppView(_ view: NSView) -> Bool {
    guard E2EMotionFrames.isTwin else { return false }
    let id = ObjectIdentifier(type(of: view))
    if let known = appKitAppClasses[id] { return known }
    let bundle = Bundle(for: type(of: view)).bundlePath
    // Not AppKit's (the system's) nor the engine's (Chromium Embedded Framework's views, inside the app).
    var mine = !bundle.hasPrefix("/System/") && !bundle.contains("Chromium Embedded Framework")
    var cls: AnyClass? = type(of: view)
    while mine, let c = cls {
      if String(reflecting: c).hasPrefix("SwiftUI.") { mine = false }
      cls = class_getSuperclass(c)
    }
    appKitAppClasses[id] = mine
    return mine
  }
  private static var appKitAppClasses: [ObjectIdentifier: Bool] = [:]

  /// What of `view` shows, in its own coordinates: an `.inVisibleRect` area covers that. AppKit's `visibleRect` isn't kept
  /// within the bounds of a view that doesn't clip to them (`clipsToBounds`, off by default): under ancestors that don't
  /// clip either it's the whole window, and every such area would be under the pointer anywhere in it.
  private static func visibleBounds(_ view: NSView) -> NSRect { view.visibleRect.intersection(view.bounds) }

  private static func collect(_ view: NSView, at point: NSPoint, in window: NSWindow, key: NSWindow?,
                              into areas: inout [ObjectIdentifier: (NSTrackingArea, NSView)]) {
    guard !view.isHidden else { return }
    askForAreas(view, at: point)
    for area in view.trackingAreas where area.owner != nil {
      if area.options.contains(.activeWhenFirstResponder), window.firstResponder !== view { continue }
      if area.options.contains(.activeInKeyWindow), window !== key { continue }
      let rect = area.options.contains(.inVisibleRect) ? visibleBounds(view) : area.rect
      if view.convert(rect, to: nil).contains(point) { areas[ObjectIdentifier(area)] = (area, view) }
    }
    for sub in view.subviews { collect(sub, at: point, in: window, key: key, into: &areas) }
  }

  /// AppKit asks a view for its tracking areas (`updateTrackingAreas`) as a real pointer comes over its window; none comes
  /// in background mode, so a view that makes its areas only there (the AppKit app's row ✓ and lock, the icon picker's
  /// grid) had none, and nothing it shows on hover ever showed. Under the pointer, a view whose class makes its areas there
  /// and that has none of its own yet is asked, once per view: a view whose areas another object owns (SwiftUI's hosting
  /// views) isn't asked again on every move, which would remake its areas under the pointer.
  private static func askForAreas(_ view: NSView, at point: NSPoint) {
    guard !askedAtPointer.contains(view), !view.trackingAreas.contains(where: { $0.owner === view }), makesItsAreas(type(of: view)),
          view.convert(visibleBounds(view), to: nil).contains(point) else { return }
    askedAtPointer.add(view)
    view.updateTrackingAreas()
  }
  private static let askedAtPointer = NSHashTable<NSView>.weakObjects()

  /// Whether `cls` makes its tracking areas in its own `updateTrackingAreas` (an override of NSView's).
  private static func makesItsAreas(_ cls: AnyClass) -> Bool {
    let key = ObjectIdentifier(cls)
    if let known = overridesUpdate[key] { return known }
    let selector = #selector(NSView.updateTrackingAreas)
    let overrides = class_getMethodImplementation(cls, selector) != class_getMethodImplementation(NSView.self, selector)
    overridesUpdate[key] = overrides
    return overrides
  }
  private static var overridesUpdate: [ObjectIdentifier: Bool] = [:]

  private static func send(_ selector: Selector, _ type: NSEvent.EventType, _ area: NSTrackingArea, in window: NSWindow, event: NSEvent) {
    guard let owner = area.owner as? NSObject, owner.responds(to: selector) else { return }
    let point = window.convertPoint(fromScreen: location)
    let e: NSEvent?
    if type == .mouseMoved {
      e = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
    } else {
      // `trackingArea` of an event made with the area as its tracking number is that area.
      e = NSEvent.enterExitEvent(with: type, location: point, modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                 trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil)
    }
    if let e { owner.perform(selector, with: e) }
  }

  // MARK: Windows

  /// The frontmost of this app's windows a click at `point` would reach (what the window server answers for the
  /// desktop in front; the test desktop holds only this app's windows).
  nonisolated static func windowNumber(at point: NSPoint, below: Int) -> Int {
    MainActor.assumeIsolated {
      var numbers = NSWindow.windowNumbers(options: [.allSpaces]) ?? []
      if below > 0, let i = numbers.firstIndex(where: { $0.intValue == below }) { numbers = Array(numbers[(i + 1)...]) }
      for number in numbers {
        guard let w = NSApp.window(withWindowNumber: number.intValue), w.isVisible, w.alphaValue > 0,
              !(E2EHiddenDisplay.current?.ignoresVirtualMouseEvents(w) ?? w.ignoresMouseEvents),
              w.frame.contains(point) else { continue }
        return number.intValue
      }
      return 0
    }
  }

  /// Whether the caller is Chromium. It reads `occlusionState` too (`WebContentsViewCocoa`, its occlusion checker) and
  /// paces its pages by it: told they're on screen on a desktop that isn't, the page's top-colour captures came fewer
  /// (`ui/unified top bar timing: a header that keeps changing…` failed 19 of 40 against main's 5 of 36).
  nonisolated static func calledFromChromium() -> Bool {
    for address in Thread.callStackReturnAddresses.prefix(8) {
      var info = Dl_info()
      guard dladdr(UnsafeRawPointer(bitPattern: address.uintValue), &info) != 0, let name = info.dli_fname else { continue }
      if strstr(name, "Chromium Embedded Framework") != nil { return true }
    }
    return false
  }

  private static func exchange(_ cls: AnyClass, _ original: Selector, _ replacement: Selector, classMethod: Bool) {
    let get = classMethod ? class_getClassMethod : class_getInstanceMethod
    guard let a = get(cls, original), let b = get(cls, replacement) else { return }
    method_exchangeImplementations(a, b)
  }
}

// Each replacement is reached through the original selector, and reaches the original through its own. Nonisolated:
// they can be called off the main thread, where they leave the answer to the original (the app's windows are read on
// the main thread only).
extension NSWindow {
  @objc fileprivate nonisolated var e2ePointer_mouseLocationOutsideOfEventStream: NSPoint {
    guard Thread.isMainThread else { return e2ePointer_mouseLocationOutsideOfEventStream }
    return MainActor.assumeIsolated { convertPoint(fromScreen: E2EVirtualPointer.location) }
  }

  @objc fileprivate nonisolated class func e2ePointer_windowNumber(at point: NSPoint, belowWindowWithWindowNumber below: Int) -> Int {
    guard Thread.isMainThread else { return e2ePointer_windowNumber(at: point, belowWindowWithWindowNumber: below) }
    return E2EVirtualPointer.windowNumber(at: point, below: below)
  }

  @objc fileprivate nonisolated var e2ePointer_occlusionState: NSWindow.OcclusionState {
    let state = e2ePointer_occlusionState
    guard Thread.isMainThread, !E2EVirtualPointer.calledFromChromium() else { return state }
    return MainActor.assumeIsolated { isVisible && !isMiniaturized ? state.union(.visible) : state }
  }
}

extension NSEvent {
  @objc fileprivate nonisolated class var e2ePointer_mouseLocation: NSPoint { E2EVirtualPointer.location }
  @objc fileprivate nonisolated class var e2ePointer_modifierFlags: NSEvent.ModifierFlags { E2EVirtualPointer.modifiers }
  @objc fileprivate nonisolated class var e2ePointer_pressedMouseButtons: Int { E2EVirtualPointer.buttons }
}
