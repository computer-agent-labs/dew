import AppKit
import XCTest
@testable import DewCore

/// A page closing itself for a rule tweak (`PageRules`): which pages, when, and what the reader takes from a page. Most of
/// it with the GitHub preset, a rule like any other.
@MainActor
final class PageRulesTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!
  private var effects: RecordingEffects!
  private var rules: PageRules!
  private var home: BrowserTab!
  /// The words each page shows now, and whether something is typed in it; none: it can't be read.
  private var says: [BrowserID: (words: Set<String>, draft: Bool)] = [:]
  /// Runs as a page is being read.
  private var whileReading: (@MainActor () -> Void)?
  private var fields = false
  /// Pull requests merged on GitHub while their pages still say open, and how often each page was asked about.
  private var mergedElsewhere: Set<BrowserID> = []
  private var asked: [BrowserID: Int] = [:]
  private var offers = false
  private var inFront = true
  private var told: [PageNeed] = []
  private let time = VirtualTime()
  private let pr = "https://github.com/acme/app/pull/42"
  private static let spot = PageTweakTarget(role: "status", name: "Status")

  override func setUp() async throws {
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("finished-"))!), effects: effects)
    runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions, preferences: actions.preferences, history: nil)
    let time = self.time
    rules = PageRules(runtime: runtime, library: library, actions: actions, offered: { [weak self] in self?.offers == true ? [GitHubRuleSuggestions.recipe] : [] },
                      inFront: { [weak self] in self?.inFront != false }, read: { [weak self] in self?.read($0, $1) }, sleep: { await time.sleep($0) })
    rules.onNeed = { [weak self] in self?.told.append($0) }
    runtime.onVisibleTabsChanged = { [weak self] _ in self?.rules.visiblePagesChanged() }
    home = await open("https://example.com/")
  }

  override func tearDown() async throws {
    // First: a finished clock no longer waits, so the look that comes every minute while there are rules would never end.
    rules = nil
    time.finish()
    try await super.tearDown()
  }

  private func read(_ browser: any BrowserHandle, _ questions: [PageQuestion]) -> PageReading? {
    let fresh = questions.contains { $0.fresh != nil }
    if fresh { asked[browser.id, default: 0] += 1 }
    let page = says[browser.id]
    whileReading?()
    guard let page else { return nil }
    let words = fresh && mergedElsewhere.contains(browser.id) ? ["Merged"] : page.words
    return PageReading(questions.map { question in
      .init(had: question.trigger.had?.text.contains(where: words.contains) == true, has: question.trigger.has.text.contains(where: words.contains))
    }, hasDraft: page.draft, hasFields: fields)
  }
  private func open(_ url: String) async -> BrowserTab {
    let tab = actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    await time.advance(by: .zero)
    return tab
  }
  private func show(_ tabs: BrowserTab...) async {
    if let tab = tabs.first { actions.goToTab(tab) }
    runtime.setVisibleTabs(tabs)
    await time.advance(by: .zero)
  }
  private func say(_ words: String..., draft: Bool = false, on tab: BrowserTab) {
    says[runtime.browser(for: tab)!.id] = (Set(words), draft)
  }
  @discardableResult
  private func addRule(_ trigger: RuleTrigger, site: String, _ action: RuleTweakStep = .closeAfterLeaving(seconds: 5)) throws -> Tweak {
    let recipe = TweakRecipe(name: "A rule", kind: .rule, scope: TweakWhere(site: site), steps: [RuleTweakStep.when(trigger).value, action.value])
    let tweak = try library.addTweak(recipe).get()
    rules.rulesChanged()
    return tweak
  }
  @discardableResult
  private func addRule(target: TweakRuleTarget = .site, page: String? = nil, workspace: UUID? = nil) throws -> Tweak {
    let scope = TweakInferredScope(target: target, whereToApply: TweakWhere(site: "github.com", workspaceID: workspace), pageURL: page.flatMap(URL.init(string:)))
    return try library.addTweak(XCTUnwrap(TweakRecipe.githubPullRequestClose(scope: scope))).get()
  }
  /// The page, shown while it was open and again once merged: leaving it is all that's left.
  private func mergedPage(_ url: String? = nil) async -> BrowserTab {
    let tab = await open(url ?? pr)
    say("Open", on: tab)
    await show(tab)
    await show(home)
    say("Merged", on: tab)
    await show(tab)
    return tab
  }
  private func isClosed(_ tab: BrowserTab) -> Bool { tab.liveState.pendingDeletion }

  func testAMergedPageClosesFiveSecondsAfterItsLeft() async throws {
    try addRule()
    let tab = await mergedPage()
    await time.advance(by: .seconds(60))
    XCTAssertFalse(isClosed(tab), "never while it's shown")
    await show(home)
    await time.advance(by: .seconds(4))
    XCTAssertFalse(isClosed(tab))
    await show(tab)
    await time.advance(by: .seconds(60))
    XCTAssertFalse(isClosed(tab), "coming back stops it")
    await show(home)
    await time.advance(by: .seconds(4.9))
    XCTAssertFalse(isClosed(tab), "leaving again starts a new five seconds")
    await time.advance(by: .seconds(0.2))
    XCTAssertTrue(isClosed(tab))
    XCTAssertEqual(effects.toasts.last?.title, "Page marked as done")
    XCTAssertEqual(effects.toasts.last?.subtitle?.hasSuffix("” says “Merged”"), true)
    XCTAssertEqual(effects.toasts.last?.actionTitle, "Undo")
  }

  func testAMergeWhileThePageIsInTheBackgroundIsNoticedWhenThePersonMoves() async throws {
    try addRule()
    let tab = await open(pr), other = await open("https://example.com/other")
    say("Open", on: tab)
    await show(tab)
    await show(home)
    await time.advance(by: .seconds(60))
    let id = runtime.browser(for: tab)!.id
    XCTAssertEqual(asked[id], 1, "asked as it was left, and not again while nothing happens")
    mergedElsewhere = [id]
    await time.advance(by: .seconds(600))
    XCTAssertEqual(asked[id], 1, "nothing runs by itself")
    XCTAssertFalse(isClosed(tab))
    await show(other)
    await time.advance(by: .seconds(4))
    XCTAssertFalse(isClosed(tab), "the same five seconds")
    await time.advance(by: .seconds(2))
    XCTAssertTrue(isClosed(tab), "the page itself never said merged")
  }

  func testAskingIsPacedAndCatchesUp() async throws {
    try addRule()
    let tab = await open(pr), other = await open("https://example.com/other")
    say("Open", on: tab)
    await show(tab)
    let id = runtime.browser(for: tab)!.id
    for _ in 0..<5 { await show(home); await show(other) }
    XCTAssertEqual(asked[id], 1, "moving about asks once")
    mergedElsewhere = [id]
    await time.advance(by: .seconds(31))
    XCTAssertEqual(asked[id], 2, "and once more at the end, for the moves meanwhile")
    await time.advance(by: .seconds(6))
    XCTAssertTrue(isClosed(tab))
  }

  func testNothingIsAskedWithoutARuleOrForAPageThatStays() async throws {
    offers = true
    let free = await open(pr)
    say("Open", on: free)
    await show(free)
    await show(home)
    XCTAssertTrue(asked.isEmpty, "a suggestion alone never asks the site")
    try addRule()
    let pinned = await open("https://github.com/acme/app/pull/43")
    say("Open", on: pinned)
    await show(pinned)
    pinned.pinned = true
    await show(home)
    XCTAssertNil(asked[runtime.browser(for: pinned)!.id])
  }

  func testUndoKeepsThePageForGood() async throws {
    try addRule()
    let tab = await mergedPage()
    await show(home)
    await time.advance(by: .seconds(6))
    XCTAssertTrue(isClosed(tab))
    let undo = try XCTUnwrap(effects.toasts.last?.action)
    undo()
    XCTAssertFalse(isClosed(tab))
    runtime.ensureBrowser(for: tab)
    for state in ["Open", "Merged"] {
      say(state, on: tab)
      await show(tab)
      await show(home)
      await time.advance(by: .seconds(60))
    }
    XCTAssertFalse(isClosed(tab), "not closed for the same pull request again")
    actions.removeTab(tab)
    undo()
    XCTAssertTrue(isClosed(tab), "the old toast doesn't bring back a later close")
  }

  func testPagesThatStay() async throws {
    try addRule()
    let cases: [(String, @MainActor (BrowserTab) async -> Void)] = [
      ("still in a split", { tab in await self.show(self.home, tab) }),
      ("pinned", { tab in tab.pinned = true }),
      ("kept loaded", { tab in tab.keepLoaded = true }),
      ("an unsent comment", { tab in self.say("Merged", draft: true, on: tab) }),
      ("can't be read", { tab in self.says[self.runtime.browser(for: tab)!.id] = nil }),
      ("closed, not merged", { tab in self.say("Closed", on: tab) }),
      ("with a subpage", { tab in
        let child = self.actions.createTab(in: self.ws, url: URL(string: "https://example.com/child")!, switchToTab: false)!
        child.parent = tab
      }),
    ]
    for (index, (what, change)) in cases.enumerated() {
      let tab = await mergedPage("https://github.com/acme/app/pull/\(100 + index)")
      await change(tab)
      if what != "still in a split" { await show(home) }
      await time.advance(by: .seconds(30))
      XCTAssertFalse(isClosed(tab), what)
    }
  }

  /// GitHub's pages always have a leave handler, which asks only when something would be lost.
  func testThePageItselfHasTheLastSayWithNothingShown() async throws {
    try addRule()
    var waited: [@MainActor () -> Void] = []
    runtime.pagesAsked.afterAnswerWait = { waited.append($0) }
    func leave(_ number: Int, _ handler: MockBrowserHandle.BeforeUnload) async throws -> (BrowserTab, MockBrowserHandle) {
      let tab = await mergedPage("https://github.com/acme/app/pull/\(number)")
      let browser = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
      browser.beforeUnload = handler
      await show(home)
      await time.advance(by: .seconds(6))
      return (tab, browser)
    }
    let (plain, asked) = try await leave(1, .leaves)
    XCTAssertEqual(asked.beforeUnloadAsks, 1)
    XCTAssertTrue(isClosed(plain), "a handler that lets go")
    let (unsaved, browser) = try await leave(2, .asks)
    XCTAssertFalse(isClosed(unsaved), "a page that would ask stays")
    XCTAssertEqual(browser.beforeUnloadDialogs.map { $0.response?.accept }, [false], "told Stay, and nobody was asked")
    let (stuck, _) = try await leave(3, .hangs)
    XCTAssertFalse(isClosed(stuck))
    for work in waited { work() }
    await time.advance(by: .seconds(1))
    XCTAssertFalse(isClosed(stuck), "no answer isn't a yes")
  }

  func testAPageFirstSeenMergedStays() async throws {
    try addRule()
    let tab = await open(pr)
    say("Merged", on: tab)
    await show(tab)
    await show(home)
    await time.advance(by: .seconds(30))
    XCTAssertFalse(isClosed(tab), "opened to be read")
  }

  func testADraftOrASwitchedOffRuleDuringTheWaitStopsIt() async throws {
    let rule = try addRule()
    let typed = await mergedPage()
    await show(home)
    await time.advance(by: .seconds(3))
    say("Merged", draft: true, on: typed)
    await time.advance(by: .seconds(10))
    XCTAssertFalse(isClosed(typed), "typed in it since")

    let other = await mergedPage("https://github.com/acme/app/pull/43")
    await show(home)
    await time.advance(by: .seconds(3))
    library.removeTweak(id: rule.id)
    await time.advance(by: .seconds(10))
    XCTAssertFalse(isClosed(other), "the rule is gone")
  }

  /// Opened in the background and merged before anyone looked: it's there to be read.
  func testAPageNobodyLookedAtStays() async throws {
    try addRule()
    let tab = await open(pr), other = await open("https://example.com/other")
    say("Open", on: tab)
    rules.look(at: tab.id)
    await show(home)
    mergedElsewhere = [runtime.browser(for: tab)!.id]
    await show(other)
    await time.advance(by: .seconds(60))
    XCTAssertFalse(isClosed(tab))
    say("Merged", on: tab)
    await show(tab)
    await show(home)
    await time.advance(by: .seconds(6))
    XCTAssertTrue(isClosed(tab), "looked at and left")
  }

  func testWhatWasTypedInAFieldKeepsThePage() async throws {
    try addRule()
    fields = true
    let typed = await mergedPage(), only = await mergedPage("https://github.com/acme/app/pull/43")
    runtime.notePageFilled(tabID: typed.id)
    await show(home)
    await time.advance(by: .seconds(6))
    XCTAssertFalse(isClosed(typed))
    XCTAssertTrue(isClosed(only), "a field the page filled itself")
  }

  /// Changed while a page waits, here or on another Mac: only what the rule says now is done.
  func testARuleChangedDuringTheWaitDoesWhatItSaysNow() async throws {
    let rule = try addRule(GitHubPullRequests.merged(), site: "github.com", .closeAfterLeaving(seconds: 30))
    let tab = await mergedPage()
    await show(home)
    await time.advance(by: .seconds(20))
    var recipe = rule.recipe
    recipe.steps[1] = RuleTweakStep.moveAfterLeaving(seconds: 30, to: RulePlace(folder: "Done")).value
    _ = try library.changeTweak(rule.id, to: recipe, by: "Test").get()
    rules.rulesChanged()
    await time.advance(by: .seconds(20))
    XCTAssertFalse(isClosed(tab))
    XCTAssertNil(tab.folderID, "its own wait starts anew")
    await time.advance(by: .seconds(11))
    XCTAssertFalse(isClosed(tab))
    XCTAssertEqual(tab.folderID.flatMap(ws.folder(withID:))?.name, "Done")
  }

  func testAHeaderDrawnLateIsReadAgain() async throws {
    try addRule()
    let tab = await open(pr)
    say("Loading", on: tab)
    await show(tab)
    say("Open", on: tab)
    await time.advance(by: .seconds(1))
    say("Merged", on: tab)
    await show(home)
    await time.advance(by: .seconds(6))
    XCTAssertTrue(isClosed(tab), "open was seen on the second read")
  }

  func testARuleForOnePageOrAWorkspaceCoversOnlyThat() async throws {
    let elsewhere = Workspace(title: "Elsewhere")
    library.addToWorkspaces(elsewhere)
    try addRule(target: .page, page: pr)
    try addRule(workspace: elsewhere.id)
    let its = await mergedPage(pr + "/files"), other = await mergedPage("https://github.com/acme/app/pull/43")
    await show(home)
    await time.advance(by: .seconds(6))
    XCTAssertTrue(isClosed(its))
    XCTAssertFalse(isClosed(other))
  }

  func testTheSuggestionComesOnlyAfterAMergeDewSaw() async throws {
    let current = Current()
    let maker = GitHubRuleSuggestions(library: library, currentPage: { current.tab }, saw: { [rules] in rules!.saw($0, on: $1) }) {}
    current.tab = await mergedPage()
    XCTAssertTrue(maker.suggestions(from: SuggestionLog(), at: Date()).isEmpty, "nothing is read with no rule and no offer to make")
    offers = true
    let tab = await mergedPage("https://github.com/acme/app/pull/43")
    current.tab = tab
    XCTAssertEqual(maker.suggestions(from: SuggestionLog(), at: Date()).map(\.id), [GitHubRuleSuggestions.kind])
    try addRule()
    XCTAssertTrue(maker.suggestions(from: SuggestionLog(), at: Date()).isEmpty, "a rule covers it")
    await show(home)
    await time.advance(by: .seconds(6))
    XCTAssertTrue(isClosed(tab), "kept from the suggestion, it closes this page too")
  }
  private final class Current { var tab: BrowserTab? }

  /// "When an order says Delivered": any site, any words, no change to wait for.
  func testARuleForWhatAPageHasClosesItOnceItsBeenSeenAndLeft() async throws {
    try addRule(RuleTrigger(has: PageCondition(part: Self.spot, text: ["Delivered"]), pages: "/orders/#"), site: "shop.example")
    let seen = await open("https://shop.example/orders/1"), unread = await open("https://shop.example/orders/2")
    let list = await open("https://shop.example/orders")
    for tab in [seen, unread, list] { say("Delivered", on: tab) }
    rules.look(at: unread.id)
    await show(seen)
    await show(list)
    await show(home)
    await time.advance(by: .seconds(30))
    XCTAssertTrue(isClosed(seen))
    XCTAssertFalse(isClosed(unread), "nobody has looked at it yet")
    XCTAssertFalse(isClosed(list), "an address of another shape")
  }

  func testWhatAPageHasMustStillBeThereAndMayComeLater() async throws {
    try addRule(RuleTrigger(has: PageCondition(part: Self.spot, text: ["Delivered"])), site: "shop.example")
    let gone = await open("https://shop.example/orders/1"), later = await open("https://shop.example/orders/2")
    say("Delivered", on: gone)
    say("On its way", on: later)
    await show(gone)
    await show(later)
    say("On its way", on: gone)
    await show(home)
    await time.advance(by: .seconds(60))
    XCTAssertFalse(isClosed(gone), "it doesn't say it any more")
    say("Delivered", on: later)
    await show(await open("https://example.com/other"))
    await time.advance(by: .seconds(6))
    XCTAssertTrue(isClosed(later), "the page changed itself in the background")
    XCTAssertTrue(asked.isEmpty, "no address is asked for: only the page is read")
  }

  func testAChangeCountsOnlyInItsOrderAndOnOneThing() async throws {
    try addRule(RuleTrigger(had: PageCondition(part: Self.spot, text: ["Running"]), has: PageCondition(part: Self.spot, text: ["Passed"]), pages: "/builds/#"), site: "ci.example")
    let both = await open("https://ci.example/builds/1"), moved = await open("https://ci.example/builds/2")
    say("Running", "Passed", on: both)
    await show(both)
    say("Passed", on: both)
    await show(home)
    say("Running", on: moved)
    await show(moved)
    moved.url = URL(string: "https://ci.example/builds/3")!
    say("Passed", on: moved)
    rules.look(at: moved.id)
    await time.advance(by: .zero)
    await show(home)
    await time.advance(by: .seconds(30))
    XCTAssertFalse(isClosed(both), "both at once says nothing about which came first")
    XCTAssertFalse(isClosed(moved), "another build's page")
  }

  // MARK: Moving a page

  func testAMergedPageMovesToAFolderInAWorkspaceMadeOnceAndUndoPutsItBack() async throws {
    let work = Workspace(title: "Work")
    library.addToWorkspaces(work)
    try addRule(GitHubPullRequests.merged(), site: "github.com", .moveAfterLeaving(seconds: 5, to: RulePlace(workspaceID: work.id, folder: "Done")))
    let first = await mergedPage(), above = ws.tabs.first { $0 !== first }
    await time.advance(by: .seconds(60))
    XCTAssertTrue(first.workspace === ws, "never while it's shown")
    await show(home)
    await time.advance(by: .seconds(5.1))
    XCTAssertTrue(first.workspace === work)
    XCTAssertEqual(first.folderID.flatMap(work.folder(withID:))?.name, "Done")
    XCTAssertEqual(effects.toasts.last?.title, "Page moved to “Done” in Work")
    XCTAssertFalse(isClosed(first))
    let undo = effects.toasts.last?.action

    let second = await mergedPage("https://github.com/acme/app/pull/43")
    await show(home)
    await time.advance(by: .seconds(5.1))
    XCTAssertEqual(work.folders.count, 1, "the same folder")
    XCTAssertEqual(second.folderID, work.folders.first?.id)

    undo?()
    XCTAssertTrue(first.workspace === ws)
    XCTAssertNil(first.folderID)
    XCTAssertTrue(ws.tabs.first === above, "back in its place")
    XCTAssertEqual(work.folders.count, 1, "the folder still has a page")
    await show(first)
    await show(home)
    await time.advance(by: .seconds(60))
    XCTAssertTrue(first.workspace === ws, "undone, it stays where they had it")
  }

  func testAPageMovesToAFolderInItsOwnWorkspaceAndUndoTakesTheFolderAway() async throws {
    try addRule(RuleTrigger(has: PageCondition(part: Self.spot, text: ["Delivered"])), site: "shop.com", .moveAfterLeaving(seconds: 5, to: RulePlace(folder: "Done")))
    let order = await open("https://shop.com/orders/1")
    say("Delivered", on: order)
    await show(order)
    await show(home)
    await time.advance(by: .seconds(5.1))
    XCTAssertEqual(order.folderID.flatMap(ws.folder(withID:))?.name, "Done")
    XCTAssertEqual(effects.toasts.last?.title, "Page moved to “Done”")
    effects.toasts.last?.action?()
    XCTAssertNil(order.folderID)
    XCTAssertTrue(ws.folders.isEmpty)
  }

  func testAMoveIsForItsRuleOnlyAndNeedsItsWorkspace() async throws {
    let gone = RulePlace(workspaceID: UUID())
    try addRule(GitHubPullRequests.merged(), site: "github.com", .moveAfterLeaving(seconds: 5, to: gone))
    try addRule(RuleTrigger(had: PageCondition(part: Self.spot, text: ["Open"]), has: PageCondition(part: Self.spot, text: ["Approved"])), site: "github.com",
                .moveAfterLeaving(seconds: 5, to: RulePlace(folder: "Ready")))
    let archive = Workspace(title: "Old")
    library.addToWorkspaces(archive)
    archive.archivedTimestamp = Date()
    try addRule(GitHubPullRequests.merged(), site: "github.com", .moveAfterLeaving(seconds: 5, to: RulePlace(workspaceID: archive.id)))
    try addRule()
    let tab = await open(pr)
    say("Open", on: tab)
    await show(tab)
    await show(home)
    say("Approved", on: tab)
    await show(tab)
    await show(home)
    await time.advance(by: .seconds(5.1))
    XCTAssertEqual(tab.folderID.flatMap(ws.folder(withID:))?.name, "Ready")
    tab.setMembership(nil)
    await show(tab)
    await show(home)
    await time.advance(by: .seconds(10))
    XCTAssertNil(tab.folderID, "taken out by the person, it isn't put back")
    say("Merged", on: tab)
    await show(tab)
    await show(home)
    await time.advance(by: .seconds(5.1))
    XCTAssertTrue(isClosed(tab), "another rule still acts, and one whose workspace is gone or archived does nothing")
  }

  // MARK: Telling the person

  private let ready = RuleTrigger(has: PageCondition(part: PageRulesTests.spot, text: ["Changes requested"]))

  func testAPageInTheBackgroundThatChangesNeedsYouOnceUntilItsSeen() async throws {
    try addRule(ready, site: "github.com", .needsYou)
    let tab = await open(pr)
    say("Open", on: tab)
    await show(tab)
    await show(home)
    await time.advance(by: .seconds(10))
    XCTAssertTrue(told.isEmpty)
    say("Changes requested", on: tab)
    await time.advance(by: .seconds(61))
    XCTAssertEqual(told.map(\.trigger.has.text), [["Changes requested"]], "read while the person stays on another page")
    XCTAssertTrue(told.first?.tab === tab)
    XCTAssertEqual(rules.needs.open.count, 1)
    XCTAssertEqual(asked[runtime.browser(for: tab)!.id], nil, "the site isn't asked")
    await time.advance(by: .seconds(300))
    XCTAssertEqual(told.count, 1, "once")
    await show(tab)
    XCTAssertTrue(rules.needs.open.isEmpty, "seen")
    await show(home)
    await time.advance(by: .seconds(120))
    XCTAssertEqual(told.count, 1)

    say("Open", on: tab)
    await time.advance(by: .seconds(61))
    say("Changes requested", on: tab)
    await time.advance(by: .seconds(61))
    XCTAssertEqual(told.count, 2, "gone and back is news again")
    say("Open", on: tab)
    await time.advance(by: .seconds(61))
    XCTAssertTrue(rules.needs.open.isEmpty, "no longer so, no card")
  }

  func testWhatThePersonSawOrWasThereFromTheStartIsntNews() async throws {
    try addRule(ready, site: "github.com", .needsYou)
    let old = await open(pr)
    say("Changes requested", on: old)
    await show(old)
    await show(home)
    let watched = await open("https://github.com/acme/app/pull/43")
    say("Open", on: watched)
    await show(watched)
    await time.advance(by: .seconds(10))
    say("Changes requested", on: watched)
    await show(home)
    await time.advance(by: .seconds(200))
    XCTAssertTrue(told.isEmpty)
  }

  /// A build that fails, runs again and fails again: news each time. A pull request's page may only be behind.
  func testAChangeThatHappensAgainIsToldAgain() async throws {
    let part = Self.spot
    try addRule(RuleTrigger(had: PageCondition(part: part, text: ["Running"]), has: PageCondition(part: part, text: ["Failed"])), site: "ci.example", .needsYou)
    let build = await open("https://ci.example/builds/1")
    say("Running", on: build)
    await show(build)
    await show(home)
    for times in 1...2 {
      say("Failed", on: build)
      await time.advance(by: .seconds(61))
      XCTAssertEqual(told.count, times)
      XCTAssertEqual(rules.needs.open.count, 1)
      say("Running", on: build)
      await time.advance(by: .seconds(61))
      XCTAssertTrue(rules.needs.open.isEmpty, "running again, no card")
    }
  }

  func testNothingIsReadOrToldOfAnIncognitoPageOrForARuleThatWentMeanwhile() async throws {
    let rule = try addRule(ready, site: "github.com", .needsYou)
    let tab = await open(pr)
    say("Open", on: tab)
    await show(tab)
    await show(home)
    await time.advance(by: .seconds(61))
    say("Changes requested", on: tab)
    whileReading = { [library] in library!.setTweak(rule.id, on: false) }
    await time.advance(by: .seconds(61))
    XCTAssertTrue(told.isEmpty, "switched off while the page was read")
    whileReading = nil
    library.setTweak(rule.id, on: true)
    rules.rulesChanged()
    await time.advance(by: .seconds(61))
    XCTAssertEqual(told.count, 1, "on again, it looks again")

    say("Open", on: tab)
    await time.advance(by: .seconds(61))
    say("Changes requested", on: tab)
    var reads = 0
    whileReading = { [ws] in
      reads += 1
      ws!.isPrivate = true
    }
    await time.advance(by: .seconds(61))
    XCTAssertEqual(reads, 1)
    XCTAssertEqual(told.count, 1, "it went incognito while it was read")
    await time.advance(by: .seconds(300))
    XCTAssertEqual(reads, 1, "and isn't read again")
  }

  func testAFavoritesCardWaitsWhileIncognitoIsInFrontAndItsNewsGoesOn() async throws {
    try addRule(ready, site: "github.com", .needsYou)
    let favorite = await open(pr)
    XCTAssertTrue(actions.makeFavorite(favorite))
    runtime.ensureBrowser(for: favorite)
    say("Open", on: favorite)
    await show(favorite)
    await show(home)
    await time.advance(by: .seconds(10))
    say("Changes requested", on: favorite)
    await time.advance(by: .seconds(61))
    XCTAssertEqual(rules.needs.open.count, 1)

    let incognito = Workspace(title: "Incognito")
    incognito.isPrivate = true
    library.addToWorkspaces(incognito)
    let hidden = try XCTUnwrap(actions.createTab(in: incognito, url: URL(string: "https://example.com/3")!, switchToTab: true))
    library.currentWorkspace = incognito
    runtime.setVisibleTabs([hidden])
    await time.advance(by: .seconds(130))
    XCTAssertTrue(rules.needs.open.isEmpty)
    library.currentWorkspace = ws
    await show(home)
    XCTAssertEqual(rules.needs.open.count, 1, "still there")
    say("Open", on: favorite)
    await time.advance(by: .seconds(61))
    say("Changes requested", on: favorite)
    await time.advance(by: .seconds(61))
    XCTAssertEqual(told.count, 2, "read again after incognito")
  }

  func testACardIsForWhatThePageAndTheRuleAreNow() async throws {
    let rule = try addRule(ready, site: "github.com", .needsYou)
    let tab = await open(pr)
    say("Open", on: tab)
    await show(tab)
    await show(home)
    await time.advance(by: .seconds(10))
    say("Changes requested", on: tab)
    await time.advance(by: .seconds(61))
    XCTAssertEqual(rules.needs.open.count, 1)
    let url = tab.url
    tab.url = URL(string: "https://github.com/login")!
    XCTAssertTrue(rules.needs.open.isEmpty, "the page went somewhere else")
    tab.url = url
    XCTAssertEqual(rules.needs.open.count, 1)
    var recipe = rule.recipe
    recipe.steps[1] = RuleTweakStep.closeAfterLeaving(seconds: 60).value
    _ = try library.changeTweak(rule.id, to: recipe, by: "Test").get()
    XCTAssertTrue(rules.needs.open.isEmpty, "it doesn't tell any more")
  }

  func testAPageOnScreenTellsWhileThePersonIsInAnotherApp() async throws {
    try addRule(ready, site: "github.com", .needsYou)
    let tab = await open(pr)
    say("Open", on: tab)
    await show(tab)
    await time.advance(by: .seconds(10))
    rules.personLeft()
    inFront = false
    await time.advance(by: .seconds(1))
    say("Changes requested", on: tab)
    await time.advance(by: .seconds(61))
    XCTAssertEqual(told.count, 1)
    XCTAssertEqual(rules.needs.open.count, 1, "changed a second after they left")
    inFront = true
    rules.personCameBack()
    XCTAssertTrue(rules.needs.open.isEmpty, "back in front of it")
  }

  func testAChangeToldOfFromGitHubItselfIsToldOnce() async throws {
    try addRule(GitHubPullRequests.merged(), site: "github.com", .needsYou)
    let tab = await open(pr)
    say("Open", on: tab)
    await show(tab)
    await show(home)
    mergedElsewhere.insert(runtime.browser(for: tab)!.id)
    await time.advance(by: .seconds(31))
    let other = await open("https://example.com/2")
    await show(other)
    await time.advance(by: .seconds(1))
    XCTAssertEqual(told.count, 1)
    await time.advance(by: .seconds(200))
    await show(home)
    await time.advance(by: .seconds(100))
    XCTAssertEqual(told.count, 1, "its page may still say Open")
    XCTAssertEqual(rules.needs.open.count, 1)
  }

  /// Nobody touches Dew: the label is asked for once a minute, until it's told of.
  func testAPullRequestIsAskedForWhileThePersonIsElsewhere() async throws {
    try addRule(GitHubPullRequests.merged(), site: "github.com", .needsYou)
    let tab = await open(pr)
    say("Open", on: tab)
    await show(tab)
    await show(home)
    rules.personLeft()
    inFront = false
    await time.advance(by: .seconds(125))
    let id = runtime.browser(for: tab)!.id, before = asked[id] ?? 0
    XCTAssertTrue((1...4).contains(before), "\(before)")
    XCTAssertTrue(told.isEmpty)
    mergedElsewhere.insert(id)
    await time.advance(by: .seconds(61))
    XCTAssertEqual(told.count, 1)
    let after = asked[id]
    await time.advance(by: .seconds(600))
    XCTAssertEqual(asked[id], after, "told of, it isn't asked for any more")
    XCTAssertEqual(told.count, 1)
  }

  func testACardGoesWithItsPageOrItsRuleAndNothingRunsWithoutOne() async throws {
    let page = await open(pr)
    say("Open", on: page)
    await show(home)
    let rule = try addRule(ready, site: "github.com", .needsYou)
    await time.advance(by: .seconds(10))
    say("Changes requested", on: page)
    await time.advance(by: .seconds(61))
    XCTAssertEqual(rules.needs.open.count, 1, "a page already open when the rule was kept")
    library.setTweak(rule.id, on: false)
    XCTAssertTrue(rules.needs.open.isEmpty)
    rules.rulesChanged()
    XCTAssertTrue(rules.needs.all.isEmpty)

    library.setTweak(rule.id, on: true)
    rules.rulesChanged()
    say("Open", on: page)
    await time.advance(by: .seconds(130))
    say("Changes requested", on: page)
    await time.advance(by: .seconds(61))
    XCTAssertEqual(rules.needs.open.count, 1)
    actions.removeTab(page)
    XCTAssertTrue(rules.needs.open.isEmpty)
  }

  func testAFewPagesARuleWaitsOnStayLoaded() async throws {
    try addRule(ready, site: "github.com", .needsYou)
    var tabs: [BrowserTab] = []
    for n in 1...7 {
      let tab = await open("https://github.com/acme/app/pull/\(n)")
      tab.lastAccessed = Date(timeIntervalSince1970: Double(n))
      say("Open", on: tab)
      rules.look(at: tab.id)
      await time.advance(by: .seconds(8))
    }
    tabs = ws.tabs.filter { $0.url?.host() == "github.com" }
    XCTAssertEqual(tabs.filter { runtime.staysForRule($0.id) }.count, PageRules.mostAwake)
    XCTAssertFalse(runtime.staysForRule(home.id))
    for tweak in library.tweaks { library.removeTweak(id: tweak.id) }
    rules.rulesChanged()
    XCTAssertFalse(tabs.contains { runtime.staysForRule($0.id) }, "nothing to wait for")
  }

  func testWhichAddressesAreOneThing() {
    let trigger = GitHubPullRequests.merged()
    let same = trigger.thing(URL(string: pr))
    XCTAssertNotNil(same)
    for url in [pr + "/", pr + "/files", pr + "/checks?check_run_id=1", pr + "#issuecomment-1", "https://www.github.com/acme/app/pull/42"] {
      XCTAssertEqual(trigger.thing(URL(string: url)), same, url)
    }
    for url in ["https://github.com/acme/app/issues/42", "https://github.com/acme/app/pulls", "https://github.com/acme/app/pull/new",
                "https://github.com/acme/app/pull/+42", "ftp://github.com/acme/app/pull/42", "https://github.com.evil.test/acme/app/pull/42",
                "https://gist.github.com/acme/app/pull/42"] {
      XCTAssertNotEqual(trigger.thing(URL(string: url)), same, url)
    }
    let whole = RuleTrigger(has: PageCondition(part: Self.spot, text: ["x"]))
    XCTAssertNotEqual(whole.thing(URL(string: "https://a.example/watch?v=1")), whole.thing(URL(string: "https://a.example/watch?v=2")))
    XCTAssertEqual(whole.thing(URL(string: "https://a.example/watch?v=1#t")), whole.thing(URL(string: "https://a.example/watch/?v=1")))
    XCTAssertNotEqual(whole.thing(URL(string: "https://a.example/#/orders/1")), whole.thing(URL(string: "https://a.example/#/orders/2")))
  }

  /// Only the preset's own label on a pull request's page is asked for: no tweak names an address.
  func testOnlyGitHubsOwnLabelIsAskedFor() {
    let url = URL(string: pr + "/files")
    XCTAssertEqual(FreshLook.at(url, for: GitHubPullRequests.merged())?.path, "/acme/app/pull/42/hovercard")
    XCTAssertNil(FreshLook.at(url, for: RuleTrigger(has: PageCondition(part: Self.spot, text: ["Merged"]))))
    XCTAssertNil(FreshLook.at(URL(string: "https://github.com/acme/app/issues/42"), for: GitHubPullRequests.merged()))
    XCTAssertNil(FreshLook.at(URL(string: "https://git.example/acme/app/pull/42"), for: GitHubPullRequests.merged()))
  }

  private func reading(_ trigger: RuleTrigger, in html: String, _ view: DOMTestWebView) async throws -> PageReading? {
    let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
    try await view.load(html: "<body>\(html)</body>", baseURL: URL(string: pr)!, frame: frame, sources: []) { _ in }
    return PageReading(try await view.evalJS(PageReading.script([PageQuestion(trigger)])), count: 1)
  }

  /// The labels as GitHub draws them: the conversation's, and the older `/files` page's.
  func testTheReaderTakesOnlyThePullRequestsOwnLabel() async throws {
    func label(_ says: String) -> String { #"<span data-component="StateLabel" data-size="medium" data-status="x"><svg></svg>\#(says)</span>"# }
    let mentioned = #"<span title="Status: Merged" class="State State--merged State--small">Merged</span>"#
    let old = #"<span reviewable_state="ready" title="Status: Merged" class="State State--merged"> Merged </span>"#
    let cases: [(String, String, Bool, Bool, Bool)] = [
      ("open, twice", label("Open") + label("Open"), true, false, false),
      ("a draft pull request", label("Draft"), true, false, false),
      ("merged", label("Merged"), false, true, false),
      ("merged, older page", old, false, true, false),
      ("closed", label("Closed"), false, false, false),
      ("open, a merged one mentioned", label("Open") + mentioned, true, false, false),
      ("only a merged one mentioned", mentioned, false, false, false),
      ("a comment not sent", label("Merged") + "<textarea>half a thought</textarea>", false, true, true),
      ("a rich text comment not sent", label("Merged") + #"<div contenteditable="true">half a thought</div>"#, false, true, true),
      ("two that say different things", label("Open") + label("Merged"), false, false, false),
      ("an empty box, and a hidden edit form as it came", label("Merged") + #"<textarea></textarea><textarea style="display:none">sent</textarea>"#,
       false, true, false),
    ]
    try await DOMTestWebViewPool.shared.withView(frame: CGRect(x: 0, y: 0, width: 800, height: 600)) { view in
      for (what, html, had, has, draft) in cases {
        let read = try await reading(GitHubPullRequests.merged(), in: html, view)
        XCTAssertEqual(read, PageReading([.init(had: had, has: has)], hasDraft: draft), what)
      }
    }
  }

  /// With something typed in the page, that may be in one of these.
  func testWhichFieldsMayHoldWhatWasTyped() async throws {
    let cases: [(String, String, fields: Bool, draft: Bool)] = [
      ("a title being changed", "<input value='New title'>", true, false),
      ("nothing in it, a box to tick, one not drawn", "<input><input type='checkbox' value='on'><input value='x' hidden><input type='hidden' value='x'>", false, false),
      ("a frame", "<iframe style='width:300px;height:100px'></iframe>", true, false),
      ("a counter's frame", "<iframe style='width:1px;height:1px'></iframe>", false, false),
      ("a box two elements deep", "<x-a></x-a><script>const a = document.querySelector('x-a').attachShadow({mode: 'open'}); a.innerHTML = '<x-b></x-b>'; const b = a.firstChild.attachShadow({mode: 'open'}); b.innerHTML = '<input>'; b.firstChild.value = 'x'</script>", true, false),
      ("an element closed to Dew", "<x-c style='display:block;width:300px;height:80px'></x-c><script>document.querySelector('x-c').attachShadow({mode: 'closed'}).innerHTML = '<input>'</script>", true, false),
      ("a site's own element", "<x-box></x-box><script>document.querySelector('x-box').attachShadow({mode: 'open'}).innerHTML = '<textarea></textarea>'; document.querySelector('x-box').shadowRoot.firstChild.value = 'half a thought'</script>", false, true),
    ]
    try await DOMTestWebViewPool.shared.withView(frame: CGRect(x: 0, y: 0, width: 800, height: 600)) { view in
      for (what, html, fields, draft) in cases {
        let read = try await reading(GitHubPullRequests.merged(), in: html, view)
        XCTAssertEqual(read, PageReading([.init()], hasDraft: draft, hasFields: fields), what)
      }
    }
  }

  /// However it was drafted, a rule about what a pull request's label says reads the label: the page says those words
  /// elsewhere too.
  func testWhatAPullRequestsLabelSaysIsReadFromTheLabel() async throws {
    func rule(_ trigger: RuleTrigger, site: String = "github.com", _ action: RuleTweakStep = .closeAfterLeaving(seconds: 5)) -> TweakRecipe {
      TweakRecipe(name: "Closed", kind: .rule, scope: TweakWhere(site: site), steps: [RuleTweakStep.when(trigger).value, action.value])
    }
    let label = GitHubPullRequests.label
    let words = RuleTrigger(had: PageCondition(text: ["Open"]), has: PageCondition(text: ["closed"]), pages: GitHubPullRequests.pages)
    let kept = try XCTUnwrap(GitHubPullRequests.readingTheLabel(rule(words)).trigger)
    XCTAssertEqual(kept, RuleTrigger(had: PageCondition(part: label, text: ["Open"]), has: PageCondition(part: label, text: ["closed"]), pages: GitHubPullRequests.pages))
    XCTAssertNotNil(FreshLook.at(URL(string: pr), for: kept))
    let own = RuleTrigger(has: PageCondition(part: PageTweakTarget(selector: "[data-component=\"StateLabel\"]"), text: ["Closed"]), pages: "/acme/app/pull/#")
    XCTAssertEqual(GitHubPullRequests.readingTheLabel(rule(own, .needsYou)).trigger,
                   RuleTrigger(had: PageCondition(part: label, text: ["Open", "Draft", "Merged"]), has: PageCondition(part: label, text: ["Closed"]), pages: "/acme/app/pull/#"),
                   "one that tells waits for the change")

    let page = #"<span data-component="StateLabel" data-size="medium" data-status="x">Closed</span><p>1 open issue</p>"#
    try await DOMTestWebViewPool.shared.withView(frame: CGRect(x: 0, y: 0, width: 800, height: 600)) { view in
      let read = try await reading(kept, in: page, view)
      XCTAssertEqual(read?.answers, [.init(had: false, has: true)])
    }

    for (what, same) in [
      ("other words", rule(RuleTrigger(has: PageCondition(text: ["Changes requested"]), pages: GitHubPullRequests.pages))),
      ("another part", rule(RuleTrigger(has: PageCondition(part: Self.spot, text: ["Closed"]), pages: GitHubPullRequests.pages))),
      ("issues", rule(RuleTrigger(has: PageCondition(text: ["Closed"]), pages: "/*/*/issues/#"))),
      ("another site", rule(words, site: "git.example")),
    ] { XCTAssertEqual(GitHubPullRequests.readingTheLabel(same), same, what) }
  }

  /// The parts that say the words and nothing else, by what stays when the words change.
  func testThePlacesThatSayAWord() async throws {
    let cases: [(String, String, [String])] = [
      ("its id, not the sentence around it", "<b id='order-state'>Shipped</b><p>Shipped yesterday</p>", ["#order-state"]),
      ("a test attribute over a class", "<i data-testid='state' class='tag'>Shipped</i>", ["[data-testid=\"state\"]"]),
      ("nothing that changes with the word or the page", "<div class='panel'><b id='row-12345' class='is-shipped x9Kq2'>Shipped</b> by post</div>", [".panel b"]),
      ("around it when that says no more", "<span class='badge'><svg></svg><em>Shipped</em></span>", [".badge"]),
      ("the one that finds only it", "<p class='line'>Shipped</p><p class='line'>Cart</p><b class='state'>Shipped</b>", [".state"]),
      ("not drawn", "<b id='state' hidden>Shipped</b>", []),
      ("a name that isn't plain", "<b id='a&quot;]{}'>Shipped</b>", []),
    ]
    try await DOMTestWebViewPool.shared.withView(frame: CGRect(x: 0, y: 0, width: 800, height: 600)) { view in
      for (what, html, want) in cases {
        try await view.load(html: "<body>\(html)</body>", baseURL: URL(string: "https://shop.example/")!, frame: CGRect(x: 0, y: 0, width: 800, height: 600), sources: []) { _ in }
        let places = PagePlaces(try await view.evalJS(PagePlaces.script(["Shipped"])))
        XCTAssertEqual(places.all.map(\.selector), want, what)
        XCTAssertTrue(places.all.allSatisfy { $0.text == "Shipped" }, what)
      }
    }
  }

  func testWhatAPageHas() async throws {
    let words = PageCondition(text: ["Order delivered"]), part = PageCondition(part: PageTweakTarget(role: "button", name: "Track order"))
    let both = PageCondition(part: PageTweakTarget(role: "region", name: "Status"), text: ["Delivered", "Picked up"])
    let cases: [(String, PageCondition, String, Bool)] = [
      ("words in any case and over lines", words, "<p style='text-transform:uppercase'>Your <b>order</b>\n delivered.</p>", true),
      ("part of a longer word", words, "<p>Reorder delivered</p>", false),
      ("words not drawn", words, "<p hidden>Order delivered</p><script>'order delivered'</script>", false),
      ("words in writing without spaces", PageCondition(text: ["已送达"]), "<p>您的订单已送达了</p>", true),
      ("a part by its name", part, "<button>Track order</button>", true),
      ("the start of its name", part, "<button>Track order 1042</button>", true),
      ("another name that starts so", part, "<button>Track orders</button>", false),
      ("a part not drawn", part, "<button style='display:none'>Track order</button>", false),
      ("words in the part named", both, "<section><h2>Status</h2>Picked up today</section>", true),
      ("one of many a selector finds", PageCondition(part: PageTweakTarget(selector: ".comment"), text: ["Merged"]), "<p class='comment'>Merged?</p><p class='comment'>Not yet</p>", false),
      ("a whole article a selector finds", PageCondition(part: PageTweakTarget(selector: "#content"), text: ["Merged"]),
       "<div id='content'>Merged \(String(repeating: "and more ", count: 50))</div>", false),
      ("the words somewhere else, in a comment", both, "<section><h2>Status</h2>On its way</section><p>Delivered? When?</p>", false),
    ]
    try await DOMTestWebViewPool.shared.withView(frame: CGRect(x: 0, y: 0, width: 800, height: 600)) { view in
      for (what, condition, html, has) in cases {
        let read = try await reading(RuleTrigger(has: condition), in: html, view)
        XCTAssertEqual(read?.answers, [.init(had: false, has: has)], what)
      }
    }
  }
}
