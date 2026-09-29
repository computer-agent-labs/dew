import Foundation
import Observation

/// Onboarding pages. The Dew account is an optional first page ("Skip for now").
public enum OnboardingPage: String, CaseIterable, Sendable {
  case account, colorScheme, preferences, migrate, defaultBrowser, done

  public var icon: String {
    switch self {
    case .account: return "👋"
    case .colorScheme: return "✨"
    case .preferences: return "😎"
    case .migrate: return "🪄"
    case .defaultBrowser: return "🧡"
    case .done: return "🎉"
    }
  }

  public var title: String {
    switch self {
    case .account: return "welcome home"
    case .colorScheme: return "Pick your look"
    case .preferences: return "The basics"
    case .migrate: return "Bring it all over"
    case .defaultBrowser: return "Make it the default"
    case .done: return "You’re in"
    }
  }

  public var subtitle: String {
    switch self {
    case .account: return "Sign in to sync your workspaces and pages across your Macs, and to use Dew Agent."
    case .colorScheme: return "Change it any time in Settings."
    case .preferences: return "Good to go as is. Change any of these later."
    case .migrate: return "Tabs, passwords and history, as you had them."
    case .defaultBrowser: return "Links from Mail and Slack open in Dew."
    case .done: return ""
    }
  }

  /// Big icon, no content, vertically centred.
  public var largeStyle: Bool { self == .defaultBrowser }

  public var overrideButtonText: String? {
    switch self {
    case .account: return "Sign in"
    case .defaultBrowser: return "Make Dew my default"
    case .done: return "Let’s go"
    default: return nil
    }
  }

  public var skippable: Bool { self == .defaultBrowser || self == .account }

  /// The skip button: "Continue" when Dew is already the default, else "Keep using {browser}".
  public func skipText(defaultBrowserName: String?, dewIsDefault: Bool) -> String {
    if self == .account { return "Skip for now" }
    guard self == .defaultBrowser else { return "Skip" }
    if dewIsDefault { return "Continue" }
    return "Keep using \(defaultBrowserName ?? "my browser")"
  }
}

/// Page navigation of the onboarding panel: Continue runs the page's gate (e.g. the
/// default-browser prompt) then moves on; Skip moves on; the back arrow goes back; reaching the last page ("done")
/// hides the panel and completes shortly after.
@MainActor
@Observable
public final class OnboardingModel {
  public let pages: [OnboardingPage]
  public private(set) var index = 0
  /// The page hides its Continue / Skip buttons (e.g. the import page navigates by itself).
  public var enableNavigation = true
  /// Last move was backwards (page transition direction).
  public private(set) var isBack = false
  public private(set) var completed = false

  /// Called once, after the last page.
  @ObservationIgnored public var onComplete: () -> Void = {}
  /// Continue's gate per page (true → advance). Default: always.
  @ObservationIgnored public var canLeave: (OnboardingPage) async -> Bool = { _ in true }

  public init(pages: [OnboardingPage] = OnboardingPage.allCases) {
    precondition(!pages.isEmpty)
    self.pages = pages
  }

  public var page: OnboardingPage { pages[index] }
  public var lastIndex: Int { pages.count - 1 }
  public var isLastPage: Bool { index == lastIndex }
  public var showsBackButton: Bool { index != 0 }

  /// Old: "Done" on the page before the last, else "Continue", unless the page overrides it.
  public var nextText: String {
    page.overrideButtonText ?? (index == lastIndex - 1 ? "Done" : "Continue")
  }

  /// Width of the accent pill over the progress dots.
  public func progressWidth(dotSize: CGFloat = 8, spacing: CGFloat = 7) -> CGFloat {
    CGFloat(index) * spacing + CGFloat(index + 1) * dotSize
  }

  /// Continue.
  public func next() async {
    isBack = false
    let current = page
    guard await canLeave(current), page == current else { return }
    skip()
  }

  /// Skip / move on without the gate. On the last page: complete.
  public func skip() {
    isBack = false
    if isLastPage {
      complete()
      return
    }
    index += 1
    enableNavigation = true
  }

  public func previous() {
    guard index != 0 else { return }
    isBack = true
    index -= 1
    enableNavigation = true
  }

  public func complete() {
    guard !completed else { return }
    completed = true
    onComplete()
  }
}

/// Whether onboarding ran, persisted as `<user data>/onboarding.json`.
public struct OnboardingStateStore: Sendable {
  public struct State: Codable, Equatable, Sendable {
    public var completed: Bool
    public var completedAt: Date?
    public init(completed: Bool = false, completedAt: Date? = nil) {
      self.completed = completed
      self.completedAt = completedAt
    }
  }

  public let url: URL

  public init(userDataDirectory: URL) {
    url = userDataDirectory.appendingPathComponent("onboarding.json")
  }

  public func load() -> State {
    guard let data = try? Data(contentsOf: url), let state = try? JSONDecoder().decode(State.self, from: data) else { return State() }
    return state
  }

  public func markCompleted(at date: Date = Date()) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(State(completed: true, completedAt: date)).write(to: url, options: .atomic)
  }

  /// Show onboarding on a profile that never completed it — never under automation (`--e2e`, `--skip-onboarding`).
  public func shouldPresent(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
    guard !arguments.contains("--e2e"), !arguments.contains("--skip-onboarding") else { return false }
    return !load().completed
  }
}
