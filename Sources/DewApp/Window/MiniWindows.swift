import AppKit
import DewCore
import SwiftUI

/// Pop-out "mini-windows": 600×600 default (persisted size, min 400×400), borderless with a
/// header over a frosted background (`MiniWindowHeaderView`, 43 pt; Liquid Glass from macOS 26, `MiniWindowBackground`),
/// page card inset 8 (r8), whole window masked to r10 continuous, cascaded from the centre by (+20, −44)·index. The tab's
/// browser view moves into the window (no reload).
@MainActor
final class MiniWindowRegistry {
  private var controllers: [UUID: MiniWindowController] = [:]
  static let sizeKey = "popoutInitialFrameSize"
  /// Dew's window that was key last (`lastKeyMiniWindowTabID`).
  private weak var lastKeyWindow: NSWindow?
  private var keyObserver: NSObjectProtocol?
  /// A window of Dew's came forward, moved or was resized: whether each mini-window is still seen
  /// (`MiniWindowController.noteOnScreen`; macOS's occlusion doesn't say when it's behind one of Dew's windows).
  private var stackObservers: [NSObjectProtocol] = []

  init() {
    keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
      let window = note.object as? NSWindow
      MainActor.assumeIsolated { self?.lastKeyWindow = window }
    }
    let changes: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didMoveNotification, NSWindow.didEndLiveResizeNotification]
    stackObservers = changes.map { name in
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        // On the next turn: the window server has the new order by then.
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.controllers.values.forEach { $0.noteOnScreen() } } }
      }
    }
  }

  /// The page of the mini-window that was key last, when it's still on screen and no other window has been key since.
  /// Dew behind another app has no key window, and `NSApp.orderedWindows` can't say which is in front: off the active
  /// Space it's creation order.
  var lastKeyMiniWindowTabID: UUID? {
    guard let window = lastKeyWindow, window.isVisible, !window.isMiniaturized else { return nil }
    return tabID(for: window)
  }

  var tabs: [BrowserTab] { controllers.values.compactMap(\.tab) }

  /// - Parameters:
  ///   - external: a link from another app (or an address picked in ⌥⌘N's bar): it opens on the first free spot of the
  ///     cascade (`freeOrigin`), as each link has a mini-window of its own. Else centred, cascaded
  ///     by `index`.
  ///   - alreadyOpen: a link from another app showing the page it found open: another workspace
  ///     picked in its ⌄ list gets a copy (`AppEffects.openInWorkspace`).
  ///   - screen: the display it opens on (⌥⌘N's bar's); nil: `screenInUse`.
  ///   - ordersFront: false: one already open isn't ordered front here, the caller's `bringForward` does it (moving it
  ///     from another desktop first; ordered front here, with ⌥⌘N's bar making Dew active, macOS switched there).
  func open(tab: BrowserTab, app: AppState, index: Int, external: Bool = false, alreadyOpen: Bool = false,
            screen: NSScreen? = nil, ordersFront: Bool = true) {
    guard !app.requiresSignIn else { return }
    if let existing = controllers[tab.id] {
      // The same link again while its page shows here: still the link's own page (or still the one found open). Asked
      // for on another display (⌥⌘N's bar there, or a link with the display in use there), it moves there — not out of
      // full screen or the Dock. Left on another desktop, `bringForward` brings it to the one showing.
      if let screen, let window = existing.window, !Self.isOn(screen, window.screen),
         !window.styleMask.contains(.fullScreen), !window.isMiniaturized {
        window.setFrameOrigin(Self.centeredOrigin(for: window.frame.size, on: screen))
      }
      if ordersFront { existing.window?.makeKeyAndOrderFront(nil) }
      return
    }
    // Mark the tab popped out BEFORE the mini-window renders: the main pane then never re-claims its page view
    // (BrowserHostView only takes a popped-out page when it is the mini-window's).
    let id = UUID()
    tab.liveState.miniWindowID = id
    // On screen as it opens (macOS tells when it's covered): no player card shows for the moment it takes.
    tab.liveState.miniWindowOnScreen = true
    let screen = screen ?? Self.screenInUse
    let controller = MiniWindowController(id: id, tab: tab, app: app, index: index, external: external,
                                          screen: screen) { [weak self] app in
      guard let self else { return }
      self.controllers[tab.id] = nil
      tab.liveState.miniWindowID = nil
      tab.liveState.miniWindowOnScreen = false
      app.refreshDisplayedTabs(immediately: true)
    }
    controller.state.alreadyOpen = alreadyOpen
    if external, let screen, let window = controller.window {
      window.setFrameOrigin(freeOrigin(for: window.frame.size, on: screen))
    }
    controllers[tab.id] = controller
    // What the page was asking in the main window comes along (a page returned with an unanswered question, then
    // popped out again).
    for modal in app.modals.take(for: tab.id) { controller.modals.present(modal, for: tab.id) }
    // Its pop-up left unseen when its mini-window closed with the close light comes back with it.
    if let popup = app.effects.unseenPopup(of: tab) { controller.modals.present(.popup(popup, sourceTabID: tab.id), for: tab.id) }
    // The first link from another app shows `MiniWindowExternalTip` (once: `Tips`).
    if external, app.tips.shouldShow(.miniWindowLinks) {
      app.tips.markSeen(.miniWindowLinks)
      controller.state.showsTip = true
    }
    controller.showWindow(nil)
    // Shown already covered (opened behind the window in front), its occlusion may never change: looked at once.
    DispatchQueue.main.async { [weak controller] in controller?.noteOnScreen() }
  }

  /// The display in use: the key Dew window's while Dew is in front, else the pointer's (a link clicked in another
  /// app). A new mini-window opens there, not on the main display (else ⌥⌘N's picks on an external display open on
  /// the laptop's).
  static var screenInUse: NSScreen? {
    if NSApp.isActive, let screen = NSApp.keyWindow?.screen { return screen }
    let mouse = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
  }

  /// Where a link's new mini-window of `size` goes on `screen`: centred, or the first spot down the cascade from there
  /// (+20, −44 a step, as pages popped out together) where it covers no part of the top 44 pt (a step: the header's
  /// title and buttons) of a mini-window showing on that display's desktop, whatever its size or place. Kept on the
  /// screen: at the bottom it slides right along it; with no such spot left, centred.
  func freeOrigin(for size: NSSize, on screen: NSScreen) -> NSPoint {
    let visible = screen.visibleFrame
    // The test desktop isn't the one showing in background mode: every window there counts.
    let shown = controllers.values.compactMap(\.window).filter {
      $0.isVisible && !$0.isMiniaturized && !$0.styleMask.contains(.fullScreen) && ($0.isOnActiveSpace || E2EBackground.enabled)
        && Self.isOn(screen, $0.screen)
    }
    func taken(_ origin: NSPoint) -> Bool {
      let frame = NSRect(origin: origin, size: size)
      return shown.contains {
        let header = frame.intersection(NSRect(x: $0.frame.minX, y: $0.frame.maxY - 44, width: $0.frame.width, height: 44))
        return header.width > 1 && header.height > 1
      }
    }
    let centred = Self.centeredOrigin(for: size, on: screen)
    var origin = centred
    while taken(origin) {
      let next = NSPoint(x: min(origin.x + 20, max(visible.minX, visible.maxX - size.width)), y: max(origin.y - 44, visible.minY))
      guard next != origin else { return centred }
      origin = next
    }
    return origin
  }

  /// A window of `size` centred on `screen` as `NSWindow.center()` places it on its own (across the middle, a little above
  /// it), inside the screen's visible frame.
  static func centeredOrigin(for size: NSSize, on screen: NSScreen) -> NSPoint {
    let visible = screen.visibleFrame
    let x = visible.midX - size.width / 2
    let y = visible.minY + max(0, visible.height - size.height) * 2 / 3
    return NSPoint(x: max(visible.minX, x).rounded(), y: min(y, visible.maxY - size.height).rounded())
  }

  /// A window's `windowScreen` is `screen`'s display (AppKit may hand out a new `NSScreen` for the same one).
  static func isOn(_ screen: NSScreen, _ windowScreen: NSScreen?) -> Bool {
    guard let windowScreen else { return false }
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    guard let a = screen.deviceDescription[key] as? NSNumber, let b = windowScreen.deviceDescription[key] as? NSNumber else {
      return screen == windowScreen
    }
    return a == b
  }

  /// M in a mini-window: its "Keep in" ⌄ list (a link from another app's; a popped-out page has none).
  func toggleWorkspaceList(tabID: UUID) {
    controllers[tabID]?.workspaceList?.toggle()
  }

  /// Every mini-window closes (another account's data opens in this process).
  func closeAll() {
    for id in Array(controllers.keys) { close(tabID: id) }
  }

  /// - Parameters:
  ///   - main: the page goes back to the main window: the questions it was asking here show there (else they are
  ///     answered no and its pop-up closes).
  ///   - showingPage: the main window shows the page. False (the close light, "Open subpage?"): the page stays in its
  ///     workspace unseen, and so does its pop-up, rather than covering whatever page that window shows; it shows again
  ///     with the page (`AppEffects.unseenPopup(of:)`).
  func close(tabID: UUID, handingPromptsTo main: ModalPresenter? = nil, showingPage: Bool = true) {
    guard let controller = controllers[tabID] else { return }
    controller.promptsHandOff = main
    controller.handOffShowsPage = showingPage
    controller.close()
  }

  func isOpen(_ tab: BrowserTab) -> Bool { controllers[tab.id] != nil }

  /// The pages of the open mini-windows of links from other apps ("Keep in <workspace>").
  var externalTabs: [BrowserTab] { controllers.values.filter(\.state.external).compactMap(\.tab) }

  func isExternal(_ tab: BrowserTab) -> Bool { controllers[tab.id]?.state.external ?? false }

  /// A link's mini-window showing the page that was already open where the link went (`MiniWindowState.alreadyOpen`).
  func showsAlreadyOpenPage(_ tab: BrowserTab) -> Bool { controllers[tab.id]?.state.alreadyOpen ?? false }


  /// Tab shown by `window` when it is a pop-out mini-window.
  func tabID(for window: NSWindow) -> UUID? {
    controllers.first { $0.value.window === window }?.key
  }

  func window(for tabID: UUID) -> NSWindow? { controllers[tabID]?.window }

  /// The mini-window controller of `window`, if it is one.
  func controller(for window: NSWindow) -> MiniWindowController? {
    controllers.values.first { $0.window === window }
  }

  /// The pending `bringForward` request: its number (a newer one replaces it), and what ends it.
  private var frontRequest = 0
  private var frontCleanup: [() -> Void] = []

  /// A mini-window just opened for something asked from another app (a link, a pick in ⌥⌘N's bar) comes to the front
  /// with the keyboard, its page focused, Dew with it, not behind the app in front.
  /// Dew becomes active (`requestActivation`, a moment later): then the mini-window is made key and front again if
  /// another window took over meanwhile. Not granted within `frontTimeout`, it's shown over the app in front (without the
  /// keyboard: a click gives it), unless another app came forward meanwhile. Any click or key in Dew, the window closing or a newer request ends
  /// the wait.
  func bringForward(tabID: UUID) {
    guard let window = window(for: tabID) else { return }
    endBringForward()
    // Left on another desktop (the same link again), it comes to the one showing, where the link was clicked, instead
    // of macOS switching desktops to it. Whether AppKit moves it as it's ordered front or as Dew becomes active,
    // `.moveToActiveSpace` is on for both: until the wait below ends.
    var restoreSpaces: (() -> Void)?
    if window.isVisible, !window.isOnActiveSpace, !window.styleMask.contains(.fullScreen), !window.isMiniaturized,
       !E2EBackground.enabled, !window.collectionBehavior.contains(.moveToActiveSpace) {
      window.collectionBehavior.insert(.moveToActiveSpace)
      restoreSpaces = { [weak window] in window?.collectionBehavior.remove(.moveToActiveSpace) }
    }
    window.makeKeyAndOrderFront(nil)
    controllers[tabID]?.focusPage()
    // Background test runs and dev instances keep the app behind the user's.
    guard !AppActivation.suppressed, !Self.inFront else { restoreSpaces?(); return }
    frontRequest += 1
    let request = frontRequest
    let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let center = NotificationCenter.default
    let active = center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let window = self.frontWindow(request: request, tabID: tabID) else { return }
        self.endBringForward()
        if !window.isKeyWindow || NSApp.orderedWindows.first !== window { window.makeKeyAndOrderFront(nil) }
      }
    }
    let closed = center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.frontRequest == request else { return }
        self.endBringForward()
      }
    }
    // Pointer action: none — a click or key stops bringing the window forward
    let input = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
      MainActor.assumeIsolated {
        if let self, self.frontRequest == request { self.endBringForward() }
      }
      return event
    }
    frontCleanup = [
      { center.removeObserver(active) },
      { center.removeObserver(closed) },
      { if let input { NSEvent.removeMonitor(input) } },
      { restoreSpaces?() },
    ]
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.frontTimeout) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let window = self.frontWindow(request: request, tabID: tabID) else { return }
        self.endBringForward()
        // Still not granted, and the app the user was in is still in front: kept over it.
        guard !Self.inFront, NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost else { return }
        window.orderFrontRegardless()
      }
    }
    // On its display: a link clicked on another display than the main window's doesn't slide the main window's display
    // to its desktop, as a pick in ⌥⌘N's bar there doesn't.
    Self.requestActivation(on: window.screen)
  }

  /// Dew is the app in front for macOS. (`NSApp.isActive` is already true while ⌥⌘N's panel has the keyboard over
  /// another app.)
  static var inFront: Bool {
    NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
  }

  /// Makes Dew the active app, unless it is: only for what the user just asked of it from another app (a link, a
  /// pick in ⌥⌘N's bar). ⌥⌘N's bar asks before it closes, while it still has the keyboard.
  ///
  /// `activate(ignoringOtherApps:)`, deprecated: measured on macOS 27 (2026-10-29) with T3 Code (an Electron app)
  /// brought forward by the user, `NSApp.activate()` was refused every time (the mini-window stayed behind it, the
  /// reported bug) and this was granted every time. Should a later macOS refuse it too, `bringForward` still shows the
  /// mini-window over the app in front.
  static func requestActivation(on screen: NSScreen? = nil) {
    // Background test runs and dev instances keep the app behind the user's.
    guard !AppActivation.suppressed, !inFront else { return }
    if let screen, let main = mainWindowOffItsSpace(awayFrom: screen) { holdMain(main) }
    NSApp.activate(ignoringOtherApps: true)
  }

  /// The main window, when activating Dew for ⌥⌘N's bar or a link's mini-window on `screen` would make macOS switch
  /// another display to the main window's Space (a pick on the external display slides the MacBook to the desktop the
  /// main window is on): displays have separate Spaces, it's on another display, on a Space not showing, and it's the
  /// only one. Not full screen, minimized or hidden: those keep the usual activation.
  private static func mainWindowOffItsSpace(awayFrom screen: NSScreen) -> MainWindow? {
    let mains = NSApp.windows.compactMap { $0 as? MainWindow }.filter(\.isVisible)
    guard NSScreen.screensHaveSeparateSpaces, !NSApp.isHidden, mains.count == 1, let main = mains.first,
          !main.isMiniaturized, !main.isOnActiveSpace, !main.styleMask.contains(.fullScreen),
          !isOn(screen, main.screen) else { return nil }
    return main
  }

  /// The main window held back while Dew becomes active: activating raises the app's main window, and raising one
  /// on a Space not showing switches its display there. It can't be main until activation lands (or `frontTimeout`,
  /// should it be refused), so the mini-window is the one raised. Nothing else about it changes.
  private static var heldMain: MainWindow?
  private static var heldMainRequest = 0
  private static var heldMainCleanup: [() -> Void] = []

  private static func holdMain(_ main: MainWindow) {
    releaseMain()
    heldMainRequest += 1
    let request = heldMainRequest
    heldMain = main
    main.heldForMiniWindow = true
    main.resignMain()
    let active = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
      // After the mini-window's own `didBecomeActive` handling (`bringForward`).
      DispatchQueue.main.async { MainActor.assumeIsolated { if heldMainRequest == request { releaseMain() } } }
    }
    heldMainCleanup = [{ NotificationCenter.default.removeObserver(active) }]
    DispatchQueue.main.asyncAfter(deadline: .now() + frontTimeout) {
      MainActor.assumeIsolated { if heldMainRequest == request { releaseMain() } }
    }
  }

  /// Back as main if it took the keyboard meanwhile (the pick opened in it after all, or no mini-window came).
  private static func releaseMain() {
    if let main = heldMain {
      main.heldForMiniWindow = false
      if main.isKeyWindow, !main.isMainWindow { main.makeMain() }
    }
    heldMain = nil
    heldMainCleanup.forEach { $0() }
    heldMainCleanup = []
  }

  /// How long `bringForward` waits for macOS to make Dew active.
  static let frontTimeout: TimeInterval = 1

  /// `tabID`'s mini-window while `request` is the pending `bringForward` and it is still open.
  private func frontWindow(request: Int, tabID: UUID) -> NSWindow? {
    guard frontRequest == request, let window = window(for: tabID), window.isVisible else { return nil }
    return window
  }

  /// Ends the pending `bringForward` request, if any.
  private func endBringForward() {
    frontRequest += 1
    frontCleanup.forEach { $0() }
    frontCleanup = []
  }

  /// The question shown over the page of `tabID`'s mini-window, if it is open.
  func prompt(for tabID: UUID) -> MiniWindowPrompt? { controllers[tabID]?.prompt }

  /// What the page of `tabID`'s mini-window asks there (open another app, JS dialogs, permissions, sign-in pop-ups…),
  /// if it is open.
  func modals(for tabID: UUID) -> ModalPresenter? { controllers[tabID]?.modals }

  /// `tabID`'s mini-window is asking something (its keyboard shortcuts stand down, like the main window's for its
  /// modals).
  func isPrompting(_ tabID: UUID) -> Bool { controllers[tabID]?.isPrompting ?? false }

  /// A popup's browser closed (window.close()).
  func dismissPopup(_ popup: any BrowserHandle) {
    for controller in controllers.values { controller.modals.dismissPopup(popup) }
  }

  /// The browser window `old` closed: the mini-windows opened from it belong to `new` now (their page returns there).
  func rehome(from old: AppState, to new: AppState) {
    for controller in controllers.values where controller.app === old { controller.rehome(to: new) }
  }
}

/// A confirmation shown inside a mini-window, over its page (the key mini-window shows the
/// alerts whose `canShowInMiniWindow` holds — "Open subpage?" among them — over a 10% black scrim; a click on the
/// scrim dismisses). Answered exactly once: a button, Esc / Return, a click on the scrim, a newer question, or the
/// window closing (no).
@MainActor
@Observable
final class MiniWindowPrompt {
  private(set) var request: ConfirmationRequest?
  @ObservationIgnored private var onAnswer: (@MainActor (Bool) -> Void)?

  func ask(_ request: ConfirmationRequest, onAnswer: @escaping @MainActor (Bool) -> Void) {
    answer(false)
    self.request = request
    self.onAnswer = onAnswer
  }

  func answer(_ yes: Bool) {
    guard let onAnswer else { return }
    self.onAnswer = nil
    request = nil
    onAnswer(yes)
  }
}

/// What the mini-window's chrome follows about its window.
@MainActor
@Observable
final class MiniWindowState {
  /// A link from another app: "Open in <workspace>" instead of the
  /// window controls.
  let external: Bool
  var isKey = false
  /// Mission Control is open and this mini-window shows its overlay: its content is lightly blurred under the card.
  var missionControlBlur = false
  /// macOS full screen: the native traffic lights show instead of the header's own.
  var isFullScreen = false
  /// The header's workspace list shows (its ⌄, or M): mirrors `MiniWindowWorkspaceList`, which sets it.
  var showWorkspaceList = false
  /// Lights coloured, toasts shown: the window has the keyboard, or its own ⌄ list has (a popover's window stays the
  /// active one, as in macOS — the lights greying and toasts fading under the opening list redrew the whole window).
  var looksKey: Bool { isKey || showWorkspaceList }
  /// `MiniWindowExternalTip` shows.
  var showsTip = false
  /// A link from another app whose page was already open in its workspace shows that page. It stays there: another
  /// workspace picked in the ⌄ list gets a copy, and a click inside doesn't move it.
  var alreadyOpen = false

  init(external: Bool) { self.external = external }
}

@MainActor
final class MiniWindowController: NSWindowController, NSWindowDelegate {
  let id: UUID
  weak var tab: BrowserTab?
  let prompt = MiniWindowPrompt()
  /// The page's own questions (`AppEffects.modals(for:)`), shown over it like `prompt`.
  let modals = ModalPresenter()
  /// Where the page's unanswered questions go when the window closes (`MiniWindowRegistry.close(tabID:handingPromptsTo:)`).
  var promptsHandOff: ModalPresenter?
  /// `promptsHandOff`'s window shows the page: its pop-up goes there too (else it stays with the page, unseen).
  var handOffShowsPage = true
  let state: MiniWindowState
  /// A link's "Keep in" ⌄ list, kept built for the window's life (nil for a page popped out from the sidebar).
  private(set) var workspaceList: MiniWindowWorkspaceList?
  private let onClose: (AppState) -> Void
  /// The browser window's state it was opened from (another one's once that window closed: `rehome`). Held: a closed
  /// window's state lives on while its mini-windows do.
  private(set) var app: AppState

  /// - Parameter screen: the display it's centred on (`MiniWindowRegistry.screenInUse`); nil: the main one.
  init(id: UUID, tab: BrowserTab, app: AppState, index: Int, external: Bool, screen: NSScreen?, onClose: @escaping (AppState) -> Void) {
    self.id = id
    self.tab = tab
    self.app = app
    self.onClose = onClose
    self.state = MiniWindowState(external: external)
    // Fitted to the display it opens on; a screen-sized one kept from full screen opens at the default.
    let size = MiniWindowSize.initial(
      saved: app.defaults.string(forKey: MiniWindowRegistry.sizeKey).map(NSSizeFromString),
      visible: (screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: CGFloat.infinity, height: .infinity),
      displays: NSScreen.screens.map(\.frame.size))
    let window = MiniWindow(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.isMovableByWindowBackground = true
    window.contentMinSize = Metrics.miniWindowMin
    window.tabbingMode = .disallowed
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(kind)?.isHidden = true }
    // Unwrap first: `…?.handleWindowKeyEvent(event) ?? event` would turn a consumed key (nil) back into the event.
    window.keyEventFallback = { [weak services = app.services] event in
      guard let monitor = services?.commandSystem?.monitor else { return event }
      return monitor.handleWindowKeyEvent(event)
    }
    super.init(window: window)
    window.delegate = self
    // Like the main window's: a question owns the keys until it is answered, even if Chromium refocuses the page.
    window.acceptsResponder = { [weak self] responder in
      guard let self, self.isPrompting, let view = responder as? NSView, let page = self.pageView else { return true }
      return !view.isDescendant(of: page)
    }
    if external { workspaceList = MiniWindowWorkspaceList(tab: tab, state: state, app: app) }
    window.contentView = makeRootView(tab: tab)
    workspaceList?.prepareSoon()
    // On the display in use, not the main one `center()` picks for a window not yet shown.
    if let screen { window.setFrameOrigin(MiniWindowRegistry.centeredOrigin(for: window.frame.size, on: screen)) } else { window.center() }
    var origin = window.frame.origin
    origin.x += CGFloat(20 * index)
    origin.y -= CGFloat(44 * index)
    window.setFrameOrigin(origin)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func makeRootView(tab: BrowserTab) -> NSView {
    let root = MiniWindowRootView(tab: tab, prompt: prompt, modals: modals, window: state, workspaceList: workspaceList,
                                  setFullScreen: { [weak self] on in
                                    guard let window = self?.window, window.styleMask.contains(.fullScreen) != on else { return }
                                    window.toggleFullScreen(nil)
                                  },
                                  questionDidChange: { [weak self] showing in self?.questionDidChange(showing: showing) })
      .environment(app)
      .environment(app.palette)
      .sidebarAnimationPolicy(app)
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    return hosting
  }

  /// The browser window it was opened from closed: `app` is another window's now (its palette, its questions when the
  /// page returns).
  func rehome(to app: AppState) {
    self.app = app
    guard let tab, let window else { return }
    if let old = workspaceList {
      old.dispose()
      workspaceList = MiniWindowWorkspaceList(tab: tab, state: state, app: app)
    }
    window.contentView = makeRootView(tab: tab)
    workspaceList?.prepareSoon()
  }

  /// "Open subpage?", a question of the page, or a command modal that shows here (`ModalCenter.showingInMiniWindowTabID`).
  var isPrompting: Bool {
    guard prompt.request == nil, modals.current == nil else { return true }
    guard let tab, let commands = app.commandSystem else { return false }
    return CommandModalLayer.showsContent(commands.env.modals, miniWindowTabID: tab.id)
  }

  private var pageView: NSView? { tab.flatMap { app.runtime.browser(for: $0)?.view } }

  /// The page takes the keyboard, as a click on it does: a mini-window opened from another app
  /// (`MiniWindowRegistry.bringForward`). A page still loading takes it once it shows here; not under a question.
  func focusPage() {
    guard !isPrompting, let tab, let browser = app.runtime.browser(for: tab), let window, !(window.firstResponder is NSTextView) else { return }
    browser.focusContent()
  }

  /// While a question shows, the page under the scrim gets no hover effects and gives up the keyboard (the main
  /// window: `updateMouseShield`, `modalPresentationDidChange`); afterwards the page takes the keyboard back.
  private func questionDidChange(showing: Bool) {
    guard let tab, let browser = app.runtime.browser(for: tab), let window else { return }
    browser.setIgnoresMouseMoves(showing)
    if showing {
      if let responder = window.firstResponder as? NSView, responder.isDescendant(of: browser.view) { window.makeFirstResponder(nil) }
    } else if window.isKeyWindow, !(window.firstResponder is NSTextView) {
      browser.focusContent()
    }
  }

  /// The native close button (shown in full screen) is the close light: the window closes quietly, the page kept in its
  /// workspace with its questions (`AppEffects.closeMiniWindow`). Done, signing out and quitting close it directly.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard let tab else { return true }
    app.effects.closeMiniWindow(tab)
    return false
  }

  func windowWillClose(_ notification: Notification) {
    workspaceList?.dispose()
    keyKeeper.cancel()
    prompt.answer(false)
    settlePagePrompts()
    if let tab {
      app.commandSystem?.env.modals.miniWindowDidClose(tabID: tab.id, pageReturns: promptsHandOff != nil)
      app.runtime.browser(for: tab)?.setIgnoresMouseMoves(false)
    }
    onClose(app)
  }

  /// The page's unanswered questions follow it back to the main window; when it closes instead (Done, signing out,
  /// quitting) they are answered no and its pop-up closes. A "Close pop-up?" asked here is dropped (its buttons act on
  /// this window's questions); the pop-up itself follows the page: to the main window when it shows the page there,
  /// else it stays open with the page, unseen, and shows again when the page does (`AppEffects.unseenPopup(of:)`).
  private func settlePagePrompts() {
    for modal in modals.take() {
      if let promptsHandOff {
        if case .confirmation = modal { continue }
        if modal.isPopup, !handOffShowsPage { continue }
        promptsHandOff.present(modal, for: tab?.id)
      } else if case .popup(let handle, _) = modal {
        app.runtime.closePopup(handle)
      } else {
        ModalPresenter.answerDefault(modal)
      }
    }
  }

  func windowDidBecomeKey(_ notification: Notification) {
    state.isKey = true
    // Its page is the one extensions act on now (Chrome's active tab and current window: `AppState.activateFocusedPage`).
    // Not as the app quits, when it is key only because the browser window left the screen before it.
    guard app.services.windows?.quitting != true else { return }
    if let tab, app.runtime.browser(for: tab) != nil { app.runtime.activate(tab, notesAccess: false) }
  }
  func windowDidResignKey(_ notification: Notification) {
    state.isKey = false
    keyKeeper.keyMoved()
  }

  // Whether its page can be seen (`TabLiveState.miniWindowOnScreen`, the player card's rule).
  func windowDidChangeOcclusionState(_ notification: Notification) { noteOnScreen() }
  func windowDidMiniaturize(_ notification: Notification) { noteOnScreen() }
  func windowDidDeminiaturize(_ notification: Notification) { noteOnScreen() }

  func noteOnScreen() {
    guard let window, let tab, tab.liveState.miniWindowID == id else { return }
    // A background test run's windows are on a desktop of their own, never seen: open and out of the Dock is on screen.
    let seen = window.isVisible && !window.isMiniaturized
      && (E2EBackground.enabled || (window.occlusionState.contains(.visible) && !Self.isBehindOwnWindow(window)))
    if tab.liveState.miniWindowOnScreen != seen { tab.liveState.miniWindowOnScreen = seen }
  }

  /// Wholly behind a browser window or another mini-window. macOS's occlusion still counts it as seen there: Dew's
  /// windows aren't opaque (the frame and the sidebar show what's behind them), so none of them ever occludes another.
  /// The order is the window server's (`NSApp.orderedWindows` is creation order off the active Space).
  static func isBehindOwnWindow(_ window: NSWindow) -> Bool {
    guard window.windowNumber > 0,
          let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(window.windowNumber)) as? [[String: Any]]
    else { return false }
    let pid = ProcessInfo.processInfo.processIdentifier
    return above.contains { info in
      guard (info[kCGWindowOwnerPID as String] as? Int32) == pid, let number = info[kCGWindowNumber as String] as? Int,
            let other = NSApp.window(withWindowNumber: number), other is MainWindow || other is MiniWindow else { return false }
      return other.isVisible && !other.isMiniaturized && other.alphaValue > 0.5 && other.frame.contains(window.frame)
    }
  }

  /// Out of full screen, macOS hands the keyboard to the browser window about half a second later: the mini-window that
  /// was key as it began leaving keeps it, unless something chose another window meanwhile (`ExitKeyKeeper`).
  private lazy var keyKeeper = ExitKeyKeeper(window: window, browserWindow: { [weak self] in self?.app.window })

  func windowWillEnterFullScreen(_ notification: Notification) {
    state.isFullScreen = true
    setStandardButtonsHidden(false)
  }

  /// Leaving window full screen also takes the page out of HTML fullscreen.
  func windowWillExitFullScreen(_ notification: Notification) {
    if window?.isKeyWindow == true { keyKeeper.exitBegan() }
    state.isFullScreen = false
    setStandardButtonsHidden(true)
    guard let tab, tab.liveState.isFullscreen else { return }
    app.runtime.browser(for: tab)?.exitFullscreen()
  }

  /// macOS gave up an entry it announced (⌃⌘F again while the window was still leaving full screen): back to the
  /// windowed look `windowWillEnterFullScreen` changed, or the window stays windowed with the system's stoplights shown
  /// over its header and its own hidden. As the browser window (`MainWindowController.windowDidFailToEnterFullScreen`).
  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    state.isFullScreen = false
    setStandardButtonsHidden(true)
    // An entry for the page's HTML fullscreen: the page leaves it too, as on the way out (`windowWillExitFullScreen`),
    // or it stays in fullscreen inside a plain window.
    guard let tab, tab.liveState.isFullscreen else { return }
    app.runtime.browser(for: tab)?.exitFullscreen()
  }

  func windowDidExitFullScreen(_ notification: Notification) { keyKeeper.exitEnded() }

  /// The way back that `windowWillExitFullScreen` announced didn't happen: still in full screen, its look again.
  func windowDidFailToExitFullScreen(_ window: NSWindow) {
    keyKeeper.cancel()
    state.isFullScreen = true
    setStandardButtonsHidden(false)
  }

  private func setStandardButtonsHidden(_ hidden: Bool) {
    window?.setStandardButtonsHidden(hidden)
  }

  /// The size new mini-windows take: this one's as the person sized it, not the screen's while it's in full screen (it
  /// stayed the screen's when the window closed there, and the next mini-window opened as big as the display).
  func windowDidResize(_ notification: Notification) {
    guard let window, !state.isFullScreen, !window.styleMask.contains(.fullScreen) else { return }
    app.defaults.set(NSStringFromSize(window.frame.size), forKey: MiniWindowRegistry.sizeKey)
  }
}

/// Keeps the keyboard for a mini-window leaving full screen: macOS hands it to the browser window around the end of the
/// exit (⌃⌘F pressed to go back in, and every key, went there). Armed as the exit begins, if the mini-window is key. It
/// gives up as soon as anything chooses another window: a mouse button pressed or let go, or a key pressed, anywhere but
/// in this mini-window (input there goes on choosing it, unless the keyboard moves while it's handled: ⌘`, a key
/// equivalent bringing a window forward); another window taking the keyboard while such input is handled; a menu item; the app leaving the front or hiding; a Space change after the exit's own; an Apple event; or the
/// app bringing a window forward itself (`BrowserWindows.bringForward`, a link from another app). Otherwise, as the exit
/// ends, it makes the mini-window key again if the keyboard went to its own browser window (or nowhere); and once,
/// within the 1.5 s after, takes it back the same way. Everything is checked again when that runs.
@MainActor
final class ExitKeyKeeper {
  static let windowChosen = Notification.Name("DewWindowChosen")
  /// How long after the exit it takes the keyboard back (macOS's handoff comes around the exit's end).
  static let keepsKeyFor: TimeInterval = 1.5
  /// How many times a keeper made its mini-window key again (E2E: who moved the keyboard).
  static private(set) var takeBacks = 0
  private static let choosingInput: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                                             .otherMouseDown, .otherMouseUp, .keyDown]
  /// The last clicks and keys browser windows and mini-windows were sent (timestamp, window): one delivered by a
  /// full-screen transition's own event loop reaches no event monitor, only the window.
  private static var inputs: [(time: TimeInterval, window: ObjectIdentifier)] = []

  /// Clicks and keys noted so far (E2E: did the windows see the input).
  static private(set) var notedInputs = 0

  static func noteInput(_ event: NSEvent, in window: NSWindow) {
    guard choosingInput.contains(event.type) else { return }
    notedInputs += 1
    inputs.append((event.timestamp, ObjectIdentifier(window)))
    if inputs.count > 32 { inputs.removeFirst(inputs.count - 32) }
  }

  /// A click or a key since the exit began in another window than this mini-window, other than the one it began with.
  private var inputElsewhereSinceArming: Bool {
    guard let armedAt else { return false }
    let mine = window.map(ObjectIdentifier.init)
    return Self.inputs.contains { $0.time > armedAt && $0.time != armingEvent && $0.window != mine }
  }

  /// Input that chooses another window: a click or a key, not the one the exit began with, not in this mini-window.
  private func choosesElsewhere(_ event: NSEvent) -> Bool {
    Self.choosingInput.contains(event.type) && event.timestamp != armingEvent && (event.window == nil || event.window !== window)
  }
  private weak var window: NSWindow?
  private let browserWindow: () -> NSWindow?
  private var armed = false
  /// A key pressed in this mini-window (its timestamp) is being handled: set by the monitor, cleared on the next
  /// main-queue turn. If the keyboard moves while that very key is the event being handled, the key chose the other
  /// window (⌘`, a key equivalent bringing a window forward); macOS's own handoff comes with an event of its own.
  private var ownKeyInFlight: TimeInterval?
  private var exitDone = false
  private var deadline: TimeInterval = 0
  private var monitor: Any?
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
  private var generation = 0
  /// The event the exit began with (⌃⌘F, the green button): what it brings along (its menu action, its key-up) isn't a
  /// new choice.
  private var armingEvent: TimeInterval?
  /// When it was armed, on the events' clock (`ProcessInfo.systemUptime`).
  private var armedAt: TimeInterval?

  init(window: NSWindow?, browserWindow: @escaping () -> NSWindow?) {
    self.window = window
    self.browserWindow = browserWindow
  }

  func exitBegan() {
    cancel()
    armed = true
    exitDone = false
    generation &+= 1
    // The event the exit began with is this mini-window's (⌃⌘F pressed there, its green button). On a busy Mac the
    // exit can be announced while other input is handled (a click on the browser window): that one is a choice, not
    // the exit's own.
    let current = NSApp.currentEvent
    armingEvent = current.flatMap { $0.window === window ? $0.timestamp : nil }
    armedAt = armingEvent ?? ProcessInfo.processInfo.systemUptime
    let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .keyDown]
    // Pointer action: none — input while a mini-window question is up
    monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
      nonisolated(unsafe) let event = event
      MainActor.assumeIsolated {
        guard let self else { return }
        if self.choosesElsewhere(event) {
          self.cancel()
        } else if event.type == .keyDown, event.window === self.window, event.timestamp != self.armingEvent {
          let key = event.timestamp
          self.ownKeyInFlight = key
          DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { if self?.ownKeyInFlight == key { self?.ownKeyInFlight = nil } }
          }
        }
      }
      return event
    }
    let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
    let cancelling: [(NotificationCenter, Notification.Name)] = [
      (center, NSApplication.didResignActiveNotification), (center, NSApplication.didHideNotification),
      (center, NSMenu.didSendActionNotification), (center, Self.windowChosen),
    ]
    for (c, name) in cancelling {
      observers.append((c, c.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.cancelUnlessArmingEvent() }
      }))
    }
    // The exit's own Space change comes before it ends: only one after it counts.
    observers.append((workspace, workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { if self?.exitDone == true { self?.cancel() } }
    }))
    // An exit that never ends (a stalled transition) doesn't keep it armed.
    let armedGeneration = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
      MainActor.assumeIsolated { if let self, self.generation == armedGeneration, !self.exitDone { self.cancel() } }
    }
  }

  func exitEnded() {
    guard armed else { return }
    if inputElsewhereSinceArming { cancel(); return }
    exitDone = true
    deadline = ProcessInfo.processInfo.systemUptime + Self.keepsKeyFor
    takeBackIfAllowed()
    let armedGeneration = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.keepsKeyFor) { [weak self] in
      MainActor.assumeIsolated { if let self, self.generation == armedGeneration { self.cancel() } }
    }
  }

  /// The mini-window stopped being key. While a click or a key elsewhere is being handled, or a key of this
  /// mini-window's (⌘`, a key equivalent bringing another window forward), that input chose the other window (the
  /// transition's own event loop can deliver a click unseen by the monitor): it stays. Otherwise it's macOS handing the
  /// keyboard on: once the exit is over, taken back on the next turn (checked again there); during it, as it ends.
  func keyMoved() {
    guard armed else { return }
    if let key = ownKeyInFlight, let event = NSApp.currentEvent, event.type == .keyDown, event.timestamp == key {
      cancel()
      return
    }
    if let event = NSApp.currentEvent, choosesElsewhere(event) {
      cancel()
      return
    }
    guard exitDone else { return }
    let armedGeneration = generation
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.generation == armedGeneration, self.armed else { return }
        if self.takeBackIfAllowed() { self.cancel() }
      }
    }
  }

  /// Makes the mini-window key when nothing chose another window: still armed, within the deadline, the app in front,
  /// no Apple event under way, and the keyboard with its own browser window or nowhere. True when it did.
  @discardableResult
  private func takeBackIfAllowed() -> Bool {
    guard armed, !inputElsewhereSinceArming, let window, window.isVisible, !window.isKeyWindow, NSApp.isActive,
          ProcessInfo.processInfo.systemUptime < deadline, NSAppleEventManager.shared().currentAppleEvent == nil
    else { return false }
    let key = NSApp.keyWindow
    guard key == nil || key === browserWindow() else { return false }
    window.makeKeyAndOrderFront(nil)
    Self.takeBacks += 1
    return true
  }

  /// A menu action, a chosen window…: unless it came with the event the exit began with. One that came with a key
  /// pressed in this mini-window (a key equivalent typed there) cancels only if the keyboard went elsewhere with it
  /// (seen once the key is handled: `bringForward` announces the window before making it key).
  private func cancelUnlessArmingEvent() {
    if let event = NSApp.currentEvent {
      if let armingEvent, event.timestamp == armingEvent { return }
      if event.type == .keyDown, event.window === window {
        let armedGeneration = generation
        DispatchQueue.main.async { [weak self] in
          MainActor.assumeIsolated {
            guard let self, self.generation == armedGeneration, self.armed, let key = NSApp.keyWindow, key !== self.window else { return }
            self.cancel()
          }
        }
        return
      }
    }
    cancel()
  }

  func cancel() {
    armed = false
    generation &+= 1
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    for (center, token) in observers { center.removeObserver(token) }
    observers.removeAll()
  }
}

final class MiniWindow: NSWindow {
  override var canBecomeKey: Bool { !isClosed }
  override var canBecomeMain: Bool { !isClosed && super.canBecomeMain }

  /// Closed: it never comes back on screen. Closed while it was still going into full screen (before
  /// `didEnterFullScreen`), AppKit (seen on macOS 26.7 and 27.2) doesn't order it out: it finishes the entry, takes it
  /// back out of full screen, and as that ends `-[NSWindow _didExitFullScreen]` makes it key and orders it front, and
  /// again once its Space is gone (`-[NSApplication activeSpaceChanged:]`). Its controller was gone by then: an empty
  /// window stayed on the desktop, and Dew counted it as a window on screen (a Dock click brought nothing back).
  private var isClosed = false
  private var exitObserver: NSObjectProtocol?

  override func close() {
    // Once: closed again (the account switch closes every window), it would add another observer, never removed.
    guard !isClosed else { return }
    let inFullScreen = styleMask.contains(.fullScreen)
    // Nothing to see while it leaves: its page is already back in its workspace.
    if inFullScreen { alphaValue = 0 }
    super.close()
    isClosed = true
    guard isVisible else { return }
    // Still shown for the way out of full screen: out of the window list as that ends (or after a while, should it
    // never end).
    exitObserver = NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: self, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.orderOutClosed() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
      MainActor.assumeIsolated { self?.orderOutClosed() }
    }
  }

  private func orderOutClosed() {
    if let exitObserver { NotificationCenter.default.removeObserver(exitObserver) }
    exitObserver = nil
    if isVisible { orderOut(nil) }
  }

  // A closed one isn't ordered in again, whoever asks (AppKit's full-screen exit and Space change above).
  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    guard !isClosed || place == .out else { return }
    super.order(place, relativeTo: otherWin)
  }
  override func orderFront(_ sender: Any?) { if !isClosed { super.orderFront(sender) } }
  override func makeKeyAndOrderFront(_ sender: Any?) { if !isClosed { super.makeKeyAndOrderFront(sender) } }
  override func orderFrontRegardless() { if !isClosed { super.orderFrontRegardless() } }

  var acceptsResponder: ((NSResponder?) -> Bool)?

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    guard acceptsResponder?(responder) != false else { return false }
    return super.makeFirstResponder(responder)
  }

  /// See `MainWindow.keyEventFallback` (a pop-out leaves full screen after HTML fullscreen too).
  var keyEventFallback: (@MainActor (NSEvent) -> NSEvent?)?

  /// macOS's title-bar double-click counts no clicks here: two quick clicks on ⌄ or the header's other buttons never zoom
  /// the window, and a double-click on the header's empty strip zooms it once, by the strip's own (`TopBarChromeNSView`).
  private(set) lazy var titleBarDoubleClick = TitleBarDoubleClickFilter(window: self) { _ in false }

  // Pointer action: none — keys, and the title bar's double-click kept to the strip
  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown { titleBarDoubleClick.prepare() }
    ExitKeyKeeper.noteInput(event, in: self)
    guard event.type == .keyDown || event.type == .keyUp, let fallback = keyEventFallback else { return super.sendEvent(event) }
    if let event = fallback(event) { super.sendEvent(event) }
  }
}

struct MiniWindowRootView: View {
  let tab: BrowserTab
  let prompt: MiniWindowPrompt
  let modals: ModalPresenter
  let window: MiniWindowState
  /// A link's ⌄ list (`MiniWindowController.workspaceList`).
  var workspaceList: MiniWindowWorkspaceList?
  /// HTML fullscreen in a pop-out: the mini-window goes full screen with the page edge to edge.
  var setFullScreen: (Bool) -> Void = { _ in }
  /// A question came up over the page (true) or the last one went away.
  var questionDidChange: (Bool) -> Void = { _ in }
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  /// "Open subpage?" or a question of the page.
  private var pageQuestionShowing: Bool { prompt.request != nil || modals.current != nil }

  private var commandModalShowing: Bool {
    app.commandSystem.map { CommandModalLayer.showsContent($0.env.modals, miniWindowTabID: tab.id) } ?? false
  }

  /// A Peek over the page (a link of its shown here, 2026-11-06), as in the main window: the page card cut back a
  /// gutter and blurred, the Peek's card on it, its buttons beside it.
  private var peek: (handle: any BrowserHandle, sourceID: UUID)? {
    guard case .popup(let handle, let sourceID)? = modals.current, app.runtime.isPeek(handle) else { return nil }
    return (handle, sourceID)
  }

  var body: some View {
    GeometryReader { proxy in
      let fullscreen = tab.liveState.isFullscreen
      let header = MiniWindowHeaderView.height
      let cardFrame = fullscreen ? CGRect(origin: .zero, size: proxy.size)
        : CGRect(x: 8, y: header, width: proxy.size.width - 16, height: proxy.size.height - header - 8)
      // The page card sits 8 pt in from the window's edges and is built like the main window's (`PaneCard`): rounded by
      // the same rule (11 pt in macOS 26's 16 pt window; it was 8), its page 1 pt inside a faint outline, concentric.
      let radius = fullscreen ? 0 : ShellGeometry.cardCornerRadius(windowCornerRadius: app.layout.windowCornerRadius)
      let inset: CGFloat = fullscreen ? 0 : ShellGeometry.cardOutlineInset
      let pageFrame = cardFrame.insetBy(dx: inset, dy: inset)
      let pageRadius = max(0, radius - inset)
      let peek = fullscreen ? nil : self.peek
      let peekInset = peek == nil ? 0 : ShellGeometry.margin
      ZStack(alignment: .topLeading) {
        if fullscreen {
          Color.black
        } else {
          MiniWindowBackground(cornerRadius: app.layout.windowCornerRadius)
          MiniWindowHeaderView(tab: tab, window: window, workspaceList: workspaceList)
            .frame(width: proxy.size.width, height: header)
        }
        // Behind a Peek the page and its outline close in on the Peek's spring, run by Core Animation: the page's own
        // view by its mask (`BrowserContainerView.cutBack`), the outline by `PeekCardEdges`.
        BrowserHostView(tab: tab, runtime: app.runtime, contentFrame: CGRect(origin: .zero, size: pageFrame.size),
                        cornerRadius: pageRadius, isMiniWindow: true, cutBack: peekInset,
                        browserGeneration: tab.liveState.browserGeneration)
          .frame(width: pageFrame.width, height: pageFrame.height)
          .overlay {
            if !fullscreen {
              PeekCardEdges(role: .outline, color: Color.primary.opacity(0.05), lineWidth: 1, cornerRadius: radius, inset: peekInset)
            }
          }
          .withElevation(fullscreen ? .base : .low)
          .offset(x: pageFrame.minX, y: pageFrame.minY)
        // "Still waiting for <host>…" once a navigation has committed nothing for 20 s (SlowPageOverlay.swift). Not while
        // the page is stuck or crashed: that card says what's wrong (its toast goes with the view, back after).
        if tab.liveState.trouble == nil {
          SlowPageOverlay(tab: tab)
            .id(tab.id)
            .frame(width: pageFrame.width, height: pageFrame.height)
            .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
            .offset(x: pageFrame.minX, y: pageFrame.minY)
        }
        // A Chromium page Dew can't open (blocked, `DewBlockedPages.h`): Dew's card, as in a pane, over Chromium's error
        // page and its "Your organization doesn't allow…". Other errors keep Chromium's page, which retries by itself.
        if let error = tab.liveState.loadState.error, ErrorPageContent.showsInMiniWindow(code: error.code) {
          ErrorPageView(tab: tab, error: error)
            .id(error)
            .frame(width: pageFrame.width, height: pageFrame.height)
            .background(palette.background)
            .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
            .offset(x: pageFrame.minX, y: pageFrame.minY)
        }
        // Stuck or crashed: only this page frosts over, with its card.
        PageTroubleOverlay(tab: tab, contentFrame: CGRect(origin: .zero, size: pageFrame.size))
          .frame(width: pageFrame.width, height: pageFrame.height)
          .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
          .offset(x: pageFrame.minX, y: pageFrame.minY)
        // ⌘F: the find bar over the top of the page, as in a pane (it slides in from under the header).
        ZStack(alignment: .top) {
          if tab.liveState.isFinding && !fullscreen {
            FindBarView(tab: tab, inMiniWindow: true).transition(.move(edge: .top))
          }
        }
        .frame(width: pageFrame.width, height: pageFrame.height, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
        .offset(x: pageFrame.minX, y: pageFrame.minY)
        .animationWrapper(.easeInOut(duration: 0.2), value: tab.liveState.isFinding)
        // A question or a modal over the page covers the find bar too (not the header, whose tooltips stay).
        .dewToolTipsHidden(pageQuestionShowing || commandModalShowing)
        // Persistent container: it takes clicks only while a question shows (SwiftUI hit-tests views in their removal
        // transition — the first click after answering would otherwise hit the fading scrim, see r6 notes).
        ZStack {
          if let request = prompt.request {
            ZStack {
              Color.black.opacity(0.1)
                .contentShape(Rectangle())
                .onTapGesture { prompt.answer(false) }
              ConfirmationModalView(request: request)
                .glassPanelShadow()
            }
            .transition(.opacity)
          } else if let modal = modals.current, peek == nil {
            // What the page asks (open another app, JS dialogs, permissions, sign-in pop-ups…) shows here, where the
            // page is, not in the main window.
            ZStack {
              Color.black.opacity(0.1)
                .contentShape(Rectangle())
                .onTapGesture { ModalLayer.backdropTapped(modal, in: modals, app: app) }
              PresentedModalView(modal: modal, presenter: modals, popupSize: popupSize(in: pageFrame.size),
                                 popupLimit: PresentedModalView.popupLimit(in: pageFrame.size))
            }
            .transition(.opacity)
          }
        }
        .frame(width: pageFrame.width, height: pageFrame.height)
        .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
        .offset(x: pageFrame.minX, y: pageFrame.minY)
        .allowsHitTesting(pageQuestionShowing)
        .animationWrapper(.easeInOut(duration: 0.2), value: pageQuestionShowing)
        // Peek: the page blurred behind it; a click beside it (on the page) closes it, as in the main window.
        if let peek, prompt.request == nil {
          let blurred = ShellGeometry.peekShrunk(cardFrame)
          Color.clear
            .contentShape(Rectangle())
            .frame(width: cardFrame.width, height: cardFrame.height)
            .offset(x: cardFrame.minX, y: cardFrame.minY)
            .onTapGesture { if let modal = modals.current { ModalLayer.backdropTapped(modal, in: modals, app: app) } }
          PeekBlurView(cornerRadius: radius, size: blurred.size)
            .frame(width: blurred.width, height: blurred.height)
            .offset(x: blurred.minX, y: blurred.minY)
            .allowsHitTesting(false)
          PeekModalContainer(handle: peek.handle, sourceTabID: peek.sourceID, presenter: modals,
                             frames: ShellGeometry.peek(over: cardFrame, buttons: 2), inMiniWindow: true)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            // The handle, not its id: a Peek made after its card shows changes id once Chromium makes its browser.
            .id(ObjectIdentifier(peek.handle))
            .transition(.opacity)
        }
        // Command modals presented while this was the key mini-window (Save password?, credentials, …).
        if let commands = app.commandSystem {
          CommandModalLayer(system: commands, windowSize: pageFrame.size, miniWindowTabID: tab.id)
            .frame(width: pageFrame.width, height: pageFrame.height)
            .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
            .offset(x: pageFrame.minX, y: pageFrame.minY)
            .allowsHitTesting(commandModalShowing)
        }
        // Old `ExternalTabWindowView`: toasts over the page while this is the key window (the main window hides its
        // own then), so "Copied link" and co. show where the click was.
        ToastStackView()
          .frame(width: cardFrame.width, height: cardFrame.height, alignment: .bottom)
          .offset(x: cardFrame.minX, y: cardFrame.minY)
          .opacity(window.looksKey ? 1 : 0)
          .allowsHitTesting(window.looksKey)
          .animationWrapper(.easeInOut(duration: 0.2), value: window.looksKey)
        // The first link from another app: under the header's right end, pointing at its ways out. Back once a card or
        // question over the page is gone: it would cover the card's ✓ / pop out / send to side.
        if window.showsTip, !fullscreen, !pageQuestionShowing, !commandModalShowing, !window.showWorkspaceList {
          MiniWindowExternalTip(tab: tab) { window.showsTip = false }
            .frame(width: proxy.size.width - 10, alignment: .trailing)
            .offset(y: header + 4)
            .transition(.opacity)
        }
      }
      // Mission Control is open: the whole window lightly blurred under the overlay's card.
      .overlay { MissionControlBlurLayer { window.missionControlBlur } }
      .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : app.layout.windowCornerRadius, style: .continuous))
      .onChange(of: fullscreen) { _, on in setFullScreen(on) }
      .onChange(of: pageQuestionShowing || commandModalShowing) { _, showing in questionDidChange(showing) }
      .onAppear { if pageQuestionShowing || commandModalShowing { questionDidChange(true) } }
    }
    .ignoresSafeArea()
    // The chrome, toasts and lists follow the
    // theme like the main window (a dark theme under a light system drew dark text on the dark toast cards).
    .preferredColorScheme(palette.resolvedColorScheme)
    .onAppear { app.refreshDisplayedTabs(immediately: true) }
  }

  /// The popup modal (548 × 548 in the main window) fits the page card with its action bar.
  private func popupSize(in card: CGSize) -> CGSize {
    CGSize(width: min(Metrics.popupModalSize.width, card.width - 32),
           height: min(Metrics.popupModalSize.height, card.height - 32 - 38))
  }
}

/// Floating window for Document Picture-in-Picture (`documentPictureInPicture.requestWindow()`).
@MainActor
enum PictureInPictureWindowController {
  private static var panels: [BrowserID: NSPanel] = [:]

  /// Every Picture in Picture window closes (another account's data opens in this process).
  static func closeAll() {
    for panel in panels.values { panel.close() }
    panels = [:]
  }

  static func show(_ browser: any BrowserHandle) {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isFloatingPanel = true
    panel.level = .floating
    // Follows the user across Spaces — except in background test runs, where it stays on the app's own desktop.
    panel.collectionBehavior = E2EBackground.enabled ? [.fullScreenAuxiliary] : [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.title = browser.state.title.isEmpty ? "Picture in Picture" : browser.state.title
    let container = BrowserContainerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    container.autoresizingMask = [.width, .height]
    browser.view.autoresizingMask = [.width, .height]
    panel.contentView = container
    container.show(browser.view, frame: container.bounds)
    browser.setVisible(true)
    if let screen = NSScreen.main {
      panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 420, y: screen.visibleFrame.minY + 20))
    }
    panel.orderFrontRegardless()
    panels[browser.id] = panel
  }
}
