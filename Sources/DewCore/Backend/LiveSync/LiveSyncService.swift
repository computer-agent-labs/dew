import Foundation
import Observation

/// Live sync: while auto-sync's Workspaces & Pages tile is on and the account is
/// signed in, this Mac's edits go up as records about a second after they're made (URLs, titles, icons, history and
/// cookies at most every 2 minutes), and the other Macs' come down as soon as the doorbell rings (or the next poll,
/// without a WebSocket). A new Mac gets everything from the records.
///
/// Changes are found from the edits the session store writes (`LiveSyncTap`): each batch's items are compared with the
/// server's rows, and what differs is pending. The state (`LiveSyncLedger`) is kept in memory and written in the batch's
/// transaction. One sync runs at a time: push what's pending, take in the rows the server answers with, apply them.
@MainActor
@Observable
public final class LiveSyncService: LiveSyncTap {
  public private(set) var isActive = false
  /// Last time a push or a pull went through.
  public private(set) var lastSynced: Date?
  public private(set) var lastError: String?
  /// The WebSocket doorbell answers (else polling).
  public private(set) var isDoorbellConnected = false

  public let account: DewAccount
  public let api: DewAPIClient
  public let config: DewBackendConfig
  @ObservationIgnored public weak var sync: SyncService?
  public let sources: LiveSyncSources
  public var library: BrowserLibrary { sources.library }
  /// Where the state is saved and the model's changes come from (nil: kept in memory only, in tests).
  @ObservationIgnored public let session: SessionStore?
  @ObservationIgnored public let history: HistoryStore?
  /// The engine's cookies (nil: cookies don't sync).
  @ObservationIgnored public var cookies: (any LiveCookieJar)?

  /// Before pages or applets leave the model; before workspaces do; whether a page has a document here.
  @ObservationIgnored public var willRemoveTabs: (@MainActor ([BrowserTab]) -> Void)?
  @ObservationIgnored public var willRemoveWorkspaces: (@MainActor ([Workspace]) -> Void)?
  @ObservationIgnored public var isLoaded: (@MainActor (BrowserTab) -> Bool)?
  /// After the other Macs' changes went in (the app refreshes windows, timers, site settings, the history index).
  @ObservationIgnored public var didApply: (@MainActor (LiveSyncApplySummary) -> Void)?

  @ObservationIgnored public var urgentDelay: Duration = .seconds(1)
  @ObservationIgnored public var ambientDelay: Duration = .seconds(120)
  @ObservationIgnored public var pollInterval: Duration = .seconds(30)
  /// How often the cookies are read for changes (they have no change notification).
  @ObservationIgnored public var cookieInterval: Duration = .seconds(300)
  /// Whether the doorbell may be used (tests and the mock poll).
  @ObservationIgnored public var usesDoorbell = true
  @ObservationIgnored public var now: () -> Date = Date.init

  @ObservationIgnored public private(set) var ledger: LiveSyncLedger?
  public var state: LiveSyncState { ledger?.state ?? LiveSyncState() }
  @ObservationIgnored private var accountID: UUID?
  @ObservationIgnored private var running = false
  /// A sync is running, or live sync is starting (tests wait for it).
  public var isSyncing: Bool { running || (isActive && ledger == nil) }
  @ObservationIgnored private var runAgain = false
  @ObservationIgnored private var pushTask: Task<Void, Never>?
  @ObservationIgnored private var pushDue: ContinuousClock.Instant?
  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var cookieTask: Task<Void, Never>?
  @ObservationIgnored private var doorbell: ConvexDoorbell?
  /// Visits waiting to go up (the next push sends them).
  @ObservationIgnored private var visitsPending = true

  public init(backend: DewBackend, sources: LiveSyncSources, session: SessionStore?, history: HistoryStore?) {
    account = backend.account
    api = backend.api
    config = backend.config
    sync = backend.sync
    self.sources = sources
    self.session = session
    self.history = history
  }

  // MARK: On and off

  /// Turns live sync on or off to match the account and auto-sync (call on sign-in, sign-out, and auto-sync changes).
  public func refresh() {
    let id = sync?.currentAccountID
    let wanted = account.isSignedIn && account.token != nil && sync?.autoSync.contains(.session) == true && id != nil
    if wanted, let id {
      guard !isActive || accountID != id else { return }
      if isActive { deactivate() }
      activate(id)
    } else if isActive {
      deactivate()
    }
  }

  private func activate(_ id: UUID) {
    accountID = id
    isActive = true
    lastError = nil
    Task { [weak self] in
      guard let self else { return }
      var loaded = (state: LiveSyncState(), fresh: true)
      if let database = self.session?.database {
        loaded = (try? await LiveSyncLedger.load(accountID: id, from: database)) ?? loaded
      }
      guard self.isActive, self.accountID == id else { return }
      if loaded.fresh { try? await self.history?.markAllUnsynced() }
      guard self.isActive, self.accountID == id else { return }
      self.ledger = LiveSyncLedger(accountID: id, state: loaded.state, replaceAll: loaded.fresh)
      self.session?.liveTap = self
      self.observeSettings()
      // What changed while live sync was off (after a join that stopped half-way: once it's done).
      if self.ledger?.state.joining != true { self.noteEverything() }
      self.startPolling()
      self.startCookieChecks()
      await self.syncNow()
    }
  }

  private func deactivate() {
    pushTask?.cancel()
    pollTask?.cancel()
    cookieTask?.cancel()
    pushTask = nil
    pushDue = nil
    pollTask = nil
    cookieTask = nil
    doorbell?.stop()
    doorbell = nil
    isDoorbellConnected = false
    saveNow()
    if session?.liveTap === self { session?.liveTap = nil }
    ledger = nil
    isActive = false
    accountID = nil
  }

  /// Writes the state now (the app quits: the session store's own last flush writes it too).
  public func saveNow() {
    guard ledger?.hasWrites == true else { return }
    session?.flushSynchronously()
  }

  // MARK: Local changes

  /// `LiveSyncTap`: the items of a batch, compared with the server's rows; what's pending is pushed soon.
  public func liveWrites(for drained: ModelChangeLog.Drained) -> LiveStateWrites? {
    guard let ledger else { return nil }
    if drained.library {
      ledger.mutate { LiveSyncEngine.diffAll(LiveSyncRecords.all(sources), collections: LiveSyncRecords.structure, state: &$0, now: nowMS) }
    } else {
      let records = LiveSyncRecords.records(for: drained, in: sources)
      if !records.isEmpty { ledger.mutate { LiveSyncEngine.diff(records, state: &$0, now: nowMS) } }
    }
    if ledger.state.hasPending { schedulePush(urgent: LiveSyncEngine.hasUrgent(ledger.state)) }
    return ledger.takeWrites()
  }

  /// Every record against the server's (live sync turned on, a join).
  private func noteEverything() {
    ledger?.mutate { LiveSyncEngine.diffAll(LiveSyncRecords.all(sources), collections: LiveSyncRecords.structure, state: &$0, now: nowMS) }
    if let ledger, ledger.state.hasPending { schedulePush(urgent: LiveSyncEngine.hasUrgent(ledger.state)) }
    writeState()
  }

  /// The state's changes go to the database now (with the model's, if any).
  private func writeState() {
    if ledger?.hasWrites == true { session?.flush() }
  }

  /// History was cleared here (`since`: the start of what was cleared; nil: all of it): the other Macs clear it too.
  public func historyCleared(since: Date?) {
    guard isActive, let ledger else { return }
    let key = LiveRecordKey(LiveSyncRecords.historyClear, UUID().uuidString)
    let fields: LiveFields = ["from": .number(since.map(\.timeIntervalSince1970) ?? 0), "until": .number(now().timeIntervalSince1970)]
    ledger.mutate { LiveSyncEngine.diff([key: fields], state: &$0, now: nowMS) }
    writeState()
    schedulePush(urgent: true)
  }

  /// A visit was recorded: it goes up with the next push.
  public func visitRecorded() {
    guard isActive else { return }
    visitsPending = true
    schedulePush(urgent: false)
  }

  private func schedulePush(urgent: Bool) {
    let due = ContinuousClock.now + (urgent ? urgentDelay : ambientDelay)
    if let pushDue, pushDue <= due, pushTask != nil { return }
    pushTask?.cancel()
    pushDue = due
    pushTask = Task { [weak self] in
      do { try await Task.sleep(until: due) } catch { return }
      guard let self else { return }
      self.pushTask = nil
      self.pushDue = nil
      await self.syncNow()
    }
  }

  private var nowMS: Double { (now().timeIntervalSince1970 * 1000).rounded() }

  // MARK: Settings kept outside the library

  /// Preferences and Dew Agent settings are watched (they're observable): a change is recorded like a library setting's.
  private func observeSettings() {
    if let p = sources.preferences { observe({ _ = LiveSyncRecords.preferencesRecord(p) }, as: LiveSyncRecords.preferencesSetting) }
    if let a = sources.dewAgent { observe({ _ = LiveSyncRecords.dewAgentRecord(a) }, as: LiveSyncRecords.dewAgentSetting) }
  }

  private func observe(_ read: @escaping @MainActor () -> Void, as setting: String) {
    guard isActive else { return }
    withObservationTracking(read) { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isActive else { return }
        self.library.changeLog.touchSetting(setting)
        self.observe(read, as: setting)
      }
    }
  }

  // MARK: Sync

  /// Pushes what's pending (joining first when this Mac hasn't yet), then takes in what the other Macs changed.
  public func syncNow() async {
    guard isActive, ledger != nil else { return }
    if running { runAgain = true; return }
    running = true
    defer { running = false }
    repeat {
      runAgain = false
      await runOnce()
    } while runAgain && isActive
  }

  private func runOnce() async {
    guard let token = account.token, let accountID, let ledger else { return }
    let same = { [weak self] in self?.isActive == true && self?.accountID == accountID && self?.account.token == token && self?.ledger === ledger }
    do {
      do {
        try await exchange(token: token, same: same)
      } catch is LiveEpochChanged {
        // "Reset account" on another Mac: join the new epoch.
        ledger.replace(with: LiveSyncState())
        try? await history?.markAllUnsynced()
        guard same() else { return }
        try await exchange(token: token, same: same)
      }
      guard same() else { return }
      lastSynced = now()
      lastError = nil
      sync?.noteSynced()
    } catch let error as DewAPIError where error.isUnauthorized {
      await account.checkIn()
    } catch {
      guard same() else { return }
      lastError = SyncService.message(error)
      sync?.noteFailure(lastError)
    }
    writeState()
  }

  private func exchange(token: String, same: () -> Bool) async throws {
    guard let ledger else { return }
    if ledger.state.epoch == nil {
      // The first sync for this account here (or after a reset): the server's records first, page by page.
      let fresh = ledger.state.base.isEmpty
      var state = LiveSyncState()
      state.epoch = (try await api.pullRecords(after: 0, limit: 1, token: token)).epoch
      state.joining = true
      state.joinedFresh = fresh
      guard same() else { return }
      ledger.replace(with: state)
      writeState()
    }
    if ledger.state.joining {
      try await finishJoin(token: token, same: same)
      guard same(), !ledger.state.joining else { return }
    }
    // This sync pushes whatever is pending now: a push scheduled for it isn't needed any more.
    pushTask?.cancel()
    pushTask = nil
    pushDue = nil
    var pushed = false
    for _ in 0..<40 {
      let changes = LiveSyncEngine.changes(ledger.state)
      let visits = try await pendingVisits(limit: 500 - changes.count)
      guard !changes.isEmpty || !visits.isEmpty else { break }
      let sent = ledger.state.pending
      let page = try await api.pushRecords(changes + visits.map(Self.change), deviceID: config.deviceID, epoch: ledger.state.epoch,
                                           after: ledger.state.cursor, token: token)
      guard same() else { return }
      if page.epoch != ledger.state.epoch { throw LiveEpochChanged() }
      if page.reset == true { try await redownload(token: token, same: same); return }
      try await history?.markSynced(visits.map(\.uuid))
      try await take(page.records, cursor: page.more ? nil : page.cursor, settling: changes, sent: sent)
      if page.more { try await pullPages(after: page.cursor, token: token, same: same) }
      pushed = true
    }
    // Years of history go up over several syncs, one after the other.
    if visitsPending { schedulePush(urgent: true) }
    if !pushed {
      let doorbell = try await pullPages(after: ledger.state.cursor, token: token, same: same)
      ringable(doorbell, token: token)
    }
  }

  /// Every page after `after`, each taken in (and the state written) before the next is asked for: a long download
  /// picks up where it stopped. Returns the doorbell the last page named.
  @discardableResult
  private func pullPages(after: Int, token: String, same: () -> Bool) async throws -> DewAPIClient.LivePage.Doorbell? {
    guard let ledger else { return nil }
    var cursor = after
    while true {
      let page = try await api.pullRecords(after: cursor, token: token)
      guard same() else { return nil }
      if page.epoch != ledger.state.epoch { throw LiveEpochChanged() }
      if page.reset == true {
        if ledger.state.joining { ledger.mutate { $0.cursor = 0; return [] }; cursor = 0; continue }
        try await redownload(token: token, same: same)
        return page.doorbell
      }
      try await take(page.records, cursor: page.cursor, settling: [], sent: [:])
      writeState()
      cursor = page.cursor
      if !page.more { return page.doorbell }
    }
  }

  /// A join, resumed where it stopped: the rest of the server's records (they win), then what only this Mac has goes
  /// up. A new Mac's untouched "Home" workspace gives way to the account's.
  private func finishJoin(token: String, same: () -> Bool) async throws {
    guard let ledger else { return }
    let doorbell = try await pullPages(after: ledger.state.cursor, token: token, same: same)
    guard same() else { return }
    if ledger.state.joinedFresh {
      let theirs = Set(ledger.state.base.filter { $0.key.hasPrefix(LiveSyncRecords.workspace + "/") && !$0.value.isDeleted }.keys
        .compactMap { LiveRecordKey(string: $0)?.id })
      if !theirs.isEmpty { dropUntouchedHome(theirs) }
    }
    ledger.mutate { state -> Set<String> in
      state.joining = false
      state.joinedFresh = false
      return []
    }
    noteEverything()
    ringable(doorbell, token: token)
  }

  private func dropUntouchedHome(_ theirs: Set<String>) {
    for ws in library.workspaces where ws.title == "Home" && ws.icon == "🏠" && ws.onlyContainsFreshNewPage && ws.folders.isEmpty
      && !ws.isSpecial && !ws.isPrivate && !theirs.contains(ws.id.uuidString) {
      willRemoveWorkspaces?([ws])
      library.removeFromWorkspaces(ws)
      if library.currentWorkspace === ws { library.currentWorkspace = library.regularVisibleWorkspaces.first }
    }
  }

  /// The cursor is older than a delete the server pruned: everything again, page by page, and what the server no longer
  /// has goes here (unless it was made here and never reached the server: that goes up). Not resumable: stopped half-way, the deletes it would have found wait for
  /// the next floor the cursor falls under.
  private func redownload(token: String, same: () -> Bool) async throws {
    guard let ledger else { return }
    var present = Set<String>()
    var cursor = 0
    while true {
      let page = try await api.pullRecords(after: cursor, token: token)
      guard same(), page.reset != true else { return }
      if page.epoch != ledger.state.epoch { throw LiveEpochChanged() }
      present.formUnion(page.records.map { $0.key.string })
      try await take(page.records, cursor: nil, settling: [], sent: [:])
      cursor = page.cursor
      if !page.more { break }
    }
    let gone = ledger.state.base.keys.filter { !present.contains($0) && ledger.state.pending[$0]?.create != true }
      .compactMap(LiveRecordKey.init(string:))
    let missing = gone.map { LiveRow(collection: $0.collection, id: $0.id, seq: 0, device: "", deleted: true, deletedAt: 0) }
    try await take(missing, cursor: cursor, settling: [], sent: [:])
  }

  /// Takes the server's rows in and applies them: history visits and cleared ranges go to the history store, cookies to
  /// the engine, the rest to the model. Changes the push sent that the server kept no row for (it had a newer value, or
  /// the record was already gone) give way to what the server has.
  private func take(_ rows: [LiveRow], cursor: Int?, settling changes: [LiveChange], sent: [String: LiveSyncState.Pending]) async throws {
    guard let ledger else { return }
    var summary = LiveSyncApplySummary()
    let visits = rows.filter { $0.collection == LiveSyncRecords.visit && !$0.deleted && $0.device != config.deviceID }
    let clears = rows.filter { $0.collection == LiveSyncRecords.historyClear && !$0.deleted && $0.device != config.deviceID }
    let kept = rows.filter { $0.collection != LiveSyncRecords.visit }
    if let history {
      let inserted = try await history.insertSyncedVisits(visits.compactMap(Self.visit))
      for row in clears {
        guard let until = row.fields["until"]?.number else { continue }
        try await history.clearVisits(from: Date(timeIntervalSince1970: row.fields["from"]?.number ?? 0), until: Date(timeIntervalSince1970: until))
      }
      summary.historyChanged = inserted > 0 || !clears.isEmpty
    }
    var plan = ledger.mutate { state -> (keys: Set<String>, result: LiveApplyPlan) in
      let plan = LiveSyncEngine.receive(kept, state: &state)
      if let cursor { state.cursor = max(state.cursor, cursor) }
      return (Set(kept.map { $0.key.string }), plan)
    }
    let answered = Set(rows.map { $0.key.string })
    let unanswered = changes.map { LiveRecordKey($0.collection, $0.id) }.filter { !answered.contains($0.string) }
    let settled = ledger.mutate { state -> (keys: Set<String>, result: LiveApplyPlan) in
      (Set(unanswered.map(\.string)), LiveSyncEngine.settle(unanswered, sent: sent, state: &state))
    }
    plan.upserts.merge(settled.upserts) { _, new in new }
    plan.deletes.formUnion(settled.deletes)
    let cookiePlan = plan.only(LiveSyncRecords.cookies)
    plan.drop([LiveSyncRecords.cookies, LiveSyncRecords.historyClear])
    if !cookiePlan.isEmpty, let cookies, sync?.autoSync.contains(.cookies) == true { await cookies.apply(cookiePlan, profiles: library.profiles) }
    apply(plan, summary: &summary)
    if !summary.isEmpty || summary.historyChanged { didApply?(summary) }
  }

  private func apply(_ plan: LiveApplyPlan, summary: inout LiveSyncApplySummary) {
    guard let ledger, !plan.isEmpty else { return }
    var applier = LiveSyncApplier(sources: sources)
    if let willRemoveTabs { applier.willRemoveTabs = willRemoveTabs }
    if let willRemoveWorkspaces { applier.willRemoveWorkspaces = willRemoveWorkspaces }
    if let isLoaded { applier.isLoaded = isLoaded }
    let (result, applied) = applier.apply(plan)
    let touched = Set(result.declined.keys).union(result.failed)
    var local: [LiveRecordKey: LiveFields] = [:]
    for key in touched { local[key] = LiveSyncRecords.record(for: key, in: sources) }
    ledger.mutate { state -> Set<String> in
      LiveSyncEngine.applied(result, local: local, state: &state)
      return Set(touched.map(\.string))
    }
    // The model's changes are written now, with the state: compared with the rows just taken in, they're nothing new.
    writeState()
    summary.created += applied.created
    summary.changed += applied.changed
    summary.deleted += applied.deleted
    summary.deletedProfiles += applied.deletedProfiles
    summary.sitesChanged = summary.sitesChanged || applied.sitesChanged
    summary.republish.formUnion(applied.republish)
  }

  // MARK: History

  private func pendingVisits(limit: Int) async throws -> [HistoryStore.SyncedVisit] {
    guard visitsPending, limit > 0, let history else { return [] }
    // All of it: history syncs for good.
    let visits = try await history.unsyncedVisits(since: .distantPast, limit: limit)
    if visits.count < limit { visitsPending = false }
    return visits
  }

  static func change(_ v: HistoryStore.SyncedVisit) -> LiveChange {
    let at = (v.time.timeIntervalSince1970 * 1000).rounded()
    let fields: [String: [LiveValue]] = ["url": [.string(v.url), .number(at)], "title": [LiveValue(v.title), .number(at)],
                                         "time": [.number(v.time.timeIntervalSince1970), .number(at)]]
    return LiveChange(collection: LiveSyncRecords.visit, id: v.uuid, set: fields, create: true)
  }

  static func visit(_ row: LiveRow) -> HistoryStore.SyncedVisit? {
    guard let url = row.fields["url"]?.string, let time = row.fields["time"]?.number else { return nil }
    return HistoryStore.SyncedVisit(uuid: row.id, url: url, title: row.fields["title"]?.string, time: Date(timeIntervalSince1970: time))
  }

  // MARK: Cookies

  /// The cookies are read every `cookieInterval` (and at quit, `checkCookies`): what changed is pending.
  private func startCookieChecks() {
    cookieTask?.cancel()
    guard cookies != nil else { return }
    let interval = cookieInterval
    cookieTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.checkCookies()
        do { try await Task.sleep(for: interval) } catch { return }
      }
    }
  }

  /// Reads the cookies and notes how they differ from the server's.
  public func checkCookies() async {
    guard isActive, let cookies, sync?.autoSync.contains(.cookies) == true else { return }
    let records = await cookies.records(profiles: library.profiles)
    guard isActive, let ledger else { return }
    // A site the server has cookies for and this Mac has none: an empty set.
    var local: [LiveRecordKey: LiveFields?] = records.mapValues { .some($0) }
    for k in ledger.state.base.keys where k.hasPrefix(LiveSyncRecords.cookies + "/") {
      if let key = LiveRecordKey(string: k), local[key] == nil { local[key] = .some(LiveCookies.emptySet) }
    }
    ledger.mutate { LiveSyncEngine.diff(local, state: &$0, now: nowMS) }
    if ledger.state.hasPending { schedulePush(urgent: false) }
    writeState()
  }

  // MARK: Doorbell and polling

  private func ringable(_ info: DewAPIClient.LivePage.Doorbell?, token: String) {
    guard usesDoorbell, doorbell == nil, let info else { return }
    let bell = ConvexDoorbell(deployment: info.url, query: info.query, token: token)
    bell.onRing = { [weak self] ring in
      guard let self, self.isActive else { return }
      if ring.epoch != self.state.epoch || ring.seq > self.state.cursor { Task { await self.syncNow() } }
    }
    bell.onRefused = { [weak self] in
      guard let self else { return }
      self.doorbell = nil
      Task { await self.account.checkIn() }
    }
    bell.onConnectedChange = { [weak self] connected in self?.isDoorbellConnected = connected }
    doorbell = bell
    bell.start()
  }

  /// Without the doorbell, or with changes that couldn't go up (offline), sync every `pollInterval`.
  private func startPolling() {
    pollTask?.cancel()
    let interval = pollInterval
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: interval) } catch { return }
        guard let self, self.isActive else { return }
        if !self.isDoorbellConnected || self.state.hasPending || self.lastError != nil { await self.syncNow() }
      }
    }
  }
}

extension LiveApplyPlan {
  /// The plan's records of `collection`.
  func only(_ collection: String) -> LiveApplyPlan {
    LiveApplyPlan(upserts: upserts.filter { $0.key.collection == collection }, deletes: deletes.filter { $0.collection == collection })
  }

  mutating func drop(_ collections: Set<String>) {
    upserts = upserts.filter { !collections.contains($0.key.collection) }
    deletes = deletes.filter { !collections.contains($0.collection) }
  }
}

/// The engine's cookies as live sync's records (`LiveCookies`): one record per profile and site, its whole cookie set.
@MainActor
public protocol LiveCookieJar: AnyObject {
  /// Every persistent cookie of `profiles` (and of the shared profile), as records.
  func records(profiles: [BrowserProfile]) async -> [LiveRecordKey: LiveFields]
  /// Another Mac's sets: each site's cookies here become its set.
  func apply(_ plan: LiveApplyPlan, profiles: [BrowserProfile]) async
}
