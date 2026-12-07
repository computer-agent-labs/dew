import AppKit

/// A window that, once closed, never comes back on screen: browser windows, mini-windows and the browser sign-in window.
///
/// Closed while it was still going into full screen (before `didEnterFullScreen`), AppKit (seen on macOS 26.7 and 27.2,
/// for any titled window that can go full screen) doesn't order it out: it finishes the entry, takes it back out of full
/// screen, and as that ends `-[NSWindow _didExitFullScreen]` makes it key and orders it front, and again once its Space
/// is gone (`-[NSApplication activeSpaceChanged:]`). Its controller was gone by then: a dead window stayed on the
/// desktop, never freed, sometimes in front of the real one, and Dew counted it as a window on screen (a Dock click
/// brought nothing back).
///
/// Subclasses that override `canBecomeKey` or `canBecomeMain` answer false once `isClosed`.
class StaysClosedWindow: NSWindow {
  override var canBecomeKey: Bool { !isClosed && super.canBecomeKey }
  override var canBecomeMain: Bool { !isClosed && super.canBecomeMain }

  private(set) var isClosed = false
  private var exitObserver: NSObjectProtocol?

  override func close() {
    // Once: closed again (the account switch closes every window), it would add another observer, never removed.
    guard !isClosed else { return }
    let inFullScreen = styleMask.contains(.fullScreen)
    // Nothing to see while it leaves: it's closed.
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
    // Ordered in, out or reordered, with or without a key change: which mini-window lies over which video may change.
    MiniWindowVideoGlassWatch.shared.recheck()
  }
  override func orderFront(_ sender: Any?) { if !isClosed { super.orderFront(sender) } }
  override func makeKeyAndOrderFront(_ sender: Any?) { if !isClosed { super.makeKeyAndOrderFront(sender) } }
  override func orderFrontRegardless() { if !isClosed { super.orderFrontRegardless() } }
}
