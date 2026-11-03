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
    let w = Fixture.workspace("W", in: a.library)
    Fixture.tab("https://example.com/p", title: "P", in: w)
    try await a.start()
    bulk(a)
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
    let w = Fixture.workspace("W", in: a.library)
    let p = Fixture.tab("https://example.com/p", title: "P", in: w)
    let folder = PageFolder(name: "F")
    w.insertFolder(folder)
    p.setMembership(FolderMembership(folderID: folder.id))
    FolderLayout.normalize(w)
    try await a.start()
    bulk(a)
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
    let profile = BrowserProfile(name: "Work", color: .orange)
    a.library.addProfile(profile)
    let mail = Fixture.workspace("Mail", in: a.library)
    mail.profileID = profile.id
    Fixture.tab("https://mail.example", title: "Inbox", in: mail)
    try await a.start()
    bulk(a)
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
}
