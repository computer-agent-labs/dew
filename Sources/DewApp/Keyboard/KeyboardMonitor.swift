import AppKit
import DewCore

/// Builds `KeyboardFocusSnapshot`s from the live window/responder state. The shell configures how to recognise its
/// windows and web views; defaults cover the common cases.
@MainActor
final class KeyboardFocusResolver {
  /// The active browser window's (`CommandSystem.retarget(to:)`).
  var context: any CommandContext
  /// A Dew browser window (more of them: 2026-10-23); nil until the shell sets it (every window counts).
  var isBrowserWindow: ((NSWindow) -> Bool)?
  /// Tab shown by a pop-out mini-window, if `window` is one.
  var miniWindowTabID: (NSWindow) -> UUID? = { _ in nil }
  /// Tab whose HTML5 fullscreen window this is (the PiP shortcut keeps working there).
  var htmlFullscreenTabID: (NSWindow) -> UUID? = { _ in nil }
  /// Web area of a responder (a view inside a browser's `BrowserHandle.view`). Defaults to the context's focus area.
  var webArea: (NSResponder) -> FocusArea? = { _ in nil }
  /// Responder is a DevTools view.
  var isDevTools: (NSResponder) -> Bool = { _ in false }
  /// Responder belongs to an extension popup hosted by Dew (docked in the right panel or centered).
  var isExtensionPopup: (NSResponder) -> Bool = { _ in false }
  /// Responder belongs to a page's popup modal (window.open), in the main window or a mini-window.
  var isPopupModal: (NSResponder) -> Bool = { _ in false }
  /// Engine browser whose view contains the responder — any page (main, split, pop-out, popup modal) or an extension
  /// popup. Its editable-focus state is the one that counts for this key (not the workspace's focused tab).
  var browserContaining: (NSResponder) -> (any BrowserHandle)? = { _ in nil }

  init(context: any CommandContext) { self.context = context }

  func snapshot(for window: NSWindow?) -> KeyboardFocusSnapshot {
    guard let window else { return KeyboardFocusSnapshot(window: .none, responder: .window) }
    let kind: KeyboardFocusSnapshot.Window
    let miniTabID = miniWindowTabID(window)
    if let tabID = miniTabID {
      kind = .miniWindow(tabID: tabID)
    } else if let fullscreenTabID = htmlFullscreenTabID(window) {
      // A page presented in HTML fullscreen (even inside the main window) behaves like the old separate fullscreen
      // window: only ⌘W and the PiP shortcut are handled; everything else goes to the page.
      kind = .other(htmlFullscreenTabID: fullscreenTabID)
    } else if isBrowserWindow?(window) ?? true {
      kind = .main
    } else {
      kind = .other(htmlFullscreenTabID: htmlFullscreenTabID(window))
    }
    let isMiniWindow = miniTabID != nil
    return KeyboardFocusSnapshot(window: kind, responder: responder(in: window, isMiniWindow: isMiniWindow),
                                 editableFocused: editableFocused(in: window, isMiniWindow: isMiniWindow))
  }

  /// Editable focus of the browser holding the first responder; when no browser holds it, the focused tab's (window /
  /// native views, or right after focus moved to a page: the engine moves focus asynchronously). A mini-window's keys
  /// never reach the main window's page: nothing is being typed in unless its own page holds the keyboard (a field
  /// focused in the main window's page counted as typing there).
  private func editableFocused(in window: NSWindow, isMiniWindow: Bool) -> Bool {
    if let firstResponder = window.firstResponder, firstResponder !== window, let browser = browserContaining(firstResponder) {
      return browser.state.isEditableFocused
    }
    return isMiniWindow ? false : context.isEditableFocused
  }

  private func responder(in window: NSWindow, isMiniWindow: Bool) -> KeyboardFocusSnapshot.Responder {
    guard let firstResponder = window.firstResponder, firstResponder !== window else { return .window }
    if isDevTools(firstResponder) { return .devTools }
    if isExtensionPopup(firstResponder) { return .extensionPopup }
    if let area = webArea(firstResponder) { return .webContent(area) }
    // A mini-window's page: its only web content (`.primary`, as the pipeline treats it). A popup modal's page too, in
    // either window: typing in its fields is typing.
    if isMiniWindow, browserContaining(firstResponder) != nil { return .webContent(.primary) }
    if isPopupModal(firstResponder) { return .webContent(.primary) }
    if let textView = firstResponder as? NSTextView {
      return .textField(isCommandBar: CommandBarFieldRegistry.isCommandBarFieldEditor(textView), isEmpty: textView.string.isEmpty)
    }
    if firstResponder is NSTextField { return .textField(isCommandBar: false, isEmpty: false) }
    // The main window's focus is about its own panes; a mini-window's other views are its chrome.
    if isMiniWindow { return .window }
    let area = context.focusedArea
    return area == .app ? .window : .webContent(area)
  }
}

/// Carries an `NSEvent` through `MainActor.assumeIsolated` (monitors are always called on the main thread).
private struct EventBox: @unchecked Sendable {
  let event: NSEvent?
  init(_ event: NSEvent?) { self.event = event }
}

/// Installs the NSEvent local monitors (keyDown, keyUp, flagsChanged) that feed the pipeline. Local monitors run for
/// events dequeued from the app's event queue — real input and `NSApp.postEvent(_:atStart:)` — before any view (and
/// before Chromium) sees them. Modifier state is always read from the event, never from hardware.
@MainActor
final class KeyboardMonitor {
  let pipeline: KeyEventPipeline
  let resolver: KeyboardFocusResolver
  var translator: SystemKeyTranslator?
  /// Counts events seen by the monitor (E2E self-test: prove posted events went through it).
  private(set) var observedKeyDowns = 0
  private var monitors: [Any] = []
  private var observers: [NSObjectProtocol] = []

  init(pipeline: KeyEventPipeline, resolver: KeyboardFocusResolver, translator: SystemKeyTranslator?) {
    self.pipeline = pipeline
    self.resolver = resolver
    self.translator = translator
  }

  func install() {
    guard monitors.isEmpty else { return }
    // Monitors run on the main thread; events are boxed to cross the (nominal) isolation boundary.
    if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
      let box = EventBox(event)
      // `self?.keyDown(_:)` flattens to `NSEvent?`, so `?? event` would resurrect consumed events: unwrap self first.
      return MainActor.assumeIsolated { () -> EventBox in
        guard let self else { return box }
        return EventBox(self.keyDown(box.event!))
      }.event
    }) { monitors.append(monitor) }
    if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp, handler: { [weak self] event in
      let box = EventBox(event)
      return MainActor.assumeIsolated { () -> EventBox in
        guard let self else { return box }
        return EventBox(self.keyUp(box.event!))
      }.event
    }) { monitors.append(monitor) }
    if let monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
      let box = EventBox(event)
      MainActor.assumeIsolated { self?.flagsChanged(box.event!) }
      return event
    }) { monitors.append(monitor) }

    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.keyboardLayoutChanged() }
    })
    // Releasing focus resets override mode (a held fn/⌃ won't deliver its keyUp to us).
    observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.pipeline.handleFlagsChanged([], timestamp: ProcessInfo.processInfo.systemUptime) }
    })
    keyboardLayoutChanged()
  }

  func uninstall() {
    monitors.forEach(NSEvent.removeMonitor)
    monitors = []
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
  }

  // MARK: Key events the local monitors never saw
  //
  // AppKit sometimes dispatches a key event without calling the local monitors. Measured (E2E probe, posted events)
  // in the second after the main window leaves full screen, e.g. after HTML fullscreen: a ⌘Q key-down then went
  // straight to the page as a key equivalent (no "Quitting Dew?"), or its key-up was missed and the ⌘Q hold timer
  // quit the app after a single tap. Such events are caught where they surface — the page's pre-dispatch (key-downs),
  // a Dew window (key-downs to native views), and after the app dispatched a key-up — and run through the pipeline
  // as if the monitor had seen them. Events the monitors handled are recognised by type + timestamp (a replacement
  // and a page's re-dispatch of an unhandled key-down keep the timestamp).

  private var recentlyHandled: [(type: NSEvent.EventType, timestamp: TimeInterval)] = []
  /// Key events handled through a fallback because the monitors missed them (diagnostics / E2E).
  private(set) var missedByMonitors = 0
  /// Chromium re-dispatches of keys the page already got, not dispatched again (`ChromiumKeyRedispatch`; E2E).
  private(set) var droppedRedispatches = 0
  /// Key-downs whose "page didn't handle it" second pass already ran (engine or re-dispatch path), and whether it
  /// consumed the key.
  private var secondPassDone: [(timestamp: TimeInterval, consumed: Bool)] = []
  /// Unhandled key-downs handed to the main menu (⌘C / ⌘V / … in pages; E2E).
  private(set) var menuKeyEquivalents = 0

  private func noteHandled(_ event: NSEvent) {
    recentlyHandled.append((event.type, event.timestamp))
    if recentlyHandled.count > 32 { recentlyHandled.removeFirst(recentlyHandled.count - 32) }
  }

  private func wasHandled(_ event: NSEvent) -> Bool {
    recentlyHandled.contains { $0.type == event.type && $0.timestamp == event.timestamp }
  }

  /// Chromium re-dispatching a key event the page already got (`ChromiumKeyRedispatch`). Call before the application
  /// dispatches a key event (`DewApplication.sendEvent`): true = drop it. The re-dispatch is how Chromium hands a key
  /// the page didn't handle back to the app, so a dropped key-down still gets what the re-dispatch was for:
  /// - the main menu: ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z in a page are Edit menu key equivalents (the renderer never handles them;
  ///   Chromium's own CommandDispatcher offers them to the menu the same way). While a field is being edited the menu
  ///   comes first, as in any text field (⌘Z undoes typing, not Dew's "undo last action");
  /// - Dew's "page didn't handle it" second pass (layer-behind / ⌘ shortcuts), unless the engine already ran it,
  ///   then the menu if the second pass left the key alone (old order).
  func dropsChromiumRedispatch(_ event: NSEvent) -> Bool {
    guard ChromiumKeyRedispatch.isRedispatch(type: event.type, eventWindow: event.window, keyWindow: NSApp.keyWindow,
                                              alreadyDelivered: wasHandled(event)) else { return false }
    droppedRedispatches += 1
    guard event.type == .keyDown else { return true }
    let snapshot = resolver.snapshot(for: NSApp.keyWindow ?? NSApp.mainWindow)
    if snapshot.editableFocused, performMenuKeyEquivalent(event) { return true }
    let consumed: Bool
    if let done = secondPassDone.first(where: { $0.timestamp == event.timestamp }) {
      consumed = done.consumed
    } else {
      consumed = pipeline.handleUnconsumedKeyDown(KeyEvent(event), snapshot: snapshot)
      noteSecondPass(event, consumed: consumed)
    }
    if !consumed, !snapshot.editableFocused { _ = performMenuKeyEquivalent(event) }
    return true
  }

  /// Offers a re-dispatched ⌘ key-down to the main menu (Edit ▸ Copy, Paste, …; actions go to the first responder,
  /// the page's view).
  private func performMenuKeyEquivalent(_ event: NSEvent) -> Bool {
    guard event.modifierFlags.contains(.command), NSApp.mainMenu?.performKeyEquivalent(with: event) == true else { return false }
    menuKeyEquivalents += 1
    return true
  }

  private func noteSecondPass(_ event: NSEvent, consumed: Bool) {
    secondPassDone.append((event.timestamp, consumed))
    if secondPassDone.count > 16 { secondPassDone.removeFirst(secondPassDone.count - 16) }
  }

  /// A key event reached a Dew window (native first responder). Returns the event to deliver (nil = consumed).
  func handleWindowKeyEvent(_ event: NSEvent) -> NSEvent? {
    // Also here: AppKit may route a re-dispatch retargeted to a Chrome window to the key (Dew) window.
    if dropsChromiumRedispatch(event) { return nil }
    guard event.type == .keyDown || event.type == .keyUp, !wasHandled(event) else { return event }
    missedByMonitors += 1
    return event.type == .keyDown ? keyDown(event) : keyUp(event)
  }

  /// The app finished dispatching a key-up (`DewApplication.sendEvent`): late pipeline pass for a missed one, so
  /// hold state (⌘Q, override key) is released.
  func keyUpDispatched(_ event: NSEvent) {
    guard event.type == .keyUp, !wasHandled(event) else { return }
    missedByMonitors += 1
    _ = keyUp(event)
  }

  private func keyDown(_ event: NSEvent) -> NSEvent? {
    observedKeyDowns += 1
    noteHandled(event)
    let snapshot = resolver.snapshot(for: event.window ?? NSApp.keyWindow)
    switch pipeline.handleKeyDown(KeyEvent(event), snapshot: snapshot) {
    case .passThrough:
      return event
    case .consume:
      return nil
    case .consumeAndCloseKeyWindow:
      (event.window ?? NSApp.keyWindow)?.performClose(nil)
      return nil
    case .replace(let replacement):
      return replacement.nsEvent(type: .keyDown, windowNumber: event.windowNumber) ?? event
    }
  }

  private func keyUp(_ event: NSEvent) -> NSEvent? {
    noteHandled(event)
    let snapshot = resolver.snapshot(for: event.window ?? NSApp.keyWindow)
    switch pipeline.handleKeyUp(KeyEvent(event), snapshot: snapshot) {
    case .passThrough: return event
    case .replace(let replacement): return replacement.nsEvent(type: .keyUp, windowNumber: event.windowNumber) ?? event
    case .consume, .consumeAndCloseKeyWindow: return nil
    }
  }

  private func flagsChanged(_ event: NSEvent) {
    pipeline.handleFlagsChanged(ShortcutModifiers(rawValue: event.modifierFlags.rawValue), timestamp: event.timestamp)
  }

  private func keyboardLayoutChanged() {
    translator?.invalidate()
    pipeline.env.shortcuts.setKeyboardLayout(pipeline.translator.currentLayoutID)
  }

  /// Engine path: `BrowserHandleDelegate.browser(_:handleKeyEvent:isPreDispatch:)`. Pre-dispatch events were already
  /// handled by the monitor (a key-down the monitors missed runs the pipeline now); unconsumed key-downs run the
  /// layer-behind second pass.
  func handleEngineKeyEvent(_ event: NSEvent, isPreDispatch: Bool) -> Bool {
    if isPreDispatch, event.type == .keyDown, !wasHandled(event) {
      missedByMonitors += 1
      return keyDown(event) == nil
    }
    guard !isPreDispatch, event.type == .keyDown else { return false }
    let snapshot = resolver.snapshot(for: event.window ?? NSApp.keyWindow)
    // Chromium hands a key the page didn't handle to the menus by re-dispatching it through the Chromium window the
    // event arrived in (`UnhandledKeyboardEventHandler` → `NativeWidgetMacNSWindowHost::RedispatchKeyEvent`). A page
    // shown in a Dew window has no such window, so nothing re-dispatched it and ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z never reached
    // the Edit menu (X's post editor). Do what that re-dispatch would. Chromium windows (DevTools, Chrome's own)
    // still re-dispatch themselves.
    let chromiumRedispatches = event.window.map(ChromiumKeyRedispatch.isCommandDispatchingWindow) ?? false
    if !chromiumRedispatches, snapshot.editableFocused, performMenuKeyEquivalent(event) {
      noteSecondPass(event, consumed: true)
      return true
    }
    var consumed = pipeline.handleUnconsumedKeyDown(KeyEvent(event), snapshot: snapshot)
    if !consumed, !chromiumRedispatches, !snapshot.editableFocused { consumed = performMenuKeyEquivalent(event) }
    noteSecondPass(event, consumed: consumed)
    return consumed
  }
}
