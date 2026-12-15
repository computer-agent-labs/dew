import XCTest
@testable import DewCore

@MainActor
final class OnboardingModelTests: XCTestCase {
  func testPages() {
    let model = OnboardingModel()
    XCTAssertEqual(model.page, .importData)
    XCTAssertEqual(model.importStage, .pick)
  }

  func testImportedFavoritesLeadToAgentSetupBeforeOptionalSettings() async {
    let model = OnboardingModel()
    model.showsApps = false
    model.importStage = .done
    XCTAssertFalse(model.path.contains(.basics))
    for page in [OnboardingPage.passwords, .ai, .plan, .agents, .look, .appIcon, .browsing, .sync, .defaultBrowser,
                 .welcome] {
      let previous = model.page
      await model.next()
      XCTAssertEqual(model.page, page)
      if previous != .importData {
        model.back()
        XCTAssertEqual(model.page, previous)
        await model.next()
      }
    }
    XCTAssertEqual(model.step, model.stepCount)
  }

  func testLeftOutPagesAreOffThePath() async {
    let model = OnboardingModel()
    model.showsApps = false
    model.leftOut = { [.ai, .plan, .agents, .sync] }
    model.go(to: .sync)
    XCTAssertEqual(model.page, .importData)
    await model.next()
    XCTAssertEqual(model.page, .passwords)
    await model.next()
    XCTAssertEqual(model.page, .look)
    model.go(to: .browsing)
    await model.next()
    XCTAssertEqual(model.page, .defaultBrowser)
    model.back()
    XCTAssertEqual(model.page, .browsing)
  }

  func testThePlansPageFollowsThePickOnTheAIPage() async {
    let model = OnboardingModel()
    model.showsApps = false
    var picked = true
    model.leftOut = { picked ? [] : [.plan] }
    model.go(to: .ai)
    picked = false
    await model.next()
    XCTAssertEqual(model.page, .agents, "another AI picked: no plans page")
    model.back()
    XCTAssertEqual(model.page, .ai)
    picked = true
    await model.next()
    XCTAssertEqual(model.page, .plan, "Dew Agent picked again: its plans come back")
  }

  func testFreshPathShowsFavoritesThenPasswords() async {
    let model = OnboardingModel()
    await model.next()
    XCTAssertEqual(model.page, .apps)
    await model.next()
    XCTAssertEqual(model.page, .passwords)
    model.back()
    XCTAssertEqual(model.page, .apps)
    model.back()
    XCTAssertEqual(model.page, .importData)
  }

  func testGoToSkipsPagesOffThePath() {
    let model = OnboardingModel()
    model.showsApps = false
    model.go(to: .apps)
    XCTAssertEqual(model.page, .importData, "Pick your apps isn't on the Arc path")
  }

  func testBack() {
    let model = OnboardingModel()
    XCTAssertFalse(model.canGoBack, "nothing before the browsers (sign-in is done)")
    XCTAssertFalse(model.showsBack, "no chevron on the first step")
    model.back()
    XCTAssertEqual(model.page, .importData)

    model.importStage = .what
    XCTAssertTrue(model.canGoBack)
    XCTAssertTrue(model.showsBack)
    model.back()
    XCTAssertEqual(model.importStage, .pick, "back from what comes over: the browsers")
    XCTAssertTrue(model.isBack)
    model.importStage = .what
    XCTAssertFalse(model.isBack, "Continue after a back slides in forwards")
    model.back()

    // Multi-profile browser: pick -> profiles -> what forwards and back, with `isBack` set on both back moves.
    model.importStage = .profiles
    XCTAssertTrue(model.canGoBack && model.showsBack)
    XCTAssertFalse(model.isBack)
    model.importStage = .what
    XCTAssertFalse(model.isBack)
    model.back(importHasProfiles: true)
    XCTAssertEqual(model.importStage, .profiles, "back from what comes over: pick your profiles")
    XCTAssertTrue(model.isBack, "back to profiles slides backwards")
    model.importStage = .what
    XCTAssertFalse(model.isBack, "Continue from profiles after back slides forwards")
    model.back(importHasProfiles: true)
    XCTAssertEqual(model.importStage, .profiles)
    XCTAssertTrue(model.isBack)
    model.back(importHasProfiles: true)
    XCTAssertEqual(model.importStage, .pick, "back from profiles: the browsers")
    XCTAssertTrue(model.isBack)

    model.importStage = .importing
    XCTAssertFalse(model.canGoBack, "not while it's bringing things over")

    model.importStage = .done
    XCTAssertFalse(model.canGoBack, "no way back from a finished import")
    XCTAssertFalse(model.showsBack, "the chevron goes")
    model.showsApps = false
    model.advance()
    XCTAssertFalse(model.showsBack)
    XCTAssertEqual(model.page, .passwords)
    model.back()
    XCTAssertEqual(model.page, .passwords, "Back cannot start the same import twice")
  }

  func testGates() async {
    let model = OnboardingModel()
    model.showsApps = false
    var allowed = false
    model.canLeave = { _ in allowed }
    model.go(to: .defaultBrowser)
    await model.next()
    XCTAssertEqual(model.page, .defaultBrowser, "a declined gate keeps the page")
    model.advance()
    XCTAssertEqual(model.page, .welcome, "Not now moves on without the gate")
    allowed = true
    var completions = 0
    model.onComplete = { completions += 1 }
    await model.next()
    XCTAssertTrue(model.completed)
    model.complete()
    model.advance()
    XCTAssertEqual(completions, 1, "completes once")
  }

  func testStateStore() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("onboarding-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = OnboardingStateStore(userDataDirectory: directory)
    XCTAssertTrue(store.shouldPresent(arguments: ["Dew"]))
    XCTAssertFalse(store.shouldPresent(arguments: ["Dew", "--e2e"]))
    XCTAssertFalse(store.shouldPresent(arguments: ["Dew", "--skip-onboarding"]))
    store.markCompleted(at: Date(timeIntervalSince1970: 100))
    XCTAssertEqual(store.load(), OnboardingStateStore.State(completed: true, completedAt: Date(timeIntervalSince1970: 100)))
    XCTAssertFalse(store.shouldPresent(arguments: ["Dew"]))
  }

  /// An account set up on another Mac with a synced library: the default browser, then the welcome; nothing before the
  /// first (no chevron), back from the welcome to it.
  func testShortPath() async {
    let model = OnboardingModel()
    model.takeShortPath()
    XCTAssertEqual(model.path, [.defaultBrowser, .welcome])
    XCTAssertEqual(model.page, .defaultBrowser)
    XCTAssertEqual(model.stepCount, 2)
    XCTAssertEqual(model.step, 1)
    XCTAssertFalse(model.canGoBack)
    XCTAssertFalse(model.showsBack)
    await model.next()
    XCTAssertEqual(model.page, .welcome)
    XCTAssertTrue(model.canGoBack && model.showsBack)
    model.back()
    XCTAssertEqual(model.page, .defaultBrowser)
    // Taken on the welcome (a resumed setup), it stays there.
    let resumed = OnboardingModel()
    resumed.go(to: .welcome)
    resumed.takeShortPath()
    XCTAssertEqual(resumed.page, .welcome)
  }

  /// The short setup on a Mac waiting for an encrypted account's key: the wait is a step after the default browser's,
  /// which moves on by itself once the wait ends (on its step: to the welcome). Found later than the default browser's
  /// page, it isn't added (the page that lets it in opens after setup). Never on the whole setup's path.
  func testShortPathWaitsForTheKeyInAStepOfItsOwn() async {
    let whole = OnboardingModel()
    whole.keyWaitStarted()
    XCTAssertFalse(whole.waitsForKey)
    XCTAssertFalse(whole.path.contains(.joinSync))

    let model = OnboardingModel()
    model.takeShortPath()
    model.keyWaitStarted()
    XCTAssertEqual(model.path, [.defaultBrowser, .joinSync, .welcome])
    XCTAssertEqual(model.stepCount, 3)
    await model.next()
    XCTAssertEqual(model.page, .joinSync)
    XCTAssertEqual(model.step, 2)
    model.keyWaitEnded()
    XCTAssertEqual(model.page, .welcome, "let in: on by itself")
    XCTAssertEqual(model.path, [.defaultBrowser, .welcome])
    model.back()
    XCTAssertEqual(model.page, .defaultBrowser, "back past a wait that's over")

    // Past the default browser's page before the Mac knew: no step under the welcome.
    let late = OnboardingModel()
    late.takeShortPath()
    await late.next()
    late.keyWaitStarted()
    XCTAssertEqual(late.path, [.defaultBrowser, .welcome])

    // Over before its step showed: it goes, and the page stays where it is.
    let early = OnboardingModel()
    early.takeShortPath()
    early.keyWaitStarted()
    early.keyWaitEnded()
    XCTAssertEqual(early.page, .defaultBrowser)
    XCTAssertEqual(early.path, [.defaultBrowser, .welcome])
  }

  /// A SigmaOS account is looked for only while the import step can still list it: through setup (Back reaches it from
  /// later pages), not once an import runs or ran, not in the short setup, never once setup is done.
  func testListsSigmaOSAccountOnlyWhileTheImportStepCanShowIt() {
    let model = OnboardingModel()
    XCTAssertTrue(model.listsSigmaOSAccount, "the browsers")
    model.importStage = .what
    XCTAssertTrue(model.listsSigmaOSAccount, "what comes over")
    model.advance()
    XCTAssertTrue(model.listsSigmaOSAccount, "a later page, with nothing brought: Back reaches it")
    model.importStage = .importing
    XCTAssertFalse(model.listsSigmaOSAccount, "an import running")
    model.importStage = .done
    XCTAssertFalse(model.listsSigmaOSAccount, "an import done")
    let short = OnboardingModel()
    short.takeShortPath()
    XCTAssertFalse(short.listsSigmaOSAccount, "the short setup has no import step")
    let done = OnboardingModel()
    done.complete()
    XCTAssertFalse(done.listsSigmaOSAccount, "setup over")
  }

  /// A relaunch mid-setup picks up at the page reached; the import page and a finished setup don't.
  func testStateStoreKeepsProgressUntilDone() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("onboarding-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = OnboardingStateStore(userDataDirectory: directory)
    XCTAssertNil(store.load().resumePage, "nothing yet")
    store.saveProgress(page: .importData, startedFresh: false, importLanded: false)
    XCTAssertNil(store.load().resumePage, "the import page starts over")
    store.saveProgress(page: .basics, startedFresh: true, importLanded: false)
    XCTAssertEqual(store.load().resumePage, .basics)
    XCTAssertEqual(store.load().startedFresh, true)
    store.saveProgress(page: .ai, startedFresh: true, importLanded: false)
    XCTAssertEqual(store.load().resumePage, .ai)
    store.saveProgress(page: .browsing, startedFresh: true, importLanded: false)
    XCTAssertEqual(store.load().resumePage, .browsing)
    // Saved before the basics were split in two (one "basics" page): it picks up at the first of them, Search your way.
    try Data(#"{"completed":false,"page":"basics","startedFresh":true}"#.utf8).write(to: store.url)
    XCTAssertEqual(store.load().resumePage, .basics)
    try Data(#"{"completed":false,"page":"somethingGone"}"#.utf8).write(to: store.url)
    XCTAssertNil(store.load().resumePage, "a page that no longer exists starts over")
    store.saveProgress(page: .look, startedFresh: false, importLanded: true, showsApps: true,
                       importEligibleForDewAgent: true, importBroughtSpaces: true, setUpWithDew: false, syncOn: false)
    XCTAssertEqual(store.load().showsApps, true, "Pick your apps' place on the path is kept")
    XCTAssertEqual(store.load().importLanded, true)
    XCTAssertEqual(store.load().importEligibleForDewAgent, true)
    XCTAssertEqual(store.load().importBroughtSpaces, true)
    XCTAssertEqual(store.load().setUpWithDew, false)
    XCTAssertEqual(store.load().syncOn, false, "the Sync step's Off is kept")
    XCTAssertTrue(store.shouldPresent(arguments: ["Dew"]), "still to finish")
    store.markCompleted(at: Date(timeIntervalSince1970: 100))
    XCTAssertNil(store.load().resumePage, "done: nothing to resume")
    store.saveProgress(page: .look, startedFresh: false, importLanded: true)
    XCTAssertTrue(store.load().completed, "progress never undoes a finished setup")
    // A file from before progress was kept still reads.
    try Data(#"{"completed":false}"#.utf8).write(to: store.url)
    XCTAssertEqual(store.load(), OnboardingStateStore.State())
  }

  /// Automatic Set Up with Dew on landing: runs only when an import brought pages or readable bookmarks and AI is
  /// enabled (including after a mid-setup relaunch where persisted eligibility replaces the in-memory summary).
  func testAutoSetupDecision() {
    var countCalls = 0
    XCTAssertTrue(OnboardingAutoSetup.shouldStart(
      hasDewAgent: true, aiEnabled: true, importedTabs: 1, importedBookmarks: 0,
      importLanded: false, libraryCounts: { countCalls += 1; return (1, 0) }), "import with pages + AI on")
    XCTAssertEqual(countCalls, 0, "tab-count path avoids scanning the library")
    XCTAssertTrue(OnboardingAutoSetup.shouldStart(
      hasDewAgent: true, aiEnabled: true, importedTabs: 0, importedBookmarks: 12,
      importLanded: false, libraryCounts: { (0, 12) }), "bookmarks-only import + AI on")
    XCTAssertFalse(OnboardingAutoSetup.shouldStart(
      hasDewAgent: true, aiEnabled: true, importedTabs: 0, importedBookmarks: 12,
      importLanded: false, libraryCounts: { (0, 0) }), "bookmarks not readable by setup")
    XCTAssertFalse(OnboardingAutoSetup.shouldStart(
      hasDewAgent: true, aiEnabled: false, importedTabs: 20, importedBookmarks: 10,
      importLanded: false, libraryCounts: { (20, 10) }), "AI off never auto-starts setup")
    XCTAssertFalse(OnboardingAutoSetup.shouldStart(
      hasDewAgent: false, aiEnabled: true, importedTabs: 20, importedBookmarks: 0,
      importLanded: false, libraryCounts: { (20, 0) }), "no Dew Agent in build")
    XCTAssertFalse(OnboardingAutoSetup.shouldStart(
      hasDewAgent: true, aiEnabled: true, importedTabs: nil, importedBookmarks: nil,
      importLanded: false, libraryCounts: { (10, 10) }), "Start fresh / no import never auto-starts")
    XCTAssertTrue(OnboardingAutoSetup.shouldStart(
      hasDewAgent: true, aiEnabled: true, importedTabs: nil, importedBookmarks: nil,
      importLanded: true, importEligible: true, libraryCounts: { (0, 0) }), "resumed mid-setup after eligible import + AI on")
    XCTAssertFalse(OnboardingAutoSetup.shouldStart(
      hasDewAgent: true, aiEnabled: true, importedTabs: nil, importedBookmarks: nil,
      importLanded: true, importEligible: false, libraryCounts: { (10, 10) }), "history-only import does not qualify via unrelated library content")
    XCTAssertTrue(OnboardingAutoSetup.shouldStart(
      hasDewAgent: true, aiEnabled: true, importedTabs: nil, importedBookmarks: nil,
      importLanded: true, importEligible: nil, libraryCounts: { (8, 0) }), "legacy resumed state falls back to library counts")
    XCTAssertFalse(OnboardingAutoSetup.shouldStart(
      hasDewAgent: true, aiEnabled: false, importedTabs: nil, importedBookmarks: nil,
      importLanded: true, importEligible: true, libraryCounts: { (8, 0) }), "resumed mid-setup + AI off")
    XCTAssertFalse(OnboardingAutoSetup.shouldStart(
      hasDewAgent: true, aiEnabled: true, skippedForReturningAccount: true, importedTabs: 20, importedBookmarks: 0,
      importLanded: true, importEligible: true, libraryCounts: { (20, 0) }), "returning account skip never auto-starts")
  }
}
