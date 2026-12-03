import AppKit
import DewCore

/// How macOS made Dew the active app, from the activation event's `data2` (`NSApp.currentEvent` at
/// `willBecomeActiveNotification`). The bits are undocumented; measured the same on macOS 15.7, 26.6 and 27.2:
/// a link or file through Launch Services 0x440, ⌘-Tab and a Dock click 0x50, `open -a` with nothing to open, Dew's
/// own `activate` and a click on a Dew window 0x40. A click (or key) in a Dew window also makes AppKit activate Dew
/// inside that event, a moment before the activation event comes: the person's own input, nothing to open.
enum DewActivation: Equatable {
  /// Something to open: a link clicked in another app, a file. AppKit raises Dew's front window only.
  case link
  /// The person brought Dew forward (⌘-Tab, the Dock): every window comes forward.
  case allWindows
  /// Neither (`open -a` with nothing to open, Dew's own `activate`, a click or key in a Dew window).
  case plain
  /// No event, or an activation event without the bits above: a macOS that doesn't set them.
  case unknown

  static func of(_ event: NSEvent?) -> DewActivation {
    guard let event else { return .unknown }
    if [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown].contains(event.type) { return .plain }
    guard event.type == .appKitDefined, event.subtype == .applicationActivated else { return .unknown }
    let bits = event.data2
    guard bits & 0x40 != 0 else { return .unknown }
    return bits & 0x400 != 0 ? .link : bits & 0x10 != 0 ? .allWindows : .plain
  }
}

/// A window nobody sees (clear, 1×1, borderless, not in the Window menu, Mission Control, ⌘` or accessibility) that
/// takes the keyboard while Dew becomes active for a link, so AppKit's activation shows it instead of the main window:
/// activation re-shows the window Dew last had key and main, over the app in front, without asking `canBecomeKey`.
/// The main window is held (`MainWindow.heldForMiniWindow`) meanwhile. With no main window to hold (minimized, full
/// screen, none), it stands in for whichever window AppKit would re-show (an older mini-window). The link's mini-window
/// takes the keyboard from it when it opens (`MiniWindowRegistry.bringForward`).
///
/// It goes when that window takes over, at a click, when Dew stops being the active app, and once Dew knows nothing comes
/// (a link opening in the main window, a file, a refused link: `linkHandled`); else after `linkWait` (a link) or
/// `MiniWindowRegistry.frontTimeout` (Dew's own activation). With no window having taken the keyboard from it, the
/// window that was to come forward does, as the activation would have raised it. Keys typed while it has the keyboard
/// go to whichever window has it after.
@MainActor enum ActivationStandIn {
  /// The longest a link activation waits for its link, from Dew becoming active. Links reach Dew 15–60 ms after.
  static let linkWait: TimeInterval = 0.5

  private static var window: StandInWindow?
  private static var up = false
  private static var held: MainWindow?
  /// The window activation would have re-shown, with no main window held: Dew's front window.
  private static weak var restores: NSWindow?
  /// The window that comes forward when it goes, if nothing took the keyboard meanwhile: the mini-window
  /// `bringForward` is waiting to show (`handOff`); the held main window (or `restores`) otherwise.
  private static weak var next: NSWindow?
  private static var waitsForLink = false
  private static var request = 0
  private static var cleanup: [() -> Void] = []
  /// Keys typed while it had the keyboard, sent on to the window that has it after.
  private static var keys: [NSEvent] = []
  /// It's the window AppKit has as key, or will make key as Dew becomes active (`NSApp.keyWindow` is nil until then).
  private static var hasKeyboard = false

  /// Up now (E2E).
  static var isUp: Bool { up }
  /// Its window (E2E: what it shows as, and that it never shows).
  static var windowForTests: NSWindow? { window }
  /// Called as it comes up, with Dew still not active (E2E: keys typed then).
  static var onShowForTests: (() -> Void)?
  /// Keys it held and sent on (E2E).
  static private(set) var keysSentOn = 0

  /// Up for the activation now coming, holding `main` (nil: no main window to hold; it takes the place of Dew's front
  /// window, and with none, as Dew launches, there's nothing to stand in for). `forLink`: macOS is making Dew active for
  /// something to open, which reaches Dew a moment later. Already up: it takes the keyboard back.
  static func show(holding main: MainWindow?, forLink: Bool) {
    if let window, isUp {
      // Key: a regular window (`StandInWindow`), for the activation coming
      window.makeKeyAndOrderFront(nil)
      return
    }
    let front = main == nil ? NSApp.orderedWindows.first {
      $0 !== window && $0.isVisible && !$0.isMiniaturized && $0.parent == nil && $0.sheetParent == nil && $0.level == .normal && $0.canBecomeKey
    } : nil
    guard main != nil || front != nil else { return }
    request += 1
    let shown = request
    let window = Self.window ?? StandInWindow()
    Self.window = window
    up = true
    held = main
    restores = front
    next = nil
    waitsForLink = forLink
    keys = []
    main?.heldForMiniWindow = true
    main?.resignMain()
    let over = (main ?? restores)?.frame ?? NSScreen.main?.frame ?? .zero
    window.setFrameOrigin(NSPoint(x: over.midX.rounded(), y: over.midY.rounded()))
    // Key: a regular window (`StandInWindow`): AppKit's activation re-shows it instead of the main window
    window.makeKeyAndOrderFront(nil)
    hasKeyboard = true
    let center = NotificationCenter.default
    // Posted while Dew isn't active too: a window made key then is the one AppKit's activation makes key.
    let becameKey = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { _ in
      MainActor.assumeIsolated { hasKeyboard = true }
    }
    let resignedKey = center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { _ in
      MainActor.assumeIsolated { hasKeyboard = false }
    }
    // Leaving the front: the window to come forward is the one macOS brings back next time, raised by nothing now.
    let resign = center.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { if request == shown { end(raising: false) } }
    }
    cleanup = [{ center.removeObserver(resign) }, { center.removeObserver(becameKey) }, { center.removeObserver(resignedKey) }]
    if !forLink {
      // Dew's own activation: one turn after it lands, past `bringForward`'s own handling of it.
      let active = center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { if request == shown { end() } } }
      }
      cleanup.append { center.removeObserver(active) }
    }
    // Pointer action: none — a click goes where it was made, and ends the stand-in (keys wait: `holds`)
    let input = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
      MainActor.assumeIsolated { if request == shown { end(choosing: false) } }
      return event
    }
    if let input { cleanup.append { NSEvent.removeMonitor(input) } }
    DispatchQueue.main.asyncAfter(deadline: .now() + (forLink ? linkWait : MiniWindowRegistry.frontTimeout)) {
      MainActor.assumeIsolated { if request == shown { end() } }
    }
    onShowForTests?()
  }

  /// A key the person typed while it has the keyboard, held for the window that has it after (`Application.dispatchEvent`,
  /// before event monitors and Dew's shortcuts see it). Addressed to whichever window macOS had as key when it was typed
  /// (the bar, the main window), it would act there. An agent's key goes where it's addressed (Dew Agent typing in its
  /// own window: `AgentInput`, `WindowInput.isAgents`).
  static func holds(_ event: NSEvent) -> Bool {
    guard isUp, hasKeyboard, event.type == .keyDown || event.type == .keyUp else { return false }
    guard AgentInput.eventByAgent != true, !AgentInput.inCommand, !WindowInput.isAgents(event) else { return false }
    keys.append(event)
    return true
  }

  /// `window` is coming forward for this activation (a mini-window `bringForward` waits to show): it takes the
  /// keyboard when the stand-in goes, if nothing else took it meanwhile.
  static func handOff(to window: NSWindow) {
    if isUp { next = window }
  }

  /// A link or file from another app was handled (`AppDelegate.open`): a mini-window it opened took over already;
  /// anything else (the main window, nothing) ends the wait for it now.
  static func linkHandled() {
    if isUp, waitsForLink { end() }
  }

  /// Gone, the main window no longer held. With the keyboard still on it (`choosing`), the window to come forward takes
  /// it: raised as activation would have while Dew is active (`raising`), else only made the one macOS brings back.
  static func end(choosing: Bool = true, raising: Bool = true) {
    guard isUp, let window else { return }
    request += 1
    cleanup.forEach { $0() }
    cleanup = []
    up = false
    let main = held
    held = nil
    main?.heldForMiniWindow = false
    // Inactive (macOS refused Dew's activation), it can still be the window macOS brings back.
    let to = next ?? main ?? restores
    restores = nil
    if choosing, hasKeyboard, let to, to.isVisible {
      // Key: a regular window: the mini-window coming forward, or the main window, as activation would have raised it
      if raising, NSApp.isActive { to.makeKeyAndOrderFront(nil) } else { to.makeKey() }
    }
    hasKeyboard = false
    if let to, to.isKeyWindow, !to.isMainWindow, to.canBecomeMain { to.makeMain() }
    window.orderOut(nil)
    next = nil
    sendOnKeys(to: NSApp.keyWindow ?? to)
  }

  /// The keys it held, to the window that has the keyboard now, in order.
  private static func sendOnKeys(to: NSWindow?) {
    let held = keys
    keys = []
    guard let to, !held.isEmpty else { return }
    for key in held {
      guard let event = NSEvent.keyEvent(with: key.type, location: key.locationInWindow, modifierFlags: key.modifierFlags, timestamp: key.timestamp,
                                         windowNumber: to.windowNumber, context: nil, characters: key.characters ?? "",
                                         charactersIgnoringModifiers: key.charactersIgnoringModifiers ?? "", isARepeat: key.isARepeat,
                                         keyCode: key.keyCode) else { continue }
      NSApp.postEvent(event, atStart: false)
      keysSentOn += 1
    }
  }
}

/// `ActivationStandIn`'s window: can be key and main (or AppKit's activation re-shows the main window as main), shows
/// nothing and takes no clicks.
private final class StandInWindow: NSWindow {
  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless, backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    isExcludedFromWindowsMenu = true
    animationBehavior = .none
    tabbingMode = .disallowed
    // Not in Mission Control or ⌘`, and on whichever desktop is showing (no Space switch for it).
    collectionBehavior = [.transient, .ignoresCycle, .canJoinAllSpaces, .fullScreenAuxiliary]
    setAccessibilityElement(false)
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
  override func isAccessibilityElement() -> Bool { false }
}
