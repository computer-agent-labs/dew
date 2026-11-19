import XCTest
@testable import DewCore

/// Pausing, sites it skips, Export as Markdown and Hindsight's commands.
@MainActor
final class HindsightControlsTests: XCTestCase {
  private let page = URL(string: "https://docs.example.com/guide")!

  func testPausedAndSkippedSitesKeepNothing() {
    let now = Date()
    var settings = HindsightSettings(isOn: true)
    XCTAssertNil(HindsightRules.skip(url: page, settings: settings, isPrivate: false, agent: false, now: now))
    settings.pausedUntil = now.addingTimeInterval(3600)
    XCTAssertEqual(HindsightRules.skip(url: page, settings: settings, isPrivate: false, agent: false, now: now), .paused)
    XCTAssertNil(HindsightRules.skip(url: page, settings: settings, isPrivate: false, agent: false, now: now.addingTimeInterval(3601)),
                 "a pause ends by itself")
    settings.pausedUntil = .distantFuture
    XCTAssertTrue(settings.isPaused(now: now.addingTimeInterval(1e8)), "until resumed")
    settings.pausedUntil = nil
    settings.excludedSites = ["example.com"]
    XCTAssertEqual(HindsightRules.skip(url: page, settings: settings, isPrivate: false, agent: false, now: now), .excludedSite,
                   "a site is its registrable domain: subdomains too")
    XCTAssertNil(HindsightRules.skip(url: URL(string: "https://other.org")!, settings: settings, isPrivate: false, agent: false, now: now))
  }

  func testExportInBatchesKeepsNamesUnique() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hindsight-batches-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    var writer = HindsightExport.Writer(folder: folder)
    try writer.write([HindsightPage(url: page, title: "Same", text: "One.", capturedAt: date)])
    try writer.write([HindsightPage(url: page, title: "Same", text: "Two.", capturedAt: date)])
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
    // A long title in a script of several bytes a character (Thai: 9 here) is cut to a name the disk takes, twice over.
    let thai = String(repeating: "ที่", count: 80)
    XCTAssertEqual(try writer.write([HindsightPage(url: page, title: thai, text: "Three.", capturedAt: date),
                                     HindsightPage(url: page, title: thai, text: "Four.", capturedAt: date)]), 2)
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    XCTAssertEqual(names.count, 4)
    XCTAssertTrue(names.allSatisfy { $0.utf8.count <= 255 }, "\(names.map(\.utf8.count))")
  }

  func testTheNewSettingsRoundTrip() throws {
    let settings = HindsightSettings(isOn: true, excludedSites: ["a.com", "b.org"], pausedUntil: Date(timeIntervalSince1970: 100))
    let read = try JSONDecoder().decode(HindsightSettings.self, from: JSONEncoder().encode(settings))
    XCTAssertEqual(read, settings)
    let old = try JSONDecoder().decode(HindsightSettings.self, from: Data(#"{"isOn":true}"#.utf8))
    XCTAssertTrue(old.excludedSites.isEmpty, "what an earlier build saved still reads")
    XCTAssertNil(old.pausedUntil)
  }

  func testExportWritesAFilePerPageWithItsAddress() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hindsight-export-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 5, hour: 12))!
    let pages = [HindsightPage(url: page, title: "Guide: setup / install?", text: "Step one.", capturedAt: date),
                 HindsightPage(url: URL(string: "https://docs.example.com/other")!, title: "Guide: setup / install?", text: "Two.", capturedAt: date)]
    XCTAssertEqual(HindsightExport.fileName(for: pages[0], calendar: calendar), "2026-11-05 Guide setup install.md")
    XCTAssertEqual(try HindsightExport.write(pages, to: folder), 2)
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    XCTAssertEqual(names, ["2026-11-05 Guide setup install 2.md", "2026-11-05 Guide setup install.md"])
    let text = try String(contentsOf: folder.appendingPathComponent("2026-11-05 Guide setup install.md"), encoding: .utf8)
    XCTAssertTrue(text.contains("url: https://docs.example.com/guide"))
    XCTAssertTrue(text.contains("Step one."))
  }

  func testLatestPagesIsTheNewestVersionOfEach() async throws {
    let store = try HindsightStore(database: try HindsightDatabase.inMemory())
    let day: TimeInterval = 86_400
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let text = String(repeating: "Some words about the guide. ", count: 20)
    try await store.keep(HindsightPage(url: page, title: "Old", text: text, capturedAt: start))
    try await store.keep(HindsightPage(url: page, title: "New", text: text + " More.", capturedAt: start.addingTimeInterval(day)))
    try await store.keep(HindsightPage(url: URL(string: "https://b.example")!, title: "B", text: text, capturedAt: start.addingTimeInterval(2 * day)))
    let latest = try await store.latestPages()
    XCTAssertEqual(latest.map(\.title), ["B", "New"])
  }

  func testAgentsCantRunAnyOfThem() {
    let ids = CommandRegistry.standard.ids.filter { $0.rawValue.lowercased().hasPrefix("hindsight") }
    XCTAssertEqual(ids.count, 9)
    let all: [CommandID] = [.hindsightShowKept, .hindsightForgetPage, .hindsightExcludeSite, .hindsightPauseHour, .hindsightPauseTomorrow,
                            .hindsightResume, .hindsightForgetHour, .hindsightForgetToday, .hindsightExport]
    for id in Set(all + ids) { XCTAssertTrue(DewAgentPolicy.isPersonOnly(id), "\(id): `dew run` and `press` through dew mcp refuse it") }
    XCTAssertFalse(DewAgentPolicy.isPersonOnly(.toggleFocus), "only Hindsight's")
  }

  func testTheCommandsShowOnlyWhileItsOn() {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let registry = CommandRegistry.standard
    func shown(_ id: CommandID) -> Bool { registry[id]?.row?(env) != nil }
    XCTAssertFalse(shown(.hindsightForgetPage), "no Hindsight: no commands")
    let hindsight = LazySearchHindsightTests.FakeHindsight(on: false)
    context.hindsight = hindsight
    XCTAssertFalse(shown(.hindsightExport), "off: no commands")
    hindsight.preferences.settings.isOn = true
    for id in [CommandID.hindsightShowKept, .hindsightForgetPage, .hindsightExcludeSite, .hindsightPauseHour, .hindsightPauseTomorrow,
               .hindsightForgetHour, .hindsightForgetToday, .hindsightExport] {
      XCTAssertTrue(shown(id), "\(id)")
    }
    XCTAssertFalse(shown(.hindsightResume), "nothing to resume")
    hindsight.pause(until: .distantFuture)
    XCTAssertTrue(shown(.hindsightResume))
    XCTAssertFalse(shown(.hindsightPauseHour), "paused already")
  }

  func testHistorysRemoveAndClearsTellWhichPagesToHoldBack() async throws {
    let history = HistoryStore(database: try AppDatabase.inMemory())
    let store = try HindsightStore(database: try HindsightDatabase.inMemory())
    let kept = URL(string: "https://kept.example/a")!
    try await store.keep(HindsightPage(url: kept, title: "Kept", text: String(repeating: "Sourdough hydration notes. ", count: 20),
                                       capturedAt: Date(timeIntervalSince1970: 200)))
    history.setHindsight(store)
    let told = TellBox()
    history.hindsightLink.setDidForget { told.add($0) }
    let open = URL(string: "https://open.example/b")!
    _ = try await history.remove(urls: [open])
    XCTAssertEqual(told.urls, [open], "an address History removed, kept or not")
    try await history.clear(since: Date(timeIntervalSince1970: 100))
    XCTAssertEqual(told.urls, [open, kept], "and the pages a clear took")
  }
}

private final class TellBox: @unchecked Sendable {
  private let lock = NSLock()
  private var all: Set<URL> = []
  func add(_ urls: Set<URL>) { lock.withLock { all.formUnion(urls) } }
  var urls: Set<URL> { lock.withLock { all } }
}
