import XCTest
@testable import DewCore

/// The suggestion makers: the website name in the top bar, an "always open in" rule, and a site's zoom for the other
/// Macs, each from what the log saw.
@MainActor
final class SuggestionMakersTests: XCTestCase {
  private let day: TimeInterval = 86_400
  private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

  func testTheWebsiteNameInTheTopBar() {
    var log = SuggestionLog()
    var shows = false
    var taken = 0
    let maker = AddressSuggestions(showsAddress: { shows }) { taken += 1 }
    log.record(.addressChecked, at: start)
    log.record(.addressChecked, at: start)
    log.record(.addressChecked, at: start.addingTimeInterval(day))
    XCTAssertTrue(maker.suggestions(from: log, at: start.addingTimeInterval(day)).isEmpty, "two days")
    log.record(.addressChecked, at: start.addingTimeInterval(3 * day))
    let s = maker.suggestions(from: log, at: start.addingTimeInterval(3 * day))
    XCTAssertEqual(s.map(\.title), ["Show the website name in the top bar?"])
    XCTAssertEqual(s.first?.detail, "Checked an address on 3 days this week")
    XCTAssertEqual(s.first?.place, .commandBar)
    s.first?.perform()
    XCTAssertEqual(taken, 1)
    XCTAssertTrue(maker.suggestions(from: log, at: start.addingTimeInterval(9 * day)).isEmpty, "a week on, only one day left")
    shows = true
    XCTAssertTrue(maker.suggestions(from: log, at: start.addingTimeInterval(3 * day)).isEmpty, "it shows it already")
  }

  func testAnAlwaysOpenInRule() {
    let library = Fixture.library()
    let work = Fixture.workspace("Work", in: library)
    let secret = Fixture.workspace("Secret", in: library)
    secret.isPrivate = true
    var made: [(String, UUID)] = []
    let maker = LinkRuleSuggestions(library: library) { made.append(($0, $1)) }
    var log = SuggestionLog()
    for _ in 0..<2 { log.record(.linkMoved(host: "linear.app", to: work.id), at: start) }
    XCTAssertTrue(maker.suggestions(from: log, at: start).isEmpty, "twice")
    log.record(.linkMoved(host: "linear.app", to: work.id), at: start)
    for _ in 0..<3 { log.record(.linkMoved(host: "notion.so", to: secret.id), at: start) }
    let s = maker.suggestions(from: log, at: start)
    XCTAssertEqual(s.map(\.title), ["Open linear.app links in Work?"], "not to an incognito workspace")
    XCTAssertEqual(s.first?.actionTitle, "Always open in Work")
    XCTAssertEqual(s.first?.place, .site("linear.app"))
    s.first?.perform()
    XCTAssertEqual(made.map(\.0), ["linear.app"])
    XCTAssertEqual(made.map(\.1), [work.id])
    library.saveLinkRule(LinkRule(text: "linear.app", workspaceID: work.id))
    XCTAssertTrue(maker.suggestions(from: log, at: start).isEmpty, "a rule for the site already")
  }

  func testASitesZoomForTheOtherMacs() {
    var other = false, page: Int? = 125, synced = 100
    var keys: [CommandID: String] = [.zoomIn: "⌘=", .zoomOut: "⌘-"]
    let maker = ZoomSuggestions(pageZoom: { _ in page }, siteZoom: { _ in synced }, hasAnotherMac: { other }, keys: { keys[$0] }) { _, _ in }
    var log = SuggestionLog()
    log.record(.zoomed(host: "docs.example.com"), at: start)
    log.record(.zoomed(host: "docs.example.com"), at: start.addingTimeInterval(day))
    let later = start.addingTimeInterval(day)
    XCTAssertTrue(maker.suggestions(from: log, at: later).isEmpty, "no other Mac")
    other = true
    let s = maker.suggestions(from: log, at: later)
    XCTAssertEqual(s.map(\.title), ["Keep 125% for docs.example.com on other Macs?"])
    XCTAssertEqual(s.first?.detail, "⌘= and ⌘- only zoom it here", "the person's zoom keys")
    keys = [.zoomOut: "⌘-"]
    XCTAssertEqual(maker.suggestions(from: log, at: later).first?.detail, "⌘- only zooms it here", "only Zoom out bound")
    keys = [:]
    XCTAssertEqual(maker.suggestions(from: log, at: later).first?.detail, "Zooming only changes it here", "no keys named when unbound")
    synced = 125
    XCTAssertTrue(maker.suggestions(from: log, at: later).isEmpty, "its synced zoom is set")
    synced = 100
    page = 100
    XCTAssertTrue(maker.suggestions(from: log, at: later).isEmpty, "back at 100%")
    page = 125
    XCTAssertTrue(maker.suggestions(from: log, at: start).isEmpty, "one day")
  }

  /// By exact host, as site settings match: zooming docs.google.com is about docs.google.com, never google.com; it shows
  /// while google.com's site is in front.
  func testTheZoomIsAboutTheHostNotItsSite() {
    var asked: [String] = [], kept: [(String, Int)] = []
    let maker = ZoomSuggestions(pageZoom: { asked.append($0); return $0 == "docs.google.com" ? 125 : nil },
                                siteZoom: { asked.append($0); return 100 }, hasAnotherMac: { true }) { kept.append(($0, $1)) }
    var log = SuggestionLog()
    log.record(.zoomed(host: "docs.google.com"), at: start)
    log.record(.zoomed(host: "docs.google.com"), at: start.addingTimeInterval(day))
    let s = maker.suggestions(from: log, at: start.addingTimeInterval(day))
    XCTAssertEqual(s.map(\.title), ["Keep 125% for docs.google.com on other Macs?"])
    XCTAssertEqual(s.first?.place, .site("google.com"))
    XCTAssertEqual(Set(asked), ["docs.google.com"], "never google.com's settings")
    s.first?.perform()
    XCTAssertEqual(kept.map(\.0), ["docs.google.com"])
  }

  /// Every recorder keys its signal from the page's address through one helper: a subdomain stays itself.
  func testSignalsAreKeyedByTheExactHost() {
    let docs = URL(string: "https://Docs.Google.com:443/document/d/1")
    XCTAssertEqual(SuggestionSignal.zoomed(url: docs), .zoomed(host: "docs.google.com"))
    XCTAssertNotEqual(SuggestionSignal.zoomed(url: docs), .zoomed(host: "google.com"))
    let id = UUID()
    XCTAssertEqual(SuggestionSignal.linkMoved(url: docs, to: id), .linkMoved(host: "docs.google.com", to: id))
    XCTAssertNil(SuggestionSignal.zoomed(url: URL(string: "about:blank")))
  }

  /// c2's signals and ids name their site as c1's forgetting reads them: a site whose last pages left history takes its
  /// zooms, its link moves and its suggestions' ids; a subdomain's leave its parent's.
  func testASitesSignalsGoWhenItsLastPagesLeaveHistory() {
    let s = Suggestions(file: nil)
    s.now = { [start] in start }
    let ws = UUID()
    for url in ["https://docs.google.com/d", "https://google.com/x"] {
      s.record(.zoomed(url: URL(string: url))!)
      s.record(.linkMoved(url: URL(string: url), to: ws)!)
    }
    s.forget(sites: ["docs.google.com"])
    XCTAssertEqual(s.memory.log.signals(of: "zoomed"), [.zoomed(host: "google.com")])
    XCTAssertEqual(s.memory.log.signals(of: "link-moved"), [.linkMoved(host: "google.com", to: ws)])
    XCTAssertEqual(Suggestions.site(ofID: "\(LinkRuleSuggestions.kind)|docs.google.com|\(ws.uuidString)"), "docs.google.com")
    XCTAssertEqual(Suggestions.site(ofID: "\(ZoomSuggestions.kind)|docs.google.com|125"), "docs.google.com")
    XCTAssertNil(Suggestions.site(ofID: AddressSuggestions.kind), "Dew's own names no site")
  }

  /// With a default zoom other than 100%, a host without its own zoom reads the default: compared with that.
  func testTheZoomComparesWithTheDefault() {
    var synced = 110
    let maker = ZoomSuggestions(pageZoom: { _ in 125 }, siteZoom: { _ in synced }, defaultZoom: { 110 }, hasAnotherMac: { true }) { _, _ in }
    var log = SuggestionLog()
    log.record(.zoomed(host: "docs.example.com"), at: start)
    log.record(.zoomed(host: "docs.example.com"), at: start.addingTimeInterval(day))
    XCTAssertEqual(maker.suggestions(from: log, at: start.addingTimeInterval(day)).count, 1, "at the default: offered")
    synced = 125
    XCTAssertTrue(maker.suggestions(from: log, at: start.addingTimeInterval(day)).isEmpty, "its own zoom already")
    let atDefault = ZoomSuggestions(pageZoom: { _ in 110 }, siteZoom: { _ in 110 }, defaultZoom: { 110 }, hasAnotherMac: { true }) { _, _ in }
    XCTAssertTrue(atDefault.suggestions(from: log, at: start.addingTimeInterval(day)).isEmpty, "the page at the default: nothing to keep")
  }

  func testAnotherMacAgesOut() {
    var now = start
    let s = Suggestions(file: nil)
    s.now = { now }
    XCTAssertFalse(s.hasAnotherMac)
    s.noteAnotherMac()
    XCTAssertTrue(s.hasAnotherMac)
    now = start.addingTimeInterval(29 * day)
    XCTAssertTrue(s.hasAnotherMac)
    now = start.addingTimeInterval(31 * day)
    XCTAssertFalse(s.hasAnotherMac, "a Mac not seen for a month no longer counts")
  }

  func testTheZoomIsOfferedLast() {
    let library = Fixture.library()
    let work = Fixture.workspace("Work", in: library)
    let s = Suggestions(file: nil)
    s.now = { [start, day] in start.addingTimeInterval(day) }
    s.add(AddressSuggestions(showsAddress: { false }) {})
    s.add(LinkRuleSuggestions(library: library) { _, _ in })
    s.add(ZoomSuggestions(pageZoom: { _ in 125 }, siteZoom: { _ in 100 }, hasAnotherMac: { true }) { _, _ in })
    for d in [0.0, 1] { s.now = { [start, day] in start.addingTimeInterval(d * day) }; s.record(.zoomed(host: "linear.app")) }
    for _ in 0..<3 { s.record(.linkMoved(host: "linear.app", to: work.id)) }
    XCTAssertEqual(s.offer(at: .site("linear.app"))?.kind, LinkRuleSuggestions.kind, "the link rule before the zoom")
  }
}
