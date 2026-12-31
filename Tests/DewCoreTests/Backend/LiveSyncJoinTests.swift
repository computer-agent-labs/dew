import GRDB
import os
import XCTest
@testable import DewCore

/// A join where this Mac and the account both have a session asks how to join: "Combine" (the
/// merge, the default) or "Use your account's session" (a backup, then the account's replaces this Mac's). Nothing of
/// this Mac's goes up until it's answered; a quit or an account switch asks again later.
@MainActor
final class LiveSyncJoinTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!
  private var asked: [LiveJoinQuestion?] = []
  private var backups: URL!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
    backups = FileManager.default.temporaryDirectory.appendingPathComponent("LiveSyncJoinTests-\(UUID().uuidString)", isDirectory: true)
    asking(b)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: backups)
  }

  /// The Mac's live sync asks through the test (as the app's does through `SyncService.showJoinQuestion`), after a
  /// relaunch too.
  private func asking(_ mac: LiveMac) {
    let backups = backups
    mac.configureLive = { [weak self] live in
      live.asksJoin = { question in self?.asked.append(question) }
      live.backupDirectory = backups
    }
  }

  /// The account's session, from A: Work (two pages) and Mail (one).
  @discardableResult
  private func fillAccount() async throws -> (work: Workspace, mail: Workspace) {
    let work = Fixture.workspace("Work", in: a.library)
    Fixture.tab("https://example.com/a", title: "A", in: work)
    Fixture.tab("https://example.com/b", title: "B", in: work)
    let mail = Fixture.workspace("Mail", in: a.library)
    Fixture.tab("https://mail.example", title: "Inbox", in: mail)
    try await a.start()
    return (work, mail)
  }

  /// B's own session: Home (with a page: not untouched) and Side project.
  @discardableResult
  private func furnishB() -> (home: Workspace, side: Workspace) {
    let home = Workspace(title: "Home", icon: "🏠")
    b.library.addToWorkspaces(home)
    Fixture.tab("https://news.example", title: "News", in: home)
    let side = Fixture.workspace("Side project", in: b.library)
    Fixture.tab("https://side.example/1", title: "Side 1", in: side)
    Fixture.tab("https://side.example/2", title: "Side 2", in: side)
    b.library.currentWorkspace = home
    return (home, side)
  }

  /// Answers the question the Mac's live sync has open, as its modal's buttons do.
  private func answer(_ mac: LiveMac, _ choice: LiveJoinChoice) throws {
    mac.live.answerJoin(choice, to: try XCTUnwrap(mac.live.joinQuestion))
  }

  private var bRows: [FakeLiveServer.Row] {
    LiveSyncRecords.collections.flatMap { server.rows($0) }.filter { $0.device == "mac-b" }
  }

  // MARK: When it asks

  func testAsksWhenBothHaveASessionAndSendsNothingUntilAnswered() async throws {
    let (work, _) = try await fillAccount()
    let (_, side) = furnishB()
    try await b.start()

    XCTAssertEqual(asked, [LiveJoinQuestion(mac: .init(workspaces: 2, pages: 3), account: .init(workspaces: 2, pages: 3), epoch: 0)])
    XCTAssertEqual(b.live.joinQuestion, asked.first ?? nil)
    XCTAssertTrue(b.live.state.joining, "the join waits")
    XCTAssertNil(b.library.workspace(withID: work.id), "nothing of the account's applied yet")
    XCTAssertTrue(bRows.isEmpty, "nothing of this Mac's went up")

    // Edits while it waits stay here, and the next syncs don't ask again.
    side.title = "Side project, renamed"
    try await b.round()
    try await b.round()
    XCTAssertEqual(asked.count, 1, "asked once")
    XCTAssertTrue(bRows.isEmpty, "still nothing of this Mac's went up")

    try answer(b, .combine)
    try await b.round()
    XCTAssertNil(b.live.joinQuestion)
    XCTAssertEqual(asked.last, .some(nil), "the question went away")
    XCTAssertFalse(b.live.state.joining)
    XCTAssertEqual(Set(b.library.workspaces.map(\.title)), ["Home", "Side project, renamed", "Work", "Mail"], "both sessions")
    XCTAssertEqual(server.row("workspace", side.id.uuidString)?.fields["title"] as? String, "Side project, renamed", "this Mac's went up")
    try await a.round()
    XCTAssertNotNil(a.workspace("Side project, renamed"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: backups.path) == false, "no backup for Combine")
  }

  func testANewMacAnEmptyAccountAndAMacWithTheAccountsSessionStaySilent() async throws {
    // An empty account: B's session goes up, as before.
    furnishB()
    try await b.start()
    XCTAssertTrue(asked.isEmpty)
    XCTAssertEqual(server.rows("workspace").count, 2, "B's workspaces went up")

    // A new Mac (only its untouched Home) joining an account with a session.
    let c = await LiveMac("mac-c", server: server)
    asking(c)
    let home = Workspace(title: "Home", icon: "🏠")
    c.library.addToWorkspaces(home)
    c.library.currentWorkspace = home
    try await c.start()
    XCTAssertTrue(asked.isEmpty)
    XCTAssertNil(c.library.workspace(withID: home.id), "the untouched Home gave way")
    XCTAssertEqual(Set(c.library.workspaces.map(\.title)), ["Home", "Side project"], "B's Home and Side project")

    // A Mac whose session is all in the account already (it loaded it before, same ids): nothing to combine.
    let d = await LiveMac("mac-d", server: server)
    asking(d)
    for ws in c.library.workspaces {
      let copy = Fixture.workspace(ws.title ?? "", in: d.library, id: ws.id)
      for tab in ws.tabs {
        let t = BrowserTab(id: tab.id, url: tab.url, title: tab.title)
        copy.addToTabs(t)
      }
    }
    try await d.start()
    XCTAssertTrue(asked.isEmpty)
    XCTAssertFalse(d.live.state.joining)

    // Sync turned off and on again on a Mac that has already synced for this account: no join.
    let made = Fixture.workspace("Made later", in: c.library)
    Fixture.tab("https://later.example", title: "Later", in: made)
    try await c.relaunch()
    try await c.round()
    XCTAssertTrue(asked.isEmpty)
    XCTAssertNotNil(server.row("workspace", made.id.uuidString))

    // "Reset account" here: the account is empty, so the re-join is silent and this Mac's session goes up again.
    c.live.resettingAccount()
    server.reset()
    try await c.round()
    try await c.round()
    XCTAssertTrue(asked.isEmpty)
    XCTAssertEqual(c.live.state.epoch, 1)
    XCTAssertNotNil(server.row("workspace", made.id.uuidString))
  }

  // MARK: The answers

  func testUseYourAccountsSessionBacksUpThenReplacesThisMacsSession() async throws {
    let (work, mail) = try await fillAccount()
    let (home, side) = furnishB()
    // B's copy of Work (same id, as from an earlier load) with an older title and a page of its own in it.
    let copy = Fixture.workspace("Work (old)", in: b.library, id: work.id)
    let ownPage = Fixture.tab("https://example.com/only-b", title: "Only on B", in: copy)
    let junk = Fixture.workspace("Junk drawer", in: b.library, id: Workspace.junkDrawerID)
    Fixture.tab("https://junk.example", title: "Junk page", in: junk)
    let secret = Fixture.workspace("Secret", in: b.library)
    secret.isPrivate = true
    Fixture.tab("https://secret.example", title: "Secret page", in: secret)
    b.library.insertFavorite(BrowserTab(url: URL(string: "https://b-only.example")!, title: "B's applet"), in: .shared)
    let profile = BrowserProfile(name: "B's profile", color: .green)
    b.library.addProfile(profile)
    let rule = LinkRule(text: "side.example", workspaceID: side.id)
    b.library.saveLinkRule(rule)
    _ = try await b.history.recordVisit(.init(url: URL(string: "https://news.example")!, title: "News",
                                        visitTime: Date(timeIntervalSince1970: b.clock - 60)))
    b.cookieStore.set("b", "1", domain: ".b-only.example")
    try await b.start()
    XCTAssertEqual(asked.count, 1)
    await b.session.waitForWrites()

    try answer(b, .useAccount)
    try await b.round()

    // The backup has B's session as it was, without the private workspace.
    let files = try FileManager.default.contentsOfDirectory(atPath: backups.path).filter { $0.hasPrefix(SessionBackup.prefix) }
    XCTAssertEqual(files.count, 1)
    let backup = try DatabaseQueue(path: backups.appendingPathComponent(files[0]).path)
    let titles = try await backup.read { db in try String.fetchAll(db, sql: "SELECT title FROM workspace") }
    XCTAssertEqual(Set(titles), ["Home", "Side project", "Work (old)", "Junk drawer"], "B's session before the replace; never the private one")
    let pages = try await backup.read { db in try String.fetchAll(db, sql: "SELECT title FROM tab") }
    XCTAssertTrue(pages.contains("Only on B"))
    XCTAssertFalse(pages.contains("Secret page"))
    try backup.close()

    XCTAssertFalse(b.live.state.joining)
    XCTAssertEqual(Set(b.library.workspaces.filter { !$0.isPrivate }.map(\.id)), [work.id, mail.id], "the account's workspaces only")
    XCTAssertEqual(b.library.workspace(withID: work.id)?.title, "Work")
    XCTAssertEqual(b.library.workspace(withID: work.id)?.tabs.map(\.title), ["A", "B"], "B's own page in Work went")
    XCTAssertNil(b.library.workspace(withID: home.id))
    XCTAssertNil(b.library.workspace(withID: side.id))
    XCTAssertNil(b.page("Only on B"))
    XCTAssertNil(b.page("Junk page"))
    XCTAssertTrue(b.library.favorites(in: .shared).isEmpty, "B's applet went")
    XCTAssertTrue(b.library.currentWorkspace === b.library.workspace(withID: work.id), "the account's first workspace shows")
    XCTAssertNotNil(b.library.workspace(withID: secret.id), "the private workspace stays")
    XCTAssertEqual(b.library.workspace(withID: secret.id)?.tabs.count, 1)
    XCTAssertNotNil(b.library.profile(withID: profile.id), "profiles merge")
    XCTAssertFalse(b.library.linkRules.contains { $0.id == rule.id }, "a rule for a workspace that went goes with it")
    let visits = try await b.history.visitCount()
    XCTAssertEqual(visits, 1, "B's history stays")

    // Nothing of B's session went up; its profile, history and cookies do (as with Combine).
    for row in bRows {
      XCTAssertFalse(LiveSyncService.sessionCollections.contains(row.collection), "\(row.collection)/\(row.id) went up: \(row.fields) \(row.times)")
    }
    XCTAssertNil(server.row("workspace", side.id.uuidString))
    XCTAssertNil(server.row("page", ownPage.id.uuidString))
    XCTAssertNil(server.row("rule", rule.id.uuidString))
    XCTAssertNotNil(server.row("profile", profile.id.uuidString))
    XCTAssertFalse(b.live.state.hasPending)

    // A's session is unchanged, and the two Macs match.
    try await a.round()
    XCTAssertEqual(Set(a.library.workspaces.map(\.title)), ["Work", "Mail"])
    XCTAssertEqual(a.workspace("Work")?.tabs.map(\.title), ["A", "B"])
  }

  func testAFailedBackupChangesNothingAndAsksAgain() async throws {
    try await fillAccount()
    let (_, side) = furnishB()
    // A file where the backups folder would be: the copy can't be made.
    try Data().write(to: backups)
    try await b.start()
    try answer(b, .useAccount)
    try await b.round()
    XCTAssertTrue(b.live.state.joining, "still waiting")
    XCTAssertNotNil(b.live.joinQuestion)
    XCTAssertEqual(asked.count, 2, "asked again")
    XCTAssertNotNil(b.library.workspace(withID: side.id), "nothing replaced")
    XCTAssertTrue(bRows.isEmpty)
    XCTAssertNotNil(b.live.lastError)
  }

  // MARK: "Reset account" on another Mac

  /// A and B share Work; B then makes a workspace of its own that hasn't gone up yet when A resets the account.
  @discardableResult
  private func shareThenReset() async throws -> Workspace {
    asking(a)
    try await fillAccount()
    try await b.start()
    XCTAssertTrue(asked.isEmpty, "B was new: it joined silently")
    let own = Fixture.workspace("B's own", in: b.library)
    Fixture.tab("https://b.example", title: "B page", in: own)
    a.live.resettingAccount()
    server.reset()
    return own
  }

  func testAResetOnAnotherMacWaitsForItsSessionThenAsks() async throws {
    let own = try await shareThenReset()
    // B notices first: the account is empty. It waits: nothing of its own goes up, nothing is asked.
    try await b.round()
    XCTAssertEqual(b.live.state.epoch, 1)
    XCTAssertTrue(b.live.state.joining)
    XCTAssertTrue(b.live.waitsForResetAccount)
    XCTAssertTrue(asked.isEmpty)
    XCTAssertTrue(server.rows("workspace").isEmpty, "nothing went into the emptied account")
    try await b.round()
    XCTAssertTrue(server.rows("workspace").isEmpty)

    // A, which reset it, joins at once and sends its session again, unasked.
    try await a.round()
    XCTAssertEqual(a.live.state.epoch, 1)
    XCTAssertFalse(a.live.state.joining)
    XCTAssertTrue(asked.isEmpty, "the resetting Mac isn't asked")
    XCTAssertEqual(server.rows("workspace").count, 2)

    // Then B asks about it.
    try await b.round()
    XCTAssertEqual(asked.count, 1)
    XCTAssertEqual(asked.last??.account, .init(workspaces: 2, pages: 3))
    XCTAssertNotNil(b.library.workspace(withID: own.id))
    XCTAssertNil(server.row("workspace", own.id.uuidString))
    try answer(b, .combine)
    try await b.round()
    XCTAssertNotNil(server.row("workspace", own.id.uuidString))
    XCTAssertFalse(b.live.waitsForResetAccount)
  }

  func testAResetOnAnotherMacWhoseSessionIsBackFirstAsksAtOnce() async throws {
    let own = try await shareThenReset()
    try await a.round()
    XCTAssertEqual(server.rows("workspace").count, 2, "A's session is back first")
    try await b.round()
    XCTAssertEqual(asked.count, 1, "asked at once")
    XCTAssertEqual(asked.last??.account, .init(workspaces: 2, pages: 3))
    XCTAssertNil(server.row("workspace", own.id.uuidString))
  }

  func testTheResettingMacJoinsAtOnceEvenAfterAQuit() async throws {
    try await fillAccount()
    asking(a)
    // The reset goes through, and A quits before its next sync.
    a.live.resettingAccount()
    server.reset()
    try await a.relaunch()
    try await a.round()
    XCTAssertEqual(a.live.state.epoch, 1)
    XCTAssertFalse(a.live.state.joining, "it didn't wait for itself")
    XCTAssertTrue(asked.isEmpty)
    XCTAssertEqual(server.rows("workspace").count, 2)
  }

  func testAResetNoteStaysWhenTheFirstSyncDoesntReachTheServer() async throws {
    try await fillAccount()
    asking(a)
    // The reset goes through; A quits, and relaunches with a token the server refuses.
    a.live.resettingAccount()
    server.reset()
    server.refusesRecords = true
    try await a.relaunch()
    XCTAssertTrue(a.live.state.resetHere, "the first sync never reached the server: the note stays")
    server.refusesRecords = false
    try await a.round()
    XCTAssertEqual(a.live.state.epoch, 1)
    XCTAssertFalse(a.live.waitsForResetAccount, "its own reset: it joins at once")
    XCTAssertEqual(server.rows("workspace").count, 2, "and sends its session again")
    XCTAssertTrue(asked.isEmpty)
  }

  func testAResetThatNeverReachedTheServerDoesntMakeALaterResetLookOwn() async throws {
    asking(a)
    try await fillAccount()
    try await b.start()
    // A asks for a reset and quits before the request goes (or it's lost): the note is saved, the account untouched.
    a.live.resettingAccount()
    try await a.relaunch()
    try await a.round()
    XCTAssertEqual(a.live.state.epoch, 0)
    XCTAssertFalse(a.live.state.resetHere, "the first sync after the launch found the same epoch: the note went")
    // Much later, B resets the account: A waits for B's session.
    b.live.resettingAccount()
    server.reset()
    try await a.round()
    XCTAssertTrue(a.live.waitsForResetAccount, "A waits for B's session (B reset it)")
    XCTAssertTrue(server.rows("workspace").isEmpty, "nothing of A's went into the emptied account")
    try await b.round()
    XCTAssertEqual(server.rows("workspace").count, 2, "B sent its session again")
  }

  func testTheWaitForAResetAccountEndsAfterTenMinutes() async throws {
    try await shareThenReset()
    try await b.round()
    XCTAssertTrue(b.live.waitsForResetAccount)
    try await b.round(after: 300)
    XCTAssertTrue(asked.isEmpty, "still waiting after 5 minutes")
    try await b.round(after: 301)
    XCTAssertEqual(asked.count, 1, "asked after 10 minutes")
    let question = try XCTUnwrap(asked.last ?? nil)
    XCTAssertEqual(question.account, .init())
    XCTAssertTrue(SyncService.joinMessage(question).contains("\nYour account: empty\n\n"))
    XCTAssertTrue(server.rows("workspace").isEmpty, "still nothing went up")
  }

  func testSyncNowEndsTheWaitForAResetAccount() async throws {
    try await shareThenReset()
    try await b.round()
    XCTAssertTrue(b.live.waitsForResetAccount)
    await b.sync.syncNow()
    try await b.settle()
    XCTAssertEqual(asked.count, 1)
    XCTAssertEqual(asked.last??.account, .init())
    try answer(b, .combine)
    try await b.round()
    XCTAssertFalse(b.live.state.joining)
    XCTAssertEqual(server.rows("workspace").count, 3, "B's session went up, its own workspace with it")
  }

  // MARK: Unanswered

  func testAQuitBeforeAnsweringAsksAgainAndLosesNothing() async throws {
    try await fillAccount()
    let (_, side) = furnishB()
    try await b.start()
    XCTAssertEqual(asked.count, 1)
    side.title = "Renamed while asked"
    b.session.flush()

    try await b.relaunch()
    XCTAssertEqual(asked[1], nil, "the question went with the quit")
    try await b.round()
    XCTAssertEqual(asked.count, 3, "asked again after the relaunch")
    XCTAssertNotNil(asked[2])
    XCTAssertTrue(bRows.isEmpty, "nothing went up")
    XCTAssertEqual(b.workspace("Renamed while asked")?.tabs.count, 2, "this Mac's session is as it was")

    try answer(b, .combine)
    try await b.round()
    XCTAssertEqual(server.row("workspace", side.id.uuidString)?.fields["title"] as? String, "Renamed while asked")
    XCTAssertNotNil(b.workspace("Work"))
  }

  func testAnAccountSwitchWhileAskingTakesTheQuestionAway() async throws {
    try await fillAccount()
    let (_, side) = furnishB()
    b.backend.sync = b.sync
    try await b.start()
    let question = try XCTUnwrap(b.live.joinQuestion)

    b.backend.stop()
    XCTAssertEqual(asked.last, .some(nil), "the question went away")
    XCTAssertNil(b.live.joinQuestion)
    // An answer that comes after (a click on its way) does nothing.
    let requests = server.requests.count
    b.live.answerJoin(.useAccount, to: question)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(server.requests.count, requests)
    XCTAssertNotNil(b.library.workspace(withID: side.id))
    XCTAssertTrue(bRows.isEmpty)
    await b.session.waitForWrites()
    let saved = try await LiveSyncLedger.load(accountID: FakeLiveServer.accountID, from: b.database)
    XCTAssertTrue(saved.state.joining, "the join waits in this data, asked at its next open")
  }

  func testAWorkspaceAnotherMacTurnedIncognitoStaysWithUseYourAccountsSession() async throws {
    try await joinWithAWorkspaceTurnedIncognito(.useAccount)
  }

  func testAWorkspaceAnotherMacTurnedIncognitoStaysWithCombine() async throws {
    try await joinWithAWorkspaceTurnedIncognito(.combine)
  }

  /// A turned W incognito after B loaded it (same ids): B's copy stays, kept unsynced, whichever the answer.
  private func joinWithAWorkspaceTurnedIncognito(_ choice: LiveJoinChoice) async throws {
    let w = Fixture.workspace("Shared then secret", in: a.library)
    let p = Fixture.tab("https://secret.example/p", title: "P", in: w)
    Fixture.tab("https://mail.example", title: "Inbox", in: Fixture.workspace("Mail", in: a.library))
    try await a.start()
    w.isPrivate = true
    a.library.changeLog.touch(w)
    try await a.round()
    XCTAssertEqual(server.row(LiveSyncRecords.workspace, w.id.uuidString)?.fields["incognito"] as? Bool, true)
    let copy = Fixture.workspace("Shared then secret", in: b.library, id: w.id)
    copy.addToTabs(BrowserTab(id: p.id, url: p.url, title: "P"))
    furnishB()
    try await b.start()
    XCTAssertEqual(asked.count, 1)
    try answer(b, choice)
    try await b.round()
    XCTAssertEqual(b.library.workspace(withID: w.id)?.tabs.map(\.title), ["P"], "the copy keeps its page")
    XCTAssertTrue(b.live.state.detached.contains(w.id.uuidString), "kept unsynced")
  }

  func testAnAnswerForOneEpochDoesntHoldForTheNext() async throws {
    try await fillAccount()
    let (_, side) = furnishB()
    try await b.start()
    XCTAssertEqual(asked.count, 1)
    // Another Mac resets the account and sends a different session before the answer's sync.
    server.reset()
    let c = await LiveMac("mac-c", server: server)
    Fixture.tab("https://other.example", title: "O", in: Fixture.workspace("Other", in: c.library))
    try await c.start()
    try answer(b, .useAccount)
    try await b.round()
    XCTAssertEqual(b.live.state.epoch, 1)
    XCTAssertTrue(b.live.state.joining, "the new account's session is asked about")
    XCTAssertEqual(asked.count, 2)
    XCTAssertEqual(asked.last??.account, .init(workspaces: 1, pages: 1), "with the new account's counts")
    XCTAssertNotNil(b.library.workspace(withID: side.id), "nothing replaced")
    XCTAssertTrue(bRows.isEmpty)
  }

  // MARK: The prompt

  func testTheQuestionShowsWithItsNewCountsAfterSyncsWhileTyping() async throws {
    try await fillAccount()
    let (_, side) = furnishB()
    let modals = ModalCenter()
    b.sync.modals = modals
    b.sync.quietPoll = .milliseconds(10)
    var typing = true
    b.sync.secondsSinceLastKey = { typing ? 0 : 10 }
    b.configureLive = { [weak sync = b.sync] live in live.asksJoin = { question in sync?.showJoinQuestion(question) } }
    try await b.start()
    XCTAssertNil(modals.modal, "not while typing")
    // Still typing, a page opens: the next sync's question has other counts.
    Fixture.tab("https://side.example/3", title: "Side 3", in: side)
    try await b.round()
    XCTAssertEqual(b.live.joinQuestion?.mac.pages, 4)
    try await Task.sleep(for: .milliseconds(50))
    typing = false
    for _ in 0..<200 where modals.modal == nil { try await Task.sleep(for: .milliseconds(5)) }
    guard case .sensitiveOperation(let operation) = modals.modal else { return XCTFail("the question shows once typing stops") }
    XCTAssertTrue(operation.message.hasPrefix("This Mac: 2 workspaces, 4 pages"), operation.message)
  }

  func testThePromptWaitsForAQuietMomentAndItsButtonsAnswer() async throws {
    try await fillAccount()
    furnishB()
    let modals = ModalCenter()
    b.sync.modals = modals
    b.sync.quietPoll = .milliseconds(10)
    var typing = true
    b.sync.secondsSinceLastKey = { typing ? 0 : 10 }
    b.configureLive = { [weak sync = b.sync] live in live.asksJoin = { question in sync?.showJoinQuestion(question) } }
    try await b.start()
    XCTAssertNil(modals.modal, "not while typing")

    // A sign-in showing is left to finish.
    modals.present(.signIn)
    typing = false
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(modals.modal, .signIn, "never over a sign-in")
    modals.dismiss()
    for _ in 0..<200 where modals.modal == nil { try await Task.sleep(for: .milliseconds(5)) }
    guard case .sensitiveOperation(let operation) = modals.modal else { return XCTFail("the question shows") }
    XCTAssertEqual(operation.title, "Combine this Mac with your account?")
    XCTAssertTrue(operation.message.hasPrefix("This Mac: 2 workspaces, 3 pages\nYour account: 2 workspaces, 3 pages\n"))
    XCTAssertEqual(operation.buttons.map(\.title), ["Combine", "Use your account's session", "Cancel"])
    XCTAssertEqual(operation.buttons.map(\.style), [.mainAction, .cancelAction, .cancelAction], "the second answer doesn't look disabled")
    XCTAssertEqual(operation.buttons.map(\.shortcutEnabled), [true, false, true], "⏎ Combine, Esc Cancel")

    // Esc closes it unanswered; "Sync now" shows it again.
    modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(modals.modal)
    await b.sync.syncNow()
    guard case .sensitiveOperation(let again) = modals.modal else { return XCTFail("shown again") }

    again.buttons[0].action()
    XCTAssertNil(modals.modal)
    // Answered: "Sync now" goes on with the join, and doesn't show the question again.
    await b.sync.syncNow()
    XCTAssertNil(modals.modal)
    try await b.round()
    XCTAssertFalse(b.live.state.joining)
    XCTAssertNotNil(b.workspace("Work"))
    XCTAssertNotNil(server.row("workspace", b.workspace("Side project")!.id.uuidString))
  }

  func testAQuestionOnScreenDuringAResetDoesntAnswerForTheResetAccount() async throws {
    try await fillAccount()
    let (_, side) = furnishB()
    let modals = ModalCenter()
    b.sync.modals = modals
    b.sync.quietPoll = .milliseconds(10)
    b.sync.secondsSinceLastKey = { 10 }
    b.configureLive = { [weak sync = b.sync] live in live.asksJoin = { question in sync?.showJoinQuestion(question) } }
    try await b.start()
    guard case .sensitiveOperation(let before) = modals.modal else { return XCTFail("the question shows") }
    // Another Mac resets the account and sends a different session while the question is up.
    server.reset()
    let c = await LiveMac("mac-c", server: server)
    Fixture.tab("https://other.example", title: "O", in: Fixture.workspace("Other", in: c.library))
    try await c.start()
    try await b.round()
    XCTAssertTrue(b.live.state.joining, "the new account's join waits")
    guard case .sensitiveOperation(let after) = modals.modal else { return XCTFail("a question is up") }
    XCTAssertTrue(after.message.hasPrefix("This Mac: 2 workspaces, 3 pages\nYour account: 1 workspace, 1 page\n"),
                  "the new account's question took its place: \(after.message)")

    // A click that answers the question shown before the reset (on its way, say) changes nothing: it's asked again.
    before.buttons[1].action()
    try await b.round()
    XCTAssertTrue(b.live.state.joining)
    XCTAssertNotNil(b.library.workspace(withID: side.id), "nothing replaced")
    for _ in 0..<200 where modals.modal == nil { try await Task.sleep(for: .milliseconds(5)) }
    guard case .sensitiveOperation(let again) = modals.modal else { return XCTFail("asked again") }
    XCTAssertEqual(again.message, after.message)

    // The question about the reset account answers for it.
    again.buttons[1].action()
    try await b.round()
    XCTAssertFalse(b.live.state.joining)
    XCTAssertNil(b.library.workspace(withID: side.id))
    XCTAssertEqual(b.library.workspaces.filter { !$0.isPrivate }.map(\.title), ["Other"])
  }

  func testTheMessageCounts() {
    let question = LiveJoinQuestion(mac: .init(workspaces: 1, pages: 1), account: .init(workspaces: 6, pages: 52))
    XCTAssertEqual(SyncService.joinMessage(question), """
      This Mac: 1 workspace, 1 page
      Your account: 6 workspaces, 52 pages

      Combine: keep both.
      Use your account's session: this Mac's workspaces and pages are replaced with the ones saved in your account.
      """)
  }

  // MARK: A new Mac's Cookies switch

  /// A new Mac for the account, Workspaces & Pages on and Cookies off, its Cookies due to follow the other Macs.
  private func newMac(_ mac: LiveMac) {
    mac.sync.setAutoSync([.session], showNotification: false)
    mac.sync.carryCookiesOnJoin(userID: FakeLiveServer.accountID.uuidString)
  }

  private func syncsCookies(_ device: String) -> Bool? { server.row(LiveSyncRecords.macSync, device)?.fields["cookies"] as? Bool }

  /// Each Mac says whether it syncs cookies (Cookies off too). One of two other Macs does: the new Mac's Cookies turns on
  /// at its join. Setup's Skip for now turns it off with sync, and the account hears so; sync on again later, it follows
  /// the other Macs again. Not followed after: that Mac turning Cookies off leaves the new Mac's on.
  func testANewMacSyncsCookiesWhenAnotherMacDoesAndKeepsItsOwnSwitchAfter() async throws {
    let c = await LiveMac("mac-c", server: server)
    a.sync.setAutoSync([.session], showNotification: false)
    try await fillAccount()
    try await c.start()
    XCTAssertEqual(syncsCookies("mac-a"), false, "A, Cookies off, says so")
    XCTAssertEqual(syncsCookies("mac-c"), true)
    newMac(b)
    try await b.start()
    try await b.round()
    XCTAssertTrue(b.sync.autoSync.contains(.cookies), "C syncs cookies: so does the new Mac")
    XCTAssertEqual(syncsCookies("mac-b"), true, "and it says so")
    b.sync.skipForNow()
    await b.live.withdrawal?.value
    XCTAssertEqual(b.sync.autoSync, [], "Skip for now: sync off here, Cookies too")
    XCTAssertEqual(syncsCookies("mac-b"), false, "and the account hears so")
    b.sync.setAutoSync([.session], showNotification: false, chosen: true)
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.sync.autoSync, [.session, .cookies], "sync on again: Cookies follows C again")
    XCTAssertEqual(syncsCookies("mac-b"), true)
    c.sync.setAutoSync([.session], showNotification: false, chosen: true)
    try await c.round()
    XCTAssertEqual(syncsCookies("mac-c"), false)
    try await b.round()
    XCTAssertTrue(b.sync.autoSync.contains(.cookies), "each Mac keeps its own switch after")
  }

  /// No other Mac syncs cookies, or the one that did stopped syncing a month ago, or the person set Cookies here: the
  /// new Mac's stays off.
  func testANewMacKeepsCookiesOffWhenNoCountedMacSyncsThemOrThePersonChose() async throws {
    let c = await LiveMac("mac-c", server: server)
    try await c.start()
    XCTAssertEqual(syncsCookies("mac-c"), true)
    let month = 31 * 24 * 3600.0
    a.clock += month
    b.clock += month
    a.sync.setAutoSync([.session], showNotification: false)
    try await fillAccount()
    newMac(b)
    try await b.start()
    XCTAssertFalse(b.sync.autoSync.contains(.cookies), "C last synced a month ago: not counted")

    // The person turned Cookies off on a new Mac before its join: it stays off though another Mac syncs them.
    let d = await LiveMac("mac-d", server: server, clock: a.clock)
    c.clock = a.clock
    try await c.round()
    XCTAssertEqual(syncsCookies("mac-c"), true)
    newMac(d)
    d.sync.setAutoSync([.session, .cookies], showNotification: false, chosen: true)
    d.sync.setAutoSync([.session], showNotification: false, chosen: true)
    try await d.start()
    XCTAssertFalse(d.sync.autoSync.contains(.cookies), "the person's own choice")
  }

  /// History cleared on B before its join has the account's rows: while the first page is on its way (as late as a clear
  /// can come before the join's state is made; one made earlier, offline or before "Use your account's session", is read
  /// there the same way), or after another Mac's Reset account (whose join this Mac then makes again). The join makes B's
  /// state new; the clear still goes up once. The account's older visit the join
  /// downloads never shows on B (left out while the clear waits to go), and goes from A when A takes the clear; visits
  /// made after the clear stay on both. A visit older than the clear made on B after it (an import's) stays through a
  /// download of everything, which brings B's own clear again.
  func testAHistoryClearMadeBeforeAJoinHasTheAccountsRowsStillGoes() async throws {
    enum When: String, CaseIterable {
      case firstPull = "while the first page is on its way"
      case reset = "after another Mac's Reset account"
    }
    let old = URL(string: "https://cleared.example/")!, laterA = URL(string: "https://later-a.example/")!
    let laterB = URL(string: "https://later-b.example/")!
    for when in When.allCases {
      server = FakeLiveServer()
      a = await LiveMac("mac-a", server: server)
      b = await LiveMac("mac-b", server: server)
      asking(b)
      let work = Fixture.workspace("Work", in: a.library)
      _ = try await a.history.recordVisit(.init(url: old, title: "Old", visitTime: Date(timeIntervalSince1970: a.clock - 3_600)))
      try await a.start()
      a.live.visitRecorded()
      try await a.round()
      b.clock = a.clock + 10
      let mac = b!
      let clear: @MainActor @Sendable () async throws -> Void = {
        try await mac.history.clear()
        mac.live.historyCleared(since: nil)
      }
      switch when {
      case .firstPull:
        let held = OSAllocatedUnfairLock(initialState: false)
        server.beforePull = {
          guard held.withLock({ (done: inout Bool) -> Bool in defer { done = true }; return !done }) else { return }
          try await Task { @MainActor in try await clear() }.value
        }
        try await b.start()
        server.beforePull = nil
        XCTAssertTrue(held.withLock { $0 }, "\(when.rawValue): cleared during the first pull")
      case .reset:
        try await b.start()
        try await b.round()
        let hadIt = try await b.history.visits(for: old).count
        XCTAssertEqual(hadIt, 1, "\(when.rawValue): B had it")
        try await a.live.resetAccount(newKey: false)
        try await a.round()
        try await clear()
      }
      try await b.round()
      try await a.round()
      a.clock = max(a.clock, b.clock) + 10
      b.clock = a.clock
      _ = try await a.history.recordVisit(.init(url: laterA, title: "Later on A", visitTime: Date(timeIntervalSince1970: a.clock)))
      _ = try await b.history.recordVisit(.init(url: laterB, title: "Later on B", visitTime: Date(timeIntervalSince1970: b.clock)))
      a.live.visitRecorded()
      b.live.visitRecorded()
      try await b.round()
      try await a.round()
      try await b.round()
      let clears = server.rows(LiveSyncRecords.historyClear).filter { $0.device == "mac-b" && $0.deletedAt == nil }
      XCTAssertEqual(clears.count, 1, "\(when.rawValue): the clear went up once")
      let oldOnB = try await b.history.visits(for: old).count
      XCTAssertEqual(oldOnB, 0, "\(when.rawValue): the cleared visit isn't on B")
      let oldOnA = try await a.history.visits(for: old).count
      XCTAssertEqual(oldOnA, 0, "\(when.rawValue): and goes on A")
      for url in [laterA, laterB] {
        let onA = try await a.history.visits(for: url).count
        XCTAssertEqual(onA, 1, "\(when.rawValue): \(url.host() ?? "") stays on A")
        let onB = try await b.history.visits(for: url).count
        XCTAssertEqual(onB, 1, "\(when.rawValue): \(url.host() ?? "") stays on B")
      }
      guard when == .firstPull else { continue }
      let imported = URL(string: "https://imported.example/")!
      _ = try await b.history.recordVisit(.init(url: imported, title: "Imported", visitTime: Date(timeIntervalSince1970: a.clock - 7_200)))
      b.live.visitRecorded()
      try await b.round()
      // A delete B never saw, pruned: B's cursor is older than it, so B downloads everything again.
      let page = Fixture.tab("https://example.com/gone", title: "Gone", in: work)
      try await a.round()
      work.removeFromTabs(page)
      try await a.round()
      server.pruneTombstones()
      try await b.round()
      let importedOnB = try await b.history.visits(for: imported).count
      XCTAssertEqual(importedOnB, 1, "an import older than the clear, after it: kept through a download of everything")
    }
  }
}
