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
    func forget(urls: [URL]) async -> Int { forgotten += urls; return urls.count }
    func forget(since: Date) async -> Int { 0 }
    func exclude(siteOf url: URL) async { if let site = AgentSite.site(of: url) { preferences.settings.excludedSites.insert(site) } }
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
}
