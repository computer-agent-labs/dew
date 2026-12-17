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
/// On macOS 26.6 that close stopped the entry where it was instead: the window went, but AppKit's transition kept
/// holding it (never freed) and left the Dock hidden, even after Dew quit. So a close during the entry waits for its end
/// (`closeAfterEntry`), hidden, and the window then closes from its full-screen Space as any full-screen window does.
///
/// Subclasses that override `canBecomeKey` or `canBecomeMain` answer false once `isClosed`.
class StaysClosedWindow: NSWindow {
  override var canBecomeKey: Bool { !isClosed && super.canBecomeKey }
  override var canBecomeMain: Bool { !isClosed && super.canBecomeMain }

  private(set) var isClosed = false
  private var exitObserver: NSObjectProtocol?
  /// The longest a close waits for the entry's end: an entry takes well under a second.
  private static let entryWait: TimeInterval = 3
  /// When an entry was announced (`willEnterFullScreen`) that hasn't ended yet (`didEnterFullScreen`, or an exit). One macOS
  /// gives up (⌃⌘F again while the window leaves full screen) reaches only the delegate
  /// (`windowDidFailToEnterFullScreen`), so this counts only within `entryWait` of it.
  private var entryStarted: TimeInterval?
  private var enteringFullScreen: Bool {
    entryStarted.map { ProcessInfo.processInfo.systemUptime - $0 < Self.entryWait } ?? false
  }
  /// Closed while `enteringFullScreen`: the close is still to come.
  private var closeAfterEntry = false

  override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType,
                defer flag: Bool) {
    super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(fullScreenEntryStarted), name: NSWindow.willEnterFullScreenNotification, object: self)
    for name in [NSWindow.didEnterFullScreenNotification, NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification] {
      center.addObserver(self, selector: #selector(fullScreenEntryEnded), name: name, object: self)
    }
  }

  required init?(coder: NSCoder) { fatalError() }

  @objc private func fullScreenEntryStarted(_ notification: Notification) { entryStarted = ProcessInfo.processInfo.systemUptime }

  @objc private func fullScreenEntryEnded(_ notification: Notification) {
    entryStarted = nil
    guard closeAfterEntry else { return }
    // Once AppKit is done with the entry's end.
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated { self?.closeAfterEntryEnds() }
    }
  }

  private func closeAfterEntryEnds() {
    guard closeAfterEntry else { return }
    closeAfterEntry = false
    entryStarted = nil
    close()
  }

  override func close() {
    // Once: closed again (the account switch closes every window), it would add another observer, never removed.
    guard !isClosed else { return }
    if enteringFullScreen {
      guard !closeAfterEntry else { return }
      // Nothing to see or click meanwhile. An entry macOS gives up announces no end: closed after a while all the same.
      closeAfterEntry = true
      alphaValue = 0
      ignoresMouseEvents = true
      let left = Self.entryWait - (ProcessInfo.processInfo.systemUptime - (entryStarted ?? 0))
      DispatchQueue.main.asyncAfter(deadline: .now() + max(left, 0)) { [weak self] in
        MainActor.assumeIsolated { self?.closeAfterEntryEnds() }
      }
      return
    }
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

  /// Tells this window's pages when it comes on screen (`HostWindowShown`).
  private let shown = HostWindowShown.Teller()

  // A closed one isn't ordered in again, whoever asks (AppKit's full-screen exit and Space change above).
  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    guard !isClosed || place == .out else { return }
    let wasVisible = isVisible
    super.order(place, relativeTo: otherWin)
    shown.ordered(self, wasVisible: wasVisible)
    // Ordered in, out or reordered, with or without a key change: which mini-window lies over which video may change.
    MiniWindowVideoGlassWatch.shared.recheck()
  }
  override func orderFront(_ sender: Any?) { if !isClosed { super.orderFront(sender) } }
  override func makeKeyAndOrderFront(_ sender: Any?) {
    guard !isClosed else { return }
    shown.makingKey(self) { super.makeKeyAndOrderFront(sender) }
  }
  override func orderFrontRegardless() {
    guard !isClosed else { return }
    let wasVisible = isVisible
    super.orderFrontRegardless()
    shown.ordered(self, wasVisible: wasVisible)
  }
}

/// Tells the pages in a window that it's on screen (`DewHostWindowShown`, which each page observes on its window): a
/// page embedded before its window shows starts drawing then. AppKit may say nothing else: a window ordered in covered
/// (behind the window in front, or with Dew in the background) gets no occlusion change and no key change.
enum HostWindowShown {
  static let name = Notification.Name("DewHostWindowShown")

  @MainActor static func post(_ window: NSWindow) {
    guard window.isVisible else { return }
    NotificationCenter.default.post(name: name, object: window)
  }

  /// A window's teller. It posts when the window comes on screen, not when one already showing is reordered (AppKit
  /// reorders windows on a Space change, a full-screen exit and the app's own restacking, and each post runs every
  /// page's visibility check). `makeKeyAndOrderFront` posts once it's done, when the window is key, rather than while
  /// it orders the window in: a page's first show takes the path for a key window.
  @MainActor final class Teller {
    private var deferringPost = false

    /// After an order in: posts if the window was hidden before it and shows now.
    func ordered(_ window: NSWindow, wasVisible: Bool) {
      if !wasVisible, window.isVisible, !deferringPost { HostWindowShown.post(window) }
    }

    /// Runs `makeKeyAndOrderFront`, holding the post back until it's done. A call nested in it (a key-change handler
    /// that makes the window key again) neither posts nor ends the hold: the outer one does.
    func makingKey(_ window: NSWindow, _ makeKeyAndOrderFront: () -> Void) {
      guard !deferringPost else { return makeKeyAndOrderFront() }
      let wasVisible = window.isVisible
      deferringPost = true
      // An Objective-C exception out of AppKit skips the `defer` below (Swift runs no cleanup for one), and AppKit goes
      // on after reporting it: the hold would never end and would swallow every later post. So once this pass of the
      // main queue is over, a hold still on ends here, with the post the call would have made.
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self, self.deferringPost else { return }
        self.deferringPost = false
        if !wasVisible, let window, window.isVisible { HostWindowShown.post(window) }
      }
      defer { deferringPost = false }
      makeKeyAndOrderFront()
      if !wasVisible, window.isVisible { HostWindowShown.post(window) }
    }
  }
}
