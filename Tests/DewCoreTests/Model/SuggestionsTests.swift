import XCTest
@testable import DewCore

/// Suggestions: what Dew saw on this Mac, by day; one suggestion a day, in its place; Not now and Never; the switch;
/// kept in the account's folder, and the log cleared with history.
@MainActor
final class SuggestionsTests: XCTestCase {
  /// A maker that offers what it's given, taken or not.
  final class Maker: SuggestionMaker {
    var offers: [Suggestion] = []
    var taken: [String] = []
    var kinds: [String] { Array(Set(offers.map(\.kind))) }
    func suggestions(from log: SuggestionLog, at date: Date) -> [Suggestion] { offers }
    func offer(_ id: String, kind: String = "k", place: Suggestion.Place = .commandBar) {
      offers.append(Suggestion(id: id, kind: kind, title: "Do \(id)?", actionTitle: "Do it", place: place) { [weak self] in self?.taken.append(id) })
    }
  }

  private var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)

  private func center(file: URL? = nil) -> (Suggestions, Maker) {
    let s = Suggestions(file: file)
    s.now = { [unowned self] in clock }
    let m = Maker()
    s.add(m)
    return (s, m)
  }

  func testTheLogCountsDaysAndForgetsAfterThirty() {
    var log = SuggestionLog()
    let signal = SuggestionSignal("notification-dismissed", "example.com")
    log.record(signal, at: clock)
    log.record(signal, at: clock)
    log.record(signal, at: clock.addingTimeInterval(86_400))
    log.record(SuggestionSignal("notification-dismissed", "other.com"), at: clock)
    let later = clock.addingTimeInterval(86_400)
    XCTAssertEqual(log.days(signal, at: later), 2)
    XCTAssertEqual(log.times(signal, at: later), 3)
    XCTAssertEqual(log.days(signal, within: 1, at: later), 1, "today only")
    XCTAssertEqual(log.signals(of: "notification-dismissed").map(\.subject), ["example.com", "other.com"])
    // A month on, the old days go as new ones come.
    log.record(SuggestionSignal("address-checked"), at: clock.addingTimeInterval(40 * 86_400))
    XCTAssertEqual(log.days(signal, at: clock.addingTimeInterval(40 * 86_400)), 0)
    XCTAssertTrue(log.signals(of: "notification-dismissed").isEmpty, "gone with its days")
  }

  func testOneADayInItsPlace() {
    let (s, m) = center()
    m.offer("site", place: .site("example.com"))
    m.offer("bar")
    // The command bar: Dew's own only. A site's: its site menu.
    XCTAssertEqual(s.offer(at: .commandBar)?.id, "bar")
    XCTAssertEqual(s.offer(at: .site("example.com"))?.id, "site")
    XCTAssertNil(s.offer(at: .site("other.com")))
    // Shown: the day's one. Another waits for tomorrow; the same one shows again today.
    s.shown(try! XCTUnwrap(s.offer(at: .site("example.com"))))
    XCTAssertNil(s.offer(at: .commandBar))
    XCTAssertEqual(s.offer(at: .site("example.com"))?.id, "site")
    clock = clock.addingTimeInterval(86_400)
    XCTAssertEqual(s.offer(at: .commandBar)?.id, "bar")
  }

  func testASitesSuggestionIsAOneTimeToastAndItsSiteMenu() throws {
    let (s, m) = center()
    m.offer("site", place: .site("example.com"))
    // A one-time toast and the site menu. Never the command bar's row.
    XCTAssertNil(s.offer(at: .commandBar), "not the bar's row")
    XCTAssertNil(s.toast(for: "other.com"), "only for its site")
    let toast = try XCTUnwrap(s.toast(for: "example.com"))
    s.toasted(toast)
    XCTAssertNil(s.toast(for: "example.com"), "once")
    XCTAssertEqual(s.offer(at: .site("example.com"))?.id, "site", "then in its site menu")
    XCTAssertEqual(s.memory.shownID, "site", "the day's one")
  }

  func testTheSiteMenuFirstMeansNoToast() throws {
    let (s, m) = center()
    m.offer("site", place: .site("example.com"))
    // The site menu opened before the toast's calm moment: seen, so no toast after.
    s.shownInSiteMenu(try XCTUnwrap(s.offer(at: .site("example.com"))))
    XCTAssertNil(s.toast(for: "example.com"), "seen in the menu: no toast")
    XCTAssertEqual(s.memory.shownID, "site", "the day's one")
    XCTAssertEqual(s.offer(at: .site("example.com"))?.id, "site", "still in its site menu")
  }

  func testNotNowNeverAndTaking() throws {
    let (s, m) = center()
    m.offer("a", kind: "address")
    m.offer("b", kind: "address")
    m.offer("c", kind: "zoom")
    s.dismiss(try XCTUnwrap(s.offer(at: .commandBar)))
    XCTAssertEqual(s.offer(at: .commandBar)?.id, "b", "Not now: that one doesn't come back")
    s.never(try XCTUnwrap(s.offer(at: .commandBar)))
    XCTAssertEqual(s.offer(at: .commandBar)?.id, "c", "Never: none of its kind")
    s.take(id: "c")
    XCTAssertEqual(m.taken, ["c"])
    XCTAssertNil(s.offer(at: .commandBar), "taken: done")
  }

  func testTheSwitchAndAgents() {
    let (s, m) = center()
    m.offer("a")
    var on = true, acting = false
    s.isOn = { on }
    s.agentActing = { acting }
    XCTAssertNotNil(s.offer(at: .commandBar))
    on = false
    XCTAssertNil(s.offer(at: .commandBar), "off: none")
    on = true
    acting = true
    XCTAssertNil(s.offer(at: .commandBar), "none while an agent is at work")
  }

  func testKeptOnThisMacAndClearedWithHistory() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("suggestions-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    var (s, m) = center(file: file)
    m.offer("a")
    s.record(SuggestionSignal("address-checked"))
    s.dismiss(try XCTUnwrap(s.offer(at: .commandBar)))
    (s, m) = center(file: file)
    m.offer("a")
    XCTAssertNil(s.offer(at: .commandBar), "still dismissed after a relaunch")
    XCTAssertEqual(s.memory.log.days(SuggestionSignal("address-checked"), at: clock), 1)
    m.offer("site-zoom|example.com|125", kind: "site-zoom", place: .site("example.com"))
    clock = clock.addingTimeInterval(86_400)
    let site = try XCTUnwrap(s.offer(at: .site("example.com")))
    s.shown(site)
    s.never(site)
    s.clearLog()
    XCTAssertEqual(s.memory.log, SuggestionLog())
    XCTAssertEqual(s.memory.done, ["a"], "Dew's own dismissed stays; the one naming a site goes")
    XCTAssertEqual(s.memory.neverKinds, ["site-zoom"], "Never stays")
    XCTAssertEqual(s.memory.shownID, "cleared", "the day's one holds, without naming the site")
    XCTAssertNil(s.offer(at: .commandBar), "still one a day")
  }

  func testTheCommandBarsQuietRow() throws {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let (s, m) = center()
    m.offer("addr")
    env.suggestions = s
    env.modals.present(.lazySearch(LazySearchRequest()))
    let model = LazySearchModel(env: env, request: LazySearchRequest(), suggestionsClient: NoSuggestionsClient())
    // Under the first row, never first: the highlight starts on the page you were last on, so ⏎ takes you back as before.
    let first = try XCTUnwrap(model.flatOptions.first)
    XCTAssertNotEqual(first.action, .suggestion(id: "addr"))
    XCTAssertEqual(model.highlightedIndex, 0)
    let row = try XCTUnwrap(model.flatOptions[safe: 1])
    XCTAssertEqual(row.action, .suggestion(id: "addr"))
    XCTAssertEqual(row.title, "Do addr?")
    XCTAssertEqual(row.verb, "Do it")
    XCTAssertEqual(row.secondaryAction, .neverSuggest)
    XCTAssertEqual(row.rightText, "Suggestion")
    XCTAssertEqual(s.memory.shownID, "addr", "on screen: the day's one")
    // ⏎ on it takes it, and the bar closes.
    model.choose(at: 1)
    XCTAssertEqual(m.taken, ["addr"])
    // Typing: no row.
    m.offer("next")
    clock = clock.addingTimeInterval(86_400)
    let typing = LazySearchModel(env: env, request: LazySearchRequest(), suggestionsClient: NoSuggestionsClient())
    typing.searchText = "lin"
    XCTAssertFalse(typing.flatOptions.contains { if case .suggestion = $0.action { true } else { false } })
  }
}
