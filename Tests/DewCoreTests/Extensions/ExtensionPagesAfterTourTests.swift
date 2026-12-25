@testable import DewCore
import XCTest

@MainActor
final class ExtensionPagesAfterTourTests: XCTestCase {
  private var engine: MockBrowserEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var defaults: UserDefaults!
  private var tourHolds = true
  private var folderPageWaits = false
  private var foldersOpened = 0
  /// Each launch's runtime, kept as the app's services keep theirs (the hold only refers to it).
  private var runtimes: [TabRuntime] = []

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    defaults = UserDefaults(suiteName: TestDefaults.name("pages-after-tour-"))!
    actions = BrowserActions(library: library, preferences: Preferences(defaults: defaults), effects: RecordingEffects())
    tourHolds = true
    folderPageWaits = false
    foldersOpened = 0
    runtimes = []
  }

  /// A launch's runtime and hold on the same data (`defaults`), the tour as `tourHolds` says.
  private func launch(setupDone: Bool) -> (TabRuntime, ExtensionPagesAfterTour) {
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: Preferences(defaults: defaults), history: nil)
    runtimes.append(runtime)
    let pages = ExtensionPagesAfterTour(runtime: runtime, defaults: defaults, setupDone: setupDone)
    pages.tourHolds = { [unowned self] in tourHolds }
    pages.folderPageWaits = { [unowned self] in folderPageWaits }
    pages.openFolderPage = { [unowned self] in
      foldersOpened += 1
      folderPageWaits = false
      actions.createTab(in: ws, url: DewPage.unpackedExtensions.url, switchToTab: true)
    }
    return (runtime, pages)
  }

  private func pages(_ host: String) -> [BrowserTab] { library.workspaces.flatMap(\.tabs).filter { $0.url?.host() == host } }

  /// A quit while pages wait for the tour (held before their first load commits: their pending address is kept): the
  /// engine closing them as it shuts down doesn't drop them from what's kept, and at the next launch, once the tour is
  /// over, they come back by their addresses, in order, with the folder page in front. The person activating the
  /// extension that opened one brings it then, in front, with that extension's pages from this run behind it, instead
  /// of its pop-up; activated again, nothing waits for it and its pop-up opens.
  func testAQuitDuringTheTourKeepsTheWaitingPagesForTheNextLaunch() throws {
    let (runtime, hold) = launch(setupDone: false)
    hold.setupStarted()
    let one = engine.simulateUnparentedBrowser(url: URL(string: "https://one.example")!,
                                               extensionOpener: ExtensionOpener(extensionID: "ext-a", byClick: false, isTagged: true))
    // Its server never answers (the mock's `pending.test`): held with only the address it's on its way to.
    let two = engine.simulateUnparentedBrowser(url: URL(string: "https://pending.test/welcome")!)
    XCTAssertNil(two.state.url, "nothing committed")
    XCTAssertEqual(two.state.pendingNavigationURL?.host(), "pending.test")
    hold.setupEnded(tourComes: true)
    hold.tourStartAnswered()
    XCTAssertEqual(runtime.heldChromeMadeTabs.count, 2)
    XCTAssertEqual(hold.savedPages.map(\.url.host), ["one.example", "pending.test"])

    // Quit: saving stops first (`BrowserWindows.prepareForQuit`), then the engine closes every browser.
    hold.stopSaving()
    one.close(force: true)
    two.close(force: true)
    XCTAssertTrue(runtime.heldChromeMadeTabs.isEmpty)
    XCTAssertEqual(hold.savedPages.map(\.url.host), ["one.example", "pending.test"], "kept through the quit")
    XCTAssertTrue(hold.isArmed)

    // The next launch: still the tour, nothing yet; once it's over, the pages and the folder page come.
    folderPageWaits = true
    let (nextRuntime, next) = launch(setupDone: true)
    next.check()
    XCTAssertTrue(pages("one.example").isEmpty, "the tour still runs")
    let three = engine.simulateUnparentedBrowser(url: URL(string: "https://three.example")!,
                                                 extensionOpener: ExtensionOpener(extensionID: "ext-a", byClick: false, isTagged: true))
    XCTAssertTrue(pages("three.example").isEmpty, "this run's waits too")
    // The person activates the extension that opened one.example and three.example: they come instead of its pop-up,
    // the kept one in front, this run's behind it; pending.test still waits.
    XCTAssertTrue(next.personOpened("ext-a"), "pages came: no pop-up this time")
    let oneBack = try XCTUnwrap(pages("one.example").first, "back by its address")
    XCTAssertTrue(ws.primaryTab === oneBack, "the first in front")
    let threeBack = try XCTUnwrap(pages("three.example").first)
    XCTAssertTrue(nextRuntime.browser(for: threeBack) === three, "behind it, the extension's own tab")
    XCTAssertTrue(pages("pending.test").isEmpty)
    XCTAssertEqual(next.savedPages.map(\.url.host), ["pending.test"], "no longer kept")
    XCTAssertFalse(next.personOpened("ext-a"), "activated again, nothing waits for it: its pop-up opens")
    XCTAssertTrue(ws.primaryTab === oneBack)
    tourHolds = false
    next.check()
    XCTAssertEqual(pages("one.example").count, 1, "not again")
    XCTAssertEqual(pages("pending.test").count, 1, "by the address it was on its way to")
    XCTAssertEqual(foldersOpened, 1)
    XCTAssertEqual(DewPage.page(ws.primaryTab?.url), .unpackedExtensions, "the folder page in front")
    XCTAssertFalse(next.isArmed)
    XCTAssertTrue(next.savedPages.isEmpty, "nothing kept any more")
  }

  /// An earlier run's pages come before this run's, all behind; with no folder page to open, the first is in front.
  func testCarriedPagesComeBeforeThisRunsAndTheFirstIsInFrontWithNoFolderPage() throws {
    let mine = actions.createTab(in: ws, url: URL(string: "https://mine.example")!, switchToTab: true)
    let (_, first) = launch(setupDone: false)
    first.setupStarted()
    engine.simulateUnparentedBrowser(url: URL(string: "https://earlier.example")!,
                                     extensionOpener: ExtensionOpener(extensionID: "ext-e", byClick: false, isTagged: true))
    first.stopSaving()

    let (runtime, hold) = launch(setupDone: true)
    engine.simulateUnparentedBrowser(url: URL(string: "https://later.example")!)
    XCTAssertEqual(runtime.heldChromeMadeTabs.count, 1, "this run's waits too")
    XCTAssertEqual(hold.savedPages.map(\.url.host), ["earlier.example", "later.example"])
    XCTAssertTrue(ws.primaryTab === mine)
    // Activated with nowhere to open its kept page (no workspace): nothing came, so its pop-up opens, and it stays kept.
    library.currentWorkspace = nil
    XCTAssertFalse(hold.personOpened("ext-e"), "nothing came: not swallowed")
    library.currentWorkspace = ws
    XCTAssertEqual(hold.savedPages.map(\.url.host), ["earlier.example", "later.example"], "still kept")
    tourHolds = false
    hold.check()
    let earlier = try XCTUnwrap(pages("earlier.example").first)
    XCTAssertEqual(pages("later.example").count, 1)
    XCTAssertTrue(ws.primaryTab === earlier, "the earlier run's first page in front")
    XCTAssertEqual(foldersOpened, 0)
  }

  /// Set Up not shown to the person (no hold): the folder page opens as it ends, as it always did. Shown, with a tour
  /// to come: it waits for the tour; with none, it opens as Set Up ends.
  func testTheFolderPageOpensAsSetUpEndsUnlessATourComes() {
    folderPageWaits = true
    let (_, notArmed) = launch(setupDone: false)
    notArmed.setupEnded(tourComes: true)
    XCTAssertEqual(foldersOpened, 1, "not held: at once")

    folderPageWaits = true
    let (_, noTour) = launch(setupDone: false)
    noTour.setupStarted()
    tourHolds = false
    noTour.setupEnded(tourComes: false)
    XCTAssertEqual(foldersOpened, 2, "no tour: as Set Up ends")

    folderPageWaits = true
    tourHolds = true
    let (_, withTour) = launch(setupDone: false)
    withTour.setupStarted()
    withTour.setupEnded(tourComes: true)
    withTour.tourStartAnswered()
    XCTAssertEqual(foldersOpened, 2, "waits for the tour")
    tourHolds = false
    withTour.check()
    XCTAssertEqual(foldersOpened, 3, "once it's over")
  }
}
