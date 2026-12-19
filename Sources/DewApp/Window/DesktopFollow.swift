import AppKit
import DewCore
import os

/// Takes the person to a browser window of Dew's left on another desktop (`BrowserWindows.bringForward(_:followToDesktop:)`,
/// `bringPageForward`): Dew activates and orders the window front with the keyboard, as Chromium brings a window forward
/// (`NativeWidgetNSWindowBridge::SetVisibilityState`), and macOS goes to its desktop.
///
/// Not with child windows attached to it: each page's hidden engine window rides on the browser window as one, and with a
/// child attached, ordering the window front made it key on its own desktop, unseen, while macOS stayed on the person's.
/// So they come off it for that moment: the engine's (`BrowserEngine.setPageWindowsOff`, attached again by the engine as
/// when their page is shown, a page that moved or closed meanwhile as it now is) and Dew's own panels over it (a popover,
/// a tip, a tooltip: unlinked where they are, linked again above it). Chromium likewise never attaches a child window to
/// one that isn't on the desktop showing (`NativeWidgetNSWindowBridge::OrderChildren`).
///
/// Every way the person brings a browser window forward ends in its `makeKeyAndOrderFront` (`MainWindow`): ⌥O and "Keep
/// in" from a mini-window, a modal asked for there, a page in a workspace another window shows, the Window menu. That
/// asks here (`follows`), and comes here when the person did it: Dew active, not keeping itself back, no `dew` command,
/// AppleScript command or agent's input behind it, and not code that brings the window forward for reasons of its own (`leavingAlone`: the
/// window shown at launch, the activation stand-in).
///
/// Desktop & Dock's "When switching to an application, switch to a Space with open windows for the application"
/// (`SpaceSwitching`) is about an app coming forward: with it off, only the ways back to the app leave the person where
/// they are, as in other Mac apps. The Dock icon clicked from another app (`BrowserWindows.reopen`), and "Keep in" or
/// "Open in" › another workspace on a mini-window (`stayingPut`): Dew comes in front, and the window is made key on its
/// own desktop, not ordered front (`staysPut`). Anything else that asks for a window still takes them to its desktop:
/// the Window and Dock menus, a page they ask for, a notification's click, a page in a workspace another window shows, a
/// modal opened from a mini-window. Ordered front, macOS goes to a window's desktop with the setting off too, as it does
/// for other apps' Window menus.
///
/// The window comes to the person's desktop instead (`.moveToActiveSpace` while it's ordered front, as a link's
/// mini-window does), its page windows off it until it's there (each stays on the desktop it's on), when macOS won't go
/// there: the Dock's own key off (`orderingFrontSwitches`), Dew keeping itself from activating (dev instances, background
/// runs, `dew` commands), or no switch within `switchWait`, unless the person went to another app meanwhile (it's left
/// where it is then).
@MainActor enum DesktopFollow {
  /// The longest it waits for macOS to go to the window's desktop: its slide took about 0.4 to 0.6 s, so this leaves room
  /// (the window moved over mid-slide would land on the desktop being left). Only a switch that doesn't come waits it out.
  static let switchWait: TimeInterval = 1.5
  /// E2E: as if Desktop & Dock's switch were off and macOS didn't go to another desktop, for the move it falls back to at
  /// once.
  static var switchesOffForTests = false
  /// E2E: as if Desktop & Dock's switch were on and macOS went to the window's desktop, with the Dock's own key off: no
  /// switch comes, the fallback after `switchWait`.
  static var switchesOnForTests = false

  /// Desktop & Dock's switch, read as it stands now (`SpaceSwitching`: System Settings stores it in the global domain,
  /// the Dock has a key of its own): off, the ways back to the app leave the person where they are (`staysPut`).
  static var macOSSwitches: Bool {
    switchesOnForTests || !switchesOffForTests && SpaceSwitching.read()
  }

  /// macOS goes to a window's desktop as Dew orders it front (`go`): unless the Dock's own key is off, whatever System
  /// Settings' switch (`SpaceSwitching.dockAllows`).
  static var orderingFrontSwitches: Bool {
    switchesOnForTests || !switchesOffForTests && SpaceSwitching.dockAllows()
  }

  private static let log = Logger(subsystem: "com.dewbrowser.macos", category: "desktopFollow")
  /// While this orders a window itself: its own `makeKeyAndOrderFront` isn't the person's.
  private static var ordering = 0
  /// While code that brings a browser window forward for reasons of its own runs (`leavingAlone`).
  private static var heldBack = 0
  /// While a way back to the app brings the window forward ("Keep in", "Open in": `stayingPut`).
  private static var keepingPlace = 0
  private static var started: TimeInterval = 0
  private static var request = 0
  private static var cleanup: [() -> Void] = []
  private static weak var target: NSWindow?
  /// The engine whose page windows are off `target` meanwhile.
  private static var engine: (any BrowserEngine)?
  /// Dew's own child windows taken off `target` meanwhile.
  private static var panels: [NSWindow] = []
  /// Windows being moved to the person's desktop (`move`): the latest move of each, and whether one of them added
  /// `.moveToActiveSpace`. Only the latest move's put-back runs.
  private static var moving: [ObjectIdentifier: (move: Int, added: Bool)] = [:]
  /// How long a move waits before its page windows go back on the window, and how often it tries again after one that
  /// didn't take.
  private static let putBackWait: TimeInterval = 0.5
  private static let putBackRetries = 2

  /// One line per request: how it ended, and when.
  private static func note(_ outcome: String, _ window: NSWindow) {
    let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
    log.notice("window \(window.windowNumber, privacy: .public): \(outcome, privacy: .public) after \(ms, privacy: .public) ms")
    trace("window \(window.windowNumber): \(outcome) after \(ms) ms")
  }

  /// E2E: what happened, newest last (requests and the window's own bring-forward from another desktop).
  static private(set) var traceForTests: [String] = []
  static func trace(_ line: @autoclosure () -> String) {
    guard TestLaunch.isCompiled else { return }
    traceForTests.append(line())
    if traceForTests.count > 200 { traceForTests.removeFirst(traceForTests.count - 200) }
  }

  /// `body` brings a browser window forward for reasons of its own (the window shown at launch, the activation stand-in):
  /// it doesn't take the person to another desktop.
  static func leavingAlone<T>(_ body: () throws -> T) rethrows -> T {
    heldBack += 1
    defer { heldBack -= 1 }
    return try body()
  }

  /// `body` brings the window forward as a way back to the app ("Keep in", "Open in"): with Desktop & Dock's switch off, the person
  /// stays where they are (`staysPut`), as the Dock icon leaves them.
  static func stayingPut<T>(_ body: () throws -> T) rethrows -> T {
    keepingPlace += 1
    defer { keepingPlace -= 1 }
    return try body()
  }

  /// A way back to the app under way, with Desktop & Dock's switch off (`stayingPut`).
  private static var keepsPlace: Bool { keepingPlace > 0 && !macOSSwitches }

  /// A request for `window` is under way (its own bring-forward already came here, `follows`).
  static func isGoing(to window: NSWindow) -> Bool { target === window }

  /// `window`'s `makeKeyAndOrderFront` from another desktop is the person's (`MainWindow`): it comes here (`go`), unless
  /// it's a way back to the app with Desktop & Dock's switch off (`stayingPut`).
  static func follows(_ window: NSWindow) -> Bool {
    ordering == 0 && heldBack == 0 && target !== window && NSApp.isActive && !AppActivation.suppressed
      && !AgentInput.isActive && DewCommands.caller == nil && NSScriptCommand.current() == nil && !TestLaunch.keepsOwnDesktop
      && window.isVisible && !window.isMiniaturized && !window.isOnActiveSpace && !window.styleMask.contains(.fullScreen)
      && !keepsPlace
  }

  /// `window`'s `makeKeyAndOrderFront` from another desktop is an agent's, a `dew` command's or a script's, or a way back
  /// to the app with Desktop & Dock's switch off (`stayingPut`), with Dew in front: it's made key where it is and the
  /// person stays (`MainWindow`). Ordered front, macOS would go to its desktop, whatever that switch.
  static func staysPut(_ window: NSWindow) -> Bool {
    ordering == 0 && heldBack == 0 && target !== window && NSApp.isActive && !TestLaunch.keepsOwnDesktop
      && window.isVisible && !window.isMiniaturized && !window.isOnActiveSpace && !window.styleMask.contains(.fullScreen)
      && (AgentInput.isActive || DewCommands.caller != nil || NSScriptCommand.current() != nil || keepsPlace)
  }

  /// `window` made key and ordered front by this, not taken for the person's own.
  private static func order(_ window: NSWindow) {
    ordering += 1
    defer { ordering -= 1 }
    window.makeKeyAndOrderFront(nil)
  }

  /// To `window`'s desktop (on another desktop, not in full screen), or `window` to the person's.
  static func go(to window: NSWindow, engine pages: any BrowserEngine) {
    if let previous = target { note("superseded", previous) }
    end()
    started = ProcessInfo.processInfo.systemUptime
    guard !AppActivation.suppressed, orderingFrontSwitches else {
      move(window, pages: pages)
      return note("macOS won't switch: moved to this desktop", window)
    }
    let mine = request
    target = window
    engine = pages
    let spaces = NSWorkspace.shared.notificationCenter
    let changed = spaces.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated {
        guard request == mine, NSApp.isActive, let window = target, window.isOnActiveSpace else { return }
        note("switched", window)
        end()
      }
    }
    cleanup = [{ spaces.removeObserver(changed) }]
    takeOffChildren(of: window)
    // Activated first, as Chromium does (ordered front before, a window of an app that isn't active doesn't become key).
    NSApp.activate(ignoringOtherApps: true)
    order(window)
    DispatchQueue.main.asyncAfter(deadline: .now() + switchWait) { MainActor.assumeIsolated { if request == mine { settle() } } }
  }

  /// `window`'s child windows off it until `end`: with one attached, macOS stays on the person's desktop.
  private static func takeOffChildren(of window: NSWindow) {
    engine?.setPageWindowsOff(true, of: window)
    panels = window.childWindows ?? []
    for panel in panels { window.removeChildWindow(panel) }
  }

  /// The wait is over: on the window's desktop with Dew active, done. Otherwise its children go back on it and it comes to
  /// the person's desktop with them, unless the person went to another app meanwhile.
  private static func settle() {
    guard let window = target else { return end() }
    if NSApp.isActive, window.isOnActiveSpace, window.isKeyWindow {
      note("switched", window)
      return end()
    }
    let dewInFront = NSApp.isActive, pages = engine
    guard dewInFront else {
      end()
      return note("no switch, another app in front: left where it is", window)
    }
    // Its page windows stay off it for the move (`move` puts them back), not back on it on the desktop it's leaving.
    end(keepingPageWindowsOff: true)
    move(window, pages: pages)
    note("no switch: moved to this desktop", window)
  }

  /// `window` to the desktop the person is on, in front with the keyboard, Dew active. Its page windows come off it while
  /// it moves: each stays on the desktop it's on (it never floats to the one showing), and attached it kept the window
  /// there, macOS going to it instead. The engine attaches them again on the window's new desktop.
  private static func move(_ window: NSWindow, pages: (any BrowserEngine)?) {
    guard window.isVisible, !window.isOnActiveSpace else {
      pages?.setPageWindowsOff(false, of: window)
      return front(window)
    }
    pages?.setPageWindowsOff(true, of: window)
    let id = ObjectIdentifier(window), last = moving[id]
    let added = !window.collectionBehavior.contains(.moveToActiveSpace)
    if added { window.collectionBehavior.insert(.moveToActiveSpace) }
    let mine = (last?.move ?? 0) + 1
    moving[id] = (mine, added || last?.added == true)
    front(window)
    putBack(window, pages: pages, move: mine, tries: putBackRetries)
  }

  /// `window`'s page windows back on it once it's on the person's desktop: the window server moves it as AppKit orders it
  /// front, after AppKit already counts it on this desktop, and page windows attached then stayed on the desktop it left.
  /// One left off it (a busy Mac, a slow move) comes off again and goes back a moment later.
  private static func putBack(_ window: NSWindow, pages: (any BrowserEngine)?, move mine: Int, tries: Int) {
    let id = ObjectIdentifier(window)
    DispatchQueue.main.asyncAfter(deadline: .now() + putBackWait) { [weak window] in
      MainActor.assumeIsolated {
        guard moving[id]?.move == mine else { return }
        guard let window else { moving[id] = nil; return }
        pages?.setPageWindowsOff(false, of: window)
        let left = (window.childWindows ?? []).filter { $0.isVisible && !$0.isOnActiveSpace }
        if window.isOnActiveSpace, !left.isEmpty, tries > 0 {
          log.notice("window \(window.windowNumber, privacy: .public): \(left.count, privacy: .public) page window(s) left off its desktop after a move, again")
          trace("window \(window.windowNumber): \(left.count) page window(s) left off its desktop after a move, again")
          pages?.setPageWindowsOff(true, of: window)
          return putBack(window, pages: pages, move: mine, tries: tries - 1)
        }
        if !left.isEmpty, window.isOnActiveSpace {
          log.error("window \(window.windowNumber, privacy: .public): \(left.count, privacy: .public) page window(s) still off its desktop after a move")
        }
        if moving[id]?.added == true { window.collectionBehavior.remove(.moveToActiveSpace) }
        moving[id] = nil
      }
    }
  }

  /// Past the app in front, not `!NSApp.isActive`: back to tab on the floating video (a non-activating panel) finds Dew
  /// "active" with another app still in front (as `bringPageForward`).
  private static func front(_ window: NSWindow) {
    order(window)
    if !MiniWindowRegistry.inFront { AppActivation.activate(ignoringOtherApps: true) }
  }

  /// Ends the request under way, on every path (a switch, no switch, a newer request): the page windows are the engine's
  /// again (unless a move follows, which puts them back), and Dew's panels still shown go back above the window (one
  /// closed meanwhile stays closed).
  private static func end(keepingPageWindowsOff: Bool = false) {
    let window = target, pages = engine, kids = panels
    request += 1
    target = nil
    engine = nil
    panels = []
    cleanup.forEach { $0() }
    cleanup = []
    guard let window else { return }
    if !keepingPageWindowsOff { pages?.setPageWindowsOff(false, of: window) }
    for kid in kids where kid.parent == nil && kid.isVisible { window.addChildPanel(kid, ordered: .above) }
  }
}
