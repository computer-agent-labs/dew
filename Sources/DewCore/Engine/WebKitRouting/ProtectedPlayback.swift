import Foundation

/// What a page's media watcher saw of protected (EME) playback: Chromium's observer in the helper
/// (Sources/Helper/helper_app.mm, `kMediaObserver`, main world) and the WebKit page script (`WebKitPageScripts`, its own
/// content world). Sent as JSON in the script message `ProtectedPlaybackReport.messageName`; the engine adds the frame's
/// address and whether it's the main frame. Only facts: whether it's a failure is `ProtectedPlaybackClassifier`'s call.
public struct ProtectedPlaybackReport: Sendable, Equatable, Decodable {
  public enum Kind: String, Sendable, Decodable {
    /// `requestMediaKeySystemAccess` rejected (Chromium only: the WebKit script can't see the page's calls).
    case accessRejected = "access-rejected"
    /// `MediaKeySession.generateRequest` / `update` rejected (Chromium only).
    case generateRejected = "generate-rejected"
    case updateRejected = "update-rejected"
    /// A key session's statuses changed to a bad one (Chromium only).
    case keyStatus = "key-status"
    /// The media element's `error` while it had media keys.
    case mediaError = "media-error"
    /// WebKit's legacy `webkitkeyerror` (old FairPlay players, `WebKitMediaKeys`).
    case legacyKeyError = "legacy-key-error"
    /// The element waited for a key (`waitingforkey`) and checked again after `ProtectedPlaybackClassifier.stallSeconds`.
    case stall
    /// A key session's license request (its `message`) got no `update` for `ProtectedPlaybackClassifier.licenseWaitSeconds`
    /// of the page showing, and no key in the document was ever usable (Chromium only): a license server that refused (an
    /// HTTP error the player turns into its own error, its element left paused or taken away) or never answered. Told
    /// after `licenseDroppedSeconds` when the player emptied the request's element meanwhile (`droppedMs`).
    case licenseUnanswered = "license-unanswered"
    /// The request told as `licenseUnanswered` got its license after all (Chromium only): no failure, and the bar it
    /// showed goes (`WebKitRouting.playbackReport`).
    case licenseAnswered = "license-answered"
  }
  public var kind: Kind
  /// The key system: `com.widevine.alpha`, `com.apple.fps…`, `org.w3.clearkey`; nil when the watcher can't know it (WebKit's
  /// content world sees no `requestMediaKeySystemAccess`).
  public var keySystem: String?
  /// WebKit: the init data type of the failing element's own `encrypted` event (`sinf` / `skd`: FairPlay; `cenc`,
  /// `keyids`, `webm`: not known to be FairPlay).
  public var initDataType: String?
  /// accessRejected: the document has a media element with a source; and whether any key system was granted in it.
  public var media: Bool?
  public var granted: Bool?
  /// keyStatus: the bad status, and how many keys of the session were usable.
  public var status: String?
  public var usable: Int?
  /// mediaError: `MediaError.code`; whether the element had media keys; and whether it had a source when it failed (a
  /// player emptying its element, `src = ''` between episodes or ads, fails with code 4 and none).
  public var code: Int?
  public var keys: Bool?
  public var source: Bool?
  /// stall: how long since `waitingforkey`, whether the element played on meanwhile, is paused, its document hidden, and
  /// (Chromium) whether a key session's `update` succeeded since.
  public var stalledMs: Int?
  public var advanced: Bool?
  public var paused: Bool?
  public var hidden: Bool?
  public var updated: Bool?
  /// licenseUnanswered: how long since the request, and whether any key in the document was ever usable.
  public var waitedMs: Int?
  public var everUsable: Bool?
  /// licenseUnanswered: how long since the player emptied the element the request was for, with no newer request and
  /// nothing playing; nil when it didn't.
  public var droppedMs: Int?
  /// The event that led to it was the browser's own (`isTrusted`), not one the page dispatched.
  public var trusted: Bool?

  /// The script message's name, the same in both engines; never one a page script can send (the engines drop it).
  public static let messageName = "dew.protectedPlayback"

  public init(kind: Kind, keySystem: String? = nil, initDataType: String? = nil, media: Bool? = nil, granted: Bool? = nil,
              status: String? = nil, usable: Int? = nil, code: Int? = nil, keys: Bool? = nil, source: Bool? = nil, stalledMs: Int? = nil,
              advanced: Bool? = nil, paused: Bool? = nil, hidden: Bool? = nil, updated: Bool? = nil, waitedMs: Int? = nil,
              everUsable: Bool? = nil, droppedMs: Int? = nil, trusted: Bool? = true) {
    self.kind = kind; self.keySystem = keySystem; self.initDataType = initDataType; self.media = media; self.granted = granted
    self.status = status; self.usable = usable; self.code = code; self.keys = keys; self.source = source; self.stalledMs = stalledMs
    self.advanced = advanced; self.paused = paused; self.hidden = hidden; self.updated = updated; self.waitedMs = waitedMs
    self.everUsable = everUsable; self.droppedMs = droppedMs; self.trusted = trusted
  }

  public static func decode(_ body: String) -> ProtectedPlaybackReport? {
    guard body.utf8.count < 4096, let data = body.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(ProtectedPlaybackReport.self, from: data)
  }
}

/// Why protected playback failed.
public enum ProtectedPlaybackFailure: String, Sendable, Equatable {
  case accessRejected, generateRejected, updateRejected, keyStatus, mediaError, legacyKeyError, stall, licenseUnanswered

  /// For a report (`WebKitRouting.reportText`): what failed, in a few plain words.
  public var words: String {
    switch self {
    case .accessRejected: return "protection refused"
    case .generateRejected: return "key request refused"
    case .updateRejected: return "license refused"
    case .keyStatus: return "keys restricted"
    case .mediaError: return "playback error"
    case .legacyKeyError: return "key error"
    case .stall: return "no key came"
    case .licenseUnanswered: return "license not answered"
    }
  }
}

/// "Protected playback failed", positive only: only an explicit error
/// for a key system that isn't Clear Key, in the main frame or a frame of the same site. Never "no license seen" (it
/// misfired on Hulu and Crunchyroll, which were playing), Clear Key, a probe without media, another site's (ad) frame,
/// a quality cap (one key restricted while another is usable), or a slow start. A license request the page sent and
/// never answered isn't "no license seen": the page asked for one and nothing in the document ever played.
public enum ProtectedPlaybackClassifier {
  /// Chromium: `waitingforkey` with no playback for this long is a stall. A license exchange (certificate, request,
  /// response) took 0.2-2 s on the lab's provider pages and real services; 10 s is five times the slowest of those and
  /// still short of the time a person gives a player before leaving. Chromium's watcher sees the license's `update`, so
  /// a key that came and a page still buffering isn't one. The watchers re-arm while the page is hidden or paused and
  /// end on any progress, so a slow start that then plays never reaches it. A Chromium stall shows the bar.
  public static let stallSeconds: Double = 10
  /// WebKit: a proven-FairPlay element's key wait (`waitingforkey`, or its `encrypted` / `webkitneedkey` with no key
  /// since) this long, with no `playing` / `canplay` / `loadeddata`, `readyState` under HAVE_FUTURE_DATA and no progress,
  /// per source (a seek or another source ends it), is a stall. WebKit's own-world watcher sees no license call, so a
  /// refused license on a real service usually shows only as this wait that never ends; the stall therefore switches a
  /// page routed to WebKit to Chromium by itself, but isn't saved, so a license that was only
  /// slow costs one visit. 15 s, not Chromium's 10: without `update` a slow license can't be told from a refused one, so
  /// the wait is 7.5 times the slowest exchange measured (2 s). Not 20: WebKit fails the element itself with a media
  /// error about 20 s into an unanswered key wait (the refused-license E2E on a physical M2, macOS 27: 20.4 s after the
  /// page opened, 23 Nov), and that explicit error is saved; at 20 s the two race and the error won. A license that
  /// comes later than that can't play in WebKit anyway, so waiting longer saves no working player.
  public static let webKitKeyWaitSeconds: Double = 15
  /// Chromium: a license request (`message`) with no `update` this long, and no key in the document ever usable, is
  /// `licenseUnanswered`. A player whose license server refuses (an HTTP 403, say) raises its own error, not the
  /// element's, and often takes its element out of the page at once, so neither the media error nor the stall sees it. A
  /// player's own retries end in an `update` well inside this (Shaka's: two tries a second apart), and a license
  /// exchange took 2 s at the slowest measured; 15 s, as WebKit's key wait. A document where any key was ever usable
  /// (a page that played, then made a session it never used) never counts.
  public static let licenseWaitSeconds: Double = 15
  /// Chromium: an unanswered license request whose element the player emptied is told after this long of the page
  /// showing, with no newer request and nothing playing: the player gave up on it, so there's no answer to wait for.
  /// Long enough that skipping through songs, each emptying the last one's element before its license came, tells none.
  public static let licenseDroppedSeconds: Double = 3

  public enum KeySystemClass: Sendable, Equatable { case fairPlay, widevine, playReady, clearKey, unknown }

  public static func keySystemClass(_ report: ProtectedPlaybackReport) -> KeySystemClass {
    if let ks = report.keySystem?.lowercased() {
      if ks.contains("clearkey") { return .clearKey }
      if ks.hasPrefix("com.apple.fps") { return .fairPlay }
      if ks.hasPrefix("com.widevine") { return .widevine }
      if ks.contains("playready") { return .playReady }
    }
    switch report.initDataType?.lowercased() {
    case "sinf", "skd": return .fairPlay
    case "keyids": return .clearKey
    default: return .unknown
    }
  }

  /// Whether the report is the page's own: trusted, from the main frame or a frame of the page's own site. Another
  /// site's frame (an ad player) never counts.
  public static func isThePages(_ report: ProtectedPlaybackReport, frameURL: URL?, isMainFrame: Bool, pageURL: URL?) -> Bool {
    guard report.trusted != false else { return false }
    if isMainFrame { return true }
    guard let frameHost = SiteMatching.host(of: frameURL), let pageHost = SiteMatching.host(of: pageURL) else { return false }
    return SiteMatching.sameSite(frameHost, pageHost)
  }

  /// The failure the report shows, or nil. `frameURL` / `pageURL`: the reporting frame's and the page's addresses.
  public static func classify(_ report: ProtectedPlaybackReport, engine: PageEngine, frameURL: URL?, isMainFrame: Bool,
                              pageURL: URL?) -> ProtectedPlaybackFailure? {
    guard isThePages(report, frameURL: frameURL, isMainFrame: isMainFrame, pageURL: pageURL) else { return nil }
    switch keySystemClass(report) {
    // Only a key system the watcher saw: Chromium's knows the keys it saw made; WebKit's content world sees no page
    // call, so its element must have proven FairPlay (`sinf` / `skd` init data, the legacy `webkitneedkey`).
    case .clearKey, .unknown: return nil
    case .fairPlay, .widevine, .playReady: break
    }
    switch report.kind {
    case .accessRejected:
      // A probe without media, or a refusal followed by a grant (a player trying key systems in turn), isn't one.
      return report.media == true && report.granted == false ? .accessRejected : nil
    case .generateRejected: return .generateRejected
    case .updateRejected: return .updateRejected
    case .keyStatus:
      // Every key restricted or broken; one restricted beside a usable one is a quality cap.
      guard let status = report.status, ["output-restricted", "internal-error"].contains(status), (report.usable ?? 0) == 0 else { return nil }
      return .keyStatus
    case .mediaError:
      // A decode or source error with keys; an abort (1) is the page's, a network error (2) no key system's, and a source
      // error (4) on an element with no source left the player's emptying it.
      guard report.keys == true, let code = report.code, code == 3 || (code == 4 && report.source != false) else { return nil }
      return .mediaError
    case .legacyKeyError: return engine == .webkit ? .legacyKeyError : nil
    case .stall:
      let wait = engine == .webkit ? webKitKeyWaitSeconds : stallSeconds
      guard let ms = report.stalledMs, Double(ms) >= wait * 1000, report.advanced == false, report.paused != true,
            report.hidden != true, report.updated != true else { return nil }
      return .stall
    case .licenseUnanswered:
      guard engine == .chromium, report.everUsable == false, report.hidden != true,
            Double(report.waitedMs ?? 0) >= licenseWaitSeconds * 1000
              || Double(report.droppedMs ?? 0) >= licenseDroppedSeconds * 1000 else { return nil }
      return .licenseUnanswered
    case .licenseAnswered: return nil
    }
  }
}

/// One visit's fallback funnel: WebKit fails on a page it
/// was routed to → Dew loads it again in Chromium by itself (once per visit, after the unsaved-input check); an explicit
/// error saves the site's WebKit failure, a stall (`webKitKeyWaitSeconds`) doesn't (`WebKitRouting.playbackReport`);
/// Chromium fails → the bar (Try in WebKit when the page wasn't tried in WebKit this visit, and Open in the Mac's default
/// browser, `WebKitRouting.outsideBrowser()`). Both engines failed this visit → the page goes back to the engine it
/// started the visit in, the automatic switch on or off (off, that only undoes the person's own Try), unless something
/// would be lost or the failure is a license nobody answered; the bar then offers Report. Never back to WebKit by
/// itself before that; one
/// switch per direction per visit; the bar once per attempt. A visit is a page's time on one site: it starts again when
/// the page's main document commits on another site.
public struct ProtectedVideoFunnel: Sendable, Equatable {
  /// What the bar may offer besides Open in <the default browser> (always): its first button is one of them
  /// (`ProtectedVideoBar.firstButton`, Report first).
  public struct BarOffer: Sendable, Equatable {
    /// "Try in WebKit": a Chromium page not tried in WebKit this visit, or one whose visit started in WebKit.
    public var tryWebKit: Bool
    /// "Try in Chromium": a WebKit page that stays (opened in WebKit by the person, or with unsaved input).
    public var tryChromium: Bool
    /// "Report": both engines failed this visit.
    public var report: Bool
    public init(tryWebKit: Bool = false, tryChromium: Bool = false, report: Bool = false) {
      self.tryWebKit = tryWebKit; self.tryChromium = tryChromium; self.report = report
    }
  }

  public enum Action: Sendable, Equatable {
    case none
    /// Load the page's address again in Chromium (and save the site's WebKit failure, unless it was a stall).
    case reloadInChromium
    case showBar(BarOffer)
    /// Both engines failed: load the page's address again in the engine its visit started in; its next document shows
    /// the bar (`documentCommitted` hands it back).
    case returnTo(PageEngine)
  }

  /// The visit's site (`SiteMatching.site`).
  public private(set) var site: String?
  /// The engine the visit's first document committed in.
  public private(set) var startEngine: PageEngine?
  /// What failed in each engine this visit (`failed`).
  public private(set) var failures: [PageEngine: ProtectedPlaybackFailure] = [:]
  public private(set) var triedWebKit = false
  public private(set) var switchedToChromium = false
  public private(set) var switchedToWebKit = false
  /// The bar was shown for the current attempt.
  public private(set) var barShown = false
  /// The current attempt (this document, in this engine) had a failure the engine named: not a license wait or a stall
  /// (no key came). The license coming then leaves the bar (`licenseAnswered`); otherwise it takes it away.
  public private(set) var hadNamedFailure = false
  /// The bar the page's next document in `startEngine` shows (`returnTo`).
  public private(set) var pendingBar: BarOffer?

  public init() {}

  /// Both engines failed this visit.
  public var bothFailed: Bool { failures.count == PageEngine.allCases.count }

  /// The page's main document committed at `url` in `engine`. Another site starts a new visit; every document may show
  /// its own bar (the switches stay counted for the visit). Returns the bar to show on it after a `returnTo`.
  @discardableResult
  public mutating func documentCommitted(_ url: URL?, engine: PageEngine) -> BarOffer? {
    let next = SiteMatching.host(of: url).map(SiteMatching.site(of:))
    if next != site {
      self = ProtectedVideoFunnel()
      site = next
    }
    if startEngine == nil { startEngine = engine }
    barShown = false
    hadNamedFailure = false
    if engine == .webkit { triedWebKit = true }
    guard let pending = pendingBar else { return nil }
    pendingBar = nil
    guard engine == startEngine else { return nil }
    barShown = true
    return pending
  }

  /// The license an unanswered request waited for came after all in `engine` (the page reports it only after its own
  /// document reported the wait): that failure goes, and whether the bar goes with it, which it does unless the current
  /// attempt had a failure the engine named. A named failure stays recorded.
  @discardableResult
  public mutating func licenseAnswered(in engine: PageEngine) -> Bool {
    if failures[engine] == .licenseUnanswered { failures[engine] = nil }
    guard !hadNamedFailure else { return false }
    barShown = false
    return true
  }

  /// The page is loaded again in `engine` (automatically, or by the person: the bar, the menu). A new attempt: the bar
  /// may show again for it.
  public mutating func switched(to engine: PageEngine) {
    if engine == .chromium { switchedToChromium = true } else { switchedToWebKit = true; triedWebKit = true }
    barShown = false
    hadNamedFailure = false
  }

  /// Protected playback failed in `engine` (`failure`: what failed, for the report). `automaticWebKit`: the page is in
  /// WebKit because the list (or a saved failure's absence) put it there, not the person's choice. `hasUnsavedInput`:
  /// something typed would be lost (or a sign-in under way, or a form post's document): the bar with Try in Chromium
  /// instead of a switch by itself. `automatic`: the automatic switch is on (Settings' "Engine" routes); off, Dew starts
  /// no switch by itself and the bar offers what would have, but both engines failing still goes back where the visit
  /// started. An unanswered license (`.licenseUnanswered`: maybe a player waiting for play) never moves the page.
  public mutating func failed(in engine: PageEngine, failure: ProtectedPlaybackFailure, automaticWebKit: Bool,
                              hasUnsavedInput: Bool, automatic: Bool = true) -> Action {
    // An unanswered license never takes the place of a failure the engine named (a refused key request, a decode
    // error), so Report's words and both-failed keep it when the license comes after all. A stall it may replace.
    if failure != .licenseUnanswered || failures[engine] == nil || failures[engine] == .stall { failures[engine] = failure }
    if failure != .licenseUnanswered, failure != .stall { hadNamedFailure = true }
    if engine == .webkit {
      triedWebKit = true
      if automatic, failure != .licenseUnanswered, automaticWebKit, !switchedToChromium, !hasUnsavedInput {
        switchedToChromium = true
        barShown = false
        return .reloadInChromium
      }
    }
    if bothFailed { return bothEnginesFailed(in: engine, moves: failure != .licenseUnanswered && !hasUnsavedInput) }
    switch engine {
    case .webkit:
      // Try in Chromium unless the person chose this WebKit page after Chromium this visit (the list's, Back's too).
      return bar(BarOffer(tryWebKit: false, tryChromium: !switchedToChromium || hasUnsavedInput || automaticWebKit))
    case .chromium:
      return bar(BarOffer(tryWebKit: !triedWebKit, tryChromium: false))
    }
  }

  /// Back to the engine the visit started in (`moves`: nothing a reload would lose, not an unanswered license), then the
  /// bar with Report; otherwise, or with nothing to go back to, the bar with Report where it is.
  private mutating func bothEnginesFailed(in engine: PageEngine, moves: Bool) -> Action {
    guard !barShown else { return .none }
    let start = startEngine ?? engine
    if start != engine, moves {
      switched(to: start)
      pendingBar = BarOffer(report: true)
      return .returnTo(start)
    }
    return bar(BarOffer(report: true))
  }

  private mutating func bar(_ offer: BarOffer) -> Action {
    guard !barShown else { return .none }
    barShown = true
    return .showBar(offer)
  }
}

/// The sites where WebKit couldn't play protected video, per profile, since this build of Dew: routing
/// sends them to Chromium. Cleared when Dew updates, so a site is tried in WebKit again after a fix ships. Private
/// pages' failures are kept in memory only, for the app's run. A key wait that ran out (a stall: maybe only a slow
/// license) isn't one; the site's second this run is (`stalled`).
@MainActor
public final class WebKitPlaybackFailures {
  private let defaults: UserDefaults
  private let build: String
  private var saved: Set<String>
  private var memoryOnly: Set<String> = []
  /// The sites (as `memoryOnly`'s keys) whose WebKit key wait ran out once this run.
  private var stalledOnce: Set<String> = []
  static let defaultsKey = "webKitPlaybackFailures"

  public init(defaults: UserDefaults = .standard, build: String = WebKitPlaybackFailures.currentBuild) {
    self.defaults = defaults
    self.build = build
    let stored = defaults.dictionary(forKey: Self.defaultsKey)
    if stored?["build"] as? String == build {
      saved = Set(stored?["sites"] as? [String] ?? [])
    } else {
      saved = []
      if stored != nil { defaults.removeObject(forKey: Self.defaultsKey) }
    }
  }

  /// The app's version and build (`CFBundleShortVersionString` + `CFBundleVersion`): an update changes it.
  public nonisolated static var currentBuild: String {
    let info = Bundle.main.infoDictionary
    return "\(info?["CFBundleShortVersionString"] as? String ?? "0")(\(info?["CFBundleVersion"] as? String ?? "0"))"
  }

  /// A profile's key: shared, an isolated profile's id; private pages aren't saved.
  public nonisolated static func key(site: String, profile: ProfileKind) -> String? {
    switch profile {
    case .shared: return "shared|" + site
    case .isolated(let id): return "isolated:\(id)|" + site
    case .incognito: return nil
    }
  }

  public func failed(site: String, profile: ProfileKind) -> Bool {
    if let key = Self.key(site: site, profile: profile) { return saved.contains(key) }
    return memoryOnly.contains(Self.privateKey(site: site, profile: profile))
  }

  public func save(site: String, profile: ProfileKind) {
    guard let key = Self.key(site: site, profile: profile) else {
      memoryOnly.insert(Self.privateKey(site: site, profile: profile))
      return
    }
    guard saved.insert(key).inserted else { return }
    defaults.set(["build": build, "sites": saved.sorted()], forKey: Self.defaultsKey)
  }

  /// WebKit's key wait ran out on the site: saved (as `save`) when it's the second time this run.
  public func stalled(site: String, profile: ProfileKind) {
    if !stalledOnce.insert(Self.privateKey(site: site, profile: profile)).inserted { save(site: site, profile: profile) }
  }

  /// The person chose an engine for the site (the menu): the saved failure gives way to it.
  public func forget(site: String, profile: ProfileKind) {
    stalledOnce.remove(Self.privateKey(site: site, profile: profile))
    guard let key = Self.key(site: site, profile: profile) else {
      memoryOnly.remove(Self.privateKey(site: site, profile: profile))
      return
    }
    guard saved.remove(key) != nil else { return }
    defaults.set(["build": build, "sites": saved.sorted()], forKey: Self.defaultsKey)
  }

  private static func privateKey(site: String, profile: ProfileKind) -> String {
    if case .incognito(let id, _) = profile { return "incognito:\(id)|" + site }
    return key(site: site, profile: profile) ?? site
  }
}
