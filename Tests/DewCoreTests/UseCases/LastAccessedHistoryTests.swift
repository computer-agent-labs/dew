import XCTest
@testable import DewCore

/// ⌥[ / ⌥] (`previousLastAccessedPage` / `nextLastAccessedPage`): a cursor over the pages last used across workspaces.
@MainActor
final class LastAccessedHistoryTests: XCTestCase {
  private var library: BrowserLibrary!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!
  private var w1: Workspace!
  private var w2: Workspace!
  private var a: BrowserTab!, b: BrowserTab!, c: BrowserTab!, d: BrowserTab!, e: BrowserTab!
  private var stamps: [UUID: Date] = [:]

  override func setUp() async throws {
    library = Fixture.library()
    w1 = Fixture.workspace("One", in: library)
    w2 = Fixture.workspace("Two", in: library)
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("lah-"))!),
                             effects: RecordingEffects())
    runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions,
                         preferences: actions.preferences, history: nil)
    a = Fixture.tab("https://a.test/", in: w1)
    b = Fixture.tab("https://b.test/", in: w1)
    c = Fixture.tab("https://c.test/", in: w1)
    d = Fixture.tab("https://d.test/", in: w2)
    e = Fixture.tab("https://e.test/", in: w2)
    // Used in the order a, b, d, c, e: the history alternates between the workspaces.
    for (i, tab) in [a, b, d, c, e].enumerated() {
      tab!.lastAccessed = Date(timeIntervalSinceNow: Double(i - 100))
      stamps[tab!.id] = tab!.lastAccessed
    }
    w1.primaryTab = c
    w2.primaryTab = e
    library.currentWorkspace = w2
    for tab in [a, b, c, d, e] { runtime.ensureBrowser(for: tab!) }
    refresh()
    stamps[e.id] = e.lastAccessed
  }

  private var active: BrowserTab { library.currentWorkspace!.activeTab! }

  /// What the app does after every switch and on display refreshes (`AppState.syncEngineVisibility`).
  private func refresh() { runtime.activate(active) }

  private func back() { actions.goToPreviousLastAccessedTab(from: active); refresh(); refresh() }
  private func forward() { actions.goToNextLastAccessedTab(from: active); refresh(); refresh() }

  func testOptionBracketsWalkTheHistoryBackAndForwardWithoutReorderingIt() {
    var walked: [BrowserTab] = []
    for _ in 0..<5 { back(); walked.append(active) }
    XCTAssertEqual(walked.map(\.id), [c, d, b, a, a].map(\.id), "each ⌥[ goes further back, across workspaces, and stops at the oldest")
    walked = []
    for _ in 0..<5 { forward(); walked.append(active) }
    XCTAssertEqual(walked.map(\.id), [b, d, c, e, e].map(\.id), "⌥] comes forward again, up to the newest")
    for tab in [a, b, c, d] {
      XCTAssertEqual(tab!.lastAccessed, stamps[tab!.id], "walking and showing the pages keeps their places")
    }
  }

  /// ⌥[ back, then ⌘T and Esc: the blank New Page isn't a page used, so the walk goes on and ⌥] comes forward again
  /// (it settled the walk as it was shown, and the pages walked back over were gone from the history).
  func testANewPageGivenUpDuringAWalkLeavesTheWalkAsItWas() {
    back(); back()
    XCTAssertTrue(active === d)
    let fresh = actions.newPage(openCommandBar: false)!
    XCTAssertTrue(active === fresh)
    XCTAssertEqual(c.lastAccessed, stamps[c.id], "showing the New Page drops nothing")
    XCTAssertEqual(e.lastAccessed, stamps[e.id])
    actions.discardNewPage(fresh)
    refresh()
    XCTAssertTrue(active === d, "back on the page the walk had reached")
    for tab in [a, b, c, d, e] { XCTAssertEqual(tab!.lastAccessed, stamps[tab!.id], "the history is as it was") }
    forward()
    XCTAssertTrue(active === c, "⌥] goes forward again")
    forward()
    XCTAssertTrue(active === e)
  }

  /// The New Page used instead (its first address): that settles the walk, as using any page does.
  func testANewPageThatGetsAnAddressDuringAWalkSettlesIt() {
    back(); back()
    XCTAssertTrue(active === d)
    let fresh = actions.newPage(openCommandBar: false)!
    runtime.navigate(fresh, to: URL(string: "https://new.test/")!)
    refresh()
    XCTAssertNil(c.lastAccessed, "walked back over: gone from the history once the New Page is used")
    XCTAssertNil(e.lastAccessed)
    XCTAssertEqual(d.lastAccessed, stamps[d.id])
    XCTAssertGreaterThan(fresh.lastAccessed!, d.lastAccessed!, "the page used is the newest")
    back()
    XCTAssertTrue(active === d)
  }

  /// ⌥[ and ⌥] on the blank New Page itself, during the walk: it stands just after the page the walk had reached.
  func testTheWalkGoesOnFromABlankNewPage() {
    back(); back()
    XCTAssertTrue(active === d)
    _ = actions.newPage(openCommandBar: false)
    back()
    XCTAssertTrue(active === d, "⌥[: back to the page the walk had reached, not to the newest page")
    XCTAssertEqual(d.lastAccessed, stamps[d.id])
    XCTAssertEqual(e.lastAccessed, stamps[e.id], "nothing walked back over is dropped")
    _ = actions.newPage(openCommandBar: false)
    forward()
    XCTAssertTrue(active === c, "⌥]: forward from the page the walk had reached")
    XCTAssertTrue(w2.primaryTab === d, "the New Page left behind is gone, back to its page")
    for tab in [a, b, c, d, e] { XCTAssertEqual(tab!.lastAccessed, stamps[tab!.id]) }
  }

  /// With no walk going on, a New Page that gets its address keeps the stamp it got when it was shown.
  func testANewPageThatGetsAnAddressWithoutAWalkKeepsItsStamp() {
    let fresh = actions.newPage(openCommandBar: false)!
    let shown = Date(timeIntervalSinceNow: -5)
    fresh.lastAccessed = shown
    runtime.navigate(fresh, to: URL(string: "https://new.test/")!)
    XCTAssertEqual(fresh.lastAccessed, shown)
  }

  /// With no walk going on, ⌘T and Esc are as before: back on the page, which is the newest of the history.
  func testANewPageGivenUpWithoutAWalkLeavesThePageTheNewest() {
    let fresh = actions.newPage(openCommandBar: false)!
    actions.discardNewPage(fresh)
    refresh()
    XCTAssertTrue(active === e)
    back()
    XCTAssertTrue(active === c)
  }

  func testUsingAnotherPageSettlesTheWalkAndDropsThePagesWalkedBackOver() {
    back(); back()
    XCTAssertTrue(active === d)
    actions.goToTab(b)
    refresh()
    XCTAssertNil(c.lastAccessed, "walked back over: no longer in the history")
    XCTAssertNil(e.lastAccessed)
    XCTAssertEqual(d.lastAccessed, stamps[d.id], "the page the walk stopped on keeps its place")
    XCTAssertGreaterThan(b.lastAccessed!, d.lastAccessed!, "the page used next is the newest")
    back()
    XCTAssertTrue(active === d)
    back()
    XCTAssertTrue(active === a)
  }

  func testPagesDroppedFromTheHistoryStillCountAsUsedForSuspension() {
    back(); back()
    actions.goToTab(b)
    refresh()
    XCTAssertNil(e.lastAccessed)
    let candidates = runtime.suspensionCandidates
    for dropped in [c, e] {
      XCTAssertNotNil(candidates.first { $0.id == dropped!.id }?.lastAccessed, "ranked by when it was last shown, not idle")
    }
    let suspended = SuspensionPolicy.tabsToSuspend(candidates, now: Date())
    XCTAssertFalse(suspended.contains(e.id), "the page the walk started on stays loaded")
    XCTAssertFalse(suspended.contains(c.id))
  }

  func testAPageOnlyShownDuringTheWalkCountsAsUsedForSuspension() {
    back()
    runtime.activate(a)   // the other pane focused, or another window's page
    XCTAssertEqual(a.lastAccessed, stamps[a.id], "not in the history")
    let ranked = runtime.suspensionCandidates.first { $0.id == a.id }?.lastAccessed
    XCTAssertGreaterThan(try XCTUnwrap(ranked), stamps[e.id]!, "ranked by when it was shown")
    runtime.forgetWhenShown(a)
    XCTAssertEqual(runtime.suspensionCandidates.first { $0.id == a.id }?.lastAccessed, stamps[a.id])
  }

  func testComingBackToTheNewestPageEndsTheWalk() {
    back(); back()
    forward(); forward()
    XCTAssertTrue(active === e)
    runtime.activate(c)   // used again after the walk: stamped
    XCTAssertGreaterThan(c.lastAccessed!, stamps[e.id]!)
    actions.goToTab(a)
    refresh()
    XCTAssertNotNil(d.lastAccessed, "nothing dropped: the walk ended on the newest page")
    XCTAssertNotNil(e.lastAccessed)
  }

  func testShowingAnotherPageDoesNotEndTheWalk() {
    back()
    XCTAssertTrue(active === c)
    // Another window's refresh (or the other pane's focus) activates its page while the walk goes on.
    runtime.activate(e)
    XCTAssertEqual(e.lastAccessed, stamps[e.id], "not stamped")
    XCTAssertEqual(c.lastAccessed, stamps[c.id])
    back()
    XCTAssertTrue(active === d, "the walk goes on from the page it reached")
    actions.goToTab(a)
    refresh()
    XCTAssertNil(e.lastAccessed, "a switch still settles it")
  }

  func testStayingOnThePageTheWalkReachedKeepsTheWalkGoing() {
    back()
    for _ in 0..<3 { refresh() }
    XCTAssertEqual(c.lastAccessed, stamps[c.id])
    back()
    XCTAssertTrue(active === d, "from the page reached, not ping-ponging back to the page the walk started on")
  }

  func testAPageInTheOtherPaneOfTheSplitTakesTheFocus() {
    let side = Fixture.tab("https://side.test/", in: w2)
    side.displayInSideView = true
    side.lastAccessed = Date(timeIntervalSinceNow: -10)
    w2.secondaryTab = side
    runtime.ensureBrowser(for: side)
    w2.liveState.focusedOn = .primary
    refresh()
    back()
    XCTAssertTrue(active === side, "the side page, already shown, gets the focus")
    XCTAssertEqual(w2.liveState.focusedOn, .secondary)
    back()
    XCTAssertTrue(active === c, "and the walk goes on from it")
  }
}
