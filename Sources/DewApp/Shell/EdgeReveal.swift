import AppKit
import DewCore
import SwiftUI

/// Hover-reveal of the floating sidebar and the floating top bar, driven by one local
/// `mouseMoved` monitor on the main window (positions come from the events; `NSEvent.mouseLocation` only for the
/// sidebar's `mouseExited`, see `livePointer`).
///
/// Sidebar: pointer within 1 pt of the left edge → reveal after it rests 50 ms (re-armed on every move) or 0.5 s at
/// most (the panel over the page, `SidebarContainer`); leaving the revealed panel hides it after 0.1 s; > 200 pt left of the window or outside top/right/bottom hides
/// immediately. Top bar: pointer at the top edge → reveal after 40 ms; leaving the bar hides after 0.2 s (0.3 s on notched
/// screens). Cancelled delays never fire (unlike a bare `try? Task.sleep`).
@MainActor
final class EdgeRevealController {
  unowned let app: AppState
  weak var window: NSWindow?
  private var monitor: Any?
  private var restTask: Task<Void, Never>?
  private var maxTask: Task<Void, Never>?
  private var hideTask: Task<Void, Never>?
  private var topRevealTask: Task<Void, Never>?
  private var topHideTask: Task<Void, Never>?
  private(set) var revealedByHover = false
  /// Where the pointer is now, in `window`'s coordinates, for a `mouseExited` while the sidebar reveal is pending or
  /// the hover owns the panel. A tracking area's exit can be handled after a later move and carry an older position (a
  /// trace of quick out-and-backs: about one exit in ten, up to 170 pt off). Taken as is, one away from the edge would
  /// cancel a pending reveal with the pointer already resting at the edge, or one over the panel the hide with the
  /// pointer already past it, and nothing moves afterwards to put it right (the sidebar stayed in: 69 of 200 quick
  /// out-and-backs for a robot on the real cursor). Exits still count: going straight from the panel onto another app's
  /// window or the menu bar sends no move. E2E launches post moves without moving the hardware cursor (`E2EInput`), so
  /// they use the last move instead (nil).
  private func livePointer(in window: NSWindow) -> NSPoint? {
    Self.syntheticInput ? nil : window.convertPoint(fromScreen: NSEvent.mouseLocation)
  }
  private static let syntheticInput = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--e2e") }
  /// The last `mouseMoved` in the window, in its coordinates.
  private var lastMove: NSPoint?

  init(app: AppState) { self.app = app }

  /// The window closed: its monitor goes.
  func uninstall() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    window = nil
  }

  func install(on window: NSWindow) {
    self.window = window
    window.acceptsMouseMovedEvents = true
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseExited]) { [weak self] event in
      nonisolated(unsafe) let e = event
      MainActor.assumeIsolated { self?.handle(e) }
      return event
    }
  }

  private var layout: LayoutState { app.layout }

  private func handle(_ event: NSEvent) {
    guard let window, window.isKeyWindow, !app.sidebar.isDragging else { return }
    guard event.window === window else { return }
    let p = event.locationInWindow
    let size = window.frame.size
    if event.type == .mouseExited {
      if restTask != nil || maxTask != nil || revealedByHover, let now = livePointer(in: window) ?? lastMove {
        handleSidebar(x: now.x, yFromTop: size.height - now.y, size: size)
      }
    } else {
      lastMove = p
      handleSidebar(x: p.x, yFromTop: size.height - p.y, size: size)
    }
    handleTopBar(yFromTop: size.height - p.y, size: size)
  }

  // MARK: Sidebar

  private func handleSidebar(x: CGFloat, yFromTop: CGFloat, size: CGSize) {
    guard layout.leftPanelFloatingEnabled else { cancelSidebarTimers(); return }
    let inside = yFromTop >= 0 && yFromTop <= size.height
    if !layout.showLeftPanel {
      if x <= 1 && x >= -200 && inside {
        restTask?.cancel()
        restTask = delayed(.milliseconds(50)) { [weak self] in self?.reveal() }
        if maxTask == nil { maxTask = delayed(.milliseconds(500)) { [weak self] in self?.reveal() } }
      } else {
        cancelSidebarTimers()
      }
      return
    }
    guard revealedByHover else { return }
    // The panel, and the gap between it and the window's edge (`ShellGeometry.sidebarPanel`).
    let overPanel = x >= 0 && x <= ShellGeometry.floatingSidebarPanelMaxX(sidebarWidth: layout.savedLeftPanelWidth) && inside
    if x < -200 || !inside || x > size.width {
      hide()
    } else if overPanel || x <= 1 {
      hideTask?.cancel()
      hideTask = nil
    } else if hideTask == nil, !layout.showingLeftPanelPopover {
      hideTask = delayed(.milliseconds(100)) { [weak self] in self?.hide() }
    }
  }

  private func reveal() {
    cancelSidebarTimers()
    guard layout.leftPanelFloatingEnabled, !layout.showLeftPanel else { return }
    revealedByHover = true
    withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
    app.updateMouseShield()
  }

  private func hide() {
    hideTask?.cancel()
    hideTask = nil
    guard revealedByHover, layout.leftPanelFloatingEnabled else { revealedByHover = false; return }
    revealedByHover = false
    withAppAnimation(.fastSnap) { layout.showLeftPanel = false }
    app.updateMouseShield()
  }

  private func cancelSidebarTimers() {
    restTask?.cancel(); restTask = nil
    maxTask?.cancel(); maxTask = nil
  }

  // MARK: Top bar

  private var shiftTask: Task<Void, Never>?

  /// Full screen: when the pointer reaches the menu-bar zone, push the bar down 30 pt (notch) / 52 pt; un-shift at ≥ 28 /
  /// ≥ 98 pt below the top (immediately at ≥ 180). A docked bar moves too, not just a floating one,
  /// or it would be left under the menu bar and the title bar macOS slides down with it (report, 2026-10-30); it
  /// takes the sidebar and the pages with it (`ShellGeometry`).
  private func handleMenuBarShift(yFromTop: CGFloat, hasNotch: Bool) {
    guard app.isFullScreen else {
      if layout.shiftTopBar { layout.shiftTopBar = false }
      return
    }
    if !layout.shiftTopBar {
      if yFromTop <= 1 {
        if hasNotch {
          withAppAnimation(.linear(duration: 0.1)) { layout.shiftTopBar = true }
        } else if shiftTask == nil {
          shiftTask = delayed(.milliseconds(50)) { [weak self] in
            self?.shiftTask = nil
            // Out of full screen meanwhile (⌃⌘F at the top): a docked layout would stay shifted.
            guard self?.app.isFullScreen == true else { return }
            withAppAnimation(.linear(duration: 0.1)) { self?.layout.shiftTopBar = true }
          }
        }
      } else {
        shiftTask?.cancel(); shiftTask = nil
      }
    } else if yFromTop >= 180 || yFromTop >= (hasNotch ? 28 : 98) + ShellGeometry.topBarHeight {
      layout.shiftTopBar = false
    }
  }

  private func handleTopBar(yFromTop: CGFloat, size: CGSize) {
    let hasNotch = (window?.screen?.safeAreaInsets.top ?? 0) > 0
    handleMenuBarShift(yFromTop: yFromTop, hasNotch: hasNotch)
    guard layout.topBarFloating else { return }
    if !layout.showTopBar {
      if yFromTop <= 1 + layout.shiftTopBarAmount(hasNotch: hasNotch) {
        if topRevealTask == nil {
          topRevealTask = delayed(.milliseconds(40)) { [weak self] in
            self?.topRevealTask = nil
            withAppAnimation(.fastSnap) { self?.layout.showTopBar = true }
          }
        }
      } else {
        topRevealTask?.cancel(); topRevealTask = nil
      }
    } else {
      if yFromTop > ShellGeometry.topBarHeight + layout.shiftTopBarAmount(hasNotch: hasNotch) {
        if topHideTask == nil {
          topHideTask = delayed(hasNotch ? .milliseconds(300) : .milliseconds(200)) { [weak self] in
            self?.topHideTask = nil
            withAppAnimation(.fastSnap) { self?.layout.showTopBar = false }
          }
        }
      } else {
        topHideTask?.cancel(); topHideTask = nil
      }
    }
  }

  private func delayed(_ d: Duration, _ action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
    Task { @MainActor in
      do { try await Task.sleep(for: d) } catch { return }
      // Cancelled after the sleep ended but before this ran (a busy main thread: the pointer left the edge meanwhile):
      // a reveal now would leave the sidebar out with the pointer elsewhere until the pointer moves again.
      guard !Task.isCancelled else { return }
      action()
    }
  }
}

extension AppState {
  /// Pages under the revealed floating sidebar's panel or a modal don't get hover events (old `_ignoresMouseMoveEvents`).
  func updateMouseShield() {
    let covered = (layout.leftPanelFloatingEnabled && layout.showLeftPanel) || isAnyModalShowing
    for tab in [displayedPrimaryTab, displayedSecondaryTab].compactMap({ $0 }) {
      runtime.browser(for: tab)?.setIgnoresMouseMoves(covered)
    }
  }
}
