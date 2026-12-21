import XCTest
@testable import DewCore

/// Live sync's edge cases: joins larger than a page, cookies of other profiles and stale sets, a deleted workspace's
/// pages, visits both Macs have; and the answers (incognito, cleared history, oversized records).
@MainActor
final class LiveSyncReviewTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  private func bulk(_ mac: LiveMac, _ n: Int = 600) {
    let ws = Fixture.workspace("Bulk", in: mac.library)
    for i in 0..<n { Fixture.tab("https://example.com/\(i)", title: "\(i)", in: ws) }
  }

  /// A join of more than one page: a page whose workspace changed after it arrives before its workspace.
  func testJoinMakesPagesWhoseWorkspaceComesOnALaterPage() async throws {
    server.pullPageLimit = 20
    let w = Fixture.workspace("W", in: a.library)
    Fixture.tab("https://example.com/p", title: "P", in: w)
    try await a.start()
    bulk(a, 30)
    try await a.round()
    w.title = "W renamed"
    try await a.round()
    b.clock = a.clock + 60
    try await b.start()
    XCTAssertEqual(b.library.workspace(withID: w.id)?.title, "W renamed")
    XCTAssertEqual(b.library.workspace(withID: w.id)?.tabs.map(\.title), ["P"], "B has the page")
  }

  /// A join of more than one page: a page whose folder changed after it; B must not take it out of the folder for everyone.
  func testJoinKeepsFolderMembershipWhenTheFolderComesLater() async throws {
    server.pullPageLimit = 20
    let w = Fixture.workspace("W", in: a.library)
    let p = Fixture.tab("https://example.com/p", title: "P", in: w)
    let folder = PageFolder(name: "F")
    w.insertFolder(folder)
    p.setMembership(FolderMembership(folderID: folder.id))
    FolderLayout.normalize(w)
    try await a.start()
    bulk(a, 30)
    try await a.round()
    folder.name = "F renamed"
    try await a.round()
    b.clock = a.clock + 60
    try await b.start()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.page("P")?.folderID, folder.id, "on B")
    XCTAssertEqual(a.page("P")?.folderID, folder.id, "on A, after B joined")
  }

  /// A join of more than one page: a workspace on a profile whose row comes later; B's adopted stand-in must not rename it.
  func testJoinDoesntRenameAProfileFromItsWorkspace() async throws {
    server.pullPageLimit = 20
    let profile = BrowserProfile(name: "Work", color: .orange)
    a.library.addProfile(profile)
    let mail = Fixture.workspace("Mail", in: a.library)
    mail.profileID = profile.id
    Fixture.tab("https://mail.example", title: "Inbox", in: mail)
    try await a.start()
    bulk(a, 30)
    try await a.round()
    var renamed = a.library.profile(withID: profile.id)!
    renamed.name = "Job"
    a.library.updateProfile(renamed)
    try await a.round()
    b.clock = a.clock + 60
    try await b.start()
    try await b.round()
    try await a.round()
    XCTAssertEqual(a.library.profile(withID: profile.id)?.name, "Job", "on A")
    XCTAssertEqual(b.library.profile(withID: profile.id)?.name, "Job", "on B")
  }

  /// A new Mac joins an account with cookies in a profile other than Personal.
  func testJoinKeepsAnotherProfilesCookies() async throws {
    let profile = BrowserProfile(name: "Client", color: .green)
    a.library.addProfile(profile)
    let ws = Fixture.workspace("Client", in: a.library)
    ws.profileID = profile.id
    Fixture.tab("https://app.client.example", title: "App", in: ws)
    a.cookieStore.set("session", "signed-in", domain: ".client.example", profile: profile.engineProfile)
    try await a.start()
    await a.live.checkCookies()
    try await a.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.cookies, "\(profile.id.uuidString)/client.example"))
    b.clock = a.clock + 60
    try await b.start()
    await b.live.checkCookies()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.cookieStore.value("session", profile: profile.engineProfile), "signed-in", "B got it")
    XCTAssertEqual(a.cookieStore.value("session", profile: profile.engineProfile), "signed-in", "A still signed in")
  }

  /// A Mac that hasn't pulled yet changes a site's set: its set, built on what it had, replaces a newer sign-in.
  func testAStaleSetDoesntReplaceANewerSignIn() async throws {
    a.cookieStore.set("sid", "1", domain: ".shop.example")
    try await a.start()
    await a.live.checkCookies()
    try await a.round()
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("sid"), "1")
    // B signs in again (a new session id); A, offline meanwhile, gets a preference cookie from the site later.
    b.clock = a.clock + 20
    b.cookieStore.set("sid", "2", domain: ".shop.example")
    await b.live.checkCookies()
    try await b.round()
    server.offline = true
    a.clock = b.clock + 20
    a.cookieStore.set("pref", "dark", domain: ".shop.example")
    await a.live.checkCookies()
    try await a.round()
    server.offline = false
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("sid"), "2", "B keeps its newer sign-in")
  }

  /// A workspace deleted on one Mac: its pages' records go from the server too.
  func testDeletingAWorkspaceDeletesItsPagesRecords() async throws {
    let w = Fixture.workspace("W", in: a.library)
    let p = Fixture.tab("https://example.com/secret", title: "Secret", in: w)
    Fixture.workspace("Other", in: a.library)
    try await a.start()
    XCTAssertNotNil(server.row(LiveSyncRecords.page, p.id.uuidString))
    WorkspaceArchivalUseCase.remove(w, from: a.library)
    try await a.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.workspace, w.id.uuidString)?.deletedAt, "the workspace is a tombstone")
    XCTAssertNotNil(server.row(LiveSyncRecords.page, p.id.uuidString)?.deletedAt, "and its page")
  }

  /// The same visit on both Macs (history both got from SigmaOS, or a phase-1 cloud session): v5 numbered it on
  /// each Mac on its own, so it has two ids.
  func testAVisitBothMacsHaveIsntDoubled() async throws {
    let url = URL(string: "https://shared.example/page")!
    let time = Date(timeIntervalSince1970: a.clock - 86_400)
    _ = try await a.history.recordVisit(.init(url: url, title: "Shared", visitTime: time))
    _ = try await b.history.recordVisit(.init(url: url, title: "Shared", visitTime: time))
    try await a.start()
    try await b.start()
    try await b.round()
    try await a.round()
    let onA = try await a.history.visits(for: url)
    let onB = try await b.history.visits(for: url)
    XCTAssertEqual(onA.count, 1, "on A")
    XCTAssertEqual(onB.count, 1, "on B")
  }

  /// A workspace turned incognito on A: its records leave the server, and B keeps its copy, unsynced.
  func testAWorkspaceTurnedIncognitoStaysOnTheOtherMacUnsynced() async throws {
    let w = Fixture.workspace("W", in: a.library)
    let p = Fixture.tab("https://example.com/secret", title: "Secret", in: w)
    Fixture.workspace("Other", in: a.library)
    try await a.start()
    try await b.start()
    let copy = try XCTUnwrap(b.library.workspace(withID: w.id))
    w.isPrivate = true
    a.library.changeLog.touch(w)
    try await a.round()
    try await b.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.page, p.id.uuidString)?.deletedAt, "its page left the server")
    XCTAssertEqual(server.row(LiveSyncRecords.workspace, w.id.uuidString)?.fields["incognito"] as? Bool, true)
    XCTAssertEqual(server.row(LiveSyncRecords.workspace, w.id.uuidString)?.fields["title"] is NSNull, true, "nothing else of it stays")
    XCTAssertTrue(b.library.workspace(withID: w.id) === copy, "B keeps it")
    XCTAssertEqual(copy.tabs.map(\.title), ["Secret"])
    copy.tabs[0].overriddenTitle = "Renamed on B"
    try await b.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.page, p.id.uuidString)?.deletedAt, "B's copy isn't synced")
    // A new Mac doesn't get it.
    let c = await LiveMac("mac-c", server: server)
    try await c.start()
    XCTAssertNil(c.library.workspace(withID: w.id))
  }

  /// History cleared on A before B joined: B keeps (and uploads) its own visits, which the account never had.
  func testAClearBeforeAMacJoinedKeepsThatMacsOwnHistory() async throws {
    let url = URL(string: "https://only-b.example/")!
    _ = try await b.history.recordVisit(.init(url: url, title: "B's", visitTime: Date(timeIntervalSince1970: a.clock - 3_600)))
    try await a.start()
    a.live.historyCleared(since: nil)
    try await a.round()
    b.clock = a.clock + 10
    try await b.start()
    try await b.round()
    let kept = try await b.history.visits(for: url)
    XCTAssertEqual(kept.count, 1, "B's own visit stays")
    XCTAssertTrue(server.rows(LiveSyncRecords.visit).contains { $0.fields["url"] as? String == url.absoluteString }, "and goes up")
  }

  /// A page with a large inline icon doesn't hold up the rest: the icon isn't sent, and a record the server refuses
  /// stops being sent.
  func testAnInlineIconDoesntBlockSyncing() async throws {
    let w = Fixture.workspace("W", in: a.library)
    let p = Fixture.tab("https://example.com/icon", title: "Icon", in: w)
    p.faviconURL = URL(string: "data:image/png;base64," + String(repeating: "A", count: 20_000))
    try await a.start()
    XCTAssertEqual(server.row(LiveSyncRecords.page, p.id.uuidString)?.fields["favicon"] is NSNull, true)
    p.overriddenTitle = String(repeating: "x", count: 20_000)
    Fixture.tab("https://example.com/next", title: "Next", in: w)
    try await a.round()
    XCTAssertTrue(server.rows(LiveSyncRecords.page).contains { $0.fields["title"] as? String == "Next" }, "the rest went up")
    XCTAssertFalse(a.live.state.hasPending, "the refused one isn't sent again")
  }

  /// B renames a page (not written yet: the session store's write delay) as a sync brings A's earlier rename of it:
  /// B's later rename wins on both.
  func testAnEditMadeAsASyncTakesRowsInIsntLost() async throws {
    let w = Fixture.workspace("W", in: a.library)
    let p = Fixture.tab("https://example.com/p", title: "P", in: w)
    try await a.start()
    try await b.start()
    a.clock += 10
    p.overriddenTitle = "A's"
    try await a.round()
    b.clock = a.clock + 10
    let bp = try XCTUnwrap(b.page("P"))
    bp.overriddenTitle = "B's"
    await b.live.syncNow()
    try await b.settle()
    try await b.round()
    try await a.round()
    XCTAssertEqual(bp.overriddenTitle, "B's", "on B")
    XCTAssertEqual(p.overriddenTitle, "B's", "on A")
  }

  /// An edit made while this Mac's own push is on its way (still in the session store's write delay when the answer
  /// comes) is kept, though the answer's row (the push's echo) carries the field as it was.
  func testAnEditMadeWhileAPushIsOnItsWayIsntLost() async throws {
    let w = Fixture.workspace("W", in: b.library)
    let p = Fixture.tab("https://example.com/p", title: "P", in: w)
    try await b.start()
    try await a.start()
    b.clock += 10
    p.pinned = true
    b.session.flush()
    nonisolated(unsafe) let renamed = p
    b.server.beforePush = { await MainActor.run { renamed.overriddenTitle = "Renamed while pushing" } }
    await b.live.syncNow()
    try await b.settle()
    b.server.beforePush = nil
    XCTAssertEqual(p.overriddenTitle, "Renamed while pushing", "the push's answer didn't put the old title back")
    try await b.round()
    try await a.round()
    let ap = try XCTUnwrap(a.library.workspaces.flatMap(\.tabs).first { $0.id == p.id })
    XCTAssertEqual(ap.overriddenTitle, "Renamed while pushing", "and it reached the other Mac")
    XCTAssertTrue(ap.pinned)
  }

  /// A subpage moved out from under its page and a page moved under it, in one sync: both nestings hold on the other
  /// Mac, whatever order the pages come in (eight pairs, so an order that loses one is all but certain to come up), and
  /// nothing goes back up.
  func testAPageMovedOutAndAPageMovedUnderItBothHold() async throws {
    let w = Fixture.workspace("W", in: a.library)
    var pairs: [(moved: BrowserTab, under: BrowserTab)] = []
    for i in 0..<8 {
      let g = Fixture.tab("https://example.com/g\(i)", title: "G\(i)", in: w)
      let p = Fixture.tab("https://example.com/p\(i)", title: "P\(i)", in: w, parent: g)
      let c = Fixture.tab("https://example.com/c\(i)", title: "C\(i)", in: w)
      pairs.append((p, c))
    }
    try await a.start()
    try await b.start()
    a.clock += 10
    for (p, c) in pairs {
      p.parent = nil
      c.parent = p
    }
    try await a.round()
    try await b.round()
    try await b.round()
    try await a.round()
    for (p, c) in pairs {
      let bp = try XCTUnwrap(b.page(p.title ?? ""))
      let bc = try XCTUnwrap(b.page(c.title ?? ""))
      XCTAssertNil(bp.parent, "\(p.title ?? "") is a root on B")
      XCTAssertEqual(bc.parent?.id, p.id, "\(c.title ?? "") is under it on B")
      XCTAssertEqual(server.row(LiveSyncRecords.page, c.id.uuidString)?.fields["parent"] as? String, p.id.uuidString,
                     "B didn't send a cleared parent back")
      XCTAssertEqual(c.parent?.id, p.id, "and A keeps it")
    }
  }

  /// A page closed on B while a sync brings A's edit of it stays closed.
  func testAPageClosedAsASyncTakesItsRowInStaysClosed() async throws {
    let w = Fixture.workspace("W", in: a.library)
    let p = Fixture.tab("https://example.com/p", title: "P", in: w)
    Fixture.tab("https://example.com/q", title: "Q", in: w)
    try await a.start()
    try await b.start()
    a.clock += 10
    p.overriddenTitle = "Edited on A"
    try await a.round()
    b.clock = a.clock + 10
    let bp = try XCTUnwrap(b.page("P"))
    bp.workspace?.removeFromTabs(bp)
    await b.live.syncNow()
    try await b.settle()
    try await b.round()
    try await a.round()
    XCTAssertNil(b.page("P"), "on B")
    XCTAssertNil(a.page("Edited on A"), "on A")
  }

  /// A workspace goes incognito on A, A closes a page in it, then turns it back: the synced one wins, so the page B's
  /// kept copy still had doesn't come back.
  func testIncognitoAndBackDoesntBringBackAClosedPage() async throws {
    let w = Fixture.workspace("W", in: a.library)
    Fixture.tab("https://example.com/keep", title: "Keep", in: w)
    let gone = Fixture.tab("https://example.com/gone", title: "Gone", in: w)
    Fixture.workspace("Other", in: a.library)
    try await a.start()
    try await b.start()
    w.isPrivate = true
    a.library.changeLog.touch(w)
    try await a.round()
    try await b.round()
    w.removeFromTabs(gone)
    try await a.round()
    w.isPrivate = false
    a.library.changeLog.touch(w)
    for t in w.tabs { a.library.changeLog.touch(t) }
    try await a.round()
    try await b.round()
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(w.tabs.map(\.title), ["Keep"], "on A")
    XCTAssertEqual(b.library.workspace(withID: w.id)?.tabs.map(\.title), ["Keep"], "on B")
  }

  /// A cookie set goes up with the time of the set it was compared with, even when a newer one came in before it went
  /// (the server then refuses it, and this Mac takes the newer one).
  func testACookieSetCarriesTheTimeOfTheSetItWasComparedWith() {
    var state = LiveSyncState()
    let key = LiveRecordKey(LiveSyncRecords.cookies, "personal/shop.example")
    func row(_ seq: Int, _ time: Double) -> LiveRow {
      LiveRow(collection: key.collection, id: key.id, seq: seq, device: "mac-b", fields: [LiveCookies.field: .array([])], times: [LiveCookies.field: time])
    }
    _ = LiveSyncEngine.receive([row(1, 100)], state: &state)
    LiveSyncEngine.applied(LiveApplyResult(), planned: [key], local: [:], state: &state)
    LiveSyncEngine.diff([key: [LiveCookies.field: .array([.string("mine")])]], state: &state, now: 150)
    _ = LiveSyncEngine.receive([row(2, 120)], state: &state)
    XCTAssertEqual(LiveSyncEngine.changes(state).first?.base, 100)
  }

  /// A cookie set this Mac applied, coming again as it was (another Mac sent it back after the server deleted it): not
  /// applied again, so cookies that changed here since and weren't read yet stay. A newer set is applied as before.
  func testACookieSetThisMacHasAppliedIsNotAppliedAgain() {
    var state = LiveSyncState()
    let key = LiveRecordKey(LiveSyncRecords.cookies, "personal/shop.example")
    func row(_ seq: Int, _ value: String, _ time: Double, _ device: String) -> LiveRow {
      LiveRow(collection: key.collection, id: key.id, seq: seq, device: device, fields: [LiveCookies.field: .array([.string(value)])],
              times: [LiveCookies.field: time])
    }
    _ = LiveSyncEngine.receive([row(1, "a", 100, "mac-b")], state: &state)
    LiveSyncEngine.applied(LiveApplyResult(), planned: [key], local: [:], state: &state)
    let again = LiveSyncEngine.receive([row(2, "a", 100, "mac-c")], state: &state)
    XCTAssertNil(again.upserts[key])
    XCTAssertFalse(state.unapplied.contains(key.string))
    XCTAssertEqual(state.base[key.string]?.device, "mac-c", "the server's row as it is now")
    let newer = LiveSyncEngine.receive([row(3, "b", 200, "mac-c")], state: &state)
    XCTAssertEqual(newer.upserts[key]?[LiveCookies.field], .array([.string("b")]))
  }

  /// A set the server deleted whose cookies here are what the engine stored of it (`held`), not the set itself: it goes
  /// back as the server had it all the same, and stays pending through the next checks until the server answers.
  func testALostCookieSetTheEngineStoredOtherwiseGoesBackAsTheServerHadIt() {
    var state = LiveSyncState()
    let key = LiveRecordKey(LiveSyncRecords.cookies, "personal/shop.example")
    let server: LiveFields = [LiveCookies.field: .array([.string("a")])]
    let stored: LiveFields = [LiveCookies.field: .array([.string("a-as-stored")])]
    _ = LiveSyncEngine.receive([LiveRow(collection: key.collection, id: key.id, seq: 1, device: "mac-b", fields: server,
                                        times: [LiveCookies.field: 100])], state: &state)
    var result = LiveApplyResult()
    result.declined[key] = [LiveCookies.field]
    LiveSyncEngine.applied(result, planned: [key], local: [key: stored], state: &state)
    XCTAssertEqual(state.held[key.string], stored)
    LiveSyncEngine.noteCookiesCleared(500, state: &state)
    LiveSyncEngine.diff([key: stored], state: &state, now: 600)
    XCTAssertEqual(LiveSyncEngine.restoreLostCookies([key: stored], state: &state), [key.string])
    LiveSyncEngine.diff([key: stored], state: &state, now: 900)
    let change = LiveSyncEngine.changes(state).first
    XCTAssertEqual(change?.base, 100)
    XCTAssertNil(change?.create)
    XCTAssertEqual(state.pending[key.string]?.fields[LiveCookies.field], .init(value: .array([.string("a")]), time: 100))
  }

  /// A heavy account's join: thousands of pages applied at once, quickly (the applier finds pages by id).
  func testAHeavyJoinIsAppliedQuickly() async throws {
    for i in 0..<40 {
      let ws = Fixture.workspace("W\(i)", in: a.library)
      for j in 0..<200 { Fixture.tab("https://example.com/\(i)/\(j)", title: "\(i)-\(j)", in: ws) }
    }
    try await a.start()
    let started = Date()
    try await b.start()
    let took = Date().timeIntervalSince(started)
    print(String(format: "live sync: a join of 8,000 pages in %.2f s", took))
    XCTAssertEqual((b.library.workspaces + b.library.archivedWorkspaces).flatMap(\.tabs).count, 8000)
  }
}
