import CryptoKit
import os
import XCTest
@testable import DewCore

/// End-to-end encrypted sync: the account's key, the recovery code,
/// everything that names a site, a page or the person's content sealed field by field on the way up and opened on the
/// way down, opaque ids, a Mac without the key, the migration and Reset account.
@MainActor
final class LiveSyncEncryptedHistoryTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!
  private let keysA = MemorySyncKeyStore()
  private let keysB = MemorySyncKeyStore()
  private let account = FakeLiveServer.accountID.uuidString

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = true }
    b.configureLive = { [keysB] live in live.keyStore = keysB }
  }

  // MARK: The key and the code

  func testASealedFieldOpensOnlyAsItsOwnFieldRecordAndKey() throws {
    let key = SyncKey.random(account: account)
    let sealed = key.seal(.string("https://bank.example/login"), collection: "page", id: "P1", field: "url")
    XCTAssertTrue(sealed.hasPrefix("e1.\(key.id)."), "the version and key, checkable by the server")
    XCTAssertFalse(sealed.contains("bank"), "nothing readable")
    XCTAssertEqual(key.open(sealed, collection: "page", id: "P1", field: "url")?.value, .string("https://bank.example/login"))
    XCTAssertNil(key.open(sealed, collection: "page", id: "P1", field: "title"), "not moved to another field")
    XCTAssertNil(key.open(sealed, collection: "page", id: "P2", field: "url"), "nor another record")
    XCTAssertNil(key.open(sealed, collection: "applet", id: "P1", field: "url"), "nor another collection")
    XCTAssertNil(SyncKey.random(account: account).open(sealed, collection: "page", id: "P1", field: "url"), "nor another key")
    XCTAssertNil(SyncKey(key: key.key, account: UUID().uuidString).open(sealed, collection: "page", id: "P1", field: "url"), "nor account")
    XCTAssertNotEqual(sealed, key.seal(.string("https://bank.example/login"), collection: "page", id: "P1", field: "url"), "a fresh nonce")
    XCTAssertEqual(key.seal(.string("a"), collection: "page", id: "P1", field: "title").count,
                   key.seal(.string("a little longer"), collection: "page", id: "P1", field: "title").count, "padded")
    let withID = key.seal(.array([]), collection: "cookies", id: key.opaqueID("cookies", "personal/bank.example"), field: "cookies",
                          plainID: "personal/bank.example")
    XCTAssertEqual(key.open(withID, collection: "cookies", id: key.opaqueID("cookies", "personal/bank.example"), field: "cookies")?.plainID,
                   "personal/bank.example", "an opaque record's own id comes back with any of its fields")
    XCTAssertEqual(SyncKey(key: key.key, account: account).id, key.id, "the fingerprint is the key's")
    XCTAssertEqual(key.id.count, 16)
    // Sealed as the server checks it: `e1.`, a 16-character key id, then base64; not any title that starts "e1.".
    XCTAssertTrue(SyncKey.isSealed(.string(sealed)))
    for readable in ["e1.", "e1. Fonts", "e1.short.QUJD", "e1.AAAAAAAAAAAAAAAA.", "e1.AAAAAAAAAAAAAAAA.not base64!", "E1.AAAAAAAAAAAAAAAA.QUJD"] {
      XCTAssertFalse(SyncKey.isSealed(.string(readable)), readable)
    }
  }

  /// A readable account's title that looks sealed is a title: applied on the other Mac, never dropped or deleted.
  func testAReadableTitleThatLooksSealedSyncsAsItIs() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    let w = Fixture.workspace("e1.AAAAAAAAAAAAAAAA.QUJD", in: a.library)
    Fixture.tab("https://e1.example/", title: "e1.BBBBBBBBBBBBBBBB.QUJD", in: w)
    try await a.start()
    try await rounds(a, 1)
    try await b.start()
    try await rounds(b)
    XCTAssertEqual(b.workspace("e1.AAAAAAAAAAAAAAAA.QUJD")?.tabs.first?.title, "e1.BBBBBBBBBBBBBBBB.QUJD")
    try await b.relaunch()
    try await rounds(b)
    XCTAssertNotNil(b.workspace("e1.AAAAAAAAAAAAAAAA.QUJD"), "kept after a relaunch's comparison")
  }

  func testOpaqueIdsSayNothingAndAreTheSameOnEveryMacOfTheAccount() {
    let key = SyncKey.random(account: account)
    let id = key.opaqueID("site", "bank.example")
    XCTAssertTrue(id.hasPrefix("s/") && !id.contains("bank"))
    XCTAssertEqual(SyncKey(key: key.key, account: account).opaqueID("site", "bank.example"), id, "deterministic: dedupe holds")
    XCTAssertNotEqual(key.opaqueID("visit", "bank.example"), id, "per collection")
    XCTAssertNotEqual(SyncKey.random(account: account).opaqueID("site", "bank.example"), id, "per key")
  }

  func testTheRecoveryCodeReadsAsTypedAndUnwrapsOnlyItsAccountsKey() throws {
    let code = RecoveryCode.generate()
    XCTAssertEqual(code.text.count, 24)
    XCTAssertEqual(code.groups.count, 6)
    XCTAssertEqual(RecoveryCode(code.display.lowercased()), code, "case and dashes don't matter")
    XCTAssertEqual(RecoveryCode(code.groups.joined(separator: " ")), code, "nor spaces")
    XCTAssertEqual(RecoveryCode(code.text.replacingOccurrences(of: "0", with: "O").replacingOccurrences(of: "1", with: "l")), code,
                   "O and l read as 0 and 1")
    XCTAssertNil(RecoveryCode(String(code.text.dropLast())), "too short")
    XCTAssertNil(RecoveryCode(code.text.dropLast() + "U"), "U isn't in it")
    let key = SyncKey.random(account: account)
    let wrapped = code.wrap(key, account: account)
    XCTAssertEqual(code.unwrap(wrapped, keyID: key.id, account: account), key)
    XCTAssertNil(RecoveryCode.generate().unwrap(wrapped, keyID: key.id, account: account), "another code")
    XCTAssertNil(code.unwrap(wrapped, keyID: key.id, account: UUID().uuidString), "another account")
    XCTAssertNil(code.unwrap(wrapped, keyID: SyncKey.random(account: account).id, account: account), "another key's wrap")
  }

  /// Every collection is classed, sealed field by field or readable whole, and every field the record builders write in
  /// a sealed one is either sealed or readable (`LiveSyncRecords.sealedFields`, `readable`, `wholeReadable`): a new
  /// collection or field has to be placed before it syncs. One record of every kind is built.
  func testEveryCollectionAndFieldTheBuildersWriteIsClassed() throws {
    let w = Fixture.workspace("W", in: a.library)
    w.icon = "💼"
    let tab = Fixture.tab("https://a.example", title: "A", in: w)
    tab.overriddenTitle = "Mine"
    let folder = PageFolder(name: "Projects", icon: "📁")
    w.insertFolder(folder)
    let divider = PageDivider(name: "Reading")
    folder.insertDivider(divider, at: 0)
    tab.setMembership(FolderMembership(folderID: folder.id, dividerID: divider.id))
    a.library.addProfile(BrowserProfile(name: "Client", color: .green))
    a.library.insertFavorite(BrowserTab(url: URL(string: "https://calendar.example")!, title: "Calendar"), in: .shared)
    let site = PagePreference(host: "news.example")
    site.zoomFactor = 1.25
    a.library.addPagePreference(site)
    a.library.saveLinkRule(LinkRule(text: "github.com", workspaceID: w.id))
    _ = a.library.addTweak(TweakRecipe(name: "Mail", kind: .command, steps: [.object(["open": .string("https://mail.example")])]))
    let shelf = a.library.addShelf(title: "Work", icon: "💼")
    _ = a.library.addShelfFolder(title: "Clients", in: shelf.id)
    _ = a.library.saveToUnsorted(url: URL(string: "https://kept.example")!, title: "Kept")
    // An agent's thread run here, with what it waits on, and an event in it (`LiveAgentThreads.swift`).
    var thread = AgentThread(kind: .outside, agentName: "Codex", title: "File the taxes", sourceWorkspaceID: nil, sourceProfileID: nil,
                             surface: .outside, executionMacID: "mac-a", sourceIsPrivate: false)
    thread.state = .working
    a.library.addAgentThread(thread)
    a.library.addAgentThreadEvent(thread.id, kind: .say, author: .agent, text: "Opening the form")
    // A drawn symbol (a command's drawn icon), kept.
    _ = a.library.keepDrawnSymbol(DrawnSymbol(name: "Teapot", svg: #"<svg viewBox="0 0 120 120"><circle cx="60" cy="60" r="40" fill="none" stroke="black"/></svg>"#))
    a.shortcuts.settings.settings.setSiteSearch(keyword: "bank", address: "https://bank.example/search?q=%s")
    a.shortcuts.settings.settings.setBuiltInSiteSearch(keyword: "yt", on: false)
    var sources = LiveSyncSources(library: a.library, preferences: a.preferences, dewAgent: a.backend.dewAgentSettings, shortcuts: a.shortcuts, tips: a.tips)
    sources.deviceID = "mac-a"
    sources.deviceName = "Ada's MacBook Air"
    var all = LiveSyncRecords.all(sources)
    // The account's extensions are compared on their own (`outgoingExtensions`): one on in a workspace, and the defaults.
    all[LiveRecordKey(LiveSyncRecords.webext, "eimadpbcbfnmbkopoojfekhnkhdbieeh")] =
      LiveSyncRecords.webextRecord(SyncedExtension(name: "Dark Reader", on: .workspaces, workspaces: [w.id.uuidString: true]))
    all[LiveRecordKey(LiveSyncRecords.extDefaults, LiveSyncRecords.extDefaultsID)] = ["passwordManager": .string("dew"), "adBlocker": .string("off")]
    // The keyboard and search settings' record (made once they're touched).
    all[LiveRecordKey(LiveSyncRecords.commandSettings, LiveSyncRecords.commandSettingsID)] =
      LiveSyncRecords.commandSettingsRecord(a.shortcuts.settings.settings)
    let built = Set(all.keys.map(\.collection))
    for collection in [LiveSyncRecords.workspace, LiveSyncRecords.page, LiveSyncRecords.folder, LiveSyncRecords.divider, LiveSyncRecords.profile,
                       LiveSyncRecords.favorite, LiveSyncRecords.site, LiveSyncRecords.rule, LiveSyncRecords.tweak, LiveSyncRecords.settings,
                       LiveSyncRecords.tweakSettings, LiveSyncRecords.bookmark, LiveSyncRecords.commandSettings, LiveSyncRecords.agentThread,
                       LiveSyncRecords.agentEvent, LiveSyncRecords.webext, LiveSyncRecords.extDefaults, LiveSyncRecords.symbol,
                       LiveSyncRecords.siteSearch, LiveSyncRecords.siteSearchOff] {
      XCTAssertTrue(built.contains(collection), "a \(collection) record was built")
    }
    for collection in LiveSyncRecords.collections + [LiveSyncRecords.syncKey] {
      let sealed = LiveSyncRecords.sealedFields[collection] != nil
      XCTAssertTrue(sealed != LiveSyncRecords.wholeReadable.contains(collection), "\(collection) is sealed or readable whole, one of the two")
      if sealed { XCTAssertNotNil(LiveSyncRecords.readable(collection), "\(collection)'s readable fields are listed") }
    }
    // And as they go up before the server knows format 1 (`LiveSyncNames.wire`): a favorite under `applet`, the pin's
    // fields and the settings' switches under their names before.
    let before = LiveSyncNames.wire(all, format: 0)
    XCTAssertTrue(before.keys.contains { $0.collection == EarlierNames.favoriteCollection } && before.values.contains { $0["locked"] != nil })
    for (key, fields) in Array(all) + Array(before) {
      guard let sealed = LiveSyncRecords.sealedFields[key.collection] else {
        XCTAssertTrue(LiveSyncRecords.wholeReadable.contains(key.collection), "\(key.collection) is classed")
        continue
      }
      for field in fields.keys {
        let readable = LiveSyncRecords.isReadable(key.collection, field: field)
        XCTAssertTrue(sealed.contains(field) || readable, "\(key.collection).\(field) is neither sealed nor readable")
        XCTAssertFalse(sealed.contains(field) && readable, "\(key.collection).\(field) is both")
      }
    }
    // Words and names sealed (a custom search engine is an address; Mac names hold the person's),
    // extensions under opaque ids; the agent's name (the tool's) and times readable.
    XCTAssertTrue(LiveSyncRecords.sealedFields[LiveSyncRecords.agentThread]!.isSuperset(of: ["title", "execution", "executionMacName"]))
    XCTAssertTrue(LiveSyncRecords.isReadable(LiveSyncRecords.agentThread, field: "agentName"))
    XCTAssertTrue(LiveSyncRecords.sealedFields[LiveSyncRecords.commandSettings]!.contains("searchEngine"))
    XCTAssertTrue(LiveSyncRecords.opaqueIDs.contains(LiveSyncRecords.webext))
    XCTAssertTrue(LiveSyncRecords.sealedFields[LiveSyncRecords.settings]!.isSuperset(of: ["instructions", "savedPrompts", "customTheme"]))
  }

  /// The app's table is the mock's (scripts/mock-dew/sync.mjs): the same sealed fields per collection, and the same
  /// collections with opaque ids.
  func testTheSealedTableIsTheMocks() throws {
    let root = TestCheckout.root
    func table(_ path: String, start: String, entry: String) throws -> (fields: [String: Set<String>], opaque: Set<String>) {
      let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
      let from = try XCTUnwrap(text.range(of: start), "\(path) has its SEALED table")
      let block = String(text[from.upperBound...])
      let end = try XCTUnwrap(block.range(of: "\n}"), "its end")
      let body = String(block[..<end.lowerBound])
      let regex = try NSRegularExpression(pattern: entry)
      var fields: [String: Set<String>] = [:]
      var opaque = Set<String>()
      for m in regex.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
        let name = String(body[Range(m.range(at: 1), in: body)!])
        let list = String(body[Range(m.range(at: 2), in: body)!])
        fields[name] = Set(list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "'")) })
        if m.range(at: 3).location != NSNotFound { opaque.insert(name) }
      }
      return (fields, opaque)
    }
    let mock = try table("scripts/mock-dew/sync.mjs", start: "const SEALED = {", entry: #"(\w+): (?:\{\.\.\.)?fieldsOf\(([^)]*)\)(, opaqueIds)?"#)
    XCTAssertEqual(mock.fields, LiveSyncRecords.sealedFields, "the mock's sealed fields")
    XCTAssertEqual(mock.opaque, LiveSyncRecords.opaqueIDs, "the mock's opaque ids")
  }

  /// The key's state as kept in the database: what came readable and waits to go up sealed survives a relaunch, and
  /// state written before these fields existed still reads.
  /// A field marked to go up again sealed: an edit and its undo leave the reseal (the server's value), not the edit;
  /// once the server's answer settles it, it's no longer marked, so a later diff adds nothing.
  func testAnEditAndItsUndoOnAFieldMarkedForResealLeaveTheServersValue() {
    let key = LiveRecordKey(LiveSyncRecords.workspace, UUID().uuidString)
    let k = key.string
    var state = LiveSyncState()
    let base = LiveSyncState.Base(fields: ["title": .string("Server"), "order": .number(1)], times: ["title": 100, "order": 100], deletedAt: nil,
                                  device: "mac-b")
    state.base[k] = base
    LiveSyncService.reseal(k, base: base, at: 200, state: &state)
    XCTAssertEqual(state.pending[k]?.resealing, ["title", "order"])
    LiveSyncEngine.diff([key: ["title": .string("Mine"), "order": .number(1)]], state: &state, now: 300)
    XCTAssertEqual(state.pending[k]?.fields["title"]?.value, .string("Mine"), "the person's edit is pending")
    XCTAssertEqual(state.pending[k]?.fields["order"]?.value, .number(1), "the unchanged field still goes up resealed")
    LiveSyncEngine.diff([key: ["title": .string("Server"), "order": .number(1)]], state: &state, now: 400)
    let title = state.pending[k]?.fields["title"]
    XCTAssertEqual(title?.value, .string("Server"), "undone: the server's value goes up again sealed, not the edit")
    XCTAssertGreaterThan(title?.time ?? 0, 300, "later than the edit")
    // The server's answer settles both: nothing is left marked, and a diff with the same values adds nothing.
    let row = LiveRow(collection: key.collection, id: key.id, seq: 1, device: "mac-a",
                      fields: ["title": .string("Server"), "order": .number(1)],
                      times: ["title": title?.time ?? 0, "order": state.pending[k]?.fields["order"]?.time ?? 0])
    _ = LiveSyncEngine.receive([row], state: &state)
    XCTAssertNil(state.pending[k], "settled")
    LiveSyncEngine.diff([key: ["title": .string("Server"), "order": .number(1)]], state: &state, now: 500)
    XCTAssertNil(state.pending[k], "nothing goes up again")
  }

  func testTheKeysStateKeepsWhatCameReadable() throws {
    var keys = LiveSyncState.HistoryKeys()
    keys.keyID = "k"
    keys.cameReadable = ["workspace/W"]
    keys.making = "m"
    keys.wantsKey = true
    let decoded = try JSONDecoder().decode(LiveSyncState.HistoryKeys.self, from: JSONEncoder().encode(keys))
    XCTAssertEqual(decoded, keys)
    let older = try JSONDecoder().decode(LiveSyncState.HistoryKeys.self, from: Data(#"{"keyID":"k","unsent":[]}"#.utf8))
    XCTAssertEqual(older.keyID, "k")
    XCTAssertTrue(older.cameReadable.isEmpty)
    XCTAssertFalse(older.wantsKey)
  }

  // MARK: Two Macs

  private func visit(_ mac: LiveMac, _ url: String, _ title: String, hoursAgo: Double = 1) async throws {
    _ = try await mac.history.recordVisit(.init(url: URL(string: url)!, title: title, visitTime: Date(timeIntervalSince1970: mac.clock - hoursAgo * 3_600)))
    mac.live.visitRecorded()
  }

  private func urls(_ mac: LiveMac, _ url: String) async throws -> Int { try await mac.history.visits(for: URL(string: url)!).count }

  /// Settles a Mac's history: a few rounds, as years of history and the migration take more than one.
  private func rounds(_ mac: LiveMac, _ n: Int = 3) async throws { for _ in 0..<n { try await mac.round() } }

  private func isSealed(_ value: Any?) -> Bool { (value as? String)?.hasPrefix("e1.") == true }

  func testTheFirstMacSealsEverythingAndAMacWithoutTheKeyWaitsForTheCode() async throws {
    let w = Fixture.workspace("Bank stuff", in: a.library)
    let sky = CustomTheme.default.taking(CustomTheme.colorPresets[5])
    w.theme = sky
    Fixture.tab("https://bank.example/login", title: "Bank", in: w)
    a.cookieStore.set("sid", "signed-in", domain: ".shop.example")
    try await visit(a, "https://a.example/read", "Read on A")
    try await a.start()
    await a.live.checkCookies()
    try await rounds(a)
    let key = try XCTUnwrap(keysA.load(account: account), "A made the account's key")
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, key.id)
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "account")?.fields["migrated"], "A sent everything sealed")
    let workspace = try XCTUnwrap(server.row(LiveSyncRecords.workspace, w.id.uuidString))
    XCTAssertTrue(isSealed(workspace.fields["title"]), "the workspace's name is sealed")
    XCTAssertTrue(isSealed(workspace.fields["theme"]), "the workspace's colors are sealed")
    XCTAssertNotNil(workspace.fields["order"] as? Double, "its order stays readable")
    let page = try XCTUnwrap(server.rows(LiveSyncRecords.page).first)
    XCTAssertTrue(isSealed(page.fields["url"]) && isSealed(page.fields["title"]), "the page's address and title are sealed")
    XCTAssertEqual(page.fields["workspace"] as? String, w.id.uuidString, "its membership stays readable")
    let visits = server.rows(LiveSyncRecords.visit)
    XCTAssertEqual(visits.count, 1)
    XCTAssertTrue(visits.allSatisfy { $0.id.hasPrefix("s/") && self.isSealed($0.fields["url"]) && $0.fields["time"] is Double },
                  "a visit: an opaque id, a sealed address, a readable time")
    let cookies = server.rows(LiveSyncRecords.cookies)
    XCTAssertFalse(cookies.isEmpty)
    XCTAssertTrue(cookies.allSatisfy { $0.id.hasPrefix("s/") && self.isSealed($0.fields[LiveCookies.field]) }, "\(cookies.map(\.id))")

    // B joins without the key: nothing of A's sealed shows, and nothing of B's goes up readable.
    let visitsFromB = OSAllocatedUnfairLock(initialState: Set<String>())
    server.beforePushChanges = { device, changes in
      guard device == "mac-b" else { return }
      let ids = changes.filter { $0["collection"] as? String == LiveSyncRecords.visit }.compactMap { $0["id"] as? String }
      visitsFromB.withLock { $0.formUnion(ids) }
    }
    Fixture.workspace("B's own", in: b.library)
    try await visit(b, "https://b.example/read", "Read on B")
    try await b.start()
    await b.live.checkCookies()
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertNil(b.workspace("Bank stuff"), "A's workspace doesn't show on B yet")
    XCTAssertNil(b.cookieStore.value("sid"))
    XCTAssertEqual(server.rows(LiveSyncRecords.visit).count, 1, "B's visit waits")
    XCTAssertEqual(server.rows(LiveSyncRecords.workspace).count, 1, "B's workspace waits")
    let noCode = await b.live.useRecoveryCode(RecoveryCode.generate().text)
    XCTAssertEqual(noCode, .noCode, "no code was made")

    // A makes a recovery code; B types it.
    let code = RecoveryCode.generate()
    let kept = await a.live.keepRecoveryCode(code)
    XCTAssertTrue(kept)
    XCTAssertNotNil(a.live.recoveryMade)
    try await rounds(b, 1)
    let wrong = await b.live.useRecoveryCode(RecoveryCode.generate().text)
    XCTAssertEqual(wrong, .wrongCode)
    let done = await b.live.useRecoveryCode(code.display.lowercased())
    XCTAssertEqual(done, .done)
    try await rounds(b)
    XCTAssertFalse(b.live.needsHistoryKey)
    XCTAssertEqual(b.workspace("Bank stuff")?.tabs.first?.url?.absoluteString, "https://bank.example/login", "A's workspace on B")
    XCTAssertEqual(b.workspace("Bank stuff")?.theme, sky, "the colors arrive with the key")
    XCTAssertEqual(b.cookieStore.value("sid"), "signed-in", "and A's cookies")
    let readOnA = try await urls(b, "https://a.example/read")
    XCTAssertEqual(readOnA, 1, "and A's visit")
    XCTAssertEqual(visitsFromB.withLock { $0.count }, 1, "B sends its own visit, not A's (which came sealed) back")
    XCTAssertEqual(server.rows(LiveSyncRecords.workspace).count, 2, "B's workspace went up")
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).allSatisfy { self.isSealed($0.fields["title"]) }, "sealed")
    try await rounds(a, 1)
    XCTAssertNotNil(a.workspace("B's own"), "and reached A")
    let readOnB = try await urls(a, "https://b.example/read")
    XCTAssertEqual(readOnB, 1)
  }

  /// What synced readable before the account was sealed stays readable on the server until the first Mac has sealed it
  /// again and the scrub empties the rest. A new Mac whose join waits for the key shows none of it meanwhile, its
  /// history included, until it's let in (Allow, the code, iCloud Keychain).
  func testANewMacWaitingForTheKeyTakesNothingLeftReadableFromBeforeTheAccountWasSealed() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    let w = Fixture.workspace("Bank stuff", in: a.library)
    Fixture.tab("https://bank.example/login", title: "Bank", in: w)
    try await a.start()
    try await visit(a, "https://a.example/read", "Read on A")
    try await rounds(a)
    XCTAssertTrue(server.rows(LiveSyncRecords.visit).contains { !$0.id.hasPrefix("s/") }, "A's visit went up readable")
    // A turns sealing on: its key goes up, and its pushes sealing what it has don't get through (it quit, or went
    // offline), so the readable copies stay.
    server.beforePushChanges = { device, changes in
      if device == "mac-a", changes.contains(where: { LiveSyncRecords.sealedFields[$0["collection"] as? String ?? ""] != nil }) {
        throw URLError(.networkConnectionLost)
      }
    }
    a.live.sealsHistory = true
    try await rounds(a, 2)
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "account"), "the account is sealed")
    XCTAssertTrue(server.rows(LiveSyncRecords.visit).contains { !$0.id.hasPrefix("s/") }, "a visit is still readable on the server")
    XCTAssertFalse(isSealed(server.row(LiveSyncRecords.workspace, w.id.uuidString)?.fields["title"]), "and the workspace's name")

    try await b.start()
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey)
    let readOnA = try await urls(b, "https://a.example/read")
    XCTAssertEqual(readOnA, 0, "A's visit isn't in B's history before B is let in")
    XCTAssertNil(b.workspace("Bank stuff"))
    XCTAssertNil(b.live.state.base["\(LiveSyncRecords.workspace)/\(w.id.uuidString)"], "nor kept in B's copy of the account's rows")
  }

  /// On an encrypted account, Restore a previous version is off on a Mac without the key: it can't rewind every Mac's
  /// sidebar (it couldn't read what it put back). The Mac with the key restores, naming its key to the server.
  func testRestoreIsOffOnAMacWithoutTheKey() async throws {
    Fixture.workspace("A's", in: a.library)
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertTrue(b.live.restoreNeedsKey)
    do {
      try await b.live.restoreVersion("any")
      XCTFail("refused")
    } catch {
      XCTAssertEqual(error as? LiveRestoreNeedsKey, LiveRestoreNeedsKey())
    }
    XCTAssertFalse(server.requests.contains("/v1/sync/versions/restore"), "nothing asked of the server")
    XCTAssertFalse(a.live.restoreNeedsKey, "A has the key")
  }

  /// B joined while the account was readable; A sealed it since, and what A made after went by B unopened. B is let in
  /// (the code), but the download that would bring all of it again fails half-way. The next sync tries it again, so A's
  /// sealed workspace comes, rather than never.
  func testADownloadForTheKeyThatFailsIsTriedAgain() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    Fixture.workspace("Before sealing", in: a.library)
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b)
    XCTAssertNotNil(b.workspace("Before sealing"))
    a.live.sealsHistory = true
    try await rounds(a)
    Fixture.workspace("Sealed later", in: a.library)
    try await rounds(a)
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertNil(b.workspace("Sealed later"))
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await rounds(a)
    try await rounds(b, 1)
    server.pullsBeforeFailing = 0
    let done = await b.live.useRecoveryCode(code.text)
    XCTAssertEqual(done, .done)
    server.pullsBeforeFailing = nil
    try await rounds(b)
    XCTAssertNotNil(b.workspace("Sealed later"), "A's sealed workspace came once the download went through")
  }

  /// Just after A's Reset account (the key kept) from a build whose reset names no key, before A has sent the key into
  /// the new epoch, a new Mac signs in to the account, switched on for encrypted sync. It doesn't make a key of its own:
  /// its join waits for A's, and A's key (with its recovery code and version history) stays the account's.
  func testANewMacJoiningJustAfterAResetWaitsForTheKeyRatherThanMakingOne() async throws {
    server.sealsAccount = true
    Fixture.workspace("A's", in: a.library)
    try await a.start()
    try await rounds(a)
    let key = try XCTUnwrap(a.live.accountKeyID)
    // A's Reset account goes through, naming no key (an older build's: the epoch waits for one); its pushes after it
    // don't (it went offline).
    a.live.resettingAccount()
    server.reset()
    server.beforePushChanges = { device, _ in if device == "mac-a" { throw URLError(.networkConnectionLost) } }
    try await rounds(a, 1)
    XCTAssertNil(server.row(LiveSyncRecords.syncKey, "account"), "the new epoch has no key yet")
    try await b.start()
    try await rounds(b)
    XCTAssertNil(server.row(LiveSyncRecords.syncKey, "account"), "B made no key")
    XCTAssertNil(try keysB.load(account: account))
    server.beforePushChanges = nil
    try await rounds(a)
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, key, "A's key is the account's")
    XCTAssertEqual(try keysA.load(account: account)?.id, key)
    try await rounds(b, 1)
    XCTAssertTrue(b.live.needsHistoryKey, "B asks for it")
  }

  // MARK: Favorites and pinned pages (sync format 1)

  /// A favorite and a pinned page on A.
  private func favoriteAndPinnedPage() -> (favorite: BrowserTab, page: BrowserTab) {
    let w = Fixture.workspace("Plans", in: a.library)
    let page = Fixture.tab("https://plan.example/next", title: "Plan", in: w)
    page.pinned = true
    page.pinnedURL = URL(string: "https://plan.example/private")
    let mail = BrowserTab(url: URL(string: "https://mail.example/inbox")!, title: "Mail")
    a.library.insertFavorite(mail, in: .shared)
    return (mail, page)
  }

  /// B types the recovery code A made, and syncs.
  private func bTakesTheCode() async throws {
    let code = RecoveryCode.generate()
    let kept = await a.live.keepRecoveryCode(code)
    XCTAssertTrue(kept)
    try await rounds(b, 1)
    let done = await b.live.useRecoveryCode(code.display)
    XCTAssertEqual(done, .done)
    try await rounds(b, 4)
  }

  /// A sealed account's favorite and a pinned page's address go up sealed under their names now (`favorite`,
  /// `pinnedUrl`), whether it's pinned stays readable, and both open on a second Mac with the key.
  func testASealedFavoriteAndAPinnedPagesAddressOpenOnASecondMac() async throws {
    let (mail, page) = favoriteAndPinnedPage()
    try await a.start()
    try await rounds(a)
    let row = try XCTUnwrap(server.row(LiveSyncRecords.favorite, mail.id.uuidString), "the favorite under favorite")
    XCTAssertTrue(isSealed(row.fields["url"]) && isSealed(row.fields["title"]), "its address and title are sealed")
    let pageRow = try XCTUnwrap(server.row(LiveSyncRecords.page, page.id.uuidString))
    XCTAssertTrue(isSealed(pageRow.fields["pinnedUrl"]), "the pinned address is sealed")
    XCTAssertEqual(pageRow.fields["pinned"] as? Bool, true, "whether it's pinned stays readable")
    XCTAssertTrue(server.rows(EarlierNames.favoriteCollection).isEmpty, "nothing under applet")
    XCTAssertTrue(server.readableSealedValues().isEmpty, "nothing readable: \(server.readableSealedValues())")

    try await b.start()
    try await bTakesTheCode()
    let there = try XCTUnwrap(b.library.allFavorites.first { $0.id == mail.id }, "the favorite on B")
    XCTAssertEqual(there.url?.absoluteString, "https://mail.example/inbox")
    XCTAssertEqual(there.title, "Mail")
    let pinned = try XCTUnwrap(b.library.allTabs.first { $0.id == page.id }, "the page on B")
    XCTAssertTrue(pinned.pinned)
    XCTAssertEqual(pinned.pinnedURL?.absoluteString, "https://plan.example/private", "pinned to its address")
  }

  /// A sealed account on a server from before format 1: A seals under the names before (`applet`, `lockedUrl`). Once the
  /// server knows format 1, a Mac without the key moves nothing (it can't seal what it moves); A moves the account,
  /// sealed again under the names now, and the Mac without the key has each item once when the code comes.
  func testASealedAccountMovesOnlyFromAMacWithTheKeyAndOpensOnTheOthers() async throws {
    onSyncFormat1()
    server.formatsKnown = nil
    let (mail, page) = favoriteAndPinnedPage()
    try await a.start()
    try await rounds(a)
    XCTAssertEqual(server.accountFormat, 0)
    XCTAssertTrue(server.rows(LiveSyncRecords.favorite).isEmpty)
    let old = try XCTUnwrap(server.row(EarlierNames.favoriteCollection, mail.id.uuidString), "the favorite under applet")
    XCTAssertTrue(isSealed(old.fields["url"]), "sealed under the names before")
    XCTAssertTrue(isSealed(server.row(LiveSyncRecords.page, page.id.uuidString)?.fields["lockedUrl"]), "the pinned address as lockedUrl, sealed")
    XCTAssertTrue(server.readableSealedValues().isEmpty)

    // B joins without the key; then the server learns format 1.
    try await b.start()
    try await rounds(b, 2)
    XCTAssertTrue(b.live.needsHistoryKey)
    server.formatsKnown = 1
    try await rounds(b, 3)
    XCTAssertEqual(b.live.state.wireFormat, 1, "B writes format 1 now")
    XCTAssertTrue(server.rows(LiveSyncRecords.favorite).isEmpty, "B, without the key, moves nothing")
    XCTAssertNil(server.row(EarlierNames.favoriteCollection, mail.id.uuidString)?.deletedAt, "nor deletes it under applet")

    // A moves it, sealed again; twice changes nothing.
    try await rounds(a)
    let moved = try XCTUnwrap(server.row(LiveSyncRecords.favorite, mail.id.uuidString), "moved")
    XCTAssertTrue(isSealed(moved.fields["url"]) && isSealed(moved.fields["title"]))
    XCTAssertNotNil(server.row(EarlierNames.favoriteCollection, mail.id.uuidString)?.deletedAt, "gone under applet")
    let pageRow = try XCTUnwrap(server.row(LiveSyncRecords.page, page.id.uuidString))
    XCTAssertTrue(isSealed(pageRow.fields["pinnedUrl"]))
    XCTAssertEqual(pageRow.fields["pinned"] as? Bool, true)
    XCTAssertTrue(server.readableSealedValues().isEmpty, "nothing readable: \(server.readableSealedValues())")
    XCTAssertEqual(server.accountFormat, 1)
    let seq = moved.seq
    try await rounds(a)
    XCTAssertEqual(server.row(LiveSyncRecords.favorite, mail.id.uuidString)?.seq, seq, "the move is done once")

    try await bTakesTheCode()
    XCTAssertEqual(b.library.allFavorites.filter { $0.id == mail.id }.count, 1, "B has the favorite once")
    XCTAssertEqual(b.library.allFavorites.first { $0.id == mail.id }?.url?.absoluteString, "https://mail.example/inbox")
    XCTAssertEqual(b.library.allTabs.first { $0.id == page.id }?.pinnedURL?.absoluteString, "https://plan.example/private")
    XCTAssertEqual(server.row(LiveSyncRecords.favorite, mail.id.uuidString)?.seq, seq, "and B's key moves nothing again")
    XCTAssertTrue(server.readableSealedValues().isEmpty)
  }

  // MARK: Turning it on from the app

  /// While the rollout is `manual` nothing is offered and the server refuses; past it, Settings' Turn on switches the
  /// account on, this Mac makes the key and seals what it has ("Encrypting…", then On), and another Mac waits for it.
  func testTurningOnFromTheAppIsOfferedPastManualAndSealsTheAccount() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    let w = Fixture.workspace("Bank stuff", in: a.library)
    Fixture.tab("https://bank.example/login", title: "Bank", in: w)
    try await a.start()
    try await rounds(a)
    XCTAssertEqual(a.live.encryption, DewAPIClient.EncryptionStatus(on: false, offer: false, nudge: false), "asked once caught up")
    XCTAssertNil(EncryptionOffer.row(a.live), "no row while it isn't offered")
    do {
      try await a.live.turnOnEncryption()
      XCTFail("refused while the rollout is manual")
    } catch {}
    try await rounds(a, 1)
    XCTAssertNil(server.row(LiveSyncRecords.syncKey, "account"), "and nothing sealed")
    XCTAssertFalse(a.live.encryptionOn)

    server.encryptionStage = "new"
    await a.live.refreshEncryption()
    XCTAssertEqual(EncryptionOffer.row(a.live), .off, "Turn on")
    try await a.live.turnOnEncryption()
    XCTAssertTrue(a.live.encryptionOn)
    XCTAssertTrue(server.sealsAccount, "the account is switched on")
    try await rounds(a, 1)
    let key = try XCTUnwrap(keysA.load(account: account), "this Mac made the account's key")
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, key.id)
    try await rounds(a)
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "account")?.fields["migrated"], "everything went up sealed")
    XCTAssertEqual(EncryptionOffer.row(a.live), .on)
    XCTAssertFalse(a.live.encrypting)
    XCTAssertTrue(isSealed(server.row(LiveSyncRecords.workspace, w.id.uuidString)?.fields["title"]))

    // The other Mac, never told: the account is sealed, so it's on there too, and it waits for the key.
    try await b.start()
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertEqual(EncryptionOffer.row(b.live), .on, "not Encrypting… on a Mac without the key")
  }

  /// The nudge: only once the server says so (every recent Mac seals), never once the account is on; again 14 days
  /// after a Not now, never after two.
  func testTheNudgeWaitsForOlderMacsAndComesBackOnceAfterNotNow() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    server.encryptionStage = "nudge"
    server.olderMacs = [1_792_900_000_000]
    try await a.start()
    try await rounds(a)
    let defaults = a.defaults
    let now = Date(timeIntervalSince1970: a.clock)
    XCTAssertEqual(a.live.encryption?.olderMacs.count, 1)
    XCTAssertFalse(EncryptionOffer.showsNudge(live: a.live, defaults: defaults, now: now), "an older Mac holds it back")

    server.olderMacs = []
    await a.live.refreshEncryption()
    XCTAssertTrue(EncryptionOffer.showsNudge(live: a.live, defaults: defaults, now: now))
    // An agent's Not now is refused: two would hide it for good.
    for _ in 0..<2 {
      let taken = await AgentInput.during { EncryptionOffer.nudgeNotNow(live: a.live, defaults: defaults, now: now) }
      XCTAssertFalse(taken)
    }
    XCTAssertEqual(AgentInput.refused, EncryptionOffer.agentNotNowRefusal)
    AgentInput.refused = nil
    XCTAssertTrue(EncryptionOffer.showsNudge(live: a.live, defaults: defaults, now: now), "still shown")
    EncryptionOffer.nudgeNotNow(live: a.live, defaults: defaults, now: now)
    XCTAssertFalse(EncryptionOffer.showsNudge(live: a.live, defaults: defaults, now: now.addingTimeInterval(13 * 86_400)))
    XCTAssertTrue(EncryptionOffer.showsNudge(live: a.live, defaults: defaults, now: now.addingTimeInterval(14 * 86_400)))
    EncryptionOffer.nudgeNotNow(live: a.live, defaults: defaults, now: now.addingTimeInterval(14 * 86_400))
    XCTAssertFalse(EncryptionOffer.showsNudge(live: a.live, defaults: defaults, now: now.addingTimeInterval(400 * 86_400)), "never after two")

    // Another Mac's account, off: shown there; turned on from it, gone.
    b.configureLive = { [keysB] live in live.keyStore = keysB }
    try await b.start()
    try await rounds(b)
    XCTAssertTrue(EncryptionOffer.showsNudge(live: b.live, defaults: b.defaults, now: now), "Not now is counted per Mac")
    try await b.live.turnOnEncryption()
    XCTAssertFalse(EncryptionOffer.showsNudge(live: b.live, defaults: b.defaults, now: now))
  }

  func testTheDialogNamesTheAccountsOlderMacs() {
    XCTAssertNil(EncryptionOffer.olderMacsLine([]))
    let one = EncryptionOffer.olderMacsLine([.init(lastSynced: 1_793_000_000_000)])
    XCTAssertTrue(one?.hasPrefix("A Mac that last synced on ") == true, one ?? "")
    XCTAssertTrue(one?.hasSuffix("runs an older Dew. It stops syncing until Dew updates.") == true, one ?? "")
    XCTAssertEqual(EncryptionOffer.olderMacsLine([.init(lastSynced: 2), .init(lastSynced: 1)]),
                   "2 of your Macs run an older Dew. They stop syncing until Dew updates.")
  }

  /// Shelves: rows synced readable
  /// before the account is sealed go up again sealed; then the server has only their place on Shelves readable, and a
  /// Mac with the key gets them back whole.
  func testShelvesSyncedBeforeSealingGoUpSealedAndComeBackWhole() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    let shelf = a.library.addShelf(title: "Bank stuff", icon: "🏦")
    let folder = try XCTUnwrap(a.library.addShelfFolder(title: "Statements", in: shelf.id))
    let saved = a.library.saveToUnsorted(url: URL(string: "https://bank.example/statements")!, title: "My statements")
    try await a.start()
    try await rounds(a)
    XCTAssertEqual(server.row(LiveSyncRecords.bookmark, saved.id)?.fields["url"] as? String, "https://bank.example/statements", "readable before")

    a.live.sealsHistory = true
    try await rounds(a, 6)
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "account")?.fields["migrated"], "A sealed everything it had")
    let rows = server.rows(LiveSyncRecords.bookmark).filter { $0.deletedAt == nil }
    XCTAssertGreaterThanOrEqual(rows.count, 3)
    for row in rows {
      for field in LiveSyncRecords.sealedFields[LiveSyncRecords.bookmark]! {
        let value = row.fields[field]
        XCTAssertTrue(value == nil || value is NSNull || isSealed(value), "\(row.id).\(field) isn't readable")
      }
      XCTAssertNotNil(row.fields["order"] as? Double, "its place stays readable")
      XCTAssertNotNil(row.fields["kind"] as? String)
    }
    XCTAssertEqual(server.row(LiveSyncRecords.bookmark, folder.id)?.fields["parent"] as? String, shelf.id, "and its parent")
    XCTAssertTrue(server.readableSealedValues().isEmpty, "nothing readable left: \(server.readableSealedValues())")

    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await b.start()
    try await rounds(b, 1)
    let done = await b.live.useRecoveryCode(code.display)
    XCTAssertEqual(done, .done)
    try await rounds(b, 4)
    XCTAssertEqual(b.library.shelfItems[saved.id]?.url?.absoluteString, "https://bank.example/statements", "B has the page")
    XCTAssertEqual(b.library.shelfItems[saved.id]?.title, "My statements")
    XCTAssertEqual(b.library.shelfItems[shelf.id]?.title, "Bank stuff", "the shelf's name")
    XCTAssertEqual(b.library.shelfItems[shelf.id]?.icon, "🏦")
    XCTAssertEqual(b.library.shelfItems[folder.id]?.title, "Statements", "the folder's")
  }

  /// A Mac without the key that has Shelves of its own (bookmarks imported before signing in) doesn't meet the account's
  /// Shelves while their rows are sealed to it: they meet once the key comes, with one of each.
  func testAKeylessMacsOwnShelvesMeetTheAccountsOnlyOnceItHasTheKey() async throws {
    let work = a.library.addShelf(title: "Work")
    _ = a.library.placePage(url: URL(string: "https://docs.example/plan")!, title: "Plan", in: work.id)
    _ = a.library.saveToUnsorted(url: URL(string: "https://kept.example/read")!, title: "Read later")
    try await a.start()
    try await rounds(a, 6)
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)

    // B imported the same bookmarks before signing in.
    let workB = b.library.addShelf(title: "Work")
    _ = b.library.placePage(url: URL(string: "https://docs.example/plan")!, title: "Plan", in: workB.id)
    _ = b.library.saveToUnsorted(url: URL(string: "https://kept.example/read")!, title: "Read later")
    try await b.start()
    try await rounds(b, 3)
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertFalse(b.live.state.shelvesJoined, "B doesn't meet the account's Shelves without the key")
    let done = await b.live.useRecoveryCode(code.display)
    XCTAssertEqual(done, .done)
    try await rounds(b, 4)
    XCTAssertTrue(b.live.state.shelvesJoined, "they meet once the key is here")
    XCTAssertEqual(b.library.shelfChildren(of: nil).filter { $0.title == "Work" }.count, 1, "one Work shelf")
    XCTAssertEqual(b.library.shelvedPages(for: URL(string: "https://docs.example/plan")!).count, 1, "one Plan")
    XCTAssertEqual(b.library.shelvedPages(for: URL(string: "https://kept.example/read")!).count, 1, "one Read later")
    try await rounds(a, 2)
    XCTAssertEqual(a.library.shelvedPages(for: URL(string: "https://docs.example/plan")!).count, 1, "and A has no second copy")
  }

  /// A push carries at most 500 changes, the key records counted: a recovery code made while the
  /// migration still has hundreds of records to send goes in a push of 500 with them, and everything drains. Before, the
  /// push had 501, the server refused it whole, and every sync after failed the same way.
  func testARecoveryCodeMadeMidMigrationKeepsThePushWithin500() async throws {
    let cap = 25
    a.live.maxChangesPerPush = cap
    server.maxChangesPerPush = cap
    let w = Fixture.workspace("Many", in: a.library)
    for i in 0..<60 { Fixture.tab("https://many.example/\(i)", title: "Page \(i)", in: w) }
    let code = RecoveryCode.generate()
    nonisolated(unsafe) let live = a.live
    let once = OSAllocatedUnfairLock(initialState: false)
    server.beforePushChanges = { _, changes in
      // At the first big push of sealed pages (the key confirmed), the person makes a recovery code.
      guard changes.filter({ $0["collection"] as? String == LiveSyncRecords.page }).count >= 20,
            once.withLock({ (done: inout Bool) -> Bool in defer { done = true }; return !done }) else { return }
      await MainActor.run { Task { _ = await live.keepRecoveryCode(code) } }
      for _ in 0..<200 where await MainActor.run(body: { !live.state.historyKeys.unsent.contains("recovery") }) {
        try await Task.sleep(for: .milliseconds(1))
      }
    }
    try await a.start()
    try await rounds(a, 6)
    XCTAssertLessThanOrEqual(server.mostChangesPushed, cap, "no push over the server's push limit")
    XCTAssertNil(a.live.lastError)
    XCTAssertFalse(a.live.state.hasPending, "everything drained")
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "recovery")?.fields["wrapped"], "the code's wrap went up")
    let pages = server.rows(LiveSyncRecords.page).filter { $0.deletedAt == nil }
    XCTAssertEqual(pages.count, 60)
    XCTAssertTrue(pages.allSatisfy { isSealed($0.fields["url"]) }, "every page sealed")
  }

  /// Without the key, sealed changes wait; the others are picked from what can go, so a Mac holding more than 500 sealed
  /// changes still sends its own unsealed ones.
  func testHeldSealedChangesDontKeepTheOthersBack() async throws {
    // B joined the account while it was readable; A seals it afterwards. (A Mac without the key that joins a sealed
    // account waits for the key before anything goes up: `testAMacWithoutTheKeyIsAskedTheJoinQuestionOnceItHasTheKey`.)
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b)
    a.live.sealsHistory = true
    try await rounds(a)
    try await rounds(b, 1)
    XCTAssertTrue(b.live.needsHistoryKey)
    let w = Fixture.workspace("B's many", in: b.library)
    for i in 0..<700 { Fixture.tab("https://b.example/\(i)", title: "B \(i)", in: w) }
    try await rounds(b, 2)
    let tip = try XCTUnwrap(Tip.allCases.first)
    b.tips.markSeen(tip, now: Date(timeIntervalSince1970: b.clock))
    try await rounds(b, 2)
    XCTAssertNil(b.live.lastError)
    XCTAssertEqual(server.row(LiveSyncRecords.tips, LiveSyncRecords.tipsID)?.device, "mac-b", "B's tips went up while its pages wait")
    XCTAssertEqual(server.rows(LiveSyncRecords.page).filter { $0.device == "mac-b" }.count, 0, "and its pages wait for the key")
  }

  func testWhatSyncedReadableIsSealedAgainOnceTheFirstMacSealsIt() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    let w = Fixture.workspace("Before", in: a.library)
    Fixture.tab("https://old.example/", title: "Old", in: w)
    a.cookieStore.set("sid", "1", domain: ".shop.example")
    try await visit(a, "https://old.example/", "Before")
    try await a.start()
    await a.live.checkCookies()
    try await rounds(a, 1)
    XCTAssertEqual(server.row(LiveSyncRecords.workspace, w.id.uuidString)?.fields["title"] as? String, "Before", "readable before")
    a.live.sealsHistory = true
    try await rounds(a)
    XCTAssertTrue(isSealed(server.row(LiveSyncRecords.workspace, w.id.uuidString)?.fields["title"]), "the name was sealed in place")
    XCTAssertTrue(server.rows(LiveSyncRecords.page).allSatisfy { self.isSealed($0.fields["url"]) })
    XCTAssertEqual(server.rows(LiveSyncRecords.visit).filter { $0.id.hasPrefix("s/") }.count, 1, "the visit again, under an opaque id")
    XCTAssertEqual(server.rows(LiveSyncRecords.cookies).filter { $0.id.hasPrefix("s/") }.count, 1, "and the cookie set")
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "account")?.fields["migrated"], "then migrated")
  }

  /// Turned on from a Mac with Cookies off (Workspaces & Pages on): the account's cookie sets go up again sealed all the
  /// same, as the server has them (nothing of this Mac's), and a set of its own held for the switch doesn't keep
  /// `migrated` back. Once Cookies is on there, the sets it sent again are written like any other Mac's, and its own goes.
  func testTurningOnFromAMacWithCookiesOffSealsTheAccountsCookieSetsAndFinishes() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    try await a.start()
    a.cookieStore.set("theme", "dark", domain: ".news.example")
    await a.live.checkCookies()
    a.sync.setAutoSync([.session], showNotification: false)
    b.cookieStore.set("sid", "signed-in", domain: ".shop.example")
    try await b.start()
    await b.live.checkCookies()
    try await rounds(b, 1)
    XCTAssertEqual(server.rows(LiveSyncRecords.cookies).map(\.id), ["personal/shop.example"], "B's set, readable")

    a.live.sealsHistory = true
    try await rounds(a, 5)
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "account")?.fields["migrated"], "migrated, with Cookies off")
    XCTAssertEqual(server.readableSealedValues(), [], "nothing readable left")
    let sets = server.rows(LiveSyncRecords.cookies)
    XCTAssertEqual(sets.count, 1, "B's set again; A's own waits for its switch: \(sets.map(\.id))")
    XCTAssertTrue(sets.allSatisfy { $0.id.hasPrefix("s/") && self.isSealed($0.fields[LiveCookies.field]) })
    XCTAssertNil(a.cookieStore.value("sid"), "nothing written here with Cookies off")

    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await rounds(a, 2)
    await a.live.checkCookies()
    try await rounds(a, 2)
    XCTAssertEqual(a.cookieStore.value("sid"), "signed-in", "B's set is written here, though A sent it again")
    XCTAssertEqual(server.rows(LiveSyncRecords.cookies).count, 2, "and A's own went up")
    XCTAssertEqual(server.readableSealedValues(), [])
  }

  func testReadableRowsInTheAnswerThatConfirmsTheKeyGoUpSealedBeforeTheScrub() async throws {
    // Another Mac's workspace, sent readable just before A's key reaches the server: it comes back in the very answer
    // that confirms A's key.
    let late = UUID().uuidString
    let box = OnceFlag()
    let server = self.server!
    let at = a.clock * 1000 - 1000
    let injected = Captured()
    server.beforePushChanges = { device, changes in
      guard device == "mac-a", !box.isSet, changes.contains(where: FakeLiveServer.isAccountKey) else { return }
      box.set()
      server.inject(LiveSyncRecords.workspace, late, device: "mac-old", create: true, fields: ["title": "Late", "order": 9.0], at: at)
      injected.text = server.row(LiveSyncRecords.workspace, late).map { "\($0.fields) seq \($0.seq)" } ?? "none"
    }
    try await a.start()
    try await rounds(a)
    XCTAssertTrue(box.isSet)
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "account")?.fields["migrated"], "then migrated")
    let row = server.row(LiveSyncRecords.workspace, late)
    XCTAssertTrue(isSealed(row?.fields["title"]), """
      sent again, sealed, before the scrub: \(row.map { "\($0.fields) \($0.times) seq \($0.seq) by \($0.device)" } ?? "no row"); \
      key row \(server.row(LiveSyncRecords.syncKey, "account").map { "\($0.fields) seq \($0.seq)" } ?? "none"); requests \(server.requests.count); injected \(injected.text)
      """)
    XCTAssertEqual(a.workspace("Late")?.id.uuidString, late)
    XCTAssertEqual(server.readableSealedValues(), [], "nothing readable left")
  }

  func testARecordResealedBeforeItAppliesKeepsTheServersFieldsWhenItDoes() async throws {
    // Another Mac's page, readable, in the answer that confirms A's key, in a workspace A doesn't have yet: it can't
    // apply, and is resealed while it waits.
    let wsID = UUID()
    let pageID = UUID().uuidString
    let box = OnceFlag()
    let server = self.server!
    let at = a.clock * 1000 - 1000
    server.beforePushChanges = { device, changes in
      guard device == "mac-a", !box.isSet, changes.contains(where: FakeLiveServer.isAccountKey) else { return }
      box.set()
      server.inject(LiveSyncRecords.page, pageID, device: "mac-old", create: true,
                    fields: ["workspace": wsID.uuidString, "url": "https://late.example/", "title": "Server title", "order": 1.0], at: at)
    }
    try await a.start()
    try await rounds(a, 1)
    XCTAssertTrue(box.isSet)
    XCTAssertNil(a.page("Server title"), "not applied yet: its workspace isn't here")
    // Offline, so the reseal's push is held; the workspace turns up here and the page applies.
    server.offline = true
    try await rounds(a, 2)
    Fixture.workspace("Late home", in: a.library, id: wsID)
    try await rounds(a, 2)
    XCTAssertEqual(a.page("Server title")?.id.uuidString, pageID, "applied with the server's title")
    XCTAssertEqual(a.page("Server title")?.url?.absoluteString, "https://late.example/")
    server.offline = false
    try await rounds(a)
    XCTAssertTrue(isSealed(server.row(LiveSyncRecords.page, pageID)?.fields["title"]), "the title went up sealed")
    XCTAssertEqual(a.page("Server title")?.id.uuidString, pageID, "and stays")
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "account")?.fields["migrated"], "then migrated")
    XCTAssertEqual(server.readableSealedValues(), [])
  }

  /// Drawn symbols kept sealed by a build that didn't know them: once this build learns them, a row sealed with the
  /// account's key opens and applies, and the kept copy is plain; one sealed with another key waits.
  func testSymbolsAnOlderBuildKeptSealedOpenWithTheAccountsKey() async throws {
    try await a.start()
    try await rounds(a)
    let key = try XCTUnwrap(keysA.load(account: account))
    let other = SyncKey.random(account: account)
    let ring = #"<svg viewBox="0 0 120 120"><circle cx="60" cy="60" r="40" fill="none" stroke="black"/></svg>"#
    let mine = UUID(), theirs = UUID()
    func row(_ id: UUID, _ with: SyncKey) -> LiveSyncState.Base {
      let k = LiveRecordKey(LiveSyncRecords.symbol, id.uuidString)
      func seal(_ field: String, _ text: String) -> LiveValue {
        .string(with.seal(.string(text), collection: k.collection, id: k.id, field: field))
      }
      return LiveSyncState.Base(fields: ["name": seal("name", "Teapot"), "svg": seal("svg", ring), "format": .number(1), "by": .string(DrawnSymbol.agentMaker)],
                                times: ["name": 100, "svg": 100, "format": 100, "by": 100], deletedAt: nil, device: "mac-old")
    }
    let kMine = LiveRecordKey(LiveSyncRecords.symbol, mine.uuidString).string
    let kTheirs = LiveRecordKey(LiveSyncRecords.symbol, theirs.uuidString).string
    a.live.ledger?.mutate { state -> Set<String> in
      state.base[kMine] = row(mine, key)
      state.base[kTheirs] = row(theirs, other)
      state.unapplied.formUnion([kMine, kTheirs])
      return [kMine, kTheirs]
    }
    try await rounds(a, 1)
    let symbol = try XCTUnwrap(a.library.drawnSymbol(withID: mine), "opened with the account's key and applied")
    XCTAssertEqual(symbol.name, "Teapot")
    XCTAssertEqual(symbol.svg, ring)
    let state = try XCTUnwrap(a.live.ledger?.state)
    XCTAssertEqual(state.base[kMine]?.fields["name"], .string("Teapot"), "the kept copy is plain")
    XCTAssertEqual(state.base[kMine]?.fields["svg"], .string(ring))
    XCTAssertFalse(state.unapplied.contains(kMine))
    XCTAssertNil(a.library.drawnSymbol(withID: theirs), "sealed with another key: not applied")
    XCTAssertTrue(state.unapplied.contains(kTheirs), "it waits")
    XCTAssertTrue(state.base[kTheirs]?.fields["name"].map(SyncKey.isSealed) == true, "still sealed")
  }

  func testAnotherMacsRenameJustBeforeTheKeyIsntUndoneByTheMigration() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    let w = Fixture.workspace("Old name", in: a.library)
    try await a.start()
    try await rounds(a, 1)
    let id = w.id.uuidString
    XCTAssertEqual(server.row(LiveSyncRecords.workspace, id)?.fields["title"] as? String, "Old name")
    // A turns sealing on; another Mac renames the workspace a second before A's key is made, and A hasn't pulled it:
    // it comes in the very answer that confirms A's key.
    a.live.sealsHistory = true
    let box = OnceFlag()
    let server = self.server!
    let renamedAt = (a.clock + 1) * 1000 - 1000
    server.beforePushChanges = { device, changes in
      guard device == "mac-a", !box.isSet, changes.contains(where: FakeLiveServer.isAccountKey) else { return }
      box.set()
      server.inject(LiveSyncRecords.workspace, id, device: "mac-c", fields: ["title": "New name"], at: renamedAt)
    }
    try await rounds(a)
    XCTAssertTrue(box.isSet)
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "account")?.fields["migrated"], "migrated")
    XCTAssertTrue(isSealed(server.row(LiveSyncRecords.workspace, id)?.fields["title"]), "sealed")
    XCTAssertEqual(a.workspace("New name")?.id, w.id, "the rename stands")
    XCTAssertEqual(server.readableSealedValues(), [])
    try await b.start()
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await rounds(b, 1)
    _ = await b.live.useRecoveryCode(code.text)
    try await rounds(b)
    XCTAssertEqual(b.workspace("New name")?.id, w.id, "and opens as the new name on another Mac")
  }

  func testAFieldTheScrubEmptiedKeepsItsValueOnAMacThatHasIt() async throws {
    // B joined while the account was readable; A seals it afterwards.
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b)
    a.live.sealsHistory = true
    try await rounds(a)
    // A readable workspace that reached the server around the migration (an older build's), which B, without the
    // key, took in.
    let id = UUID().uuidString
    server.inject(LiveSyncRecords.workspace, id, device: "mac-old", create: true, fields: ["title": "Kept here", "order": 5.0])
    try await rounds(b, 1)
    XCTAssertEqual(b.workspace("Kept here")?.id.uuidString, id)
    // The scrub empties it on the server; the emptied row reaches B, which keeps its value.
    server.scrubNow()
    XCTAssertTrue(server.row(LiveSyncRecords.workspace, id)?.fields["title"] is NSNull)
    try await rounds(b)
    XCTAssertEqual(b.workspace("Kept here")?.id.uuidString, id, "B keeps the name the scrub emptied")
    // With the code, B sends it up sealed.
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await rounds(b, 1)
    _ = await b.live.useRecoveryCode(code.text)
    try await rounds(b)
    XCTAssertTrue(isSealed(server.row(LiveSyncRecords.workspace, id)?.fields["title"]), "and seals it once it has the key")
    try await rounds(a)
    XCTAssertEqual(a.workspace("Kept here")?.id.uuidString, id, "which reaches A")
  }

  func testAKeyKeptButNeverPublishedIsPublishedAfterARelaunch() async throws {
    // The Keychain kept the key but the Mac quit before noting it (here: the save reports a failure after saving).
    let store = SaveThenFailKeyStore()
    a.configureLive = { live in live.keyStore = store; live.sealsHistory = true }
    Fixture.workspace("Held", in: a.library)
    try await a.start()
    try await rounds(a, 2)
    XCTAssertNil(server.row(LiveSyncRecords.syncKey, "account"), "no key published")
    let kept = try XCTUnwrap(store.load(account: account))
    store.failing = false
    let saves = store.saves
    try await a.relaunch()
    try await rounds(a)
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, kept.id, "the kept key, published")
    XCTAssertEqual(store.saves, saves, "no other key made")
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).allSatisfy { self.isSealed($0.fields["title"]) }, "sync isn't wedged")
  }

  /// Reset account on a Mac without the account's key (one Reset account, its "Also make a new key"
  /// on and locked there) makes a new key, even with sealing off on that Mac; the Mac with the old one sets it aside
  /// and asks.
  func testAResetFromAMacWithoutTheKeyMakesANewOne() async throws {
    Fixture.workspace("A's", in: a.library)
    try await a.start()
    try await rounds(a)
    let old = try XCTUnwrap(a.live.accountKeyID)
    b.configureLive = { [keysB] live in live.keyStore = keysB; live.sealsHistory = false }
    let w = Fixture.workspace("B's", in: b.library)
    try await b.start()
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey)

    try await b.live.resetAccount(newKey: false)
    try await rounds(b)
    let new = try XCTUnwrap(b.live.accountKeyID, "a new key: B had none to keep")
    XCTAssertNotEqual(new, old)
    XCTAssertTrue(b.live.hasHistoryKey)
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, new)
    XCTAssertTrue(isSealed(server.row(LiveSyncRecords.workspace, w.id.uuidString)?.fields["title"]), "the new epoch is sealed")

    try await rounds(a)
    XCTAssertTrue(a.live.needsHistoryKey, "A's key was the old one")
    XCTAssertNil(try keysA.load(account: account), "and A doesn't use it")
    XCTAssertEqual(server.readableSealedValues(), [])
  }

  /// A sealed account's new epoch that no Mac has sent its key to yet. Reset account there, from a Mac that
  /// never had the key (and doesn't seal on its own), makes one (its dialog: on and locked), rather than leave the account
  /// keyless until some Mac sends one.
  func testAResetInASealedAccountsKeylessEpochMakesAKey() async throws {
    Fixture.workspace("A's", in: a.library)
    try await a.start()
    try await rounds(a)
    server.reset()
    b.configureLive = { [keysB] live in live.keyStore = keysB; live.sealsHistory = false }
    try await b.start()
    try await rounds(b)
    XCTAssertNil(b.live.accountKeyID, "no key row in the new epoch")
    XCTAssertEqual(b.live.resetKeepsKey, false, "sealed, and no key here to keep: the dialog's switch on and locked")
    try await b.live.resetAccount(newKey: false)
    try await rounds(b)
    let key = try XCTUnwrap(b.live.accountKeyID, "a key made")
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, key)
    XCTAssertTrue(b.live.hasHistoryKey)
  }

  /// A plain Reset account keeps a sealed account's key: the resetting Mac sends the same key and
  /// recovery wrap into the new epoch, the other Mac carries on with no approval, and the recovery code still opens it.
  func testAPlainResetKeepsTheKeyAndTheRecoveryCode() async throws {
    Fixture.workspace("A's", in: a.library)
    try await visit(a, "https://a.example/", "A")
    try await a.start()
    try await rounds(a)
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await rounds(a)
    try await b.start()
    try await rounds(b, 1)
    _ = await b.live.useRecoveryCode(code.text)
    try await rounds(b)
    let old = try XCTUnwrap(a.live.accountKeyID)
    XCTAssertFalse(b.live.needsHistoryKey)
    XCTAssertEqual(a.live.resetKeepsKey, true, "the dialog's switch off: the key is kept")

    try await a.live.resetAccount(newKey: false)
    try await rounds(a)
    XCTAssertEqual(server.epoch, 1, "Reset account's new epoch")
    XCTAssertEqual(a.live.accountKeyID, old, "the same key")
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, old)
    let wrapped = try XCTUnwrap(server.row(LiveSyncRecords.syncKey, "recovery")?.fields["wrapped"] as? String, "the wrap, sent again")
    XCTAssertEqual(code.unwrap(wrapped, keyID: old, account: account)?.id, old, "the recovery code still opens it")
    XCTAssertNotNil(a.live.recoveryMade, "no new code to make")
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).allSatisfy { self.isSealed($0.fields["title"]) })
    XCTAssertTrue(server.rows(LiveSyncRecords.visit).contains { self.isSealed($0.fields["url"]) }, "A's history went up again, sealed")

    try await rounds(b)
    XCTAssertFalse(b.live.needsHistoryKey, "B carries on: no approval")
    XCTAssertEqual(try keysB.load(account: account)?.id, old)
    XCTAssertTrue(server.rows(SyncJoin.collection).isEmpty, "nobody asked")
    XCTAssertNotNil(b.workspace("A's"), "B reads the new epoch")
    XCTAssertEqual(server.readableSealedValues(), [])
  }

  /// A plain Reset account names the key it keeps, and the server carries it (and its recovery wrap) into the new epoch
  /// with the reset: the other Macs carry on in it with no approval even if the Mac that reset never syncs again (it
  /// quit, or turned sync off), rather than holding their sealed changes until it does.
  func testAPlainResetsKeyIsTheNewEpochsEvenIfItsMacNeverSyncsAgain() async throws {
    try await a.start()
    try await rounds(a)
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await rounds(a)
    try await b.start()
    try await rounds(b, 1)
    _ = await b.live.useRecoveryCode(code.text)
    try await rounds(b)
    let old = try XCTUnwrap(a.live.accountKeyID)

    try await a.live.resetAccount(newKey: false)
    // A never syncs again.
    XCTAssertEqual(server.epoch, 1)
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, old, "the kept key, with the reset")
    let wrapped = try XCTUnwrap(server.row(LiveSyncRecords.syncKey, "recovery")?.fields["wrapped"] as? String, "and its recovery wrap")
    XCTAssertEqual(code.unwrap(wrapped, keyID: old, account: account)?.id, old)
    Fixture.workspace("B's after", in: b.library)
    try await rounds(b)
    XCTAssertFalse(b.live.needsHistoryKey, "B carries on: no approval")
    XCTAssertEqual(try keysB.load(account: account)?.id, old)
    XCTAssertTrue(server.rows(SyncJoin.collection).isEmpty, "nobody asked")
    let after = server.rows(LiveSyncRecords.workspace)
    XCTAssertFalse(after.isEmpty, "B's workspaces went up into the new epoch")
    XCTAssertTrue(after.allSatisfy { self.isSealed($0.fields["title"]) })
    XCTAssertEqual(server.readableSealedValues(), [])
  }

  /// Version history's restore answer carries a now-private workspace's pages, folders and dividers as the version has
  /// them: sealed. The Mac restoring opens them before adding them back; one without the key adds none (never sealed text).
  func testARestoresAddBackOpensSealedPagesAndAMacWithoutTheKeyAddsNone() async throws {
    Fixture.workspace("Work", in: a.library)
    let secretA = Fixture.workspace("Secret", in: a.library)
    secretA.isPrivate = true
    try await a.start()
    try await rounds(a)
    let key = try XCTUnwrap(keysA.load(account: account))
    let folder = UUID(), page = UUID()
    func sealed(_ collection: String, _ id: UUID, _ field: String, _ text: String) -> LiveValue {
      .string(key.seal(.string(text), collection: collection, id: id.uuidString, field: field))
    }
    func records(in ws: Workspace) -> [LiveRestoreResult.Record] {
      [.init(collection: "folder", id: folder.uuidString, fields: ["workspace": LiveValue(ws.id), "name": sealed("folder", folder, "name", "Taxes")]),
       .init(collection: "page", id: page.uuidString, fields: ["workspace": LiveValue(ws.id), "order": .number(1), "folder": LiveValue(folder),
                                                                 "url": sealed("page", page, "url", "https://bank.example/"),
                                                                 "title": sealed("page", page, "title", "Bank")])]
    }
    // The restore itself goes through on the sealed account (this build says it seals; an older Dew gets 426).
    let restored = try await a.live.restoreVersion(server.snapshot())
    XCTAssertGreaterThanOrEqual(restored.workspaces, 1)
    XCTAssertEqual(a.live.addBack(records(in: secretA)), 2, "the folder and the page")
    let back = try XCTUnwrap(secretA.tabs.first { $0.id == page })
    XCTAssertEqual(back.url?.absoluteString, "https://bank.example/")
    XCTAssertEqual(back.title, "Bank")
    XCTAssertEqual(secretA.folder(withID: folder)?.name, "Taxes")

    let secretB = Fixture.workspace("Secret", in: b.library)
    secretB.isPrivate = true
    try await b.start()
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertEqual(b.live.addBack(records(in: secretB)), 0)
    XCTAssertTrue(secretB.tabs.isEmpty)
    XCTAssertNil(secretB.folder(withID: folder), "nothing sealed is shown")
  }

  /// A Mac without the key joining a sealed account can't see its sidebar, so the join question
  /// would count nothing and the join would combine without asking. It waits for the key, then asks with the account's
  /// session counted; nothing of this Mac's goes up meanwhile.
  func testAMacWithoutTheKeyIsAskedTheJoinQuestionOnceItHasTheKey() async throws {
    Fixture.workspace("A's", in: a.library)
    try await a.start()
    try await rounds(a)
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await rounds(a, 1)
    let asked = JoinAsks()
    b.configureLive = { [keysB] live in
      live.keyStore = keysB
      live.asksJoin = { asked.questions.append($0) }
    }
    Fixture.workspace("B's own", in: b.library)
    try await b.start()
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertTrue(b.live.state.joining, "the join waits for the key")
    XCTAssertTrue(asked.questions.compactMap { $0 }.isEmpty, "no question on an account it can't see")
    XCTAssertEqual(server.rows(LiveSyncRecords.workspace).count, 1, "nothing of B's went up")
    let done = await b.live.useRecoveryCode(code.text)
    XCTAssertEqual(done, .done)
    try await rounds(b)
    let question = try XCTUnwrap(asked.questions.compactMap { $0 }.last, "asked once it has the key")
    XCTAssertEqual(question.account.workspaces, 1, "the account's session counted")
  }

  /// History cleared on a Mac whose join of a sealed account waits for the key: the join starts over once the key
  /// comes (its state made new again), and the clear still goes up once. The account's older visit goes on both Macs,
  /// and a visit made after the clear stays.
  func testAHistoryClearMadeWhileAJoinWaitsForTheKeyStillGoes() async throws {
    let old = URL(string: "https://cleared.example/")!, later = URL(string: "https://later.example/")!
    _ = try await a.history.recordVisit(.init(url: old, title: "Old", visitTime: Date(timeIntervalSince1970: a.clock - 3_600)))
    try await a.start()
    a.live.visitRecorded()
    try await rounds(a)
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await rounds(a, 1)
    b.clock = a.clock + 10
    try await b.start()
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertTrue(b.live.state.joining, "the join waits for the key")
    try await b.history.clear()
    b.live.historyCleared(since: nil)
    let done = await b.live.useRecoveryCode(code.text)
    XCTAssertEqual(done, .done)
    try await rounds(b)
    try await rounds(a)
    b.clock = max(a.clock, b.clock) + 10
    _ = try await b.history.recordVisit(.init(url: later, title: "Later", visitTime: Date(timeIntervalSince1970: b.clock)))
    b.live.visitRecorded()
    try await rounds(b)
    try await rounds(a)
    let clears = server.rows(LiveSyncRecords.historyClear).filter { $0.device == "mac-b" && $0.deletedAt == nil }
    XCTAssertEqual(clears.count, 1, "the clear went up once")
    let oldOnB = try await b.history.visits(for: old).count
    XCTAssertEqual(oldOnB, 0, "the cleared visit isn't on B")
    let oldOnA = try await a.history.visits(for: old).count
    XCTAssertEqual(oldOnA, 0, "nor on A")
    let laterOnB = try await b.history.visits(for: later).count
    XCTAssertEqual(laterOnB, 1, "the later visit stays on B")
    let laterOnA = try await a.history.visits(for: later).count
    XCTAssertEqual(laterOnA, 1, "and reaches A")
  }

  /// Another Mac seals the account while this Mac's readable changes are on their way. The
  /// server refuses them; they're kept (not dropped) and this Mac's visit stays unsynced, and both go up sealed once
  /// this Mac has the key.
  func testReadableChangesRefusedWhenAnotherMacSealsMidPushGoUpSealedWithTheKey() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    b.configureLive = { [keysB] live in live.keyStore = keysB; live.sealsHistory = true }
    let w = Fixture.workspace("Plain", in: a.library)
    try await a.start()
    try await rounds(a)
    w.title = "Renamed"
    try await visit(a, "https://a.example/kept", "Kept")
    let once = OnceFlag()
    let b = self.b!
    server.beforePushChanges = { device, changes in
      guard device == "mac-a", !once.isSet, !changes.isEmpty else { return }
      once.set()
      // B joins and seals the account before A's push lands.
      try await b.start()
      for _ in 0..<3 { try await b.round() }
    }
    try await rounds(a)
    XCTAssertTrue(once.isSet)
    XCTAssertTrue(a.live.needsHistoryKey)
    XCTAssertNotNil(a.live.state.pending[LiveRecordKey(LiveSyncRecords.workspace, w.id.uuidString).string], "A's rename kept, not dropped")
    let code = RecoveryCode.generate()
    _ = await b.live.keepRecoveryCode(code)
    try await rounds(a, 1)
    _ = await a.live.useRecoveryCode(code.text)
    try await rounds(a)
    try await rounds(b)
    XCTAssertEqual(b.workspace("Renamed")?.id, w.id, "the rename went up sealed")
    let keptOnB = try await urls(b, "https://a.example/kept")
    XCTAssertEqual(keptOnB, 1, "and the visit")
    XCTAssertEqual(server.readableSealedValues(), [])
  }

  /// Only a visit refused because the account was sealed meanwhile waits for the key. One the
  /// server refuses for good (too large) is marked synced as before, not sent again at every sync.
  func testAVisitRefusedForGoodIsntSentAgain() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    try await a.start()
    try await rounds(a, 1)
    try await visit(a, "https://a.example/" + String(repeating: "x", count: 30_000), "Huge")
    try await rounds(a)
    let left = try await a.history.unsyncedVisits(since: .distantPast, limit: 10)
    XCTAssertTrue(left.isEmpty, "the refused visit isn't kept to be sent again: \(left.count)")
  }

  // MARK: iCloud Keychain's copy

  private func withICloud(_ cloud: MemoryICloudKeychain) {
    keysA.iCloud = cloud
    keysB.iCloud = cloud
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = true }
    b.configureLive = { [keysB] live in live.keyStore = keysB }
  }

  /// The Mac that seals writes the key there once the server has it; a new Mac takes it with no Allow and no code.
  func testTheKeyGoesToICloudKeychainAndANewMacTakesItSilently() async throws {
    let cloud = MemoryICloudKeychain()
    withICloud(cloud)
    Fixture.workspace("A's", in: a.library)
    try await a.start()
    try await rounds(a)
    let key = try XCTUnwrap(a.live.accountKeyID)
    XCTAssertEqual(cloud.load(account)?.id, key, "written once confirmed")
    // A's work after it sealed: rows after the key's.
    let later = Fixture.workspace("A's later", in: a.library)
    for n in 0..<4 { Fixture.tab("https://example.com/\(n)", title: "Page \(n)", in: later) }
    try await rounds(a)
    // B's join downloads a row a page: the key's record comes before the rest, and iCloud Keychain is looked at only
    // once they're all in. Meanwhile B needs the key but isn't waiting for it (its setup shows no wait's step).
    @MainActor final class Seen { var needed = false, waited = false }
    let seen = Seen()
    server.pullPageLimit = 1
    let mac = b!
    server.beforePull = {
      await Task { @MainActor in
        if mac.live.needsHistoryKey { seen.needed = true }
        if mac.live.waitsForKey { seen.waited = true }
      }.value
    }
    try await b.start()
    server.beforePull = nil
    server.pullPageLimit = nil
    XCTAssertTrue(seen.needed, "the key's record came before the download's end")
    XCTAssertFalse(seen.waited, "never waiting for the key: iCloud Keychain had it")
    XCTAssertFalse(b.live.needsHistoryKey, "B took it in its first sync, as its join found the account sealed")
    XCTAssertNil(server.row(SyncJoin.collection, "mac-b"), "without asking the other Macs (no card, no notification there)")
    try await rounds(b)
    XCTAssertFalse(b.live.needsHistoryKey, "B took it")
    XCTAssertEqual(try keysB.load(account: account)?.id, key, "kept as B's own")
    XCTAssertNotNil(b.workspace("A's"), "and reads the account")
    XCTAssertEqual(cloud.writes.count, 1, "nothing written again")
  }

  /// Site Search keywords and built-ins turned off on a sealed account: the address and `off` sealed, the keyword under an
  /// opaque id, and whole on the other Mac. An older build kept the rows it took in under those ids, sealed (it didn't
  /// know to open them): once it updates, they're opened (a removal by this Mac's own keyword's id, a built-in turned on
  /// again by the built-ins') and met as at a first meeting, its own staying, not left waiting beside them. One that
  /// never opens (sealed under another key) doesn't hold that meeting open: after it, the later edit wins on both Macs.
  func testSealedKeywordsAnOlderBuildTookInOpenOnceItUpdates() async throws {
    let cloud = MemoryICloudKeychain()
    withICloud(cloud)
    a.shortcuts.settings.settings.setSiteSearch(keyword: "bank", address: "https://bank.example/search?q=%s")
    a.shortcuts.settings.settings.setSiteSearch(keyword: "mail", address: "https://mail.example/search?q=%s")
    a.shortcuts.settings.settings.setBuiltInSiteSearch(keyword: "yt", on: false)
    a.shortcuts.settings.settings.setBuiltInSiteSearch(keyword: "bing", on: false)
    try await a.start()
    try await rounds(a)
    XCTAssertEqual(server.rows(LiveSyncRecords.siteSearch).count, 2)
    XCTAssertTrue(server.rows(LiveSyncRecords.siteSearch).allSatisfy { $0.id.hasPrefix("s/") && isSealed($0.fields["address"]) })
    XCTAssertEqual(server.rows(LiveSyncRecords.siteSearchOff).count, 2)
    XCTAssertTrue(server.rows(LiveSyncRecords.siteSearchOff).allSatisfy { $0.id.hasPrefix("s/") && isSealed($0.fields["off"]) })
    b.olderBuild = true
    try await b.relaunch()
    try await b.start()
    try await rounds(b)
    XCTAssertFalse(b.live.needsHistoryKey)
    a.shortcuts.settings.settings.removeSiteSearch(keyword: "bank")
    a.shortcuts.settings.settings.setBuiltInSiteSearch(keyword: "bing", on: true)
    // Noted now, as live sync's observer does a moment later (no wait).
    a.library.changeLog.touchSetting(LiveSyncRecords.commandsSetting)
    try await rounds(a, 1)
    try await rounds(b, 1)
    // B's own, saved while its older build didn't sync them.
    b.shortcuts.settings.settings.setSiteSearch(keyword: "bank", address: "https://bank.example/search?q=%s")
    b.shortcuts.settings.settings.setSiteSearch(keyword: "jira", address: "https://jira.example/search?q=%s")
    b.shortcuts.settings.settings.setBuiltInSiteSearch(keyword: "bing", on: false)
    b.shortcuts.settings.settings.setBuiltInSiteSearch(keyword: "imdb", on: false)
    // What that build kept: the server's rows as they are.
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let fromServer = try (server.rows(LiveSyncRecords.siteSearch) + server.rows(LiveSyncRecords.siteSearchOff)).map { row -> LiveRecordRow in
      let base = LiveSyncState.Base(fields: row.fields.compactMapValues { ($0 as? String).map(LiveValue.string) }, times: row.times,
                                    deletedAt: row.deletedAt, device: row.device)
      return LiveRecordRow(key: "\(row.collection)/\(row.id)", base: String(decoding: try encoder.encode(base), as: UTF8.self), pending: nil,
                           held: nil, unapplied: false, shown: nil)
    }
    XCTAssertEqual(fromServer.count, 4)
    let unopenable = "sitesearch/s/" + String(repeating: "A", count: 22)
    let sealedElsewhere = LiveSyncState.Base(fields: ["address": .string("e1.BBBBBBBBBBBBBBBB.AAAA")], times: ["address": 1], deletedAt: nil,
                                             device: "mac-old")
    let learned = fromServer + [LiveRecordRow(key: unopenable, base: String(decoding: try encoder.encode(sealedElsewhere), as: UTF8.self),
                                              pending: nil, held: nil, unapplied: false, shown: nil)]
    try await b.database.writer.write { db in
      try db.execute(sql: "DELETE FROM liveRecord WHERE \(AppDatabase.siteSearchRecordKeys)")
      for row in learned { try row.insert(db) }
    }

    b.olderBuild = false
    try await b.database.writer.write { try AppDatabase.applyLearnedRecords($0, keys: AppDatabase.siteSearchRecordKeys) }
    try await b.relaunch()
    try await rounds(b)
    try await rounds(a, 1)
    let account = ["bank": "https://bank.example/search?q=%s", "mail": "https://mail.example/search?q=%s", "jira": "https://jira.example/search?q=%s"]
    XCTAssertEqual(b.shortcuts.settings.settings.siteSearchShortcuts, account, "B's bank stays over the account's removal")
    XCTAssertEqual(a.shortcuts.settings.settings.siteSearchShortcuts, account)
    XCTAssertEqual(b.shortcuts.settings.settings.siteSearchOff, ["yt", "bing", "imdb"], "the account's yt, B's bing (over its turning on) and imdb")
    XCTAssertEqual(a.shortcuts.settings.settings.siteSearchOff, ["yt", "bing", "imdb"])
    XCTAssertTrue(b.live.state.siteSearchJoined, "met, though one row never opens")
    XCTAssertEqual(b.live.state.unapplied.filter { $0.hasPrefix("sitesearch") }, [unopenable])
    XCTAssertEqual(server.rows(LiveSyncRecords.siteSearch).filter { $0.deletedAt == nil }.count, 3, "bank, back over its removal")

    // Met: A's later edit of a keyword B has wins on B, and the two agree.
    a.clock = max(a.clock, b.clock) + 60
    XCTAssertNil(a.shortcuts.settings.settings.setSiteSearch(keyword: "mail", address: "https://mail.example/find?q=%s", replacing: "mail"))
    a.library.changeLog.touchSetting(LiveSyncRecords.commandsSetting)
    try await rounds(a, 1)
    b.clock = a.clock + 60
    try await rounds(b)
    try await rounds(a, 1)
    XCTAssertEqual(b.shortcuts.settings.settings.siteSearchShortcuts["mail"], "https://mail.example/find?q=%s")
    XCTAssertEqual(a.shortcuts.settings.settings.siteSearchShortcuts, b.shortcuts.settings.settings.siteSearchShortcuts)
    XCTAssertTrue(server.rows(LiveSyncRecords.siteSearch).allSatisfy { $0.id.hasPrefix("s/") && ($0.deletedAt != nil || isSealed($0.fields["address"])) })
    XCTAssertTrue(server.rows(LiveSyncRecords.siteSearchOff).allSatisfy { $0.id.hasPrefix("s/") && ($0.deletedAt != nil || isSealed($0.fields["off"])) })
  }

  /// A copy that isn't the account's key heals once a Mac's key is confirmed by this launch's sync.
  func testACopyThatIsntTheAccountsKeyIsPutRightOnceConfirmed() async throws {
    let cloud = MemoryICloudKeychain()
    withICloud(cloud)
    try await a.start()
    try await rounds(a)
    let key = try XCTUnwrap(a.live.accountKeyID)
    cloud.save(SyncKey.random(account: account), account)
    try await a.relaunch()
    try await rounds(a)
    XCTAssertEqual(cloud.load(account)?.id, key, "replaced by A's confirmed key")
  }

  /// The account deleted elsewhere (its copy deleted, the server refusing this Mac). Relaunched, this
  /// Mac's saved state still says its key is the account's, but nothing this launch confirmed it: no copy written back.
  func testARelaunchedMacDoesntWriteADeletedAccountsKeyBack() async throws {
    let cloud = MemoryICloudKeychain()
    withICloud(cloud)
    try await a.start()
    try await rounds(a)
    XCTAssertNotNil(cloud.load(account), "written once confirmed")
    cloud.save(nil, account)
    server.refusesRecords = true
    try await a.relaunch()
    try await rounds(a)
    XCTAssertNil(cloud.load(account), "not written back")
  }

  /// A copy whose key isn't the one the account names is never taken: the Mac still asks.
  func testAnotherKeyInICloudKeychainIsIgnored() async throws {
    let cloud = MemoryICloudKeychain()
    keysA.iCloud = nil
    keysB.iCloud = cloud
    try await a.start()
    try await rounds(a)
    cloud.save(SyncKey.random(account: account), account)
    try await b.start()
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertNil(try keysB.load(account: account))
  }

  /// A plain Reset account leaves the copy (the same key); one with a new key replaces it in place. A Mac relaunched
  /// with the old key before it learns of the reset doesn't put the old one back, then takes the new one silently.
  func testANewKeyReplacesTheCopyAndAnOldMacDoesntPutItsKeyBack() async throws {
    let cloud = MemoryICloudKeychain()
    withICloud(cloud)
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b)
    let old = try XCTUnwrap(a.live.accountKeyID)
    XCTAssertFalse(b.live.needsHistoryKey)

    try await a.live.resetAccount(newKey: false)
    try await rounds(a)
    XCTAssertEqual(cloud.load(account)?.id, old, "a plain reset keeps it")
    XCTAssertEqual(cloud.writes.count, 1)
    try await rounds(b)

    try await b.live.resetAccount(newKey: true)
    try await rounds(b)
    let new = try XCTUnwrap(b.live.accountKeyID)
    XCTAssertNotEqual(new, old)
    XCTAssertEqual(cloud.load(account)?.id, new, "replaced by the Mac that made it")

    try await a.relaunch()
    try await rounds(a)
    XCTAssertEqual(cloud.load(account)?.id, new, "A's old key didn't go back")
    XCTAssertEqual(a.live.accountKeyID, new)
    XCTAssertFalse(a.live.needsHistoryKey, "A took the new one, no Allow, no code")
    XCTAssertEqual(try keysA.load(account: account)?.id, new)
  }

  func testTwoMacsMakingKeysAtOnceEndWithOneAndNothingReadable() async throws {
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    b.configureLive = { [keysB] live in live.keyStore = keysB; live.sealsHistory = false }
    Fixture.workspace("A's", in: a.library)
    Fixture.workspace("B's", in: b.library)
    try await a.start()
    try await b.start()
    try await rounds(a, 1)
    // Both turn sealing on; B's key reaches the server while A's push with its own is on its way.
    a.live.sealsHistory = true
    b.live.sealsHistory = true
    let box = OnceFlag()
    let macB = b!
    server.beforePushChanges = { device, changes in
      guard device == "mac-a", !box.isSet, changes.contains(where: FakeLiveServer.isAccountKey) else { return }
      box.set()
      try await macB.round()
    }
    try await rounds(a, 1)
    XCTAssertTrue(box.isSet, "the two keys raced")
    server.beforePushChanges = nil
    for _ in 0..<3 {
      try await rounds(b, 1)
      try await rounds(a, 1)
    }
    let winner = try XCTUnwrap(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String)
    XCTAssertEqual(try keysB.load(account: account)?.id, winner, "B's key is the account's")
    XCTAssertEqual(a.live.accountKeyID, winner, "A knows it")
    XCTAssertTrue(a.live.needsHistoryKey, "and waits for the code")
    XCTAssertNil(try keysA.load(account: account), "A's own key is no longer the account's")
    XCTAssertEqual(server.readableSealedValues(), [], "nothing readable left")
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).allSatisfy { FakeLiveServer.isSealedValue($0.fields["title"], keyID: winner) },
                  "every name sealed with the account's key")
  }

  func testARecoveryCodeIsSavedOnlyOnceTheServerHasIt() async throws {
    let early = await a.live.keepRecoveryCode(RecoveryCode.generate())
    XCTAssertFalse(early, "no key confirmed yet: no code")
    try await a.start()
    try await rounds(a)
    XCTAssertTrue(a.live.canMakeRecoveryCode)
    server.offline = true
    let kept = await a.live.keepRecoveryCode(RecoveryCode.generate())
    XCTAssertTrue(kept)
    XCTAssertNil(a.live.recoveryMade, "offline: not saved yet")
    server.offline = false
    try await rounds(a, 1)
    XCTAssertNotNil(a.live.recoveryMade, "saved once the server answered with it")
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "recovery")?.fields["keyId"] as? String, a.live.accountKeyID)
  }

  func testACallerThatDoesntSealGets426OnASealedAccount() async throws {
    try await a.start()
    try await rounds(a)
    // The iOS app pulls through the same route without the header (LiveSyncAPI's `sealing`), until it seals too.
    do {
      _ = try await a.backend.api.pullRecords(after: 0, token: "dew_tester")
      XCTFail("a sealed account answers 426")
    } catch is LiveUpdateRequired {}
    let page = try await a.backend.api.pullRecords(after: 0, sealing: true, token: "dew_tester")
    XCTAssertFalse(page.records.isEmpty, "the Mac's own pulls go through")
  }

  func testTheStateSurvivesARelaunchAndANewVisitGoesUpSealed() async throws {
    try await a.start()
    try await rounds(a)
    let id = a.live.accountKeyID
    XCTAssertNotNil(id)
    try await a.relaunch()
    try await a.round()
    XCTAssertEqual(a.live.accountKeyID, id, "still known after a relaunch (the synckey rows don't come again)")
    XCTAssertEqual(try keysA.load(account: account)?.id, id, "the same key: no second one made")
    try await visit(a, "https://later.example/", "Later")
    try await rounds(a, 2)
    XCTAssertTrue(server.rows(LiveSyncRecords.visit).allSatisfy { $0.id.hasPrefix("s/") && self.isSealed($0.fields["url"]) })
  }

  func testAMacWithAKeyThatIsntTheAccountsDropsItAndWaits() async throws {
    b.configureLive = { [keysB] live in live.keyStore = keysB; live.sealsHistory = true }
    try await a.start()
    try await rounds(a)
    let winner = try XCTUnwrap(a.live.accountKeyID)
    // B has a key of its own that isn't the account's (it made one as A did, or kept an old one): it goes.
    let other = SyncKey.random(account: account)
    try keysB.save(other, account: account)
    try await b.start()
    try await rounds(b)
    XCTAssertEqual(b.live.accountKeyID, winner, "B knows the account's key")
    XCTAssertTrue(b.live.needsHistoryKey, "and waits for it")
    XCTAssertNil(try keysB.load(account: account), "its own isn't kept as the account's")
    XCTAssertEqual(try keysB.loadAside(account: account, keyID: other.id), other, "but set aside, not lost, and loads as the account's")
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, winner)
  }

  /// Reset account with "Also make a new key": a new key, and a Mac with the old one waits for the new code (or Allow).
  func testAResetWithANewKeyMakesOneAndAMacWithTheOldOneWaitsForTheNewCode() async throws {
    try await visit(a, "https://a.example/", "A")
    try await a.start()
    try await rounds(a)
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await b.start()
    try await rounds(b, 1)
    _ = await b.live.useRecoveryCode(code.text)
    try await rounds(b)
    let old = try XCTUnwrap(a.live.accountKeyID)
    XCTAssertFalse(b.live.needsHistoryKey)

    try await a.live.resetAccount(newKey: true)
    try await rounds(a)
    let new = try XCTUnwrap(a.live.accountKeyID)
    XCTAssertNotEqual(new, old, "a new key")
    XCTAssertEqual(server.epoch, 1, "Reset account's new epoch")
    XCTAssertNil(a.live.recoveryMade, "the old code is gone with the old key")
    XCTAssertTrue(server.rows(LiveSyncRecords.visit).contains { self.isSealed($0.fields["url"]) }, "A's history went up again, sealed")

    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey, "B's key was the old one")
    XCTAssertNil(try keysB.load(account: account), "and B doesn't use it")
    let oldCode = await b.live.useRecoveryCode(code.text)
    XCTAssertEqual(oldCode, .noCode, "the old code doesn't open the new key")
  }

  /// Reset account with a new key makes it here before the reset goes, and names it there (its id, never the key): the
  /// server writes it into the new epoch with the reset. So the other Macs find a key they don't have and are asked in
  /// even if the Mac that reset never syncs again, rather than holding their sealed changes, showing nothing, for good.
  /// Its recovery code is made afterwards, when that Mac is back, as for any key.
  func testANewKeysResetNamesItSoTheOthersAreAskedInEvenIfItsMacNeverSyncsAgain() async throws {
    try await a.start()
    try await rounds(a)
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await b.start()
    try await rounds(b, 1)
    _ = await b.live.useRecoveryCode(code.text)
    try await rounds(b)
    let old = try XCTUnwrap(a.live.accountKeyID)

    try await a.live.resetAccount(newKey: true)
    // A doesn't sync again yet.
    let new = try XCTUnwrap(keysA.load(account: account), "the new key, kept here")
    XCTAssertNotEqual(new.id, old)
    XCTAssertEqual(try keysA.loadAside(account: account, keyID: old)?.id, old, "the old one set aside")
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, new.id, "the new key, with the reset")
    XCTAssertNil(server.row(LiveSyncRecords.syncKey, "recovery"), "no code for it yet")

    Fixture.workspace("B's after", in: b.library)
    try await rounds(b)
    XCTAssertTrue(b.live.needsHistoryKey, "B is asked in")
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).isEmpty, "and holds its changes meanwhile")
    let oldCode = await b.live.useRecoveryCode(code.text)
    XCTAssertEqual(oldCode, .noCode, "the old code doesn't open the new key")

    // A comes back: it's in the new epoch with its key, and its new recovery code lets B in.
    try await a.relaunch()
    try await rounds(a)
    XCTAssertEqual(a.live.accountKeyID, new.id)
    XCTAssertFalse(a.live.needsHistoryKey)
    let newCode = RecoveryCode.generate()
    let kept = await a.live.keepRecoveryCode(newCode)
    XCTAssertTrue(kept)
    try await rounds(a)
    try await rounds(b, 1)
    let done = await b.live.useRecoveryCode(newCode.text)
    XCTAssertEqual(done, .done)
    try await rounds(b)
    XCTAssertFalse(b.live.needsHistoryKey)
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).contains { self.isSealed($0.fields["title"]) }, "B's changes went up, sealed")
    XCTAssertEqual(server.readableSealedValues(), [])
  }

  /// A Reset account with a new key writes it to iCloud Keychain as soon as the server takes it, not at that Mac's next
  /// sync: another Mac on the Apple Account gets in even if it never syncs again.
  func testANewKeysResetGoesToICloudKeychainAtOnce() async throws {
    let cloud = MemoryICloudKeychain()
    withICloud(cloud)
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b)
    let old = try XCTUnwrap(a.live.accountKeyID)
    XCTAssertEqual(cloud.load(account)?.id, old)

    try await a.live.resetAccount(newKey: true)
    // A doesn't sync again.
    let new = try XCTUnwrap(keysA.load(account: account))
    XCTAssertNotEqual(new.id, old)
    XCTAssertEqual(cloud.load(account)?.id, new.id, "in iCloud Keychain with the reset")

    Fixture.workspace("B's after", in: b.library)
    try await rounds(b)
    XCTAssertFalse(b.live.needsHistoryKey, "B took it, with no Allow and no code")
    XCTAssertEqual(try keysB.load(account: account)?.id, new.id)
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).contains { self.isSealed($0.fields["title"]) }, "B's changes went up, sealed")
  }

  /// The recovery code card's Not nows count for the key: two for the old key don't keep the card away from a new one
  /// (Reset account with a new key), which has no code yet. Not nows counted for the account by an earlier version count
  /// for the key it has.
  func testTheRecoveryCodeCardsNotNowsCountPerKey() async throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: TestDefaults.name("nudge-")))
    try await a.start()
    try await rounds(a)
    let accountID = try XCTUnwrap(a.live.syncedAccountID)
    XCTAssertTrue(RecoveryCodeNudge.shows(live: a.live, defaults: defaults))
    RecoveryCodeNudge.notNow(live: a.live, defaults: defaults)
    RecoveryCodeNudge.notNow(live: a.live, defaults: defaults)
    XCTAssertFalse(RecoveryCodeNudge.shows(live: a.live, defaults: defaults), "never after two")

    try await a.live.resetAccount(newKey: true)
    try await rounds(a)
    XCTAssertTrue(a.live.canMakeRecoveryCode)
    XCTAssertTrue(RecoveryCodeNudge.shows(live: a.live, defaults: defaults), "the new key's card")

    // An earlier version's two Not nows, counted for the account: they count for its key.
    defaults.set(2, forKey: "sync.recoveryNudge.dismissals.\(accountID.uuidString)")
    defaults.set(Date().timeIntervalSince1970, forKey: "sync.recoveryNudge.lastDismissed.\(accountID.uuidString)")
    XCTAssertFalse(RecoveryCodeNudge.shows(live: a.live, defaults: defaults), "carried over to the key")
  }

  /// A Reset account with a new key that never reached the server (offline, or Dew quit while it was on its way) changes
  /// nothing: the old key is this Mac's again, at once or once the account is seen to still name it.
  func testANewKeysResetThatNeverReachedTheServerLeavesTheOldKey() async throws {
    try await a.start()
    try await rounds(a)
    let old = try XCTUnwrap(a.live.accountKeyID)
    server.offline = true
    do {
      try await a.live.resetAccount(newKey: true)
      XCTFail("offline: the reset fails")
    } catch {}
    server.offline = false
    XCTAssertEqual(try keysA.load(account: account)?.id, old, "the old key back at once")
    XCTAssertEqual(server.epoch, 0)

    // Quit while it was on its way: the new key kept and the old one set aside, as the reset leaves them before it goes.
    let made = SyncKey.random(account: account)
    let oldKey = try XCTUnwrap(keysA.load(account: account))
    try keysA.setAside(oldKey, account: account)
    try keysA.save(made, account: account)
    try await a.relaunch()
    try await rounds(a)
    XCTAssertEqual(try keysA.load(account: account)?.id, old, "the account still names the old key: it's this Mac's again")
    XCTAssertFalse(a.live.needsHistoryKey)
    Fixture.workspace("A's after", in: a.library)
    try await rounds(a)
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).contains { self.isSealed($0.fields["title"]) })
  }

  /// A Reset account with a new key that the server applied but whose answer never came back (a timeout, a dropped
  /// connection) loses no key: the new one was set aside, and is this Mac's once the account is seen to name it.
  func testANewKeysResetWhoseAnswerWasLostKeepsTheNewKey() async throws {
    let cloud = MemoryICloudKeychain()
    withICloud(cloud)
    try await a.start()
    try await rounds(a)
    let old = try XCTUnwrap(a.live.accountKeyID)
    server.loseResetAnswer = true
    do {
      try await a.live.resetAccount(newKey: true)
      XCTFail("no answer: the reset fails here")
    } catch {}
    server.loseResetAnswer = false
    XCTAssertEqual(server.epoch, 1, "the server reset")

    Fixture.workspace("A's after", in: a.library)
    try await rounds(a)
    let named = try XCTUnwrap(a.live.accountKeyID)
    XCTAssertNotEqual(named, old, "the account names the new key")
    XCTAssertEqual(try keysA.load(account: account)?.id, named, "A has it")
    XCTAssertFalse(a.live.needsHistoryKey)
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).contains { self.isSealed($0.fields["title"]) }, "A's changes went up, sealed")
    XCTAssertEqual(cloud.load(account)?.id, named, "and to iCloud Keychain")
  }

  /// A sealed account stays sealed across Reset account. A Mac that never saw it sealed, joining the
  /// new epoch before any Mac sent the new key, hears so from the server (`sealed`) and holds its sidebar and history
  /// rather than sending them readable (the server would refuse them); they go up sealed once it has the key.
  func testAMacJoiningASealedAccountsNewEpochBeforeItsKeyHoldsItsSealedRecords() async throws {
    Fixture.workspace("A's", in: a.library)
    try await a.start()
    try await rounds(a)
    XCTAssertNotNil(server.row(LiveSyncRecords.syncKey, "account"))
    // Reset account from elsewhere: the new epoch has no key row yet, and A isn't around to send one.
    server.reset()
    let w = Fixture.workspace("B's own", in: b.library)
    try await visit(b, "https://b.example/read", "Read on B")
    try await b.start()
    try await rounds(b)
    XCTAssertTrue(server.rows(LiveSyncRecords.workspace).isEmpty, "B's workspace waits")
    XCTAssertTrue(server.rows(LiveSyncRecords.visit).isEmpty, "and its history")
    XCTAssertNotNil(b.workspace("B's own"), "and is kept")
    // Its join waits for the epoch's key (it makes none of its own): what's B's goes up, sealed, once there is one.
    XCTAssertTrue(b.live.state.joining, "the join waits for the key")
    XCTAssertNil(server.row(LiveSyncRecords.syncKey, "account"), "and B made none")
    XCTAssertNotNil(b.library.workspace(withID: w.id), "B's workspace isn't dropped")
  }
}

/// The join questions a Mac asked (`asksJoin`).
@MainActor
final class JoinAsks {
  var questions: [LiveJoinQuestion?] = []
}

/// Set once, from any thread (a server hook).
final class OnceFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false
  var isSet: Bool { lock.withLock { value } }
  func set() { lock.withLock { value = true } }
}

/// A key store whose save keeps the key and then reports a failure (as a quit between the Keychain and the state would
/// leave it), while `failing`.
final class SaveThenFailKeyStore: SyncKeyStore, @unchecked Sendable {
  private let inner = MemorySyncKeyStore()
  private let lock = NSLock()
  private var _failing = true
  private var _saves = 0
  var failing: Bool {
    get { lock.withLock { _failing } }
    set { lock.withLock { _failing = newValue } }
  }
  var saves: Int { lock.withLock { _saves } }
  func load(account: String) throws -> SyncKey? { try inner.load(account: account) }
  func save(_ key: SyncKey, account: String) throws {
    try inner.save(key, account: account)
    let fails = lock.withLock { () -> Bool in
      _saves += 1
      return _failing
    }
    if fails { throw SyncKeyFailure.keychain(-1) }
  }
  func delete(account: String) { inner.delete(account: account) }
}

/// Text set from any thread (a server hook).
final class Captured: @unchecked Sendable {
  private let lock = NSLock()
  private var value = ""
  var text: String {
    get { lock.withLock { value } }
    set { lock.withLock { value = newValue } }
  }
}

/// The account key's Keychain item: the Mac's own group in the data-protection Keychain, this device only, never
/// synchronizable, and it loads back from there.
final class SyncKeyKeychainTests: XCTestCase {
  func testTheSyncKeyIsTheMacsOwnAndStaysOnIt() throws {
    let keychain = ItemKeychain()
    let keys = KeychainSyncKeyStore(keychain: keychain)
    let key = SyncKey(key: SymmetricKey(size: .bits256), account: "account-1")
    try keys.save(key, account: "account-1")
    let added = try XCTUnwrap(keychain.added.last)
    XCTAssertEqual(added[kSecAttrService as String] as? String, "com.dewbrowser.macos.sync-key")
    XCTAssertEqual(added[kSecAttrAccessGroup as String] as? String, "TEAM.\(DewKeychainGroup.mac)", "the Mac's group")
    XCTAssertEqual(added[kSecUseDataProtectionKeychain as String] as? Bool, true)
    XCTAssertEqual(added[kSecAttrSynchronizable as String] as? Bool, false, "not in iCloud Keychain")
    XCTAssertEqual(added[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    XCTAssertEqual(try keys.load(account: "account-1")?.id, key.id)
  }

  /// iCloud Keychain's copy: synchronizable, in Dew's sync group (never the Mac's own or the shared one), readable after
  /// first unlock, beside this device's own item, which it leaves alone.
  func testTheICloudCopyIsSynchronizableInItsOwnGroup() throws {
    let keychain = ItemKeychain()
    let keys = KeychainSyncKeyStore(keychain: keychain)
    let mine = SyncKey(key: SymmetricKey(size: .bits256), account: "account-1")
    let synced = SyncKey(key: SymmetricKey(size: .bits256), account: "account-1")
    try keys.save(mine, account: "account-1")
    XCTAssertTrue(try keys.saveSynced(synced, account: "account-1"))
    let added = try XCTUnwrap(keychain.added.last)
    XCTAssertEqual(added[kSecAttrAccessGroup as String] as? String, "TEAM.\(DewKeychainGroup.sync)")
    XCTAssertEqual(added[kSecAttrSynchronizable as String] as? Bool, true)
    XCTAssertEqual(added[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlock as String)
    XCTAssertEqual(added[kSecAttrService as String] as? String, KeychainSyncKeyStore.service)
    XCTAssertEqual(try keys.loadSynced(account: "account-1")?.id, synced.id)
    XCTAssertEqual(try keys.load(account: "account-1")?.id, mine.id, "this device's own item is another")
    keys.deleteSynced(account: "account-1")
    XCTAssertNil(try keys.loadSynced(account: "account-1"))
    XCTAssertEqual(try keys.load(account: "account-1")?.id, mine.id)
  }

  /// The iOS app's store reads iCloud Keychain's copy from the group it's given and never writes or deletes
  /// it: the phone's log out leaves the Macs' copy alone.
  func testTheIOSAppsStoreOnlyReadsTheICloudCopy() throws {
    let keychain = ItemKeychain()
    let key = SyncKey(key: SymmetricKey(size: .bits256), account: "account-1")
    XCTAssertTrue(try KeychainSyncKeyStore(keychain: keychain).saveSynced(key, account: "account-1"), "a Mac wrote it")
    let phone = KeychainSyncKeyStore(keychain: keychain, accessGroup: "TEAM.com.dewbrowser.ios", readsSynced: "TEAM.\(DewKeychainGroup.sync)")
    XCTAssertEqual(try phone.loadSynced(account: "account-1")?.id, key.id, "the phone reads it")
    let written = keychain.added.count
    XCTAssertFalse(try phone.saveSynced(SyncKey(key: SymmetricKey(size: .bits256), account: "account-1"), account: "account-1"))
    phone.deleteSynced(account: "account-1")
    phone.delete(account: "account-1")
    XCTAssertEqual(keychain.added.count, written, "never writes it")
    XCTAssertEqual(try phone.loadSynced(account: "account-1")?.id, key.id, "nor deletes it, nor does its log out")
  }

  /// The iOS app's store (its own group, named) and a build without the data-protection Keychain keep no iCloud copy.
  func testOnlyTheMacAppsStoreKeepsAnICloudCopy() throws {
    let key = SyncKey(key: SymmetricKey(size: .bits256), account: "account-1")
    let phone = ItemKeychain()
    XCTAssertFalse(try KeychainSyncKeyStore(keychain: phone, accessGroup: "TEAM.com.dewbrowser.ios").saveSynced(key, account: "account-1"))
    XCTAssertTrue(phone.added.isEmpty)
    let unprovisioned = ItemKeychain(dataProtection: false)
    XCTAssertFalse(try KeychainSyncKeyStore(keychain: unprovisioned).saveSynced(key, account: "account-1"))
    XCTAssertTrue(unprovisioned.added.isEmpty)
  }
}

/// A Keychain that keeps what's added in memory, an item found by service, account, access group and whether it's
/// synchronizable (a query without `kSecAttrSynchronizable` finds only items that aren't, as the Keychain does).
private final class ItemKeychain: KeychainItems, @unchecked Sendable {
  private(set) var added: [[String: Any]] = []
  private var items: [[String: Any]] = []
  let dataProtection: Bool
  init(dataProtection: Bool = true) { self.dataProtection = dataProtection }
  var hasDataProtectionKeychain: Bool { dataProtection }
  func accessGroup(_ name: String) -> String? { "TEAM.\(name)" }
  private func matches(_ item: [String: Any], _ query: [String: Any]) -> Bool {
    func s(_ d: [String: Any], _ k: CFString) -> String? { d[k as String] as? String }
    return s(item, kSecAttrService) == s(query, kSecAttrService) && s(item, kSecAttrAccount) == s(query, kSecAttrAccount)
      && s(item, kSecAttrAccessGroup) == s(query, kSecAttrAccessGroup)
      && (item[kSecAttrSynchronizable as String] as? Bool ?? false) == (query[kSecAttrSynchronizable as String] as? Bool ?? false)
  }
  func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
    guard let item = items.last(where: { matches($0, query) }), let data = item[kSecValueData as String] as? Data else {
      return (errSecItemNotFound, nil)
    }
    return (errSecSuccess, data as CFData)
  }
  func add(_ attributes: [String: Any]) -> OSStatus {
    added.append(attributes)
    items.append(attributes)
    return errSecSuccess
  }
  func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
    guard let i = items.lastIndex(where: { matches($0, query) }) else { return errSecItemNotFound }
    items[i].merge(attributes) { $1 }
    return errSecSuccess
  }
  func delete(_ query: [String: Any]) -> OSStatus {
    items.removeAll { matches($0, query) }
    return errSecSuccess
  }
}
