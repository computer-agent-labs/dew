import AppKit
import DewCore
import ObjectiveC

/// Main window subclass: Esc must not leave full screen (old `.onExitCommand {}` on MainView).
final class MainWindow: NSWindow {
  override func cancelOperation(_ sender: Any?) {}

  // MARK: Cursor rects through a shell motion

  /// What holds the window's cursor rects (AppKit's switch is one bit: one owner keeps it, so a motion's hold ending can't
  /// turn them back on in the middle of a page drag).
  enum CursorRectsHold: Hashable { case motion, drag }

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
  func holdCursorRects(for seconds: TimeInterval) {
    let now = CACurrentMediaTime()
    let until = now + seconds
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
    motionHoldStarted = now   // each new motion starts its own cap (else back-to-back toggles keep the first start)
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
    if now < shellMotionUntil {
      shellMotionUntil = min(max(shellMotionUntil, now + Self.motionHoldTail), shellMotionStarted + Self.motionHoldCap)
      ShellPerfCounters.motion(Self.motionHoldTail)
    }
    guard motionHoldTimer != nil else { return }
    motionHoldUntil = min(max(motionHoldUntil, now + Self.motionHoldTail), motionHoldStarted + Self.motionHoldCap)
  }

  /// The shell is in a motion (from `holdCursorRects` until its layouts stop): `RootHostingView` answers AppKit's
  /// questions from what it last knew. A pointer move or click ends the cursor-rect hold, not this (a pointer move
  /// can't change who takes the keyboard; a click bumps `focusEpoch`).
  var isShellMoving: Bool { CACurrentMediaTime() < shellMotionUntil }
  private var shellMotionUntil: CFTimeInterval = 0
  private var shellMotionStarted: CFTimeInterval = 0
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

  // MARK: Drag regions held through a motion

  /// AppKit rebuilds the window's drag regions (`-[NSWindow _resetDragMargins]`: which parts of the title-bar strip move
  /// the window) whenever the views there change, so on every frame of a shell motion, and each rebuild left the frame's
  /// commit waiting on WindowServer: 116 / 107 ms a side-panel toggle, 46 / 37 a split one.
  /// While the shell moves they're rebuilt once, when it settles, as the cursor rects are; a mouse-down rebuilds them at
  /// once first (`DewApplication.sendEvent`), so a click or a window drag meets the current shape. Installed for
  /// `MainWindow` only, and only if AppKit's method is there and takes nothing; else nothing changes.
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
        guard let main = window as? MainWindow, main.holdsDragRegions else { return false }
        main.dragRegionsStale = true
        return true
      }
      if !held { original(window, selector) }
    }
    class_addMethod(MainWindow.self, selector, imp_implementationWithBlock(block), types)
    resetDragRegions = { original($0, selector) }
  }()

  private static var resetDragRegions: ((NSWindow) -> Void)?
  private var dragRegionsStale = false
  private var dragRegionHoldReleased = false
  private var holdsDragRegions: Bool { isShellMoving && !dragRegionHoldReleased }

  /// A mouse-down: the drag regions are rebuilt now if a motion held them, and not held again until the next motion.
  func releaseDragRegionHold() {
    guard isShellMoving else { return }
    dragRegionHoldReleased = true
    flushDragRegions()
  }

  private func flushDragRegions() {
    guard dragRegionsStale else { return }
    dragRegionsStale = false
    Self.resetDragRegions?(self)
  }

  private static let motionHoldTail: TimeInterval = 0.25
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

  override func sendEvent(_ event: NSEvent) {
    ExitKeyKeeper.noteInput(event, in: self)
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
