import AppKit
import DewCore
import Observation

/// The New Page's offer to make Dew the default browser (`NewPageDefaultBar`), the same in every window: whether it's
/// due (another browser opens links, and `DefaultBrowserNudgeRhythm` allows it), and its answers. Looked at only as a New
/// Page shows and as Dew comes to the front, never on a timer: it doesn't pop up on a page someone is looking at.
@MainActor
@Observable
final class DefaultBrowserNudge {
  enum Phase { case hidden, offered, asking, done }
  private(set) var phase = Phase.hidden
  /// The browser that opens links now, as macOS names it: the offer says it.
  private(set) var browser: String?

  /// This Mac's settings: the default browser is the Mac's, not the account's.
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var rhythm: DefaultBrowserNudgeRhythm
  @ObservationIgnored private var lookup = 0
  @ObservationIgnored private var activeObserver: NSObjectProtocol?
  private static let key = "defaultBrowserNudge"
  /// How long "Dew is your default" stays.
  private static let doneStays: Duration = .seconds(2)

  /// A test copy is never the default browser, so an automated run shows it only where a test turns it on.
  @ObservationIgnored var runsInTests = false
  /// The default browser's name beside `DefaultBrowser.statusOverride`.
  @ObservationIgnored var browserInTests: String?
  @ObservationIgnored var now: @MainActor () -> Date = { Date() }
  @ObservationIgnored var ask: @MainActor () async -> Bool = { await DefaultBrowser.makeDewDefault() }

  init(defaults: UserDefaults) {
    self.defaults = defaults
    rhythm = Self.read(defaults)
    activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                            queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
  }

  private static func read(_ defaults: UserDefaults) -> DefaultBrowserNudgeRhythm {
    defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(DefaultBrowserNudgeRhythm.self, from: $0) } ?? .init()
  }

  private func keep(_ new: DefaultBrowserNudgeRhythm) {
    guard new != rhythm else { return }
    rhythm = new
    if new == .init() { defaults.removeObject(forKey: Self.key) } else { defaults.set(try? JSONEncoder().encode(new), forKey: Self.key) }
  }

  /// Reads the default browser again, off the main thread: a New Page never waits for it.
  func refresh() {
    guard !AppDelegate.isAutomatedRun || runsInTests, phase == .hidden || phase == .offered else { return }
    lookup += 1
    let current = lookup
    if let known = DefaultBrowser.statusOverride { return follow(known, browser: browserInTests) }
    Task { [weak self] in
      let (status, browser) = await Task.detached(priority: .userInitiated) {
        (DefaultBrowser.systemStatus(), DefaultBrowserApp.current().name)
      }.value
      guard let self, self.lookup == current, self.phase == .hidden || self.phase == .offered else { return }
      self.follow(status, browser: browser)
    }
  }

  private func follow(_ status: DefaultBrowserStatus, browser name: String?) {
    // Dew's again: should another browser take over later, the offer starts afresh.
    if status.isDew { keep(.init()) }
    let next: Phase = status == .other && rhythm.allows(at: now()) ? .offered : .hidden
    if next == .offered, browser != name { browser = name }
    if phase != next { phase = next }
  }

  /// Its ✕, a no to macOS, or setup passed without it.
  func decline() {
    lookup += 1
    var next = rhythm
    next.decline(at: now())
    keep(next)
    phase = .hidden
  }

  /// "Set as default": macOS asks. Closed meanwhile, its answer still counts, with nothing shown.
  func accept() async {
    guard phase == .offered else { return }
    lookup += 1
    phase = .asking
    let made = await ask()
    if made {
      Analytics.capture(.defaultBrowserSet(from: "new_page"))
      keep(.init())
    }
    guard phase == .asking else { return }
    guard made else { return decline() }
    phase = .done
    try? await Task.sleep(for: Self.doneStays)
    if phase == .done { phase = .hidden }
  }

#if DEW_E2E
  /// E2E: as a first launch has it.
  func e2eReset() {
    lookup += 1
    keep(.init())
    phase = .hidden
  }
#endif
}
