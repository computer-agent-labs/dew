import XCTest
@testable import DewCore

/// Preferences › Advanced "File download location": downloads go to the chosen folder; "Ask me first" asks for a
/// folder per download and cancels it without one.
@MainActor
final class DownloadLocationTests: XCTestCase {
  private final class Host: TabRuntimeHost {
    var asked: [String] = []
    var answer: URL?
    var started: [any DownloadItem] = []
    var updates: [(DownloadState, DownloadDanger)] = []
    func chooseDownloadFolder(for suggestedFilename: String, completion: @escaping @MainActor (URL?) -> Void) {
      asked.append(suggestedFilename)
      completion(answer)
    }
    func downloadStarted(_ item: any DownloadItem) { started.append(item) }
    func downloadUpdated(_ item: any DownloadItem) { updates.append((item.state, item.danger)) }
  }

  private var engine: MockBrowserEngine!
  private var preferences: Preferences!
  private var runtime: TabRuntime!
  private var host: Host!

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    let library = BrowserLibrary()
    preferences = Preferences(defaults: UserDefaults(suiteName: "downloads-\(UUID())")!)
    let actions = BrowserActions(library: library, preferences: preferences)
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: preferences, history: nil)
    host = Host()
    runtime.host = host
  }

  func testDefaultIsTheDownloadsFolder() {
    let item = engine.simulateDownload(filename: "report.pdf", duration: .seconds(60))
    XCTAssertEqual(item.destination?.deletingLastPathComponent().standardizedFileURL.path,
                   Preferences.defaultDownloadsFolder.standardizedFileURL.path)
    XCTAssertTrue(host.asked.isEmpty)
    XCTAssertEqual(host.started.count, 1)
  }

  func testChosenFolderIsUsed() {
    preferences.downloadsFolder = URL(fileURLWithPath: "/tmp/dew-dl", isDirectory: true)
    let item = engine.simulateDownload(filename: "a.zip", duration: .seconds(60))
    XCTAssertEqual(item.destination?.path, "/tmp/dew-dl/a.zip")
    XCTAssertTrue(host.asked.isEmpty)
  }

  func testAskMeFirstAsksForEachDownload() {
    preferences.downloadsFolder = nil
    host.answer = URL(fileURLWithPath: "/tmp/picked", isDirectory: true)
    let first = engine.simulateDownload(filename: "one.pdf", duration: .seconds(60))
    let second = engine.simulateDownload(filename: "two.pdf", duration: .seconds(60))
    XCTAssertEqual(host.asked, ["one.pdf", "two.pdf"], "the choice isn't remembered")
    XCTAssertEqual(first.destination?.path, "/tmp/picked/one.pdf")
    XCTAssertEqual(second.destination?.path, "/tmp/picked/two.pdf")
    XCTAssertEqual(host.started.count, 2)
  }

  func testAskMeFirstCancelledCancelsTheDownload() {
    preferences.downloadsFolder = nil
    host.answer = nil
    let item = engine.simulateDownload(filename: "x.dmg", duration: .seconds(60))
    XCTAssertEqual(host.asked, ["x.dmg"])
    XCTAssertTrue(host.started.isEmpty)
    XCTAssertTrue(engine.cancelledDownloads.contains { $0 === item })
  }

  /// Safe Browsing flags a download: it stays in progress, reported as flagged, until it's kept or deleted.
  func testFlaggedDownloadWaitsForKeepOrDelete() async throws {
    let kept = engine.simulateDownload(filename: "setup.command", duration: .milliseconds(50), flagged: .dangerous)
    let deleted = engine.simulateDownload(filename: "invoice.pkg", duration: .milliseconds(50), flagged: .uncommon)
    for _ in 0..<100 where kept.danger == .none || deleted.danger == .none { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(kept.state, .inProgress)
    XCTAssertEqual(kept.danger, .dangerous)
    XCTAssertEqual(deleted.danger, .uncommon)
    XCTAssertTrue(host.updates.contains { $0.0 == .inProgress && $0.1 == .dangerous }, "the host hears about the flag")

    XCTAssertTrue(kept.keepDangerous())
    XCTAssertEqual(kept.state, .completed)
    XCTAssertEqual(kept.danger, .none)
    deleted.cancel()
    XCTAssertEqual(deleted.state, .cancelled)
    XCTAssertEqual(deleted.danger, .none)
    XCTAssertFalse(deleted.keepDangerous(), "a deleted download can't be kept")
    XCTAssertEqual(deleted.state, .cancelled)
  }
}
