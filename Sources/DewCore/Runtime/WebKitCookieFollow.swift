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
/// - Every `checkInterval`, at quit, and before live sync reads the stores (`checkAll`).
///
/// What WebKit can't hold isn't copied: partitioned (CHIPS) cookies (Chromium's cookie manager can't tell them, so
/// every copy of a Secure cookie into WebKit is checked against DevTools' read, as the old sign-in carry-over was:
/// `WebKitCookiePort`; only Secure cookies can be partitioned),
/// and third-party ones (WebKit as Dew runs it blocks them). Session cookies: WebKit loses them at quit and Chromium
/// keeps them, so they're copied back into WebKit at a site's first WebKit load each run. A WebKit load waits only while
/// something goes into WebKit's store for it. Private profiles never join.
@MainActor
public final class WebKitCookieFollow {
  /// Per account (its settings): each joined site's mark, by `WebKitPlaybackFailures.key(site:profile:)`.
  public static let marksKey = "webKitCookieJars"

  /// One join, top-up or check: what it did and how long it took (no site, no cookie). The latest are kept for tests
  /// and the log.
  public struct Report: Sendable, Equatable {
    public enum Kind: String, Sendable { case join, load, check, warmUp }
    public var kind: Kind
    public var sites: Int
    public var written: Int
    public var milliseconds: Int
    /// The sites whose marks it took (a site it left without one is checked again at its next load).
    public var marked = 0
  }

  private unowned let runtime: TabRuntime
  private let defaults: UserDefaults
  /// Log lines (counts and times; never a site, a URL or a cookie).
  var log: (@MainActor (String) -> Void)?
  public private(set) var reports: [Report] = []
  /// How often the joined sites are checked while Dew runs.
  public var checkInterval: Duration = .seconds(300)
  /// Waits between tries of a hidden Chromium page's DevTools read while it starts. Tests shorten it.
  var hiddenPageRetry: Duration = .milliseconds(10)
  /// How many times a new hidden page is asked before its read counts as failed (3 s at `hiddenPageRetry`).
  var hiddenPageTries = 300

  private var marks: [String: WebKitCookieJars.Mark] { didSet { joinedSites = Self.sites(of: marks) } }
  /// The sites any profile joined: a Chromium page of none of them waits for nothing (`needsWork`, checked in memory).
  private var joinedSites: Set<String> = []
  /// How long a page's load waits for its site's cookies at most: past it, the load goes as things are, and the copy
  /// goes on unwaited (a store that doesn't answer).
  public var loadWait: Duration = .seconds(3)
  /// The engine of each joined site's latest main-frame document this run.
  private var lastEngine: [String: PageEngine] = [:]
  /// Sites whose session cookies were copied back into WebKit this run.
  private var toppedUp: Set<String> = []
  private var inFlight: [String: (work: Task<Void, Never>, gate: LoadGate)] = [:]
  /// Per profile, once this run's warm-up read Chromium: the joined sites with session cookies there, each due its top-up
  /// (the rest need none, so their loads don't wait for one). No entry: not warmed up yet, every joined site is due.
  private var dueTopUps: [String: Set<String>] = [:]
  /// The run's warm-up (`warmUp()`), started when the WebKit engine is made, after `warmUpDelay`.
  private var warmUpTask: Task<Void, Never>?
  var warmUpDelay: Duration = .seconds(1)
  var warmUpStarted: Bool { warmUpTask != nil }
  /// Bumped at each change WebKit's store reports or Dew makes there: a check's write into WebKit takes its own read as
  /// still current only when none came since.
  private var webKitChanges = 0
  private var checkLoop: Task<Void, Never>?
  /// A hidden Chromium page per profile for DevTools' read when no Chromium page of the profile is open; it closes after
  /// `hiddenPageLife` without use.
  private var hiddenPages: [String: (page: any BrowserHandle, account: Int, closing: Task<Void, Never>?)] = [:]
  var hiddenPageLife: Duration = .seconds(60)

  init(runtime: TabRuntime, defaults: UserDefaults) {
    self.runtime = runtime
    self.defaults = defaults
    marks = (defaults.data(forKey: Self.marksKey)).flatMap { try? JSONDecoder().decode([String: WebKitCookieJars.Mark].self, from: $0) } ?? [:]
    joinedSites = Self.sites(of: marks)
    if let routing = runtime.engine.routing {
      routing.onWebKitMade = { [weak self] in self?.startWarmUp() }
      routing.onWebKitCookiesChanged = { [weak self] in self?.webKitCookiesChanged(profile: $0) }
      routing.onCookiesWritten = { [weak self] profile, cookies, engine in self?.cookiesWritten(cookies, profile: profile, in: engine) }
      // The engine made before this follow (another account's run, or a run whose follow came later): its warm-up now.
      if routing.webKit != nil { Task { @MainActor [weak self] in self?.startWarmUp() } }
    }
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

  /// Forgets a site's mark in the profile: it joins again at its next WebKit load (tests).
  public func forget(site: String, profile: ProfileKind) {
    guard let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { return }
    marks[key] = nil
    lastEngine[key] = nil
    toppedUp.remove(key)
    save()
  }

  /// Forgets what this run did, as a new run starts with: no site topped up or loaded, no warm-up
  /// (tests of a run's first loads; the marks stay, without their session cookies' part, as a relaunch reads them).
  public func startOverAsANewRun() {
    for key in marks.keys { marks[key]?.session = nil }
    lastEngine = [:]
    toppedUp = []
    dueTopUps = [:]
    warmUpTask?.cancel()
    warmUpTask = nil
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
  /// page of it loaded since, or Dew wrote them), or its first WebKit load this run (the session top-up). A Chromium
  /// load: a joined site whose cookies WebKit may have changed (a WebKit page of it loaded or reported a change since, or
  /// Dew wrote them), or one with a WebKit page open (it can change them unreported: macOS 26 reports none).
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
      if engine == .webkit, topUpDue(key, site: site, profile: profile) { return true }
      let last = lastEngine[key] ?? mark.loaded
      if last != nil, last != engine { return true }
      return engine == .chromium && livePages(of: site, profile: profile).contains(.webkit)
    }
  }

  /// Makes `url`'s sites ready for a request from a page of `profile` in `engine`: joins them (WebKit), copies what
  /// changed in the other engine since, and the session top-up; returns once every write is done. `source`: a Chromium
  /// page to read through first (the page an engine switch is leaving). Never throws and never waits on a page that
  /// can't answer: what can't be checked loads as it is, and the next check tries again. `account`: the account's
  /// generation (`RoutingEngine.accountGeneration`) when the load began (nil: now); once another account's profiles
  /// opened, nothing is written.
  public func ready(for url: URL, profile: ProfileKind, in engine: PageEngine, source: (any BrowserHandle)? = nil,
                    account: Int? = nil) async {
    guard needsWork(for: url, profile: profile, in: engine), let routing = runtime.engine.routing else { return }
    let account = account ?? routing.accountGeneration
    let sites = sites(for: url)
    let flight = "\(engine.rawValue)|\(sites.joined(separator: ","))|\(WebKitPlaybackFailures.key(site: "", profile: profile) ?? "")#\(account)"
    let gate: LoadGate
    if let running = inFlight[flight] {
      gate = running.gate
    } else {
      gate = LoadGate()
      let work = Task { @MainActor [weak self, weak source] in
        defer { gate.open() }
        guard let self else { return }
        await self.check(sites: sites, profile: profile, loading: engine, source: source, kind: .load, account: account,
                         release: { gate.open() })
        self.inFlight[flight] = nil
      }
      inFlight[flight] = (work, gate)
    }
    // Until nothing more goes into this engine's store for the page (often before the check ends: `check`'s `release`).
    // Bounded: a store that never answers doesn't hold the page for ever.
    final class Ended { var value = false }
    let ended = Ended()
    await Self.run(within: loadWait) { await gate.wait(); ended.value = true }
    if !ended.value { log?("webkit cookies: a load waited \(loadWait) for its site's cookies; it goes now, the copy goes on") }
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
      guard let key = WebKitPlaybackFailures.key(site: site, profile: profile), marks[key] != nil else { continue }
      lastEngine[key] = engine
    }
    startChecks()
  }

  // MARK: Checks

  /// Checks every joined site a page loaded this run (and any whose session cookies were topped up), in each profile,
  /// and brings the stores level where one changed. Every `checkInterval`, at quit, and before live sync reads them.
  public func checkAll() async {
    // No WebKit engine this run: WebKit's store isn't read, so there's nothing to level.
    guard runtime.engine.routing?.webKit != nil else { return }
    var byProfile: [ProfileKind: [String]] = [:]
    for key in Set(lastEngine.keys).union(toppedUp) {
      guard let (profile, site) = Self.parse(key), marks[key] != nil else { continue }
      byProfile[profile, default: []].append(site)
    }
    for (profile, sites) in byProfile.sorted(by: { "\($0.key)" < "\($1.key)" }) {
      guard let account = runtime.engine.routing?.accountGeneration else { return }
      await check(sites: sites.sorted(), profile: profile, loading: nil, source: nil, kind: .check, account: account)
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
    guard warmUpTask == nil else { return }
    // At once, while WebKit's process and its first page start: the stores ready for cookies (the first check reads
    // them), and a profile whose joined sites had Secure cookies in Chromium gets the hidden Chromium page a copy's check
    // reads, unless one of its Chromium pages is open.
    if let routing = runtime.engine.routing {
      var profiles: [String: (profile: ProfileKind, secure: Bool)] = [:]
      if let id = WebKitPlaybackFailures.key(site: "", profile: .shared) { profiles[id] = (.shared, false) }
      for (key, mark) in marks {
        guard let (profile, _) = Self.parse(key), let id = WebKitPlaybackFailures.key(site: "", profile: profile) else { continue }
        profiles[id] = (profile, (profiles[id]?.secure ?? false) || mark.secure)
      }
      for (_, entry) in profiles.sorted(by: { $0.key < $1.key }) {
        routing.startReadyingWebKitCookies(profile: entry.profile)
        if entry.secure, !runtime.liveBrowsers().contains(where: { Self.readsDevTools($0, of: entry.profile) }) {
          _ = hiddenPage(for: entry.profile)
        }
      }
    }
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
      let withSession = Set(chromium.lazy.filter { $0.isSession && $0.partitionKey == nil }
        .compactMap { WebsiteDataCatalog.site(ofCookieDomain: $0.domain) })
      let due = joined.sites.intersection(withSession)
      dueTopUps[id] = due
      let sites = due.filter { site in WebKitPlaybackFailures.key(site: site, profile: joined.profile).map { !toppedUp.contains($0) } ?? false }
      if !sites.isEmpty {
        await check(sites: sites.sorted(), profile: joined.profile, loading: nil, source: nil, kind: .warmUp, account: account)
      }
    }
  }

  /// WebKit's cookies of `profile` (nil: of every profile) may have changed: its store reported a change (a page set or
  /// cleared some, by a load, a script or a request), or Dew wrote, cleared or deleted them. Each joined site with a
  /// WebKit page open there reads as last changed in WebKit, so its next Chromium load checks it (once that page closes
  /// too). Reports are per profile and come for every change, the follow's own writes too, so a site whose WebKit page
  /// is open is marked by any of them: that only decides which store leads when both changed.
  private func webKitCookiesChanged(profile: ProfileKind?) {
    webKitChanges &+= 1
    for page in runtime.liveBrowsers() where page.pageEngine == .webkit && !page.state.isCrashed {
      guard profile.map({ page.profile.isSameJar(as: $0) }) ?? true,
            let host = (page.state.documentURL ?? page.state.url).flatMap(SiteMatching.host(of:)),
            let key = WebKitPlaybackFailures.key(site: SiteMatching.site(of: host), profile: page.profile), marks[key] != nil else { continue }
      lastEngine[key] = .webkit
    }
  }

  private func startChecks() {
    guard checkLoop == nil, !marks.isEmpty else { return }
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
  /// part gives up at `budget`, so a quit never waits longer on it.
  public func finish(within budget: Duration = .milliseconds(1500)) async {
    await Self.run(within: budget) { [weak self] in await self?.checkAll() }
    if let routing = runtime.engine.routing, routing.webKit != nil {
      var profiles: [ProfileKind] = []
      for key in Set(lastEngine.keys).union(toppedUp) {
        if let (profile, _) = Self.parse(key), !profiles.contains(profile) { profiles.append(profile) }
      }
      await Self.run(within: budget) {
        for profile in profiles { await routing.flushCookies(profile: profile, in: .webkit) }
      }
    }
    stop()
  }

  /// Runs `work`, returning when it ends or once `budget` passed, whichever is first (the work goes on unwaited).
  public static func run(within budget: Duration, _ work: @escaping @MainActor () async -> Void) async {
    final class Once { var resumed = false }
    let once = Once()
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      @MainActor func end() { if !once.resumed { once.resumed = true; done.resume() } }
      Task { @MainActor in await work(); end() }
      Task { @MainActor in try? await Task.sleep(for: budget); end() }
    }
  }

  /// Stops the periodic checks and the warm-up, and closes the hidden pages (the app quits, or the account's profiles
  /// close).
  public func stop() {
    checkLoop?.cancel()
    checkLoop = nil
    warmUpTask?.cancel()
    warmUpTask = nil
    for (_, hidden) in hiddenPages { hidden.closing?.cancel(); hidden.page.close(force: true) }
    hiddenPages = [:]
  }

  private static func parse(_ key: String) -> (ProfileKind, String)? {
    guard let bar = key.lastIndex(of: "|") else { return nil }
    let profile = key[..<bar], site = String(key[key.index(after: bar)...])
    if profile == "shared" { return (.shared, site) }
    if profile.hasPrefix("isolated:") { return (.isolated(id: String(profile.dropFirst("isolated:".count))), site) }
    return nil
  }

  /// The engines with a live page of `site` in `profile`.
  private func livePages(of site: String, profile: ProfileKind) -> Set<PageEngine> {
    Set(runtime.liveBrowsers().filter { page in
      page.profile.isSameJar(as: profile) && !page.state.isCrashed
        && (page.state.documentURL ?? page.state.url).flatMap(SiteMatching.host(of:)).map(SiteMatching.site(of:)) == site
    }.map(\.pageEngine))
  }

  /// One pass over `sites` of `profile`: joins the ones without a mark when a WebKit page is loading them, copies what
  /// changed, tops up session cookies, and takes the marks again. `release`: called once nothing more goes into the
  /// loading engine's store, so the page's request can go: for a WebKit load with nothing new in Chromium for it, right
  /// after Chromium's read (the rest goes on after the request); otherwise when the check ends.
  private func check(sites: [String], profile: ProfileKind, loading: PageEngine?, source: (any BrowserHandle)?, kind: Report.Kind,
                     account: Int, release: @MainActor () -> Void = {}) async {
    defer { release() }
    guard let routing = runtime.engine.routing, routing.accountGeneration == account else { return }
    let started = ContinuousClock.now
    // The WebKit store is made for a join (as the page about to load would make it); otherwise read only if one exists.
    if loading == .webkit { _ = routing.webKitEngine() }
    // Each store gives only the cookies that can be the sites' (`WebKitCookieJars.domain(_:mayBeIn:)`), and WebKit's is
    // read while Chromium's is (it readies on its first read in the run).
    let siteSet = Set(sites)
    let changesBefore = webKitChanges
    let webKitRead = Task { @MainActor () -> (cookies: [CookieRecord]?, at: ContinuousClock.Instant) in
      (await routing.cookies(profile: profile, mayBeIn: siteSet, in: .webkit), ContinuousClock.now)
    }
    guard let chromiumAll = await routing.cookies(profile: profile, mayBeIn: siteSet, in: .chromium) else { return }
    let chromiumAt = ContinuousClock.now
    // A WebKit load waits only for what goes into WebKit's store. With nothing new in Chromium for any of its sites, the
    // page's request goes now, and WebKit's read, what goes to Chromium and the marks come after it.
    let newInChromium = Set(sites.filter { chromiumHasNew(for: $0, in: chromiumAll, profile: profile) })
    if loading == .webkit, newInChromium.isEmpty { release() }
    // DevTools' read of Chromium (`verified`) only where it can matter: a site whose Chromium cookies may go into WebKit
    // and include a Secure one (only those can be partitioned). It runs while WebKit's store is read.
    let checks = newInChromium.contains { WebKitCookieJars.cookies(of: $0, in: chromiumAll).contains(where: \.isSecure) }
    var devTools: Task<[WebKitCookiePort.TabCookie]?, Never>?
    // DevTools' answer once it came (`verified` takes it then with no wait).
    let devToolsAnswer = DevToolsAnswer()
    func startDevTools() -> Task<[WebKitCookiePort.TabCookie]?, Never> {
      if let devTools { return devTools }
      let read = Task { @MainActor [weak self, weak source] in
        let tab = await self?.devToolsRead(profile: profile, source: source)
        devToolsAnswer.tab = .some(tab)
        return tab
      }
      devTools = read
      return read
    }
    if checks { _ = startDevTools() }
    let answer = await webKitRead.value
    guard let webKitAll = answer.cookies, routing.accountGeneration == account else { return }
    // WebKit's read was this check's last wait (it ended after Chromium's), and nothing has waited since: a write into
    // WebKit now needs no new read first, which would only be taken at this same point again.
    var webKitReadIsLast = answer.at >= chromiumAt
    // A Chromium load waits only for what goes into Chromium's store: from WebKit, and only for a joined site whose
    // WebKit set changed since its mark. With none, the page's request goes now.
    if loading == .chromium, !sites.contains(where: { site in
      guard let key = WebKitPlaybackFailures.key(site: site, profile: profile), let mark = marks[key] else { return false }
      return WebKitCookieJars.changed(WebKitCookieJars.cookies(of: site, in: webKitAll), in: .webkit, since: mark)
    }) {
      release()
    }
    func verified(_ site: String) async -> [CookieRecord]? {
      let mine = WebKitCookieJars.cookies(of: site, in: chromiumAll)
      // Nothing of the site in Chromium: nothing to check.
      if mine.isEmpty { return [] }
      // Partitioned (CHIPS) and opaque cookies are Secure: with none of those, Chromium's read is what goes.
      if !mine.contains(where: \.isSecure) {
        let now = Date()
        return mine.filter { !$0.isExpired(at: now) }
      }
      let tab: [WebKitCookiePort.TabCookie]?
      if let answered = devToolsAnswer.tab {
        tab = answered
      } else {
        tab = await startDevTools().value
        webKitReadIsLast = false
      }
      let plan = WebKitCookiePort.verified(chromium: chromiumAll, tab: tab, site: site)
      if let skipped = plan.skipped {
        log?("webkit cookies: Chromium's read couldn't be checked (\(skipped.rawValue)): not copied into WebKit")
        return nil
      }
      return plan.cookies
    }
    var touched: [String] = [], marked: [String] = [], written = 0, joined = 0, marksTaken = 0
    var wrote: Set<PageEngine> = []
    // The keys each site's writes into each store were: the mark takes what the store has now for these alone (`marks`).
    var writtenKeys: [String: [PageEngine: Set<CookieRecord.Key>]] = [:]
    // What each site's WebKit writes were, when WebKit said it stored any (`marks`: a store that lost them all).
    var webKitWrites: [String: [CookieRecord]] = [:]
    for site in sites {
      guard let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { continue }
      let chromium = WebKitCookieJars.cookies(of: site, in: chromiumAll), webKit = WebKitCookieJars.cookies(of: site, in: webKitAll)
      var toWebKit: [CookieRecord] = [], toChromium: [CookieRecord] = []
      // A change that couldn't be copied (Chromium's read couldn't be checked) keeps the old mark: the next check copies it.
      var copied = true
      // A top-up counts as done once its writes are in (a WebKit load meanwhile still waits for them).
      var toppingUp = false
      if let mark = marks[key] {
        if loading == .webkit || kind == .warmUp, !toppedUp.contains(key) {
          // WebKit lost its session cookies at quit: Chromium's come back before the run's first WebKit request.
          let lacking = WebKitCookieJars.writes(from: chromium, into: webKit, targetEngine: .webkit, copy: .missing(sessionOnly: true))
          if lacking.isEmpty {
            toppedUp.insert(key)
          } else if let checked = await verified(site) {
            toWebKit += WebKitCookieJars.writes(from: checked, into: webKit, targetEngine: .webkit, copy: .missing(sessionOnly: true))
            toppingUp = true
          }
        }
        // Both changed with no page open: the site's latest load leads (this run's, else the mark's).
        var latest = mark
        latest.loaded = lastEngine[key] ?? mark.loaded
        let step = WebKitCookieJars.step(chromium: chromium, webKit: webKit, mark: latest, livePages: livePages(of: site, profile: profile),
                                         opensIn: runtime.webKitRouting.engine(forSite: site, profile: profile))
        switch step {
        case .level: break
        case .copy(from: .chromium):
          if let checked = await verified(site) {
            toWebKit = WebKitCookieJars.writes(from: checked, into: webKit, targetEngine: .webkit, copy: .mirror)
          } else {
            copied = false
          }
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
        // DevTools' check only when something may go in (as a top-up does): none when WebKit already has it all.
        if !WebKitCookieJars.writes(from: chromium, into: webKit, targetEngine: .webkit, copy: .missing(sessionOnly: false)).isEmpty {
          guard let checked = await verified(site) else { continue }
          toWebKit = WebKitCookieJars.writes(from: checked, into: webKit, targetEngine: .webkit, copy: .missing(sessionOnly: false))
        }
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
          guard let reread = await routing.cookies(profile: profile, mayBeIn: [site], in: target), routing.accountGeneration == account else {
            return
          }
          now = WebKitCookieJars.cookies(of: site, in: reread)
        }
        webKitReadIsLast = false
        let changed = WebKitCookieJars.changedSince(read: read, now: now)
        let kept = writes.filter { !changed.contains($0.key) }
        raced = raced || kept.count < writes.count
        // Awaited: each write is in the store before the page's request goes.
        if !kept.isEmpty {
          guard routing.accountGeneration == account else { return }
          writtenKeys[site, default: [:]][target] = Set(kept.map(\.key))
          let stored = await routing.importFollowedCookies(kept, profile: profile, in: target)
          if target == .webkit { webKitChanges &+= 1 }
          webKitReadIsLast = false
          written += stored
          wrote.insert(target)
          if target == .webkit, stored > 0 { webKitWrites[site] = kept }
        }
        guard routing.accountGeneration == account else { return }
      }
      if toppingUp { toppedUp.insert(key) }
      touched.append(site)
      if copied, !raced { marked.append(site) }
    }
    guard routing.accountGeneration == account else { return }
    // The marks: each store's set as the check first read it, with what the store has now for the keys it wrote (as it
    // stored them: a form of its own, a write it didn't take). Anything else a page changed since that read isn't in the
    // mark, so it shows as a change at the next check (a written key a page changed before the write's own read wasn't
    // written, and the site took no mark); a store written is read again for this.
    if !marked.isEmpty {
      let chromiumNow = wrote.contains(.chromium) ? await routing.cookies(profile: profile, mayBeIn: siteSet, in: .chromium) : chromiumAll
      let webKitNow = wrote.contains(.webkit) ? await routing.cookies(profile: profile, mayBeIn: siteSet, in: .webkit) : webKitAll
      guard routing.accountGeneration == account, let chromiumNow, let webKitNow else { return }
      for site in marked {
        guard let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { continue }
        // A store that lost the writes has none of them (one not ready for cookies yet): the site takes no mark, and its
        // next WebKit load copies again.
        if let writes = webKitWrites[site],
           !writes.contains(where: { cookie in webKitNow.contains { $0.key == cookie.key && $0.value == cookie.value } }) {
          toppedUp.remove(key)
          log?("webkit cookies: WebKit's store has none of the \(writes.count) written: tried again at the next load")
          continue
        }
        let previous = marks[key]
        let loaded = loading ?? lastEngine[key] ?? previous?.loaded
        if let loading { lastEngine[key] = loading }
        func set(_ engine: PageEngine, read: [CookieRecord], now: [CookieRecord]) -> [CookieRecord] {
          let mine = WebKitCookieJars.cookies(of: site, in: read)
          guard let keys = writtenKeys[site]?[engine] else { return mine }
          return mine.filter { !keys.contains($0.key) } + WebKitCookieJars.cookies(of: site, in: now).filter { keys.contains($0.key) }
        }
        let mark = WebKitCookieJars.mark(chromium: set(.chromium, read: chromiumAll, now: chromiumNow),
                                         webKit: set(.webkit, read: webKitAll, now: webKitNow),
                                         lead: loaded ?? previous?.lead ?? .webkit, loaded: loaded)
        marks[key] = mark
        marksTaken += 1
      }
      save()
    }
    let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
    let report = Report(kind: joined > 0 ? .join : kind, sites: touched.count, written: written, milliseconds: ms, marked: marksTaken)
    reports.append(report)
    if reports.count > 50 { reports.removeFirst(reports.count - 50) }
    if written > 0 || joined > 0 || kind != .check {
      log?("webkit cookies: \(report.kind.rawValue) of \(report.sites) site(s): \(written) written in \(ms) ms")
    }
    startChecks()
  }

  /// Whether Chromium's cookies of `site` (`chromium`: as read) may have to go into WebKit before a WebKit request: a site
  /// that hasn't joined with cookies in Chromium, a joined one whose Chromium set changed since its mark, or one whose
  /// session cookies haven't come back into WebKit this run while Chromium has some. Nothing else a check does writes
  /// WebKit's store.
  private func chromiumHasNew(for site: String, in chromium: [CookieRecord], profile: ProfileKind) -> Bool {
    guard let key = WebKitPlaybackFailures.key(site: site, profile: profile) else { return false }
    let mine = WebKitCookieJars.cookies(of: site, in: chromium)
    guard let mark = marks[key] else { return !mine.isEmpty }
    if !toppedUp.contains(key), mine.contains(where: \.isSession) { return true }
    return WebKitCookieJars.changed(mine, in: .chromium, since: mark)
  }

  /// The marks kept in the account's settings, a site with no cookies in either store's too: its next run's loads then
  /// wait for nothing a join would. Written only when they changed.
  private func save() {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let data = try? encoder.encode(marks), data != savedMarks else { return }
    savedMarks = data
    defaults.set(data, forKey: Self.marksKey)
  }
  private var savedMarks: Data?

  // MARK: Chromium's second read

  /// DevTools' `Network.getAllCookies` from a Chromium page of the profile: `source` first, then any open one, else a
  /// hidden page made for it (kept a while for the next). nil when none answers.
  private func devToolsRead(profile: ProfileKind, source: (any BrowserHandle)?) async -> [WebKitCookiePort.TabCookie]? {
    let open = ([source].compactMap { $0 } + runtime.liveBrowsers()).filter { Self.readsDevTools($0, of: profile) }
    for page in open {
      if let json = try? await page.devToolsMethod("Network.getAllCookies", params: [:]),
         let read = WebKitCookiePort.tabCookies(fromDevTools: json) { return read }
    }
    guard let page = hiddenPage(for: profile) else { return nil }
    // A new page answers once its renderer runs.
    for _ in 0..<hiddenPageTries {
      if let json = try? await page.devToolsMethod("Network.getAllCookies", params: [:]),
         let read = WebKitCookiePort.tabCookies(fromDevTools: json) {
        keepHiddenPage(for: profile)
        return read
      }
      do { try await Task.sleep(for: hiddenPageRetry) } catch { return nil }
    }
    log?("webkit cookies: the hidden Chromium page didn't answer")
    return nil
  }

  /// DevTools' read of a check, once it answered (nil until then).
  @MainActor private final class DevToolsAnswer {
    var tab: [WebKitCookiePort.TabCookie]??
  }

  /// A Chromium page of `profile`'s cookie jar whose DevTools can read its cookies.
  private static func readsDevTools(_ page: any BrowserHandle, of profile: ProfileKind) -> Bool {
    page.pageEngine == .chromium && page.capabilities.hasDevTools && page.profile.isSameJar(as: profile) && !page.state.isCrashed
  }

  private func hiddenPage(for profile: ProfileKind) -> (any BrowserHandle)? {
    guard let routing = runtime.engine.routing, let id = WebKitPlaybackFailures.key(site: "", profile: profile) else { return nil }
    if let hidden = hiddenPages[id] {
      if hidden.account == routing.accountGeneration, !hidden.page.state.isCrashed { return hidden.page }
      hidden.closing?.cancel()
      hidden.page.close(force: true)
      hiddenPages[id] = nil
    }
    let page = runtime.engine.createBrowser(BrowserConfig(initialURL: nil, profile: profile, startsHidden: true,
                                                          deferCreationUntilLoad: false, emptySpare: true))
    guard page.capabilities.hasDevTools else { page.close(force: true); return nil }
    hiddenPages[id] = (page, routing.accountGeneration, nil)
    keepHiddenPage(for: profile)
    return page
  }

  private func keepHiddenPage(for profile: ProfileKind) {
    guard let id = WebKitPlaybackFailures.key(site: "", profile: profile), let hidden = hiddenPages[id] else { return }
    hidden.closing?.cancel()
    let life = hiddenPageLife
    hiddenPages[id]?.closing = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: life) } catch { return }
      guard let self, let hidden = self.hiddenPages.removeValue(forKey: id) else { return }
      hidden.page.close(force: true)
    }
  }
}

/// Opens once: what a load waits for (`WebKitCookieFollow.ready`).
@MainActor
final class LoadGate {
  private var isOpen = false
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
