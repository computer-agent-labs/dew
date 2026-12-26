import XCTest
@testable import DewCore

/// The keyboard and search settings as live sync records (`LiveCommandSettings.swift`).
@MainActor
final class LiveCommandSettingsRecordsTests: XCTestCase {
  func testTheRecordHoldsWhatGoesWithTheAccountAndNotThisMacsOwn() {
    var s = CommandSettings()
    s.shortcutMappingMode = .classic
    s.enableSingleKeyShortcuts = false
    s.shortcutPreference = .preferWebsite
    s.overrideModifier = .control
    s.blockAccidentalQuitProtection = true
    s.preferredSearchEngine = .custom("https://search.example/?q=%s")
    s.allowBlurBehindModals = true
    s.searchFromAnyApp = false
    s.expertMode = true
    s.shortcutsDisabledToastDay = "2026-11-10"
    let without = LiveSyncRecords.commandSettingsRecord(s)
    s.pageKeptShortcutToastDay = "2026-11-10"
    s.pageKeptShortcutToastKeys = ["a1b2c3"]
    let record = LiveSyncRecords.commandSettingsRecord(s)
    XCTAssertEqual(record, without, "\"<Site> is using ⌘K\"'s memory is this Mac's")
    XCTAssertEqual(record, [
      "style": .string("traditional"), "singleKeys": .bool(false), "focusToggle": .bool(true),
      "clash": .object(["choice": .string("website"), "byHand": .bool(false)]), "searchFromAnyApp": .bool(false), "blur": .bool(true),
      "quitProtection": .bool(false), "searchEngine": .string("https://search.example/?q=%s"), "expertMode": .bool(true),
    ])
    // Field names the server takes (letters and digits), at most 40 of them.
    XCTAssertTrue(record.keys.allSatisfy { $0.range(of: "^[a-zA-Z][a-zA-Z0-9]{0,39}$", options: .regularExpression) != nil })
  }

  func testRemapsReadBackAsTheyWere() {
    let shortcuts = [Shortcut("k", [.command, .shift]), Shortcut(.space, .option), Shortcut(.leftArrow, [.control, .command]),
                     Shortcut("/"), Shortcut(.escape), Shortcut("1", .command)]
    let record = LiveSyncRecords.remapRecord(shortcuts)
    XCTAssertEqual(LiveSyncRecords.remapShortcuts(record), shortcuts)
    XCTAssertEqual(LiveSyncRecords.remapShortcuts(LiveSyncRecords.remapRecord([])), [], "every shortcut removed")
    XCTAssertNil(LiveSyncRecords.remapShortcuts(["keys": .array([.array([.string("command"), .string("notAKey!")])])]))
    // Keys that read as saved carry their copy, which a build without it reads past.
    let saved = LiveSyncRecords.remapRecord(shortcuts, saved: true)
    XCTAssertEqual(saved["saved"], record["keys"])
    XCTAssertEqual(LiveSyncRecords.remapShortcuts(saved), shortcuts)
    XCTAssertTrue(LiveSyncRecords.remapReadsAsSaved(saved))
    XCTAssertFalse(LiveSyncRecords.remapReadsAsSaved(record))
    XCTAssertFalse(LiveSyncRecords.remapReadsAsSaved(["keys": record["keys"]!, "saved": LiveSyncRecords.remapRecord([])["keys"]!]),
                   "keys changed since by a build that sends only them")
  }

  /// A newer Dew's keys in the clash object stay in this build's record; an older Dew's `byHand` mark doesn't.
  func testTheClashObjectKeepsKeysANewerBuildAdded() {
    let mine: LiveFields = ["clash": .object(["choice": .string("dew"), "byHand": .bool(false)]), "blur": .bool(true)]
    let theirs: LiveFields = ["clash": .object(["choice": .string("website"), "byHand": .bool(true), "later": .number(1)])]
    XCTAssertEqual(LiveSyncRecords.keepingUnknown(mine, base: theirs),
                   ["clash": .object(["choice": .string("dew"), "byHand": .bool(false), "later": .number(1)]), "blur": .bool(true)])
    XCTAssertEqual(LiveSyncRecords.keepingUnknown(mine, base: nil), mine)
  }

  /// An older Dew marks a clash option picked by hand (`byHand`) and keeps it across a style switch. Here the mark is
  /// read past: the choice is taken, the next switch replaces it with the style's default, and this Mac's record says
  /// not by hand, so the older Macs move it with the style too.
  func testAnOlderDewsHandPickedMarkIsReadPast() {
    let store = ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence()),
                              remappableOrder: CommandRegistry.standard.remappableOrder)
    let applier = LiveSyncApplier(sources: LiveSyncSources(library: BrowserLibrary(), shortcuts: store))
    let all = LiveRecordKey(LiveSyncRecords.commandSettings, "all")
    let (result, _) = applier.apply(LiveApplyPlan(upserts: [all: ["clash": .object(["choice": .string("dew"), "byHand": .bool(true)])]]))
    XCTAssertNil(result.declined[all])
    var settings = store.settings.settings
    XCTAssertEqual(settings.shortcutPreference, .preferDew)
    XCTAssertEqual(LiveSyncRecords.commandSettingsRecord(settings)["clash"], .object(["choice": .string("dew"), "byHand": .bool(false)]))
    settings.switchMappingMode(to: .classic)
    XCTAssertEqual(settings.shortcutPreference, .preferWebsite)
  }

  /// An edit made after the first push reached the server, before its row came back, stays the newer one: the first
  /// sync's date never goes before what this Mac already sent.
  func testAnEditDuringTheFirstPushStays() {
    var state = LiveSyncState()
    let key = LiveSyncRecords.commandSettingsKey
    let t0 = 1_800_000_000_000.0
    LiveSyncEngine.diff([key: ["searchEngine": .string("bing")]], state: &state, now: t0)
    let sent = try! XCTUnwrap(state.pending[key.string]?.fields["searchEngine"]?.time)
    LiveSyncEngine.diff([key: ["searchEngine": .string("ecosia")]], state: &state, now: t0 + 2000)
    XCTAssertGreaterThan(try! XCTUnwrap(state.pending[key.string]?.fields["searchEngine"]?.time), sent)
    let echo = LiveRow(collection: key.collection, id: key.id, seq: 1, device: "mac-a", fields: ["searchEngine": .string("bing")],
                       times: ["searchEngine": sent])
    let plan = LiveSyncEngine.receive([echo], state: &state)
    XCTAssertNil(plan.upserts[key]?["searchEngine"], "the push's own echo doesn't put the old engine back")
    XCTAssertEqual(state.pending[key.string]?.fields["searchEngine"]?.value, .string("ecosia"))
  }

  /// Before this Mac's keyboard met the account's, its remaps wait; the settings go up as a first sync's.
  func testRemapsWaitUntilTheKeyboardMetTheAccount() {
    var state = LiveSyncState()
    let remap = LiveRecordKey(LiveSyncRecords.remap, "createWorkspace")
    let now = 1_800_000_000_000.0
    LiveSyncEngine.diff([LiveSyncRecords.commandSettingsKey: ["blur": .bool(true)], remap: ["keys": .array([])]], state: &state, now: now)
    XCTAssertNil(state.pending[remap.string])
    XCTAssertEqual(state.pending[LiveSyncRecords.commandSettingsKey.string]?.fields["blur"]?.time, LiveSyncRecords.firstTime(now: now))
    state.commandsJoined = true
    LiveSyncEngine.diff([remap: ["keys": .array([])]], state: &state, now: now)
    XCTAssertEqual(state.pending[remap.string]?.fields["keys"]?.time, now)
    // A Site Search keyword never waits, and goes up as an edit of now before its keywords met the account's too (this
    // Mac's stay then).
    state.commandsJoined = false
    let keyword = LiveRecordKey(LiveSyncRecords.siteSearch, "gh")
    LiveSyncEngine.diff([keyword: LiveSyncRecords.siteSearchRecord("https://github.com/search?q=%s")], state: &state, now: now)
    XCTAssertEqual(state.pending[keyword.string]?.fields["address"]?.time, now)
    state.siteSearchJoined = true
    let hn = LiveRecordKey(LiveSyncRecords.siteSearch, "hn")
    LiveSyncEngine.diff([hn: LiveSyncRecords.siteSearchRecord("https://hn.algolia.com/?q=%s")], state: &state, now: now)
    XCTAssertEqual(state.pending[hn.string]?.fields["address"]?.time, now)
  }

  func testAnUntouchedProfileHasNoRecords() {
    let store = ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence()),
                              remappableOrder: CommandRegistry.standard.remappableOrder)
    let sources = LiveSyncSources(library: BrowserLibrary(), shortcuts: store)
    XCTAssertTrue(store.settings.settings.untouched)
    XCTAssertTrue(LiveSyncRecords.commandRecords(sources).isEmpty)
    // A tip shown is this Mac's: still untouched.
    store.settings.settings.shortcutsDisabledToastDay = "2026-11-10"
    store.settings.settings.pageKeptShortcutToastDay = "2026-11-10"
    store.settings.settings.pageKeptShortcutToastKeys = ["a1b2c3"]
    store.settings.settings.overrideModifier = .control
    store.setShortcuts([Shortcut("j", .command)], for: .createWorkspace)
    XCTAssertFalse(store.settings.settings.untouched)
    // The person's Site Search keywords, one that replaces a built-in included; Dew's own never go.
    store.settings.settings.setSiteSearch(keyword: "gh", address: "https://github.com/search?q=%s")
    store.settings.settings.setSiteSearch(keyword: "yt", address: "music.youtube.com/search?q=%s")
    // Dew's own turned off, each a record; a keyword that isn't a built-in one (kept, ignored) never goes.
    store.settings.settings.setBuiltInSiteSearch(keyword: "bing", on: false)
    store.settings.settings.siteSearchOff.insert("notbuiltin")
    let records = LiveSyncRecords.commandRecords(sources)
    XCTAssertEqual(Set(records.keys), [LiveRecordKey(LiveSyncRecords.commandSettings, "all"), LiveRecordKey(LiveSyncRecords.remap, "createWorkspace"),
                                       LiveRecordKey(LiveSyncRecords.siteSearch, "gh"), LiveRecordKey(LiveSyncRecords.siteSearch, "yt"),
                                       LiveRecordKey(LiveSyncRecords.siteSearchOff, "bing")])
    XCTAssertEqual(records[LiveRecordKey(LiveSyncRecords.siteSearchOff, "bing")], ["off": .bool(true)])
    XCTAssertEqual(records[LiveRecordKey(LiveSyncRecords.siteSearch, "yt")], ["address": .string("https://music.youtube.com/search?q=%s")])
    XCTAssertNil(records[LiveRecordKey(LiveSyncRecords.commandSettings, "all")]?["siteSearch"], "not in the settings' record")
  }

  /// A keyword record reads back as it went; one Settings wouldn't save (a newer Dew's, an id still opaque) doesn't.
  func testKeywordsReadBackAsTheyWere() {
    let address = "https://github.com/search?q=[searchTerms]"
    XCTAssertEqual(LiveSyncRecords.siteSearchAddress(keyword: "gh", LiveSyncRecords.siteSearchRecord(address)), address)
    for (keyword, fields) in [("gh", ["address": LiveValue.string("ftp://files.example/?q=%s")]), ("gh", ["address": .string("https://a.example/")]),
                              ("gh", [:]), ("s/AbCdEfGhIjKlMnOp", ["address": .string(address)]), ("GH", ["address": .string(address)]),
                              ("g", ["address": .string(address)])] as [(String, LiveFields)] {
      XCTAssertNil(LiveSyncRecords.siteSearchAddress(keyword: keyword, fields), "\(keyword) \(fields)")
    }
  }

  func testAFileFromBeforeTheMarkIsUntouchedOnlyWithANewProfilesSettings() throws {
    func decoded(_ json: String) throws -> CommandSettings { try JSONDecoder().decode(CommandSettings.self, from: Data(json.utf8)) }
    XCTAssertTrue(try decoded(#"{"shortcutsDisabledToastDay": "2026-11-01", "overrideModifier": "control"}"#).untouched)
    XCTAssertTrue(try decoded(#"{"pageKeptShortcutToastDay": "2026-11-01", "pageKeptShortcutToastKeys": ["a1b2c3"]}"#).untouched)
    XCTAssertFalse(try decoded(#"{"shortcutMappingMode": "traditional"}"#).untouched)
    XCTAssertFalse(try decoded(#"{"preferredSearchEngine": "bing"}"#).untouched)
    XCTAssertFalse(try decoded(#"{"untouched": false}"#).untouched)
    // A file saved while Dew had a research engine (Look it up): the rest of it as saved.
    let older = try decoded(#"{"preferredResearchEngine": "perplexity", "preferredSearchEngine": "bing", "expertMode": true, "untouched": false}"#)
    XCTAssertEqual(older.preferredSearchEngine, .bing)
    XCTAssertTrue(older.expertMode)
    XCTAssertFalse(older.untouched)
    var saved = CommandSettings()
    saved.expertMode = true
    let round = try JSONDecoder().decode(CommandSettings.self, from: JSONEncoder().encode(saved))
    XCTAssertEqual(round, saved)
  }

  /// A dev copy's "Search from anywhere" (it starts off) is its own: its start isn't the person's
  /// change, and live sync neither sends it nor takes the account's (which would turn the copy's hot key back on, or turn
  /// it off on the account's other Macs). Someone's own app still syncs it.
  func testADevCopysSearchFromAnyAppStaysOutOfSync() {
    let all = LiveRecordKey(LiveSyncRecords.commandSettings, "all")
    for dev in [true, false] {
      let store = ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence()),
                                remappableOrder: CommandRegistry.standard.remappableOrder)
      let sources = LiveSyncSources(library: BrowserLibrary(), shortcuts: store)
      if dev {
        store.settings.startSearchFromAnyApp(on: false)
        XCTAssertFalse(store.settings.settings.searchFromAnyApp)
        XCTAssertTrue(store.settings.settings.untouched, "the start isn't the person's change")
        XCTAssertTrue(LiveSyncRecords.commandRecords(sources).isEmpty)
      }
      store.setShortcuts([Shortcut("j", .command)], for: .createWorkspace)
      XCTAssertEqual(LiveSyncRecords.commandRecords(sources)[all]?["searchFromAnyApp"], dev ? nil : .bool(true), "dev \(dev)")
      XCTAssertEqual(LiveSyncRecords.commandRecord(for: all, in: sources)?["searchFromAnyApp"], dev ? nil : .bool(true), "dev \(dev)")
      let applier = LiveSyncApplier(sources: sources)
      _ = applier.apply(LiveApplyPlan(upserts: [all: ["searchFromAnyApp": .bool(dev), "expertMode": .bool(true)]]))
      XCTAssertEqual(store.settings.settings.searchFromAnyApp, false, "dev \(dev): the account's value \(dev ? "isn't" : "is") taken")
      XCTAssertTrue(store.settings.settings.expertMode, "dev \(dev): the rest is")
    }
  }

  /// A value a newer Dew wrote that this build can't read stays this Mac's, held (not sent over the newer one). An older
  /// Dew's `researchEngine` (Look it up's, gone) is let go, not declined.
  func testAValueThisBuildCantReadIsDeclined() {
    let store = ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence()),
                              remappableOrder: CommandRegistry.standard.remappableOrder)
    let applier = LiveSyncApplier(sources: LiveSyncSources(library: BrowserLibrary(), shortcuts: store))
    let all = LiveRecordKey(LiveSyncRecords.commandSettings, "all")
    let remap = LiveRecordKey(LiveSyncRecords.remap, "createWorkspace")
    let plan = LiveApplyPlan(upserts: [
      all: ["clash": .object(["choice": .string("someday")]), "searchEngine": .string("kagi"), "researchEngine": .string("perplexity"),
            "style": .string("traditional")],
      remap: ["keys": .array([.array([.string("command"), .string("hyperKey")])])],
    ])
    let (result, _) = applier.apply(plan)
    XCTAssertEqual(result.declined[all], ["clash", "searchEngine"])
    XCTAssertEqual(result.failed, [remap], "an unreadable remap waits, unapplied")
    XCTAssertEqual(store.settings.settings.shortcutPreference, CommandSettings().shortcutPreference)
    XCTAssertEqual(store.settings.settings.preferredSearchEngine, .google)
    XCTAssertEqual(store.settings.settings.shortcutMappingMode, .classic, "what it reads is applied")
    XCTAssertEqual(store.mappingMode, .classic)
    XCTAssertNil(store.settings.settings.remappedCommands["createWorkspace"])
  }
}

/// Two Macs of one account and their keyboard settings.
@MainActor
final class LiveCommandSettingsTwoMacsTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!
  private let all = LiveRecordKey(LiveSyncRecords.commandSettings, "all")

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  /// Live sync notes a settings change a moment later (it watches the store), as with Preferences.
  private func noted() async throws { try await Task.sleep(for: .milliseconds(20)) }

  /// A's settings as the person might have them.
  private func customize(_ mac: LiveMac, style: ShortcutMappingMode = .classic, engine: SearchEngine = .duckDuckGo) {
    var s = mac.shortcuts.settings.settings
    s.shortcutMappingMode = style
    s.enableSingleKeyShortcuts = true
    s.shortcutPreference = .preferDew
    s.mergeEnterAndExitFocusMode = false
    s.searchFromAnyApp = false
    s.allowBlurBehindModals = true
    s.blockAccidentalQuitProtection = true
    s.preferredSearchEngine = engine
    s.expertMode = true
    mac.shortcuts.settings.settings = s
    mac.shortcuts.rebuild()
  }

  func testANewMacTakesTheAccountsSettingsAsTheyAreAndKeepsItsOwn() async throws {
    customize(a)
    a.shortcuts.settings.settings.overrideModifier = .control
    a.shortcuts.setShortcuts([Shortcut("j", [.command, .shift])], for: .createWorkspace)
    try await a.start()
    XCTAssertNotNil(server.row(LiveSyncRecords.commandSettings, "all"))
    XCTAssertNotNil(server.row(LiveSyncRecords.remap, "createWorkspace"))

    try await b.start()
    try await b.round()
    let mine = b.shortcuts.settings.settings
    XCTAssertTrue(mine.sameForAccount(as: a.shortcuts.settings.settings))
    // As they are: Classic with single keys on and "Always Dew", not what switching style here would pick.
    XCTAssertEqual(mine.shortcutMappingMode, .classic)
    XCTAssertTrue(mine.enableSingleKeyShortcuts)
    XCTAssertEqual(mine.shortcutPreference, .preferDew)
    XCTAssertEqual(mine.overrideModifier, .function, "the override key is this Mac's")
    XCTAssertFalse(mine.untouched)
    XCTAssertEqual(b.shortcuts.mappingMode, .classic)
    XCTAssertEqual(b.shortcuts.shortcuts(for: .createWorkspace), [Shortcut("j", [.command, .shift])], "the shortcuts were rebuilt")
    XCTAssertFalse(b.live.state.hasPending, "what came down isn't sent back")
  }

  func testAnEditGoesToTheOtherMacAndARevertedRemapGoes() async throws {
    customize(a)
    try await a.start()
    try await b.start()
    b.shortcuts.settings.settings.preferredSearchEngine = .custom("https://find.example/?q=%s")
    b.shortcuts.setShortcuts([Shortcut("y", .command)], for: .tidyWorkspace)
    try await noted()
    try await b.round()
    try await a.round()
    XCTAssertEqual(a.shortcuts.settings.settings.preferredSearchEngine, .custom("https://find.example/?q=%s"))
    XCTAssertEqual(a.shortcuts.shortcuts(for: .tidyWorkspace), [Shortcut("y", .command)])

    a.shortcuts.resetToDefault(.tidyWorkspace)
    try await noted()
    try await a.round()
    try await b.round()
    XCTAssertNil(b.shortcuts.settings.settings.remappedCommands[CommandID.tidyWorkspace.rawValue])
    XCTAssertNotNil(server.row(LiveSyncRecords.remap, CommandID.tidyWorkspace.rawValue)?.deletedAt)
  }

  /// A settings file that can't be read loads as the defaults: the shortcuts and keywords missing from them aren't
  /// removed on the account, and come back here. A change made before sync runs again stays, and goes up.
  func testAnUnreadableSettingsFileNeverRemovesTheAccountsShortcutsAndKeywords() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unread-commands-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("commands.json")
    a.commandsFile = JSONFileSettingsPersistence(url: file)
    try await a.relaunch(autoSync: [])
    customize(a)
    a.shortcuts.setShortcuts([Shortcut("y", .command)], for: .tidyWorkspace)
    add(a, "gh", "https://github.com/search?q=%s")
    turn(a, "yt", on: false)
    try await a.relaunch()
    try await a.round()
    try await b.start()
    try await b.round()
    XCTAssertEqual(keywords(b), ["gh": "https://github.com/search?q=%s"])

    // One more, made offline and not sent when the file breaks.
    server.offline = true
    add(a, "hn", "https://hn.algolia.com/?q=%s")
    try await noted()
    try await a.round()
    XCTAssertNil(server.row(LiveSyncRecords.siteSearch, "hn"))
    try Data("{not json".utf8).write(to: file)
    try await a.relaunch(autoSync: [])
    XCTAssertEqual(keywords(a), [:], "started over")
    a.shortcuts.settings.settings.preferredSearchEngine = .bing
    a.clock += 5
    server.offline = false
    try await a.relaunch()
    try await a.round()
    try await b.round()

    for mac in [a!, b!] {
      let settings = mac.shortcuts.settings.settings
      XCTAssertEqual(settings.remappedCommands[CommandID.tidyWorkspace.rawValue], [Shortcut("y", .command)], mac.deviceID)
      XCTAssertEqual(keywords(mac), ["gh": "https://github.com/search?q=%s", "hn": "https://hn.algolia.com/?q=%s"], mac.deviceID)
      XCTAssertEqual(off(mac), ["yt"], mac.deviceID)
      XCTAssertEqual(settings.shortcutMappingMode, .classic, mac.deviceID)
      XCTAssertEqual(settings.preferredSearchEngine, .bing, "changed since: \(mac.deviceID)")
      XCTAssertFalse(settings.takesAccountAgain, mac.deviceID)
    }

    // Read well again, a removal is the person's.
    a.shortcuts.settings.settings.removeSiteSearch(keyword: "gh")
    a.clock += 5
    try await a.relaunch()
    try await a.round()
    try await b.round()
    XCTAssertEqual(keywords(b), ["hn": "https://hn.algolia.com/?q=%s"])
  }

  func testRemapsMergeCommandByCommand() async throws {
    customize(a)
    try await a.start()
    try await b.start()
    a.shortcuts.setShortcuts([Shortcut("1", [.command, .option])], for: .createWorkspace)
    b.shortcuts.setShortcuts([Shortcut("2", [.command, .option])], for: .tidyWorkspace)
    // The same command on both: the later edit wins.
    a.shortcuts.setShortcuts([Shortcut("3", [.command, .option])], for: .archiveWorkspace)
    b.clock += 5
    b.shortcuts.setShortcuts([], for: .archiveWorkspace)
    try await noted()
    try await a.round()
    try await b.round()
    try await a.round()
    for mac in [a!, b!] {
      let remaps = mac.shortcuts.settings.settings.remappedCommands
      XCTAssertEqual(remaps[CommandID.createWorkspace.rawValue], [Shortcut("1", [.command, .option])])
      XCTAssertEqual(remaps[CommandID.tidyWorkspace.rawValue], [Shortcut("2", [.command, .option])])
      XCTAssertEqual(remaps[CommandID.archiveWorkspace.rawValue], [], "B removed its shortcuts later")
    }
  }

  /// Junk drawer's shortcut changed on a Mac that has it as a workspace: one that updates later has Q, or the keys the
  /// person had given Q, for that workspace, and leaves the change made since.
  func testAMacUpdatingLaterLeavesTheShortcutJunkDrawerWasGivenSince() async throws {
    let id = WorkspaceCommands.id(Workspace.junkDrawerID)
    for ownKeys in [false, true] {
      try await setUp()
      let name = ownKeys ? "keys of the person's" : "Q"
      customize(a)
      a.shortcuts.setShortcuts([Shortcut("j", [.command, .option])], for: .tidyWorkspace)
      try await a.start()
      if ownKeys {
        let row = try XCTUnwrap(server.row(LiveSyncRecords.remap, CommandID.tidyWorkspace.rawValue))
        server.inject(LiveSyncRecords.remap, "goToQuick", device: "mac-before", create: true, fields: row.fields, at: a.clock * 1000)
      }
      b.clock = a.clock + 1000
      server.beforePush = { throw URLError(.notConnectedToInternet) }
      try await b.start()
      server.beforePush = nil

      try await a.round()
      XCTAssertEqual(a.shortcuts.settings.settings.remappedCommands[id.rawValue], ownKeys ? [Shortcut("j", [.command, .option])] : nil, name)
      a.shortcuts.setShortcuts([Shortcut("k", [.command, .option])], for: id)
      try await noted()
      try await a.round()

      if !ownKeys {
        // The launch that finds the earlier build's Junk drawer.
        var updates = false
        b.configureLive = { [b] _ in
          guard updates, let b else { return }
          b.library.adoptedJunkDrawer = true
          WorkspaceCommands.keepJunkDrawersKeys(b.library, shortcuts: b.shortcuts)
          XCTAssertEqual(b.shortcuts.settings.settings.remappedCommands[id.rawValue]?.contains(Shortcut("q")), true)
        }
        updates = true
        try await b.relaunch()
      }
      for _ in 0..<2 {
        try await b.round()
        try await a.round()
      }
      for (mac, which) in [(a!, "A"), (b!, "B")] {
        XCTAssertEqual(mac.shortcuts.settings.settings.remappedCommands[id.rawValue], [Shortcut("k", [.command, .option])], "\(name), \(which)")
      }
      XCTAssertNotEqual(server.row(LiveSyncRecords.remap, "goToQuick").map { $0.deletedAt == nil }, true, name)
    }
  }

  /// A new profile's defaults never go up, so they never replace what the person set up on another Mac.
  func testAnUntouchedMacSendsNothingAndTakesTheAccountsLater() async throws {
    try await b.start()
    XCTAssertNil(server.row(LiveSyncRecords.commandSettings, "all"))
    XCTAssertTrue(server.rows(LiveSyncRecords.remap).isEmpty)
    customize(a, style: .modern, engine: .ecosia)
    try await a.start()
    try await b.round()
    XCTAssertEqual(b.shortcuts.settings.settings.preferredSearchEngine, .ecosia)
    XCTAssertTrue(b.shortcuts.settings.settings.sameForAccount(as: a.shortcuts.settings.settings))
  }

  /// Both Macs had their own settings before they synced: the first whose values reached the account keeps them, even
  /// when the second never saw them before it sent its own. (A Mac joining the account takes the account's anyway.)
  func testTheFirstMacToSyncKeepsItsSettings() async throws {
    try await a.start()
    try await b.start()
    customize(a, style: .classic, engine: .bing)
    customize(b, style: .modern, engine: .ecosia)
    b.shortcuts.setShortcuts([Shortcut("k", .option)], for: .createWorkspace)
    // A command A left at its default: B's remap of it goes too (the first Mac's keyboard wins whole).
    b.shortcuts.setShortcuts([Shortcut("j", .option)], for: .tidyWorkspace)
    a.shortcuts.setShortcuts([Shortcut("l", .option)], for: .createWorkspace)
    try await noted()
    try await a.round()
    // B sends its own before it has seen A's, a minute later ("mac-b" is the larger device id: equal times would be B's).
    b.clock += 60
    try await b.round()
    try await a.round()
    for mac in [a!, b!] {
      XCTAssertEqual(mac.shortcuts.settings.settings.preferredSearchEngine, .bing)
      XCTAssertEqual(mac.shortcuts.settings.settings.shortcutMappingMode, .classic)
      XCTAssertEqual(mac.shortcuts.settings.settings.remappedCommands[CommandID.createWorkspace.rawValue], [Shortcut("l", .option)])
      XCTAssertNil(mac.shortcuts.settings.settings.remappedCommands[CommandID.tidyWorkspace.rawValue], "B's extra remap went")
      XCTAssertEqual(mac.shortcuts.shortcuts(for: .tidyWorkspace), mac.shortcuts.defaultStandardMapping[.tidyWorkspace] ?? [])
    }
    XCTAssertNil(server.row(LiveSyncRecords.remap, CommandID.tidyWorkspace.rawValue), "never sent")
    XCTAssertEqual(server.row(LiveSyncRecords.commandSettings, "all")?.fields["searchEngine"] as? String, "bing")
    // From then on, the later edit wins as usual.
    b.clock += 10
    b.shortcuts.settings.settings.preferredSearchEngine = .ecosia
    try await noted()
    try await b.round()
    try await a.round()
    XCTAssertEqual(a.shortcuts.settings.settings.preferredSearchEngine, .ecosia)
  }

  /// The first sync's rule is behind a Mac once its keyboard met the account's: after another Mac's "Reset account", a
  /// remap of its own that never went up merges in like any other record, instead of going.
  func testAfterAResetAMacsRemapThatNeverWentUpStays() async throws {
    customize(a)
    try await a.start()
    try await b.start()
    XCTAssertTrue(b.live.state.commandsJoined)
    b.shortcuts.setShortcuts([Shortcut("j", .option)], for: .tidyWorkspace)
    a.live.resettingAccount()
    server.reset()
    try await a.round()
    try await b.round()
    try await b.round()
    try await a.round()
    let id = CommandID.tidyWorkspace.rawValue
    XCTAssertEqual(b.shortcuts.settings.settings.remappedCommands[id], [Shortcut("j", .option)])
    XCTAssertNotNil(server.row(LiveSyncRecords.remap, id))
    XCTAssertEqual(a.shortcuts.settings.settings.remappedCommands[id], [Shortcut("j", .option)])
    XCTAssertEqual(a.shortcuts.settings.settings.preferredSearchEngine, .duckDuckGo, "A's settings")
  }

  /// The first Mac's push went in but its answer was lost, and another Mac wrote the row since: the row still holds the
  /// first Mac's values, so it keeps its remaps.
  func testALostPushAnswerDoesntCostTheFirstMacItsRemaps() async throws {
    try await a.start()
    try await b.start()
    customize(b, style: .modern, engine: .ecosia)
    b.shortcuts.setShortcuts([Shortcut("j", .option)], for: .tidyWorkspace)
    try await noted()
    server.losesNextPushAnswer = true
    try await b.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.commandSettings, "all"), "B's push went in")
    XCTAssertFalse(b.live.state.commandsJoined, "B never heard back")
    customize(a, style: .classic, engine: .bing)
    a.shortcuts.setShortcuts([Shortcut("l", .option)], for: .createWorkspace)
    a.clock += 60
    try await noted()
    try await a.round()
    XCTAssertEqual(a.shortcuts.settings.settings.preferredSearchEngine, .ecosia, "B was first")
    XCTAssertNil(a.shortcuts.settings.settings.remappedCommands[CommandID.createWorkspace.rawValue], "A's extra remap went")
    // A changes one setting by hand: the row is A's now.
    a.clock += 10
    a.shortcuts.settings.settings.expertMode.toggle()
    try await noted()
    try await a.round()
    XCTAssertEqual(server.row(LiveSyncRecords.commandSettings, "all")?.device, "mac-a")
    try await b.round()
    try await b.round()
    try await a.round()
    let id = CommandID.tidyWorkspace.rawValue
    XCTAssertEqual(b.shortcuts.settings.settings.remappedCommands[id], [Shortcut("j", .option)], "B keeps its own remap")
    XCTAssertTrue(b.live.state.commandsJoined)
    XCTAssertNotNil(server.row(LiveSyncRecords.remap, id))
    XCTAssertEqual(a.shortcuts.settings.settings.remappedCommands[id], [Shortcut("j", .option)])
    XCTAssertEqual(b.shortcuts.settings.settings.expertMode, a.shortcuts.settings.settings.expertMode, "A's later edit")
    XCTAssertEqual(b.shortcuts.settings.settings.preferredSearchEngine, .ecosia)
  }

  /// A Mac on an older build takes the rows in and leaves them, marked applied. When it updates, `v9-command-settings`
  /// marks them unapplied: it takes the account's settings instead of sending its own over them.
  func testAMacThatUpdatesTakesTheAccountsSettings() async throws {
    customize(b, style: .modern, engine: .ecosia)
    b.shortcuts.setShortcuts([Shortcut("j", .option)], for: .tidyWorkspace)
    b.olderBuild = true
    try await b.relaunch()
    customize(a, style: .classic, engine: .bing)
    a.shortcuts.setShortcuts([Shortcut("l", .option)], for: .createWorkspace)
    try await a.start()
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.shortcuts.settings.settings.preferredSearchEngine, .ecosia, "an older build leaves them")
    let seen = try await b.database.writer.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM liveRecord WHERE (\(AppDatabase.commandRecordKeys)) AND unapplied = 0 AND base IS NOT NULL")
    }
    XCTAssertEqual(seen, 2)

    b.olderBuild = false
    try await b.database.writer.write { try AppDatabase.applyLearnedRecords($0, keys: AppDatabase.commandRecordKeys) }
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.shortcuts.settings.settings.preferredSearchEngine, .bing)
    XCTAssertEqual(b.shortcuts.settings.settings.shortcutMappingMode, .classic)
    XCTAssertEqual(b.shortcuts.settings.settings.remappedCommands[CommandID.createWorkspace.rawValue], [Shortcut("l", .option)])
    XCTAssertNil(b.shortcuts.settings.settings.remappedCommands[CommandID.tidyWorkspace.rawValue], "B's own extra remap went")
    XCTAssertNil(server.row(LiveSyncRecords.remap, CommandID.tidyWorkspace.rawValue))
    XCTAssertNil(a.shortcuts.settings.settings.remappedCommands[CommandID.tidyWorkspace.rawValue])
    XCTAssertEqual(a.shortcuts.settings.settings.preferredSearchEngine, .bing)
    XCTAssertEqual(server.row(LiveSyncRecords.commandSettings, "all")?.fields["searchEngine"] as? String, "bing")
  }

  /// A Mac back on a newer build after an older one ran on its data (someone opened an older copy for a while): what the
  /// older build took in and left, marked applied, is applied now. The migration that does it for an update
  /// (`v9-command-settings`) ran before the older build did and doesn't run again, so without this the Mac takes the
  /// account's newer settings for its own older ones changed, and sends them over everyone's.
  func testAMacBackFromAnOlderBuildTakesWhatItTookInMeanwhile() async throws {
    customize(a, style: .classic, engine: .ecosia)
    try await a.start()
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.shortcuts.settings.settings.preferredSearchEngine, .ecosia, "B took the account's settings")

    // An older build on B's data: A changes the engine meanwhile, and B takes the row in and leaves it.
    b.olderBuild = true
    try await b.relaunch()
    a.clock += 60
    a.shortcuts.settings.settings.preferredSearchEngine = .bing
    try await noted()
    try await a.round()
    try await b.round()
    XCTAssertEqual(server.row(LiveSyncRecords.commandSettings, "all")?.fields["searchEngine"] as? String, "bing")

    // Back on this build: its migrations ran before the older build did.
    b.olderBuild = false
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.shortcuts.settings.settings.preferredSearchEngine, .bing, "B takes A's change")
    XCTAssertEqual(server.row(LiveSyncRecords.commandSettings, "all")?.fields["searchEngine"] as? String, "bing",
                   "B doesn't send its older engine over A's")
    XCTAssertEqual(a.shortcuts.settings.settings.preferredSearchEngine, .bing)
  }

  /// Keys saved on one Mac read the same on the others (`LiveSyncRecords.remapRecord`'s `saved`), for each command whose
  /// saved keys read otherwise when not marked as this Dew's (`ShortcutStore.rebuild`).
  func testKeysSavedOnOneMacReadTheSameOnTheOthers() async throws {
    let optionN = Shortcut("n", [.command, .option]), commandN = Shortcut("n", .command)
    let shiftT = Shortcut("t", [.command, .shift]), commandJ = DefaultShortcuts.quickSearchKey
    let commandZ = Shortcut("z", .command), optionR = Shortcut("r", [.command, .option])
    let cases: [(name: String, style: ShortcutMappingMode, save: (ShortcutStore) -> Void, check: (ShortcutStore) -> Void)] = [
      ("New Window's ⌥⌘N stays, not Modern's earlier default", .modern,
       { $0.setShortcuts([optionN], for: .newWindow) }, { XCTAssertEqual($0.shortcuts(for: .newWindow), [optionN]) }),
      ("New Window's ⌥⌘N stays in Classic too", .classic,
       { $0.setShortcuts([optionN], for: .newWindow) }, { XCTAssertEqual($0.shortcuts(for: .newWindow), [optionN]) }),
      ("New Workspace's ⌘N stays, not Modern's earlier alias", .modern,
       { $0.setShortcuts([Shortcut("w"), commandN], for: .createWorkspace) },
       { XCTAssertEqual($0.shortcuts(for: .createWorkspace), [Shortcut("w"), commandN]) }),
      ("Lazy Search's ⌘J taken away stays away", .classic,
       { $0.setShortcuts([Shortcut(.space)], for: .lazySearch) }, { XCTAssertFalse($0.shortcuts(for: .lazySearch).contains(commandJ)) }),
      ("Undo's ⇧⌘T stays beside Reopen closed page's", .classic,
       { $0.setShortcuts([commandZ, shiftT], for: .undoLastAction) },
       { XCTAssertEqual($0.shortcuts(for: .undoLastAction), [commandZ, shiftT]) }),
      // The quick search keeps a ⇧⌘T saved on it while another command has ⌘J (no ⌘J to put in its place).
      ("Reopen closed page's ⇧⌘T stays beside the quick search's", .classic,
       {
         $0.setShortcuts([commandJ], for: .tidyWorkspace)
         $0.setShortcuts([Shortcut(.space), shiftT], for: .lazySearch)
         $0.setShortcuts([shiftT, optionR], for: .reopenClosedPage)
       },
       { XCTAssertEqual($0.shortcuts(for: .reopenClosedPage), [shiftT, optionR]) }),
    ]
    for c in cases {
      let server = FakeLiveServer()
      let a = await LiveMac("mac-a", server: server), b = await LiveMac("mac-b", server: server)
      customize(a, style: c.style)
      c.save(a.shortcuts)
      c.check(a.shortcuts)
      try await a.start()
      try await b.start()
      try await b.round()
      c.check(b.shortcuts)
      XCTAssertEqual(b.shortcuts.standardMapping, a.shortcuts.standardMapping, c.name)
      XCTAssertFalse(b.live.state.hasPending, "\(c.name): what came down isn't sent back")
    }
  }

  /// Keys an older build saves (`keys` alone, the copy left as it was) read by the rules for keys saved before a default
  /// moved, on every Mac, and nothing is sent back over them.
  func testAnOlderBuildsKeysReadAsKeysSavedBefore() async throws {
    let optionN = Shortcut("n", [.command, .option]), commandN = Shortcut("n", .command), other = Shortcut("y", [.command, .option])
    let id = CommandID.newWindow.rawValue
    customize(a, style: .modern)
    a.shortcuts.setShortcuts([optionN], for: .newWindow)
    try await a.start()
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.shortcuts.shortcuts(for: .newWindow), [optionN])

    server.inject(LiveSyncRecords.remap, id, device: "mac-old", fields: ["keys": [optionN.strings, other.strings]],
                  at: (b.clock + 100) * 1000)
    try await b.round()
    try await a.round()
    for mac in [a!, b!] {
      XCTAssertFalse(mac.shortcuts.settings.settings.keysSavedSinceAnywhere.contains(id), mac.deviceID)
      XCTAssertEqual(mac.shortcuts.shortcuts(for: .newWindow), [commandN, other], "\(mac.deviceID): ⌥⌘N reads as ⌘N")
      XCTAssertFalse(mac.live.state.hasPending, mac.deviceID)
    }
  }

  /// A preset's Undo (`ShortcutPreset.undo`) puts a command's earlier keys back without the mark the preset added: the
  /// other Macs drop it too, and read those keys as keys saved before a default moved again.
  func testKeysPutBackWithoutTheMarkReadSoOnTheOtherMacs() async throws {
    let optionN = Shortcut("n", [.command, .option]), commandN = Shortcut("n", .command), other = Shortcut("y", [.command, .option])
    let id = CommandID.newWindow.rawValue
    customize(a, style: .modern)
    // An earlier build's keys, then the preset's (marked).
    a.shortcuts.settings.settings.remappedCommands[id] = [optionN, other]
    a.shortcuts.setShortcuts([optionN], for: .newWindow)
    try await a.start()
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.shortcuts.shortcuts(for: .newWindow), [optionN])

    // Undo, as `ShortcutPreset.undo` writes it: the earlier keys, the preset's mark taken off.
    var undone = a.shortcuts.settings.settings
    undone.remappedCommands[id] = [optionN, other]
    undone.keysSavedSinceAnywhere.remove(id)
    a.shortcuts.settings.settings = undone
    a.shortcuts.rebuild()
    try await noted()
    try await a.round()
    try await b.round()
    for mac in [a!, b!] {
      XCTAssertFalse(mac.shortcuts.settings.settings.keysSavedSinceAnywhere.contains(id), mac.deviceID)
      XCTAssertEqual(mac.shortcuts.shortcuts(for: .newWindow), [commandN, other], mac.deviceID)
    }
    XCTAssertFalse(b.live.state.hasPending)
  }

  /// Macs that update after the mark began to sync: one whose mark an earlier build kept to itself sends it, and one
  /// that took the copy in on an earlier build (and left it) reads the keys as saved (`v30-remap-saved`).
  func testMacsThatUpdateLaterSendAndReadTheMark() async throws {
    let optionN = Shortcut("n", [.command, .option]), commandN = Shortcut("n", .command)
    let id = CommandID.newWindow.rawValue
    customize(a, style: .modern)
    // As an earlier build sent them: the keys alone.
    a.shortcuts.settings.settings.remappedCommands[id] = [optionN]
    try await a.start()
    try await b.start()
    try await b.round()
    XCTAssertNil(server.row(LiveSyncRecords.remap, id)?.fields["saved"])
    XCTAssertEqual(b.shortcuts.shortcuts(for: .newWindow), [commandN], "read as saved before ⌥⌘N moved")

    // A's earlier build kept the mark to itself; A updates.
    a.shortcuts.settings.settings.keysSavedSinceAnywhere.insert(id)
    try await a.database.writer.write { try AppDatabase.applyLearnedRecords($0, keys: AppDatabase.remapRecordKeys) }
    try await a.relaunch()
    try await a.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.remap, id)?.fields["saved"], "A's mark went up")
    XCTAssertEqual(a.shortcuts.shortcuts(for: .newWindow), [optionN])

    // B took the copy in on an earlier build and left it; B updates.
    try await b.round()
    b.shortcuts.settings.settings.keysSavedSinceAnywhere.remove(id)
    b.shortcuts.rebuild()
    XCTAssertEqual(b.shortcuts.shortcuts(for: .newWindow), [commandN])
    try await b.database.writer.write { try AppDatabase.applyLearnedRecords($0, keys: AppDatabase.remapRecordKeys) }
    try await b.relaunch()
    try await b.round()
    XCTAssertEqual(b.shortcuts.shortcuts(for: .newWindow), [optionN])
    XCTAssertFalse(b.live.state.hasPending)
  }

  // MARK: Site Search keywords

  private func keywords(_ mac: LiveMac) -> [String: String] { mac.shortcuts.settings.settings.siteSearchShortcuts }

  private func off(_ mac: LiveMac) -> Set<String> { mac.shortcuts.settings.settings.siteSearchOff }

  private func turn(_ mac: LiveMac, _ keyword: String, on: Bool) { mac.shortcuts.settings.settings.setBuiltInSiteSearch(keyword: keyword, on: on) }

  private func add(_ mac: LiveMac, _ keyword: String, _ address: String) {
    XCTAssertNil(mac.shortcuts.settings.settings.setSiteSearch(keyword: keyword, address: address))
  }

  /// A keyword added on one Mac is on the other; keywords merge one by one, a removal goes everywhere, and on the same
  /// keyword the later edit wins.
  func testKeywordsGoToTheOtherMacOneByOne() async throws {
    customize(a)
    try await a.start()
    try await b.start()
    add(a, "gh", "https://github.com/search?q=%s")
    add(b, "hn", "https://hn.algolia.com/?q=%s")
    add(a, "mdn", "https://developer.mozilla.org/search?q=%s")
    b.clock += 5
    add(b, "mdn", "https://developer.mozilla.org/en-US/search?q=%s")
    try await noted()
    try await a.round()
    try await b.round()
    try await a.round()
    let both = ["gh": "https://github.com/search?q=%s", "hn": "https://hn.algolia.com/?q=%s",
                "mdn": "https://developer.mozilla.org/en-US/search?q=%s"]
    XCTAssertEqual(keywords(a), both)
    XCTAssertEqual(keywords(b), both, "B's later edit of mdn wins")
    XCTAssertEqual(server.row(LiveSyncRecords.siteSearch, "gh")?.fields["address"] as? String, "https://github.com/search?q=%s")

    // Renamed on B (its old keyword goes), removed on A.
    b.clock += 5
    XCTAssertNil(b.shortcuts.settings.settings.setSiteSearch(keyword: "github", address: "https://github.com/search?q=%s", replacing: "gh"))
    a.shortcuts.settings.settings.removeSiteSearch(keyword: "hn")
    try await noted()
    try await a.round()
    try await b.round()
    try await a.round()
    let after = ["github": "https://github.com/search?q=%s", "mdn": "https://developer.mozilla.org/en-US/search?q=%s"]
    XCTAssertEqual(keywords(a), after)
    XCTAssertEqual(keywords(b), after)
    XCTAssertNotNil(server.row(LiveSyncRecords.siteSearch, "hn")?.deletedAt)
    XCTAssertNotNil(server.row(LiveSyncRecords.siteSearch, "gh")?.deletedAt)
    XCTAssertFalse(a.live.state.hasPending)
    XCTAssertFalse(b.live.state.hasPending)

    // Built-in keywords turned off on one Mac are off on the other, and on again everywhere when turned on.
    turn(a, "yt", on: false)
    turn(a, "bing", on: false)
    turn(b, "gh", on: false)
    // A newer Dew's built-in this build doesn't have: never applied, never taken for one turned on here.
    server.inject(LiveSyncRecords.siteSearchOff, "newerbuiltin", device: "mac-new", create: true, fields: ["off": true], at: (a.clock + 1) * 1000)
    try await noted()
    try await a.round()
    try await b.round()
    try await a.round()
    XCTAssertEqual(off(a), ["yt", "bing", "gh"])
    XCTAssertEqual(off(b), ["yt", "bing", "gh"])
    b.clock += 5
    turn(b, "bing", on: true)
    try await noted()
    try await b.round()
    try await a.round()
    XCTAssertEqual(off(a), ["yt", "gh"])
    XCTAssertEqual(off(b), ["yt", "gh"])
    XCTAssertNotNil(server.row(LiveSyncRecords.siteSearchOff, "bing")?.deletedAt)
    XCTAssertNil(server.row(LiveSyncRecords.siteSearchOff, "newerbuiltin")?.deletedAt)
    XCTAssertTrue(b.live.state.unapplied.contains(LiveRecordKey(LiveSyncRecords.siteSearchOff, "newerbuiltin").string), "waits for a build that has it")
    XCTAssertEqual(keywords(a), after, "the keywords as they were")
  }

  /// A Mac signing in with keywords and built-ins turned off of its own keeps them and takes the account's others: where
  /// the account has a record of the same keyword (an address, a removal, a built-in turned on again), this Mac's stays
  /// and goes to the account. Its settings and remaps are still the first Mac's, whole.
  func testANewMacsKeywordsJoinTheAccountsAndItsOwnStay() async throws {
    customize(a)
    add(a, "gh", "https://github.com/search?q=%s")
    add(a, "hn", "https://hn.algolia.com/?q=%s")
    add(a, "old", "https://old.example/?q=%s")
    turn(a, "yt", on: false)
    turn(a, "bing", on: false)
    try await a.start()
    a.shortcuts.settings.settings.removeSiteSearch(keyword: "old")
    turn(a, "bing", on: true)
    try await noted()
    try await a.round()
    customize(b, style: .modern, engine: .ecosia)
    add(b, "gh", "https://github.com/search?type=code&q=%s")
    add(b, "jira", "https://jira.example/search?q=%s")
    add(b, "old", "https://old.example/?q=%s")
    turn(b, "bing", on: false)
    turn(b, "imdb", on: false)
    b.clock += 60
    try await b.start()
    try await b.round()
    try await a.round()
    let account = ["gh": "https://github.com/search?type=code&q=%s", "hn": "https://hn.algolia.com/?q=%s", "jira": "https://jira.example/search?q=%s",
                   "old": "https://old.example/?q=%s"]
    XCTAssertEqual(keywords(b), account, "B's gh and old stay over the account's address and removal; hn joins")
    XCTAssertEqual(keywords(a), account)
    XCTAssertEqual(off(b), ["yt", "bing", "imdb"], "B's bing stays off over the account's turning it on; yt joins")
    XCTAssertEqual(off(a), ["yt", "bing", "imdb"])
    XCTAssertEqual(b.shortcuts.settings.settings.preferredSearchEngine, .duckDuckGo, "the settings are still the first Mac's")
    XCTAssertTrue(b.live.state.siteSearchJoined)
    XCTAssertFalse(b.live.state.hasPending)

    // Met: from here the later edit wins, the account's removal included.
    a.clock += 120
    a.shortcuts.settings.settings.removeSiteSearch(keyword: "old")
    turn(a, "bing", on: true)
    try await noted()
    try await a.round()
    try await b.round()
    XCTAssertNil(keywords(b)["old"])
    XCTAssertEqual(off(b), ["yt", "imdb"])
  }

  /// A Mac on an older build takes the keyword rows in and leaves them, marked applied. When it updates,
  /// `v31-site-search-sync` marks them unapplied: it takes the account's keywords instead of deleting them as gone
  /// here, and its own go up, staying over the account's (an address, a removal) as at a first meeting. Its settings had
  /// met the account's already.
  func testAMacThatUpdatesTakesTheAccountsKeywordsAndAddsItsOwn() async throws {
    customize(a)
    add(a, "gh", "https://github.com/search?q=%s")
    add(a, "old", "https://old.example/?q=%s")
    turn(a, "yt", on: false)
    turn(a, "bing", on: false)
    try await a.start()
    b.olderBuild = true
    try await b.relaunch()
    try await b.start()
    a.shortcuts.settings.settings.removeSiteSearch(keyword: "old")
    add(a, "hn", "https://hn.algolia.com/?q=%s")
    turn(a, "bing", on: true)
    try await noted()
    try await a.round()
    try await b.round()
    // B's own keywords and built-ins turned off, saved while its older build didn't sync them.
    add(b, "jira", "https://jira.example/search?q=%s")
    add(b, "old", "https://old.example/?q=%s")
    add(b, "gh", "https://github.com/search?type=code&q=%s")
    turn(b, "bing", on: false)
    turn(b, "imdb", on: false)
    let learned = try await b.database.writer.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM liveRecord WHERE (\(AppDatabase.siteSearchRecordKeys)) AND unapplied = 0 AND base IS NOT NULL")
    }
    XCTAssertEqual(learned, 5, "gh, hn, old's removal, yt off and bing on again, left")

    b.olderBuild = false
    try await b.database.writer.write { try AppDatabase.applyLearnedRecords($0, keys: AppDatabase.siteSearchRecordKeys) }
    try await b.relaunch()
    try await b.round()
    try await a.round()
    let account = ["gh": "https://github.com/search?type=code&q=%s", "hn": "https://hn.algolia.com/?q=%s", "jira": "https://jira.example/search?q=%s",
                   "old": "https://old.example/?q=%s"]
    XCTAssertEqual(keywords(b), account, "B's own stay; the account's hn joins")
    XCTAssertEqual(keywords(a), account)
    XCTAssertEqual(off(b), ["yt", "bing", "imdb"], "the account's yt, and B's bing and imdb")
    XCTAssertEqual(off(a), ["yt", "bing", "imdb"])
    XCTAssertNil(server.row(LiveSyncRecords.siteSearch, "gh")?.deletedAt, "never taken for removed here")
    XCTAssertNil(server.row(LiveSyncRecords.siteSearchOff, "yt")?.deletedAt, "nor turned on here")
    XCTAssertTrue(b.live.state.siteSearchJoined)
  }

  /// A newer Dew's value this build can't read: kept here, and not sent over the newer one.
  func testANewerBuildsValueIsLeftAlone() async throws {
    customize(a)
    try await a.start()
    try await b.start()
    server.inject(LiveSyncRecords.commandSettings, "all", device: "mac-new",
                  fields: ["clash": ["choice": "someday", "byHand": true, "later": 1], "expertMode": false], at: (b.clock + 100) * 1000)
    // A remap of a command not remapped here, with a key this build doesn't know.
    let id = CommandID.tidyWorkspace.rawValue
    server.inject(LiveSyncRecords.remap, id, device: "mac-new", create: true, fields: ["keys": [["command", "hyperKey"]]],
                  at: (b.clock + 100) * 1000)
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.shortcuts.settings.settings.shortcutPreference, .preferDew)
    XCTAssertFalse(b.shortcuts.settings.settings.expertMode, "the rest of the record is applied")
    XCTAssertNil(b.shortcuts.settings.settings.remappedCommands[id])
    // Later edits here (and a relaunch, which compares everything) leave the newer build's values alone.
    b.shortcuts.settings.settings.blockAccidentalQuitProtection.toggle()
    try await noted()
    try await b.round()
    try await b.relaunch()
    try await b.round()
    let clash = server.row(LiveSyncRecords.commandSettings, "all")?.fields["clash"] as? [String: Any]
    XCTAssertEqual(clash?["choice"] as? String, "someday")
    XCTAssertEqual(clash?["later"] as? Int, 1, "a key a newer build added stays")
    XCTAssertNotNil(server.row(LiveSyncRecords.remap, id))
    XCTAssertNil(server.row(LiveSyncRecords.remap, id)?.deletedAt, "the newer build's remap isn't deleted")
    XCTAssertFalse(b.live.state.hasPending)
  }
}
