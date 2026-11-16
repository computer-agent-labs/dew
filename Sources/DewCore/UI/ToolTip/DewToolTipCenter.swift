import AppKit

/// What every tooltip shares: the settings the app module hands in, the timing between one tooltip and the next, and
/// the events that take tooltips away. The tooltips' views live in about twenty hosting views of their own (table
/// rows, the modal layer, Peek's buttons, mini-windows, popovers), so these come from here and not from the
/// environment.
@MainActor
public final class DewToolTipCenter {
  public static let shared = DewToolTipCenter()

  /// Settings › General "Reduce informational hints": hints wait 1.5 s.
  public var reduceHints = false

  /// Whether a tooltip on `layer` may show in `window` right now (a modal is up, a tile is being dragged, ⌥⌘N's bar
  /// floats over another app). The app module sets it, and calls `dismissAll` when what it reads changes (`retryGated`
  /// when a change only lets tooltips show again).
  public var gate: @MainActor (NSWindow, DewToolTipLayer) -> Bool = { _, _ in true }

  /// Whether the pointer at `point` (window coordinates) is on a panel floating over `window`'s controls marked
  /// `dewToolTipUnderPanel` (the floating sidebar shown over the top bar and the page). The app module sets it.
  public var coveredByPanel: @MainActor (NSWindow, NSPoint) -> Bool = { _, _ in false }

  /// Why the last tooltip refused to show or went (`DewToolTipAnchor`'s pointer check), for tests to say.
  public internal(set) var lastRefusal = ""

  var timing = DewToolTipTiming()

  /// The controls under the pointer whose tooltip waits or shows.
  private let active = NSHashTable<DewToolTipSession>.weakObjects()
  private var monitor: Any?
  private var moveObservers: [NSObjectProtocol] = []
  /// Bubbles fading out.
  private var fading: [NSWindow] = []

  private init() {
    // Another app came forward under a still pointer: no exit comes, and the tooltip would stay up over that app (seen
    // next to ⌥⌘N's bar).
    NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.dismiss { $0.layer != .standalone } }
    }
  }

  /// Posted by `dismissAll`: what isn't a tooltip session but goes the same way listens (a page's preview card).
  public static let didDismissAll = Notification.Name("DewToolTipCenter.didDismissAll")

  /// Takes every waiting or shown tooltip away, until the pointer leaves its control and comes back.
  public func dismissAll() {
    dismiss { _ in true }
    NotificationCenter.default.post(name: Self.didDismissAll, object: self)
  }

  /// What the gate kept from showing has gone (a folder's peek closed): the tooltip whose delay ended meanwhile shows.
  public func retryGated() {
    for session in active.allObjects { session.retry() }
  }

  /// `session`'s control went from under the pointer with no hover change (its window moved, its view was hidden): its
  /// tooltip goes, and the next one waits again.
  func dismiss(_ session: DewToolTipSession) {
    timing.reset()
    session.dismiss()
  }

  func add(_ session: DewToolTipSession) {
    active.add(session)
    updateMonitor()
  }

  func remove(_ session: DewToolTipSession) {
    active.remove(session)
    updateMonitor()
  }

  /// One bubble at a time (else the Update card's tooltip and the last page's title tooltip can show together, the
  /// title's hover having missed its exit): `session`'s is about to show while another is up. The one whose control
  /// the pointer is on stays; the other goes (`session`'s doesn't show: false). With the pointer on neither, or in
  /// hidden-desktop test runs (which never move the real pointer), the newer one wins.
  func mayPresent(_ session: DewToolTipSession) -> Bool {
    let others = active.allObjects.filter { $0 !== session && $0.presented }
    guard !others.isEmpty else { return true }
    if !Self.hiddenDesktopTest, session.pointerIsOver?() != true, others.contains(where: { $0.pointerIsOver?() == true }) {
      return false
    }
    for other in others {
      // Its window goes now; its state after this view update (it is another view's).
      other.closeNow?()
      Task { @MainActor [weak self, weak other] in
        guard let self, let other else { return }
        self.dismiss(other)
      }
    }
    return true
  }

  static let hiddenDesktopTest = ProcessInfo.processInfo.arguments.contains("--e2e-background")

  /// A hint other than `session`'s is up: `session`'s shows at once.
  func anotherShown(than session: DewToolTipSession) -> Bool {
    active.allObjects.contains { $0 !== session && $0.presented && !$0.alwaysWaits }
  }

  /// Fades a bubble out; `flushFading` takes it away at once (the next bubble is showing).
  func fadeOut(_ window: NSWindow) {
    fading.append(window)
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.1
      window.animator().alphaValue = 0
    }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(120))
      guard let self, self.fading.contains(where: { $0 === window }) else { return }
      window.orderOut(nil)
      self.fading.removeAll { $0 === window }
    }
  }

  func flushFading() {
    for window in fading { window.orderOut(nil) }
    fading.removeAll()
  }

  private func dismiss(where matches: (DewToolTipSession) -> Bool) {
    timing.reset()
    for session in active.allObjects where matches(session) { session.dismiss() }
  }

  /// While a tooltip waits or shows: a click or a key takes it away (the person is acting, not asking), and a scroll
  /// too (a table's rows move under the pointer with no hover change, so the bubble stayed where its row had been).
  private func updateMonitor() {
    let needed = !active.allObjects.isEmpty
    if needed, monitor == nil {
      let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
      // Pointer action: none — a click, key or scroll hides tooltips
      monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
        let isScroll = event.type == .scrollWheel
        MainActor.assumeIsolated { self?.handle(scroll: isScroll) }
        return event
      }
      // A window moves its control from under the pointer while the tooltip still waits, with no hover change: it
      // would show beside a control the pointer isn't on. (A shown one watches its own window, `DewToolTipAnchor`.)
      for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
        moveObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
          guard let window = (note.object as AnyObject?).map(ObjectIdentifier.init) else { return }
          MainActor.assumeIsolated { self?.moved(window) }
        })
      }
    } else if !needed, let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
      for observer in moveObservers { NotificationCenter.default.removeObserver(observer) }
      moveObservers = []
    }
  }

  private func moved(_ window: ObjectIdentifier) {
    for session in active.allObjects where !session.presented && session.leftPointer?(window) == true { dismiss(session) }
  }

  private func handle(scroll: Bool) {
    guard scroll else {
      // Not `dismissAll`: a page's card watches clicks and keys itself, and keeps that row's card away after one.
      dismiss { _ in true }
      return
    }
    timing.reset()
    for session in active.allObjects {
      if session.presented { session.dismiss() } else { session.wait() }
    }
  }
}
