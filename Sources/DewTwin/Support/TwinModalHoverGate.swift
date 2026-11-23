import AppKit
import DewCore

/// Hover stops under a modal (9f504aedd, today's `RootHostingView` and `TopBarHistoryButtonNSView`): with Settings, Lazy
/// Search, ⌘K or a question up in a browser window, nothing under it lights, grows or shows the pointing hand, and one
/// lit as it opens goes out on the next move. AppKit sends a view's tracking areas their enters, exits and cursor
/// updates whatever is drawn over them, so in the twin every button under the modal's backdrop still hovered.
///
/// One gate for the whole window, not each view: a local monitor holds back the enters and cursor updates of views
/// under a modal (and their exits), and on a move it takes the hover off a view the pointer is still on once a modal
/// covers it, and gives it back once nothing does. What a modal shows (`TwinModalLayer`, the shell's
/// `TwinShellModalLayer`) and the toasts keep their own hover; so does the shown sidebar under a page's question where
/// clicks go through the backdrop's hole (`isUnderDewModal(at:)`), and a command modal covers that too. Follows
/// `AppState.isAnyModalShowing`, so toasts never stop it; mini-windows aren't touched (as today's).
///
/// Today's gate is the ROOT's (`RootHostingView`'s own tracking area): a sidebar row's `.onHover` runs in that row's own
/// hosting view (`RowHostingView`, one per table cell), which the gate never reaches, so those still light under
/// Settings (the New Page row under Settings' close button). Their twin views are `TwinHoversUnderModal` and keep
/// their hover. The page rows don't: today's list hands their hover out only where nothing covers them (`isFrontmost`).
@MainActor
enum TwinModalHoverGate {
  /// Areas whose owner got its enter and no exit yet, and areas whose enter was held back (the owner thinks the pointer
  /// is outside), by area.
  private static var entered: [ObjectIdentifier: (area: NSTrackingArea, view: NSView)] = [:]
  private static var held: [ObjectIdentifier: (area: NSTrackingArea, view: NSView)] = [:]
  private static var monitor: Any?

  /// Once, as the first browser window's root is made.
  static func install() {
    guard monitor == nil else { return }
    // Pointer action: none — plumbing: hover stops under a modal
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseEntered, .mouseExited, .mouseMoved, .cursorUpdate]) { event in
      let passes = MainActor.assumeIsolated { filter(event) != nil }
      return passes ? event : nil
    }
  }

  private static func filter(_ event: NSEvent) -> NSEvent? {
    switch event.type {
    case .mouseEntered:
      guard let area = event.trackingArea, let view = owner(of: area) else { return event }
      let key = ObjectIdentifier(area)
      if covers(view, at: event.locationInWindow) {
        held[key] = (area, view)
        return nil
      }
      entered[key] = (area, view)
      return event
    case .mouseExited:
      guard let area = event.trackingArea else { return event }
      let key = ObjectIdentifier(area)
      entered[key] = nil
      // Its owner never had the enter.
      return held.removeValue(forKey: key) == nil ? event : nil
    case .cursorUpdate:
      guard let area = event.trackingArea, let view = owner(of: area) ?? (area.owner as? TwinPointer)?.trackedView,
            covers(view, at: event.locationInWindow) else { return event }
      NSCursor.arrow.set()
      return nil
    case .mouseMoved:
      moved(event)
      return event
    default:
      return event
    }
  }

  /// The pointer moved in `event`'s window: a hovered view a modal now covers loses its hover, a held one nothing covers
  /// gets it back. Views gone from the window are forgotten.
  private static func moved(_ event: NSEvent) {
    guard let window = event.window, !entered.isEmpty || !held.isEmpty else { return }
    let point = event.locationInWindow
    for (key, item) in entered where item.view.window === window {
      guard contains(item.area, item.view, point), covers(item.view, at: point) else { continue }
      entered[key] = nil
      held[key] = item
      if let exit = enterExit(.mouseExited, area: item.area, like: event) { item.view.mouseExited(with: exit) }
    }
    for (key, item) in held where item.view.window === window {
      guard contains(item.area, item.view, point) else {
        held[key] = nil   // the pointer left it while held: its exit may never come
        continue
      }
      guard !covers(item.view, at: point) else { continue }
      held[key] = nil
      entered[key] = item
      if let entry = enterExit(.mouseEntered, area: item.area, like: event) { item.view.mouseEntered(with: entry) }
    }
    entered = entered.filter { $0.value.view.window != nil }
    held = held.filter { $0.value.view.window != nil }
  }

  /// A view under a modal in its browser window at `windowPoint`, as today's `isUnderDewModal(at:)`.
  static func covers(_ view: NSView, at windowPoint: NSPoint) -> Bool {
    guard !(view is TwinHoversUnderModal), let window = view.window, let controller = window.windowController as? MainWindowController,
          controller.app.isAnyModalShowing, !isModalOwn(view) else { return false }
    if controller.app.isCommandModalShowing { return true }
    // The shell's own modal: under it, except where its backdrop's hole lets clicks through (the shown sidebar under a
    // page's question).
    guard let shell = shellLayer(in: window), let parent = shell.superview else { return true }
    return shell.hitTest(parent.convert(windowPoint, from: nil)) != nil
  }

  /// Shown by a modal (or a toast): keeps its own hover.
  private static func isModalOwn(_ view: NSView) -> Bool {
    var v: NSView? = view
    while let at = v {
      if at is TwinModalLayer || at is TwinShellModalLayer || at is TwinToasts || at is ToastHostingView { return true }
      v = at.superview
    }
    return false
  }

  private static func shellLayer(in window: NSWindow) -> TwinShellModalLayer? {
    func find(_ view: NSView) -> TwinShellModalLayer? {
      if let layer = view as? TwinShellModalLayer { return layer }
      for sub in view.subviews { if let found = find(sub) { return found } }
      return nil
    }
    guard let root = window.contentView?.superview ?? window.contentView else { return nil }
    return find(root)
  }

  private static func owner(of area: NSTrackingArea) -> NSView? {
    guard let view = area.owner as? NSView, view.window != nil else { return nil }
    return view
  }

  private static func contains(_ area: NSTrackingArea, _ view: NSView, _ windowPoint: NSPoint) -> Bool {
    let rect = area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect
    return rect.contains(view.convert(windowPoint, from: nil))
  }

  private static func enterExit(_ type: NSEvent.EventType, area: NSTrackingArea, like event: NSEvent) -> NSEvent? {
    guard let window = event.window else { return nil }
    return NSEvent.enterExitEvent(with: type, location: event.locationInWindow, modifierFlags: event.modifierFlags,
                                  timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                  trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil)
  }
}

/// A view `TwinModalHoverGate` leaves alone: its hover goes on under a modal, as its counterpart's in today's app, which
/// hovers in a sidebar table cell's own hosting view (`RowHostingView`), out of the root gate's reach (9f504aedd). The
/// New Page row (`CreatePageButtonView`) and the line's Tidy and Clear (`WorkspaceActionsRow`).
@MainActor
protocol TwinHoversUnderModal: NSView {}
