import XCTest
@testable import DewCore

/// Sync format 1 names favorites and pinned pages as they're called: an account from before (favorites under `applet`,
/// pins as `locked`) reads whole, moves to the names now, and a version from before it restores without losing
/// anything (`LiveSyncNames`).
@MainActor
final class LiveSyncNamesTests: XCTestCase {
  private let favorite = LiveSyncRecords.favorite, applet = EarlierNames.favoriteCollection

  /// The plan rule alone: records from before read under the names now; a delete of one key of an item goes to the model
  /// only while its other key isn't live, in whatever order a pull brings them.
  func testOldKeysAndFieldsReadAsTheirNamesNowAndAMovesDeletesTakeNothing() {
    let id = UUID().uuidString
    let old = LiveRecordKey(applet, id), now = LiveRecordKey(favorite, id)
    let oldFields: LiveFields = ["url": .string("https://a.example"), "locked": .bool(true), "lockedUrl": .string("https://a.example")]
    func plan(_ upserts: [LiveRecordKey: LiveFields], _ deletes: Set<LiveRecordKey> = [], live: Set<LiveRecordKey>) -> LiveApplyPlan {
      LiveSyncNames.current(LiveApplyPlan(upserts: upserts, deletes: deletes)) { key in
        live.contains(key) ? LiveSyncState.Base(fields: [:], times: [:], deletedAt: nil, device: "server") : nil
      }
    }
    let read = plan([old: oldFields], live: [old])
    XCTAssertEqual(read.upserts[now]?["pinned"], .bool(true), "a favorite from before, pinned")
    XCTAssertEqual(read.upserts[now]?["pinnedUrl"], .string("https://a.example"))
    XCTAssertNil(read.upserts[now]?["locked"])
    XCTAssertTrue(read.deletes.isEmpty)

    // The move: its delete of the old key, before or with the record under the new one.
    XCTAssertEqual(plan([now: ["url": .string("https://a.example")]], [old], live: [now]).deletes, [], "with it")
    XCTAssertEqual(plan([:], [old], live: [now]), LiveApplyPlan(), "after it: the item is still live under its name now")
    // A restore of a copy from before: the old key back, the new one deleted. Still there.
    let restored = plan([old: oldFields], [now], live: [old])
    XCTAssertNotNil(restored.upserts[now])
    XCTAssertTrue(restored.deletes.isEmpty)
    XCTAssertEqual(plan([:], [now], live: [old]), LiveApplyPlan(), "the old key's record already in: not deleted")
    // Gone under both: deleted.
    XCTAssertEqual(plan([:], [old], live: []).deletes, [now])
    XCTAssertEqual(plan([:], [now], live: []).deletes, [now])
    // Both names in one record (a page a Mac on format 1 changed after one from before): the name now wins.
    let page = LiveRecordKey(LiveSyncRecords.page, id)
    XCTAssertEqual(plan([page: ["locked": .bool(true), "pinned": .bool(false)]], live: [page]).upserts[page], ["pinned": .bool(false)])
    // The settings and a remap.
    let settings = LiveRecordKey(LiveSyncRecords.settings, LiveSyncRecords.preferencesID)
    XCTAssertEqual(plan([settings: ["peekAppletLinks": .bool(false)]], live: [settings]).upserts[settings], ["peekFavoriteLinks": .bool(false)])
    let junkDrawer = WorkspaceCommands.id(Workspace.junkDrawerID).rawValue
    for (before, id) in [("lockMainPage", "pinMainPage"), ("goToQuick", junkDrawer), ("createEphemeralWorkspace", junkDrawer)] {
      let remap = LiveRecordKey(LiveSyncRecords.remap, before), now = LiveRecordKey(LiveSyncRecords.remap, id)
      XCTAssertNotNil(plan([remap: [:]], live: [remap]).upserts[now], before)
      XCTAssertEqual(plan([:], [remap], live: [now]), LiveApplyPlan(), before)
    }
  }

  /// Before the server knows format 1 a Mac writes the names an older Dew reads (`LiveSyncNames.wire`), and they read
  /// back as the names now. Names that changed before format 1 (a remap of `viewDewPasswords`) and fields of the same name
  /// elsewhere (an extension's `pinned`) stay as they are.
  func testFormat0WritesTheNamesBeforeAndTheyReadBack() {
    let id = UUID().uuidString
    let settings = LiveRecordKey(LiveSyncRecords.settings, LiveSyncRecords.preferencesID)
    let records: [LiveRecordKey: LiveFields] = [
      LiveRecordKey(favorite, id): ["url": .string("https://a.example"), "pinned": .bool(true), "pinnedUrl": .string("https://a.example/x")],
      LiveRecordKey(LiveSyncRecords.page, id): ["title": .string("T"), "pinned": .bool(false), "pinnedUrl": .null],
      LiveRecordKey(LiveSyncRecords.folder, id): ["name": .string("F"), "pinned": .bool(true)],
      settings: ["peekFavoriteLinks": .bool(true), "orderedPinnedTabList": .bool(false), "colorScheme": .string("dark")],
      LiveRecordKey(LiveSyncRecords.remap, "pinMainPage"): ["keys": .array([])],
      LiveRecordKey(LiveSyncRecords.remap, "viewDewPasswords"): ["keys": .array([])],
      LiveRecordKey(LiveSyncRecords.remap, WorkspaceCommands.id(Workspace.junkDrawerID).rawValue): ["keys": .array([])],
      LiveRecordKey(LiveSyncRecords.webext, "x"): ["pinned": .bool(true)],
    ]
    let before = LiveSyncNames.wire(records, format: 0)
    XCTAssertEqual(before[LiveRecordKey(applet, id)], ["url": .string("https://a.example"), "locked": .bool(true), "lockedUrl": .string("https://a.example/x")])
    XCTAssertEqual(before[LiveRecordKey(LiveSyncRecords.page, id)], ["title": .string("T"), "locked": .bool(false), "lockedUrl": .null])
    XCTAssertEqual(before[LiveRecordKey(LiveSyncRecords.folder, id)], ["name": .string("F"), "locked": .bool(true)])
    XCTAssertEqual(before[settings], ["peekAppletLinks": .bool(true), "orderedLockedTabList": .bool(false), "colorScheme": .string("dark")])
    XCTAssertNotNil(before[LiveRecordKey(LiveSyncRecords.remap, "lockMainPage")])
    XCTAssertNotNil(before[LiveRecordKey(LiveSyncRecords.remap, "viewDewPasswords")])
    XCTAssertNotNil(before[LiveRecordKey(LiveSyncRecords.remap, "goToQuick")])
    XCTAssertEqual(before[LiveRecordKey(LiveSyncRecords.webext, "x")], ["pinned": .bool(true)])
    XCTAssertEqual(before.count, records.count)
    XCTAssertEqual(LiveSyncNames.wire(records, format: 1), records, "format 1: as they are")
    XCTAssertEqual(LiveSyncNames.current(LiveApplyPlan(upserts: before)) { _ in nil }.upserts, records, "read back")

    // Junk drawer's Q, made at launch, waits for the first exchange under that name as under its own.
    for (format, id) in [(0, "goToQuick"), (1, WorkspaceCommands.id(Workspace.junkDrawerID).rawValue)] {
      var state = LiveSyncState()
      state.wireFormat = format
      state.commandsJoined = true
      let key = LiveRecordKey(LiveSyncRecords.remap, id)
      LiveSyncEngine.diff([key: ["keys": .array([])]], state: &state, now: 1000, moves: false)
      XCTAssertNil(state.pending[key.string], id)
      LiveSyncEngine.diff([key: ["keys": .array([])]], state: &state, now: 2000)
      XCTAssertNotNil(state.pending[key.string], id)
    }
  }

  /// The move is no edit of this Mac's: a field or record under its name now for the first time keeps the time it had
  /// under its name before, so a change made since on another Mac (which moved the account first) stays. Here a Mac
  /// still holding the account as it was before the move updates at 1000; the other Mac moved it, unpinned the page at
  /// 500 and removed the favorite at 600.
  func testAMoveKeepsTheTimesFromBeforeSoChangesMadeSinceElsewhereStand() {
    let page = LiveRecordKey(LiveSyncRecords.page, "P"), now = LiveRecordKey(favorite, "G"), old = LiveRecordKey(applet, "G")
    var state = LiveSyncState()
    state.wireFormat = 1
    state.base[page.string] = .init(fields: ["title": .string("Plan"), "locked": .bool(true)], times: ["title": 100, "locked": 100],
                                    deletedAt: nil, device: "mac-before")
    state.base[old.string] = .init(fields: ["url": .string("https://g.example"), "title": .string("G"), "locked": .bool(false)],
                                   times: ["url": 100, "title": 100, "locked": 100], deletedAt: nil, device: "mac-before")
    LiveSyncEngine.diffAll([page: ["title": .string("Plan"), "pinned": .bool(true)],
                            now: ["url": .string("https://g.example"), "title": .string("G"), "pinned": .bool(false)]],
                           collections: [LiveSyncRecords.page, favorite, applet], state: &state, now: 1000)
    XCTAssertEqual(state.pending[page.string]?.fields["pinned"]?.time, 100, "the pin under its name now, at its time before")
    XCTAssertEqual(state.pending[now.string]?.create, true)
    XCTAssertEqual(state.pending[now.string]?.fields["title"]?.time, 100, "the favorite under its key now, at its row's times")
    XCTAssertNotNil(state.pending[old.string]?.delete, "and gone under the key before")
    let sent = LiveSyncEngine.changes(state).map { LiveRecordKey($0.collection, $0.id) }
    XCTAssertLessThan(sent.firstIndex(of: now)!, sent.firstIndex(of: old)!, "the create goes up before the delete, a push cut between them losing nothing")

    let plan = LiveSyncEngine.receive([
      LiveRow(collection: LiveSyncRecords.page, id: "P", seq: 1, device: "mac-a",
              fields: ["title": .string("Plan"), "locked": .bool(true), "pinned": .bool(false)], times: ["title": 100, "locked": 100, "pinned": 500]),
      LiveRow(collection: favorite, id: "G", seq: 2, device: "mac-a", deleted: true, deletedAt: 600),
      LiveRow(collection: applet, id: "G", seq: 3, device: "mac-a", deleted: true, deletedAt: 300),
    ], state: &state)
    XCTAssertNil(state.pending[page.string]?.fields["pinned"], "the unpin made since stands")
    XCTAssertEqual(plan.upserts[page]?["pinned"], .bool(false))
    XCTAssertNil(state.pending[now.string], "the removal made since stands")
    XCTAssertTrue(plan.deletes.contains(now))

    // A row with both names: the newer wins, whichever name it's under (a Mac from before set `locked` after the move).
    let both = LiveSyncState.Base(fields: ["locked": .bool(true), "pinned": .bool(false)], times: ["locked": 700, "pinned": 500],
                                  deletedAt: nil, device: "mac-before")
    XCTAssertEqual(LiveSyncNames.current(LiveApplyPlan(upserts: [page: both.fields])) { $0 == page ? both : nil }.upserts[page],
                   ["pinned": .bool(true)])

    // Changes made under the names before while paused go up under the names now, at the time they were made.
    var paused = LiveSyncState()
    paused.wireFormat = 1
    paused.pending[page.string] = LiveSyncState.Pending(fields: ["locked": .init(value: .bool(false), time: 200)])
    paused.pending[old.string] = LiveSyncState.Pending(delete: 250)
    LiveSyncNames.movePending(&paused)
    XCTAssertEqual(paused.pending[page.string]?.fields["pinned"], .init(value: .bool(false), time: 200))
    XCTAssertNil(paused.pending[page.string]?.fields["locked"])
    XCTAssertEqual(paused.pending[now.string]?.delete, 250)
    XCTAssertNil(paused.pending[old.string])
  }

  /// A Mac that held the account as it was before the move (paused on an older Dew) and updates after another Mac moved
  /// it and changed things: its first sync leaves those changes as they are. Its clock runs a day ahead, as a Mac that
  /// updates later would compare: its move must not count as a change made then.
  func testAMacUpdatedAfterTheMoveLeavesTheChangesMadeSince() async throws {
    let made = FakeLiveServer(), server = FakeLiveServer()
    let source = await LiveMac("mac-source", server: made)
    try await source.start()
    let work = Fixture.workspace("Work", in: source.library)
    let plan = Fixture.tab("https://plan.example", title: "Plan", in: work)
    plan.pinned = true
    plan.pinnedURL = plan.url
    let g = BrowserTab(url: URL(string: "https://g.example")!, title: "G"), f = BrowserTab(url: URL(string: "https://f.example")!, title: "F")
    source.library.insertFavorite(g, in: .shared)
    source.library.insertFavorite(f, in: .shared)
    try await source.round()
    let before = 1_792_000_000_000.0
    for collection in LiveSyncRecords.structure {
      for row in made.rows(collection) where row.deletedAt == nil {
        let fields = Dictionary(uniqueKeysWithValues: row.fields.map { (Self.oldName[$0.key] ?? $0.key, $0.value) })
        server.inject(collection == favorite ? applet : collection, row.id, device: "mac-before", create: true, fields: fields, at: before)
      }
    }

    // B takes the account in as it was, and can't send (as a Mac on an older Dew that pauses): its move waits.
    let b = await LiveMac("mac-b", server: server, clock: 1_793_100_000)
    server.beforePush = { throw URLError(.notConnectedToInternet) }
    try await b.start()
    server.beforePush = nil
    XCTAssertEqual(b.page("Plan")?.pinned, true)

    // A moves the account, then unpins the page, removes G and renames F.
    let a = await LiveMac("mac-a", server: server)
    try await a.start()
    try await a.round()
    let aPlan = try XCTUnwrap(a.page("Plan")), aG = try XCTUnwrap(a.library.allFavorites.first { $0.id == g.id })
    let aF = try XCTUnwrap(a.library.allFavorites.first { $0.id == f.id })
    aPlan.pinned = false
    aPlan.pinnedURL = nil
    a.library.removeFavorite(aG)
    aF.overriddenTitle = "F renamed"
    try await a.round()

    // B gets through: A's changes stand, on the server and on both Macs.
    try await b.round()
    try await b.round()
    try await a.round()
    XCTAssertEqual(server.row(LiveSyncRecords.page, plan.id.uuidString)?.fields["pinned"] as? Bool, false, "the unpin stands")
    XCTAssertNotNil(server.row(favorite, g.id.uuidString)?.deletedAt, "the removal stands")
    XCTAssertEqual(server.row(favorite, f.id.uuidString)?.fields["overriddenTitle"] as? String, "F renamed", "the rename stands")
    for (name, mac) in [("A", a), ("B", b)] {
      XCTAssertEqual(mac.page("Plan")?.pinned, false, name)
      XCTAssertNil(mac.library.allFavorites.first { $0.id == g.id }, "\(name): G stays removed")
      XCTAssertEqual(mac.library.allFavorites.first { $0.id == f.id }?.overriddenTitle, "F renamed", name)
    }
  }

  /// A moved row keeps its stale `locked` for good: it never overrides this Mac's pin change waiting to go up, when
  /// another Mac's change of another field brings the row.
  func testAPinChangeWaitingHereSurvivesARowWithTheStaleOldField() {
    let key = LiveRecordKey(LiveSyncRecords.page, "P")
    var state = LiveSyncState()
    state.wireFormat = 1
    state.base[key.string] = .init(fields: ["locked": .bool(true), "pinned": .bool(true), "title": .string("Old")],
                                   times: ["locked": 100, "pinned": 100, "title": 100], deletedAt: nil, device: "a")
    LiveSyncEngine.diff([key: ["pinned": .bool(false), "title": .string("Old")]], state: &state, now: 1000)
    XCTAssertEqual(state.pending[key.string]?.fields["pinned"]?.value, .bool(false), "unpinned here")
    let row = LiveRow(collection: LiveSyncRecords.page, id: "P", seq: 5, device: "b", deleted: false,
                      fields: ["locked": .bool(true), "pinned": .bool(true), "title": .string("New")],
                      times: ["locked": 100, "pinned": 100, "title": 900])
    let pulled = LiveSyncEngine.receive([row], state: &state)
    XCTAssertEqual(state.pending[key.string]?.fields["pinned"]?.value, .bool(false), "still waiting")
    for plan in [pulled, LiveSyncEngine.unappliedPlan(state)] {
      let read = LiveSyncNames.current(plan) { state.base[$0.string] }
      XCTAssertEqual(read.upserts[key]?["title"], .string("New"))
      XCTAssertNil(read.upserts[key]?["pinned"], "the stale locked doesn't pin the page again here")
    }
  }

  /// An edit goes later than the value it replaces under either name: a row whose `locked` is newer than its `pinned`
  /// (a Mac on format 0 with its clock ahead) can't hide an unpin made here.
  func testAnEditGoesLaterThanTheRowsOldNameToo() {
    let key = LiveRecordKey(LiveSyncRecords.page, "P")
    var state = LiveSyncState()
    state.wireFormat = 1
    state.base[key.string] = .init(fields: ["locked": .bool(true), "pinned": .bool(true)], times: ["locked": 5000, "pinned": 50],
                                   deletedAt: nil, device: "a")
    LiveSyncEngine.diff([key: ["pinned": .bool(false)]], state: &state, now: 1000)
    XCTAssertGreaterThan(state.pending[key.string]?.fields["pinned"]?.time ?? 0, 5000)
  }

  /// The first Mac to move an account does it from the server's rows, not from its own week-old copy: one that quit on
  /// format 0 and opens on format 1 after another Mac on format 0 renamed a favorite and removed one leaves both as they
  /// are. (A round pushes before it pulls: the move waits for this launch's first exchange.)
  func testTheFirstMacToMoveAnAccountMovesItFromTheServersRows() async throws {
    let made = FakeLiveServer(), server = FakeLiveServer()
    let source = await LiveMac("mac-source", server: made)
    try await source.start()
    let g = BrowserTab(url: URL(string: "https://g.example")!, title: "G"), f = BrowserTab(url: URL(string: "https://f.example")!, title: "F")
    source.library.insertFavorite(g, in: .shared)
    source.library.insertFavorite(f, in: .shared)
    _ = Fixture.workspace("Work", in: source.library)
    try await source.round()
    let before = 1_792_000_000_000.0
    for collection in LiveSyncRecords.structure {
      for row in made.rows(collection) where row.deletedAt == nil {
        let fields = Dictionary(uniqueKeysWithValues: row.fields.map { (Self.oldName[$0.key] ?? $0.key, $0.value) })
        server.inject(collection == favorite ? applet : collection, row.id, device: "mac-before", create: true, fields: fields, at: before)
      }
    }
    // R takes the account in and can't send that launch (as a Mac on format 0 would only have read it).
    let r = await LiveMac("mac-r", server: server)
    server.beforePush = { throw URLError(.notConnectedToInternet) }
    try await r.start()
    server.beforePush = nil
    XCTAssertEqual(server.rows(favorite).count, 0, "nothing moved from that launch")
    // A week on, another Mac on format 0 renamed F and removed G.
    let later = before + 7 * 24 * 3_600_000
    server.inject(applet, f.id.uuidString, device: "mac-old", fields: ["overriddenTitle": "F renamed"], at: later)
    server.injectDelete(applet, g.id.uuidString, device: "mac-old", at: later)

    try await r.relaunch()
    try await r.round()
    try await r.round()
    XCTAssertNil(r.library.allFavorites.first { $0.id == g.id }, "G stays removed")
    func describe(_ row: FakeLiveServer.Row?) -> String {
      row.map { "\($0.deletedAt == nil ? "live" : "deleted") \($0.fields["overriddenTitle"] ?? "-")@\($0.times["overriddenTitle"] ?? 0)" } ?? "none"
    }
    XCTAssertEqual(r.library.allFavorites.first { $0.id == f.id }?.overriddenTitle, "F renamed",
                   "R has \(r.library.allFavorites.map { "\($0.title)/\($0.overriddenTitle ?? "-")" }); favorite/F \(describe(server.row(favorite, f.id.uuidString))); applet/F \(describe(server.row(applet, f.id.uuidString))); pending \(r.live.state.pending.keys.filter { $0.contains(f.id.uuidString) })")
    XCTAssertTrue(server.row(favorite, g.id.uuidString).map { $0.deletedAt != nil } ?? true, "G isn't made again under favorite")
    XCTAssertEqual(server.row(favorite, f.id.uuidString)?.fields["overriddenTitle"] as? String, "F renamed", "F moved as it is now")
    XCTAssertNotNil(server.row(applet, f.id.uuidString)?.deletedAt, "and gone under applet")
  }

  /// A move made on a launch that couldn't send it waits through the whole of the next launch's first exchange, not only
  /// while its row before is live: a pull in that exchange that deletes the row (another Mac removed the favorite) can't
  /// let the make out on the exchange's next push, which would bring the favorite back.
  func testAMoveFromAnEarlierLaunchWaitsThroughTheWholeFirstExchange() async throws {
    let made = FakeLiveServer(), server = FakeLiveServer()
    let source = await LiveMac("mac-source", server: made)
    try await source.start()
    let h = BrowserTab(url: URL(string: "https://h.example")!, title: "H")
    source.library.insertFavorite(h, in: .shared)
    _ = Fixture.workspace("Work", in: source.library)
    try await source.round()
    let before = 1_792_000_000_000.0
    func plant(_ rows: [FakeLiveServer.Row], as collection: String) {
      for row in rows where row.deletedAt == nil {
        let fields = Dictionary(uniqueKeysWithValues: row.fields.map { (Self.oldName[$0.key] ?? $0.key, $0.value) })
        server.inject(collection, row.id, device: "mac-before", create: true, fields: fields, at: before)
      }
    }
    for collection in LiveSyncRecords.structure where collection != favorite { plant(made.rows(collection), as: collection) }
    let r = await LiveMac("mac-r", server: server)
    try await r.start()
    try await r.round()
    // A favorite from a Mac before format 1 comes in; R moves it, but can't send the move before it quits.
    plant(made.rows(favorite), as: applet)
    server.beforePush = { throw URLError(.notConnectedToInternet) }
    try await r.round()
    XCTAssertNotNil(r.library.allFavorites.first { $0.id == h.id })
    XCTAssertNotNil(r.live.state.pending["\(favorite)/\(h.id.uuidString)"], "the move waits to go up")
    // Meanwhile that Mac removes H.
    server.injectDelete(applet, h.id.uuidString, device: "mac-before", at: before + 3_600_000)

    // Next launch: a change of its own goes up first, its answer brings H's delete, and the exchange pushes again.
    try await r.relaunch()
    server.beforePush = nil
    r.workspace("Work")?.title = "Work, renamed"
    try await r.round()
    try await r.round()
    XCTAssertNil(r.library.allFavorites.first { $0.id == h.id }, "H stays removed here")
    XCTAssertTrue(server.row(favorite, h.id.uuidString).map { $0.deletedAt != nil } ?? true, "and isn't made again under favorite")
    XCTAssertNil(r.live.state.pending["\(favorite)/\(h.id.uuidString)"], "its make is gone")
  }

  /// The same, when the next launch's first exchange pushes twice: a change of its own waiting from before goes up first,
  /// that push's answer records H's delete (rows are applied to the library only after the exchange), and the exchange
  /// pushes again. The make, its row before now deleted, still waits: it would bring H back under `favorite`.
  func testAMoveWaitsThroughAFirstExchangeThatPushesTwice() async throws {
    let made = FakeLiveServer(), server = FakeLiveServer()
    let source = await LiveMac("mac-source", server: made)
    try await source.start()
    let h = BrowserTab(url: URL(string: "https://h.example")!, title: "H")
    source.library.insertFavorite(h, in: .shared)
    _ = Fixture.workspace("Work", in: source.library)
    try await source.round()
    let before = 1_792_000_000_000.0
    func plant(_ rows: [FakeLiveServer.Row], as collection: String) {
      for row in rows where row.deletedAt == nil {
        let fields = Dictionary(uniqueKeysWithValues: row.fields.map { (Self.oldName[$0.key] ?? $0.key, $0.value) })
        server.inject(collection, row.id, device: "mac-before", create: true, fields: fields, at: before)
      }
    }
    for collection in LiveSyncRecords.structure where collection != favorite { plant(made.rows(collection), as: collection) }
    let r = await LiveMac("mac-r", server: server)
    try await r.start()
    try await r.round()
    plant(made.rows(favorite), as: applet)
    server.beforePush = { throw URLError(.notConnectedToInternet) }
    try await r.round()
    XCTAssertNotNil(r.live.state.pending["\(favorite)/\(h.id.uuidString)"], "the move waits to go up")
    server.injectDelete(applet, h.id.uuidString, device: "mac-before", at: before + 3_600_000)
    // A change of its own, made before R quits, can't go up either.
    r.workspace("Work")?.title = "Work, renamed"
    try await r.round()

    // Next launch: its first exchange fails at the push (still offline), so the move stays closed; then it gets through.
    try await r.relaunch()
    server.beforePush = nil
    try await r.round()
    XCTAssertTrue(server.row(favorite, h.id.uuidString).map { $0.deletedAt != nil } ?? true, "H isn't made again under favorite")
    try await r.round()
    XCTAssertNil(r.library.allFavorites.first { $0.id == h.id }, "H stays removed here")
    XCTAssertTrue(server.row(favorite, h.id.uuidString).map { $0.deletedAt != nil } ?? true)
    XCTAssertEqual(server.row(LiveSyncRecords.workspace, try XCTUnwrap(r.workspace("Work, renamed")).id.uuidString)?.fields["title"] as? String,
                   "Work, renamed", "the change of its own went up")
  }

  /// A Mac on format 1 joining an account from before shows its favorite and pinned page, moves them to the names now,
  /// and the next Mac gets each once. A restore of a copy from before the move takes nothing away.
  func testAnAccountFromBeforeMovesAndAVersionFromBeforeRestoresWhole() async throws {
    // What a Mac from before had on the server: made here, then planted under the old names.
    let made = FakeLiveServer(), server = FakeLiveServer()
    let source = await LiveMac("mac-source", server: made)
    try await source.start()
    let work = Fixture.workspace("Work", in: source.library)
    let plan = Fixture.tab("https://plan.example", title: "Plan", in: work)
    plan.pinned = true
    plan.pinnedURL = plan.url
    let mail = BrowserTab(url: URL(string: "https://mail.example")!, title: "Mail")
    mail.pinned = true
    mail.pinnedURL = mail.url
    source.library.insertFavorite(mail, in: .shared)
    try await source.round()
    var planted = 0
    for collection in LiveSyncRecords.structure {
      for row in made.rows(collection) where row.deletedAt == nil {
        let fields = Dictionary(uniqueKeysWithValues: row.fields.map { (Self.oldName[$0.key] ?? $0.key, $0.value) })
        server.inject(collection == favorite ? applet : collection, row.id, device: "mac-before", create: true, fields: fields)
        planted += 1
      }
    }
    XCTAssertGreaterThan(planted, 3)
    XCTAssertEqual(server.rows(favorite).count, 0)
    let before = server.snapshot()

    let b = await LiveMac("mac-b", server: server)
    try await b.start()
    try await b.round()
    let bMail = try XCTUnwrap(b.library.allFavorites.first { $0.id == mail.id }, "the favorite from before")
    XCTAssertTrue(bMail.pinned)
    XCTAssertEqual(b.page("Plan")?.pinned, true, "the pinned page from before")
    XCTAssertEqual(b.page("Plan")?.pinnedURL, plan.url)
    // Moved: under its name now, gone under the old one; the page's pin under its field now.
    XCTAssertEqual(server.row(favorite, mail.id.uuidString)?.deletedAt, nil)
    XCTAssertEqual(server.row(favorite, mail.id.uuidString)?.fields["pinned"] as? Bool, true)
    XCTAssertNotNil(server.row(applet, mail.id.uuidString)?.deletedAt, "the old key deleted")
    XCTAssertEqual(server.row(LiveSyncRecords.page, plan.id.uuidString)?.fields["pinned"] as? Bool, true)

    let c = await LiveMac("mac-c", server: server)
    try await c.start()
    try await c.round()
    XCTAssertEqual(c.library.allFavorites.filter { $0.id == mail.id }.count, 1, "once, after the move")
    XCTAssertEqual(c.page("Plan")?.pinned, true)

    // A version from before the move: the old key back, the one now deleted (both restorable).
    _ = try await b.live.restoreVersion(before)
    try await b.round()
    try await c.round()
    for (name, mac) in [("B", b), ("C", c)] {
      XCTAssertNotNil(mac.library.allFavorites.first { $0.id == mail.id }, "\(name): the favorite stays through the restore")
      XCTAssertEqual(mac.page("Plan")?.pinned, true, name)
    }
  }

  /// Names from before that come in later (a Mac from before still writing, until it pauses) are moved at once, not at
  /// this Mac's next launch.
  func testOldNamesThatComeInLaterAreMovedAtOnce() async throws {
    let server = FakeLiveServer()
    let b = await LiveMac("mac-b", server: server)
    try await b.start()
    try await b.round()
    let id = UUID().uuidString
    server.inject(applet, id, device: "mac-before", create: true, fields: ["order": 0, "url": "https://docs.example", "title": "Docs", "locked": true,
                                                                            "lockedUrl": "https://docs.example"])
    try await b.round()
    try await b.round()
    XCTAssertEqual(b.library.allFavorites.first { $0.id.uuidString == id }?.pinned, true)
    XCTAssertEqual(server.row(favorite, id)?.deletedAt, nil, "under its name now")
    XCTAssertEqual(server.row(favorite, id)?.fields["pinned"] as? Bool, true)
    XCTAssertNotNil(server.row(applet, id)?.deletedAt, "gone under the old one")
  }

  private static let oldName = Dictionary(uniqueKeysWithValues: EarlierNames.pinFields.map { ($0.value, $0.key) })
    .merging(EarlierNames.settingFields.map { ($0.value, $0.key) }) { a, _ in a }
}
