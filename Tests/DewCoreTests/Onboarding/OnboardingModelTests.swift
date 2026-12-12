import XCTest
@testable import DewCore

@MainActor
final class OnboardingModelTests: XCTestCase {
  func testPages() {
    XCTAssertEqual(OnboardingPage.allCases, [.importData, .apps, .look, .appIcon, .basics, .browsing, .ai, .agents, .sync, .defaultBrowser,
                                             .joinSync, .welcome])
    let model = OnboardingModel()
    XCTAssertEqual(model.page, .importData)
    XCTAssertEqual(model.importStage, .pick)
  }

  /// Arc / Zen: the import brings favorites, so Pick your apps is off the path: ten steps (Pick your icon after the look,
  /// Search your way, Browse in peace, AI, Connect your agents, Sync).
  func testArcPathHasTenSteps() async {
    let model = OnboardingModel()
    model.showsApps = false
    XCTAssertEqual(model.path, [.importData, .look, .appIcon, .basics, .browsing, .ai, .agents, .sync, .defaultBrowser, .welcome])
    XCTAssertEqual(model.stepCount, 10)
    XCTAssertEqual(model.step, 1)
    model.importStage = .done
    await model.next()
    XCTAssertEqual(model.page, .look)
    XCTAssertEqual(model.step, 2)
    await model.next()
    XCTAssertEqual(model.page, .appIcon)
    XCTAssertEqual(model.step, 3)
    await model.next()
    XCTAssertEqual(model.page, .basics)
    XCTAssertEqual(model.step, 4)
    model.back()
    XCTAssertEqual(model.page, .appIcon, "back from Search your way: Pick your icon")
    await model.next()
    await model.next()
    XCTAssertEqual(model.page, .browsing, "Browse in peace: after Search your way")
    XCTAssertEqual(model.step, 5)
    await model.next()
    XCTAssertEqual(model.page, .ai)
    XCTAssertEqual(model.step, 6)
    await model.next()
    XCTAssertEqual(model.page, .agents)
    XCTAssertEqual(model.step, 7)
    await model.next()
    XCTAssertEqual(model.page, .sync, "Sync: after Connect your agents")
    XCTAssertEqual(model.step, 8)
    await model.next()
    XCTAssertEqual(model.page, .defaultBrowser)
    XCTAssertEqual(model.step, 9)
    model.back()
    XCTAssertEqual(model.page, .sync, "back from the default browser: Sync")
    model.back()
    XCTAssertEqual(model.page, .agents, "then Connect your agents")
    model.back()
    XCTAssertEqual(model.page, .ai, "then AI")
    model.back()
    XCTAssertEqual(model.page, .browsing, "then Browse in peace")
    model.back()
    XCTAssertEqual(model.page, .basics, "then Search your way")
    model.go(to: .defaultBrowser)
    await model.next()
    XCTAssertEqual(model.page, .welcome)
    XCTAssertEqual(model.step, 10)
  }

  /// A build without AI or Dew's server leaves those pages out (`leftOut`): Browse in peace goes on to the default
  /// browser and back, and the dots count only what's on the path.
  func testLeftOutPagesAreOffThePath() async {
    let model = OnboardingModel()
    model.showsApps = false
    model.leftOut = { [.ai, .agents, .sync] }
    XCTAssertEqual(model.path, [.importData, .look, .appIcon, .basics, .browsing, .defaultBrowser, .welcome])
    XCTAssertEqual(model.stepCount, 7)
    model.go(to: .sync)
    XCTAssertEqual(model.page, .importData, "a page left out can't be gone to")
    model.go(to: .browsing)
    await model.next()
    XCTAssertEqual(model.page, .defaultBrowser, "past the pages left out")
    XCTAssertEqual(model.step, 6)
    model.back()
    XCTAssertEqual(model.page, .browsing, "and back over them")
  }

  /// Start fresh (or a browser that brings no favorites): Pick your apps second, eleven steps.
  func testFreshPathHasElevenSteps() async {
    let model = OnboardingModel()
    model.showsApps = true
    XCTAssertEqual(model.stepCount, 11)
    model.go(to: .apps)
    XCTAssertEqual(model.page, .apps)
    XCTAssertEqual(model.step, 2)
    await model.next()
    XCTAssertEqual(model.page, .look)
    XCTAssertEqual(model.step, 3)
    await model.next()
    XCTAssertEqual(model.page, .appIcon)
    XCTAssertEqual(model.step, 4)
    model.go(to: .welcome)
    XCTAssertEqual(model.step, 11)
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
    XCTAssertTrue(model.showsBack)
    XCTAssertEqual(model.page, .look)
    model.back()
    XCTAssertEqual(model.page, .importData)
    XCTAssertEqual(model.importStage, .done, "back to what landed")
    XCTAssertTrue(model.isBack)

    model.showsApps = true
    model.advance()
    XCTAssertEqual(model.page, .apps)
    model.advance()
    model.back()
    XCTAssertEqual(model.page, .apps, "back from Look on the fresh path: Pick your apps")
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
