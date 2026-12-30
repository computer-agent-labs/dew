import Foundation

/// A site's cookies follow it between the two page engines on this Mac. Once a site opens in WebKit in a profile (its
/// Engine row, "WebKit for everything", Open in WebKit, the DRM list), it "joins": Chromium's cookies of the site are
/// copied into WebKit's store before the page's first request, and from then on the two stores are kept level
/// (`WebKitCookieJars`): a sign-in in either engine reaches the other, so a site that goes back to Chromium isn't signed
/// out either. A site that never opened in WebKit is Chromium's alone, and nothing here reads it.
///
/// When it runs:
/// - Before a WebKit page's main-frame request (a new page, an engine switch, a link, a redirect, Back, a form, a
///   pop-up's first load): the page's navigation waits until every write to WebKit's store is done (`ready`).
/// - Before a Chromium page of a joined site loads (an engine switch, a new page), when WebKit's cookies of the site may
///   have changed since the last check, or while a WebKit page of the site is open.
/// - When Chromium says a joined site's cookies changed (`RoutingEngine.watchChromiumCookies`, Chromium patch 0119): a
///   script's, a request's or an extension's change reaches the site's open WebKit pages without a load. With none open,
///   the site is only marked: its next WebKit load, or the next check of every site, brings it.
/// - When WebKit says a profile's cookies changed (`webKitReported`): the change reaches the open Chromium pages of the
///   joined sites it has open too, the same way. With none nothing is read: the site's next Chromium load checks.
/// - Every `checkInterval`, at quit, and before live sync reads the stores (`checkAll`).
///
/// What WebKit can't hold isn't copied: partitioned (CHIPS) cookies (each read says which they are, `partitionKey`; an
/// engine whose read can't, without patch 0119, leaves every Secure cookie out of the follow in both stores, as only
/// Secure cookies can be partitioned), and third-party ones (WebKit as Dew runs it blocks them). Session cookies: WebKit
/// loses them at quit and Chromium keeps them, so they're copied back into WebKit at a site's first WebKit load each
/// run. A WebKit load waits only while something goes into WebKit's store for it. Private profiles never join.
@MainActor
public final class WebKitCookieFollow {
  /// Per account (its settings): each joined site's mark, by `WebKitPlaybackFailures.key(site:profile:)`.
  public static let marksKey = "webKitCookieJars"

  /// One join, top-up or check: what it did and how long it took (no site, no cookie). The latest are kept for tests
  /// and the log.
  public struct Report: Sendable, Equatable {
    public enum Kind: String, Sendable { case join, load, check, warmUp, notice }
    public var kind: Kind
    public var sites: Int
    public var written: Int
    public var milliseconds: Int
    /// The sites whose marks it took (a site it left without one is checked again at its next load).
    public var marked = 0
    /// How long its flush of the stores it wrote took, before the marks (0: none; part of `milliseconds`).
    public var flushMilliseconds = 0
  }

  private unowned let runtime: TabRuntime
  private let defaults: UserDefaults
  /// Log lines (counts and times; never a site, a URL or a cookie).
  var log: (@MainActor (String) -> Void)?
  public private(set) var reports: [Report] = []
  /// How often the joined sites are checked while Dew runs.
  public var checkInterval: Duration = .seconds(300)

  private var marks: [String: WebKitCookieJars.Mark] {
    didSet {
      joinedSites = Self.sites(of: marks)
      watchStale = true
    }
  }
  /// The sites any profile joined: a Chromium page of none of them waits for nothing (`needsWork`, checked in memory).
  private var joinedSites: Set<String> = []
  /// How long a page's load waits for its site's cookies at most: past it, the load goes as things are, and the copy
  /// goes on unwaited (a store that doesn't answer).
  public var loadWait: Duration = .seconds(3)
  /// Sleeps out `loadWait` (tests end it at a point of their choosing).
  var loadWaitSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  /// How long a check waits for a store it wrote to confirm the writes are on disk before it saves their marks (unconfirmed
  /// past it: no mark taken).
  var flushWait: Duration = .seconds(1)
  /// Each profile's stores (by `WebKitPlaybackFailures.key`) the follow wrote and no flush confirmed on disk yet.
  private var unflushed: [String: Set<PageEngine>] = [:]
  /// The engine of each joined site's latest main-frame document this run.
  private var lastEngine: [String: PageEngine] = [:]
  /// Sites whose session cookies were copied back into WebKit this run.
  private var toppedUp: Set<String> = []
  /// Each check under way, with the profile's WebKit stamp (`webKitStamp`) when it started.
  private var inFlight: [String: (work: Task<Void, Never>, gate: LoadGate, stamp: Int)] = [:]
  /// The checks (by flight) whose load went past `loadWait`: they write no more into that load's store.
  private var goneLoads: Set<String> = []
  /// Per profile, once this run's warm-up read Chromium: the joined sites with session cookies there, each due its top-up
  /// (the rest need none, so their loads don't wait for one). No entry: not warmed up yet, every joined site is due.
  private var dueTopUps: [String: Set<String>] = [:]
  /// The run's warm-up (`warmUp()`), started when the WebKit engine is made, after `warmUpDelay`.
  private var warmUpTask: Task<Void, Never>?
  var warmUpDelay: Duration = .seconds(1)
  var warmUpStarted: Bool { warmUpTask != nil }
  /// Each check under way (a load's, and the checks the engines' notices started), and the warm-up: tests wait for these
  /// rather than for a time.
  var workUnderWay: (checks: [Task<Void, Never>], warmUp: Task<Void, Never>?) {
    (inFlight.values.map(\.work) + noticed.values.compactMap(\.work) + gathering.values.map(\.work) + words.values.map(\.work), warmUpTask)
  }
  /// Per joined site and profile: bumped at each notice from Chromium that its cookies changed. A WebKit load of the site
  /// checks while one came since its mark (`chromiumNoticedSinceMark`).
  private var chromiumNotices: [String: Int] = [:]
  /// Each site's notices when its mark's Chromium read began.
  private var chromiumNoticesAtMark: [String: Int] = [:]
  /// Per profile (`WebKitPlaybackFailures.key(site: "", profile:)`): the sites an engine said changed and no check has
  /// taken yet, and the task checking them (one at a time per profile: notices that come while it runs join its next pass).
  private var noticed: [String: (profile: ProfileKind, sites: Set<String>, work: Task<Void, Never>?)] = [:]
  /// A site's checks an engine's notices or reports start, spaced out while checks keep finding it changed
  /// (`CookieCheckSpacing`), and each spaced site's trailing check (by site key), which takes every change made while it
  /// waits. `unseen`: it waits only because no look saw a change (`webKitReported`), so one that's seen goes ahead of it.
  var spacing = CookieCheckSpacing()
  private var spaced: [String: (work: Task<Void, Never>, unseen: Bool)] = [:]
  /// The checks of a site after looks that saw nothing change: the first at once, then one every `gap`.
  private var unseenSpacing = CookieCheckSpacing(burst: 1, window: 10)
  /// By site key, then place: what WebKit gave it at its last look (`looksTheSame`), in memory only; and the sites a
  /// look's read is out for.
  private var looks: [String: [String: WebKitCookieJars.Prints]] = [:]
  private var looking: Set<String> = []
  /// By site key: the addresses in the pages' words no look has taken yet (`webKitPageSaid`), and the task looking.
  private var words: [String: (addresses: Set<URL>, work: Task<Void, Never>)] = [:]
  /// A page's words have its site looked at once a second at most while it keeps asking; the first ones at once.
  private var lookSpacing = CookieCheckSpacing(burst: 5, window: 10, gap: 1)
  var lookSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  /// How long a look may take: past it, the site counts as changed.
  var lookWait: Duration = .milliseconds(500)
  var now: () -> Date = Date.init
  var spacingSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  /// Per profile (as `noticed`): WebKit's reports being gathered into one notice (`webKitReported`; nil sites: none came
  /// since the gathered ones were taken).
  private var gathering: [String: (sites: Set<String>?, work: Task<Void, Never>)] = [:]
  /// How long WebKit's reports gather, as Chromium's notices do (patch 0119), and what sleeps it out (tests end it).
  static let gatherTime: Duration = .milliseconds(250)
  var gatherSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  /// The joined sites each profile's notices were asked for (by profile key), and whether the marks changed since.
  private var watched: [String: (profile: ProfileKind, sites: Set<String>)] = [:]
  private var watchStale = true
  /// Sites a check is joining (by site key, with how many checks are): watched, and their notices counted, from before
  /// the check's Chromium read, so a change during the join is heard (`chromiumNoticedSinceMark` once it has its mark).
  private var joining: [String: Int] = [:]
  /// Logged once a run: the engine can't tell partitioned cookies, so Secure ones stay out of the follow.
  private var saidSecureLeftOut = false
  /// Bumped at each change WebKit's store reports or Dew makes there: a check's write into WebKit takes its own read as
  /// still current only when none came since.
  private var webKitChanges = 0
  /// Per profile (`WebKitPlaybackFailures.key(site: "", profile:)`, "" for a profile with no key, which counts for every profile): bumped at each change
  /// WebKit's store reports and each write or clear Dew makes there, the follow's own writes included.
  private var webKitStamps: [String: Int] = [:]
  /// Per joined site and profile: bumped at each WebKit document of the site.
  private var webKitDocuments: [String: Int] = [:]
  /// What each site's mark was taken against: the profile's stamp and the site's WebKit documents when the check's WebKit
  /// read began, and whether a WebKit page of the site was open between that read and the mark. In memory: a mark from
  /// an earlier run has none, so the site's first Chromium load this run waits for WebKit's read.
  private var markedAgainst: [String: (stamp: Int, documents: Int, webKitPageOpen: Bool)] = [:]
  /// Bumped at each change of a site's mark outside a check's own (`forget`): a check keeps the mark it worked out only if
  /// none came meanwhile.
  private var markEdits: [String: Int] = [:]
  /// Awaited while a check's marks are worked out off the main thread, before they're kept (tests of what changes then).
  var whileMarking: (@MainActor () async -> Void)?
  private var checkLoop: Task<Void, Never>?
  /// `stop()` ran (the app quits, or the account's profiles close; the next account's runtime has a follow of its own): a
  /// check still under way ends without watching Chromium again or starting checks, and no notice, report, page's word or
  /// `checkAll` reads the stores of an engine shutting down.
  private var stopped = false

  init(runtime: TabRuntime, defaults: UserDefaults) {
    self.runtime = runtime
    self.defaults = defaults
    marks = (defaults.data(forKey: Self.marksKey)).flatMap { try? JSONDecoder().decode([String: WebKitCookieJars.Mark].self, from: $0) } ?? [:]
    joinedSites = Self.sites(of: marks)
    if let routing = runtime.engine.routing {
      routing.onWebKitMade = { [weak self] in self?.startWarmUp() }
      routing.onWebKitCookiesChanged = { [weak self] in self?.webKitCookiesChanged(profile: $0, site: $1) }
      routing.onWebKitPageWord = { [weak self] in self?.webKitPageSaid($1, profile: $0) }
      routing.onCookiesWritten = { [weak self] profile, cookies, engine in self?.cookiesWritten(cookies, profile: profile, in: engine) }
      // The engine made before this follow (another account's run, or a run whose follow came later): its warm-up now.
      if routing.webKit != nil { Task { @MainActor [weak self] in self?.startWarmUp() } }
    }
    watchJoinedSites()
    // The sign-in carry-over this replaces: its services join again at their next WebKit load, keeping what WebKit has.
    defaults.removeObject(forKey: "webKitCookiePorted")
  }

  /// The site has a mark in the profile.
  public func isJoined(site: String, profile: ProfileKind) -> Bool {
    WebKitPlaybackFailures.key(site: site, profile: profile).map { marks[$0] != nil } ?? false
  }

  /// The engine whose cookies of a joined `site` lead when both stores changed since its mark, as the check's step has
  /// it (`WebKitCookieJars.step`): the one engine with a page of the site open, else the site's latest document this
  /// run, else its mark's; nil for a site not joined, or where the engine the site opens in decides (the step's last
  /// rule). Live sync's tie-break between the two stores takes it first (`LiveCookies.leads`), so a site's set going up
  /// is the one the two stores are made level to.
  public func lead(site: String, profile: ProfileKind) -> PageEngine? {
    guard let key = WebKitPlaybackFailures.key(site: site, profile: profile), let mark = marks[key] else { return nil }
    let live = livePages(of: site, profile: profile)
    if live.count == 1 { return live.first }
    return lastEngine[key] ?? mark.loaded
  }

  /// Forgets a deleted profile's sites with its data: their marks and what Chromium said of them. Nothing of the follow
  /// opens its WebKit store again (the warm-up readies the stores of the profiles with marks), so the deletion can
  /// remove it.
  public func forget(profile: ProfileKind) {
    guard let id = WebKitPlaybackFailures.key(site: "", profile: profile) else { return }
    for key in Array(marks.keys) {
      guard let (other, _) = Self.parse(key), WebKitPlaybackFailures.key(site: "", profile: other) == id else { continue }
      marks[key] = nil
      lastEngine[key] = nil
      toppedUp.remove(key)
      markedAgainst[key] = nil
      chromiumNotices[key] = nil
      chromiumNoticesAtMark[key] = nil
      markEdits[key, default: 0] &+= 1
      forgetChecks(key)
    }
    // Sites that never joined have words and looks too.
    for key in Set(words.keys).union(looks.keys) where key.hasPrefix(id) { forgetChecks(key) }
    dueTopUps[id] = nil
    unflushed[id] = nil
    noticed.removeValue(forKey: id)?.work?.cancel()
    gathering.removeValue(forKey: id)?.work.cancel()
    save()
    watchJoinedSites()
  }

  /// Forgets a site's mark in the profile: it joins again at its next WebKit load (tests).
  public func forget(site: String, profile: ProfileKind) {
    guard let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { return }
    marks[key] = nil
    lastEngine[key] = nil
    toppedUp.remove(key)
    markedAgainst[key] = nil
    chromiumNotices[key] = nil
    chromiumNoticesAtMark[key] = nil
    markEdits[key, default: 0] &+= 1
    forgetChecks(key)
    save()
  }

  private func forgetChecks(_ key: String) {
    spacing.forget(key)
    unseenSpacing.forget(key)
    lookSpacing.forget(key)
    looks[key] = nil
    words.removeValue(forKey: key)?.work.cancel()
    spaced.removeValue(forKey: key)?.work.cancel()
  }

  /// Forgets what this run did, as a new run starts with: no site topped up or loaded, no warm-up, not stopped
  /// (tests of a run's first loads; the marks stay, without their session cookies' part, as a relaunch reads them).
  public func startOverAsANewRun() {
    for key in marks.keys {
      marks[key]?.session = nil
      marks[key]?.protectedSession = nil
    }
    lastEngine = [:]
    toppedUp = []
    dueTopUps = [:]
    markedAgainst = [:]
    chromiumNotices = [:]
    chromiumNoticesAtMark = [:]
    warmUpTask?.cancel()
    warmUpTask = nil
    stopped = false
  }

  // MARK: Before a page's request

  /// The sites whose cookies go with `url`'s: its own, and for a DRM-list service, the sites of its sign-in hosts.
  /// The sites of the streaming services' sign-in hosts (`DRMRouteList.cookieHosts`).
  private static let serviceSites = Set(DRMRouteList.cookieHosts.values.joined().map { SiteMatching.site(of: $0) })

  private static func sites(of marks: [String: WebKitCookieJars.Mark]) -> Set<String> {
    Set(marks.keys.compactMap { key in key.lastIndex(of: "|").map { String(key[key.index(after: $0)...]) } })
  }

  func sites(for url: URL) -> [String] {
    guard let host = SiteMatching.host(of: url) else { return [] }
    var sites = [SiteMatching.site(of: host)]
    if let match = DRMRouteMatcher.shipped.match(url) {
      for host in DRMRouteList.cookieHosts[match.service] ?? [match.ruleHost] {
        let site = SiteMatching.site(of: host)
        if !sites.contains(site) { sites.append(site) }
      }
    }
    return sites
  }

  /// Something to do before a page of `profile` in `engine` sends `url`'s request: false is the fast path (nothing to
  /// wait for). A WebKit load: a site that hasn't joined, or one whose cookies Chromium may have changed (a Chromium
  /// page of it loaded since, Dew wrote them, or Chromium said they changed), or its first WebKit load this run (the
  /// session top-up). A Chromium
  /// load: a joined site whose cookies WebKit may have changed (a WebKit page of it loaded or reported a change since, or
  /// Dew wrote them), or one with a WebKit page open, or open since its mark (it can change them unreported: macOS 15 and
  /// 26 report none a page makes, macOS 27 some time after). Such a load still goes at once while WebKit's store is known
  /// unchanged (`ready`).
  public func needsWork(for url: URL, profile: ProfileKind, in engine: PageEngine) -> Bool {
    // Every Chromium page's load asks: with no site joined, the answer is an in-memory check.
    if engine == .chromium, joinedSites.isEmpty { return false }
    guard !profile.isIncognito, EngineRouter.isWeb(url), let routing = runtime.engine.routing else { return false }
    // No WebKit engine this run: a Chromium load has nothing of WebKit's to wait for (its store isn't read until one runs).
    if engine == .chromium, routing.webKit == nil { return false }
    let sites: [String]
    if engine == .chromium {
      // A Chromium page of a site none joined: its own site, and a streaming service's sign-in sites only when one of
      // them joined.
      guard routing.webKitStoresUsed, let host = SiteMatching.host(of: url) else { return false }
      if joinedSites.contains(SiteMatching.site(of: host)) {
        sites = self.sites(for: url)
      } else if !joinedSites.isDisjoint(with: Self.serviceSites) {
        sites = self.sites(for: url)
        guard sites.contains(where: joinedSites.contains) else { return false }
      } else {
        return false
      }
    } else {
      sites = self.sites(for: url)
    }
    // A check under way for these sites in this engine: a load, or its request asking later, joins it whatever it has
    // taken as done so far (its writes may still be going in).
    let flight = "\(engine.rawValue)|\(sites.joined(separator: ","))|\(WebKitPlaybackFailures.key(site: "", profile: profile) ?? "")#"
    if inFlight.keys.contains(where: { $0.hasPrefix(flight) }) { return true }
    return sites.contains { site in
      guard let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { return false }
      guard let mark = marks[key] else { return engine == .webkit }
      if engine == .webkit, topUpDue(key, site: site, profile: profile) || chromiumNoticedSinceMark(key) { return true }
      let last = lastEngine[key] ?? mark.loaded
      if last != nil, last != engine { return true }
      return engine == .chromium && (livePages(of: site, profile: profile).contains(.webkit) || webKitPageSinceMark(key))
    }
  }

  /// Makes `url`'s sites ready for a request from a page of `profile` in `engine`: joins them (WebKit), copies what
  /// changed in the other engine since, and the session top-up; returns once every write is done. Never throws, and a
  /// store that doesn't answer holds the load only `loadWait`: what can't be checked loads as it is, and the next check
  /// tries again. `account`: the account's
  /// generation (`RoutingEngine.accountGeneration`) when the load began (nil: now); once another account's profiles
  /// opened, nothing is written.
  public func ready(for url: URL, profile: ProfileKind, in engine: PageEngine, account: Int? = nil) async {
    // A WebKit page about to show these sites counts as one of their WebKit documents from now (`webKitUnchanged`).
    if engine == .webkit, !profile.isIncognito, EngineRouter.isWeb(url) {
      for site in sites(for: url) {
        if let key = WebKitPlaybackFailures.key(site: site, profile: profile) { webKitDocuments[key, default: 0] &+= 1 }
      }
    }
    guard needsWork(for: url, profile: profile, in: engine), let routing = runtime.engine.routing else { return }
    let account = account ?? routing.accountGeneration
    let sites = sites(for: url)
    let flight = Self.flight(engine, sites, profile, account)
    func start(waiting: Bool) -> LoadGate {
      // A load that waits asks again once its check has the turn (`check`'s `goesAfterWait`): the job it waited for
      // may have left its sites level, with nothing in WebKit since.
      var again: (@MainActor () -> Bool)?
      if waiting {
        again = { @MainActor [weak self] in self?.goesAtOnce(sites: sites, profile: profile, in: engine) ?? false }
      }
      return startCheck(flight, sites: sites, profile: profile, in: engine, account: account, goesAfterWait: again)
    }
    if goesAtOnce(sites: sites, profile: profile, in: engine) {
      _ = start(waiting: false)
      return
    }
    // A check under way that may not have WebKit's latest change: its WebKit read began before a change reported since,
    // or it already let its loads go (a change unreported since its read: macOS 15 and 26). The load waits for that check,
    // then for one of its own.
    let stale = engine == .chromium
      ? inFlight[flight].flatMap { $0.stamp == webKitStamp(profile) && !$0.gate.isOpen ? nil : $0.work } : nil
    // Until nothing more goes into this engine's store for the page (often before the check ends: `check`'s `release`).
    // Bounded: a store that never answers doesn't hold the page for ever.
    final class Ended { var value = false }
    let ended = Ended()
    await CookieTurns.run(within: loadWait, sleep: loadWaitSleep) {
      if let stale { await stale.value }
      await start(waiting: true).wait()
      ended.value = true
    }
    if !ended.value {
      // The page's request goes now: its answer may set the site's cookies, so the check writes no more into this store.
      if inFlight[flight] != nil { goneLoads.insert(flight) }
      log?("webkit cookies: a load waited \(loadWait) for its site's cookies; it goes now, the copy into its store stops")
    }
  }

  /// Whether a load of `url` can go now, worked out at once (no wait): a Chromium load whose sites' WebKit store is known
  /// unchanged since their marks. The site's check then starts, and runs after the load. A page waiting for this answer
  /// in a task would start its request a main-thread turn later (a new page's Chromium browser is made at its load).
  /// Only for a load that `needsWork`; else `ready`.
  func goesAtOnce(for url: URL, profile: ProfileKind, in engine: PageEngine, account: Int? = nil) -> Bool {
    guard engine == .chromium, needsWork(for: url, profile: profile, in: engine), let routing = runtime.engine.routing else { return false }
    let account = account ?? routing.accountGeneration
    let sites = sites(for: url)
    guard goesAtOnce(sites: sites, profile: profile, in: engine) else { return false }
    _ = startCheck(Self.flight(engine, sites, profile, account), sites: sites, profile: profile, in: engine, account: account)
    return true
  }

  /// A Chromium load waits only for what goes into Chromium's store, which comes only from a change in WebKit's: with
  /// WebKit's store known unchanged since each site's mark and no WebKit page of the site open, it goes now, whatever
  /// another check under way took, and the check runs after it. Any WebKit page of the site open counts (on screen or
  /// hidden, a pop-up, a mini-window's, the page a switch or Back is leaving): WebKit reports a page's own change some
  /// time after its store has it (up to about 120 ms measured on a busy Mac), and a sign-in it just made would go out
  /// with the load as the old cookies, whose answer, setting a cookie in Chromium, would then be copied back over it.
  /// Reading costs the load a few milliseconds then. A page of the site that closed since the mark counts too
  /// (`webKitUnchanged`): the first Chromium load after it reads, and its mark lets the next go at once.
  private func goesAtOnce(sites: [String], profile: ProfileKind, in engine: PageEngine) -> Bool {
    engine == .chromium && webKitUnchanged(since: sites, profile: profile)
      && !sites.contains { webKitPageOpen(of: $0, profile: profile) }
  }

  private static func flight(_ engine: PageEngine, _ sites: [String], _ profile: ProfileKind, _ account: Int) -> String {
    "\(engine.rawValue)|\(sites.joined(separator: ","))|\(WebKitPlaybackFailures.key(site: "", profile: profile) ?? "")#\(account)"
  }

  /// The check of `sites` for a load in `engine`, or the one under way: its gate opens once the load can go.
  private func startCheck(_ flight: String, sites: [String], profile: ProfileKind, in engine: PageEngine,
                          account: Int, goesAfterWait: (@MainActor () -> Bool)? = nil) -> LoadGate {
    if let running = inFlight[flight] { return running.gate }
    let gate = LoadGate()
    let work = Task { @MainActor [weak self] in
      defer { gate.open() }
      guard let self else { return }
      await self.check(sites: sites, profile: profile, loading: engine, kind: .load, account: account,
                       release: { gate.open() }, loadGone: { [weak self] in self?.goneLoads.contains(flight) ?? true },
                       goesAfterWait: goesAfterWait)
      self.inFlight[flight] = nil
      self.goneLoads.remove(flight)
    }
    inFlight[flight] = (work, gate, webKitStamp(profile))
    return gate
  }

  /// Dew wrote `cookies` into `engine`'s store of `profile` from outside a page and this follow (another Mac's set): a
  /// joined site of theirs reads as last changed in that engine, as after a page's load there, so its next load in the
  /// other engine checks it.
  func cookiesWritten(_ cookies: [CookieRecord], profile: ProfileKind, in engine: PageEngine) {
    for site in Set(cookies.compactMap { WebsiteDataCatalog.site(ofCookieDomain: $0.domain) }) {
      guard let key = WebKitPlaybackFailures.key(site: site, profile: profile), marks[key] != nil else { continue }
      lastEngine[key] = engine
    }
  }

  /// A main document of `url` committed in a page of `profile` in `engine`: which engine last loaded each joined site.
  public func documentCommitted(_ url: URL?, profile: ProfileKind, engine: PageEngine) {
    guard let url, !profile.isIncognito, EngineRouter.isWeb(url) else { return }
    for site in sites(for: url) {
      guard let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { continue }
      if engine == .webkit { webKitDocuments[key, default: 0] &+= 1 }
      guard marks[key] != nil else { continue }
      lastEngine[key] = engine
    }
    startChecks()
    watchJoinedSites()
  }

  // MARK: Chromium's notices

  /// Asks Chromium to say when each profile's joined sites' cookies change (`RoutingEngine.watchChromiumCookies`), when
  /// they changed since it last asked, or it couldn't then (a profile not open yet). Nothing with an engine that can't.
  private func watchJoinedSites() {
    guard watchStale, !stopped, let routing = runtime.engine.routing else { return }
    watchStale = false
    var wanted: [String: (profile: ProfileKind, sites: Set<String>)] = [:]
    for key in Set(marks.keys).union(joining.keys) {
      guard let (profile, site) = Self.parse(key), let id = WebKitPlaybackFailures.key(site: "", profile: profile) else { continue }
      wanted[id, default: (profile, [])].sites.insert(site)
    }
    for (id, old) in watched where wanted[id] == nil {
      routing.unwatchChromiumCookies(.follow, profile: old.profile)
      watched[id] = nil
    }
    for (id, entry) in wanted.sorted(by: { $0.key < $1.key }) where watched[id]?.sites != entry.sites {
      // A profile whose partitions read as unknown: no patch, or one still loading, asked again at the next commit.
      guard routing.knowsCookiePartitions(profile: entry.profile) else {
        watchStale = true
        continue
      }
      let profile = entry.profile
      if routing.watchChromiumCookies(.follow, profile: profile, sites: entry.sites, { [weak self] notice in
        self?.chromiumCookiesChanged(notice, profile: profile)
      }) {
        watched[id] = entry
      } else {
        watchStale = true
      }
    }
  }

  /// Chromium said `notice.sites`' cookies changed in `profile` (a page's script or request, an extension, a deletion; not
  /// a partitioned cookie): its WebKit loads of each joined one of them check until a mark is taken after it, and so does
  /// `checkAll`. One with a WebKit page open (`webKitPageOpen`: shown or hidden, a page whose load waits for the site's
  /// cookies, one a switch is leaving) is checked now, so the page has the change without a load; with none, nothing reads
  /// the stores now: a page that renews its cookies all the time costs no check while nothing in WebKit would see it.
  /// Missed changes (Chromium's network service restarted): every joined site of the profile, the same way. Dew's own
  /// writes into Chromium come back as notices too: their check finds the stores level and writes nothing, so nothing
  /// loops.
  private func chromiumCookiesChanged(_ notice: CookieChangeNotice, profile: ProfileKind) {
    guard !stopped, let id = WebKitPlaybackFailures.key(site: "", profile: profile) else { return }
    func sitesOfProfile(_ keys: some Sequence<String>) -> Set<String> {
      Set(keys.compactMap { key in Self.parse(key).flatMap { WebKitPlaybackFailures.key(site: "", profile: $0.0) == id ? $0.1 : nil } })
    }
    let joined = sitesOfProfile(marks.keys)
    // A site being joined is counted as well, so its new mark shows the notice; its join's own check reads it.
    let counted = joined.union(sitesOfProfile(joining.keys))
    for site in notice.missed ? counted : notice.sites.intersection(counted) {
      if let key = WebKitPlaybackFailures.key(site: site, profile: profile) { chromiumNotices[key, default: 0] &+= 1 }
    }
    let sites = notice.missed ? joined : notice.sites.intersection(joined)
    // No WebKit engine this run: its store isn't read, and the site's next WebKit load checks it.
    guard runtime.engine.routing?.webKit != nil else { return }
    checkSoon(sites.intersection(openSites(in: .webkit, profile: profile)), profile: profile)
  }

  /// Checks `sites`, which an engine said changed: each at once or, while it keeps changing, once its spacing allows
  /// (whatever has it open by then: either engine's change may be waiting). `unseen`: a look saw no change of theirs, so
  /// these wait for `unseenSpacing` too.
  private func checkSoon(_ sites: Set<String>, profile: ProfileKind, unseen: Bool = false) {
    guard !stopped else { return }
    checkNow(sites.filter { site in
      guard let key = WebKitPlaybackFailures.key(site: site, profile: profile), isFollowed(key) else { return false }
      if let waiting = spaced[key] {
        guard waiting.unseen, !unseen else { return false }
        waiting.work.cancel()
        spaced[key] = nil
      }
      let wait = max(spacing.wait(key, now: now()), unseen ? unseenSpacing.wait(key, now: now()) : 0)
      guard wait > 0 else {
        if unseen { unseenSpacing.ran(key, at: now()) }
        return true
      }
      spaced[key] = (Task { @MainActor [weak self] in
        await self?.spacingSleep(.milliseconds(Int(wait * 1000)))
        guard let self, !Task.isCancelled else { return }
        self.spaced[key] = nil
        self.checkSoon([site], profile: profile, unseen: unseen)
      }, unseen)
      return false
    }, profile: profile)
  }

  /// WebKit said its store of `profile` changed, not which site's (a page's response, script or request, a sign-out; or
  /// a write of Dew's): the joined sites open in both engines are checked now, so their Chromium pages have the change
  /// without a load. Reports gather for `gatherTime`; a site counts as open in WebKit at any of them or at the end (a
  /// sign-in page that moves on, a page whose first response set it). With no such site nothing is read: a WebKit page
  /// that renews its cookies all the time costs no check while no Chromium page would see it. The change can be any
  /// other site's, so each site's open pages are looked at first (`looksTheSame`), which costs far less than a check: a
  /// site that looks changed is checked now, one that doesn't at once the first time, then every 10 s at most, for a
  /// cookie its open pages can't see (another path's, another subdomain's). A check that copies into WebKit is reported
  /// too: the next one finds the stores level and writes nothing, so nothing loops.
  ///
  /// With `site`, a page's word was gathered and looked at already (`webKitPageSaid`): that site alone is checked, now.
  func webKitReported(profile: ProfileKind, site: String? = nil) {
    guard !stopped, !profile.isIncognito, let id = WebKitPlaybackFailures.key(site: "", profile: profile) else { return }
    let inChromium = joinedOpenInChromium(profile)
    if let site { return checkSoon(inChromium.intersection([site]), profile: profile) }
    guard !inChromium.isEmpty else { return }
    let sites = inChromium.intersection(openSites(in: .webkit, profile: profile))
    if let gathered = gathering[id] {
      gathering[id]?.sites = sites.union(gathered.sites ?? [])
      return
    }
    let sleep = gatherSleep
    gathering[id] = (sites, Task { @MainActor [weak self] in
      while self?.gathering[id]?.sites != nil {
        await sleep(Self.gatherTime)
        guard let self, !Task.isCancelled, let gathered = self.gathering[id]?.sites else { return }
        self.gathering[id]?.sites = nil
        let open = self.openAddresses(in: .webkit, profile: profile)
        let sites = gathered.union(open.keys).intersection(self.joinedOpenInChromium(profile))
        var same: Set<String> = []
        for site in sites {
          // One place for them all: a page that came or went is a change.
          let addresses = open[site] ?? [], name = addresses.map(\.absoluteString).sorted().joined(separator: " ")
          if await self.looksTheSame(site, at: addresses.isEmpty ? [:] : [name: addresses], profile: profile) { same.insert(site) }
        }
        guard !Task.isCancelled else { return }
        self.checkSoon(sites.subtracting(same), profile: profile)
        self.checkSoon(same, profile: profile, unseen: true)
      }
      self?.gathering[id] = nil
    })
  }

  /// Whether WebKit gives each of `places` (addresses, by a name for them) the same cookies of its store as at the last
  /// look. It only says when the site's check runs: nothing is copied, deleted or marked from it. False with a place not
  /// looked at before, none at all, or no answer in `lookWait`; also while such a read goes on, which no other one joins.
  /// `keeping`: how many places' last looks are kept beside these, for pages that take turns.
  private func looksTheSame(_ site: String, at places: [String: Set<URL>], profile: ProfileKind, keeping: Int = 0) async -> Bool {
    guard !Task.isCancelled, let key = WebKitPlaybackFailures.key(site: site, profile: profile),
          let webKit = runtime.engine.routing?.webKit, looking.insert(key).inserted else { return false }
    final class Answer { var prints: [String: WebKitCookieJars.Prints] = [:] }
    let answer = Answer(), last = looks[key] ?? [:]
    let inTime = await CookieTurns.run(within: lookWait) { [weak self] in
      for (name, addresses) in places {
        guard let read = await Self.prints(webKit.cookies(profile: profile, for: addresses)) else { break }
        answer.prints[name] = read
      }
      self?.looking.remove(key)
    }
    guard !Task.isCancelled else { return false }
    let prints = answer.prints
    guard inTime, prints.count == places.count else {
      looks[key] = nil
      return false
    }
    looks[key] = (last.count > keeping ? [:] : last).merging(prints) { $1 }
    return !prints.isEmpty && prints.allSatisfy { last[$0.key] == $0.value }
  }

  /// A look's cookies as they're compared, worked out off the main thread. Each counts once: a read of several addresses
  /// has one again for each address it's sent to.
  private static func prints(_ read: [CookieRecord]?) async -> WebKitCookieJars.Prints? {
    guard let read else { return nil }
    return await Task.detached(priority: .userInitiated) { WebKitCookieJars.prints(Array(Set(read))) }.value
  }

  // MARK: WebKit pages' words, before macOS 27

  /// The profiles live sync sends cookies of: it acts on every site's change there.
  public var syncedProfiles: Set<ProfileKind> = []

  /// A WebKit page said one of its cookies may have changed (`PageCookieWord`), which most words turn out not to mean:
  /// WebKit's cookies for the page and the hosts it asked are looked at, and only a difference from the last look goes on
  /// as a report of the store's would, with the site named. Nothing is read where nothing would act on it: live sync
  /// doesn't send the profile's cookies and the site isn't open in Chromium. Words that come while a look reads, or waits
  /// its turn on a page that keeps asking (`lookSpacing`), share the next one. Each site its loads went through has a look
  /// of its own (a sign-out that ends on another site): WebKit told Dew of those. What the page named counts for its own
  /// site alone.
  func webKitPageSaid(_ word: PageCookieWord, profile: ProfileKind) {
    guard !stopped, !profile.isIncognito else { return }
    let own = Self.site(of: word.page), named = word.origins.compactMap(URL.init(string:)).filter { Self.site(of: $0) == own }
    for (site, addresses) in Dictionary(grouping: [word.page] + word.loads, by: Self.site(of:)) {
      if let site { lookSoon(site, at: addresses, named: site == own ? named.prefix(PageCookieWord.cap) : [], profile: profile) }
    }
  }

  private func lookSoon(_ site: String, at addresses: [URL], named: ArraySlice<URL>, profile: ProfileKind) {
    guard let key = WebKitPlaybackFailures.key(site: site, profile: profile),
          syncedProfiles.contains(where: { $0.isSameJar(as: profile) }) || joinedOpenInChromium(profile).contains(site) else { return }
    // Only so many of the page's names wait for one look.
    let waiting = words[key]?.addresses ?? []
    let addresses = waiting.union(addresses + (waiting.count > 2 * PageCookieWord.cap ? [] : named))
    if let work = words[key]?.work {
      words[key] = (addresses, work)
      return
    }
    words[key] = (addresses, Task { @MainActor [weak self] in
      while let self, !Task.isCancelled, self.words[key]?.addresses.isEmpty == false {
        let wait = self.lookSpacing.wait(key, now: self.now())
        if wait > 0 { await self.lookSleep(.milliseconds(Int(wait * 1000))) }
        guard !Task.isCancelled, let addresses = self.words[key]?.addresses else { return }
        self.words[key]?.addresses = []
        self.lookSpacing.ran(key, at: self.now())
        let same = await self.looksTheSame(site, at: self.places(addresses, of: site, profile: profile), profile: profile, keeping: 64)
        if !same, !Task.isCancelled { self.runtime.engine.routing?.webKitCookiesReported(profile, site: site) }
      }
      if !Task.isCancelled { self?.words[key] = nil }
    })
  }

  /// `addresses` by origin, each with those the site's open pages there send (another path's too, so pages that take
  /// turns look the same), which get all that the bare origin does.
  private func places(_ addresses: Set<URL>, of site: String, profile: ProfileKind) -> [String: Set<URL>] {
    var places = Dictionary(grouping: addresses, by: Self.origin).mapValues { Set($0) }
    for url in openAddresses(in: .webkit, profile: profile)[site] ?? [] { places[Self.origin(url)]?.insert(url) }
    return places.mapValues { urls in
      let pages = urls.filter { !$0.path.isEmpty }
      return pages.isEmpty ? urls : pages
    }
  }

  private static func site(of url: URL) -> String? { SiteMatching.host(of: url).map(SiteMatching.site(of:)) }
  private static func origin(_ url: URL) -> String { "\(url.scheme ?? "")://\(url.host() ?? ""):\(url.port ?? 0)" }

  private func joinedOpenInChromium(_ profile: ProfileKind) -> Set<String> {
    openSites(in: .chromium, profile: profile).filter { WebKitPlaybackFailures.key(site: $0, profile: profile).map(isFollowed) ?? false }
  }

  /// The site (by key) has a mark, or is getting its first: its page may be running by then, and a check of it waits for
  /// the join's to end (`CookieTurns`).
  private func isFollowed(_ key: String) -> Bool { marks[key] != nil || joining[key] != nil }

  /// Checks `sites` of `profile`, one check at a time per profile: sites that come while it runs join its next pass.
  private func checkNow(_ sites: Set<String>, profile: ProfileKind) {
    guard !sites.isEmpty, let routing = runtime.engine.routing, let id = WebKitPlaybackFailures.key(site: "", profile: profile) else { return }
    noticed[id, default: (profile, [], nil)].sites.formUnion(sites)
    guard noticed[id]?.work == nil else { return }
    let account = routing.accountGeneration
    noticed[id]?.work = Task { @MainActor [weak self] in
      while let self, let next = self.noticed[id], !next.sites.isEmpty, !Task.isCancelled {
        self.noticed[id]?.sites = []
        await self.check(sites: next.sites.sorted(), profile: profile, loading: nil, kind: .notice, account: account)
      }
      self?.noticed[id]?.work = nil
      if self?.noticed[id]?.sites.isEmpty == true { self?.noticed[id] = nil }
    }
  }

  /// Whether Chromium said the site's (`key`) cookies changed since its mark's Chromium read began.
  private func chromiumNoticedSinceMark(_ key: String) -> Bool {
    chromiumNotices[key, default: 0] != chromiumNoticesAtMark[key, default: 0]
  }

  // MARK: Checks

  /// Checks every joined site a page loaded this run (and any whose session cookies were topped up, or Chromium said
  /// changed since its mark), in each profile, and brings the stores level where one changed. Every `checkInterval`, at
  /// quit, and before live sync reads them.
  public func checkAll() async {
    // No WebKit engine this run: WebKit's store isn't read, so there's nothing to level.
    guard !stopped, runtime.engine.routing?.webKit != nil else { return }
    var byProfile: [ProfileKind: [String]] = [:]
    for key in Set(lastEngine.keys).union(toppedUp).union(chromiumNotices.keys.filter(chromiumNoticedSinceMark)) {
      guard let (profile, site) = Self.parse(key), marks[key] != nil else { continue }
      byProfile[profile, default: []].append(site)
    }
    for (profile, sites) in byProfile.sorted(by: { "\($0.key)" < "\($1.key)" }) {
      guard let account = runtime.engine.routing?.accountGeneration else { return }
      await check(sites: sites.sorted(), profile: profile, loading: nil, kind: .check, account: account)
    }
  }

  /// Whether `site`'s first WebKit load this run waits for its session top-up: not topped up yet, and either the warm-up
  /// hasn't read Chromium yet or found session cookies of the site there.
  private func topUpDue(_ key: String, site: String, profile: ProfileKind) -> Bool {
    guard !toppedUp.contains(key) else { return false }
    guard let id = WebKitPlaybackFailures.key(site: "", profile: profile), let due = dueTopUps[id] else { return true }
    return due.contains(site)
  }

  /// The WebKit engine was made this run: once `warmUpDelay` passed (the page that made it loads first), the warm-up.
  private func startWarmUp() {
    guard warmUpTask == nil, !stopped else { return }
    // At once, while WebKit's process and its first page start: the stores ready for cookies (the first check reads them).
    if let routing = runtime.engine.routing {
      var profiles: [String: ProfileKind] = [:]
      if let id = WebKitPlaybackFailures.key(site: "", profile: .shared) { profiles[id] = .shared }
      for key in marks.keys {
        guard let (profile, _) = Self.parse(key), let id = WebKitPlaybackFailures.key(site: "", profile: profile) else { continue }
        profiles[id] = profile
      }
      for (_, profile) in profiles.sorted(by: { $0.key < $1.key }) { routing.startReadyingWebKitCookies(profile: profile) }
    }
    watchJoinedSites()
    guard !marks.isEmpty, let account = runtime.engine.routing?.accountGeneration else { return }
    let delay = warmUpDelay
    warmUpTask = Task(priority: .utility) { @MainActor [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      await self?.warmUp(account: account)
    }
  }

  /// Tops up, in each profile with joined sites, the session cookies of the ones with some in Chromium, so their first
  /// WebKit load this run waits for nothing: one read of Chromium's store per profile, then a check of those sites alone.
  /// Only while the WebKit engine runs (it's never made for this), and only for `account` (nil: the open one).
  public func warmUp(account: Int? = nil) async {
    guard let routing = runtime.engine.routing, routing.webKit != nil else { return }
    let account = account ?? routing.accountGeneration
    guard routing.accountGeneration == account else { return }
    var byProfile: [String: (profile: ProfileKind, sites: Set<String>)] = [:]
    for key in marks.keys {
      guard let (profile, site) = Self.parse(key), let id = WebKitPlaybackFailures.key(site: "", profile: profile) else { continue }
      byProfile[id, default: (profile, [])].sites.insert(site)
    }
    for (id, joined) in byProfile.sorted(by: { $0.key < $1.key }) where dueTopUps[id] == nil {
      guard let chromium = await routing.cookies(profile: joined.profile, mayBeIn: joined.sites, in: .chromium),
            routing.accountGeneration == account else { return }
      let partitionsKnown = routing.knowsCookiePartitions(profile: joined.profile)
      let withSession = Set(chromium.lazy.filter { $0.isSession && $0.partitionKey == nil && (partitionsKnown || !$0.isSecure) }
        .compactMap { WebsiteDataCatalog.site(ofCookieDomain: $0.domain) })
      let due = joined.sites.intersection(withSession)
      dueTopUps[id] = due
      let sites = due.filter { site in WebKitPlaybackFailures.key(site: site, profile: joined.profile).map { !toppedUp.contains($0) } ?? false }
      if !sites.isEmpty {
        await check(sites: sites.sorted(), profile: joined.profile, loading: nil, kind: .warmUp, account: account)
      }
    }
  }

  /// WebKit's cookies of `profile` (nil: of every profile) may have changed: its store reported a change (a page set or
  /// cleared some, by a load, a script or a request), or Dew wrote, cleared or deleted them. Each joined site with a
  /// WebKit page open there reads as last changed in WebKit, so its next Chromium load checks it (once that page closes
  /// too). Reports are per profile and come for every change, the follow's own writes too, so a site whose WebKit page
  /// is open is marked by any of them: that only decides which store leads when both changed. With `site` (a look saw its
  /// change) it's that site's alone. The stamp moves all the same: it stands for "nothing in the store changed", which
  /// costs another site's next Chromium load one read at most, where a change it missed would cost a sign-in.
  private func webKitCookiesChanged(profile: ProfileKind, site: String?) {
    webKitChanges &+= 1
    webKitStamps[WebKitPlaybackFailures.key(site: "", profile: profile) ?? "", default: 0] &+= 1
    for page in runtime.liveBrowsers() where page.pageEngine == .webkit && !page.state.isCrashed {
      guard page.profile.isSameJar(as: profile),
            let its = (page.state.documentURL ?? page.state.url).flatMap(Self.site(of:)), site == nil || site == its,
            let key = WebKitPlaybackFailures.key(site: its, profile: page.profile), marks[key] != nil else { continue }
      lastEngine[key] = .webkit
    }
  }

  private func startChecks() {
    guard checkLoop == nil, !stopped, !marks.isEmpty else { return }
    let interval = checkInterval
    checkLoop = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: interval) } catch { return }
        await self?.checkAll()
      }
    }
  }

  /// The app quits or the account's profiles close: one last check of the sites loaded this run, then WebKit's stores
  /// of their profiles are written to disk (WebKit writes a change a few seconds later, which a quit can cut short). Each
  /// part gives up at `budget`, so a quit never waits longer on it. It levels this Mac's two stores only: cookie sync's
  /// last check comes after it (`LiveSyncService.cookiesAtQuit`), and sends what it leveled.
  public func finish(within budget: Duration = .milliseconds(1500)) async {
    await CookieTurns.run(within: budget) { [weak self] in await self?.checkAll() }
    if let routing = runtime.engine.routing, routing.webKit != nil {
      var profiles: [ProfileKind] = []
      for key in Set(lastEngine.keys).union(toppedUp) {
        if let (profile, _) = Self.parse(key), !profiles.contains(profile) { profiles.append(profile) }
      }
      await CookieTurns.run(within: budget) {
        for profile in profiles { _ = await routing.flushCookiesConfirmed(profile: profile, in: .webkit) }
      }
    }
    stop()
  }

  /// Stops the periodic checks, the warm-up and Chromium's notices (the app quits, or the account's profiles close), for
  /// good: nothing starts them again (`stopped`).
  public func stop() {
    stopped = true
    checkLoop?.cancel()
    checkLoop = nil
    warmUpTask?.cancel()
    warmUpTask = nil
    for (_, entry) in noticed { entry.work?.cancel() }
    noticed = [:]
    for (_, entry) in spaced { entry.work.cancel() }
    spaced = [:]
    spacing.forget()
    unseenSpacing.forget()
    lookSpacing.forget()
    looks = [:]
    for (_, entry) in gathering { entry.work.cancel() }
    gathering = [:]
    for (_, entry) in words { entry.work.cancel() }
    words = [:]
    if let routing = runtime.engine.routing {
      for (_, entry) in watched { routing.unwatchChromiumCookies(.follow, profile: entry.profile) }
    }
    watched = [:]
    watchStale = true
  }

  private static func parse(_ key: String) -> (ProfileKind, String)? {
    guard let bar = key.lastIndex(of: "|") else { return nil }
    let profile = key[..<bar], site = String(key[key.index(after: bar)...])
    if profile == "shared" { return (.shared, site) }
    if profile.hasPrefix("isolated:") { return (.isolated(id: String(profile.dropFirst("isolated:".count))), site) }
    return nil
  }

  /// The profile's WebKit stamp: its reports and Dew's writes there, and those of a profile with no key.
  private func webKitStamp(_ profile: ProfileKind) -> Int {
    (WebKitPlaybackFailures.key(site: "", profile: profile).flatMap { webKitStamps[$0] } ?? 0) &+ (webKitStamps[""] ?? 0)
  }

  /// Whether WebKit's cookies of every one of `sites` are known unchanged since its mark, with no read of WebKit's store:
  /// no change reported or written there since the mark's read began, and no WebKit page of the site open between that
  /// read and the mark, or come since (`goesAtOnce` takes none open now). A page's own change goes unreported before macOS
  /// 27, and on macOS 27 is reported some time after its store has it, so a page of the site that just closed may have
  /// made one.
  private func webKitUnchanged(since sites: [String], profile: ProfileKind) -> Bool {
    let stamp = webKitStamp(profile)
    return sites.allSatisfy { site in
      guard let key = WebKitPlaybackFailures.key(site: site, profile: profile), marks[key] != nil,
            let against = markedAgainst[key], against.stamp == stamp else { return false }
      return !webKitPageSinceMark(key)
    }
  }

  /// Whether a WebKit page of the site (`key`) was open between its mark's WebKit read and the mark, or came since (a
  /// WebKit document of it). False for a mark from an earlier run: a WebKit page of the site this run counts a document.
  private func webKitPageSinceMark(_ key: String) -> Bool {
    markedAgainst[key].map { $0.webKitPageOpen || webKitDocuments[key, default: 0] != $0.documents } ?? false
  }

  /// Whether `store` has `cookie` as a write of it leaves it: its value under its key, or no cookie under its key for an
  /// expired one (a deletion).
  private static func has(_ cookie: CookieRecord, in store: [CookieRecord]) -> Bool {
    let stored = store.first { $0.key == cookie.key }
    return cookie.isExpired(at: Date()) ? stored == nil : stored?.value == cookie.value
  }

  /// Whether a store holds any of a copy's writes. A copy that sets cookies is judged by those: a store that lost the
  /// writes reads back without them, and maybe empty, which a delete alone can't tell from a delete that landed. A copy
  /// that only deletes (a sign-out) is judged by its deletes: kept at the old mark, the site's next check would take that
  /// copy for WebKit's own change and copy WebKit's signed-out set back over a sign-in Chromium had meanwhile.
  static func holdsAny(of writes: [CookieRecord], in store: [CookieRecord], now: Date = Date()) -> Bool {
    let sets = writes.filter { !$0.isExpired(at: now) }
    return (sets.isEmpty ? writes : sets).contains { has($0, in: store) }
  }

  /// Whether a WebKit page of `site` is open (`openSites`).
  private func webKitPageOpen(of site: String, profile: ProfileKind) -> Bool {
    openSites(in: .webkit, profile: profile).contains(site)
  }

  /// The sites with a page open in `engine`: a page whose load still waits for the site's cookies included, and the page
  /// an engine switch or Back is leaving (no longer the tab's, still live under the switch's cover until the new page
  /// draws: `TabRuntime.leavingBrowsers`).
  private func openSites(in engine: PageEngine, profile: ProfileKind) -> Set<String> {
    Set(openAddresses(in: engine, profile: profile).keys)
  }

  /// `openSites`, with the addresses each site's pages have.
  private func openAddresses(in engine: PageEngine, profile: ProfileKind) -> [String: Set<URL>] {
    // A held page has no address of its own yet (its first load hasn't started): the one it waits to load counts.
    let held = Dictionary(runtime.heldLoads.values.map { ($0.page, $0.url) }, uniquingKeysWith: { first, _ in first })
    var sites: [String: Set<URL>] = [:]
    for page in runtime.liveBrowsers() + runtime.leavingBrowsers {
      guard page.pageEngine == engine, page.profile.isSameJar(as: profile), !page.state.isCrashed else { continue }
      for url in [held[ObjectIdentifier(page)], page.state.documentURL ?? page.state.url].compactMap(\.self) {
        if let host = SiteMatching.host(of: url) { sites[SiteMatching.site(of: host), default: []].insert(url) }
      }
    }
    return sites
  }

  /// The engines with a page of `site` open, by what each shows: never a page whose load still waits for its site's
  /// cookies (`TabRuntime.heldLoads`), which hasn't shown the site yet (a frozen page coming back shows its old document
  /// meanwhile).
  private func livePages(of site: String, profile: ProfileKind) -> Set<PageEngine> {
    let held = Set(runtime.heldLoads.values.map(\.page))
    return Set(runtime.liveBrowsers().filter { page in
      page.profile.isSameJar(as: profile) && !page.state.isCrashed && !held.contains(ObjectIdentifier(page))
        && (page.state.documentURL ?? page.state.url).flatMap(SiteMatching.host(of:)).map(SiteMatching.site(of:)) == site
    }.map(\.pageEngine))
  }

  /// One pass over `sites` of `profile`: joins the ones without a mark when a WebKit page is loading them, copies what
  /// changed, tops up session cookies, and takes the marks again. `release`: called once nothing more goes into the
  /// loading engine's store, so the page's request can go: for a WebKit load with nothing new in Chromium for it, right
  /// after Chromium's read (the rest goes on after the request); otherwise when the check ends.
  private func check(sites: [String], profile: ProfileKind, loading: PageEngine?, kind: Report.Kind,
                     account: Int, release: @MainActor () -> Void = {}, loadGone: @escaping @MainActor () -> Bool = { false },
                     goesAfterWait: (@MainActor () -> Bool)? = nil) async {
    defer { release() }
    guard let routing = runtime.engine.routing, routing.accountGeneration == account else { return }
    // One job at a time reads or writes the profile's stores (`CookieTurns`): never a set live sync or another check is
    // halfway through writing. A load's check goes before waiting background ones. A store call that never answers holds
    // the turn only until its lease ends: from then this check writes and marks nothing (`current`).
    let turn = await runtime.webKitRouting.cookieTurns.take(profile, kind == .load ? .load : .background)
    defer { turn.give() }
    func current() -> Bool { turn.isHeld && routing.accountGeneration == account }
    guard current() else { return }
    // A waiting Chromium load, asked again with the turn: the job it waited for (a check of every site) may have left its
    // sites level, with nothing reported in WebKit since. The whole at-once rule (`goesAtOnce`: no WebKit page of the
    // site open, or open since that job's mark): the load goes now, with no read of either store.
    if loading == .chromium, let goesAfterWait, goesAfterWait() {
      release()
      return
    }
    let started = ContinuousClock.now
    // The WebKit store is made for a join (as the page about to load would make it); otherwise read only if one exists.
    if loading == .webkit { _ = routing.webKitEngine() }
    // The sites this check joins (a WebKit load's, with no mark yet): watched, and their notices counted, from before
    // Chromium's read (`joining`).
    let joiningKeys = loading == .webkit
      ? sites.compactMap { site in WebKitPlaybackFailures.key(site: site, profile: profile).flatMap { marks[$0] == nil ? $0 : nil } } : []
    for key in joiningKeys { joining[key, default: 0] += 1 }
    defer {
      for key in joiningKeys { joining[key] = joining[key].flatMap { $0 > 1 ? $0 - 1 : nil } }
      if !joiningKeys.isEmpty { watchStale = true }
    }
    if !joiningKeys.isEmpty {
      watchStale = true
      watchJoinedSites()
    }
    // Each store gives only the cookies that can be the sites' (`WebKitCookieJars.domain(_:mayBeIn:)`), and WebKit's is
    // read while Chromium's is (it readies on its first read in the run).
    let siteSet = Set(sites)
    let changesBefore = webKitChanges
    // What the marks are taken against (`markedAgainst`): WebKit's stamp and documents as its read begins.
    let profileID = WebKitPlaybackFailures.key(site: "", profile: profile)
    let stampBefore = webKitStamp(profile)
    let documentsBefore = Dictionary(uniqueKeysWithValues: sites.compactMap { site in
      WebKitPlaybackFailures.key(site: site, profile: profile).map { ($0, webKitDocuments[$0, default: 0]) }
    })
    let webKitPagesBefore = Set(sites.filter { webKitPageOpen(of: $0, profile: profile) })
    // What Chromium had said of each site as its read begins (`chromiumNoticedSinceMark`).
    let noticesBefore = Dictionary(uniqueKeysWithValues: sites.compactMap { site in
      WebKitPlaybackFailures.key(site: site, profile: profile).map { ($0, chromiumNotices[$0, default: 0]) }
    })
    // Chromium's read says which of its cookies are partitioned (patch 0119), and partitioned ones are left out of every
    // read here (`WebKitCookieJars.cookies(of:in:)`). An engine whose read can't say leaves every Secure cookie out, in
    // both stores, as only Secure cookies can be partitioned: none goes into WebKit, and none of WebKit's into Chromium,
    // nor is one deleted there for lacking in the other.
    let partitionsKnown = routing.knowsCookiePartitions(profile: profile)
    func followed(_ store: [CookieRecord]) -> [CookieRecord] { partitionsKnown ? store : store.filter { !$0.isSecure } }
    // Each read's cookies by site, and each site's level key (`WebKitCookieJars.levelKey`), sorted off the main thread as
    // part of the read.
    typealias Sorted = (bySite: [String: [CookieRecord]], levelKeys: [String: String], prints: [String: WebKitCookieJars.Prints])
    func sorted(_ store: [CookieRecord]?) async -> Sorted? {
      guard let store = store.map(followed) else { return nil }
      return await Task.detached(priority: .userInitiated) { () -> Sorted in
        let bySite = WebKitCookieJars.cookiesBySite(siteSet, in: store)
        return (bySite, bySite.mapValues(WebKitCookieJars.levelKey), bySite.mapValues(WebKitCookieJars.prints))
      }.value
    }
    // A site with no cookies in a store.
    let noPrints = WebKitCookieJars.prints([])
    func bySite(_ store: [CookieRecord]?) async -> [String: [CookieRecord]]? { await sorted(store)?.bySite }
    let webKitRead = Task { @MainActor () -> (cookies: [CookieRecord]?, sorted: Sorted?, at: ContinuousClock.Instant) in
      let cookies = await routing.cookies(profile: profile, mayBeIn: siteSet, in: .webkit)
      return (cookies, await sorted(cookies), ContinuousClock.now)
    }
    guard let chromiumAll = await routing.cookies(profile: profile, mayBeIn: siteSet, in: .chromium),
          let chromiumSorted = await sorted(chromiumAll) else { return }
    let chromiumBySite = chromiumSorted.bySite
    let chromiumAt = ContinuousClock.now
    if !partitionsKnown, !saidSecureLeftOut, chromiumAll.contains(where: \.isSecure) {
      saidSecureLeftOut = true
      log?("webkit cookies: this engine's read can't tell partitioned cookies: Secure ones stay out of the follow")
    }
    // A WebKit load waits only for what goes into WebKit's store. With nothing new in Chromium for any of its sites, the
    // page's request goes now, and WebKit's read, what goes to Chromium and the marks come after it.
    let newInChromium = Set(sites.filter {
      chromiumHasNew(for: $0, in: chromiumBySite[$0] ?? [], prints: chromiumSorted.prints[$0] ?? noPrints, profile: profile)
    })
    if loading == .webkit, newInChromium.isEmpty { release() }
    let answer = await webKitRead.value
    guard let webKitSorted = answer.sorted, current() else { return }
    let webKitBySite = webKitSorted.bySite
    // WebKit's read was this check's last wait (it ended after Chromium's), and nothing has waited since: a write into
    // WebKit now needs no new read first, which would only be taken at this same point again.
    var webKitReadIsLast = answer.at >= chromiumAt
    // A Chromium load waits only for what goes into Chromium's store: from WebKit, and only for a joined site whose
    // WebKit set changed since its mark. With none, the page's request goes now.
    if loading == .chromium, !sites.contains(where: { site in
      guard let key = WebKitPlaybackFailures.key(site: site, profile: profile), let mark = marks[key] else { return false }
      return WebKitCookieJars.changed(webKitSorted.prints[site] ?? noPrints, in: .webkit, since: mark)
    }) {
      release()
    }
    // What of Chromium's cookies of a site may go into WebKit: its unpartitioned ones that haven't expired since the read.
    let now = Date()
    func copyable(_ site: String) -> [CookieRecord] { (chromiumBySite[site] ?? []).filter { !$0.isExpired(at: now) } }
    var touched: [String] = [], marked: [String] = [], written = 0, joined = 0, marksTaken = 0
    var wrote: Set<PageEngine> = []
    // The keys each site's writes into each store were: the mark takes what the store has now for these alone (`marks`).
    var writtenKeys: [String: [PageEngine: Set<CookieRecord.Key>]] = [:]
    // What each site's WebKit writes were, when WebKit said it stored any (`marks`: a store that lost them all).
    var webKitWrites: [String: [CookieRecord]] = [:]
    for site in sites {
      guard let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { continue }
      let chromium = chromiumBySite[site] ?? [], webKit = webKitBySite[site] ?? []
      var toWebKit: [CookieRecord] = [], toChromium: [CookieRecord] = []
      // A top-up counts as done once its writes are in (a WebKit load meanwhile still waits for them).
      var toppingUp = false
      if let mark = marks[key] {
        if loading == .webkit || kind == .warmUp, !toppedUp.contains(key) {
          // WebKit lost its session cookies at quit: Chromium's come back before the run's first WebKit request.
          let lacking = WebKitCookieJars.writes(from: chromium, into: webKit, targetEngine: .webkit, copy: .missing(sessionOnly: true))
          if lacking.isEmpty {
            toppedUp.insert(key)
          } else {
            toWebKit += WebKitCookieJars.writes(from: copyable(site), into: webKit, targetEngine: .webkit, copy: .missing(sessionOnly: true))
            toppingUp = true
          }
        }
        // Both changed with no page open: the site's latest load leads (this run's, else the mark's).
        var latest = mark
        latest.loaded = lastEngine[key] ?? mark.loaded
        // Level sets (the step's first test, its key worked out with the read): nothing else to decide.
        let level = chromiumSorted.levelKeys[site, default: ""] == webKitSorted.levelKeys[site, default: ""]
        let step: WebKitCookieJars.Step = level ? .level
          : WebKitCookieJars.step(chromium: chromium, webKit: webKit, mark: latest, livePages: livePages(of: site, profile: profile),
                                  opensIn: runtime.webKitRouting.engine(forSite: site, profile: profile),
                                  prints: [.chromium: chromiumSorted.prints[site] ?? noPrints, .webkit: webKitSorted.prints[site] ?? noPrints])
        // A store moved since the mark (not an echo of the follow's own write, which finds them level): one of the site's
        // changes, for its spacing.
        if step != .level { spacing.ran(key, at: self.now()) }
        switch step {
        case .level: break
        case .copy(from: .chromium):
          toWebKit = WebKitCookieJars.writes(from: copyable(site), into: webKit, targetEngine: .webkit, copy: .mirror)
        case .copy(from: .webkit):
          toChromium = WebKitCookieJars.writes(from: webKit, into: chromium, targetEngine: .chromium, copy: .mirror)
        case .wait:
          log?("webkit cookies: a site changed in both engines while both have its pages: left until one closes")
          continue
        }
      } else {
        guard loading == .webkit else { continue }
        // The join: Chromium's cookies WebKit lacks go in, and what WebKit already has (a page there before) stays and
        // goes to Chromium. Nothing is deleted.
        toWebKit = WebKitCookieJars.writes(from: copyable(site), into: webKit, targetEngine: .webkit, copy: .missing(sessionOnly: false))
        toChromium = WebKitCookieJars.writes(from: webKit, into: chromium, targetEngine: .chromium, copy: .merge)
        toppedUp.insert(key)
        joined += 1
      }
      // Each store is read again just before its writes (WebKit's not when its read was the check's last wait): a
      // cookie a page set since the first read (a sign-in there meanwhile) isn't overwritten, and the site keeps its old
      // mark, so the next check sees the change.
      var raced = false
      for (target, writes) in [(PageEngine.webkit, toWebKit), (.chromium, toChromium)] where !writes.isEmpty {
        let read = target == .webkit ? webKit : chromium
        let now: [CookieRecord]
        if target == .webkit, webKitReadIsLast, webKitChanges == changesBefore {
          now = read
        } else {
          guard let reread = await routing.cookies(profile: profile, mayBeIn: [site], in: target), current() else {
            return
          }
          now = followed(WebKitCookieJars.cookies(of: site, in: reread))
        }
        webKitReadIsLast = false
        let changed = WebKitCookieJars.changedSince(read: read, now: now)
        let kept = writes.filter { !changed.contains($0.key) }
        raced = raced || kept.count < writes.count
        // Awaited: each write is in the store before the page's request goes.
        if !kept.isEmpty {
          guard current() else { return }
          writtenKeys[site, default: [:]][target] = Set(kept.map(\.key))
          var stored = await routing.importFollowedCookies(kept, profile: profile, in: target,
                                                           while: { turn.isHeld && (target != loading || !loadGone()) })
          if target == loading, loadGone() {
            // The load went past its wait (`loadWait`) during these writes: its page's answer may be setting the
            // site's cookies now. The writes stopped; each one left goes only after a read of the store finds the page
            // hasn't set that cookie since the check's read (a cookie it set stays, and the site keeps its old mark).
            for cookie in kept {
              guard let reread = await routing.cookies(profile: profile, mayBeIn: [site], in: target),
                    current() else { return }
              let current = followed(WebKitCookieJars.cookies(of: site, in: reread))
              if Self.has(cookie, in: current) { continue }
              if WebKitCookieJars.changedSince(read: read, now: current).contains(cookie.key) {
                raced = true
                continue
              }
              stored += await routing.importFollowedCookies([cookie], profile: profile, in: target)
            }
          }
          if target == .webkit {
            webKitChanges &+= 1
            webKitStamps[profileID ?? "", default: 0] &+= 1
          }
          webKitReadIsLast = false
          written += stored
          wrote.insert(target)
          if target == .webkit, stored > 0 { webKitWrites[site] = kept }
        }
        guard current() else { return }
      }
      if toppingUp { toppedUp.insert(key) }
      touched.append(site)
      if !raced { marked.append(site) }
    }
    guard current() else { return }
    // Each store whose set of a site to mark differs from that site's last mark is on disk before the mark is saved: one
    // this check wrote, and one that changed on its own (the change it copied, or a change a level check finds both
    // stores already have). A mark saved first, and the change then lost to a kill (Chromium writes its cookies to disk
    // every 30 s, WebKit a few seconds after a change), would take the store that lost it, back at its old set, for the
    // one that changed, and copy that set back over the other: a sign-out undone. Unconfirmed, no site takes a mark, and
    // the store stays owed its flush: a later check of the profile flushes it before any mark, even with nothing to
    // write itself (two stores level only in memory aren't level). The old mark tells the stores apart again meanwhile
    // (one still at its old set, or both level at the new one).
    var owed = wrote.union(profileID.flatMap { unflushed[$0] } ?? [])
    for site in marked {
      guard owed.count < PageEngine.allCases.count, let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { continue }
      for (engine, read) in [(PageEngine.chromium, chromiumSorted), (.webkit, webKitSorted)] where !owed.contains(engine) {
        let changed = marks[key].map { WebKitCookieJars.changed(read.prints[site] ?? noPrints, in: engine, since: $0) }
          ?? !(read.bySite[site] ?? []).isEmpty
        if changed { owed.insert(engine) }
      }
    }
    var flushMilliseconds = 0
    if !marked.isEmpty, !owed.isEmpty {
      // Both stores at once: the flush adds at most `flushWait` to the check, and to a load waiting on it.
      let flushStarted = ContinuousClock.now
      let wait = flushWait
      let flushes = PageEngine.allCases.filter(owed.contains).map { target in
        (target, Task { @MainActor in await routing.flushFollowedCookies(profile: profile, in: target, within: wait) })
      }
      var notOnDisk: Set<PageEngine> = []
      for (target, flush) in flushes {
        if !(await flush.value) { notOnDisk.insert(target) }
      }
      flushMilliseconds = Int((ContinuousClock.now - flushStarted) / .milliseconds(1))
      guard current() else { return }
      if let profileID { unflushed[profileID] = notOnDisk.isEmpty ? nil : notOnDisk }
      if !notOnDisk.isEmpty {
        log?("webkit cookies: a store written didn't confirm it's on disk: no mark taken, the next check settles it")
        marked = []
      }
    } else if let profileID, !wrote.isEmpty {
      unflushed[profileID, default: []].formUnion(wrote)
    }
    // The marks: each store's set as the check first read it, with what the store has now for the keys it wrote (as it
    // stored them: a form of its own, a write it didn't take). Anything else a page changed since that read isn't in the
    // mark, so it shows as a change at the next check (a written key a page changed before the write's own read wasn't
    // written, and the site took no mark); a store written is read again for this.
    if !marked.isEmpty {
      let chromiumNow = wrote.contains(.chromium)
        ? await bySite(await routing.cookies(profile: profile, mayBeIn: siteSet, in: .chromium)) : chromiumBySite
      let webKitNow = wrote.contains(.webkit) ? await bySite(await routing.cookies(profile: profile, mayBeIn: siteSet, in: .webkit)) : webKitBySite
      guard current(), let chromiumNow, let webKitNow else { return }
      // Each mark's sets here; their hashes are worked out off the main thread (hundreds of sites take a while), and a
      // mark is kept only if the site's mark is still the one this check started from.
      var toMark: [(key: String, site: String, previous: WebKitCookieJars.Mark?, edits: Int, chromium: [CookieRecord],
                    webKit: [CookieRecord], lead: PageEngine, loaded: PageEngine?)] = []
      for site in marked {
        guard let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { continue }
        // A store that lost the writes holds none of them (one not ready for cookies yet): the site takes no mark, and its
        // next WebKit load copies again.
        if let writes = webKitWrites[site], !Self.holdsAny(of: writes, in: webKitNow[site] ?? []) {
          toppedUp.remove(key)
          log?("webkit cookies: WebKit's store has none of the \(writes.count) written: tried again at the next load")
          continue
        }
        let previous = marks[key]
        let loaded = loading ?? lastEngine[key] ?? previous?.loaded
        if let loading { lastEngine[key] = loading }
        func set(_ engine: PageEngine, read: [String: [CookieRecord]], now: [String: [CookieRecord]]) -> [CookieRecord] {
          let mine = read[site] ?? []
          guard let keys = writtenKeys[site]?[engine] else { return mine }
          return mine.filter { !keys.contains($0.key) } + (now[site] ?? []).filter { keys.contains($0.key) }
        }
        toMark.append((key, site, previous, markEdits[key, default: 0], set(.chromium, read: chromiumBySite, now: chromiumNow),
                       set(.webkit, read: webKitBySite, now: webKitNow), loaded ?? previous?.lead ?? .webkit, loaded))
      }
      let made = await Task.detached(priority: .userInitiated) {
        toMark.map { WebKitCookieJars.mark(chromium: $0.chromium, webKit: $0.webKit, lead: $0.lead, loaded: $0.loaded) }
      }.value
      if let whileMarking { await whileMarking() }
      guard current() else { return }
      // In one assignment: each change of `marks` works out the joined sites again.
      var kept = marks
      for (input, mark) in zip(toMark, made) where kept[input.key] == input.previous && markEdits[input.key, default: 0] == input.edits {
        kept[input.key] = mark
        markedAgainst[input.key] = (stampBefore, documentsBefore[input.key] ?? 0,
                                    webKitPagesBefore.contains(input.site) || webKitPageOpen(of: input.site, profile: profile))
        chromiumNoticesAtMark[input.key] = noticesBefore[input.key] ?? 0
        marksTaken += 1
      }
      // A check that found nothing leaves every mark as it was: nothing to work out again, and nothing to save.
      let marksChanged = kept != marks
      if marksChanged { marks = kept }
      watchJoinedSites()
      // A change Chromium told of while these sites joined: a WebKit page of one has it now, as after a later notice.
      let toldWhileJoining = Set(joiningKeys.filter { kept[$0] != nil && chromiumNoticedSinceMark($0) }.compactMap { Self.parse($0)?.1 })
      if !toldWhileJoining.isEmpty { chromiumCookiesChanged(CookieChangeNotice(sites: toldWhileJoining), profile: profile) }
      if marksChanged { await saveOffMain() }
    }
    let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
    let report = Report(kind: joined > 0 ? .join : kind, sites: touched.count, written: written, milliseconds: ms, marked: marksTaken,
                        flushMilliseconds: flushMilliseconds)
    reports.append(report)
    if reports.count > 50 { reports.removeFirst(reports.count - 50) }
    if written > 0 || joined > 0 || kind != .check {
      log?("webkit cookies: \(report.kind.rawValue) of \(report.sites) site(s): \(written) written in \(ms) ms"
           + (flushMilliseconds > 0 ? " (\(flushMilliseconds) ms of it the flush)" : ""))
    }
    startChecks()
  }

  /// Whether Chromium's cookies of `site` (`mine`: its cookies as read, `prints` their hashes) may have to go into WebKit
  /// before a WebKit request: a site that hasn't joined with cookies in Chromium, a joined one whose Chromium set changed
  /// since its mark, or one whose session cookies haven't come back into WebKit this run while Chromium has some. Nothing
  /// else a check does writes WebKit's store.
  private func chromiumHasNew(for site: String, in mine: [CookieRecord], prints: WebKitCookieJars.Prints, profile: ProfileKind) -> Bool {
    guard let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { return false }
    guard let mark = marks[key] else { return !mine.isEmpty }
    if !toppedUp.contains(key), mine.contains(where: \.isSession) { return true }
    return WebKitCookieJars.changed(prints, in: .chromium, since: mark)
  }

  /// The marks kept in the account's settings, a site with no cookies in either store's too: its next run's loads then
  /// wait for nothing a join would. Written only when they changed.
  /// `save()` with the encoding off the main thread: written only if the marks didn't change meanwhile (else saved as they
  /// are now).
  private func saveOffMain() async {
    let snapshot = marks
    let data = await Task.detached(priority: .userInitiated) { () -> Data? in
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      return try? encoder.encode(snapshot)
    }.value
    guard marks == snapshot else { return save() }
    guard let data, data != savedMarks else { return }
    savedMarks = data
    defaults.set(data, forKey: Self.marksKey)
  }

  private func save() {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let data = try? encoder.encode(marks), data != savedMarks else { return }
    savedMarks = data
    defaults.set(data, forKey: Self.marksKey)
  }
  private var savedMarks: Data?
}

/// Opens once: what a load waits for (`WebKitCookieFollow.ready`).
@MainActor
final class LoadGate {
  private(set) var isOpen = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func open() {
    guard !isOpen else { return }
    isOpen = true
    let resumed = waiting
    waiting = []
    for waiter in resumed { waiter.resume() }
  }

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiting.append($0) }
  }
}

/// How often a site that keeps changing its cookies gets a check its change started: while fewer than `burst` checks in a
/// `window` found it changed (a store moved since its mark), at once (a sign-in or a sign-out keeps its speed, its echoes
/// not counting); then at most one every `gap`, until fewer than `burst` changed checks fall within the last `window`
/// again (about 20 s after its last change, when they came `gap` apart). Checks before a load, at quit, before sync and
/// the periodic ones aren't spaced, and their findings count too.
struct CookieCheckSpacing {
  var burst = 5
  var window: TimeInterval = 60
  var gap: TimeInterval = 10
  private var runs: [String: [Date]] = [:]

  /// How long `key`'s next check waits (0: at once).
  func wait(_ key: String, now: Date) -> TimeInterval {
    let recent = (runs[key] ?? []).filter { now.timeIntervalSince($0) < window }
    guard recent.count >= burst, let last = recent.last else { return 0 }
    return max(0, gap - now.timeIntervalSince(last))
  }

  mutating func ran(_ key: String, at now: Date) {
    runs[key] = ((runs[key] ?? []).filter { now.timeIntervalSince($0) < window } + [now]).suffix(burst)
  }

  /// Forgets `key`'s checks (every key's with none): a profile deleted, or the follow stopped for another account.
  mutating func forget(_ key: String? = nil) {
    if let key { runs[key] = nil } else { runs = [:] }
  }
}
