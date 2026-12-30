import GRDB
import os
import XCTest
@testable import DewCore

/// Live sync on the item tables: changes come from the session store's batches, the state is in the database, a new Mac
/// rebuilds everything from records, and history, cookies, dividers and settings are records.
@MainActor
final class LiveSyncStateTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  /// A Mac with something of everything live sync carries.
  private func furnish(_ mac: LiveMac) async throws -> (work: Workspace, folder: PageFolder, profile: BrowserProfile) {
    let work = Fixture.workspace("Work", in: mac.library)
    work.icon = "💼"
    let root = Fixture.tab("https://example.com/root", title: "Root", in: work)
    Fixture.tab("https://example.com/child", title: "Child", in: work, parent: root)
    let other = Fixture.tab("https://example.com/other", title: "Other", in: work)
    let folder = PageFolder(name: "Projects", icon: "📁")
    work.insertFolder(folder)
    let reading = PageDivider(name: "Reading"), later = PageDivider(name: "Later")
    folder.insertDivider(reading, at: 0)
    folder.insertDivider(later, at: 1)
    other.setMembership(FolderMembership(folderID: folder.id, dividerID: reading.id))
    let profile = BrowserProfile(name: "Client", color: .green)
    mac.library.addProfile(profile)
    let mail = Fixture.workspace("Mail", in: mac.library)
    mail.profileID = profile.id
    other.profileID = profile.id
    mac.preferences.perPageProfiles = true
    mac.library.insertFavorite(BrowserTab(url: URL(string: "https://calendar.example")!, title: "Calendar"), in: .shared)
    mac.library.insertFavorite(BrowserTab(url: URL(string: "https://linear.app")!, title: "Linear"), in: .shared)
    let site = PagePreference(host: "news.example")
    site.zoomFactor = 1.25
    site.camera = .deny
    mac.library.addPagePreference(site)
    mac.library.saveLinkRule(LinkRule(text: "github.com", workspaceID: work.id))
    mac.library.linkPreviewMode = .withoutRule
    mac.library.defaultProfileID = profile.id
    mac.preferences.showLinksOnHover = true
    mac.preferences.colorScheme = .dark
    mac.preferences.highRefreshRate = .on
    mac.backend.dewAgentSettings.tidyInstructions = "By project."
    mac.backend.ai.set(.names, on: false)
    mac.backend.ai.set(.voice, on: false)
    mac.backend.ai.set(.tidyDownloads, on: false)
    mac.backend.ai.enabled = false
    let visit = Date(timeIntervalSince1970: mac.clock - 3600)
    _ = try await mac.history.recordVisit(.init(url: URL(string: "https://example.com/root")!, title: "Root", visitTime: visit))
    _ = try await mac.history.recordVisit(.init(url: URL(string: "https://old.example")!, title: "Old",
                                                visitTime: Date(timeIntervalSince1970: mac.clock - 100 * 86_400)))
    mac.cookieStore.set("session", "s3cr3t", domain: ".example.com")
    FolderLayout.normalize(work)
    return (work, folder, profile)
  }

  /// Loading the state applies again the records of the sets the build that moved the cursor last didn't know
  /// (`LiveMetaRecord.learned`), before they're read, and stamps this build's when it applied them or there was none.
  /// When that write fails, the state still loads as it is, and the stamp stays for the next launch.
  func testLoadingAppliesAgainWhatAnOlderBuildTookInSince() async throws {
    let count = AppDatabase.learnedRecordSets.count
    let tweak = "tweak/t", command = "commandsettings/all", page = "page/p"
    let failing = "CREATE TEMP TRIGGER failing BEFORE %@ ON %@ BEGIN SELECT RAISE(ABORT, 'disk full'); END"
    let cases: [(name: String, stamp: String?, failing: String?, again: Set<String>, after: String)] = [
      ("no stamp: the first launch of a build that writes it", nil, nil, [], "\(count) 5"),
      ("this build's own", "\(count) 5", nil, [], "\(count) 5"),
      ("a newer build's, which stays (nothing came in)", "\(count + 1) 5", nil, [], "\(count + 1) 5"),
      ("an older build that knew the tweaks only", "1 5", nil, [command, page], "\(count) 5"),
      ("a build from before the stamp moved the cursor since", "\(count) 3", nil, [tweak, command, page], "\(count) 5"),
      ("the rows can't be written", "1 5", String(format: failing, "UPDATE", "liveRecord"), [], "1 5"),
      ("the stamp can't be written", "1 5", String(format: failing, "UPDATE", "liveMeta"), [], "1 5"),
    ]
    for c in cases {
      let database = try AppDatabase.inMemory()
      try await database.writer.write { db in
        try LiveMetaRecord(key: LiveMetaRecord.account, value: FakeLiveServer.accountID.uuidString).insert(db)
        try LiveMetaRecord(key: LiveMetaRecord.cursor, value: "5").insert(db)
        if let stamp = c.stamp { try LiveMetaRecord(key: LiveMetaRecord.learned, value: stamp).insert(db) }
        for (key, base) in [(tweak, #"{"fields":{},"times":{},"device":"mac-b"}"#), (command, #"{"fields":{},"times":{},"device":"mac-b"}"#),
                            (page, #"{"fields":{"profile":"p1"},"times":{},"device":"mac-b"}"#)] {
          try LiveRecordRow(key: key, base: base, pending: nil, held: nil, unapplied: false, shown: #"{"x":"y"}"#).insert(db)
        }
        if let failing = c.failing { try db.execute(sql: failing) }
      }
      let loaded = try await LiveSyncLedger.load(accountID: FakeLiveServer.accountID, from: database)
      XCTAssertFalse(loaded.fresh, c.name)
      XCTAssertEqual(loaded.state.unapplied, c.again, c.name)
      XCTAssertTrue(c.again.allSatisfy { loaded.state.shown[$0] == nil }, "\(c.name): applied as the server has it")
      let stamp = try await database.writer.read { try LiveMetaRecord.fetchOne($0, key: LiveMetaRecord.learned)?.value }
      XCTAssertEqual(stamp, c.after, "\(c.name): the stamp")
    }
  }

  /// The older build advanced the cursor repeatedly, each time without applying the colors it received.
  func testAnOlderBuildCanReceiveWorkspaceColorsAndLaterTheirReset() async throws {
    let database = try AppDatabase.inMemory()
    let account = FakeLiveServer.accountID
    let w = LiveRecordKey(LiveSyncRecords.workspace, UUID().uuidString)
    let known = try XCTUnwrap(AppDatabase.learnedRecordSets.firstIndex(of: AppDatabase.workspaceThemeRecordKeys))
    for cursor in 1...3 {
      let incoming: LiveValue = cursor == 2 ? .null : .string("sky")
      let local: LiveValue = cursor == 2 ? .string("sky") : .null
      let base = LiveSyncState.Base(fields: ["theme": incoming, "title": .string("Home")], times: ["theme": 5], deletedAt: nil, device: "mac-b")
      let json = String(decoding: try JSONEncoder().encode(base), as: UTF8.self)
      try await database.writer.write { db in
        try LiveMetaRecord(key: LiveMetaRecord.account, value: account.uuidString).upsert(db)
        try LiveMetaRecord(key: LiveMetaRecord.cursor, value: String(cursor)).upsert(db)
        try LiveMetaRecord(key: LiveMetaRecord.learned, value: "\(known) \(cursor)").upsert(db)
        try db.execute(sql: "INSERT OR REPLACE INTO workspace (id, createdAt, theme) VALUES (?, ?, ?)", arguments: [w.id, Date(), local.string])
        try LiveRecordRow(key: w.string, base: json, pending: nil, held: nil, unapplied: false, shown: nil).upsert(db)
      }
      // The updated app opens the database with sync off. A new color chosen before sync starts still wins.
      let reopened = try AppDatabase(database.writer)
      if cursor == 3 {
        try await reopened.writer.write { db in try db.execute(sql: "UPDATE workspace SET theme = 'lilac'") }
      }
      var state = try await LiveSyncLedger.load(accountID: account, from: reopened).state
      let shown: LiveValue = cursor == 3 ? .string("lilac") : local
      LiveSyncEngine.diff([w: ["theme": shown, "title": .string("Trip")]], state: &state, now: 10)
      if cursor == 3 {
        XCTAssertEqual(state.pending[w.string]?.fields["theme"]?.value, shown)
        XCTAssertNil(LiveSyncEngine.unappliedPlan(state).upserts[w]?["theme"])
        continue
      }
      XCTAssertEqual(LiveSyncEngine.unappliedPlan(state).upserts[w]?["theme"], incoming)
      XCTAssertEqual(state.pending[w.string]?.fields["title"]?.value, .string("Trip"), "keep an offline rename")
      XCTAssertNil(state.pending[w.string]?.fields["theme"])
    }
  }

  /// A build from before icon pictures synced takes them in and leaves them. Updated, the Mac shows what the server says,
  /// over a file it never sent too (the first Mac to send one wins), and an icon picked before its first sync stays.
  func testAnOlderBuildCanReceiveAWorkspacesPictureAndLaterItsRemoval() async throws {
    let account = FakeLiveServer.accountID
    let known = try XCTUnwrap(AppDatabase.learnedRecordSets.firstIndex(of: AppDatabase.workspacePictureRecordKeys))
    let file = "file:///icons/mine.png"
    let cases: [(name: String, incoming: LiveValue, icon: String?, record: LiveValue, taken: Bool)] = [
      ("a picture, over an emoji", .string("AAAA"), nil, .null, true),
      ("a picture, over a file never sent", .string("AAAA"), file, .string("BBBB"), true),
      ("its removal, over a file never sent", .null, file, .string("BBBB"), true),
      ("a picture, and one picked here since", .string("AAAA"), nil, .string("CCCC"), false),
    ]
    for c in cases {
      let database = try AppDatabase.inMemory()
      let w = LiveRecordKey(LiveSyncRecords.workspace, UUID().uuidString)
      let base = LiveSyncState.Base(fields: ["iconImage": c.incoming, "title": .string("Home")], times: ["iconImage": 5], deletedAt: nil, device: "mac-b")
      let json = String(decoding: try JSONEncoder().encode(base), as: UTF8.self)
      try await database.writer.write { db in
        try LiveMetaRecord(key: LiveMetaRecord.account, value: account.uuidString).upsert(db)
        try LiveMetaRecord(key: LiveMetaRecord.cursor, value: "1").upsert(db)
        try LiveMetaRecord(key: LiveMetaRecord.learned, value: "\(known) 1").upsert(db)
        try db.execute(sql: "INSERT INTO workspace (id, createdAt, iconURL) VALUES (?, ?, ?)", arguments: [w.id, Date(), c.icon])
        try LiveRecordRow(key: w.string, base: json, pending: nil, held: nil, unapplied: false, shown: nil).upsert(db)
      }
      var state = try await LiveSyncLedger.load(accountID: account, from: try AppDatabase(database.writer)).state
      LiveSyncEngine.diff([w: ["iconImage": c.record, "title": .string("Trip")]], state: &state, now: 10)
      XCTAssertEqual(LiveSyncEngine.unappliedPlan(state).upserts[w]?["iconImage"], c.taken ? c.incoming : nil, c.name)
      XCTAssertEqual(state.pending[w.string]?.fields["iconImage"]?.value, c.taken ? nil : c.record, c.name)
      XCTAssertEqual(state.pending[w.string]?.fields["title"]?.value, .string("Trip"), "\(c.name): a rename made offline stays")
    }
  }

  /// A Mac on a build from before per-page profiles took in a page's profile and left its page without one. Updated
  /// (`v34-page-profile`), it applies it, rather than sending it up cleared with its next change to the page.
  func testAMacThatUpdatesKeepsAPageProfileItsOlderBuildTookIn() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let page = Fixture.tab("https://example.com/mail", title: "Mail", in: work)
    let profile = BrowserProfile(name: "Client", color: .green)
    a.library.addProfile(profile)
    page.profileID = profile.id
    try await a.start()
    try await a.round()
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.page("Mail")?.profileID, profile.id)
    // What the older build kept: the record, taken as applied; the page without a profile.
    try await b.database.writer.write { db in
      try db.execute(sql: "UPDATE tab SET profileId = NULL")
      try db.execute(sql: "UPDATE liveRecord SET unapplied = 0, shown = NULL, pending = NULL WHERE key >= 'page/' AND key < 'page0'")
      try AppDatabase.applyLearnedRecords(db, keys: AppDatabase.pageProfileRecordKeys)
    }
    try await b.relaunch()
    try await b.round()
    let mail = try XCTUnwrap(b.page("Mail"))
    mail.pinned = true
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.page("Mail")?.profileID, profile.id, "taken in, not left out")
    XCTAssertEqual(a.page("Mail")?.profileID, profile.id, "and never sent up cleared")
  }

  func testANewMacRebuildsEverythingFromRecords() async throws {
    let (work, folder, profile) = try await furnish(a)
    try await a.start()
    // B is new: its first launch made an untouched Home workspace.
    let home = Workspace(title: "Home", icon: "🏠")
    b.library.addToWorkspaces(home)
    b.library.currentWorkspace = home
    b.preferences.preferredLanguage = "German"  // as its first launch stored them (`Preferences.prepareLaunch`)
    b.preferences.languagesWithTranslationDisabled = ["de", "en"]
    try await b.start()

    XCTAssertNil(b.library.workspace(withID: home.id), "the new Mac's untouched Home gave way to the account's")
    XCTAssertNil(server.row("workspace", home.id.uuidString), "and never went up")
    let ws = try XCTUnwrap(b.library.workspace(withID: work.id))
    XCTAssertEqual(ws.icon, "💼")
    XCTAssertEqual(ws.tabs.map(\.title), ["Root", "Child", "Other"])
    XCTAssertEqual(ws.tabs[1].parent?.title, "Root")
    XCTAssertEqual(ws.folder(withID: folder.id)?.dividers.map(\.name), ["Reading", "Later"])
    XCTAssertEqual(b.page("Other")?.membership?.dividerID, folder.dividers[0].id)
    XCTAssertEqual(b.library.profile(withID: profile.id)?.name, "Client")
    XCTAssertEqual(b.workspace("Mail")?.profileID, profile.id)
    XCTAssertEqual(ws.tabs.map(\.profileID), [nil, nil, profile.id], "a page's own profile")
    XCTAssertTrue(b.preferences.perPageProfiles, "the Per-page profiles switch goes with the account")
    XCTAssertEqual(b.library.favorites(in: .shared).map(\.title), ["Calendar", "Linear"])
    let site = try XCTUnwrap(b.library.pagePreferences.first { $0.host == "news.example" })
    XCTAssertEqual(site.zoomFactor, 1.25)
    XCTAssertEqual(site.camera, .deny)
    XCTAssertEqual(b.library.linkRules.map(\.text), ["github.com"])
    XCTAssertEqual(b.library.linkPreviewMode, .withoutRule)
    XCTAssertEqual(b.library.defaultProfileID, profile.id)
    XCTAssertTrue(b.preferences.showLinksOnHover)
    XCTAssertEqual(b.preferences.colorScheme, .dark)
    XCTAssertEqual(b.preferences.preferredLanguage, "English (US)", "the account's Translate into, not the new Mac's own language")
    XCTAssertEqual(b.preferences.languagesWithTranslationDisabled, [], "the account's list, though it's empty, not the new Mac's languages")
    XCTAssertEqual(b.preferences.highRefreshRate, .pluggedIn, "120 FPS is this Mac's own")
    XCTAssertEqual(b.backend.dewAgentSettings.tidyInstructions, "By project.")
    XCTAssertFalse(b.backend.ai.isSwitchedOn(.names), "Page Rename goes with the account")
    XCTAssertFalse(b.backend.ai.isSwitchedOn(.voice), "and each AI switch")
    XCTAssertFalse(b.backend.ai.isSwitchedOn(.tidyDownloads), "Rename downloads too")
    XCTAssertTrue(b.backend.ai.isSwitchedOn(.chat))
    XCTAssertFalse(b.backend.ai.enabled, "and the AI switch")
    XCTAssertFalse(b.backend.api.aiGate.allows(.chat), "which the other Mac's requests obey")
    let visits = try await b.history.visits(for: URL(string: "https://example.com/root")!)
    XCTAssertEqual(visits.count, 1)
    let old = try await b.history.visits(for: URL(string: "https://old.example")!)
    XCTAssertEqual(old.count, 1, "and older visits: history syncs for good")
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "s3cr3t")
    XCTAssertFalse(b.live.state.hasPending, "nothing that came down goes back up")
  }

  func testTwoMacsEditingDifferentDividersOfAFolderBothKeepTheirEdit() async throws {
    let (_, folder, _) = try await furnish(a)
    try await a.start()
    try await b.start()
    server.offline = true
    a.clock += 10
    folder.dividers[0].name = "Reading (A)"
    try await a.round()
    b.clock += 20
    let bFolder = try XCTUnwrap(b.workspace("Work")?.folder(withID: folder.id))
    bFolder.dividers[1].isCollapsed = true
    bFolder.dividers[1].name = "Later (B)"
    try await b.round()
    server.offline = false
    try await a.round()
    try await b.round()
    try await a.round()
    for mac in [a!, b!] {
      let f = try XCTUnwrap(mac.workspace("Work")?.folder(withID: folder.id))
      XCTAssertEqual(f.dividers.map(\.name), ["Reading (A)", "Later (B)"], mac.deviceID)
      XCTAssertTrue(f.dividers[1].isCollapsed)
    }
  }

  func testDividersAddedAtTheSamePlaceOnTwoMacsEndUpInOneOrderAndAMoveSendsTheMovedOneOnly() async throws {
    let (_, folder, _) = try await furnish(a)
    try await a.start()
    try await b.start()
    server.offline = true
    a.clock += 10
    folder.insertDivider(PageDivider(name: "From A"), at: 1)
    try await a.round()
    b.clock += 20
    let bFolder = try XCTUnwrap(b.workspace("Work")?.folder(withID: folder.id))
    bFolder.insertDivider(PageDivider(name: "From B"), at: 1)
    try await b.round()
    server.offline = false
    for _ in 0..<3 {
      try await a.round()
      try await b.round()
    }
    let orders = try [a!, b!].map { mac in try XCTUnwrap(mac.workspace("Work")?.folder(withID: folder.id)).dividers }
    XCTAssertEqual(orders[0].map(\.name), orders[1].map(\.name))
    XCTAssertEqual(Set(orders[0].map(\.name)), ["Reading", "From A", "From B", "Later"])
    for dividers in orders { XCTAssertEqual(Set(dividers.map(\.sortKey)).count, 4, "each at a place of its own") }

    let seqs = { Dictionary(uniqueKeysWithValues: self.server.rows(LiveSyncRecords.divider).map { ($0.id, $0.seq) }) }
    let before = seqs()
    let last = try XCTUnwrap(folder.dividers.last)
    folder.insertDivider(last, at: 0)
    try await a.round()
    let after = seqs()
    XCTAssertEqual(Set(after.keys.filter { after[$0] != before[$0] }), [last.id.uuidString])
    try await b.round()
    XCTAssertEqual(b.workspace("Work")?.folder(withID: folder.id)?.dividers.map(\.name), folder.dividers.map(\.name))
  }

  /// Use your files is this Mac's own: a record from another Mac (or an older build that synced every switch) never
  /// turns it on here, while the record's other switches apply. An older build's Look it up switch is let go.
  func testUseYourFilesIsNeverTakenFromAnotherMac() async throws {
    try await a.start()
    a.backend.dewAgentSettings.tidyInstructions = "By project."
    try await Task.sleep(for: .milliseconds(20))
    try await a.round()
    // An older build's record: its id and switches under their earlier names (stand-ins: they're known by their digests).
    func earlier(_ now: String) -> String {
      standIn("earlier\(now)", for: EarlierNames.agentSwitches.first { $0.value == now }?.key ?? "")
    }
    let earlierID = standIn("earlier-agent", for: EarlierNames.agentID)
    server.inject(LiveSyncRecords.settings, earlierID, device: "old-mac", create: true, fields: [earlier(AIFeature.files.key): true, "earlierLookItUp": false,
                                                                                                earlier(AIFeature.summaries.key): false,
                                                                                                "tone": "pirate", "role": "captain", "instructions": "Answer in French."])
    try await a.round()
    XCTAssertFalse(a.backend.ai.isSwitchedOn(.summaries), "the record was applied")
    XCTAssertFalse(a.backend.ai.isSwitchedOn(.files), "but not Use your files")
  }

  func testPreferencesAndDewAgentSettingsAreRecords() async throws {
    try await a.start()
    try await b.start()
    a.preferences.reduceHints = true
    a.preferences.languagesWithTranslationDisabled = ["fr"]
    a.backend.dewAgentSettings.tidyInstructions = "Group by project, not by site."
    a.backend.dewAgentSettings.efforts = ["model-a": "high"]
    // A model only a newer build knows: kept and passed on as it is, never rewritten to the default.
    a.backend.dewAgentSettings.modelID = "model-from-a-newer-build"
    try await Task.sleep(for: .milliseconds(20))
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.backend.dewAgentSettings.tidyInstructions, "Group by project, not by site.", "Tidy's instructions go with the account")
    XCTAssertEqual(b.backend.dewAgentSettings.efforts, ["model-a": "high"], "the effort picked per model goes too")
    XCTAssertEqual(b.backend.dewAgentSettings.modelID, "model-from-a-newer-build", "the picked model goes as its id")
    try await b.round()
    try await a.round()
    XCTAssertEqual(a.backend.dewAgentSettings.modelID, "model-from-a-newer-build", "and comes back unchanged")
    XCTAssertEqual(server.row(LiveSyncRecords.settings, LiveSyncRecords.dewAgentID)?.fields["model"] as? String, "model-from-a-newer-build")
    XCTAssertTrue(b.preferences.reduceHints)
    XCTAssertEqual(b.preferences.languagesWithTranslationDisabled, ["fr"])
    // The tone, role and Custom instructions an older build synced are no longer written.
    let dewAgent = try XCTUnwrap(server.row(LiveSyncRecords.settings, LiveSyncRecords.dewAgentID))
    for gone in ["tone", "role", "instructions"] { XCTAssertNil(dewAgent.fields[gone], gone) }
    let preferences = try XCTUnwrap(server.row(LiveSyncRecords.settings, LiveSyncRecords.preferencesID))
    // This Mac's own, and what each Mac keeps per account (window places, 120 FPS, the download folder).
    for perMac in ["stoplightIsland", "enableAutomaticPageSuspension", "enableAutoHideTopbar", "preferHardwareVideoOnYouTube",
                   "preloadTopSites",
                   "appsWithoutAsking", "enableAnimations", "highRefreshRate", "downloadsFolder", "mainWindowFrame",
                   "mainWindowInitialFullScreen", "popoutInitialFrameSize"] {
      XCTAssertNil(preferences.fields[perMac], "\(perMac) is this Mac's own")
    }
    try await Task.sleep(for: .milliseconds(20))
    try await b.round()
    XCTAssertFalse(b.live.state.hasPending, "what came down isn't sent back")
  }

  func testOnlyTheItemsThatChangedAreCompared() async throws {
    let (work, _, _) = try await furnish(a)
    try await a.start()
    let page = work.tabs[0]
    page.overriddenTitle = "Renamed"
    let drained = a.library.changeLog.drain()
    let records = LiveSyncRecords.records(for: drained, in: a.live.sources)
    XCTAssertEqual(Set(records.keys), [LiveRecordKey(LiveSyncRecords.page, page.id.uuidString), LiveRecordKey(LiveSyncRecords.workspace, work.id.uuidString)],
                   "the page (and its workspace), not the library")
    let writes = try XCTUnwrap(a.live.liveWrites(for: drained))
    XCTAssertEqual(writes.rows.map(\.key), ["page/\(page.id.uuidString)"], "one record's state written")
  }

  func testTheStateIsInTheDatabaseAndAnOfflineEditSurvivesARelaunch() async throws {
    let (work, _, _) = try await furnish(a)
    try await a.start()
    try await b.start()
    let rows = try await a.database.writer.read { db in try LiveRecordRow.fetchCount(db) }
    XCTAssertGreaterThan(rows, 10, "every record's base is a row")
    let cursor = try await a.database.writer.read { db in try LiveMetaRecord.fetchOne(db, key: LiveMetaRecord.cursor)?.value }
    XCTAssertEqual(cursor.flatMap { Int($0) }, a.live.state.cursor)

    server.offline = true
    a.clock += 10
    work.title = "Renamed offline"
    try await a.round()
    XCTAssertTrue(a.live.state.hasPending)
    try await a.relaunch()
    XCTAssertTrue(a.live.state.hasPending, "the pending rename came back from the database")
    XCTAssertEqual(a.live.state.pending["workspace/\(work.id.uuidString)"]?.fields["title"]?.time, (a.clock * 1000).rounded(),
                   "with the time it was made")
    server.offline = false
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.library.workspace(withID: work.id)?.title, "Renamed offline")
  }

  /// A save that fails carries live sync's state for its changes too (an edit made offline, still to push): it's written
  /// with the next save, so the edit is still pending after a relaunch.
  func testLiveSyncsStateFromAFailedSaveIsWrittenByTheNextOne() async throws {
    let (work, _, _) = try await furnish(a)
    try await a.start()
    server.offline = true
    a.clock += 10
    try await a.database.writer.write { db in
      try db.execute(sql: """
        CREATE TRIGGER failLive BEFORE INSERT ON liveRecord BEGIN SELECT RAISE(ABORT, 'no room'); END;
        CREATE TRIGGER failLiveUpdates BEFORE UPDATE ON liveRecord BEGIN SELECT RAISE(ABORT, 'no room'); END;
        """)
    }
    work.title = "Renamed offline"
    await a.session.flush()?.value
    try await a.database.writer.write { db in try db.execute(sql: "DROP TRIGGER failLive; DROP TRIGGER failLiveUpdates") }
    await a.session.waitForWrites()
    let key = "workspace/\(work.id.uuidString)"
    let saved = try await a.database.writer.read { db in try LiveRecordRow.fetchOne(db, key: key) }
    XCTAssertNotNil(saved?.pending, "the next save wrote the pending rename's state")
    try await a.relaunch()
    XCTAssertNotNil(a.live.state.pending[key], "the pending rename came back from the database")
    server.offline = false
    try await a.round()
    try await b.start()
    XCTAssertEqual(b.library.workspace(withID: work.id)?.title, "Renamed offline")
  }

  /// Another account's data opens in this process (`DewBackend.stop`, the account switch in place): the sync half-way
  /// is canceled with its push, the pending edit stays in this data's database for this account, and nothing of it
  /// syncs again however it's asked.
  func testAnAccountSwitchStopsLiveSyncForGood() async throws {
    let (work, _, _) = try await furnish(a)
    try await a.start()
    a.backend.sync = a.sync
    a.clock += 10
    work.title = "Renamed before the switch"
    a.session.flush()
    let held = expectation(description: "the push is on its way")
    held.assertForOverFulfill = false
    server.beforePush = {
      held.fulfill()
      try await Task.sleep(for: .seconds(30))
    }
    let running = Task { await a.live.syncNow() }
    await fulfillment(of: [held], timeout: 5)
    let pushes = server.pushes
    a.backend.stop()
    await running.value
    XCTAssertFalse(a.live.isActive)
    XCTAssertFalse(a.live.isSyncing, "the sync half-way ended with the switch, not 30 s later")
    XCTAssertEqual(server.pushes, pushes, "the held push never went in")
    XCTAssertNotEqual(server.row("workspace", work.id.uuidString)?.fields["title"] as? String, "Renamed before the switch")
    await a.session.waitForWrites()
    let saved = try await LiveSyncLedger.load(accountID: FakeLiveServer.accountID, from: a.database)
    XCTAssertNotNil(saved.state.pending["workspace/\(work.id.uuidString)"], "pending in this data, for this account's next open")

    server.beforePush = nil
    let asked = server.requests.count
    a.live.refresh()
    XCTAssertFalse(a.live.isActive, "stopped for good")
    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    a.live.visitRecorded()
    a.live.historyCleared(since: nil)
    work.title = "Renamed after the switch"
    a.session.flush()
    await a.live.syncNow()
    await a.live.checkCookies()
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertFalse(a.live.isActive)
    XCTAssertEqual(server.requests.count, asked, "nothing asked of the server after the switch")
  }

  /// The engine's cookie calls don't end when a task is canceled: another Mac's cookies being applied when the account
  /// switches (a read under way) aren't written once it returns, into what is then the next account's profiles. They
  /// stay unapplied in this data, and the switch's wait (`finished()`) ends with that read.
  func testACookieApplyUnderWayAtAnAccountSwitchWritesNothing() async throws {
    try await a.start()
    try await b.start()
    let gated = HeldCookieStore(b.cookieStore)
    b.live.cookies = LiveCookies(store: gated)
    a.cookieStore.set("sid", "a-account", domain: ".shop.example")
    await a.live.checkCookies()
    try await a.round()
    gated.holding = true
    let running = Task { await b.live.syncNow() }
    for _ in 0..<400 where !gated.isHeld { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertTrue(gated.isHeld, "the apply is reading the cookies")
    b.backend.sync = b.sync
    b.backend.stop()
    let finished = Task { await b.live.finished(); return gated.isHeld }
    gated.release()
    let heldUntilTheEnd = await finished.value
    await running.value
    XCTAssertFalse(heldUntilTheEnd, "the switch's wait ends after the engine's read")
    XCTAssertEqual(gated.imports, 0, "nothing written after the switch")
    let stored = await b.cookieStore.allCookies(profile: .shared)
    XCTAssertTrue(stored.isEmpty)
    await b.session.waitForWrites()
    let saved = try await LiveSyncLedger.load(accountID: FakeLiveServer.accountID, from: b.database)
    XCTAssertTrue(saved.state.unapplied.contains { $0.hasPrefix(LiveSyncRecords.cookies + "/") }, "applied at this account's next open")
  }

  func testHistoryVisitsAndClearsGoToTheOtherMac() async throws {
    let (_, _, _) = try await furnish(a)
    try await a.start()
    try await b.start()
    _ = try await b.history.recordVisit(.init(url: URL(string: "https://b.example")!, title: "From B", visitTime: Date(timeIntervalSince1970: b.clock)))
    b.live.visitRecorded()
    try await b.round()
    try await a.round()
    let fromB = try await a.history.visits(for: URL(string: "https://b.example")!)
    XCTAssertEqual(fromB.count, 1)
    XCTAssertEqual(server.rows(LiveSyncRecords.visit).count, 3, "each visit once")

    try await a.history.clear()
    a.live.historyCleared(since: nil)
    try await a.round()
    try await b.round()
    let cleared = try await b.history.visits(for: URL(string: "https://b.example")!)
    let root = try await b.history.visits(for: URL(string: "https://example.com/root")!)
    XCTAssertTrue(cleared.isEmpty, "cleared there too")
    XCTAssertTrue(root.isEmpty)
  }

  /// A site's cookies go as a set (they often only work together): the newest set wins whole. A's set, read while its
  /// push was on its way, was compared with the set before B's sign-in. B's set comes in that push's answer (older than
  /// A's read, so not applied), and A's then goes up stale: A takes B's set. Keeping its own would never apply B's, and
  /// its next read would send its own again, which the server takes: B's sign-in undone.
  func testAStaleSetTakesTheServersSetEvenWhenItCameEarlier() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("session", "a-old", domain: ".shop.example")
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "a-old")
    b.clock = a.clock + 20
    b.cookieStore.set("session", "b-new", domain: ".shop.example")
    await b.live.checkCookies()
    try await b.round()
    // A, later: a change of its own goes up, and its cookies are read while that push is on its way.
    a.clock = b.clock + 20
    let work = Fixture.workspace("Work", in: a.library)
    a.session.flush()
    a.cookieStore.set("session", "a-other", domain: ".shop.example")
    nonisolated(unsafe) let liveA = a.live
    let once = OSAllocatedUnfairLock(initialState: false)
    server.beforePush = {
      guard once.withLock({ (done: inout Bool) -> Bool in defer { done = true }; return !done }) else { return }
      await Task { @MainActor in await liveA.checkCookies() }.value
    }
    await a.live.syncNow()
    try await a.settle()
    server.beforePush = nil
    XCTAssertNotNil(server.row(LiveSyncRecords.workspace, work.id.uuidString))
    XCTAssertEqual(a.cookieStore.value("session"), "b-new", "A takes the newer set")
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "b-new", "B's sign-in stays")
    XCTAssertEqual(a.cookieStore.value("session"), "b-new")
  }

  func testASitesCookiesWinAsAWholeSet() async throws {
    try await a.start()
    try await b.start()
    a.cookieStore.set("session", "a-account", domain: ".shop.example")
    a.cookieStore.set("csrf", "a-token", domain: "www.shop.example")
    a.cookieStore.set("pref", "dark", domain: ".news.example")
    await a.live.checkCookies()
    try await a.round()
    let record = try XCTUnwrap(server.row(LiveSyncRecords.cookies, "personal/shop.example"), "one record per site, subdomains included")
    XCTAssertEqual(record.fields.keys.sorted(), ["cookies"], "the whole set in one field")
    // B signs in to the shop with another account, later: its set replaces A's on both Macs, never a mix.
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session"), "a-account")
    b.clock += 20
    b.cookieStore.set("session", "b-account", domain: ".shop.example")
    b.cookieStore.cookies[.shared]?[CookieRecord(domain: "www.shop.example", name: "csrf", path: "/", value: "").key] = nil
    await b.live.checkCookies()
    try await b.round()
    try await a.round()
    XCTAssertEqual(a.cookieStore.value("session"), "b-account")
    XCTAssertNil(a.cookieStore.value("csrf"), "A's other cookie of that site went with the set")
    XCTAssertEqual(a.cookieStore.value("pref"), "dark", "another site's set is its own")

    // B signs out of the shop: an empty set, and the site's cookies go on A.
    b.clock += 20
    b.cookieStore.cookies[.shared] = b.cookieStore.cookies[.shared]?.filter { !$0.value.domain.hasSuffix("shop.example") }
    await b.live.checkCookies()
    try await b.round()
    try await a.round()
    XCTAssertNil(a.cookieStore.value("session"))
    XCTAssertEqual(a.cookieStore.value("pref"), "dark")
  }

  /// A sign-in cookie the site replaces every few minutes: this Mac's own set coming back from the server is older than
  /// what the engine has once the site replaced it again, and putting it back would hand the site a cookie it already
  /// replaced, which signs the person out. Here a push is taken in but its answer is lost; the retry is refused as
  /// stale, and the server's set is the one that push carried. Meanwhile one site replaces its cookie and another signs
  /// out (deletes its own): both stay as the engine has them, and go up with the next check.
  func testThisMacsOwnSetNeverGoesBackOverCookiesTheSiteChangedSince() async throws {
    try await a.start()
    func sent(_ site: String, _ name: String) -> String? {
      let set = server.row(LiveSyncRecords.cookies, "personal/" + site)?.fields[LiveCookies.field] as? [[String: Any]]
      return set?.first { $0["name"] as? String == name }?["value"] as? String
    }
    a.cookieStore.set("ts", "v1", domain: ".mail.example")
    a.cookieStore.set("sess", "n1", domain: ".news.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "ts"), "v1")

    a.clock += 300
    a.cookieStore.set("ts", "v2", domain: ".mail.example")
    a.cookieStore.set("sess", "n2", domain: ".news.example")
    await a.live.checkCookies()
    server.losesNextPushAnswer = true
    try await a.round()
    XCTAssertEqual(sent("mail.example", "ts"), "v2", "the server took it; the answer never came")
    XCTAssertEqual(sent("news.example", "sess"), "n2")

    // Before the push is retried, one site replaces its cookie and the other signs out.
    a.cookieStore.set("ts", "v3", domain: ".mail.example")
    a.cookieStore.cookies[.shared]?[CookieRecord(domain: ".news.example", name: "sess", path: "/", value: "").key] = nil
    a.clock += 60
    try await a.round()
    XCTAssertEqual(a.cookieStore.value("ts"), "v3", "the engine's newer cookie stays")
    XCTAssertNil(a.cookieStore.value("sess"), "and the signed-out site stays signed out")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(sent("mail.example", "ts"), "v3", "this Mac's sets go up with the next check")
    XCTAssertNil(sent("news.example", "sess"))
    XCTAssertEqual(a.cookieStore.value("ts"), "v3")
  }

  /// Signed in again on the same Mac after Remove from this Mac: new data, with no sync state and no cookies, under the
  /// same device id (it's the Mac's). The account's sets the first sync brings are marked this Mac's, and they're
  /// written all the same: the sign-ins come back.
  func testAFreshJoinOnTheSameMacGetsTheAccountsCookiesBack() async throws {
    try await a.start()
    a.cookieStore.set("ts", "t1", domain: ".mail.example")
    await a.live.checkCookies()
    try await a.round()
    XCTAssertEqual(server.row(LiveSyncRecords.cookies, "personal/mail.example")?.device, "mac-a")

    let again = await LiveMac("mac-a", server: server, clock: a.clock + 60)
    try await again.start()
    await again.live.checkCookies()
    try await again.round()
    XCTAssertEqual(again.cookieStore.value("ts"), "t1", "the account's cookies come back")
  }

  func testCookieSyncStaysPausedWhileWorkspacesSyncAcrossARelaunch() async throws {
    let ws = Fixture.workspace("Reading", in: a.library)
    try await a.start()
    a.cookieStore.set("theme", "dark", domain: ".news.example")
    await a.live.checkCookies()
    await a.session.waitForWrites()
    a.sync.setAutoSync([.session], showNotification: false)
    ws.title = "Reading this week"
    try await a.round(after: 120)
    XCTAssertEqual(server.row(LiveSyncRecords.workspace, ws.id.uuidString)?.fields["title"] as? String, "Reading this week")
    XCTAssertNil(server.row(LiveSyncRecords.cookies, "personal/news.example"))

    try await a.relaunch(autoSync: [.session])
    try await a.round(after: 120)
    XCTAssertNil(server.row(LiveSyncRecords.cookies, "personal/news.example"))

    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await a.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.cookies, "personal/news.example"), "queued changes resume once Cookies is back on")

    // A deliberate clear made while only Cookies is off keeps its in-memory intention until checks resume. Test both
    // sides of the server's incidental-wipe threshold: the person's clear is marked regardless of the site count.
    for count in [1, 5] {
      let sites = (0..<count).map { "paused-clear-\(count)-\($0).example" }
      for site in sites { a.cookieStore.set(site, "dark", domain: "." + site) }
      await a.live.checkCookies()
      try await a.round()
      let before = server.cookieSetsPushed.count
      a.sync.setAutoSync([.session], showNotification: false)
      let cleared = Set(sites)
      a.cookieStore.cookies[.shared] = a.cookieStore.cookies[.shared]?.filter {
        !WebsiteDataCatalog.cookie(domain: $0.value.domain, isIn: cleared)
      }
      a.live.websiteDataCleared(profile: a.library.personalProfile, sites: sites)
      await a.live.checkCookies()
      try await a.round(after: 120)
      XCTAssertEqual(server.cookieSetsPushed.count, before, "no clear is sent with Cookies off")
      XCTAssertTrue(sites.allSatisfy { a.live.state.pending[LiveCookies.key(profileKey: "personal", site: $0).string] == nil })

      a.sync.setAutoSync([.session, .cookies], showNotification: false)
      await a.live.checkCookies()
      for site in sites {
        let key = LiveCookies.key(profileKey: "personal", site: site)
        XCTAssertEqual(a.live.state.pending[key.string]?.cleared, true, "the deferred clear keeps the person's intent")
      }
      try await a.round()
      let sent = server.cookieSetsPushed.dropFirst(before).filter { sites.map { "personal/" + $0 }.contains($0.id) }
      XCTAssertEqual(sent.map(\.cleared), Array(repeating: true, count: count))
      for site in sites {
        XCTAssertEqual((server.row(LiveSyncRecords.cookies, "personal/" + site)?.fields[LiveCookies.field] as? [Any])?.count, 0)
        XCTAssertNil(a.cookieStore.value(site), "the intentional clear is not restored as an incidental wipe")
      }
    }
  }

  func testCookieReadFinishingAfterDisablingCookiesDoesNotQueueChanges() async throws {
    try await a.start()
    let cookieStore = HeldCookieStore(a.cookieStore)
    a.live.cookies = LiveCookies(store: cookieStore)
    let reading = expectation(description: "cookie read started")
    cookieStore.onHold = { reading.fulfill() }
    cookieStore.holding = true
    let check = Task { await a.live.checkCookies() }
    await fulfillment(of: [reading], timeout: 5)
    a.cookieStore.set("theme", "dark", domain: ".news.example")
    a.sync.setAutoSync([.session], showNotification: false)
    cookieStore.release()
    await check.value
    let key = LiveCookies.key(profileKey: "personal", site: "news.example")
    XCTAssertNil(a.live.state.pending[key.string])
  }

  func testSyncedWorkspaceProfileMovesTheOpenPageBeforeCookieIO() async throws {
    let room = Fixture.workspace("Reading", in: a.library)
    let page = Fixture.tab("https://news.example/", title: "Reading", in: room)
    try await a.start()
    try await b.start()
    let workspace = try XCTUnwrap(b.library.workspace(withID: room.id))
    let openPage = try XCTUnwrap(workspace.tabs.first { $0.id == page.id })
    let actions = BrowserActions(library: b.library, preferences: b.preferences, effects: RecordingEffects())
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: b.library, actions: actions,
                             preferences: b.preferences, history: nil)
    let original = try XCTUnwrap(runtime.ensureBrowser(for: openPage))
    XCTAssertEqual(original.profile, .shared)
    runtime.setVisibleTabs([openPage])
    b.live.didChangeWorkspaceProfiles = { changed in
      if changed.contains(workspace.id) { runtime.workspaceProfileDidChange(workspace) }
    }
    let cookieStore = HeldCookieStore(b.cookieStore)
    b.live.cookies = LiveCookies(store: cookieStore)

    let profile = BrowserProfile(name: "Reading profile", color: .green)
    a.library.addProfile(profile)
    room.profileID = profile.id
    a.cookieStore.set("theme", "dark", domain: ".news.example")
    await a.live.checkCookies()
    try await a.round()

    let reading = expectation(description: "cookie apply started")
    cookieStore.onHold = { reading.fulfill() }
    cookieStore.holding = true
    let sync = Task { await b.live.syncNow() }
    await fulfillment(of: [reading], timeout: 5)
    XCTAssertEqual(workspace.profileID, profile.id)
    XCTAssertEqual(runtime.browser(for: openPage)?.profile, profile.engineProfile)
    cookieStore.release()
    await sync.value
  }

  /// A new Mac's first download, cut off half-way, picks up where it stopped after a relaunch, and nothing of this Mac's
  /// goes up before it's done.
  func testAJoinCutOffHalfWayResumes() async throws {
    server.pullPageLimit = 20
    let work = Fixture.workspace("Work", in: a.library)
    for i in 0..<60 { Fixture.tab("https://example.com/\(i)", title: "\(i)", in: work) }
    try await a.start()
    XCTAssertEqual(server.rows(LiveSyncRecords.page).count, 60)
    let mine = Fixture.workspace("Only on B", in: b.library)
    server.pullsBeforeFailing = 2
    b.live.refresh()
    try await b.settle()
    XCTAssertTrue(b.live.state.joining, "stopped half-way")
    XCTAssertGreaterThan(b.live.state.cursor, 0)
    XCTAssertNil(server.row(LiveSyncRecords.workspace, mine.id.uuidString), "nothing went up meanwhile")
    let cursor = b.live.state.cursor
    try await b.relaunch()
    XCTAssertTrue(b.live.state.joining, "still joining after the relaunch")
    XCTAssertGreaterThanOrEqual(b.live.state.cursor, cursor, "from where it stopped")
    server.pullsBeforeFailing = nil
    try await b.round()
    XCTAssertFalse(b.live.state.joining)
    XCTAssertEqual(b.library.workspace(withID: work.id)?.tabs.count, 60)
    XCTAssertNotNil(server.row(LiveSyncRecords.workspace, mine.id.uuidString), "then what only B had went up")
  }

  /// Years of history go up in pushes of 500 (or `maxChangesPerPush` in tests), one sync after the other.
  func testALongHistoryGoesUpInBatches() async throws {
    a.live.maxChangesPerPush = 50
    server.maxChangesPerPush = 50
    let start = a.clock - 3 * 365 * 86_400
    for i in 0..<160 {
      _ = try await a.history.recordVisit(.init(url: URL(string: "https://example.com/\(i % 50)")!, title: "\(i)",
                                                visitTime: Date(timeIntervalSince1970: start + Double(i) * 3600)))
    }
    let pushes = server.pushes
    try await a.start()
    XCTAssertEqual(server.rows(LiveSyncRecords.visit).count, 160)
    XCTAssertGreaterThanOrEqual(server.pushes - pushes, 4, "batched by push cap")
    try await b.start()
    let visits = try await b.history.visitCount()
    XCTAssertEqual(visits, 160, "all of it on the other Mac")
  }

  func testAMacWhoseCursorIsOlderThanAPrunedDeleteDownloadsEverythingAgain() async throws {
    let (work, _, _) = try await furnish(a)
    try await a.start()
    try await b.start()
    let page = try XCTUnwrap(a.page("Other"))
    server.offline = true
    try await b.round()
    server.offline = false
    work.removeFromTabs(page)
    try await a.round()
    server.pruneTombstones()
    Fixture.tab("https://example.com/new", title: "New", in: work)
    try await a.round()
    try await b.round()
    XCTAssertNil(b.page("Other"), "the delete it never saw")
    XCTAssertNotNil(b.page("New"))
    XCTAssertEqual(Set(b.workspace("Work")?.tabs.compactMap(\.title) ?? []), ["Root", "Child", "New"])
  }
  /// `LiveSyncService` buffers touched history item IDs across `take()` passes, flips to a full reload above
  /// `maxIncrementalHistoryItems`, and discards buffered IDs when local history is cleared.
  func testSyncedHistoryBufferMergesThresholdAndClear() {
    // 1. Multiple takes merge per item keeping the highest inserted visit ID.
    a.live.noteSyncedHistory(insertedCount: 2, itemMaxVisitIDs: [1: 10, 2: 20], cleared: false)
    a.live.noteSyncedHistory(insertedCount: 1, itemMaxVisitIDs: [1: 25, 3: 30], cleared: false)
    var summary = LiveSyncApplySummary()
    a.live.drainSyncedHistory(into: &summary)
    XCTAssertFalse(summary.historyNeedsReload)
    XCTAssertTrue(summary.historyChanged)
    XCTAssertEqual(summary.historySyncedItemIDs, [1: 25, 2: 20, 3: 30])

    // Draining resets the buffer.
    var empty = LiveSyncApplySummary()
    a.live.drainSyncedHistory(into: &empty)
    XCTAssertFalse(empty.historyChanged)
    XCTAssertTrue(empty.historySyncedItemIDs.isEmpty)

    // 2. Exceeding `maxIncrementalHistoryItems` flips to a full reload and clears buffered IDs.
    var overflow: [Int64: Int64] = [:]
    for i in 1...Int64(LiveSyncService.maxIncrementalHistoryItems + 1) { overflow[i] = i }
    a.live.noteSyncedHistory(insertedCount: overflow.count, itemMaxVisitIDs: overflow, cleared: false)
    var reloadSummary = LiveSyncApplySummary()
    a.live.drainSyncedHistory(into: &reloadSummary)
    XCTAssertTrue(reloadSummary.historyNeedsReload)
    XCTAssertFalse(reloadSummary.historyCleared, "only pages added: Lazy Search keeps what it indexed")
    XCTAssertTrue(reloadSummary.historyChanged)
    XCTAssertTrue(reloadSummary.historySyncedItemIDs.isEmpty)

    // 3. A local clear discards buffered synced IDs so cleared pages trigger reload rather than incremental apply.
    a.live.noteSyncedHistory(insertedCount: 1, itemMaxVisitIDs: [7: 70], cleared: false)
    a.live.historyCleared(since: nil)
    var clearedSummary = LiveSyncApplySummary()
    a.live.drainSyncedHistory(into: &clearedSummary)
    XCTAssertTrue(clearedSummary.historyNeedsReload)
    XCTAssertTrue(clearedSummary.historyCleared, "pages went: what Lazy Search indexed isn't read again")
    XCTAssertTrue(clearedSummary.historySyncedItemIDs.isEmpty)

    // 4. Too many items, then a clear before the apply: the reload removes pages.
    a.live.noteSyncedHistory(insertedCount: overflow.count, itemMaxVisitIDs: overflow, cleared: false)
    a.live.noteSyncedHistory(insertedCount: 0, itemMaxVisitIDs: [:], cleared: true)
    var both = LiveSyncApplySummary()
    a.live.drainSyncedHistory(into: &both)
    XCTAssertTrue(both.historyNeedsReload)
    XCTAssertTrue(both.historyCleared)
  }

  /// `LiveLedgerJSON` round-trips every `liveRecord` column type (strings with control chars/escapes/Unicode, floats,
  /// integers, nested arrays/objects, optional pending flags) identically through `JSONDecoder`.
  func testLedgerJSONRoundTripsEveryRecordColumn() throws {
    var writer = LiveLedgerJSON()
    let decoder = JSONDecoder()
    let fields: LiveFields = [
      "null": .null,
      "boolT": .bool(true),
      "boolF": .bool(false),
      "int": .number(42),
      "zero": .number(0),
      "float": .number(3.14159),
      "str": .string("quote\"slash\\nl\ncr\rtab\tctrl\u{0007}emoji🦊"),
      "arr": .array([.null, .number(-1), .string("a")]),
      "obj": .object(["b": .bool(false), "a": .string("x")]),
    ]
    let base = LiveSyncState.Base(fields: fields, times: ["int": 1000, "float": 1000.5], deletedAt: 2000, device: "mac-\"a\"")
    let baseJSON = try XCTUnwrap(writer.encode(base))
    XCTAssertEqual(try decoder.decode(LiveSyncState.Base.self, from: Data(baseJSON.utf8)), base)

    var pending = LiveSyncState.Pending()
    pending.create = true
    pending.delete = 3000
    pending.deleteSent = true
    pending.base = 1234.5
    pending.cleared = true
    pending.resealing = ["str", "obj"]
    pending.restore = true
    pending.fields["str"] = .init(value: .string("edited"), time: 4000, sent: true)
    let pendingJSON = try XCTUnwrap(writer.encode(pending))
    XCTAssertEqual(try decoder.decode(LiveSyncState.Pending.self, from: Data(pendingJSON.utf8)), pending)

    let fieldsJSON = try XCTUnwrap(writer.encode(fields))
    XCTAssertEqual(try decoder.decode(LiveFields.self, from: Data(fieldsJSON.utf8)), fields)
  }

  /// `LiveValue` decodes every JSON kind accurately under its String -> Double -> Bool order, and
  /// `DewAPIClient.encodePushBody` matches `JSONEncoder` across every field type.
  func testWireLiveValueDecodeAndPushEncodeMatchCodable() throws {
    let rawValues = """
    {
      "null": null,
      "boolT": true,
      "boolF": false,
      "zero": 0,
      "one": 1,
      "float": 3.5,
      "str": "quote\\"slash\\\\nl\\nemoji🦊",
      "arr": [null, true, false, 0, 1, "x"],
      "obj": {"nested": false, "n": 2}
    }
    """
    let decoded = try JSONDecoder().decode(LiveFields.self, from: Data(rawValues.utf8))
    XCTAssertEqual(decoded["null"], .null)
    XCTAssertEqual(decoded["boolT"], .bool(true))
    XCTAssertEqual(decoded["boolF"], .bool(false))
    XCTAssertEqual(decoded["zero"], .number(0))
    XCTAssertEqual(decoded["one"], .number(1))
    XCTAssertEqual(decoded["float"], .number(3.5))
    XCTAssertEqual(decoded["str"], .string("quote\"slash\\nl\nemoji🦊"))
    XCTAssertEqual(decoded["arr"], .array([.null, .bool(true), .bool(false), .number(0), .number(1), .string("x")]))
    XCTAssertEqual(decoded["obj"], .object(["nested": .bool(false), "n": .number(2)]))

    let changes = [
      LiveChange(collection: "bookmark", id: "b1",
                 set: ["title": [.string("a\"b\\c\nd"), .number(1000)], "flag": [.bool(true), .number(1001)],
                       "meta": [.object(["k": .array([.null, .number(0), .number(2.5)])]), .number(1002)]],
                 create: true, base: 500.5, cleared: false),
      LiveChange(collection: "page", id: "p1", delete: 2000),
    ]
    let encoded = try XCTUnwrap(DewAPIClient.encodePushBody(deviceID: "dev-1", epoch: 3, after: 10, changes: changes,
                                                            format: 2, build: 99, keyID: "k-1"))
    let jsonObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    XCTAssertEqual(jsonObj["deviceId"] as? String, "dev-1")
    XCTAssertEqual(jsonObj["epoch"] as? Int, 3)
    XCTAssertEqual(jsonObj["after"] as? Int, 10)
    XCTAssertEqual(jsonObj["format"] as? Int, 2)
    XCTAssertEqual(jsonObj["build"] as? Int, 99)
    XCTAssertEqual(jsonObj["keyId"] as? String, "k-1")
    let outChanges = try XCTUnwrap(jsonObj["changes"] as? [[String: Any]])
    XCTAssertEqual(outChanges.count, 2)
    XCTAssertEqual(outChanges[0]["create"] as? Bool, true)
    XCTAssertEqual(outChanges[0]["base"] as? Double, 500.5)
    XCTAssertEqual(outChanges[0]["cleared"] as? Bool, false)
    XCTAssertEqual(outChanges[1]["delete"] as? Double, 2000)

    // Non-finite numbers return nil so pushRecords falls back to JSONEncoder's error path.
    XCTAssertNil(DewAPIClient.encodePushBody(deviceID: "d", epoch: nil, after: 0,
                                             changes: [LiveChange(collection: "page", id: "p", delete: .nan)],
                                             format: 2, build: nil, keyID: nil))
  }

  /// Toggling live sync off and back on repeatedly in one main-actor turn cancels the in-flight activation's DB read;
  /// that canceled activation must never fall back to a fresh ledger, wipe saved `liveRecord` rows, or mark synced
  /// history unsynced.
  func testRapidSyncToggleDoesNotWipeLedgerOrMarkHistoryUnsynced() async throws {
    _ = try await furnish(a)
    try await a.start()
    try await a.round()
    let recent = Date(timeIntervalSince1970: a.clock - 86_400)
    let visitsBefore = try await a.history.unsyncedVisits(since: recent, limit: 100)
    XCTAssertEqual(visitsBefore.count, 0, "history already synced before toggles")
    await a.session.waitForWrites()
    let rowsBefore = try await a.database.writer.read { try LiveRecordRow.fetchCount($0) }
    XCTAssertGreaterThan(rowsBefore, 0, "ledger rows persisted before toggles")

    // Toggle off -> on -> off -> on in one main-actor turn so the first activation's DB load is canceled mid-flight.
    a.sync.setAutoSync([], showNotification: false)
    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    a.sync.setAutoSync([], showNotification: false)
    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await a.settle()
    await a.session.waitForWrites()

    let visitsAfter = try await a.history.unsyncedVisits(since: recent, limit: 100)
    XCTAssertEqual(visitsAfter.count, 0, "history not marked unsynced")
    let rowsAfter = try await a.database.writer.read { try LiveRecordRow.fetchCount($0) }
    XCTAssertGreaterThanOrEqual(rowsAfter, rowsBefore, "persisted ledger rows not wiped")
    XCTAssertFalse(a.live.state.base.isEmpty, "in-memory ledger state loaded cleanly")
  }

  /// Guards hand-written SQL upserts (`ChangeBatch`, `LiveStateWrites`) and custom JSON codecs (`LiveLedgerJSON`,
  /// `LivePushJSON`) against silent schema or struct field drift.
  func testHandWrittenUpsertsAndCustomJSONCodecsMatchSchemasAndStructs() async throws {
    func storedPropertyNames(_ value: Any) -> Set<String> {
      Set(Mirror(reflecting: value).children.compactMap(\.label))
    }

    let db = try AppDatabase.inMemory()
    let (tabCols, bookmarkCols, liveRecordCols) = try await db.writer.read { db in
      (try db.columns(in: "tab").map(\.name),
       try db.columns(in: "bookmark").map(\.name),
       try db.columns(in: "liveRecord").map(\.name))
    }
    XCTAssertEqual(Set(tabCols), Set(ChangeBatch.tabUpsertColumns), "tab upsert SQL covers every schema column")
    XCTAssertEqual(tabCols.count, ChangeBatch.tabUpsertColumns.count)
    XCTAssertEqual(Set(bookmarkCols), Set(ChangeBatch.bookmarkUpsertColumns), "bookmark upsert SQL covers every schema column")
    XCTAssertEqual(bookmarkCols.count, ChangeBatch.bookmarkUpsertColumns.count)
    XCTAssertEqual(Set(liveRecordCols), Set(LiveStateWrites.liveRecordUpsertColumns), "liveRecord upsert SQL covers every schema column")
    XCTAssertEqual(liveRecordCols.count, LiveStateWrites.liveRecordUpsertColumns.count)

    let sampleTab = TabRecord(id: "t", workspaceId: "w", sortKey: 0, parentId: nil, url: nil, title: nil,
                              overriddenTitle: nil, faviconURL: nil, displayInSideView: false, pinned: false,
                              pinnedURL: nil, collapseChildren: false, lastAccessed: nil, createdAt: Date())
    XCTAssertEqual(storedPropertyNames(sampleTab), Set(ChangeBatch.tabUpsertColumns), "TabRecord matches tab upsert")
    let sampleBookmark = BookmarkRecord(id: "b", parentId: nil, sortKey: 0, kind: "page", title: "T", url: nil,
                                        icon: nil, addedAt: Date(), source: nil)
    XCTAssertEqual(storedPropertyNames(sampleBookmark), Set(ChangeBatch.bookmarkUpsertColumns), "BookmarkRecord matches bookmark upsert")
    let sampleLiveRow = LiveRecordRow(key: "k", base: nil, pending: nil, held: nil, unapplied: false, shown: nil)
    XCTAssertEqual(storedPropertyNames(sampleLiveRow), Set(LiveStateWrites.liveRecordUpsertColumns), "LiveRecordRow matches liveRecord upsert")

    // Custom JSON codecs: fail loudly if a new stored property is added to any hand-encoded/decoded struct.
    XCTAssertEqual(storedPropertyNames(LiveSyncState.Base(fields: [:], times: [:], deletedAt: nil, device: "d")),
                   ["fields", "times", "deletedAt", "device"], "LiveLedgerJSON.encode(Base)")
    XCTAssertEqual(storedPropertyNames(LiveSyncState.Pending()),
                   ["fields", "create", "delete", "deleteSent", "base", "cleared", "resealing", "restore"],
                   "LiveLedgerJSON.encode(Pending)")
    XCTAssertEqual(storedPropertyNames(LiveSyncState.PendingField(value: .null, time: 0, sent: nil)),
                   ["value", "time", "sent"], "LiveLedgerJSON.encode(PendingField)")
    XCTAssertEqual(storedPropertyNames(LiveChange(collection: "page", id: "1")),
                   ["collection", "id", "set", "create", "delete", "base", "cleared"], "LivePushJSON.encode(LiveChange)")
  }
}

/// A cookie store whose next read waits until `release()` (as an engine call can outlast its task's cancel).
@MainActor
private final class HeldCookieStore: LiveCookieStore {
  let inner: FakeCookieStore
  var holding = false
  var onHold: (() -> Void)?
  private(set) var isHeld = false
  private(set) var imports = 0
  private var gate: CheckedContinuation<Void, Never>?
  init(_ inner: FakeCookieStore) { self.inner = inner }

  func allCookies(profile: ProfileKind) async -> [CookieRecord] {
    if holding {
      holding = false
      isHeld = true
      await withCheckedContinuation { continuation in
        gate = continuation
        onHold?()
      }
      isHeld = false
    }
    return await inner.allCookies(profile: profile)
  }

  func importCookies(_ cookies: [CookieRecord], profile: ProfileKind) async -> Int {
    imports += 1
    return await inner.importCookies(cookies, profile: profile)
  }

  func flushCookies(profile: ProfileKind) async -> CookieFlushResult { .onDisk }
  func release() { gate?.resume(); gate = nil }
}
