import XCTest
@testable import DewCore

/// History (⌘Y) and Hindsight: pages found by their words under the ones found by title, and the row that offers
/// Hindsight when a search finds nothing.
@MainActor
final class LazySearchHindsightTests: XCTestCase {
  final class FakeHindsight: HindsightControlling {
    let preferences: HindsightPreferences
    var hits: [HindsightHit] = []
    var searches: [String] = []
    init(on: Bool) {
      preferences = HindsightPreferences(defaults: UserDefaults(suiteName: "hindsight-\(UUID().uuidString)")!)
      preferences.settings.isOn = on
    }
    func turnOn() { preferences.settings.isOn = true }
    func turnOff() async { preferences.settings.isOn = false }
    func deleteEverything() async {}
    func setKeepMonths(_ months: Int?) { preferences.settings.keepMonths = months }
    func wouldDelete(keepMonths: Int?) async -> Int { 0 }
    func setAlsoKeep(_ kind: HindsightCategory, _ keep: Bool) {}
    func usage() async -> (pages: Int, bytes: Int) { (hits.count, 0) }
    let status = HindsightStatus()
    func retryKey() {}
    func deleteLockedCopies() {}
    func search(_ text: String, limit: Int) async -> [HindsightHit] {
      searches.append(text)
      return hits
    }
    var forgotten: [URL] = []
    func forget(urls: [URL]) async -> HindsightForgot { forgotten += urls; return .forgot(urls.count) }
    func forget(since: Date) async -> HindsightForgot { .forgot(0) }
    func exclude(siteOf url: URL) async -> HindsightForgot {
      if let site = AgentSite.site(of: url) { preferences.settings.excludedSites.insert(site) }
      return .forgot(0)
    }
    func include(site: String) { preferences.settings.excludedSites.remove(site) }
    func pause(until: Date?) { preferences.settings.pausedUntil = until }
    func showKept(url: URL) async -> Bool { false }
    func exportMarkdown() {}
  }

  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    context.visits = [HistoryVisitEntry(url: URL(string: "https://bread.example/basics")!, title: "Bread basics", visitDate: Date())]
  }

  private func model() -> LazySearchModel {
    let request = LazySearchRequest(filter: .history)
    env.modals.present(.lazySearch(request))
    let model = LazySearchModel(env: env, request: request)
    model.keptDebounce = 0
    return model
  }

  private func hit(_ url: String, _ title: String, _ snippet: String) -> HindsightHit {
    HindsightHit(id: UUID().uuidString, url: URL(string: url)!, title: title, capturedAt: Date().addingTimeInterval(-86_400), snippet: snippet)
  }

  private func settle(_ model: LazySearchModel, until done: () -> Bool) async {
    for _ in 0..<100 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
  }

  func testPagesFoundByTheirWordsComeUnderTheTitleMatchesOnce() async {
    let hindsight = FakeHindsight(on: true)
    hindsight.hits = [hit("https://bread.example/basics", "Bread basics", "…the crumb opens…"),
                      hit("https://notes.example/hydration", "Hydration notes", "…75% hydration dough…")]
    context.hindsight = hindsight
    let model = model()
    model.searchText = "bread"
    await settle(model) { model.sections.contains { $0.title == LazySearchModel.keptSectionTitle } }
    let kept = model.sections.first { $0.title == LazySearchModel.keptSectionTitle }?.options ?? []
    XCTAssertEqual(kept.map(\.title), ["Hydration notes"], "the page History already shows by its title isn't repeated")
    XCTAssertEqual(kept.first?.subtitle, "…75% hydration dough…", "the passage under the title")
    XCTAssertEqual(kept.first?.action, .historyVisit(url: URL(string: "https://notes.example/hydration")!))
    XCTAssertEqual(hindsight.searches.last, "bread")
  }

  /// ⌘⌫ in History on a row Hindsight found, or on a page it also kept: the row leaves and stays gone (it slid out and
  /// came back, from what Hindsight found), and Undo brings both back.
  func testRemovedRowsDontComeBackFromWhatHindsightKept() async {
    let hindsight = FakeHindsight(on: true)
    hindsight.hits = [hit("https://bread.example/basics", "Bread basics", "…the crumb opens…"),
                      hit("https://notes.example/hydration", "Hydration notes", "…75% hydration dough…")]
    context.hindsight = hindsight
    let model = model()
    model.historyLeaveDelay = 0
    model.searchText = "bread"
    await settle(model) { model.sections.contains { $0.title == LazySearchModel.keptSectionTitle } }
    func urls() -> [String] { model.flatOptions.compactMap { $0.url?.absoluteString } }
    // A page History lists by its visit, that Hindsight kept too: once the visit leaves, it isn't listed again.
    model.highlightedIndex = try! XCTUnwrap(model.flatOptions.firstIndex { $0.title == "Bread basics" })
    XCTAssertTrue(model.removeHighlightedHistory())
    XCTAssertEqual(urls(), ["https://notes.example/hydration"], "not back under In page text")
    // A row only Hindsight found.
    model.highlightedIndex = 0
    XCTAssertTrue(model.removeHighlightedHistory())
    XCTAssertEqual(urls(), [], "it left and stays gone")
    context.undoRemoveHistory()
    XCTAssertEqual(urls(), ["https://notes.example/hydration"], "Undo brings it back")
  }

  func testHindsightRowsAreMarked() async {
    let hindsight = FakeHindsight(on: true)
    hindsight.hits = [hit("https://www.notes.example/hydration", "Hydration notes", "…75% hydration dough…")]
    context.hindsight = hindsight
    let history = model()
    history.searchText = "hydration"
    await settle(history) { history.sections.contains { $0.title == LazySearchModel.keptSectionTitle } }
    let bar = barModel()
    bar.searchText = "hydration"
    await settle(bar) { bar.sections.contains { $0.title == LazySearchModel.readSectionTitle } }
    let rows = (history.flatOptions + bar.flatOptions).filter { $0.url?.host == "www.notes.example" }
    XCTAssertEqual(rows.count, 2, "History's In page text row and the bar's From pages you read row")
    XCTAssertTrue(rows.allSatisfy(\.fromHindsight), "marked where they're built: dew ui state leaves them out")
    XCTAssertFalse((history.flatOptions + bar.flatOptions).contains { $0.fromHindsight && $0.url?.host != "www.notes.example" },
                   "only Hindsight's rows")
    let command = LazySearchOption(id: "c", action: .setUpHindsight, title: "Do", subtitle: "– Does it", icon: .symbol("star"), style: .command)
    XCTAssertEqual(command.stateSubtitle, "Does it", "other rows as before, without the command row's dash")
  }

  // MARK: The default mode: "From pages you read"

  private func barModel(_ request: LazySearchRequest = LazySearchRequest()) -> LazySearchModel {
    env.modals.present(.lazySearch(request))
    let model = LazySearchModel(env: env, request: request)
    model.keptDebounce = 0
    return model
  }

  func testTheBarListsPagesYouReadUnderTopHits() async {
    let hindsight = FakeHindsight(on: true)
    hindsight.hits = [hit("https://github.com", "GitHub", "…pull requests…"),
                      hit("https://notes.example/hydration", "Hydration notes", "…75% hydration dough…"),
                      hit("https://bread.example/flour", "Flour types", "…stronger flour takes up more water…"),
                      hit("https://bread.example/salt", "Salt", "…2% salt…"),
                      hit("https://bread.example/rye", "Rye", "…rye takes water…")]
    context.hindsight = hindsight
    let model = barModel()
    model.searchText = "github"
    await settle(model) { model.sections.contains { $0.title == LazySearchModel.readSectionTitle } }
    let titles = model.sections.map(\.title)
    let read = model.sections.first { $0.title == LazySearchModel.readSectionTitle }?.options ?? []
    XCTAssertEqual(read.count, 3, "three at most")
    XCTAssertEqual(read.first?.title, "Hydration notes")
    XCTAssertEqual(read.first?.style, .passage)
    XCTAssertEqual(read.first?.passage, "…75% hydration dough…")
    XCTAssertEqual(read.first?.subtitle, "notes.example", "the site")
    XCTAssertEqual(read.first?.action, .historyVisit(url: URL(string: "https://notes.example/hydration")!))
    // (The calm list: the open GitHub page leads or is under Pages; what you read comes after the pages.)
    let open = model.sections.firstIndex { $0.options.contains { $0.url?.host() == "github.com" } }
    XCTAssertNotNil(open, "GitHub is open: \(titles)")
    if let open, let section = titles.firstIndex(of: LazySearchModel.readSectionTitle) {
      XCTAssertGreaterThan(section, open, "under the pages")
      let shown = Set(model.sections[..<section].flatMap(\.options).compactMap(\.url))
      XCTAssertTrue(read.allSatisfy { !shown.contains($0.url!) }, "a page listed above isn't repeated")
    }
    XCTAssertEqual(hindsight.searches.last, "github")
  }

  /// ⌘⌫ on a "From pages you read" row: the row leaves (Hindsight still had its words, so it stayed and ⌘⌫ seemed to do
  /// nothing), and Undo brings it back.
  func testCommandDeleteRemovesAPageYouReadFromTheBar() async {
    let hindsight = FakeHindsight(on: true)
    hindsight.hits = [hit("https://notes.example/hydration", "Hydration notes", "…hydration…")]
    context.hindsight = hindsight
    context.visits.append(HistoryVisitEntry(url: URL(string: "https://notes.example/hydration")!, title: "Hydration notes", visitDate: Date()))
    let model = barModel()
    model.searchText = "github"
    await settle(model) { model.sections.contains { $0.title == LazySearchModel.readSectionTitle } }
    let index = try! XCTUnwrap(model.flatOptions.firstIndex { $0.style == .passage })
    model.highlightedIndex = index
    XCTAssertTrue(model.removeHighlightedHistory())
    XCTAssertFalse(model.flatOptions.contains { $0.url?.absoluteString == "https://notes.example/hydration" }, "it left the list")
    context.undoRemoveHistory()
    XCTAssertTrue(model.flatOptions.contains { $0.style == .passage && $0.url?.absoluteString == "https://notes.example/hydration" },
                  "Undo brings it back")
  }

  func testRowsArrivingAboveTheHighlightDontMoveIt() async {
    let hindsight = FakeHindsight(on: true)
    hindsight.hits = [hit("https://notes.example/hydration", "Hydration notes", "…hydration…"),
                      hit("https://bread.example/flour", "Flour types", "…flour…")]
    context.hindsight = hindsight
    let model = barModel()
    model.searchText = "github"
    // The person moves down to the last row before what Hindsight kept arrives above it.
    model.highlightedIndex = model.flatOptions.count - 1
    let chosen = model.selectedOption?.id
    await settle(model) { model.sections.contains { $0.title == LazySearchModel.readSectionTitle } }
    XCTAssertTrue(model.sections.contains { $0.title == LazySearchModel.readSectionTitle }, "they arrived")
    XCTAssertEqual(model.selectedOption?.id, chosen, "the highlight stays on its row, so ⏎ opens what the person chose")
    // A keystroke still starts again at the top.
    model.searchText = "github "
    XCTAssertEqual(model.highlightedIndex, 0)
  }

  func testTheBarAsksForPagesYouReadOnlyWhereItShould() async {
    let hindsight = FakeHindsight(on: true)
    hindsight.hits = [hit("https://notes.example/hydration", "Hydration notes", "…hydration…")]
    context.hindsight = hindsight
    var model = barModel()
    model.searchText = "h"
    await settle(model) { false }
    XCTAssertTrue(hindsight.searches.isEmpty, "one character: not yet")
    model = barModel(LazySearchRequest(opensInMiniWindow: true))
    model.searchText = "hydration"
    await settle(model) { false }
    XCTAssertTrue(hindsight.searches.isEmpty, "⌥⌘N's bar")
    model = barModel(LazySearchRequest(filter: .command))
    model.searchText = "hydration"
    await settle(model) { false }
    XCTAssertTrue(hindsight.searches.isEmpty, "Commands")
    hindsight.preferences.settings.isOn = false
    model = barModel()
    model.searchText = "hydration"
    await settle(model) { false }
    XCTAssertTrue(hindsight.searches.isEmpty, "Hindsight off")
    XCTAssertFalse(model.sections.contains { $0.title == LazySearchModel.readSectionTitle })

    // An address: the page's own as the bar opens on it, one typed, a site's name with its domain, a host and port, in
    // History too. Its pieces (https, com, the site) found image and link addresses in other pages' text.
    hindsight.preferences.settings.isOn = true
    var addresses: [LazySearchModel] = [barModel(LazySearchRequest(text: "https://shop.example/item/4217?ref=home", modifiers: .here))]
    for (typed, filter) in [("https://shop.example/item/4217", nil), ("shop.example.com", nil), ("localhost:3000/notes", nil),
                            ("shop.example.com/item/4217", LazySearchFilter.history)] {
      model = filter == .history ? self.model() : barModel()
      model.searchText = typed
      addresses.append(model)
    }
    for model in addresses { XCTAssertNil(model.keptSearchLimit, "\(model.searchText): no page-text search for an address") }
    // Words still search, one word too, and words with a colon after the first (`URL(string:)` reads a scheme in them).
    for words in ["Dune: Part Two", "error: cannot find module", "Re: lantern order"] {
      model = barModel()
      model.searchText = words
      XCTAssertEqual(model.keptSearchLimit, LazySearchModel.readLimit, "\(words): words, searched")
    }
    model = barModel()
    model.searchText = "lanterns"
    await settle(model) { hindsight.searches.contains("lanterns") }
    XCTAssertFalse(hindsight.searches.contains { $0.contains("shop.example") || $0.contains("localhost") }, "no address was searched")
  }

  func testPrivateBrowsingListsPagesYouReadReadOnly() async {
    let hindsight = FakeHindsight(on: true)
    hindsight.hits = [hit("https://notes.example/hydration", "Hydration notes", "…hydration…")]
    context.hindsight = hindsight
    context.workspaces[0].isPrivate = true
    defer { context.workspaces[0].isPrivate = false }
    let model = barModel()
    model.searchText = "hydration"
    await settle(model) { model.sections.contains { $0.title == LazySearchModel.readSectionTitle } }
    let row = model.sections.first { $0.title == LazySearchModel.readSectionTitle }?.options.first
    XCTAssertEqual(row?.icon, .symbol(DewMark.fallbackSymbol), "no icon request for a private bar")
    model.perform(row!)
    XCTAssertEqual(context.log.last { $0.hasPrefix("createTab") }, "createTab(https://notes.example/hydration,side:false,last:false)",
                   "opens a new page here, in the incognito workspace")
  }

  func testNothingIsSearchedWhileItsOffAndAnEmptySearchOffersIt() async {
    let hindsight = FakeHindsight(on: false)
    context.hindsight = hindsight
    let model = model()
    model.searchText = "quillfeather"
    await settle(model) { false }
    XCTAssertTrue(hindsight.searches.isEmpty, "off: nothing is searched")
    XCTAssertEqual(model.flatOptions.map(\.action), [.setUpHindsight])
    XCTAssertEqual(model.flatOptions.first?.title, "Search page text")
    XCTAssertEqual(model.verb(for: model.flatOptions.first), "Set up")
    model.searchText = "bread"
    XCTAssertFalse(model.flatOptions.contains { $0.action == .setUpHindsight }, "only when the search finds nothing")
  }

  func testWithoutHindsightThereIsNoOffer() {
    let model = model()
    model.searchText = "quillfeather"
    XCTAssertTrue(model.flatOptions.isEmpty)
  }

  /// A keyword whose mode has no row of its own (a second site of one name) with a page you read highlighted: Tab's
  /// key shows on a row that draws it, not on the passage row, and Tab opens that site's search.
  func testAKeywordsTabKeyNeverLandsOnAPassageRow() async {
    context.history.append(HistoryEntry(url: URL(string: "https://forum.example.com/search?query=a")!, lastVisitTitle: "Search | Founders Forum",
                                        visitScore: 300))
    // (Two of its pages say its name, so it's "Founders Forum" and the second site of that name gets its address's keyword.)
    context.history.append(HistoryEntry(url: URL(string: "https://forum.example.com/posts/1")!, lastVisitTitle: "Demo Day | Founders Forum", visitScore: 300))
    context.history.append(HistoryEntry(url: URL(string: "https://investors.example.com/search?q=a")!, lastVisitTitle: "Search | Founders Forum",
                                        visitScore: 50))
    context.history.append(HistoryEntry(url: URL(string: "https://investors.example.com/x")!, lastVisitTitle: "X | Founders Forum", visitScore: 50))
    let hindsight = FakeHindsight(on: true)
    hindsight.hits = [hit("https://notes.example/investors", "Investor notes", "…investors ycombinator…")]
    context.hindsight = hindsight
    let model = barModel()
    model.searchText = "investorsexample"
    await settle(model) { model.flatOptions.contains { $0.style == .passage } }
    model.highlightedIndex = try! XCTUnwrap(model.flatOptions.firstIndex { $0.style == .passage })
    let target = try! XCTUnwrap(model.tabTarget)
    XCTAssertNotEqual(model.flatOptions[target.index].style, .passage, "the key goes on a row that draws it")
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.siteSearch?.keyword, "investorsexample")
  }
}
