import AppKit
import DewCore

/// Once-per-process costs of opening a window, paid ahead so the first New Private Window (and Quick's) after launch
/// isn't the one that pays them: the incognito New Page's 194 pt hat, and Lazy Search's AppKit first use (its model,
/// views, fonts, symbols and field). The pressed-in glass's Core Image context isn't made ahead: it takes far more memory
/// than the time it saves is worth, so the first window or search that shows that glass makes it.
///
/// Never at launch's expense: armed after the launch's first commit (`LaunchAfterShow`), it starts only once the saved
/// windows are back and the main thread has gone quiet (every run-loop turn short for a while: the first page's load and
/// paint are over), then runs one small step at a time, each when the main run loop is about to sleep (nothing else
/// waiting), the main thread has been quiet again since the last step, and nobody has touched the keyboard or pointer for
/// a moment. A step that finds it isn't needed any more (a window opened meanwhile paid for it) costs
/// nothing. `DEW_WINDOW_PREWARM=0` turns it off (A/B).
@MainActor
final class WindowOpenPrewarm {
  static let shared = WindowOpenPrewarm()

  /// Off with `DEW_WINDOW_PREWARM=0` (read once).
  static let isOn = ProcessInfo.processInfo.environment["DEW_WINDOW_PREWARM"] != "0"

  /// How long input must have been quiet (the whole Mac's: `CGEventSource`) before a step runs.
  static let quiet: TimeInterval = 0.5
  /// The least time between two steps: the main thread is never held by them back to back.
  static let gap: TimeInterval = 0.1
  /// How long every main run-loop turn must have been short (`busyTurn`) before a step runs.
  static let quietFor: TimeInterval = 0.3
  /// A turn longer than this (from waking to going to sleep again) is the main thread at work.
  static let busyTurn: TimeInterval = 0.004
  /// How often the run loop is woken to look again while the launch hasn't settled.
  static let unsettledCheck: TimeInterval = 0.5
  /// Not done this long after it was armed (the main thread never quiet, input never stopping): it gives up.
  static let giveUpAfter: TimeInterval = 120

  /// What ran, when (E2E, timing): each step's name, when it started (system uptime) and its main-thread ms.
  private(set) var report: [(name: String, at: TimeInterval, ms: Double)] = []
  /// When it was armed, and when the launch had settled (system uptime).
  private(set) var armedAt: TimeInterval?
  private(set) var settledAt: TimeInterval?
  private(set) var finished = false

  private weak var services: AppServices?
  private var steps: [(name: String, run: @MainActor () -> Void)] = []
  private var observer: CFRunLoopObserver?
  private var wakeObserver: CFRunLoopObserver?
  /// When the main run loop last woke, and since when every turn has been short.
  private var wokeAt: TimeInterval?
  private var quietSince: TimeInterval = .infinity
  private var lastStep: TimeInterval = 0
  private var wakePending = false

  /// After the launch's first commit (a `LaunchAfterShow` step): queues the steps and waits for the launch to settle.
  func arm(_ services: AppServices) {
    guard Self.isOn, observer == nil, !finished else { return }
    self.services = services
    armedAt = ProcessInfo.processInfo.systemUptime
    let scale = NSScreen.main?.backingScaleFactor ?? 2
    steps = [(name: "incognitoHat", run: { @MainActor in IncognitoNewPage.prewarmHat(scale: scale) })]
      + (services.commandSystem?.lazySearchWarmUpSteps() ?? [])
    // After the main run loop's commit (2,000,000) on its way to sleep: nothing else is waiting then.
    let activities = CFRunLoopActivity.beforeWaiting.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_100) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.idle() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode)
    self.observer = observer
    let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.wokeAt = ProcessInfo.processInfo.systemUptime }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), wake, .defaultMode)
    wakeObserver = wake
    wakeSoon()
  }

  /// The main run loop is about to sleep: one step, when the launch has settled and the Mac is quiet.
  private func idle() {
    // The data it was armed for has closed (an account switch), or it's been at it too long: it stops.
    guard !steps.isEmpty, services != nil else { return finish() }
    let now = ProcessInfo.processInfo.systemUptime
    if let armedAt, now - armedAt > Self.giveUpAfter { return finish() }
    // This turn, from waking: a long one starts the quiet over.
    if let wokeAt, now - wokeAt > Self.busyTurn { quietSince = now } else if quietSince == .infinity { quietSince = now }
    wokeAt = nil
    guard settled, now - quietSince >= Self.quietFor else { return wakeSoon() }
    if settledAt == nil {
      settledAt = now
      LaunchMarks.mark("prewarm.settled")
    }
    guard now - lastStep >= Self.gap, Self.secondsSinceInput >= Self.quiet else { return wakeSoon() }
    let step = steps.removeFirst()
    let t0 = CACurrentMediaTime()
    step.run()
    let ms = (CACurrentMediaTime() - t0) * 1000
    report.append((step.name, now, ms))
    LaunchMarks.took("prewarm.\(step.name)", ms: ms)
    // Its own turn counts: the next step waits for the quiet again.
    quietSince = ProcessInfo.processInfo.systemUptime
    lastStep = ProcessInfo.processInfo.systemUptime
    if steps.isEmpty { finish() } else { wakeSoon() }
  }

  /// The launch is done with the main thread: its after-show steps ran and the saved windows are back.
  private var settled: Bool {
    guard let services, LaunchAfterShow.launch != nil else { return false }
    return !services.windows.isRestoringWindows
  }

  /// The run loop goes round again a little later, at background priority, so the next step's check comes even with
  /// nothing else waking it: every half second until the launch has settled, then at the steps' gap.
  private func wakeSoon() {
    guard !wakePending, !finished else { return }
    wakePending = true
    let after = settledAt == nil ? Self.unsettledCheck : Self.gap
    DispatchQueue.main.asyncAfter(deadline: .now() + after, qos: .background) { [weak self] in
      MainActor.assumeIsolated { self?.wakePending = false }
    }
  }

  /// Stops it where it is (an account switch, quit): no step runs after, nothing is woken for it, and what its steps
  /// held (a Lazy Search model and bar, with their command system) goes.
  func cancel() {
    guard !finished else { return }
    finish()
  }

  /// Whether it still wakes the run loop for itself (E2E).
  var isWaking: Bool { wakePending }

  private func finish() {
    if !finished { LaunchMarks.mark("prewarm.done") }
    finished = true
    steps = []
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .defaultMode) }
    observer = nil
    if let wakeObserver { CFRunLoopRemoveObserver(CFRunLoopGetMain(), wakeObserver, .defaultMode) }
    wakeObserver = nil
  }

  /// Seconds since the last keyboard, pointer or scroll event anywhere on the Mac.
  static var secondsSinceInput: TimeInterval {
    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
  }
}
