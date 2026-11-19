import AppKit
import DewCore
import SwiftUI

// AppKit pieces of the top bar. Hover here comes from `NSTrackingArea`s, which are geometric, so views drawn on top
// don't block them.

/// Background of a top-bar segment:
/// dragging it moves the window, a double-click always zooms (ignores the system "double-click to minimize"
/// setting), a single click makes the window first responder (unfocuses the page), and a
/// right-click shows "Always show top bar". Also reports pointer hover over the whole segment.
struct TopBarWindowChrome: NSViewRepresentable {
  var onHover: @MainActor (Bool) -> Void
  var alwaysShowTopBar: Bool
  /// nil: no right-click menu (mini-window headers).
  var setAlwaysShowTopBar: (@MainActor (Bool) -> Void)?
  /// Its accessibility identifier: what a test or runner outside the app finds the strip by, to drag the window.
  var identifier = "topbar.dragStrip"
  /// The right-click menu's "Customize Buttons…" ("Your buttons": the bar's empty space and the sidebar's row too).
  var customizeButtons: (@MainActor () -> Void)?

  func makeNSView(context: Context) -> TopBarChromeNSView { TopBarChromeNSView() }

  func updateNSView(_ view: TopBarChromeNSView, context: Context) {
    if view.accessibilityIdentifier() != identifier { view.setAccessibilityIdentifier(identifier) }
    view.onHover = onHover
    view.alwaysShowTopBar = alwaysShowTopBar
    view.setAlwaysShowTopBar = setAlwaysShowTopBar
    view.customizeButtons = customizeButtons
  }
}

final class TopBarChromeNSView: TopBarTrackingNSView {
  var alwaysShowTopBar = true
  var setAlwaysShowTopBar: (@MainActor (Bool) -> Void)?
  var customizeButtons: (@MainActor () -> Void)?

  /// An accessibility element of its own (a group, with `TopBarWindowChrome.identifier`), so the strip a person drags
  /// can be found from outside the app. Only what it reports changes: not its hit testing or how it moves the window.
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .group }
  /// Named, so VoiceOver doesn't stop on a bare "group".
  override func accessibilityLabel() -> String? { "Title bar" }

  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  // Pointer action: top-bar-drag
  override func mouseDown(with event: NSEvent) {
    guard let window else { return }
    // Pointer action: top-bar-drag
    if event.clickCount >= 2 {
      window.zoom(nil)
      return
    }
    window.makeFirstResponder(nil)
    window.performDrag(with: event)
  }

  // Pointer action: top-bar-menu
  override func menu(for event: NSEvent) -> NSMenu? {
    guard setAlwaysShowTopBar != nil else { return nil }
    let menu = TopBarMenus.alwaysShowTopBarMenu(isOn: alwaysShowTopBar, target: self, action: #selector(toggleAlwaysShowTopBar))
    if customizeButtons != nil {
      menu.addItem(.separator())
      let item = NSMenuItem(title: "Customize Buttons…", action: #selector(customize), keyEquivalent: "")
      item.target = self
      menu.addItem(item)
    }
    return menu
  }

  @objc private func toggleAlwaysShowTopBar() {
    setAlwaysShowTopBar?(!alwaysShowTopBar)
  }

  @objc private func customize() { customizeButtons?() }
}

@MainActor
enum TopBarMenus {
  static func alwaysShowTopBarMenu(isOn: Bool, target: AnyObject, action: Selector) -> NSMenu {
    let menu = NSMenu()
    let item = NSMenuItem(title: "Always show top bar", action: action, keyEquivalent: "")
    item.target = target
    item.state = isOn ? .on : .off
    menu.addItem(item)
    return menu
  }
}

/// NSView reporting pointer enter/exit through a tracking area; also reports the initial state when the view appears
/// under the pointer (a floating top bar revealed by the top-edge hover).
class TopBarTrackingNSView: NSView {
  /// Final, as nothing overrides it: a non-whole-module build mangled its type without the main actor here and with it in
  /// a subclass's metadata, which then named a getter that doesn't exist (the twin's Debug link failed on it).
  final var onHover: (@MainActor (Bool) -> Void)?
  /// The pointing hand over it, as a cursor rect. Not in hidden-desktop test runs, which never own the pointer.
  final var pointer = false {
    didSet { if pointer != oldValue { window?.invalidateCursorRects(for: self) } }
  }
  /// A button's held-down state for its press animation: true on mouse-down, false when let go, dragged out, or
  /// cancelled.
  final var onPress: (@MainActor (Bool) -> Void)?
  private var trackingArea: NSTrackingArea?
  private(set) var isHovering = false
  private(set) final var isPressed = false

  override func resetCursorRects() {
    super.resetCursorRects()
    if pointer, !E2EBackground.enabled { addCursorRect(bounds, cursor: .pointingHand) }
  }

  final func setPressed(_ pressed: Bool, report: Bool = true) {
    guard pressed != isPressed else { return }
    isPressed = pressed
    if report { onPress?(pressed) }
  }

  /// Whether `event` is over the view.
  final func contains(_ event: NSEvent) -> Bool { bounds.contains(convert(event.locationInWindow, from: nil)) }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    // Pointer action: none — the buttons' hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    trackingArea = area
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else {
      // Gone (the window closed, the button removed) while held or hovered: no mouse-up or exit will come. The hover's
      // end is reported (deferred, never inside a view update): Back taken away under the pointer on the first page
      // stayed hovered, and came back grown with no tooltip.
      setPressed(false, report: false)
      endHover()
      return
    }
    reportHoverUnderPointer()
  }

  /// Ends the hover without an exit from AppKit (taken away or hidden); reported deferred, never inside a view update.
  final func endHover() {
    guard isHovering else { return }
    isHovering = false
    let report = onHover
    Task { @MainActor in report?(false) }
  }

  /// Reports the hover when the view appears under a still pointer. Deferred, out of the layout that placed it. A
  /// hidden view isn't hovered.
  final func reportHoverUnderPointer() {
    Task { @MainActor [weak self] in
      guard let self, let window = self.window, !self.isHiddenOrHasHiddenAncestor else { return }
      let point = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
      if self.bounds.contains(point) { self.setHovering(true) }
    }
  }

  // Pointer action: none — the buttons' hover look
  override func mouseEntered(with event: NSEvent) { setHovering(true) }
  // Pointer action: none — the buttons' hover look
  override func mouseExited(with event: NSEvent) { setHovering(false) }

  func setHovering(_ hovering: Bool) {
    guard hovering != isHovering else { return }
    isHovering = hovering
    onHover?(hovering)
  }
}

/// Click / long-press / hover surface laid over a back or forward button (an
/// `NSClickGestureRecognizer` + a 0.5 s `NSPressGestureRecognizer`): a click navigates, holding 0.5 s opens the
/// history menu (the release is then swallowed).
struct TopBarHistoryButtonSurface: NSViewRepresentable {
  var onHover: @MainActor (Bool) -> Void
  var onClick: @MainActor () -> Void
  var onLongPress: @MainActor (NSView, NSEvent) -> Void
  /// The pointing hand over it.
  var pointer = false
  /// The button is held down (true) or let go (its press animation).
  var onPress: (@MainActor (Bool) -> Void)?

  func makeNSView(context: Context) -> TopBarHistoryButtonNSView { TopBarHistoryButtonNSView() }

  func updateNSView(_ view: TopBarHistoryButtonNSView, context: Context) {
    view.onHover = onHover
    view.onClick = onClick
    view.onLongPress = onLongPress
    view.pointer = pointer
    view.onPress = onPress
  }

  static func dismantleNSView(_ view: TopBarHistoryButtonNSView, coordinator: ()) {
    view.cancelPress()
  }
}

final class TopBarHistoryButtonNSView: TopBarTrackingNSView {
  var onClick: (@MainActor () -> Void)?
  var onLongPress: (@MainActor (NSView, NSEvent) -> Void)?
  private var pressTask: Task<Void, Never>?
  private var pressEvent: NSEvent?
  private var longPressFired = false

  static let longPressDuration: Duration = .milliseconds(500)

  override var mouseDownCanMoveWindow: Bool { false }

  // Pointer action: history-hold
  override func mouseDown(with event: NSEvent) {
    longPressFired = false
    pressEvent = event
    setPressed(true)
    pressTask?.cancel()
    pressTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: Self.longPressDuration) } catch { return }
      guard let self, let event = self.pressEvent else { return }
      self.longPressFired = true
      self.pressTask = nil
      // The history menu takes the mouse from here: no mouse-up comes.
      self.setPressed(false)
      self.onLongPress?(self, event)
    }
  }

  /// Dragged out: no longer looks held (a release there doesn't click; holding still opens the history menu, as before).
  // Pointer action: history-hold
  override func mouseDragged(with event: NSEvent) {
    guard pressEvent != nil else { return }
    setPressed(contains(event) && !longPressFired)
  }

  // Pointer action: history-hold
  override func mouseUp(with event: NSEvent) {
    let wasLongPress = longPressFired
    setPressed(false)
    cancelPress()
    guard !wasLongPress else { return }
    if contains(event) { onClick?() }
  }

  /// Also when the button goes away (`dismantleNSView`): its pressed look goes with it, unreported.
  func cancelPress() {
    pressTask?.cancel()
    pressTask = nil
    pressEvent = nil
    longPressFired = false
    setPressed(false, report: false)
  }
}
