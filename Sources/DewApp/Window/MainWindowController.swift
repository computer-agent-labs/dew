import AppKit
import DewCore
import SwiftUI

/// A browser window (AppKit-owned): hidden title bar, custom traffic lights (native ones only in
/// full screen), transparent/opaque=false for focus-mode glass, min 700×400, frame + full-screen persistence, Esc never
/// leaves full screen. One per `AppState`; more of them share the session (`BrowserWindows`).
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
  let app: AppState
  /// The toast stack's layer, beside the root hosting view (`ToastLayer`); nil with `DEW_TOASTS_IN_ROOT=1`.
  private var toastLayer: ToastHostingView?
  /// The command modals' layer with the inactive window's dim, beside the root hosting view under the toasts' layer
  /// (`CommandLayer`); nil with `DEW_COMMAND_LAYER_IN_ROOT=1`.
  private var commandLayer: CommandLayerHostingView?
  /// Peek, the pages' questions and pop-ups, beside the root hosting view under the command layer (`ModalLayer.install`);
  /// nil with `DEW_PEEK_IN_ROOT=1`.
  private var modalLayer: ModalLayerHostingView?
  /// The active window's frame and full screen: where the next launch's first window opens (the other windows are in
  /// `BrowserWindows.savedWindowsKey`).
  static let frameKey = "mainWindowFrame"
  static let fullScreenKey = "mainWindowInitialFullScreen"
  /// The window's frame out of full screen (a new window cascades from it; saved for the next launch).
  private(set) var windowedFrame: NSRect = .zero

  /// While signed out the window is the sign-in card (`SignInModalView`), and it stays the
  /// card through the setup after sign-in (`SetupView`): `Metrics.signInWindowSize`, centred, not resizable, with the
  /// system's stoplights. Signed in and set up, it goes back to `frame` (and full screen) for the browser.
  private struct SignInCard {
    /// Where the window goes once signed in and set up.
    var frame: NSRect
    var fullScreen: Bool
  }
  private var signInCard: SignInCard?
  /// Signed out in full screen: the card shows once the window is out of it.
  private var leavingFullScreenForSignIn = false
  /// Where an animated `place(_:animated:)` is taking the window; a card shown on the way goes back there, not to the
  /// frame it was passing through (still about the card's size right after the card went away).
  private var movingTo: NSRect?
  /// The window is the sign-in (or setup) card.
  var showsSignInCard: Bool { signInCard != nil }

  /// - Parameter frame: where the window opens (fitted to a screen); nil: the active window's last frame
  ///   (`frameKey`), else the main screen.
  init(app: AppState, frame: NSRect? = nil) {
    self.app = app
    MainWindow.installDragRegionHold()
    LaunchMarks.mark("controller.windowStart")
    let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.tabbingMode = .disallowed
    window.isOpaque = false
    window.backgroundColor = .clear
    window.contentMinSize = NSSize(width: Metrics.windowMinSize.width, height: Metrics.windowMinSize.height)
    LaunchMarks.mark("controller.windowMade")
    app.layout.windowCornerRadius = WindowCorners.radius(of: window)
    app.engine.setPictureInPictureCorners(radius: ShellGeometry.pageCornerRadius(windowCornerRadius: app.layout.windowCornerRadius),
                                          continuous: WindowCorners.layerCurve == .continuous)
    window.isMovableByWindowBackground = false
    window.collectionBehavior.insert(.fullScreenPrimary)
    window.title = "Dew"
    window.setStandardButtonsHidden(true)
    window.acceptsResponder = { [weak app] responder in
      guard let app, app.isAnyModalShowing, let responder else { return true }
      // Chromium's CommitPending can focus a replacement renderer without asking CEF's OnSetFocus. A modal owns
      // input until dismissed; web popups and native controls remain eligible because they are not the main panes.
      return app.webArea(containing: responder) == nil
    }

    // While the shell slides, the pages' hidden engine windows stay put and move once after (`setPageWindowMovesHeld`).
    window.shellMotionChanged = { [weak app, weak window] moving in
      guard let app, let window else { return }
      app.engine.setPageWindowMovesHeld(moving, in: window)
    }

    LaunchMarks.mark("root.viewStart")
    let root = RootView()
      .environment(app)
      .environment(app.palette)
      .environment(app.library)
      .sidebarAnimationPolicy(app)
    LaunchMarks.mark("root.rootValueMade")
    let hosting = RootHostingView(rootView: root)
    LaunchMarks.mark("root.hostingMade")
    hosting.sizingOptions = []
    // The window takes its frame first and its content after, so the root's first layout is at the frame it opens at
    // (launch split 2026-11-15: set first, the content was laid out at 1440×900 and again at the saved frame).
    let contentFirst = MainWindowController.launchFrameOld
    if contentFirst {
      window.contentView = hosting
      LaunchMarks.mark("root.viewMade")
    }
    super.init(window: window)
    LaunchMarks.mark("controller.superInit")
    window.delegate = self
    app.window = window
    LaunchMarks.mark("controller.windowSet")
    let saved = frame ?? app.defaults.string(forKey: Self.frameKey).map(NSRectFromString)
    restoreFrame(saved)
    launchFrame = (saved, window.frame)
    LaunchMarks.mark("controller.frameRestored")
    if !contentFirst {
      window.contentView = hosting
      LaunchMarks.mark("root.viewMade")
    }
    // After the content view is in the window (the layer goes in its superview, beside it), in either order.
    toastLayer = ToastLayer.install(above: hosting, app: app)
    // Right above the root, so under the toasts' layer (it went in right above the root first).
    commandLayer = CommandLayer.install(above: hosting, app: app)
    // Right above the root too, so under the command layer (Lazy Search opens over a Peek).
    modalLayer = ModalLayer.install(above: hosting, app: app)
    followSignInGate()
    LaunchMarks.mark("controller.gateFollowed")
  }

  /// The content view first, then the saved frame, as before (`DEW_LAUNCH_FRAME_OLD=1`, read once; measuring arms and
  /// the E2E A/B).
  static let launchFrameOld: Bool = {
    let env = ProcessInfo.processInfo.environment["DEW_LAUNCH_FRAME_OLD"]?.lowercased()
    return env == "1" || env == "true" || env == "yes"
  }()

  /// The frame `init` was given or read from `frameKey` (nil: none, the main screen's), and the one the window took
  /// (fitted to a screen) (E2E).
  private(set) var launchFrame: (saved: NSRect?, frame: NSRect) = (nil, .zero)

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func restoreFrame(_ saved: NSRect?) {
    guard let window else { return }
    if var frame = saved {
      if let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(frame) }) ?? NSScreen.main {
        let visible = screen.visibleFrame
        frame.size.width = min(max(frame.width, Metrics.windowMinSize.width), visible.width)
        frame.size.height = min(max(frame.height, Metrics.windowMinSize.height), visible.height)
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
      }
      window.setFrame(frame, display: false)
    } else if let screen = NSScreen.main {
      window.setFrame(screen.visibleFrame, display: false)
    }
    windowedFrame = window.frame
    app.windowWidth = window.frame.width
    app.layout.updateWindowWidth(window.frame.width)
    fitRightPanelToWindow()
  }

  /// Shows the window key and in front, in full screen when `fullScreen` (nil: as the active window was, `fullScreenKey`).
  /// The sign-in card never is: it enters full screen once signed in.
  func showAndRestoreFullScreen(_ fullScreen: Bool? = nil) {
    guard let window else { return }
    LaunchMarks.mark("window.show")
    LaunchMarks.beforeFirstShow(window)
    window.makeKeyAndOrderFront(nil)
    LaunchMarks.mark("window.shown")
    restoreFullScreen(fullScreen)
  }

  /// Full screen when `fullScreen` (nil: as the active window was), not on the sign-in card. Entering it moves to a Space
  /// of its own.
  func restoreFullScreen(_ fullScreen: Bool? = nil) {
    if let window, signInCard == nil, fullScreen ?? app.defaults.bool(forKey: Self.fullScreenKey),
       !window.styleMask.contains(.fullScreen) {
      window.toggleFullScreen(nil)
    }
  }

  /// Moves the window to `frame` (animated: the card giving way to the browser).
  func place(_ frame: NSRect, animated: Bool = false) {
    guard let window else { return }
    guard animated else {
      window.setFrame(frame, display: true)
      return
    }
    movingTo = frame
    NSAnimationContext.runAnimationGroup { context in
      // motion: as designed — the sign-in card giving way to the browser, the first-launch intro's
      context.duration = 0.5
      context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      window.animator().setFrame(frame, display: true)
    } completionHandler: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        if self.movingTo == frame { self.movingTo = nil }
        // Signed out again while it was moving: the animation ran on past the card's frame.
        self.fitSignInCard()
        // Small-window mode from where the window ended, not from a frame on the way: the card shown and gone again
        // during the move (or a frame set meanwhile) could leave it on from the card-sized frames, the sidebar hidden in
        // a full-sized window until the next resize.
        if self.movingTo == nil, self.signInCard == nil, let window = self.window {
          self.app.layout.updateWindowWidth(window.frame.width)
        }
      }
    }
  }

  /// A window of `contentSize` in the middle of the window's screen.
  func centeredFrame(contentSize: CGSize) -> NSRect {
    guard let window else { return .zero }
    let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size
    guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return NSRect(origin: window.frame.origin, size: size) }
    return NSRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
                  width: size.width, height: size.height)
  }

  // MARK: Signed out and setting up: the card

  /// The card while the sign-in gate is up (`AppState.requiresSignIn`: signed out, or an E2E turning the gate on) or
  /// setup runs (`AppState.onboarding`), from now on.
  private func followSignInGate() {
    updateSignInCard()
    withObservationTracking {
      _ = app.showsWelcomeCard
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, !self.app.isClosed else { return }
        self.followSignInGate()
      }
    }
  }

  private func updateSignInCard() {
    guard let window else { return }
    if app.showsWelcomeCard, signInCard == nil {
      if window.styleMask.contains(.fullScreen) {
        // Out of full screen first (`windowDidExitFullScreen` comes back here).
        guard !leavingFullScreenForSignIn else { return }
        leavingFullScreenForSignIn = true
        window.toggleFullScreen(nil)
        return
      }
      // At launch (not shown yet), as the last launch left it; after a sign-out, as it was.
      let fullScreen = leavingFullScreenForSignIn || (!window.isVisible && app.defaults.bool(forKey: Self.fullScreenKey))
      leavingFullScreenForSignIn = false
      showSignInCard(fullScreen: fullScreen)
    } else if !app.showsWelcomeCard {
      leavingFullScreenForSignIn = false
      if let card = signInCard { hideSignInCard(card) }
    }
  }

  private func showSignInCard(fullScreen: Bool) {
    guard let window = window as? MainWindow else { return }
    signInCard = SignInCard(frame: movingTo ?? window.frame, fullScreen: fullScreen)
    // Not resizable and not full-screen capable: the zoom light shows greyed out (`.fullScreenNone` would hide it).
    window.styleMask.remove(.resizable)
    window.collectionBehavior.remove(.fullScreenPrimary)
    window.setStandardButtonsHidden(false)
    window.setFrame(centeredFrame(contentSize: Metrics.signInWindowSize), display: true)
    setMovableByBackground(true)
    app.layout.windowCornerRadius = WindowCorners.radius(of: window)
  }

  /// The root and the layers beside it (the command layer with the modals' backdrop, `ModalBackdropNSView`, and the
  /// modal layer, whose modals go on sign-out) are laid out first, so the views dropped on sign-out are out of the
  /// window before the flag changes: a hosting view that heard of the flag after losing its graph crashed
  /// (EXC_BAD_ACCESS in `AG::Graph::value_set_internal`). Setting the flag earlier doesn't help: the update may have
  /// run before `followSignInGate`'s task.
  private func setMovableByBackground(_ movable: Bool) {
    guard let window else { return }
    window.contentView?.layoutSubtreeIfNeeded()
    commandLayer?.layoutSubtreeIfNeeded()
    modalLayer?.layoutSubtreeIfNeeded()
    window.isMovableByWindowBackground = movable
  }

  /// The card's size again, if something else moved the window.
  private func fitSignInCard() {
    guard signInCard != nil, let window, window.frame.size != centeredFrame(contentSize: Metrics.signInWindowSize).size else { return }
    window.setFrame(centeredFrame(contentSize: Metrics.signInWindowSize), display: true)
  }

  private func hideSignInCard(_ card: SignInCard) {
    guard let window = window as? MainWindow else { return }
    signInCard = nil
    window.styleMask.insert(.resizable)
    window.collectionBehavior.insert(.fullScreenPrimary)
    window.setStandardButtonsHidden(true)
    setMovableByBackground(false)
    app.layout.windowCornerRadius = WindowCorners.radius(of: window)
    // Small-window mode as for the frame it goes back to: a frame it passed through since the card showed (an animated
    // move cut short by a sign-out) may have turned it on, and none of the card's frames turn it off.
    app.layout.updateWindowWidth(card.frame.width)
    if card.fullScreen {
      window.setFrame(card.frame, display: true)
      window.toggleFullScreen(nil)
    } else {
      place(card.frame, animated: window.isVisible)
    }
  }

  /// It became the active window: its frame and full screen are the ones the next launch's first window takes.
  func windowBecameActive() {
    guard let window else { return }
    saveFrame()
    // In full screen too: the frame it leaves full screen to.
    app.defaults.set(NSStringFromRect(windowedFrame), forKey: Self.frameKey)
    app.defaults.set(window.styleMask.contains(.fullScreen), forKey: Self.fullScreenKey)
  }

  /// Re-fits an open side panel to the window without the shell's split-screen animation (`RootView`): during a live
  /// resize it follows the window's edge instead of trailing it on a spring.
  private func fitRightPanelToWindow() {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { app.rightPanel.fitToWindow() }
  }

  private func saveFrame() {
    // The sign-in card's frame isn't the window's: it keeps the one it goes back to.
    guard let window, !window.styleMask.contains(.fullScreen), signInCard == nil else { return }
    windowedFrame = window.frame
    guard app.isActiveWindow else { return }
    app.defaults.set(NSStringFromRect(window.frame), forKey: Self.frameKey)
  }

  // MARK: NSWindowDelegate

  func windowDidResize(_ notification: Notification) {
    guard let window else { return }
    if let content = window.contentView {
      toastLayer?.frame = content.frame
      commandLayer?.frame = content.frame
      modalLayer?.frame = content.frame
    }
    app.windowWidth = window.frame.width
    // Not the sign-in card's frame (940 pt): it isn't a small window the person chose. Taken for one, it hid the sidebar
    // and saved it hidden, so the window the person signed in to had no sidebar.
    if signInCard == nil { app.layout.updateWindowWidth(window.frame.width) }
    fitRightPanelToWindow()
    saveFrame()
  }

  func windowDidMove(_ notification: Notification) { saveFrame() }

  func windowWillEnterFullScreen(_ notification: Notification) {
    (window as? MainWindow)?.setStandardButtonsHidden(false)
    app.isFullScreen = true
    if app.isActiveWindow { app.defaults.set(true, forKey: Self.fullScreenKey) }
  }

  /// macOS gave up an entry it announced (⌃⌘F again while the window was still leaving full screen): back to what
  /// `windowWillEnterFullScreen` changed, or the window stays windowed with the app's full-screen look (no stoplights
  /// of its own, the system's shown, a solid frame) and the next launch opens in full screen.
  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    (window as? MainWindow)?.setStandardButtonsHidden(true)
    app.isFullScreen = false
    app.layout.shiftTopBar = false
    if app.isActiveWindow { app.defaults.set(false, forKey: Self.fullScreenKey) }
  }

  /// The system's green button again: without it the title bar macOS slides down in full screen has only the red and
  /// the grey one, so nothing there leaves full screen. The cause was `windowWillEnterFullScreen` missing the
  /// button while a fig light's was in the window (`titleBarZoomButton`); this stays as a second chance.
  func windowDidEnterFullScreen(_ notification: Notification) {
    (window as? MainWindow)?.setStandardButtonsHidden(false)
  }

  func windowWillExitFullScreen(_ notification: Notification) {
    app.layout.shiftTopBar = false
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    (window as? MainWindow)?.setStandardButtonsHidden(true)
    app.isFullScreen = false
    // Shifted during the exit's animation (the pointer still at the top): a docked layout would stay down.
    app.layout.shiftTopBar = false
    // Left for the sign-in card: the next launch still opens in full screen once signed in.
    if app.isActiveWindow, !leavingFullScreenForSignIn { app.defaults.set(false, forKey: Self.fullScreenKey) }
    if leavingFullScreenForSignIn { updateSignInCard() }
  }

  func windowWillClose(_ notification: Notification) {
    // Its views hold the window's state, as the content view's do (`AccountSwitch`).
    toastLayer?.removeFromSuperview()
    toastLayer = nil
    commandLayer?.removeFromSuperview()
    commandLayer = nil
    modalLayer?.removeFromSuperview()
    modalLayer = nil
    if app.isActiveWindow { app.extensions?.mainWindowWillClose() }
    app.services.windows.windowWillClose(app)
  }

  func windowDidBecomeKey(_ notification: Notification) {
    app.isKeyWindow = true
    app.services.windows.activate(app)
    // Back from a mini-window (or another app's window): its page is the active tab again, for extensions.
    app.activateFocusedPage()
    app.windowBecameKey()
  }

  func windowDidResignKey(_ notification: Notification) { app.isKeyWindow = false }

  var isActiveWindow: Bool { app.isActiveWindow }
}

/// Main window subclass: Esc must not leave full screen (old `.onExitCommand {}` on MainView).
final class MainWindow: NSWindow {
  override func cancelOperation(_ sender: Any?) {}

  // MARK: Cursor rects through a shell motion

  /// What holds the window's cursor rects (AppKit's switch is one bit: one owner keeps it, so a motion's hold ending can't
  /// turn them back on in the middle of a page drag).
  enum CursorRectsHold: Hashable { case motion, drag, strip }

  /// Turns `reason`'s hold on or off: cursor rects go off with the first hold (if they were on) and come back, rebuilt once,
  /// with the last.
  func setCursorRectsHold(_ reason: CursorRectsHold, _ on: Bool) {
    if on { cursorRectsHolds.insert(reason) } else { cursorRectsHolds.remove(reason) }
    if !cursorRectsHolds.isEmpty, !cursorRectsOffByHold, areCursorRectsEnabled {
      disableCursorRects()
      cursorRectsOffByHold = true
    } else if cursorRectsHolds.isEmpty, cursorRectsOffByHold {
      cursorRectsOffByHold = false
      enableCursorRects()
      resetCursorRects()
      if ShellPerfCounters.enabled { ShellPerfCounters.touch() }
    }
  }

  private var cursorRectsHolds: Set<CursorRectsHold> = []
  private var cursorRectsOffByHold = false

  /// While the shell moves (sidebar, focus mode, split screen, side panel), cursor rects stay as they were and are rebuilt
  /// once it has settled. Every frame of a motion rebuilds the window's cursor rects (SwiftUI's `pointerStyle`,
  /// `TopBarTrackingNSView`'s pointing hand, the page's own) under a still pointer, and AppKit posted itself a cursor
  /// update each time, whose routing asks WindowServer which window is under the pointer: a quarter to a third of the main
  /// thread's time in split screen, side panel and sidebar toggles (shell-perf profile, 2026-11-09). Only the
  /// pointer's shape waits, and only while the pointer stays still: a real move or click ends the hold at once
  /// (`DewApplication.sendEvent`).
  /// `tail`: how long after a root layout the motion still counts as moving (`noteShellLayout`); with several motions at
  /// once, the longest one's.
  func holdCursorRects(for seconds: TimeInterval, tail: TimeInterval = MainWindow.motionHoldTail) {
    let now = CACurrentMediaTime()
    let until = now + seconds
    shellMotionTail = now >= shellMotionUntil ? tail : max(shellMotionTail, tail)
    // The shell's motion (`isShellMoving`): pointer input doesn't end it, only its settling does.
    if until > shellMotionUntil {
      let starting = now >= shellMotionUntil
      shellMotionStarted = now
      shellMotionUntil = until
      scheduleShellMotionCheck(in: seconds)
      // A new motion holds the drag regions again, also one that extends a motion a click released them in.
      dragRegionHoldReleased = false
      if starting { shellMotionChanged?(true) }
    }
    guard until > motionHoldUntil else { return }
    motionHoldStarted = now   // each new motion starts its own cap (back-to-back toggles kept the first start)
    motionHoldUntil = until
    setCursorRectsHold(.motion, true)
    ShellPerfCounters.motion(seconds)   // perf runs wait for the rebuild too
    scheduleMotionHoldCheck(in: seconds)
  }

  /// The shell is moving while it lays out: on a busy Mac slow frames can push a motion past the first guess, so each
  /// root layout during a motion keeps it, and its cursor-rect hold, a little longer (at most `motionHoldCap` from the
  /// motion's start).
  func noteShellLayout() {
    let now = CACurrentMediaTime()
    let tail = shellMotionTail
    if now < shellMotionUntil {
      shellMotionUntil = min(max(shellMotionUntil, now + tail), shellMotionStarted + Self.motionHoldCap)
      ShellPerfCounters.motion(tail)
    }
    guard motionHoldTimer != nil else { return }
    motionHoldUntil = min(max(motionHoldUntil, now + tail), motionHoldStarted + Self.motionHoldCap)
  }

  /// A focus-mode toggle's hold: slowSmooth's own end (0.6 s, as `RootView` says), then as long as the shell lays out,
  /// with a short tail after each layout. The motion's last frame ends it, not a guess: the old first guess, 1.4 s,
  /// came before the hold followed the layouts (c2e7162b7) and kept the shell "moving" ~0.8 s after the screen had
  /// stopped (nothing changes on screen then; the pointer's shape, the title bar's drag regions, the pages' hidden
  /// engine windows and their top-colour capture all waited for it). A 0.1 s tail lets a frame up to 0.1 s late through
  /// on a busy Mac; a later one only rebuilds the cursor rects early (a cost, never a look). `DEW_FOCUS_SETTLE_OLD=1`:
  /// the old 1.4 s guess and 0.25 s tail.
  static let focusSettlesOld = ProcessInfo.processInfo.environment["DEW_FOCUS_SETTLE_OLD"] == "1"
  static let focusMotionHold: TimeInterval = focusSettlesOld ? 1.4 : 0.6
  static let focusMotionTail: TimeInterval = focusSettlesOld ? motionHoldTail : 0.1

  /// The shell is in a motion (from `holdCursorRects` until its layouts stop): `RootHostingView` answers AppKit's
  /// questions from what it last knew. A pointer move or click ends the cursor-rect hold, not this (a pointer
  /// move can't change who takes the keyboard; a click bumps `focusEpoch`).
  var isShellMoving: Bool { CACurrentMediaTime() < shellMotionUntil }
  private var shellMotionUntil: CFTimeInterval = 0
  private var shellMotionStarted: CFTimeInterval = 0
  private var shellMotionTail: TimeInterval = MainWindow.motionHoldTail
  private var shellMotionTimer: Timer?

  /// The shell started (true) or stopped (false) moving: the controller holds the pages' engine windows still for it
  /// (`BrowserEngine.setPageWindowMovesHeld`).
  var shellMotionChanged: ((Bool) -> Void)?

  private func scheduleShellMotionCheck(in seconds: TimeInterval) {
    shellMotionTimer?.invalidate()
    let timer = Timer(timeInterval: max(0.01, seconds), repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let left = self.shellMotionUntil - CACurrentMediaTime()
        if left > 0.01 { self.scheduleShellMotionCheck(in: left) } else { self.endShellMotion() }
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    shellMotionTimer = timer
  }

  private func endShellMotion() {
    guard shellMotionTimer != nil else { return }
    shellMotionTimer?.invalidate()
    shellMotionTimer = nil
    shellMotionUntil = 0
    flushDragRegions()
    shellMotionChanged?(false)
  }

  // MARK: Drag regions held through a motion, and coalesced at rest

  /// AppKit rebuilds the window's drag regions (`-[NSWindow _resetDragMargins]`: which parts of the title-bar strip move
  /// the window) whenever the views there change, so on every frame of a shell motion, and each rebuild left the frame's
  /// commit waiting on WindowServer: 116 / 107 ms a side-panel toggle, 46 / 37 a split one (shell-perf).
  /// While the shell moves they're rebuilt once, when it settles, as the cursor rects are. At rest a rebuild asked for in a
  /// turn runs once, after that turn's Core Animation commit (`scheduleDragRegionFlush`): a workspace switch asked ~1.8
  /// times inside its turn, ~15 ms before its first frame (perf-sidebar-switch `drag.regions`). Either way a mouse-down rebuilds them at once first (`DewApplication.sendEvent`),
  /// so a click or a window drag meets the current shape. Installed for `MainWindow` only, and only if AppKit's method is
  /// there and takes nothing; else nothing changes. `--drag-regions-sync` rebuilds at rest at once, as before.
  static func installDragRegionHold() {
    _ = dragRegionHook
  }

  private static let dragRegionHook: Void = {
    let selector = NSSelectorFromString("_resetDragMargins")
    guard let method = class_getInstanceMethod(NSWindow.self, selector), method_getNumberOfArguments(method) == 2,
          let types = method_getTypeEncoding(method), types.pointee == CChar(UInt8(ascii: "v")) else { return }
    typealias Reset = @convention(c) (NSWindow, Selector) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Reset.self)
    let block: @convention(block) (NSWindow) -> Void = { window in
      let held = MainActor.assumeIsolated { () -> Bool in
        guard let main = window as? MainWindow else { return false }
        if main.holdsDragRegions {
          main.dragRegionsStale = true
          return true
        }
        guard !MainWindow.dragRegionsSyncAtRest else { return false }
        main.dragRegionsStale = true
        main.scheduleDragRegionFlush()
        return true
      }
      if !held { MainActor.assumeIsolated { MainWindow.timedDragRegionReset(window, atOnce: true) } }
    }
    class_addMethod(MainWindow.self, selector, imp_implementationWithBlock(block), types)
    resetDragRegions = { original($0, selector) }
  }()

  private static var resetDragRegions: ((NSWindow) -> Void)?
  /// At rest, rebuild the drag regions at once when AppKit asks, as before (`--drag-regions-sync` or
  /// `DEW_DRAG_REGIONS_SYNC=1`; measuring arms and the E2E A/B).
  static var dragRegionsSyncAtRest: Bool = {
    let info = ProcessInfo.processInfo
    if info.arguments.contains("--drag-regions-sync") { return true }
    let env = info.environment["DEW_DRAG_REGIONS_SYNC"]?.lowercased()
    return env == "1" || env == "true" || env == "yes"
  }()
  private var dragRegionsStale = false
  /// Asked for and not rebuilt yet (E2E).
  var dragRegionsAreStale: Bool { dragRegionsStale }
  /// AppKit's own rebuilds of the drag regions so far, and those done at once when AppKit asked (E2E).
  private(set) static var dragRegionRebuilds = 0
  private(set) static var dragRegionRebuildsAtOnce = 0
  private var dragRegionHoldReleased = false
  private var holdsDragRegions: Bool { (isShellMoving && !dragRegionHoldReleased) || sheetHoldsDragRegions }

  /// The Workspaces sheet is up over the window: its drag regions are rebuilt when it goes, not on each frame its strip
  /// scrolls. Each rebuild asks the root hosting view whether it takes the keyboard, and SwiftUI answers by walking the
  /// focus order of every row the sheet has drawn: about a quarter of the main thread while the strip scrolled on 21
  /// workspaces and 1,714 pages (wso-speed profile, 2026-11-16). A mouse-down still rebuilds them first, so a click or a
  /// window drag meets the current shape. When it goes they're rebuilt after that turn's commit, not in its frame.
  var sheetHoldsDragRegions = false {
    didSet { if oldValue, !sheetHoldsDragRegions, dragRegionsStale { scheduleDragRegionFlush() } }
  }
  private var dragRegionFlush: CFRunLoopObserver?

  /// One AppKit rebuild, timed as a switch part (`drag.regions`).
  private static func timedDragRegionReset(_ window: NSWindow, atOnce: Bool = false) {
    guard let reset = resetDragRegions else { return }
    let t0 = CACurrentMediaTime()
    reset(window)
    dragRegionRebuilds += 1
    if atOnce { dragRegionRebuildsAtOnce += 1 }
    // Before the frame (`drag.regions`), or after it, at a motion's end or on a click (`drag.regions.after`).
    SwitchCost.add(atOnce ? "drag.regions" : "drag.regions.after", ms: (CACurrentMediaTime() - t0) * 1000)
  }

  /// At rest: the stale regions are rebuilt once, when the main run loop is about to wait after this turn's Core Animation
  /// commit (2,000,000), the after-commit engine sync (2,000,001) and a switch's timing (`SwitchCost`, 3,000,000), so not
  /// before the turn's frame. Asked for inside that pass (AppKit's layout in the commit), the observer misses it: the run
  /// loop is woken so the next pass rebuilds them, rather than whenever something else wakes it (an arm made before the
  /// loop waits costs one empty pass more, accepted). A motion starting meanwhile keeps them held until it settles.
  private func scheduleDragRegionFlush() {
    guard dragRegionFlush == nil else { return }
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 4_000_000) {
      [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.dragRegionFlush = nil
        if !self.holdsDragRegions { self.flushDragRegions() }
      }
    }
    guard let observer else {
      flushDragRegions()
      return
    }
    dragRegionFlush = observer
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }

  /// A mouse-down: the drag regions are rebuilt now if they're stale (held by a motion, or waiting for the turn's end at
  /// rest), and a motion's hold doesn't take them again until the next motion.
  func releaseDragRegionHold() {
    if isShellMoving { dragRegionHoldReleased = true }
    flushDragRegions()
  }

  private func flushDragRegions() {
    guard dragRegionsStale else { return }
    dragRegionsStale = false
    Self.timedDragRegionReset(self)
  }

  static let motionHoldTail: TimeInterval = 0.25
  private static let motionHoldCap: TimeInterval = 3
  private var motionHoldStarted: CFTimeInterval = 0

  private func scheduleMotionHoldCheck(in seconds: TimeInterval) {
    motionHoldTimer?.invalidate()
    let timer = Timer(timeInterval: max(0.01, seconds), repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let left = self.motionHoldUntil - CACurrentMediaTime()
        if left > 0.01 { self.scheduleMotionHoldCheck(in: left) } else { self.endMotionCursorHold() }
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    motionHoldTimer = timer
  }

  /// The motion's hold ends now (its time is up, or the person moved the pointer or clicked).
  func endMotionCursorHold() {
    guard motionHoldTimer != nil else { return }
    motionHoldTimer?.invalidate()
    motionHoldTimer = nil
    motionHoldUntil = 0
    setCursorRectsHold(.motion, false)
  }

  private var motionHoldUntil: CFTimeInterval = 0
  private var motionHoldTimer: Timer?

  override func close() {
    endMotionCursorHold()
    endShellMotion()
    super.close()
  }

  /// In a switch's turn, the window's layout and display passes are its parts `window.layout` and `window.display`
  /// (`SwitchCost`): with SwiftUI's own update, what the turn's observers spend.
  override func layoutIfNeeded() {
    guard SwitchCost.isTurnOpen else { return super.layoutIfNeeded() }
    let timing = SwitchCost.start("window.layout")
    super.layoutIfNeeded()
    timing.finish()
  }

  override func displayIfNeeded() {
    guard SwitchCost.isTurnOpen else { return super.displayIfNeeded() }
    let timing = SwitchCost.start("window.display")
    super.displayIfNeeded()
    timing.finish()
  }

  override func invalidateCursorRects(for view: NSView) {
    if ShellPerfCounters.enabled { ShellPerfCounters.cursorRectInvalidations += 1 }
    super.invalidateCursorRects(for: view)
  }

  var acceptsResponder: ((NSResponder?) -> Bool)?

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    guard acceptsResponder?(responder) != false else { return false }
    noteFocusInput()
    return super.makeFirstResponder(responder)
  }

  /// Bumped by each key press, click and first-responder change: what can take the keyboard may differ after one, so the
  /// root view asks SwiftUI again rather than answer from its motion cache (`RootHostingView.acceptsFirstResponder`).
  private(set) var focusEpoch = 0
  func noteFocusInput() { focusEpoch &+= 1 }

  /// Key events the local monitors missed go through the keyboard pipeline here (`KeyboardMonitor.handleWindowKeyEvent`);
  /// returns the event to deliver, nil = consumed.
  var keyEventFallback: (@MainActor (NSEvent) -> NSEvent?)?

  // Pointer action: none — a right-click makes its window key first, for its menu; its mouse moves skip another window's view
  override func sendEvent(_ event: NSEvent) {
    ExitKeyKeeper.noteInput(event, in: self)
    // An AppKit popover's focused view (a text field's editor, SwiftUI's key view) is this window's first responder too,
    // and with mouse moves on (`EdgeReveal.install`) this window sends its own moves there, in its coordinates. SwiftUI
    // in the popover reads them as its own window's: in the sidebar's "+" menu, then such a popover, hover landed 43 pt
    // above the pointer (the popover's window 43 pt above this one's bottom; 2026-11-17). DewPopover's panels
    // don't lend their first responder; this keeps any view that does safe. For such a move, mouse moves are off while
    // it's handled: this window's tracking areas still get it (its own hover, the "+"'s held hand), the first
    // responder in the other window doesn't. Dropping the move instead took the hand away (real cursor, 2026-11-17).
    if event.type == .mouseMoved, acceptsMouseMovedEvents, let responder = firstResponder,
       let elsewhere = (responder as? NSView)?.window ?? responder as? NSWindow, elsewhere !== self {
      acceptsMouseMovedEvents = false
      defer { acceptsMouseMovedEvents = true }
      return super.sendEvent(event)
    }
    // More windows: a right-click here (a page's or a row's menu) while another browser window is key (or a mini-window,
    // and this one isn't the active one) makes this one key and active first (a right-click alone doesn't), so what the
    // menu does acts on this window.
    if !isKeyWindow, NSApp.keyWindow is MainWindow || (windowController as? MainWindowController)?.isActiveWindow == false,
       event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
      makeKeyAndOrderFront(nil)
    }
    guard event.type == .keyDown || event.type == .keyUp, let fallback = keyEventFallback else { return super.sendEvent(event) }
    if let event = fallback(event) { super.sendEvent(event) }
  }

  /// Edit ▸ Undo / ⌘Z: text views and web content earlier in the responder chain keep their own undo; past them the
  /// action must reach `AppDelegate.undo(_:)` (Dew undo stack) instead of NSWindow's empty undo manager.
  override func responds(to aSelector: Selector!) -> Bool {
    if aSelector == Selector(("undo:")) || aSelector == Selector(("redo:")) { return false }
    return super.responds(to: aSelector)
  }
  override var canBecomeKey: Bool { true }

  /// The root's layout passes up to the window's first frame, with the size each ran at and its time (E2E: one pass, at
  /// the frame it opens at; `MainWindowController.init`). The frame comes first and the content after, so nothing lays
  /// the root out before the window is ordered in: its first pass is in the display of the turn it is ordered in. Passes
  /// are counted until that turn's Core Animation commit (2,000,000) is done. Ordered in inside a pass's waiting callouts
  /// (no caller does: the first window shows in `didFinishLaunching`, others from events or tasks), the next pass's commit
  /// would end the count, taking in that frame too.
  private(set) var rootLayoutsToFirstFrame: [(size: CGSize, ms: Double)] = []
  /// The turn the window was first ordered in has committed its frame (E2E waits for it).
  private(set) var firstFrameCommitted = false
  private var firstFrameObserver: CFRunLoopObserver?

  func noteRootLayoutToFirstFrame(size: CGSize, ms: Double) {
    guard !firstFrameCommitted else { return }
    rootLayoutsToFirstFrame.append((size, ms))
    if isVisible { armFirstFrameEnd() }
  }

  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(place, relativeTo: otherWin)
    if place != .out, isVisible { armFirstFrameEnd() }
  }

  private func armFirstFrameEnd() {
    guard !firstFrameCommitted, firstFrameObserver == nil else { return }
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 2_000_100) {
      [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.firstFrameCommitted = true
        self.firstFrameObserver = nil
      }
    }
    guard let observer else { return }
    firstFrameObserver = observer
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  /// Held back while a mini-window from ⌥⌘N's bar comes forward (`MiniWindowRegistry.requestActivation(on:)`).
  var heldForMiniWindow = false
  override var canBecomeMain: Bool { !heldForMiniWindow }
}

extension NSWindow {
  /// The title bar's zoom button. While a fig light's button is in the window (`NativeZoomButtonNSView`),
  /// `standardWindowButton(.zoomButton)` answers with that one instead.
  var titleBarZoomButton: NSButton? {
    guard let zoom = standardWindowButton(.zoomButton) else { return nil }
    return standardWindowButton(.closeButton)?.superview?.subviews.first { type(of: $0) == type(of: zoom) } as? NSButton ?? zoom
  }

  func setStandardButtonsHidden(_ hidden: Bool) {
    for button in [standardWindowButton(.closeButton), standardWindowButton(.miniaturizeButton), titleBarZoomButton] {
      button?.isHidden = hidden
    }
  }
}

/// The window's root SwiftUI host; counts its layout passes for the perf harness (`SidebarCellCounters`).
final class RootHostingView<Content: View>: NSHostingView<Content> {

  override func layout() {
    let launchFirst = LaunchMarks.isOn && !LaunchMarks.rootDone
    if launchFirst { LaunchMarks.mark("root.firstLayoutStart") }
    let t0 = CACurrentMediaTime()
    super.layout()
    let ms = (CACurrentMediaTime() - t0) * 1000
    SidebarCellCounters.rootLayouts += 1
    SidebarCellCounters.rootLayoutMs += ms
    SwitchCost.add("layout.root", ms: ms)
    #if DEW_MAX_GLASS_LAB
    MaxGlassCloseTrace.layout(ms: ms)
    #endif
    if launchFirst { LaunchMarks.rootLaidOut() }
    if ShellPerfCounters.enabled { ShellPerfCounters.touch() }
    let main = window as? MainWindow
    main?.noteRootLayoutToFirstFrame(size: bounds.size, ms: ms)
    main?.noteShellLayout()
  }

  /// While the shell moves, the answer SwiftUI last gave: AppKit asks on every frame (rebuilding the window's drag regions,
  /// for each view in the title-bar strip) and SwiftUI answers by walking the whole focus tree, 10-27 ms a sidebar or
  /// focus-mode toggle on a real profile (shell-perf profile, 2026-11-10). The answer is kept only within a motion
  /// and until the next key press, click or first-responder change (`MainWindow.focusEpoch`), which can change what takes
  /// the keyboard; at rest it asks SwiftUI every time, as before.
  override var acceptsFirstResponder: Bool {
    let main = window as? MainWindow
    if let main, main.isShellMoving, let last = lastAcceptsFirstResponder, last.epoch == main.focusEpoch {
      return last.answer
    }
    let answer = super.acceptsFirstResponder
    lastAcceptsFirstResponder = (answer, main?.focusEpoch ?? 0)
    return answer
  }

  private var lastAcceptsFirstResponder: (answer: Bool, epoch: Int)?
}
