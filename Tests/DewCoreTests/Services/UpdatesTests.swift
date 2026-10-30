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

  func testFailedQuietChecksRetrySoonThenBackOffToHourly() {
    var retry = UpdateRetry()
    let minutes = (0..<7).map { _ in retry.failed().components.seconds / 60 }
    XCTAssertEqual(minutes, [5, 10, 20, 40, 60, 60, 60])
    retry.succeeded()
    XCTAssertEqual(retry.failed(), .seconds(5 * 60))
  }

  // MARK: Restart and Check for updates answer in the card

  func testRestartWithANewerBuildDownloadsItInTheCardWithNoModalThenRestarts() {
    var flow = ReadyUpdateFlow()
    flow.restartAsked()
    XCTAssertEqual(flow.card, .restarting, "the click shows at once, while the feed is read")
    XCTAssertNil(flow.readEnded(asked: .restart, newer: "0.0.5", stillReady: false))
    XCTAssertEqual(flow.card, .downloading(version: "0.0.5"))
    XCTAssertTrue(flow.keepsCard, "the card stays while the newer build downloads")
    XCTAssertTrue(flow.ready(), "the newer build installs once it's ready")
    XCTAssertEqual(flow.card, .restarting)
  }

  func testReadEndingsAnswerRestartAndCheckForUpdates() {
    // (asked, newer, still ready) → effect, card, restart when ready
    let rows: [(ReadyUpdateFlow.Asked, String?, Bool, ReadyUpdateFlow.Effect?, UpdateCardState, Bool, String)] = [
      (.restart, nil, true, .install, .restarting, false, "nothing newer (or a read that timed out): the ready update installs"),
      (.restart, nil, false, nil, .ready, false, "the ready update went during the read: nothing to restart into"),
      (.check, "0.0.5", false, nil, .downloading(version: "0.0.5"), false, "Check for updates: downloads in the card, no restart"),
      (.check, nil, true, nil, .ready, false, "Check for updates with nothing newer: the card's Update ready is the answer"),
      (.check, nil, false, .check, .checking, false, "the ready update went: a plain check, still Checking…"),
    ]
    for (asked, newer, stillReady, effect, card, restart, label) in rows {
      var flow = ReadyUpdateFlow()
      if asked == .restart { flow.restartAsked() } else { flow.checkAsked() }
      XCTAssertEqual(flow.readEnded(asked: asked, newer: newer, stillReady: stillReady), effect, label)
      XCTAssertEqual(flow.card, card, label)
      XCTAssertEqual(flow.restartWhenReady, restart, label)
    }
  }

  func testCheckForUpdatesAnswersInTheCard() {
    // How the check's cycle ended (with nothing downloaded) → the card, and whether it still shows with nothing ready.
    let rows: [(ReadyUpdateFlow.CycleEnd, UpdateCardState, Bool, String)] = [
      (.nothingNew, .upToDate(version: "0.0.4"), true, "You're up to date, with the running version"),
      (.failed, .checkFailed, true, "Couldn't check"),
      (.cancelled, .ready, false, "Sparkle stopped it: no answer"),
    ]
    for (end, card, shows, label) in rows {
      var flow = ReadyUpdateFlow()
      flow.checkAsked()
      XCTAssertEqual(flow.card, .checking, label)
      XCTAssertEqual(flow.cycleEnded(end, currentVersion: "0.0.4"), shows, label)
      XCTAssertEqual(flow.card, card, label)
      XCTAssertEqual(flow.card.goesByItself, shows, "\(label): the answer goes by itself after a while")
      flow.answerSeen()
      XCTAssertEqual(flow.card, .ready, label)
    }

    var found = ReadyUpdateFlow()
    found.checkAsked()
    found.found("0.0.5")
    XCTAssertEqual(found.card, .downloading(version: "0.0.5"))
    found.checkAsked()
    XCTAssertEqual(found.card, .downloading(version: "0.0.5"), "asking again while it downloads keeps Downloading…")
    found.answerSeen()
    XCTAssertEqual(found.card, .downloading(version: "0.0.5"), "a download never goes by itself")
    XCTAssertFalse(found.ready(), "a download Check for updates found offers Restart, never restarts")
    XCTAssertEqual(found.card, .ready)

    var retried = ReadyUpdateFlow()
    retried.checkAsked()
    _ = retried.cycleEnded(.failed, currentVersion: "0.0.4")
    XCTAssertEqual(retried.tryAgain(), .check, "Try again on Couldn't check checks again")
    XCTAssertEqual(retried.card, .checking)
  }

  func testAFailedDownloadOffersTryAgainAndAQuietRetryDoesNotRestart() {
    var flow = ReadyUpdateFlow()
    flow.restartAsked()
    _ = flow.readEnded(asked: .restart, newer: "0.0.5", stillReady: false)
    XCTAssertTrue(flow.cycleEnded(.failed, currentVersion: "0.0.4"), "the card stays")
    XCTAssertEqual(flow.card, .failed(version: "0.0.5", restarts: true))
    XCTAssertFalse(flow.restartWhenReady)
    flow.answerSeen()
    XCTAssertEqual(flow.card, .failed(version: "0.0.5", restarts: true), "Couldn't download doesn't go by itself")
    XCTAssertEqual(flow.tryAgain(), .download)
    XCTAssertEqual(flow.card, .downloading(version: "0.0.5"))
    XCTAssertTrue(flow.restartWhenReady, "Try again after Restart's download still restarts")
    XCTAssertTrue(flow.cycleEnded(.failed, currentVersion: "0.0.4"), "failing again replaces the line, it stays")
    XCTAssertTrue(flow.cycleEnded(.failed, currentVersion: "0.0.4"), "a quiet retry failing keeps it too")
    XCTAssertEqual(flow.card, .failed(version: "0.0.5", restarts: true))
    XCTAssertFalse(flow.ready(), "a quiet retry that gets the build offers Restart, never restarts by itself")
    XCTAssertEqual(flow.card, .ready)
    XCTAssertEqual(flow.tryAgain(), .none, "Try again only from a failure")

    var checked = ReadyUpdateFlow()
    checked.checkAsked()
    checked.found("0.0.5")
    _ = checked.cycleEnded(.failed, currentVersion: "0.0.4")
    XCTAssertEqual(checked.card, .failed(version: "0.0.5", restarts: false))
    XCTAssertTrue(checked.card.goesByItself, "Check for updates' Couldn't download goes after a while, like Couldn't check")
    XCTAssertTrue(checked.cycleEnded(.failed, currentVersion: "0.0.4"))
    XCTAssertEqual(checked.card, .failed(version: "0.0.5", restarts: false), "a quiet retry failing keeps whose it was")
    XCTAssertEqual(checked.tryAgain(), .download)
    XCTAssertFalse(checked.restartWhenReady, "Try again after Check for updates' download doesn't restart")
    _ = checked.cycleEnded(.failed, currentVersion: "0.0.4")
    checked.answerSeen()
    XCTAssertEqual(checked.card, .ready)
    XCTAssertFalse(checked.keepsCard, "gone: with nothing ready, no card")
  }

  func testACheckThatFindsNothingTakesTheDownloadingCardAway() {
    var flow = ReadyUpdateFlow()
    flow.restartAsked()
    _ = flow.readEnded(asked: .restart, newer: "0.0.5", stillReady: false)
    XCTAssertFalse(flow.cycleEnded(.nothingNew, currentVersion: "0.0.4"))
    XCTAssertEqual(flow.card, .ready)
    XCTAssertFalse(flow.ready())
  }

  func testAQuitThatDoesNotComeOffersRestartAgain() {
    var flow = ReadyUpdateFlow()
    flow.quitSent()
    XCTAssertEqual(flow.card, .restarting)
    flow.quitDidNotCome()
    XCTAssertEqual(flow.card, .ready, "Restart sends the quit again")
    var failed = ReadyUpdateFlow()
    failed.restartAsked()
    _ = failed.readEnded(asked: .restart, newer: "0.0.5", stillReady: false)
    _ = failed.cycleEnded(.failed, currentVersion: "0.0.4")
    failed.quitDidNotCome()
    XCTAssertEqual(failed.card, .failed(version: "0.0.5", restarts: true), "only a restart waiting on the quit goes back")
  }

  // MARK: A newer build while one waits

  private func feed(_ items: String) -> Data {
    Data("""
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
      <channel>
        <title>Dew</title>
    \(items)
      </channel>
    </rss>
    <!-- sparkle-signatures:
    edSignature: abc
    length: 123
    -->
    """.utf8)
  }

  private func item(build: Int, minimumSystem: String = "15.0", extra: String = "") -> String {
    """
        <item>
          <title>0.0.\(build)</title>
          <sparkle:version>\(build)</sparkle:version>
          <sparkle:shortVersionString>0.0.\(build)</sparkle:shortVersionString>
          <sparkle:minimumSystemVersion>\(minimumSystem)</sparkle:minimumSystemVersion>
          <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>\(extra)
          <description><![CDATA[<ul><li>A &amp; B</li></ul>]]></description>
          <enclosure url="https://updates.example/Dew-\(build).zip" length="1" type="application/octet-stream" sparkle:edSignature="x"/>
        </item>
    """
  }

  private let sequoia = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 0)

  func testReadsThePublishedBuildFromTheSignedFeed() {
    XCTAssertEqual(AppcastFeed.newestRelease(in: feed(item(build: 12)), systemVersion: sequoia, appleSilicon: true),
                   .init(build: 12, version: "0.0.12"))
  }

  func testTakesTheNewestBuildThisMacCanRun() {
    let items = [item(build: 12), item(build: 14), item(build: 15, minimumSystem: "26.1")].joined(separator: "\n")
    XCTAssertEqual(AppcastFeed.newestRelease(in: feed(items), systemVersion: sequoia, appleSilicon: true)?.build, 14)
    XCTAssertEqual(AppcastFeed.newestRelease(in: feed(items),
                                             systemVersion: .init(majorVersion: 26, minorVersion: 1, patchVersion: 0), appleSilicon: true)?.build, 15)
  }

  func testSkipsWhatSparkleWouldTurnDown() {
    let items = [item(build: 12), item(build: 13, extra: "<sparkle:informationalUpdate/>")].joined(separator: "\n")
    XCTAssertEqual(AppcastFeed.newestRelease(in: feed(items), systemVersion: sequoia, appleSilicon: true)?.build, 12)
    // The publisher's items need arm64.
    XCTAssertNil(AppcastFeed.newestRelease(in: feed(items), systemVersion: sequoia, appleSilicon: false))
  }

  func testReadsTheVersionFromAnOlderStyleEnclosure() {
    let old = #"<item><enclosure url="https://u/a.zip" sparkle:version="9" length="1"/></item>"#
    XCTAssertEqual(AppcastFeed.newestRelease(in: feed(old), systemVersion: sequoia, appleSilicon: true), .init(build: 9, version: "9"))
  }

  func testAnEmptyOrBrokenFeedHasNoBuild() {
    XCTAssertNil(AppcastFeed.newestRelease(in: feed(""), systemVersion: sequoia, appleSilicon: true))
    XCTAssertNil(AppcastFeed.newestRelease(in: Data("<html><body>502 Bad Gateway".utf8), systemVersion: sequoia, appleSilicon: true))
  }
}
