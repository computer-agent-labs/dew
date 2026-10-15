import XCTest
@testable import DewCore

/// What's new history and schedule, and the version people see (`WhatsNew.swift`, `AppVersion.swift`).
final class UpdatesTests: XCTestCase {
  private let history = WhatsNewHistory(releases: [
    .init(build: 5, version: "0.0.4", notes: ["Sign-in prompts show in the mini-window you're using"]),
    .init(build: 4, version: "0.0.3", notes: []),
    .init(build: 3, version: "0.0.2", notes: ["The side panel stays inside the window", "Extension popups hang from their icon"]),
    .init(build: 2, version: "0.0.1", notes: ["First release"]),
  ])

  // MARK: Schedule

  func testNoRecordRecordsSilently() {
    // Fresh install, first launch after the bootstrap DMG, or a new profile.
    XCTAssertEqual(WhatsNewSchedule.decide(history: history, currentBuild: 5, lastSeen: nil), .record)
  }

  func testSameBuildDoesNothing() {
    XCTAssertEqual(WhatsNewSchedule.decide(history: history, currentBuild: 5, lastSeen: 5), WhatsNewSchedule.Decision.none)
  }

  func testShowsEverythingSkippedNewestFirstWithoutEmptyReleases() {
    guard case .show(let releases) = WhatsNewSchedule.decide(history: history, currentBuild: 5, lastSeen: 2) else {
      return XCTFail("expected show")
    }
    XCTAssertEqual(releases.map(\.build), [5, 3])
  }

  func testNeverShowsReleasesNewerThanTheRunningBuild() {
    guard case .show(let releases) = WhatsNewSchedule.decide(history: history, currentBuild: 3, lastSeen: 2) else {
      return XCTFail("expected show")
    }
    XCTAssertEqual(releases.map(\.build), [3])
  }

  func testOnlyEmptyReleasesRecordSilently() {
    XCTAssertEqual(WhatsNewSchedule.decide(history: history, currentBuild: 4, lastSeen: 3), .record)
  }

  func testDowngradeRecordsSilently() {
    XCTAssertEqual(WhatsNewSchedule.decide(history: history, currentBuild: 3, lastSeen: 5), .record)
  }

  func testMenuListsEveryReleaseWithNotesUpToTheRunningBuild() {
    XCTAssertEqual(history.releases(upTo: 5).map(\.build), [5, 3, 2])
    XCTAssertEqual(history.releases(upTo: 3).map(\.build), [3, 2])
  }

  // MARK: Bundled JSON

  func testDecodesThePublisherFormat() throws {
    let json = #"{"schema":1,"releases":[{"build":2,"version":"0.0.1","notes":["First release"]}]}"#
    XCTAssertEqual(WhatsNewHistory.decode(Data(json.utf8))?.releases, [.init(build: 2, version: "0.0.1", notes: ["First release"])])
  }

  func testIgnoresAnUnknownSchemaAndBadJSON() {
    XCTAssertNil(WhatsNewHistory.decode(Data(#"{"schema":2,"releases":[]}"#.utf8)))
    XCTAssertNil(WhatsNewHistory.decode(Data("not json".utf8)))
  }

  func testRoundTrips() throws {
    let data = try JSONEncoder().encode(history)
    XCTAssertEqual(WhatsNewHistory.decode(data), history)
  }

  // MARK: Version

  func testPublishedBuildShowsVersionAndBuild() {
    let info: [String: Any] = ["CFBundleShortVersionString": "0.0.4", "CFBundleVersion": "5",
                               "SUFeedURL": "https://updates.example.com/appcast.xml", "DewBuildCommit": "abc1234"]
    XCTAssertTrue(AppVersion.isPublished(info: info))
    XCTAssertEqual(AppVersion.display(info: info), "0.0.4 (5)")
    XCTAssertEqual(AppVersion.build(info: info), 5)
  }

  func testLocalBuildShowsDevelopment() {
    XCTAssertEqual(AppVersion.display(info: ["CFBundleShortVersionString": "0.0.0", "CFBundleVersion": "0", "SUFeedURL": ""]),
                   "Development")
    XCTAssertEqual(AppVersion.display(info: ["CFBundleShortVersionString": "0.0.0", "DewBuildCommit": "abc1234"]),
                   "Development (abc1234)")
    // An unsubstituted build setting counts as empty.
    XCTAssertFalse(AppVersion.isPublished(info: ["SUFeedURL": "$(DEW_UPDATE_FEED_URL)"]))
  }

  func testPublishedBuildWithoutAShortVersionIsUnknown() {
    XCTAssertEqual(AppVersion.display(info: ["SUFeedURL": "https://updates.example.com/appcast.xml"]), "unknown")
  }

  // MARK: Check for updates

  func testReadyModalListsTheFeedsNotes() {
    // `appcast.py`: one <li> per note, escaped with Python's html.escape.
    let html = "<ul><li>Tabs &amp; pages don&#x27;t &lt;flicker&gt;</li><li>B</li><li>C</li><li>D</li><li>E</li></ul>"
    XCTAssertEqual(UpdateNotes.plainText(fromFeedHTML: html), "• Tabs & pages don't <flicker>\n• B\n• C\nand 2 more")
    XCTAssertEqual(UpdateNotes.plainText(fromFeedHTML: "<ul><li>Only one</li></ul>"), "• Only one")
  }

  func testReadyModalShowsAFeedParagraphAsIs() {
    XCTAssertEqual(UpdateNotes.plainText(fromFeedHTML: "<p>Small fixes and improvements.</p>"), "Small fixes and improvements.")
    XCTAssertNil(UpdateNotes.plainText(fromFeedHTML: nil))
    XCTAssertNil(UpdateNotes.plainText(fromFeedHTML: "<p> </p>"))
  }

  func testFailedQuietChecksRetrySoonThenBackOffToHourly() {
    var retry = UpdateRetry()
    let minutes = (0..<7).map { _ in retry.failed().components.seconds / 60 }
    XCTAssertEqual(minutes, [5, 10, 20, 40, 60, 60, 60])
    retry.succeeded()
    XCTAssertEqual(retry.failed(), .seconds(5 * 60))
  }
}
