import Foundation

/// The account's fix links (`DewFix`): looking one up for its sheet, following it or getting it early, stopping, and
/// the account's follows from each check-in, kept on this Mac by `FixWatches` (which moves the update feed).
@MainActor
public final class FixLinksStore {
  /// Posted when this Mac's follows change (Settings › General's Fixes you follow lists them).
  public static let didChange = Notification.Name("DewFixLinksDidChange")

  private let api: DewAPIClient
  private let token: () -> String?
  private let accountID: () -> String?
  private let defaults: UserDefaults
  /// This app's build (nil: a development build).
  var currentBuild: () -> Int? = { AppVersion.build() }

  /// `defaults`: where `FixWatches` keeps them, the Mac's standard defaults (where Sparkle and the Nightly switch are).
  public init(api: DewAPIClient, token: @escaping () -> String?, accountID: @escaping () -> String?, defaults: UserDefaults = .standard) {
    self.api = api
    self.token = token
    self.accountID = accountID
    self.defaults = defaults
  }

  /// The signed-in account's follows on this Mac.
  public var followed: [DewFix] { accountID().map { FixWatches.fixes(account: $0, defaults: defaults) } ?? [] }
  /// Those this app doesn't have yet: what Settings' Fixes you follow lists, and while there are any, shows (and
  /// Settings' search finds).
  public var stillComing: [DewFix] { followed.filter { !$0.isInstalled(currentBuild: currentBuild()) } }

  /// The fix behind a link, and how this account follows it.
  public func look(_ fixToken: String) async throws -> DewAPIClient.FixAnswer {
    let answer = try await api.fix(fixToken, token: token())
    remember(answer)
    return answer
  }

  /// Follow it, or get it early.
  @discardableResult
  public func follow(_ fix: DewFix, mode: DewFix.Mode) async throws -> DewAPIClient.FixAnswer {
    guard let token = token() else { throw DewAPIError.notSignedIn }
    let answer = try await api.followFix(fix.token, mode: mode, token: token)
    settled(fix.token)
    remember(answer)
    return answer
  }

  /// Stop following it (Settings' Stop, the sheet's Stop). Stop while trying its test build stops trying and keeps
  /// following: this Mac goes back to its usual updates (`TestBuilds`).
  public func stop(_ fix: DewFix) async throws {
    guard let token = token() else { throw DewAPIError.notSignedIn }
    if (followed.first { $0.token == fix.token }?.mode ?? fix.mode) == .tryIt {
      try await follow(fix, mode: .follow)
      return
    }
    let answer = try await api.unfollowFix(fix.token, token: token)
    settled(fix.token)
    remember(answer)
  }

  /// The test build this Mac is on, or was told about last: kept after the account's follow is gone (a link taken back,
  /// signed out), so Settings can say it's going back.
  public var testBuild: DewFix? { TestBuilds.record(defaults: defaults) }

  /// What Settings and the sheet say about the fix's test build on this Mac (nil: nothing to say).
  public func testBuildStatus(_ fix: DewFix) -> TestBuilds.Status? {
    TestBuilds.status(of: fix, onTestBuild: onTestBuild(), channel: NightlyUpdates.isOn(defaults: defaults) ? .beta : .stable, defaults: defaults)
  }
  /// This app is a fix link's test build (`AppVersion.isTestBuild`).
  public var onTestBuild: () -> Bool = { AppVersion.isTestBuild() }

  /// The check-in's fixes an older Dew's Get it early brought this build for (`DewFix.ask`): the sheet asks about each
  /// once on this Mac, then never again.
  public func takeAsks() -> [DewFix] {
    var asked = Set(defaults.stringArray(forKey: Self.askedKey) ?? [])
    let asks = followed.filter { $0.ask && !asked.contains($0.token) }
    guard !asks.isEmpty else { return [] }
    asked.formUnion(asks.map(\.token))
    defaults.set(asked.sorted(), forKey: Self.askedKey)
    return asks
  }
  /// The fixes this Mac's sheet asked about once (`takeAsks`): a Mac setting.
  public nonisolated static let askedKey = "DewFixAsked"

  /// The Nightly switch turned off in Settings: what this account gets early it follows instead, so the switch never says
  /// off while Dew reads Nightly for a fix. This Mac stops at once; the server is told now, or after a check-in if it
  /// can't be reached (until then the check-in's `early` reads as following here).
  public func stopGettingEarly() async {
    guard let account = accountID() else { return }
    let early = followed.filter { $0.mode == .early }
    guard !early.isEmpty else { return }
    for fix in early { FixWatches.set(account: account, fix: fix, mode: .follow, currentBuild: currentBuild(), defaults: defaults) }
    var stops = stopsToSend
    stops[account, default: []].formUnion(early.map(\.token))
    stopsToSend = stops
    NotificationCenter.default.post(name: Self.didChange, object: nil)
    await sendStops()
  }

  /// The account's check-in (`/v1/me`): its follows replace this Mac's. The fixes it gets early that this Mac didn't
  /// know (asked on another Mac), for a toast. A server from before fix links (nil) leaves this Mac's as they are.
  @discardableResult
  public func checkedIn(_ user: DewUser) -> [DewFix] {
    guard var fixes = user.fixes, let account = accountID() else { return [] }
    if let stops = stopsToSend[account], !stops.isEmpty {
      // Only what the server still has as early is left to tell it (one stopped or changed elsewhere isn't re-followed).
      let stillEarly = stops.intersection(fixes.filter { $0.mode == .early }.map(\.token))
      var all = stopsToSend
      all[account] = stillEarly
      stopsToSend = all
      fixes = fixes.map { fix in
        var fix = fix
        if stillEarly.contains(fix.token) { fix.mode = .follow }
        return fix
      }
      if !stillEarly.isEmpty { sending = Task { await sendStops() } }
    }
    let before = FixWatches.fixes(account: account, defaults: defaults)
    let new = FixWatches.update(account: account, fixes: fixes, currentBuild: currentBuild(), defaults: defaults)
    if before != fixes { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    return new
  }

  /// Get it early turned off on this Mac that the server hasn't heard yet, by account: a Mac setting
  /// (`MachineSettings.isMachineKey`), so the move into account folders keeps it.
  public nonisolated static let stopsKey = "DewFixEarlyStops"
  private var stopsToSend: [String: Set<String>] {
    get { (defaults.dictionary(forKey: Self.stopsKey) as? [String: [String]])?.mapValues(Set.init) ?? [:] }
    set {
      let kept = newValue.filter { !$0.value.isEmpty }.mapValues { $0.sorted() }
      if kept.isEmpty { defaults.removeObject(forKey: Self.stopsKey) } else { defaults.set(kept, forKey: Self.stopsKey) }
    }
  }
  /// The check-in's retry (tests await it).
  var sending: Task<Void, Never>?

  private func sendStops() async {
    guard let account = accountID(), let token = token() else { return }
    for fixToken in stopsToSend[account] ?? [] {
      guard let answer = try? await api.followFix(fixToken, mode: .follow, token: token) else { continue }
      settled(fixToken)
      remember(answer)
    }
  }

  /// The server heard this account's word on `fixToken`: nothing left to send for it.
  private func settled(_ fixToken: String) {
    guard let account = accountID(), stopsToSend[account]?.contains(fixToken) == true else { return }
    var stops = stopsToSend
    stops[account]?.remove(fixToken)
    stopsToSend = stops
  }

  /// Signed out: the account's follows leave this Mac (`account`: the account that was signed in).
  public func signedOut(account: String) {
    guard !FixWatches.fixes(account: account, defaults: defaults).isEmpty else { return }
    FixWatches.remove(account: account, currentBuild: currentBuild(), defaults: defaults)
    NotificationCenter.default.post(name: Self.didChange, object: nil)
  }

  /// An answer about one fix, kept with the account's follows at once (before the next check-in).
  private func remember(_ answer: DewAPIClient.FixAnswer) {
    guard let account = accountID(), token() != nil else { return }
    let before = FixWatches.fixes(account: account, defaults: defaults)
    FixWatches.set(account: account, fix: answer.fix, mode: answer.following, currentBuild: currentBuild(), defaults: defaults)
    if FixWatches.fixes(account: account, defaults: defaults) != before { NotificationCenter.default.post(name: Self.didChange, object: nil) }
  }
}

/// What the fix sheet says and offers, from the fix, how the account follows it and this Mac (`FixLinksStore.look`).
public struct FixOffer: Equatable, Sendable {
  /// A button, in the sheet's order (the main one last).
  /// `goBack` and `gotIt` are Stop and Done while trying the test build: going back to the usual version, and closing.
  public enum Choice: String, Equatable, Sendable { case notNow, stop, follow, early, tryIt, done, goBack, gotIt }

  public var title: String
  public var text: String
  public var choices: [Choice]
  /// The main button (⏎).
  public var main: Choice

  /// `nightlyOn`: this Mac reads Nightly already (the switch). `canGetEarly`: this build reads a Nightly feed at all
  /// (`NightlyUpdates.isAvailable`). `canTry`: this Mac can take a test build (a published build, on Apple silicon).
  /// `installed`: this app's build as Sparkle compares it (`AppVersion.bundleParts`), below the test build for Try it
  /// now. `testBuild`: what this Mac is doing with the fix's test build (`FixLinksStore.testBuildStatus`).
  public init(answer: DewAPIClient.FixAnswer, currentBuild: Int?, nightlyOn: Bool, canGetEarly: Bool, canTry: Bool = false,
              installed: [Int]? = nil, testBuild: TestBuilds.Status? = nil) {
    let fix = answer.fix
    title = fix.title ?? fix.note ?? "A fix from the Dew team"
    let version = fix.version.map { "Dew \($0)" } ?? "a new version"
    let early = canGetEarly && !nightlyOn && fix.state != .stable
    if fix.isInstalled(currentBuild: currentBuild) {
      text = "You have the fix. It came in \(version)."
      choices = [.done]
      main = .done
      return
    }
    if answer.following == .tryIt, testBuild == .trying {
      // Settings' row says what happens next (`TestBuilds.words`); the sheet says where to report what goes wrong, on a
      // line of its own.
      text = "You're trying the test build.\nIf something's off, tell the Dew team in Help › Report a problem."
      choices = [.goBack, .gotIt]
      main = .gotIt
      return
    }
    if let testBuild, testBuild != .trying {
      text = TestBuilds.words(testBuild)
      choices = [.done]
      main = .done
      return
    }
    // A test build this Mac can take: it isn't released, so the sheet says so before anyone taps.
    if canTry, let preview = fix.preview, !preview.ended, TestBuilds.canTake(preview, installed: installed), answer.following != .tryIt {
      text = "The Dew team made a test build of this fix. It isn't released yet and may have more bugs."
      if answer.following == nil {
        choices = [.notNow, .follow, .tryIt]
        main = .tryIt
      } else {
        choices = [.stop, .tryIt, .done]
        main = .done
      }
      return
    }
    switch answer.following {
    case .early?:
      text = fix.state == .waiting
        ? "Dew gets it from Nightly as soon as it's out, then goes back to your usual updates."
        : "It's in \(version). Dew gets it from Nightly, then goes back to your usual updates."
      choices = [.stop, .done]
      main = .done
    case .follow?, .tryIt?:
      switch fix.state {
      case .waiting: text = "You're following it. What's new tells you when it reaches your updates."
      case .nightly: text = "It's in \(version) on Nightly. What's new tells you when it reaches your updates."
      case .stable: text = "It's in \(version) and comes with your next update."
      }
      choices = early ? [.stop, .early, .done] : [.stop, .done]
      main = .done
    case nil:
      switch fix.state {
      case .waiting:
        text = early
          ? "It isn't out yet. Follow it to hear when it reaches your updates, or get it early from Nightly as soon as it's out."
          : "It isn't out yet. Follow it to hear when it reaches your updates."
      case .nightly:
        text = nightlyOn
          ? "It's in \(version) on Nightly, which you get. Follow it to see it in What's new when it arrives."
          : early ? "It's in \(version) on Nightly. Follow it to get it with your usual updates, or get it early now."
          : "It's in \(version) on Nightly. Follow it to hear when it reaches your updates."
      case .stable:
        text = "It's in \(version) and comes with your next update. Follow it to see it in What's new when it arrives."
      }
      choices = early ? [.notNow, .follow, .early] : [.notNow, .follow]
      main = early ? .early : .follow
    }
  }
}
