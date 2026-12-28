import Foundation

/// Tells when an extension the person just used asked for a sign-in Google only allows in Chrome
/// (`chrome.identity.getAuthToken` with a prompt), which Chromium refuses in any other browser: the extension gets an
/// error it mostly keeps to itself, so its button looks dead.
///
/// Chromium reports the refusal nowhere but in a count it keeps of every such call's outcome (`histogram`), for all
/// extensions together. So the count is read as the person uses an extension and a few times just after, never
/// otherwise: a refusal in between is taken as that extension's. It's told (`show`) unless the extension opens a page
/// or window within `otherWayWait` (its sign-in on the web, which works), and taken back (`hide`) if one opens later.
///
/// One extension is watched at a time: using another ends the watch, rather than put the first one's refusal on it.
/// The app says which extensions can ask for this sign-in at all (`usesChromeSignIn`); it calls `used` for no other.
@MainActor
public final class ChromeOnlySignInWatch {
  /// Chromium's count of `getAuthToken` outcomes, by `IdentityGetAuthTokenError::State`.
  nonisolated public static let histogram = "Signin.Extensions.GetAuthTokenResult"
  /// `kBrowserSigninNotAllowed`: the call may show a prompt, and this browser has no Chrome sign-in to show. A call that
  /// may show nothing ends otherwise (`kUserNotSignedIn`, `kInteractivityDenied`), so it never counts.
  nonisolated public static let refusedState = 20

  /// When the count is read after a use, the last at the end of what still counts as its click.
  static let reads: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(ChromeMadePageRules.clickWindow)]
  /// How long the extension has to open its sign-in on the web instead.
  static let otherWayWait: Duration = .milliseconds(1500)

  /// Reads the count of refusals so far, as `id` is watched; nil when it can't be read.
  public typealias Read = @MainActor (_ id: String, _ done: @escaping @MainActor (Int?) -> Void) -> Void

  private struct Watch {
    let serial: Int
    let extensionID: String
    var before: Int?
    var nextRead = 0
    var work: ScheduledWork?
  }

  private let scheduler: any ShellScheduler
  private let read: Read
  private let show: @MainActor (String) -> Void
  private let hide: @MainActor (String) -> Void
  private var watch: Watch?
  private var serial = 0
  /// Refused, and given time to open a page of their own.
  private var refused: [String: ScheduledWork] = [:]
  /// Told, and not taken back.
  private var told: Set<String> = []

  public init(scheduler: any ShellScheduler, read: @escaping Read, show: @escaping @MainActor (String) -> Void,
              hide: @escaping @MainActor (String) -> Void) {
    self.scheduler = scheduler
    self.read = read
    self.show = show
    self.hide = hide
  }

  /// The person is about to use the extension: its button, its key, a click or key in its popup or side panel. Called
  /// before it hears of it, so the first read is from before anything it does. Used again while watched (typing in its
  /// popup), the same watch goes on from here.
  public func used(_ id: String) {
    if watch?.extensionID == id {
      watch?.nextRead = 0
      scheduleRead()
      return
    }
    end()
    serial += 1
    watch = Watch(serial: serial, extensionID: id)
    read(id) { [weak self, serial] count in
      guard let self, self.watch?.serial == serial else { return }
      if let count { self.watch?.before = count } else { self.end() }
    }
    if watch != nil { scheduleRead() }
  }

  /// A page or window opened that an extension asked for: `id`'s, or nil when nothing says whose.
  public func pageOpened(by id: String?) {
    if let watched = watch?.extensionID, id == nil || id == watched { end() }
    for (other, work) in refused where id == nil || id == other {
      work.cancel()
      refused[other] = nil
    }
    for other in told where id == nil || id == other { takeBack(other) }
  }

  /// The extensions there are now: nothing is told of one that's gone.
  public func keep(_ ids: Set<String>) {
    if let watched = watch?.extensionID, !ids.contains(watched) { end() }
    for (other, work) in refused where !ids.contains(other) {
      work.cancel()
      refused[other] = nil
    }
    for other in told where !ids.contains(other) { takeBack(other) }
  }

  private func takeBack(_ id: String) {
    told.remove(id)
    hide(id)
  }

  private func end() {
    watch?.work?.cancel()
    watch = nil
  }

  private func scheduleRead() {
    guard let next = watch?.nextRead, Self.reads.indices.contains(next) else { return end() }
    let delay = Self.reads[next] - (next > 0 ? Self.reads[next - 1] : .zero)
    watch?.work?.cancel()
    watch?.work = scheduler.schedule(after: delay) { [weak self] in self?.check() }
  }

  private func check() {
    guard let serial = watch?.serial, let id = watch?.extensionID else { return }
    read(id) { [weak self] count in
      guard let self, let watch = self.watch, watch.serial == serial else { return }
      if let count, let before = watch.before, count > before {
        self.end()
        self.wasRefused(watch.extensionID)
      } else {
        self.watch?.nextRead += 1
        self.scheduleRead()
      }
    }
  }

  private func wasRefused(_ id: String) {
    guard refused[id] == nil else { return }
    refused[id] = scheduler.schedule(after: Self.otherWayWait) { [weak self] in
      guard let self else { return }
      self.refused[id] = nil
      self.told.insert(id)
      self.show(id)
    }
  }

  // MARK: What the engine and the manifest say

  /// The refusals in `Browser.getHistogram`'s answer (`{"histogram": {"buckets": [{"low", "high", "count"}]}}`).
  nonisolated public static func refusals(inHistogram json: String) -> Int? {
    struct Answer: Decodable {
      struct Histogram: Decodable { var buckets: [Bucket] }
      struct Bucket: Decodable { var low: Int; var count: Int }
      var histogram: Histogram
    }
    guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(json.utf8)) else { return nil }
    return answer.histogram.buckets.first { $0.low == refusedState }?.count ?? 0
  }

  /// Whether an extension can ask for this sign-in: Chrome wants both the `identity` permission and a Google client id
  /// in its manifest.
  nonisolated public static func usesChromeSignIn(manifest: Data) -> Bool {
    struct Manifest: Decodable {
      struct OAuth2: Decodable { var client_id: String? }
      var permissions: [Permission]?
      var oauth2: OAuth2?
    }
    /// A permission is a name, or an object for a few (`{"socket": […]}`).
    struct Permission: Decodable {
      var name: String?
      init(from decoder: any Decoder) throws { name = try? decoder.singleValueContainer().decode(String.self) }
    }
    guard let manifest = try? JSONDecoder().decode(Manifest.self, from: manifest) else { return false }
    return manifest.permissions?.contains { $0.name == "identity" } == true && manifest.oauth2?.client_id?.isEmpty == false
  }
}
