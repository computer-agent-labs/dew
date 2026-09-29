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
    func chooseDownloadFolder(for suggestedFilename: String, completion: @escaping @MainActor (URL?) -> Void) {
      asked.append(suggestedFilename)
      completion(answer)
    }
    func downloadStarted(_ item: any DownloadItem) { started.append(item) }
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
}
