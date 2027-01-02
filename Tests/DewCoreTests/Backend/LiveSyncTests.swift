import XCTest
@testable import DewCore

/// Live sync's merge rules without I/O (`LiveSyncEngine`) and the records the model makes (`LiveSyncRecords`).
@MainActor
final class LiveSyncEngineTests: XCTestCase {
  /// `LiveSyncEngine.receive`, then applied, as a sync does once it has every page.
  private func receive(_ rows: [LiveRow], state: inout LiveSyncState) -> LiveApplyPlan {
    let plan = LiveSyncEngine.receive(rows, state: &state)
    LiveSyncEngine.applied(LiveApplyResult(), planned: Set(plan.upserts.keys).union(plan.deletes), local: [:], state: &state)
    return plan
  }

  private let page = { (id: String) in LiveRecordKey(LiveSyncRecords.page, id) }

  private func row(_ key: LiveRecordKey, seq: Int, device: String = "mac-b", fields: LiveFields, at time: Double) -> LiveRow {
    LiveRow(collection: key.collection, id: key.id, seq: seq, device: device, fields: fields, times: fields.mapValues { _ in time })
  }

  func testDiffMakesCreatesPatchesAndDeletes() {
    var state = LiveSyncState()
    state.epoch = 0
    let p1 = page("P1"), p2 = page("P2")
    LiveSyncEngine.diff([p1: ["title": .string("One"), "order": .number(1)]], state: &state, now: 10)
    XCTAssertEqual(state.pending[p1.string]?.create, true)
    XCTAssertEqual(LiveSyncEngine.changes(state).first?.set?["title"], [.string("One"), .number(10)])

    // The server confirms it: nothing pending.
    _ = receive([LiveRow(collection: "page", id: "P1", seq: 1, device: "mac-a", fields: ["title": .string("One"), "order": .number(1)],
                                        times: ["title": 10, "order": 10])], state: &state)
    XCTAssertFalse(state.hasPending)

    // A rename is a patch of that field only; a page that goes is a delete; one made and gone before a push is nothing.
    LiveSyncEngine.diff([p1: ["title": .string("Uno"), "order": .number(1)], p2: ["title": .string("Two")]], state: &state, now: 20)
    XCTAssertEqual(state.pending[p1.string]?.fields.keys.sorted(), ["title"])
    XCTAssertEqual(state.pending[p1.string]?.create, false)
    XCTAssertEqual(LiveSyncEngine.diff([p1: nil, p2: nil], state: &state, now: 30), [p1.string, p2.string], "the keys whose state changed")
    XCTAssertEqual(state.pending[p1.string]?.delete, 30)
    XCTAssertNil(state.pending[p2.string])
    XCTAssertEqual(LiveSyncEngine.changes(state), [LiveChange(collection: "page", id: "P1", delete: 30)])
  }

  func testAFieldKeepsItsTimeUntilItsValueChangesAgain() {
    var state = LiveSyncState()
    let p1 = page("P1")
    LiveSyncEngine.diff([p1: ["title": .string("A")]], state: &state, now: 10)
    LiveSyncEngine.diff([p1: ["title": .string("A")]], state: &state, now: 20)
    XCTAssertEqual(state.pending[p1.string]?.fields["title"]?.time, 10, "the time it first had that value")
    LiveSyncEngine.diff([p1: ["title": .string("B")]], state: &state, now: 30)
    XCTAssertEqual(state.pending[p1.string]?.fields["title"], .init(value: .string("B"), time: 30))
  }

  func testPerFieldTheLaterTimeWins() {
    var state = LiveSyncState()
    let p1 = page("P1")
    _ = receive([row(p1, seq: 1, fields: ["title": .string("Old"), "workspace": .string("W1")], at: 10)], state: &state)
    // Renamed here at 50; the other Mac moved it at 40 and renamed it at 30 (older).
    LiveSyncEngine.diff([p1: ["title": .string("Mine"), "workspace": .string("W1")]], state: &state, now: 50)
    let plan = receive([LiveRow(collection: "page", id: "P1", seq: 2, device: "mac-b",
                                               fields: ["title": .string("Theirs"), "workspace": .string("W2")], times: ["title": 30, "workspace": 40])],
                                      state: &state)
    XCTAssertEqual(plan.upserts[p1], ["workspace": .string("W2")], "the move applies; the older rename doesn't")
    XCTAssertEqual(state.pending[p1.string]?.fields["title"]?.value, .string("Mine"), "the newer rename still goes up")

    // The other Mac renames again, later: that wins here.
    let later = receive([LiveRow(collection: "page", id: "P1", seq: 3, device: "mac-b",
                                                fields: ["title": .string("Latest"), "workspace": .string("W2")], times: ["title": 60, "workspace": 40])],
                                       state: &state)
    XCTAssertEqual(later.upserts[p1]?["title"], .string("Latest"))
    XCTAssertFalse(state.hasPending)
  }

  func testDeletesAndRecordsMadeAgain() {
    var state = LiveSyncState()
    let p1 = page("P1")
    _ = receive([row(p1, seq: 1, fields: ["title": .string("Page")], at: 10)], state: &state)
    // Deleted on the other Mac: it goes here.
    var plan = receive([LiveRow(collection: "page", id: "P1", seq: 2, device: "mac-b", deleted: true, deletedAt: 20)], state: &state)
    XCTAssertEqual(plan.deletes, [p1])

    // Made again here after the delete (undo): it stays and goes up as a whole record.
    LiveSyncEngine.diff([p1: ["title": .string("Page")]], state: &state, now: 30)
    XCTAssertEqual(state.pending[p1.string]?.create, true)
    plan = receive([LiveRow(collection: "page", id: "P1", seq: 2, device: "mac-b", deleted: true, deletedAt: 20)], state: &state)
    XCTAssertTrue(plan.isEmpty)
    XCTAssertNotNil(state.pending[p1.string])

    // Deleted here at 40, but the other Mac edited it at 50: it comes back.
    var other = LiveSyncState()
    _ = receive([row(p1, seq: 1, fields: ["title": .string("Page")], at: 10)], state: &other)
    LiveSyncEngine.diffAll([:], collections: [LiveSyncRecords.page], state: &other, now: 40)
    plan = receive([row(p1, seq: 2, fields: ["title": .string("Edited")], at: 50)], state: &other)
    XCTAssertEqual(plan.upserts[p1], ["title": .string("Edited")])
    XCTAssertFalse(other.hasPending)
  }

  /// Closed here and brought back (Undo, Recent Pages) while the close was on its way up: the close's own row coming back
  /// doesn't close the page again, whether it comes before or after the session store notes the page is back, and the
  /// page goes up again as a whole record made after the delete (the server keeps the delete otherwise).
  func testAPageBroughtBackWhileItsCloseIsOnItsWayUpStays() {
    let p1 = page("P1")
    let fields: LiveFields = ["title": .string("Page"), "order": .number(1)]
    func closedAndSent() -> LiveSyncState {
      var state = LiveSyncState()
      _ = receive([row(p1, seq: 1, device: "mac-a", fields: fields, at: 10)], state: &state)
      LiveSyncEngine.diff([p1: nil], state: &state, now: 20)
      XCTAssertEqual(LiveSyncEngine.changes(state), [LiveChange(collection: "page", id: "P1", delete: 20)], "the close goes up")
      XCTAssertEqual(LiveSyncEngine.markSent(LiveSyncEngine.changes(state), state: &state), [p1.string])
      return state
    }
    // Back before the push sent the close: nothing goes up.
    var unsent = LiveSyncState()
    _ = receive([row(p1, seq: 1, device: "mac-a", fields: fields, at: 10)], state: &unsent)
    LiveSyncEngine.diff([p1: nil], state: &unsent, now: 20)
    LiveSyncEngine.diff([p1: fields], state: &unsent, now: 25)
    XCTAssertFalse(unsent.hasPending, "a close undone before its push sends nothing")

    let echo = LiveRow(collection: "page", id: "P1", seq: 2, device: "mac-a", deleted: true, deletedAt: 20)

    // Back before the push's answer: the answer's row of the close leaves it.
    var noted = closedAndSent()
    LiveSyncEngine.diff([p1: fields], state: &noted, now: 25)
    XCTAssertTrue(LiveSyncEngine.receive([echo], state: &noted).isEmpty, "the close's own row doesn't close it again")
    XCTAssertEqual(noted.pending[p1.string]?.create, true, "it goes up again, whole")
    XCTAssertGreaterThan(noted.pending[p1.string]?.fields.values.map(\.time).min() ?? 0, 20, "made after the delete")

    // Back once the answer came, before it was applied: the session store's flush before applying keeps it.
    var taken = closedAndSent()
    _ = LiveSyncEngine.receive([echo], state: &taken)
    LiveSyncEngine.diff([p1: fields], state: &taken, now: 25)
    XCTAssertTrue(LiveSyncEngine.unappliedPlan(taken).deletes.isEmpty, "the close's own row isn't applied")
    XCTAssertEqual(taken.pending[p1.string]?.create, true, "it goes up again, whole")
    XCTAssertGreaterThan(taken.pending[p1.string]?.fields.values.map(\.time).min() ?? 0, 20, "made after the delete")

    // Only a close of a page this Mac closed too. A join's (this Mac has no row yet) still applies, with the page changed
    // here meanwhile: nobody pressed Undo.
    var joining = LiveSyncState()
    _ = LiveSyncEngine.receive([LiveRow(collection: "page", id: "P1", seq: 2, device: "mac-b", deleted: true, deletedAt: 20)], state: &joining)
    LiveSyncEngine.diff([p1: ["title": .string("Changed here"), "order": .number(1)]], state: &joining, now: 25)
    XCTAssertEqual(LiveSyncEngine.unappliedPlan(joining).deletes, [p1], "a join: the other Mac's close applies")
    XCTAssertNotEqual(joining.pending[p1.string]?.create, true, "and nothing goes back up")
    // Closed on both Macs, this one's close not sent yet, and brought back here before the other's row was applied: it
    // comes back on both.
    var both = LiveSyncState()
    _ = receive([row(p1, seq: 1, device: "mac-a", fields: fields, at: 10)], state: &both)
    LiveSyncEngine.diff([p1: nil], state: &both, now: 20)
    _ = LiveSyncEngine.receive([LiveRow(collection: "page", id: "P1", seq: 2, device: "mac-b", deleted: true, deletedAt: 22)], state: &both)
    LiveSyncEngine.diff([p1: fields], state: &both, now: 25)
    XCTAssertTrue(LiveSyncEngine.unappliedPlan(both).deletes.isEmpty, "closed on both: Undo here keeps it")
    XCTAssertEqual(both.pending[p1.string]?.create, true, "and it goes back up for the other Mac")
    XCTAssertGreaterThan(both.pending[p1.string]?.fields.values.map(\.time).min() ?? 0, 22, "made after the other Mac's close")
  }

  func testAnOpenPagesFieldsAreHeldNotSentBack() {
    var state = LiveSyncState()
    let p1 = page("P1")
    _ = receive([row(p1, seq: 1, fields: ["url": .string("https://a.example"), "title": .string("A")], at: 10)], state: &state)
    // The page here kept its own URL (it's open).
    let local: [LiveRecordKey: LiveFields] = [p1: ["url": .string("https://mine.example"), "title": .string("A")]]
    var result = LiveApplyResult()
    result.declined[p1] = ["url"]
    LiveSyncEngine.applied(result, planned: [p1], local: local, state: &state)
    LiveSyncEngine.diff(local.mapValues(Optional.some), state: &state, now: 20)
    XCTAssertFalse(state.hasPending, "not sent back")
    // It navigates: the new URL goes.
    LiveSyncEngine.diff([p1: ["url": .string("https://next.example"), "title": .string("A")]], state: &state, now: 30)
    XCTAssertEqual(state.pending[p1.string]?.fields["url"]?.value, .string("https://next.example"))
    XCTAssertTrue(state.held.isEmpty)
  }

  func testRecordsThisBuildDoesntKnowOrCouldntMakeArentDeleted() {
    var state = LiveSyncState()
    _ = LiveSyncEngine.receive([LiveRow(collection: "gadget", id: "G1", seq: 1, device: "mac-b", fields: ["a": .number(1)], times: ["a": 1]),
                                row(page("P9"), seq: 2, fields: ["workspace": .string("gone")], at: 1)], state: &state)
    var result = LiveApplyResult()
    result.failed = [page("P9")]
    LiveSyncEngine.applied(result, planned: [page("P9")], local: [:], state: &state)
    LiveSyncEngine.diffAll([:], collections: LiveSyncRecords.structure, state: &state, now: 10)
    XCTAssertFalse(state.hasPending)
  }

  func testAChangeTheServerKeptNoRowForGivesWay() {
    var state = LiveSyncState()
    let p1 = page("P1")
    _ = receive([row(p1, seq: 1, fields: ["title": .string("Server")], at: 50)], state: &state)
    LiveSyncEngine.diff([p1: ["title": .string("Stale")]], state: &state, now: 40)
    let sent = state.pending
    let plan = LiveSyncEngine.settle([p1], sent: sent, state: &state)
    XCTAssertEqual(plan.upserts[p1], ["title": .string("Server")])
    XCTAssertFalse(state.hasPending)
  }

  func testOnlyURLsTitlesAndIconsWait() {
    var state = LiveSyncState()
    _ = receive([row(page("P1"), seq: 1, fields: ["title": .string("A"), "side": .bool(false)], at: 1)], state: &state)
    LiveSyncEngine.diff([page("P1"): ["title": .string("B"), "side": .bool(false)]], state: &state, now: 10)
    XCTAssertFalse(LiveSyncEngine.hasUrgent(state))
    LiveSyncEngine.diff([page("P1"): ["title": .string("B"), "side": .bool(true)]], state: &state, now: 20)
    XCTAssertTrue(LiveSyncEngine.hasUrgent(state))
  }

  /// A workspace's first picture (`iconImage`), over a row that has none yet: one that was here before pictures synced is
  /// older than any pick; one picked since has its own time, so between two Macs that haven't heard from each other the
  /// later pick wins, whatever each of them is (a picture, or an emoji, which then says there's no picture).
  func testAWorkspacesFirstPictureAgainstAnotherMacsPick() {
    let w = LiveRecordKey(LiveSyncRecords.workspace, "W1")
    func record(_ icon: String, _ picture: LiveValue) -> LiveFields { ["icon": .string(icon), "iconUrl": .null, "iconImage": picture] }
    let making: LiveFields = ["icon": .string("🏠")], none = record("🏠", .null), mine = record("🏠", .string("mine"))
    let now = 2_000_000_000_000.0
    typealias Case = (name: String, here: [LiveFields], waiting: LiveFields?, theirs: Double, keepsMine: Bool)
    let cases: [Case] = [
      ("a picture from before", [mine], nil, now - 1000, false),
      ("a picture from before, copied", [making, mine], nil, now - 1000, false),
      ("a picture picked later here", [none, mine], nil, now - 1000, true),
      ("and copied first", [none, making, mine], nil, now - 1000, true),
      ("a picture picked earlier here", [none, mine], nil, now + 1000, false),
      ("an emoji picked later here", [none, record("🚀", .null)], nil, now - 1000, true),
      ("an emoji picked earlier here", [none, record("🚀", .null)], nil, now + 1000, false),
      ("nothing picked here", [none, none], nil, now - 1000, false),
      ("picked here, theirs in before the copy is made", [none, making], mine, now - 1000, true),
      ("an emoji picked here as theirs waits", [none], record("🚀", .null), now - 1000, true),
      ("from before, theirs in before the copy is made", [making], mine, now - 1000, false),
    ]
    for c in cases {
      var state = LiveSyncState()
      _ = receive([row(w, seq: 1, fields: ["icon": .string("🏠"), "iconUrl": .null], at: 10)], state: &state)
      for (i, fields) in c.here.enumerated() { LiveSyncEngine.diff([w: fields], state: &state, now: i == c.here.count - 1 ? now : now - 5000) }
      let theirs = LiveRow(collection: w.collection, id: w.id, seq: 2, device: "mac-b", fields: ["icon": .string("🏠"), "iconUrl": .null, "iconImage": .string("theirs")],
                           times: ["icon": 10, "iconUrl": 10, "iconImage": c.theirs])
      _ = LiveSyncEngine.receive([theirs], state: &state)
      if let waiting = c.waiting { LiveSyncEngine.diff([w: waiting], state: &state, now: now) }
      XCTAssertEqual(state.pending[w.string]?.fields["iconImage"]?.value, c.keepsMine ? (c.waiting ?? c.here.last!)["iconImage"] : nil, c.name)
      XCTAssertEqual(LiveSyncEngine.unappliedPlan(state).upserts[w]?["iconImage"], c.keepsMine ? nil : .string("theirs"), c.name)
    }
  }

  /// Once another Mac's picture was applied, or came and couldn't be shown, an emoji picked here takes it away.
  func testAnEmojiPickedOverAnotherMacsPictureClearsIt() {
    let w = LiveRecordKey(LiveSyncRecords.workspace, "W1")
    let none: LiveFields = ["icon": .string("🏠"), "iconUrl": .null, "iconImage": .null]
    for declined in [false, true] {
      var state = LiveSyncState()
      _ = receive([row(w, seq: 1, fields: ["icon": .string("🏠"), "iconUrl": .null], at: 10)], state: &state)
      LiveSyncEngine.diff([w: none], state: &state, now: 20)
      XCTAssertFalse(state.hasPending, "no picture here says nothing")
      let plan = LiveSyncEngine.receive([row(w, seq: 2, fields: none.merging(["iconImage": .string("theirs")]) { $1 }, at: 30)], state: &state)
      var result = LiveApplyResult()
      if declined { result.declined = [w: ["iconImage"]] }
      LiveSyncEngine.applied(result, planned: Set(plan.upserts.keys), local: [w: none], state: &state)
      if declined {
        LiveSyncEngine.diff([w: none], state: &state, now: 40)
        XCTAssertFalse(state.hasPending, "one that can't be shown here isn't taken from the others")
      }
      LiveSyncEngine.diff([w: none.merging(["icon": .string("🚀")]) { $1 }], state: &state, now: 50)
      XCTAssertEqual(state.pending[w.string]?.fields["iconImage"], .init(value: .null, time: 50), "declined: \(declined)")
    }
  }

  /// A workspace's own colors (`theme`): null over a row that never had the field isn't sent (`absentIsNull`), so a Mac
  /// just updated doesn't clear colors another Mac set before it pulled them; colors, and "Follow app" over published
  /// ones, go up.
  func testANullWorkspaceThemeOverARowWithoutOneIsNotSent() {
    var state = LiveSyncState()
    let w = LiveRecordKey(LiveSyncRecords.workspace, "W1")
    _ = receive([row(w, seq: 1, fields: ["title": .string("Home")], at: 10)], state: &state)
    LiveSyncEngine.diff([w: ["title": .string("Home"), "theme": .null]], state: &state, now: 20)
    XCTAssertNil(state.pending[w.string]?.fields["theme"], "nothing to say")
    LiveSyncEngine.diff([w: ["title": .string("Home"), "theme": .string("{}")]], state: &state, now: 30)
    XCTAssertEqual(state.pending[w.string]?.fields["theme"]?.value, .string("{}"))
    LiveSyncEngine.diff([w: ["title": .string("Home"), "theme": .null]], state: &state, now: 40)
    XCTAssertNil(state.pending[w.string]?.fields["theme"], "back on the default before they went up: nothing")
    var waiting = state
    _ = LiveSyncEngine.receive([row(w, seq: 2, fields: ["title": .string("Home"), "theme": .string("{}")], at: 50)], state: &waiting)
    LiveSyncEngine.diff([w: ["title": .string("Trip"), "theme": .null]], state: &waiting, now: 60)
    XCTAssertEqual(waiting.pending[w.string]?.fields["title"]?.value, .string("Trip"))
    XCTAssertEqual(LiveSyncEngine.unappliedPlan(waiting).upserts[w]?["theme"], .string("{}"), "the first pull keeps the other Mac's colors")
    _ = receive([row(w, seq: 2, fields: ["title": .string("Home"), "theme": .string("{}")], at: 50)], state: &state)
    LiveSyncEngine.diff([w: ["title": .string("Home"), "theme": .null]], state: &state, now: 60)
    XCTAssertEqual(state.pending[w.string]?.fields["theme"]?.value, .null, "Follow app clears published colors")
  }

  func testResetWhileWorkspaceColorsOrPictureAreOnTheirWaySurvivesTheReply() throws {
    let w = LiveRecordKey(LiveSyncRecords.workspace, "W1")
    let now = 1_793_000_000_000.0
    for field in ["theme", "iconImage"] {
      for original: LiveFields in [[:], [field: .null], [field: .string("blue")]] {
        let name = "\(field) over \(original)"
        var state = LiveSyncState()
        _ = receive([row(w, seq: 1, fields: original, at: now)], state: &state)
        let swatch: LiveFields = [field: .string("green")]
        LiveSyncEngine.diff([w: swatch], state: &state, now: now + 10)
        let sent = try XCTUnwrap(state.pending[w.string]?.fields[field]?.time, name)
        _ = LiveSyncEngine.markSent(LiveSyncEngine.changes(state), state: &state)
        let reset = original[field] ?? .null
        for time in [10.0, 11.0] { LiveSyncEngine.diff([w: [field: reset]], state: &state, now: now + time) }
        let reply = receive([row(w, seq: 2, fields: swatch, at: sent)], state: &state)
        XCTAssertNil(reply.upserts[w]?[field], name)
        XCTAssertEqual(state.pending[w.string]?.fields[field]?.value, reset, name)
        _ = receive([row(w, seq: 3, fields: [field: reset], at: now + 11)], state: &state)
        XCTAssertNil(state.pending[w.string], name)
      }
    }
  }

  /// A workspace whose colors or picture an older build kept sealed waits for the key: applied now, they'd be lost and
  /// the "none" left would go up over the other Mac's.
  func testAWorkspaceWhoseKeptThemeOrPictureIsStillSealedWaitsForTheKey() { for field in ["theme", "iconImage"] {
    var state = LiveSyncState()
    let w = LiveRecordKey(LiveSyncRecords.workspace, "W1")
    state.base[w.string] = .init(fields: ["title": .string("Home"), field: .string("e1.AAAAAAAAAAAAAAAA.AAAA")],
                                 times: ["title": 1, field: 1], deletedAt: nil, device: "mac-b")
    state.unapplied = [w.string]
    XCTAssertNil(LiveSyncEngine.unappliedPlan(state).upserts[w])
    state.base[w.string]?.fields[field] = .string("{}")
    XCTAssertEqual(LiveSyncEngine.unappliedPlan(state).upserts[w]?[field], .string("{}"), "\(field) opened: applied")
  } }
}

@MainActor
final class LiveSyncRecordsTests: XCTestCase {
  /// A page whose address is too long for a record (a sign-in page carrying its whole request in `next=`) syncs it
  /// shortened, to its site and path: still a page, never taken for one that went. An inline `data:` page still doesn't sync.
  func testAPageWhoseAddressIsTooLongSyncsItShortened() {
    let library = BrowserLibrary()
    let work = Fixture.workspace("Work", in: library)
    let long = "https://login.example/login?next=" + String(repeating: "a", count: LiveSyncRecords.maxURLLength) + "#step"
    let page = Fixture.tab(long, title: "Sign in", in: work)
    let inline = Fixture.tab("data:text/html," + String(repeating: "a", count: LiveSyncRecords.maxURLLength), in: work)

    let records = LiveSyncRecords.all(LiveSyncSources(library: library))
    XCTAssertEqual(records[LiveRecordKey(LiveSyncRecords.page, page.id.uuidString)]?["url"], .string("https://login.example/login"))
    XCTAssertNil(records[LiveRecordKey(LiveSyncRecords.page, inline.id.uuidString)])
  }

  /// A folder moved to another workspace on one Mac (`BrowserActions.moveFolder`) arrives whole on the other, from the
  /// fields that changed (what a push sends): in one plan, split across two (its folder's first, as pushes order them),
  /// and with a relaunch between the two (`FolderLayout.repair`, which drops a page's folder that isn't its workspace's).
  func testAFolderMovedToAnotherWorkspaceArrivesWholeOnTheOtherMac() async throws {
    enum Arrival: CaseIterable { case together, split, splitWithRelaunch }
    for arrival in Arrival.allCases {
      let here = BrowserLibrary()
      let ws = Fixture.workspace("W", in: here)
      let other = Fixture.workspace("Other", in: here)
      let a = Fixture.tab("https://a.com", title: "a", in: ws)
      let a1 = Fixture.tab("https://a.com/1", title: "a1", in: ws, parent: a)
      let b = Fixture.tab("https://b.com", title: "b", in: ws)
      Fixture.tab("https://c.com", title: "c", in: ws)
      Fixture.tab("https://o.com", title: "o", in: other)
      let folder = PageFolder(name: "F", isCollapsed: true)
      ws.insertFolder(folder)
      let divider = PageDivider(name: "D")
      folder.insertDivider(divider, at: 0)
      a.setMembership(FolderMembership(folderID: folder.id))
      b.setMembership(FolderMembership(folderID: folder.id, dividerID: divider.id))
      FolderLayout.normalize(ws)
      let hereSources = LiveSyncSources(library: here)
      let before = LiveSyncRecords.all(hereSources)

      // The other Mac, as this one was, saving as it goes.
      let db = try AppDatabase.inMemory()
      var there = BrowserLibrary()
      let store = SessionStore(database: db, library: there)
      store.startAutosave()
      var applier = LiveSyncApplier(sources: LiveSyncSources(library: there))
      let (joined, _) = applier.apply(LiveApplyPlan(upserts: before))
      XCTAssertTrue(joined.failed.isEmpty, "\(arrival): \(joined.failed)")
      XCTAssertNotNil(there.workspace(withID: ws.id)?.folder(withID: folder.id), "\(arrival)")

      let actions = BrowserActions(library: here, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("sync-move-"))!),
                                   effects: RecordingEffects())
      XCTAssertTrue(actions.moveFolder(folder, to: other))
      let after = LiveSyncRecords.all(hereSources)
      var changed: [LiveRecordKey: LiveFields] = [:]
      for (key, fields) in after {
        let diff = fields.filter { before[key]?[$0.key] != $0.value }
        if !diff.isEmpty { changed[key] = diff }
      }
      let folderFirst = changed.filter { $0.key.collection == LiveSyncRecords.folder || $0.key.collection == LiveSyncRecords.divider }
      let rest = changed.filter { folderFirst[$0.key] == nil }
      switch arrival {
      case .together:
        XCTAssertTrue(applier.apply(LiveApplyPlan(upserts: changed)).0.failed.isEmpty)
      case .split, .splitWithRelaunch:
        XCTAssertTrue(applier.apply(LiveApplyPlan(upserts: folderFirst)).0.failed.isEmpty)
        if arrival == .splitWithRelaunch {
          // Quit and opened again between the two: the pages still in the old workspace name a folder that isn't there.
          await store.waitForWrites()
          there = try SessionStore.loadLibrary(from: db)
          applier = LiveSyncApplier(sources: LiveSyncSources(library: there))
          let w = try XCTUnwrap(there.workspace(withID: ws.id))
          XCTAssertEqual(w.tabs.filter { $0.folderID == folder.id }.map(\.id), [a.id, a1.id, b.id],
                         "they keep naming it after the relaunch")
        }
        XCTAssertTrue(applier.apply(LiveApplyPlan(upserts: rest)).0.failed.isEmpty)
      }

      let w = try XCTUnwrap(there.workspace(withID: ws.id))
      let o = try XCTUnwrap(there.workspace(withID: other.id))
      let f = try XCTUnwrap(o.folder(withID: folder.id), "\(arrival)")
      XCTAssertTrue(w.folders.isEmpty, "\(arrival)")
      XCTAssertTrue(f.isCollapsed, "\(arrival)")
      XCTAssertEqual(f.dividers.map(\.id), [divider.id], "\(arrival)")
      XCTAssertEqual(FolderLayout.pages(in: f).map(\.id), [a.id, a1.id, b.id], "\(arrival)")
      XCTAssertEqual(FolderLayout.pages(under: f.dividers[0]).map(\.id), [b.id], "\(arrival)")
      XCTAssertEqual(w.tabs.map(\.title), ["c"], "\(arrival)")
    }
  }

  /// Private workspaces and unused New Pages stay here.
  func testRecordsLeaveOutPrivateWorkspacesAndFreshPages() {
    let library = BrowserLibrary()
    let work = Fixture.workspace("Work", in: library)
    let page = Fixture.tab("https://example.com", title: "Example", in: work)
    let fresh = BrowserTab(url: BrowserTab.newPageURL)
    work.addToTabs(fresh)
    let secret = Fixture.workspace("Secret", in: library)
    secret.isPrivate = true
    let hidden = Fixture.tab("https://secret.example", in: secret)
    library.saveLinkRule(LinkRule(text: "secret.example", workspaceID: secret.id))

    let records = LiveSyncRecords.all(LiveSyncSources(library: library))
    let ids = Set(records.keys.map(\.string))
    XCTAssertTrue(ids.contains("workspace/\(work.id.uuidString)"))
    XCTAssertTrue(ids.contains("page/\(page.id.uuidString)"))
    for gone in [fresh.id, hidden.id] { XCTAssertFalse(ids.contains("page/\(gone.uuidString)")) }
    XCTAssertFalse(ids.contains("workspace/\(secret.id.uuidString)"))
    XCTAssertEqual(records[LiveRecordKey(LiveSyncRecords.workspace, work.id.uuidString)]?["autoClosing"], .bool(false),
                   "sent under its old name, false, so a Mac on an earlier build stops closing it")
    XCTAssertFalse(records.keys.contains { $0.collection == LiveSyncRecords.rule }, "a private workspace's rule stays here")
    XCTAssertNotNil(records[LiveRecordKey(LiveSyncRecords.site, LiveSyncRecords.defaultSiteID)])
    XCTAssertNotNil(records[LiveRecordKey(LiveSyncRecords.settings, LiveSyncRecords.libraryID)])
    XCTAssertNotNil(records[LiveRecordKey(LiveSyncRecords.profile, BrowserProfile.personalID.uuidString)])
  }

  /// This Mac's own Junk drawer from an earlier build goes at load, and its record stays on the server: deleted, an older
  /// Mac would put it back, over and over.
  func testAnOlderMacsJunkDrawerRecordIsLeftOnTheServer() {
    let library = BrowserLibrary()
    Fixture.tab("https://a.example", in: Fixture.workspace("Junk drawer", in: library, id: Workspace.formerJunkDrawerID))
    let sources = LiveSyncSources(library: library)
    let old = LiveRecordKey(LiveSyncRecords.workspace, Workspace.formerJunkDrawerID.uuidString)
    let own = LiveRecordKey(LiveSyncRecords.workspace, Workspace.junkDrawerID.uuidString)
    _ = library.changeLog.drain()
    SessionStore.adoptFormerInboxes(in: library)
    let sent = LiveSyncRecords.records(for: library.changeLog.drain(), in: sources)
    XCTAssertFalse(sent.keys.contains(old))
    XCTAssertTrue(sent.keys.contains(own))

    var state = LiveSyncState()
    state.base[old.string] = .init(fields: ["title": .string("Quick")], times: ["title": 1], deletedAt: nil, device: "older")
    LiveSyncEngine.diffAll(LiveSyncRecords.all(sources), collections: LiveSyncRecords.structure, state: &state, now: 10,
                           held: LiveSyncRecords.formerInboxRecords)
    XCTAssertNil(state.pending[old.string])
    XCTAssertNotNil(state.pending[own.string])
  }

  func testAnOlderMacsRuleNamingItsInboxAppliesToTheWorkspaceItIsNow() {
    let library = BrowserLibrary()
    let junk = Fixture.workspace("Junk drawer", in: library, id: Workspace.junkDrawerID)
    let sources = LiveSyncSources(library: library)
    for legacy in [Workspace.externalLinksID, Workspace.formerJunkDrawerID] {
      let id = UUID()
      let key = LiveRecordKey(LiveSyncRecords.rule, id.uuidString)
      let fields: LiveFields = ["text": .string("\(id).example"), "workspace": .string(legacy.uuidString)]
      let (result, _) = LiveSyncApplier(sources: sources).apply(LiveApplyPlan(upserts: [key: fields]))
      XCTAssertTrue(result.failed.isEmpty)
      XCTAssertEqual(library.linkRules.first(where: { $0.id == id })?.workspaceID, junk.id)
      XCTAssertEqual(LiveSyncRecords.all(sources)[key]?["workspace"], .string(junk.id.uuidString))
    }
  }

  /// A Mac on an earlier build keeps sending the Junk drawer it has for itself: its record makes nothing here, not even
  /// again a workspace the person deleted, and changes and deletes nothing.
  func testAnOlderMacsOwnJunkDrawerMakesChangesAndDeletesNothing() {
    let library = BrowserLibrary()
    let home = Fixture.workspace("Home", in: library)
    let sources = LiveSyncSources(library: library)
    let applier = LiveSyncApplier(sources: sources)
    let old = LiveRecordKey(LiveSyncRecords.workspace, Workspace.formerJunkDrawerID.uuidString)
    let own = LiveRecordKey(LiveSyncRecords.workspace, Workspace.junkDrawerID.uuidString)
    let sent = LiveApplyPlan(upserts: [old: ["incognito": .bool(false), "title": .string("Quick"), "icon": .string("⚡️"), "order": .number(0)]])
    func applyOld(_ why: String, line: UInt = #line) {
      let (result, summary) = applier.apply(sent)
      XCTAssertEqual(result.failed, [old], why, line: line)
      XCTAssertTrue(summary.isEmpty, why, line: line)
      XCTAssertTrue(summary.republish.isEmpty, "\(why): nothing goes back, or the two Macs would never stop", line: line)
    }
    applyOld("with none here")
    XCTAssertEqual(library.workspaces, [home])

    let junk = Fixture.workspace("Links", in: library, id: Workspace.junkDrawerID)
    let page = Fixture.tab("https://kept.example", in: junk)
    let record = LiveSyncRecords.record(for: own, in: sources)
    applyOld("with one here")
    _ = applier.apply(LiveApplyPlan(deletes: [old]))
    XCTAssertEqual(library.workspaces, [home, junk], "the old one's delete isn't this one's")
    XCTAssertEqual(junk.tabs, [page])
    XCTAssertEqual(LiveSyncRecords.record(for: own, in: sources), record)
    XCTAssertNil(LiveSyncRecords.record(for: old, in: sources), "nothing is sent under the old id")

    _ = applier.apply(LiveApplyPlan(deletes: [own]))
    XCTAssertEqual(library.workspaces, [home])
    applyOld("deleted here")
    XCTAssertEqual(library.workspaces, [home], "it stays deleted")
  }

  /// A page or folder in an older Mac's own Junk drawer goes to the workspace it is now, made when it's missing: no page is
  /// lost.
  func testAPageInAnOlderMacsJunkDrawerGoesToTheWorkspaceItIsNow() throws {
    let library = BrowserLibrary()
    let home = Fixture.workspace("Home", in: library)
    let agents = library.ensureAgents()
    let sources = LiveSyncSources(library: library)
    let applier = LiveSyncApplier(sources: sources)
    let former = LiveValue.string(Workspace.formerJunkDrawerID.uuidString)
    let folder = UUID(), filed = UUID(), later = UUID()
    let pageKey = LiveRecordKey(LiveSyncRecords.page, filed.uuidString)
    let (result, _) = applier.apply(LiveApplyPlan(upserts: [
      LiveRecordKey(LiveSyncRecords.folder, folder.uuidString): ["workspace": former, "name": .string("Later")],
      pageKey: ["workspace": former, "url": .string("https://filed.example"), "title": .string("Filed"), "folder": .string(folder.uuidString)],
    ]))
    XCTAssertTrue(result.failed.isEmpty)
    XCTAssertEqual(library.workspaces.map(\.id), [home.id, Workspace.junkDrawerID, agents.id])
    let junk = try XCTUnwrap(library.workspace(withID: Workspace.junkDrawerID))
    XCTAssertEqual(junk.title, Workspace.junkDrawerTitle)
    XCTAssertEqual(junk.folders.map(\.id), [folder])
    XCTAssertEqual(junk.tabs.map(\.id), [filed])
    XCTAssertEqual(junk.tabs.first?.folderID, folder)
    XCTAssertEqual(LiveSyncRecords.record(for: pageKey, in: sources)?["workspace"], .string(junk.id.uuidString), "sent as in this one")

    junk.title = "Links"
    _ = applier.apply(LiveApplyPlan(upserts: [LiveRecordKey(LiveSyncRecords.page, later.uuidString):
                                                ["workspace": former, "url": .string("https://later.example")]]))
    XCTAssertEqual(library.workspaces.count, 3)
    XCTAssertEqual(Set(junk.tabs.map(\.id)), [filed, later])
    XCTAssertEqual(junk.title, "Links", "the person's name for it stays")
  }

  /// Another Mac's switches and notification setting are named in the summary: the app re-applies what Chromium holds
  /// (third-party cookies, sign-in prompts, the notifications default) without a relaunch.
  func testAnotherMacsSwitchesAndNotificationSettingAreNamedInTheSummary() throws {
    let library = BrowserLibrary()
    let preferences = Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("live-switches-"))!)
    preferences.allowThirdPartyCookies = false
    preferences.allowSignInPrompts = true
    preferences.notificationSetting = .all
    let applier = LiveSyncApplier(sources: LiveSyncSources(library: library, preferences: preferences))
    let key = LiveRecordKey(LiveSyncRecords.settings, LiveSyncRecords.preferencesID)
    let (_, summary) = applier.apply(LiveApplyPlan(upserts: [key: [
      AppPreference.allowThirdPartyCookies.rawValue: .bool(true),
      AppPreference.allowSignInPrompts.rawValue: .bool(true),
      // Half of Websites › Default settings › Engine (`DefaultEngineChoice`): the account's, as the default row's engine.
      AppPreference.playProtectedVideoWithWebKit.rawValue: .bool(false),
      "notifications": .string(WebNotificationSetting.none.rawValue),
    ]]))
    XCTAssertTrue(preferences.allowThirdPartyCookies)
    XCTAssertFalse(preferences.playProtectedVideoWithWebKit, "the Engine picker's protected video half syncs")
    XCTAssertEqual(Set(summary.changedSwitches), [.allowThirdPartyCookies, .playProtectedVideoWithWebKit], "only what changed")
    XCTAssertTrue(summary.notificationSettingChanged)
    let (_, again) = applier.apply(LiveApplyPlan(upserts: [key: ["notifications": .string(WebNotificationSetting.none.rawValue)]]))
    XCTAssertFalse(again.notificationSettingChanged, "the same value again changes nothing")
  }

  func testRecordsNamingExternalLinksCannotChangePagesOrFolders() throws {
    let library = BrowserLibrary()
    let junk = Fixture.workspace("Junk drawer", in: library, id: Workspace.junkDrawerID)
    let folder = PageFolder(name: "Reading")
    junk.insertFolder(folder)
    let page = Fixture.tab("https://existing.example", title: "Original", in: junk)
    page.setMembership(FolderMembership(folderID: folder.id))
    let sources = LiveSyncSources(library: library)
    let applier = LiveSyncApplier(sources: sources)
    let previous = LiveSyncRecords.all(sources)
    let legacy = Workspace.externalLinksID.uuidString
    let workspaceKey = LiveRecordKey(LiveSyncRecords.workspace, legacy)
    let pageKey = LiveRecordKey(LiveSyncRecords.page, page.id.uuidString)
    let folderKey = LiveRecordKey(LiveSyncRecords.folder, folder.id.uuidString)
    let oldPage = try XCTUnwrap(previous[pageKey])
    let oldFolder = try XCTUnwrap(previous[folderKey])

    let (result, summary) = applier.apply(LiveApplyPlan(upserts: [
      workspaceKey: ["title": .string("External links")],
      pageKey: ["workspace": .string(legacy), "url": .string("https://other.example"), "title": .string("Other")],
      folderKey: ["workspace": .string(legacy), "name": .string("Other")],
    ]))
    XCTAssertEqual(result.failed, [workspaceKey, pageKey, folderKey])
    XCTAssertTrue(summary.isEmpty)
    XCTAssertEqual(library.workspaces, [junk])
    XCTAssertTrue(junk.tabs.first === page)
    XCTAssertTrue(junk.folder(withID: folder.id) === folder)
    let current = LiveSyncRecords.all(sources)
    XCTAssertEqual(current[pageKey], oldPage)
    XCTAssertEqual(current[folderKey], oldFolder)

    // A patch without a workspace field still edits the existing record.
    let (patch, _) = applier.apply(LiveApplyPlan(upserts: [
      pageKey: ["title": .string("Edited")],
      folderKey: ["name": .string("Edited")],
    ]))
    XCTAssertTrue(patch.failed.isEmpty)
    XCTAssertEqual(page.title, "Edited")
    XCTAssertEqual(folder.name, "Edited")
  }

  func testEveryRecordOfACollectionHasEveryField() {
    let library = BrowserLibrary()
    let work = Fixture.workspace("Work", in: library)
    let root = Fixture.tab("https://example.com/a", in: work)
    let child = Fixture.tab("https://example.com/b", in: work, parent: root)
    child.overriddenTitle = "Mine"
    let records = LiveSyncRecords.all(LiveSyncSources(library: library))
    let a = records[LiveRecordKey(LiveSyncRecords.page, root.id.uuidString)]!
    let b = records[LiveRecordKey(LiveSyncRecords.page, child.id.uuidString)]!
    XCTAssertEqual(Set(a.keys), Set(b.keys))
    XCTAssertEqual(a["overriddenTitle"], .null)
    XCTAssertEqual(b["parent"], .string(root.id.uuidString))
  }
}

/// Two Macs on one server (`FakeLiveServer`), each with its own library and live sync.
@MainActor
final class LiveSyncTwoMacsTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  /// A edits, pushes; B pulls.
  private func exchange() async throws {
    try await a.round()
    try await b.round()
  }

  /// While the doorbell brings the other Macs' changes and nothing here waits, the poll rests; it polls again as soon as
  /// it's needed: changes here waiting to go up, the doorbell dropping, a failed sync.
  func testThePollRestsWhileTheDoorbellCarriesSyncAndWakesWhenItCant() async throws {
    let bells = FakeDoorbells()
    ConvexDoorbell.factoryForTests = bells
    defer { ConvexDoorbell.factoryForTests = nil }
    server.rings = true
    a.configureLive = { live in live.usesDoorbell = true }
    try await a.start()
    XCTAssertFalse(a.live.isDoorbellConnected, "not until the doorbell answers")
    XCTAssertTrue(a.live.pollNeeded)
    bells.ring(server)
    try await a.settle()
    XCTAssertTrue(a.live.isDoorbellConnected)
    XCTAssertFalse(a.live.pollNeeded, "the doorbell carries sync and nothing waits")
    XCTAssertTrue(a.live.pollRests, "it rests")

    Fixture.workspace("Waits to go up", in: a.library)
    a.session.flush()
    try await a.settle()
    XCTAssertTrue(a.live.state.hasPending, "the push waits (its delay is an hour here)")
    XCTAssertTrue(a.live.pollNeeded)
    XCTAssertFalse(a.live.pollRests, "changes waiting: it polls")
    await a.live.syncNow()
    try await a.settle()
    XCTAssertFalse(a.live.state.hasPending)
    XCTAssertTrue(a.live.pollRests, "gone up: it rests again")

    bells.drop()
    XCTAssertFalse(a.live.isDoorbellConnected)
    XCTAssertFalse(a.live.pollRests, "the doorbell dropped: it polls")

    // A change still waiting at a quit goes up first at the next launch.
    await a.live.syncNow()
    Fixture.workspace("Goes up first", in: a.library)
    a.session.flush()
    try await a.settle()
    XCTAssertTrue(a.live.state.hasPending)
    try await a.relaunch()
    XCTAssertFalse(a.live.state.hasPending, "gone up with the launch's sync")
    XCTAssertEqual(bells.listening, 1, "a launch with something to send listens too")

    // Sync turned off and on again while a pull is on its way: that pull's end says nothing for the new start.
    @MainActor final class Held { var letGo: CheckedContinuation<Void, Never>? }
    let held = Held()
    server.beforePull = { await Task { @MainActor in await withCheckedContinuation { held.letGo = $0 } }.value }
    let cut = Task { await a.live.syncNow() }
    await untilDone({ held.letGo != nil }, "the pull starts")
    server.beforePull = nil
    a.sync.setAutoSync([], showNotification: false)
    a.live.refresh()
    XCTAssertEqual(bells.listening, 0, "off: it listens no more")
    Fixture.workspace("Made while off", in: a.library)
    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    a.live.refresh()
    await untilDone({ a.live.state.hasPending }, "the new start has something to send")
    held.letGo?.resume()
    await cut.value
    try await a.settle()
    XCTAssertFalse(a.live.state.hasPending, "gone up with the new start's sync")
    XCTAssertEqual(bells.listening, 1, "on again with something to send, it listens too")
  }

  func testWhatOneMacMakesShowsOnTheOther() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    work.icon = "💼"
    let root = Fixture.tab("https://example.com/root", title: "Root", in: work)
    let child = Fixture.tab("https://example.com/child", title: "Child", in: work, parent: root)
    let other = Fixture.tab("https://example.com/other", title: "Other", in: work)
    let folder = PageFolder(name: "Projects", icon: "📁")
    work.insertFolder(folder)
    let divider = PageDivider(name: "Reading")
    folder.insertDivider(divider, at: 0)
    other.setMembership(FolderMembership(folderID: folder.id, dividerID: divider.id))
    let profile = BrowserProfile(name: "Client", color: .green)
    a.library.addProfile(profile)
    let mail = Fixture.workspace("Mail", in: a.library)
    mail.profileID = profile.id
    let favorite = BrowserTab(url: URL(string: "https://calendar.example")!, title: "Calendar")
    a.library.insertFavorite(favorite, in: .shared)
    let site = PagePreference(host: "www.news.example")
    site.zoomFactor = 1.25
    site.engine = .webkit
    a.library.addPagePreference(site)
    let engineOnly = PagePreference(host: "video.example")
    engineOnly.engine = .chromium
    a.library.addPagePreference(engineOnly)
    a.library.defaultPagePreference.engine = .webkit  // "Use WebKit for everything"
    a.library.saveLinkRule(LinkRule(text: "github.com", workspaceID: work.id))
    // Tidied as the app does after a change (asynchronously), so both Macs have the same folder anchors.
    FolderLayout.normalize(work)
    try await a.start()
    try await b.start()
    for ws in b.library.workspaces { FolderLayout.normalize(ws) }
    try await b.round()

    let ws = try XCTUnwrap(b.workspace("Work"))
    XCTAssertEqual(ws.id, work.id)
    XCTAssertEqual(ws.icon, "💼")
    XCTAssertEqual(ws.tabs.map(\.title), ["Root", "Child", "Other"])
    XCTAssertEqual(ws.tabs[1].parent?.id, root.id)
    XCTAssertEqual(ws.tabs[1].id, child.id)
    XCTAssertEqual(ws.folder(withID: folder.id)?.name, "Projects")
    XCTAssertEqual(ws.folder(withID: folder.id)?.dividers.map(\.name), ["Reading"])
    XCTAssertEqual(b.page("Other")?.membership, FolderMembership(folderID: folder.id, dividerID: divider.id))
    XCTAssertEqual(b.library.profile(withID: profile.id)?.name, "Client")
    XCTAssertEqual(b.workspace("Mail")?.profileID, profile.id)
    XCTAssertEqual(b.library.favorites(in: .shared).map(\.title), ["Calendar"])
    XCTAssertEqual(b.library.pagePreferences.first { $0.host == "news.example" }?.zoomFactor, 1.25)
    XCTAssertEqual(b.library.pagePreferences.first { $0.host == "news.example" }?.engine, .webkit, "a site's Engine")
    XCTAssertEqual(b.library.pagePreferences.first { $0.host == "video.example" }?.engine, .chromium, "a row with only its Engine")
    XCTAssertEqual(b.library.defaultPagePreference.engine, .webkit, "the default row's")
    XCTAssertEqual(b.library.linkRules.map(\.text), ["github.com"])
    XCTAssertFalse(a.live.state.hasPending)
    XCTAssertFalse(b.live.state.hasPending, "what came down isn't sent back")
  }

  /// The workspace an earlier build's Junk drawer became is one like any other: its name, icon, place and delete go both ways.
  func testTheFormerJunkDrawerSyncsAsAnyWorkspace() async throws {
    let junk = Fixture.workspace("Junk drawer", in: a.library, id: Workspace.junkDrawerID)
    junk.icon = "⚡️"
    let work = Fixture.workspace("Work", in: a.library)
    Fixture.tab("https://example.com/a", title: "A", in: junk)
    try await a.start()
    try await b.start()
    let there = try XCTUnwrap(b.workspace("Junk drawer"))
    XCTAssertEqual(there.id, junk.id)
    XCTAssertEqual(there.icon, "⚡️")

    let onB = BrowserActions(library: b.library, preferences: b.preferences, effects: RecordingEffects())
    onB.editWorkspace(there, title: "Links", icon: "📎")
    onB.moveWorkspaceDown(there)
    try await b.round()
    try await a.round()
    XCTAssertEqual(junk.title, "Links")
    XCTAssertEqual(junk.icon, "📎")
    XCTAssertEqual(a.library.workspaces.map(\.id), [work.id, junk.id], "its place")

    onB.deleteWorkspace(there, undoable: false)
    try await b.round()
    try await a.round()
    XCTAssertEqual(a.library.workspaces.map(\.id), [work.id])
    XCTAssertNil(a.page("A"))
    try await exchange()
    XCTAssertEqual(b.library.workspaces.map(\.id), [work.id], "and it stays gone")
  }

  /// B updates after A: the Junk drawer B's earlier build had becomes the workspace A has had since, or deleted since.
  private func updateB(with pages: [String] = []) async throws {
    let own = Fixture.workspace("Junk drawer", in: b.library, id: Workspace.formerJunkDrawerID)
    own.icon = "⚡️"
    for page in pages { Fixture.tab("https://example.com/\(page)", title: page, in: own) }
    b.clock += 100
    try await b.relaunch()
    for _ in 0..<3 { try await exchange() }
  }

  func testAMacUpdatingLaterDoesntBringBackAnEmptyJunkDrawerDeletedElsewhere() async throws {
    for pulled in [true, false] {
      try await setUp()
      Fixture.workspace("Work", in: a.library)
      let junk = Fixture.workspace("Junk drawer", in: a.library, id: Workspace.junkDrawerID)
      try await a.start()
      try await b.start()
      BrowserActions(library: a.library, preferences: a.preferences, effects: RecordingEffects()).deleteWorkspace(junk, undoable: false)
      try await a.round()
      // B on its earlier build heard of the delete, or slept through it.
      if pulled { try await b.round() }

      try await updateB()
      XCTAssertNil(a.library.workspace(withID: Workspace.junkDrawerID), "heard of it: \(pulled)")
      XCTAssertNil(b.library.workspace(withID: Workspace.junkDrawerID), "heard of it: \(pulled)")
      XCTAssertNotNil(server.row("workspace", Workspace.junkDrawerID.uuidString)?.deletedAt)
      XCTAssertNotNil(b.workspace("Work"))
    }
  }

  func testAMacUpdatingLaterKeepsThePagesOfAJunkDrawerDeletedElsewhere() async throws {
    for pulled in [true, false] {
      try await setUp()
      Fixture.workspace("Work", in: a.library)
      try await a.start()
      try await b.start()
      let junk = Fixture.workspace("Junk drawer", in: a.library, id: Workspace.junkDrawerID)
      try await a.round()
      if pulled { try await b.round() }
      BrowserActions(library: a.library, preferences: a.preferences, effects: RecordingEffects()).deleteWorkspace(junk, undoable: false)
      try await a.round()
      if pulled { try await b.round() }

      try await updateB(with: ["Mine"])
      for (mac, name) in [(a!, "A"), (b!, "B")] {
        XCTAssertEqual(mac.page("Mine")?.workspace?.id, Workspace.junkDrawerID, "\(name), heard of it: \(pulled)")
      }
    }
  }

  func testAMacUpdatingLaterTakesWhatWasDoneToJunkDrawerElsewhere() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    try await a.start()
    try await b.start()
    let junk = Fixture.workspace("Junk drawer", in: a.library, id: Workspace.junkDrawerID)
    let onA = BrowserActions(library: a.library, preferences: a.preferences, effects: RecordingEffects())
    onA.editWorkspace(junk, title: "Links", icon: "📎")
    onA.moveWorkspaceUp(junk)
    try await a.round()

    try await updateB(with: ["Mine"])
    for (mac, name) in [(a!, "A"), (b!, "B")] {
      let there = try XCTUnwrap(mac.library.workspace(withID: Workspace.junkDrawerID), name)
      XCTAssertEqual(there.title, "Links", name)
      XCTAssertEqual(there.icon, "📎", name)
      XCTAssertEqual(there.tabs.map(\.title), ["Mine"], name)
      XCTAssertEqual(mac.library.workspaces.map(\.id), [junk.id, work.id], name)
    }
  }

  /// A page an older Mac puts in its own Junk drawer brings an archived one back into sight, on every Mac.
  func testAPageForAnArchivedJunkDrawerBringsItBack() async throws {
    Fixture.workspace("Work", in: a.library)
    let junk = Fixture.workspace("Junk drawer", in: a.library, id: Workspace.junkDrawerID)
    try await a.start()
    try await b.start()
    BrowserActions(library: a.library, preferences: a.preferences, effects: RecordingEffects()).archiveWorkspace(junk)
    try await exchange()
    XCTAssertTrue(a.library.archivedWorkspaces.contains(junk))

    let page = UUID()
    server.inject("page", page.uuidString, device: "older", create: true, fields: [
      "workspace": Workspace.formerJunkDrawerID.uuidString, "url": "https://example.com/late", "title": "Late",
    ], at: a.clock * 1000 + 500)
    for _ in 0..<2 { try await exchange() }
    for (mac, name) in [(a!, "A"), (b!, "B")] {
      let there = try XCTUnwrap(mac.library.workspaces.first { $0.id == Workspace.junkDrawerID }, name)
      XCTAssertNil(there.archivedTimestamp, name)
      XCTAssertEqual(there.tabs.map(\.id), [page], name)
    }
  }

  /// A workspace archived on another Mac stops its pages here (`willArchivePages`) while they're still found by their ids,
  /// wherever each ends up in the same sync; unarchived there, it's back with them. Nothing goes back to the server.
  func testAWorkspaceArchivedOnAnotherMacStopsItsPagesHere() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let reading = Fixture.workspace("Reading", in: a.library)
    let shelved = Fixture.workspace("Shelved", in: a.library)
    let stays = Fixture.tab("https://example.com/stays", title: "Stays", in: reading)
    let movesOut = Fixture.tab("https://example.com/out", title: "Moves out", in: reading)
    let movesIn = Fixture.tab("https://example.com/in", title: "Moves in", in: work)
    let movesLater = Fixture.tab("https://example.com/later", title: "Moves later", in: work)
    let other = Fixture.tab("https://example.com/other", title: "Other", in: work)
    Fixture.tab("https://example.com/shelved", title: "Shelved page", in: shelved)
    var stopped: [[String]] = []
    b.configureLive = { [unowned self] live in
      live.willArchivePages = { pages in
        XCTAssertTrue(pages.allSatisfy { self.b.library.tab(withID: $0.id) === $0 }, "still found by their ids")
        stopped.append(pages.compactMap(\.title).sorted())
      }
    }
    try await a.start()
    try await b.start()
    XCTAssertEqual(stopped, [])
    let actions = BrowserActions(library: a.library, preferences: a.preferences, effects: RecordingEffects())
    b.loaded = Set(b.library.workspaces.flatMap(\.tabs).map(\.id))

    actions.archiveWorkspace(shelved)
    work.insertIntoTabs(movesOut, at: 0)
    reading.insertIntoTabs(movesIn, at: 0)
    actions.archiveWorkspace(reading)
    try await exchange()
    XCTAssertEqual(stopped, [["Moves in", "Shelved page", "Stays"]], "not the one moved out as its workspace was archived")
    let there = try XCTUnwrap(b.library.archivedWorkspaces.first { $0.id == reading.id })
    XCTAssertEqual(Set(there.tabs.map(\.id)), [stays.id, movesIn.id])
    XCTAssertTrue(there.tabs.allSatisfy { !$0.liveState.pendingDeletion }, "none marked done")

    reading.insertIntoTabs(movesLater, at: 0)
    try await exchange()
    XCTAssertEqual(stopped.dropFirst(), [["Moves later"]], "moved to one archived already")

    // Nothing of it goes back up.
    func rows() -> [String: Int] {
      Dictionary(uniqueKeysWithValues: (server.rows("workspace") + server.rows("page")).map { ("\($0.collection)/\($0.id)", $0.seq) })
    }
    let pushed = rows()
    try await b.round()
    XCTAssertFalse(b.live.state.hasPending)
    XCTAssertEqual(rows(), pushed)

    actions.unarchiveWorkspace(reading)
    try await exchange()
    let back = try XCTUnwrap(b.library.workspaces.first { $0.id == reading.id })
    XCTAssertEqual(Set(back.tabs.map(\.id)), [stays.id, movesIn.id, movesLater.id])
    XCTAssertEqual(stopped.count, 2, "nothing to stop on the way back")
    XCTAssertNil(back.archivedTimestamp)
    XCTAssertFalse(b.live.state.hasPending)
    BrowserActions(library: b.library, preferences: b.preferences, effects: RecordingEffects()).goToWorkspace(back)
    XCTAssertTrue(b.library.currentWorkspace === back, "it opens again")
    XCTAssertEqual(b.library.tab(withID: other.id)?.workspace?.id, work.id)

    // Turned back from incognito and archived before the other Mac synced: its pages there stop too.
    reading.isPrivate = true
    a.library.changeLog.touch(reading)
    try await exchange()
    XCTAssertEqual(stopped.count, 2, "incognito there: this Mac keeps its copy as it is")
    reading.isPrivate = false
    a.library.changeLog.touch(reading)
    for tab in reading.tabs { a.library.changeLog.touch(tab) }
    actions.archiveWorkspace(reading)
    try await exchange()
    XCTAssertEqual(stopped.dropFirst(2), [["Moves in", "Moves later", "Stays"]])
    XCTAssertTrue(b.library.archivedWorkspaces.contains { $0.id == reading.id })
  }

  /// The archive reaches a Mac whose sync was off meanwhile: its first sync after stops the pages opened since.
  func testAnArchiveMissedWhileSyncWasOffStopsThePagesAtTheNextSync() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    Fixture.tab("https://example.com/work", title: "Work page", in: work)
    let reading = Fixture.workspace("Reading", in: a.library)
    Fixture.tab("https://example.com/reading", title: "Reading page", in: reading)
    var stopped: [String] = []
    b.configureLive = { live in live.willArchivePages = { stopped += $0.compactMap(\.title) } }
    try await a.start()
    try await b.start()
    b.sync.setAutoSync([], showNotification: false)
    b.live.refresh()
    BrowserActions(library: a.library, preferences: a.preferences, effects: RecordingEffects()).archiveWorkspace(reading)
    try await a.round()
    XCTAssertEqual(stopped, [])

    try await b.relaunch()
    try await b.round()
    XCTAssertEqual(stopped, ["Reading page"])
    XCTAssertEqual(b.library.archivedWorkspaces.map(\.id), [reading.id])
  }

  func testATiedEmptyFolderDropKeepsItsOrderLocal() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let anchor = Fixture.tab("https://example.com/anchor", title: "Anchor", in: work)
    let first = PageFolder(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "First")
    let second = PageFolder(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, name: "Second")
    for folder in [first, second] {
      work.insertFolder(folder)
      folder.setAnchor(FolderAnchor(after: anchor.id))
    }
    try await a.start()
    try await b.start()
    let remote = try XCTUnwrap(b.workspace("Work"))
    @MainActor func shown(in workspace: Workspace) -> [UUID] { SidebarStripItems.items(for: workspace).map(\.id) }
    XCTAssertEqual(shown(in: remote), [anchor.id, first.id, second.id])

    let actions = BrowserActions(library: a.library, preferences: a.preferences, effects: RecordingEffects())
    let row = SidebarStripRow.strip(for: work, dragged: .folder(second))
    let gap = try XCTUnwrap(row.entries.first { $0.id == first.id }?.gapBefore)
    XCTAssertTrue(row.drop(.folder(second), at: .gap(gap), actions: actions))
    XCTAssertEqual(shown(in: work), [anchor.id, second.id, first.id])
    try await exchange()
    XCTAssertEqual(shown(in: remote), [anchor.id, first.id, second.id], "the receiving Mac keeps its own order for the tied folders")
  }

  func testEditsGoBothWaysWithoutAFullSession() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let page = Fixture.tab("https://example.com/a", title: "A", in: work)
    try await a.start()
    try await b.start()
    let pushes = server.pushes

    // B renames and adds a page; A sees both.
    b.page("A")?.overriddenTitle = "Renamed"
    Fixture.tab("https://example.com/b", title: "B", in: try XCTUnwrap(b.workspace("Work")))
    try await b.round()
    try await a.round()
    XCTAssertEqual(page.overriddenTitle, "Renamed")
    XCTAssertEqual(work.tabs.map(\.title), ["A", "B"])
    XCTAssertEqual(server.pushes, pushes + 1, "one push carried both")

    // A closes the page; it goes on B.
    work.removeFromTabs(page)
    try await exchange()
    XCTAssertEqual(b.workspace("Work")?.tabs.map(\.title), ["B"])
    XCTAssertTrue(server.row("page", page.id.uuidString)?.deletedAt != nil)
  }

  /// Dew has no snooze: a page a Mac on an earlier build snoozes stays an ordinary page here, in Main
  /// where it was, and this Mac's next change to it sends it awake.
  func testAPageSnoozedOnAnEarlierBuildStaysShownAndGoesBackAwake() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    Fixture.tab("https://example.com/a", title: "A", in: work)
    let page = Fixture.tab("https://example.com/b", title: "B", in: work)
    try await a.start()
    try await b.start()
    let id = page.id.uuidString

    server.inject("page", id, device: "mac-old", fields: ["snooze": Date().timeIntervalSince1970 + 3600])
    try await exchange()
    let ws = try XCTUnwrap(b.workspace("Work"))
    XCTAssertEqual(ws.primaryTabs.map(\.title), ["A", "B"], "still in Main, in its place")
    XCTAssertFalse(b.live.state.hasPending, "taking it in sends nothing back")

    b.page("B")?.overriddenTitle = "Renamed"
    try await b.round()
    XCTAssertTrue(server.row("page", id)?.fields["snooze"] is NSNull, "the change carries it awake")
  }

  func testARenameOnOneMacAndAMoveOnTheOtherBothSurvive() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    Fixture.workspace("Play", in: a.library)
    Fixture.tab("https://example.com/a", title: "A", in: work)
    try await a.start()
    try await b.start()

    // Both edit the same page while apart.
    server.offline = true
    a.clock += 10
    a.page("A")?.overriddenTitle = "Renamed on A"
    try await a.round()
    b.clock += 20
    let bPage = try XCTUnwrap(b.page("A"))
    bPage.workspace?.removeFromTabs(bPage)
    try XCTUnwrap(b.workspace("Play")).addToTabs(bPage)
    try await b.round()
    server.offline = false

    try await a.round()
    try await b.round()
    try await a.round()
    for mac in [a!, b!] {
      XCTAssertEqual(mac.page("A")?.overriddenTitle, "Renamed on A")
      XCTAssertEqual(mac.page("A")?.workspace?.title, "Play")
      XCTAssertFalse(mac.live.state.hasPending)
    }
  }

  func testAnEditMadeOfflineEarlierLosesToALaterOne() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    Fixture.tab("https://example.com/a", title: "A", in: work)
    try await a.start()
    try await b.start()

    server.offline = true
    a.clock += 10
    a.page("A")?.overriddenTitle = "Earlier, offline"
    try await a.round()
    server.offline = false
    b.clock += 20
    b.page("A")?.overriddenTitle = "Later, online"
    try await b.round()
    // A comes back online much later: its edit keeps the time it was made.
    a.clock += 100
    try await a.round()
    try await b.round()
    XCTAssertEqual(a.page("A")?.overriddenTitle, "Later, online")
    XCTAssertEqual(b.page("A")?.overriddenTitle, "Later, online")
  }

  func testAPageClosedOnOneMacAndEditedEarlierOnTheOtherGoes() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let page = Fixture.tab("https://example.com/a", title: "A", in: work)
    Fixture.tab("https://example.com/b", title: "B", in: work)
    try await a.start()
    try await b.start()
    server.offline = true
    b.clock += 5
    b.page("A")?.pinned = true
    try await b.round()
    a.clock += 10
    work.removeFromTabs(page)
    try await a.round()
    server.offline = false
    try await a.round()
    try await b.round()
    XCTAssertNil(b.page("A"))
    XCTAssertNil(a.page("A"))
  }

  /// A page that goes on to an address too long for a record (a sign-in page carrying its whole request in `next=`) stays
  /// open on this Mac, with its own address, whether loaded or not; its record goes up shortened, and the other Mac gets
  /// that. Taken for a page with no record any more, it went up as a close, which came back and closed it here.
  func testAPageWhoseAddressGrowsTooLongStaysOpen() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let page = Fixture.tab("https://login.example/start", title: "Sign in", in: work)
    try await a.start()
    try await b.start()
    let long = "https://login.example/login?next=" + String(repeating: "a", count: LiveSyncRecords.maxURLLength)
    for loaded in [true, false] {
      a.loaded = loaded ? [page.id] : []
      page.url = URL(string: long + (loaded ? "&open" : "&unloaded"))!
      a.clock += 200
      try await a.round()
      try await a.round()
      XCTAssertTrue(work.tabs.contains(page), "loaded \(loaded): the page stays")
      XCTAssertEqual(page.url?.absoluteString, long + (loaded ? "&open" : "&unloaded"), "loaded \(loaded): with its own address")
      XCTAssertEqual(server.row("page", page.id.uuidString)?.fields["url"] as? String, "https://login.example/login")
      try await b.round()
      XCTAssertEqual(b.page("Sign in")?.url?.absoluteString, "https://login.example/login", "loaded \(loaded): the other Mac's")
      // The other Mac changes something else of it: its row comes back whole, with the shortened address, which is
      // this Mac's own, so the page keeps its long one.
      b.page("Sign in")?.overriddenTitle = loaded ? "Renamed open" : "Renamed unloaded"
      b.clock += 200
      try await b.round()
      try await a.round()
      XCTAssertEqual(page.overriddenTitle, loaded ? "Renamed open" : "Renamed unloaded")
      XCTAssertEqual(page.url?.absoluteString, long + (loaded ? "&open" : "&unloaded"), "loaded \(loaded): its address after the other Mac's edit")
    }
    // An address that can't sync even shortened (an inline page; a path too long by itself): the page stays, and its
    // record stays as it was, until the page is at one that can.
    let unsyncable = ["data:text/html," + String(repeating: "a", count: LiveSyncRecords.maxURLLength),
                      "https://login.example/" + String(repeating: "a", count: LiveSyncRecords.maxURLLength)]
    for address in unsyncable {
      a.loaded = [page.id]
      page.url = URL(string: address)!
      a.clock += 200
      try await a.round()
      try await a.round()
      XCTAssertTrue(work.tabs.contains(page), "\(address.prefix(5)): the page stays")
      XCTAssertEqual(page.url?.absoluteString, address)
      XCTAssertEqual(server.row("page", page.id.uuidString)?.fields["url"] as? String, "https://login.example/login",
                     "\(address.prefix(5)): its record as it was")
      try await b.round()
      XCTAssertEqual(b.page("Sign in")?.url?.absoluteString, "https://login.example/login")
    }
    page.url = URL(string: "https://login.example/done")!
    a.clock += 200
    try await a.round()
    XCTAssertEqual(server.row("page", page.id.uuidString)?.fields["url"] as? String, "https://login.example/done", "then it syncs again")
    // Unloaded at such an address, the other Mac's edit doesn't take it back to the record's older one.
    a.loaded = []
    page.url = URL(string: unsyncable[0])!
    a.clock += 200
    try await a.round()
    b.page("Sign in")?.overriddenTitle = "Renamed inline"
    b.clock += 200
    try await b.round()
    try await a.round()
    XCTAssertEqual(page.overriddenTitle, "Renamed inline")
    XCTAssertEqual(page.url?.absoluteString, unsyncable[0], "an unloaded inline page keeps its own address")
    page.url = URL(string: "https://login.example/done")!
    a.clock += 200
    try await a.round()
    // A page that never had a record, at such an address, stays unsynced, as before.
    let inline = Fixture.tab(unsyncable[0], title: "Inline", in: work)
    a.clock += 200
    try await a.round()
    XCTAssertTrue(work.tabs.contains(inline))
    XCTAssertNil(server.row("page", inline.id.uuidString))
  }

  /// A favorite at an address too long for a record, and a pinned address that long: synced shortened, kept whole here
  /// through the other Mac's edits. Taken for one with no record, the favorite went up as gone and came back gone.
  func testALongFavoriteAndPinnedAddressStay() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let page = Fixture.tab("https://app.example/home", title: "Pinned", in: work)
    let favorite = BrowserTab(url: URL(string: "https://fav.example/start")!, title: "Favorite")
    a.library.insertFavorite(favorite, in: .shared)
    try await a.start()
    try await b.start()
    let long = "?next=" + String(repeating: "a", count: LiveSyncRecords.maxURLLength)
    favorite.url = URL(string: "https://fav.example/login" + long)!
    page.pinned = true
    page.pinnedURL = URL(string: "https://app.example/pinned" + long)!
    a.clock += 200
    try await a.round()
    try await a.round()
    XCTAssertEqual(a.library.allFavorites.map(\.id), [favorite.id], "the favorite stays")
    XCTAssertEqual(favorite.url?.absoluteString, "https://fav.example/login" + long)
    XCTAssertEqual(server.row("favorite", favorite.id.uuidString)?.fields["url"] as? String, "https://fav.example/login")
    XCTAssertEqual(server.row("page", page.id.uuidString)?.fields["pinnedUrl"] as? String, "https://app.example/pinned")
    try await b.round()
    XCTAssertEqual(b.library.allFavorites.first?.url?.absoluteString, "https://fav.example/login")
    XCTAssertEqual(b.page("Pinned")?.pinnedURL?.absoluteString, "https://app.example/pinned")
    // The other Mac edits both: their rows come back whole, with this Mac's own shortened addresses.
    b.library.allFavorites.first?.overriddenTitle = "Fav renamed"
    b.page("Pinned")?.overriddenTitle = "Pinned renamed"
    b.clock += 200
    try await b.round()
    try await a.round()
    XCTAssertEqual(favorite.overriddenTitle, "Fav renamed")
    XCTAssertEqual(favorite.url?.absoluteString, "https://fav.example/login" + long, "the favorite keeps its address")
    XCTAssertEqual(page.overriddenTitle, "Pinned renamed")
    XCTAssertEqual(page.pinnedURL?.absoluteString, "https://app.example/pinned" + long, "the page keeps its pinned address")
  }

  /// A name synced over one given here comes without that one's page, so a visit's name isn't taken for a typed one
  /// (`BrowserTab.takeSyncedName`); a sync that leaves the name as it is leaves its page too.
  func testASyncedNameDropsThePageOfTheNameBefore() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let page = Fixture.tab("https://app.example/home", title: "Home", in: work)
    try await a.start()
    try await b.start()
    let there = try XCTUnwrap(b.page("Home"))
    let url = try XCTUnwrap(there.url)
    there.takeVisitName("Kept", for: url)
    b.clock += 200
    try await b.round()
    try await a.round()
    XCTAssertEqual(page.overriddenTitle, "Kept")

    page.pinned = true
    a.clock += 200
    try await a.round()
    try await b.round()
    XCTAssertTrue(there.pinned)
    XCTAssertTrue(there.overriddenTitleFromVisit, "the name didn't change")
    XCTAssertNotNil(there.overriddenTitleAddress)

    page.overriddenTitle = nil
    a.clock += 200
    try await a.round()
    try await b.round()
    XCTAssertNil(there.overriddenTitle)
    XCTAssertNil(there.overriddenTitleAddress)
  }

  /// A favorite's home address goes to the other Mac. A Mac from before favorites had one sends none: that doesn't take
  /// this Mac's away, nor move it when the favorite's page goes elsewhere there.
  func testAFavoritesHomeSyncsAndAMacWithoutHomesLeavesIt() async throws {
    let portal = BrowserTab(url: URL(string: "https://sso.example/apps")!, title: "Apps")
    a.library.insertFavorite(portal, in: .shared)
    try await a.start()
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.library.allFavorites.first?.pinnedURL?.absoluteString, "https://sso.example/apps")

    // The other Mac on an earlier build: its favorite has no home, and its page goes on to another site.
    let older = BrowserTab(url: URL(string: "https://mail.example/inbox")!, title: "Mail")
    b.library.insertFavorite(older, in: .shared)
    older.pinnedURL = nil
    b.clock += 200
    try await b.round()
    try await a.round()
    let here = try XCTUnwrap(a.library.allFavorites.first { $0.id == older.id })
    XCTAssertEqual(here.pinnedURL?.absoluteString, "https://mail.example/inbox", "a home of its own here")
    older.url = URL(string: "https://crm.example/home")
    b.clock += 200
    try await b.round()
    try await a.round()
    XCTAssertEqual(here.url?.absoluteString, "https://crm.example/home")
    XCTAssertEqual(here.pinnedURL?.absoluteString, "https://mail.example/inbox", "its home stays")
    XCTAssertTrue(here.canGoBackToPinnedURL)
  }

  func testAnOpenPageKeepsWhatItShows() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let page = Fixture.tab("https://example.com/a", title: "A", in: work)
    try await a.start()
    try await b.start()
    let open = try XCTUnwrap(b.page("A"))
    b.loaded = [open.id]

    page.url = URL(string: "https://example.com/next")!
    page.title = "Next"
    a.clock += 200
    try await a.round()
    try await b.round()
    XCTAssertEqual(open.url?.absoluteString, "https://example.com/a", "an open page isn't navigated under the user")
    try await b.round()
    XCTAssertFalse(b.live.state.hasPending, "and its own URL isn't sent back")
    XCTAssertEqual(server.row("page", page.id.uuidString)?.fields["url"] as? String, "https://example.com/next")

    // Closed (unloaded) on B: the other Mac's URL applies with the next change.
    b.loaded = []
    page.title = "Next again"
    a.clock += 200
    try await a.round()
    try await b.round()
    XCTAssertEqual(open.title, "Next again")
  }

  func testJoiningMergesBothMacsSessions() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    Fixture.tab("https://example.com/a", title: "A", in: work)
    try await a.start()
    // B already has a copy of Work (as from a snapshot) with an older title, and a workspace of its own.
    let copy = Workspace(id: work.id, title: "Old title")
    b.library.addToWorkspaces(copy)
    Fixture.workspace("Only on B", in: b.library)
    try await b.start()
    try await a.round()
    XCTAssertEqual(b.workspace("Work")?.id, work.id, "the server's values win for what both have")
    XCTAssertNotNil(a.workspace("Only on B"), "what only B had went up")
    XCTAssertEqual(Set(a.library.workspaces.map(\.id)), Set(b.library.workspaces.map(\.id)))
  }

  func testAResetAccountStartsOver() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    Fixture.tab("https://example.com/a", title: "A", in: work)
    try await a.start()
    server.reset()
    work.title = "After reset"
    try await a.round()
    XCTAssertEqual(a.live.state.epoch, 1)
    XCTAssertEqual(server.row("workspace", work.id.uuidString)?.fields["title"] as? String, "After reset", "everything went up again")
    XCTAssertNotNil(server.row("page", work.tabs[0].id.uuidString))
  }

  func testPageOrderAndSubpagesMatch() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let one = Fixture.tab("https://example.com/1", title: "1", in: work)
    Fixture.tab("https://example.com/1a", title: "1a", in: work, parent: one)
    let two = Fixture.tab("https://example.com/2", title: "2", in: work)
    try await a.start()
    try await b.start()
    // Page 2 moves to the top on A.
    work.insertIntoTabs(two, at: 0)
    try await exchange()
    XCTAssertEqual(b.workspace("Work")?.tabs.map(\.title), ["2", "1", "1a"])
    XCTAssertEqual(work.tabs.map(\.title), ["2", "1", "1a"])

    // Both Macs at once: A sends page 1 to Side while B opens a subpage under it in Main. Neither Mac shows a Main
    // subpage of a Side page (it would show under page 2): it's a page of its own, as loading leaves it.
    let bWork = try XCTUnwrap(b.workspace("Work"))
    let bOne = try XCTUnwrap(b.page("1"))
    one.displayInSideView = true
    work.tabs.first { $0.title == "1a" }?.displayInSideView = true
    Fixture.tab("https://example.com/1b", title: "1b", in: bWork, parent: bOne)
    try await exchange()
    try await a.round()
    assertRuns(work, "A, page 1 sent to Side as B opened 1b under it")
    assertRuns(bWork, "B, page 1 sent to Side as B opened 1b under it")

    // A moves page 2's family to another workspace while B opens a subpage under it: B's isn't left with its page
    // in another workspace.
    let bTwo = try XCTUnwrap(b.page("2"))
    let away = Fixture.workspace("Away", in: a.library)
    let twoA = Fixture.tab("https://example.com/2a", title: "2a", in: work, parent: two)
    try await exchange()
    away.insertIntoTabs(two, at: 0)
    away.insertIntoTabs(twoA, at: 1)
    Fixture.tab("https://example.com/2b", title: "2b", in: bWork, parent: bTwo)
    try await exchange()
    assertRuns(bWork, "B, page 2 moved away as B opened 2b under it")
  }

  /// A side page attached to a main page (`BrowserTab.attachedToID`) is attached on the other Mac too, and detached there
  /// when it's detached here.
  func testAnAttachedSidePageIsAttachedOnTheOtherMac() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    let main = Fixture.tab("https://example.com/main", title: "Main", in: work)
    let side = Fixture.tab("https://example.com/side", title: "Side", in: work)
    side.displayInSideView = true
    try await a.start()
    try await b.start()
    side.attachedToID = main.id
    try await exchange()
    let bWork = try XCTUnwrap(b.workspace("Work"))
    let bMain = try XCTUnwrap(b.page("Main"))
    XCTAssertEqual(bWork.attachedSide(of: bMain)?.title, "Side")

    try XCTUnwrap(b.page("Side")).attachedToID = nil
    try await exchange()
    try await a.round()
    XCTAssertNil(work.attachedSide(of: main))
  }

  func testPrivateWorkspacesNeverGoUpAndArentTouched() async throws {
    let secret = Fixture.workspace("Secret", in: a.library)
    secret.isPrivate = true
    Fixture.tab("https://secret.example", title: "Secret page", in: secret)
    try await a.start()
    XCTAssertNil(server.row("workspace", secret.id.uuidString))
    XCTAssertNil(server.row("page", secret.tabs[0].id.uuidString))
    try await b.start()
    XCTAssertNil(b.workspace("Secret"))
  }

  /// B quits, and its buttons go back to Dew's while live sync is off; `knew`: whether live sync had run in a build that
  /// knows them (false: B was a build from before "Your buttons", which kept A's row without applying `buttons`).
  private func resetBButtonsOffline(knew: Bool) async throws {
    b.sync.setAutoSync([], showNotification: false)
    b.live.refresh()
    b.preferences.buttonLayout = .standard
    b.preferences.liveSyncKnowsButtons = knew
    try await b.relaunch()
    try await b.round()
    try await a.round()
  }

  func testButtonsFromAMacOnANewerBuildSurviveTheOtherMacsUpdate() async throws {
    try await a.start()
    try await b.start()
    XCTAssertFalse(b.preferences.liveSyncKnowsButtons, "a first sync from nothing saved isn't marked: its join applies the rows")
    a.preferences.buttonLayout.add(.pinMainPage, to: .topBar)
    a.preferences.buttonLayout.remove(.builtIn(.splitScreen), from: .topBar)
    let mine = a.preferences.buttonLayout
    try await Task.sleep(for: .milliseconds(50))  // the settings' observation notes the change
    try await exchange()
    XCTAssertEqual(b.preferences.buttonLayout, mine, "B on this build takes it at once")
    // B updates: its first live sync in this build takes A's layout from its copy of the row, and sends nothing back.
    try await resetBButtonsOffline(knew: false)
    XCTAssertEqual(b.preferences.buttonLayout, mine)
    XCTAssertEqual(a.preferences.buttonLayout, mine, "A keeps its buttons")
    XCTAssertTrue(b.preferences.liveSyncKnowsButtons)
    XCTAssertFalse(b.live.state.hasPending)
  }

  /// A site's `engine` the server's copy of a row has never had (an older build didn't send it), with no value here either,
  /// is no change (`LiveSyncRecords.absentIsNull`): nothing goes up. A value of this Mac's for it does.
  func testAFieldTheServerNeverHadIsNoChangeWhenItHasNoValueHere() {
    var state = LiveSyncState()
    let key = LiveRecordKey(LiveSyncRecords.site, "s/plain")
    state.base[key.string] = LiveSyncState.Base(fields: ["zoom": .number(1.5)], times: ["zoom": 100], deletedAt: nil, device: "mac-a")
    LiveSyncEngine.diff([key: ["zoom": .number(1.5), "engine": .null]], state: &state, now: 1_800_000_000_000)
    XCTAssertNil(state.pending[key.string], "no engine on either side: nothing to send")
    LiveSyncEngine.diff([key: ["zoom": .number(1.5), "engine": .string("webkit")]], state: &state, now: 1_800_000_000_000)
    XCTAssertEqual(state.pending[key.string]?.fields["engine"]?.value, .string("webkit"), "an Engine of this Mac's goes")
  }

  /// Websites' Engine choices (`DefaultEngineChoice`, sites' Engines) set on a Mac on this build survive the other Mac's
  /// update: its older build kept them in its copies of the rows without applying them (the protected video switch was
  /// per Mac there, sites' Engines weren't sent), and its first live sync in this build takes them and sends nothing back:
  /// no "on" for the switch it never set, no null for an Engine it never had, and nothing for rows without one.
  func testEngineChoicesFromAMacOnANewerBuildSurviveTheOtherMacsUpdate() async throws {
    let plain = PagePreference(host: "plain.example")
    plain.zoomFactor = 1.5
    a.library.addPagePreference(plain)
    try await a.start()
    try await b.start()
    a.preferences.playProtectedVideoWithWebKit = false
    a.library.defaultPagePreference.engine = .webkit
    let site = PagePreference(host: "video.example")
    site.engine = .chromium
    a.library.addPagePreference(site)
    try await Task.sleep(for: .milliseconds(50))  // the settings' observation notes the change
    try await exchange()
    XCTAssertFalse(b.preferences.playProtectedVideoWithWebKit, "B on this build takes the switch at once")
    XCTAssertEqual(b.library.defaultPagePreference.engine, .webkit, "and the default's Engine")
    // B was a build that kept the switch per Mac and synced no Engines: never set there, none on its rows.
    b.sync.setAutoSync([], showNotification: false)
    b.live.refresh()
    b.preferences.playProtectedVideoWithWebKit = true
    b.defaults.removeObject(forKey: Preferences.Keys.playProtectedVideoWithWebKit)
    b.library.defaultPagePreference.engine = nil
    b.library.pagePreferences.first { $0.host == "video.example" }?.engine = nil
    b.preferences.liveSyncKnowsSiteEngines = false
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertFalse(b.preferences.playProtectedVideoWithWebKit, "B takes the account's switch")
    XCTAssertEqual(b.library.defaultPagePreference.engine, .webkit, "and the default's Engine")
    XCTAssertEqual(b.library.pagePreferences.first { $0.host == "video.example" }?.engine, .chromium, "and a site's")
    XCTAssertFalse(a.preferences.playProtectedVideoWithWebKit, "A's Chromium isn't undone")
    XCTAssertEqual(a.library.defaultPagePreference.engine, .webkit, "nor its WebKit for everything")
    XCTAssertEqual(a.library.pagePreferences.first { $0.host == "video.example" }?.engine, .chromium, "nor its site's Engine")
    XCTAssertFalse(b.live.state.hasPending, "B sends nothing back, a row with no Engine included")
  }

  /// "Favorite rows" syncs as "Open new pages at" does (an older build's kept copy wins over this Mac's never-set
  /// default), and a set filled with more rows comes whole to a Mac whose rows (here or not yet synced) take fewer.
  func testFavoriteRowsSyncAndASetPastThisMacsRowsComesWhole() async throws {
    for i in 0..<9 { a.library.insertFavorite(BrowserTab(url: URL(string: "https://app\(i).example")!, title: "App \(i)"), in: .shared) }
    XCTAssertEqual(b.library.favoriteLimit, BrowserLibrary.defaultFavoriteLimit)
    try await a.start()
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.library.favorites(in: .shared).map(\.title), (0..<9).map { "App \($0)" }, "past six, all nine")
    XCTAssertFalse(b.live.state.hasPending, "nothing of them sent back")
    b.sync.setAutoSync([], showNotification: false)
    a.preferences.favoriteRows = 3
    try await Task.sleep(for: .milliseconds(50))
    try await a.round()
    // B was an older build that pulled A's rows into its copy without applying them: its first sync in this build takes
    // them and sends nothing back.
    b.live.refresh()
    b.defaults.removeObject(forKey: Preferences.Keys.favoriteRows)
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.preferences.favoriteRows, 3)
    XCTAssertEqual(a.preferences.favoriteRows, 3, "A's rows aren't taken back down to the default")
    XCTAssertFalse(b.live.state.hasPending)
    XCTAssertEqual(b.library.favorites(in: .shared).count, 9)
  }

  func testNewPagePositionSyncsAndSurvivesAnOlderBuildsUpdate() async throws {
    try await a.start()
    try await b.start()
    // Sync once before either Mac sets the preference (so B's saved snapshot lacks `newPagePosition`, as on an older
    // build that hasn't pulled A's change yet).
    try await exchange()
    b.sync.setAutoSync([], showNotification: false)
    a.preferences.newPagePosition = .bottom
    try await Task.sleep(for: .milliseconds(50))
    try await a.round()
    // B upgrades with a stale snapshot (no `newPagePosition` field in base, unset locally): it must not push its
    // implicit `.top` over A's `.bottom` before pulling.
    b.defaults.removeObject(forKey: Preferences.Keys.newPagePosition)
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.preferences.newPagePosition, .bottom, "B pulls A's bottom without pushing implicit top")
    XCTAssertEqual(a.preferences.newPagePosition, .bottom, "A's bottom preference isn't overwritten back to top")
    XCTAssertFalse(b.live.state.hasPending)
    // B was an older build that already pulled A's `newPagePosition: bottom` into its base without applying it: its
    // first live sync in this build takes the account's choice and sends nothing back.
    b.sync.setAutoSync([], showNotification: false)
    b.live.refresh()
    b.preferences.newPagePosition = .top
    b.defaults.removeObject(forKey: Preferences.Keys.newPagePosition)
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.preferences.newPagePosition, .bottom)
    XCTAssertEqual(a.preferences.newPagePosition, .bottom, "A's bottom preference isn't overwritten back to top")
    XCTAssertFalse(b.live.state.hasPending)
  }

  func testPageAfterClosingSyncsAndSurvivesAnOlderBuildsUpdate() async throws {
    func waitForPreferencesRecorded(on mac: LiveMac) async {
      for _ in 0..<200 where !mac.library.changeLog.pending.settings.contains(LiveSyncRecords.preferencesSetting) {
        await Task.yield()
      }
      XCTAssertTrue(mac.library.changeLog.pending.settings.contains(LiveSyncRecords.preferencesSetting))
    }
    try await a.start()
    try await b.start()
    try await exchange()
    b.sync.setAutoSync([], showNotification: false)
    a.preferences.pageAfterClosing = .lastVisited
    await waitForPreferencesRecorded(on: a)
    try await a.round()
    // B never set it and hasn't pulled A's choice: its default doesn't go up over it.
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.preferences.pageAfterClosing, .lastVisited)
    XCTAssertEqual(a.preferences.pageAfterClosing, .lastVisited, "A's choice isn't overwritten")
    XCTAssertFalse(b.live.state.hasPending)
    // B was an older build that pulled A's choice into its copy without applying it.
    b.sync.setAutoSync([], showNotification: false)
    b.live.refresh()
    b.preferences.pageAfterClosing = .nextInList
    b.defaults.removeObject(forKey: Preferences.Keys.pageAfterClosing)
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.preferences.pageAfterClosing, .lastVisited)
    XCTAssertEqual(a.preferences.pageAfterClosing, .lastVisited)
    XCTAssertFalse(b.live.state.hasPending)
  }

  func testWorkspaceSwitchLandingSyncsAndSurvivesAnOlderBuildsUpdate() async throws {
    func waitForPreferencesRecorded(on mac: LiveMac) async {
      for _ in 0..<200 where !mac.library.changeLog.pending.settings.contains(LiveSyncRecords.preferencesSetting) {
        await Task.yield()
      }
      XCTAssertTrue(mac.library.changeLog.pending.settings.contains(LiveSyncRecords.preferencesSetting))
    }
    try await a.start()
    try await b.start()
    try await exchange()
    b.sync.setAutoSync([], showNotification: false)
    a.preferences.workspaceSwitchLanding = .newPage
    await waitForPreferencesRecorded(on: a)
    try await a.round()
    // B upgrades with a stale snapshot (no `workspaceSwitchLanding` field in base, unset locally): it must not push
    // its implicit `.lastVisited` over A's `.newPage`.
    b.defaults.removeObject(forKey: Preferences.Keys.workspaceSwitchLanding)
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.preferences.workspaceSwitchLanding, .newPage, "B pulls A's new-page without pushing implicit default")
    XCTAssertEqual(a.preferences.workspaceSwitchLanding, .newPage, "A's preference isn't overwritten")
    XCTAssertFalse(b.live.state.hasPending)
    // B was an older build that already pulled A's `workspaceSwitchLanding: new-page` into its base without applying it.
    b.sync.setAutoSync([], showNotification: false)
    b.live.refresh()
    b.preferences.workspaceSwitchLanding = .lastVisited
    b.defaults.removeObject(forKey: Preferences.Keys.workspaceSwitchLanding)
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.preferences.workspaceSwitchLanding, .newPage)
    XCTAssertEqual(a.preferences.workspaceSwitchLanding, .newPage)
    XCTAssertFalse(b.live.state.hasPending)
    // Explicit round-trip back to `.lastVisited` syncs cleanly from A to B.
    a.preferences.workspaceSwitchLanding = .lastVisited
    await waitForPreferencesRecorded(on: a)
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.preferences.workspaceSwitchLanding, .lastVisited, "B syncs back to Last visited page")
    XCTAssertFalse(b.live.state.hasPending)
  }

  /// "Let agents control Dew" is turned on on each Mac by the person: another Mac's on doesn't turn it on here (a record
  /// the sync ledger could replay forged), but its off still turns it off.
  func testLetAgentsControlDewTakesOnlyAnOffFromSync() async throws {
    try await a.start()
    try await b.start()
    a.preferences.allowCommandLineControl = true
    try await Task.sleep(for: .milliseconds(50))  // the settings' observation notes the change
    try await exchange()
    XCTAssertFalse(b.preferences.allowCommandLineControl, "another Mac's on doesn't turn it on here")
    XCTAssertTrue(a.preferences.allowCommandLineControl, "and A keeps its own")
    // B's next change to another setting doesn't send its own "off" back over A's "on".
    b.preferences.showLinksOnHover.toggle()
    try await Task.sleep(for: .milliseconds(50))
    try await exchange()
    try await exchange()
    XCTAssertTrue(a.preferences.allowCommandLineControl, "A's switch stays on after B's later change")
    XCTAssertFalse(b.preferences.allowCommandLineControl, "and B's stays off")
    XCTAssertFalse(b.live.state.hasPending, "nothing left to send on B")
    b.preferences.allowCommandLineControl = true
    a.preferences.allowCommandLineControl = false
    try await Task.sleep(for: .milliseconds(50))
    try await exchange()
    XCTAssertFalse(b.preferences.allowCommandLineControl, "another Mac's off turns it off here")
    XCTAssertTrue(LiveSyncRecords.appliesFromSync(.showLinksOnHover, true), "other switches take an on")
  }

  func testANewerBuildsButtonsGoThroughThisBuildUntouched() async throws {
    try await a.start()
    try await b.start()
    // A is a newer build: tokens and a list this build doesn't know, more than this build's limits.
    let newer: [String: [String]] = [
      "topBar": ["focusMode", ButtonLayout.BuiltIn.dewAgent.rawValue, "downloads", "splitScreen", "widget:a", "widget:b", "widget:c", "widget:d", "command:pinMainPage"],
      "titleBar": ["backForward", "reload", "copyLink"], "sidebar": ["sidebarToggle"],
      "removed": [], "dock": ["widget:e"]]
    a.preferences.buttonLayout = try XCTUnwrap(ButtonLayout(storage: newer))
    try await Task.sleep(for: .milliseconds(50))
    try await exchange()
    XCTAssertEqual(b.preferences.buttonLayout.storage, newer, "B, on this build, keeps every token")
    XCTAssertFalse(b.live.state.hasPending, "and has nothing of its own to send back")
    try await exchange()
    XCTAssertEqual(a.preferences.buttonLayout.storage, newer, "A's buttons come back as they went")
    let row = try XCTUnwrap(server.row(LiveSyncRecords.settings, LiveSyncRecords.preferencesID))
    XCTAssertEqual((row.fields["buttons"] as? [String: Any])?["topBar"] as? [String], newer["topBar"])
  }

  func testButtonsResetWhileLiveSyncWasOffGoUpOnceTheBuildKnowsThem() async throws {
    try await a.start()
    try await b.start()
    a.preferences.buttonLayout.add(.pinMainPage, to: .topBar)
    try await Task.sleep(for: .milliseconds(50))
    try await exchange()
    try await resetBButtonsOffline(knew: true)
    XCTAssertEqual(b.preferences.buttonLayout, .standard, "B's own reset")
    XCTAssertEqual(a.preferences.buttonLayout, .standard, "and it reached A")
  }

  func testAnOffFromAMacOnANewerBuildSurvivesTheOtherMacsUpdate() async throws {
    try await a.start()
    try await b.start()
    a.preferences.shareUsageStats = false
    try await Task.sleep(for: .milliseconds(50))  // the settings' observation notes the change
    try await exchange()
    XCTAssertFalse(b.preferences.shareUsageStats, "B on this build takes it at once")
    // B was a build from before "Share usage stats": it kept A's row without applying the off, so its own switch was
    // never set (it reads on). Its first live sync in this build takes the account's choice, and sends nothing back.
    b.sync.setAutoSync([], showNotification: false)
    b.live.refresh()
    b.preferences.shareUsageStats = true
    b.defaults.removeObject(forKey: Preferences.Keys.shareUsageStats)
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertFalse(b.preferences.shareUsageStats)
    XCTAssertFalse(a.preferences.shareUsageStats, "A's sharing isn't turned back on")
    XCTAssertFalse(b.live.state.hasPending)
  }
}
