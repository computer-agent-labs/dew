import CryptoKit
import OSLog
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

  func testPublishedBuildShowsItsVersionAndReleaseLabel() {
    let info: [String: Any] = ["CFBundleShortVersionString": "0.0.4", "CFBundleVersion": "5",
                               "SUFeedURL": "https://updates.example.com/appcast.xml", "DewBuildCommit": "abc1234"]
    XCTAssertTrue(AppVersion.isPublished(info: info))
    // The build number drifts from the version (abandoned publish attempts), so people don't see it; it's still read
    // on its own for the updater and reports.
    XCTAssertEqual(AppVersion.display(info: info), "0.0.4")
    XCTAssertEqual(AppVersion.diagnostic(info: info), "0.0.4 (5)")  // engineers' places keep it
    // With a published build's label (the version and its attempt): shown beside the version; a malformed one isn't.
    var labeled = info
    labeled["DewReleaseLabel"] = "0.0.4.2"
    XCTAssertEqual(AppVersion.display(info: labeled), "0.0.4 (0.0.4.2)")
    XCTAssertEqual(AppVersion.diagnostic(info: labeled), "0.0.4 (0.0.4.2, build 5)")
    for wrong in ["0.0.3.2", "0.0.4", "0.0.4.", "0.0.4.x", "0.0.4.+2", "0.0.4.0", "$(DEW_RELEASE_LABEL)", ""] {
      labeled["DewReleaseLabel"] = wrong
      XCTAssertEqual(AppVersion.display(info: labeled), "0.0.4", wrong)
    }
    XCTAssertEqual(AppVersion.build(info: info), 5)
    XCTAssertFalse(AppVersion.isTestBuild(info: info))
    // A line kept on test builds stays at debug, which macOS drops, everywhere else.
    XCTAssertEqual(OSLogType.keptOnTestBuilds(info: info), .debug)
    // Sync sends the same build (its own copy of the rule, in a file the iPhone app shares).
    XCTAssertEqual(LiveSyncFormat.build(info: info), 5)

    // A fix link's test build: its label beside the version, and the build it was made over for What's new and fixes.
    var test = info
    test["CFBundleVersion"] = "403.1"
    test["DewReleaseLabel"] = "0.0.4-preview.1"
    XCTAssertEqual(AppVersion.display(info: test), "0.0.4 (0.0.4-preview.1)")
    XCTAssertEqual(AppVersion.build(info: test), 403)
    XCTAssertEqual(LiveSyncFormat.build(info: test), 403)
    XCTAssertTrue(AppVersion.isTestBuild(info: test))
    // Notice, which macOS keeps, so a report's log carries it.
    XCTAssertEqual(OSLogType.keptOnTestBuilds(info: test), .default)
    test["DewReleaseLabel"] = "0.0.4-preview.x"
    XCTAssertEqual(AppVersion.display(info: test), "0.0.4")
    // Its way-back: the copy's own build.
    var back = info
    back["CFBundleVersion"] = "403.1.1"
    back["DewSourceBuild"] = "395"
    XCTAssertEqual(AppVersion.build(info: back), 395)
    XCTAssertEqual(LiveSyncFormat.build(info: back), 395)
    XCTAssertFalse(AppVersion.isTestBuild(info: back))
    XCTAssertEqual(OSLogType.keptOnTestBuilds(info: back), .debug)
    for wrong in ["403.ca0wf", "403.", "1.2.3.4", "$(CURRENT_PROJECT_VERSION)"] {
      test["CFBundleVersion"] = wrong
      XCTAssertNil(AppVersion.build(info: test), wrong)
      XCTAssertNil(LiveSyncFormat.build(info: test), wrong)
      XCTAssertFalse(AppVersion.isTestBuild(info: test), wrong)
    }
  }

  func testLocalBuildShowsDevelopment() {
    XCTAssertEqual(AppVersion.display(info: ["CFBundleShortVersionString": "0.0.0", "CFBundleVersion": "0", "SUFeedURL": ""]),
                   "Development")
    XCTAssertEqual(AppVersion.display(info: ["CFBundleShortVersionString": "0.0.0", "DewBuildCommit": "abc1234"]),
                   "Development (abc1234)")
    XCTAssertEqual(AppVersion.diagnostic(info: ["CFBundleShortVersionString": "0.0.0", "CFBundleVersion": "0"]), "Development")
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
    // Replacing the ready update stops its installer, and that ends Sparkle's session before the replace is done.
    XCTAssertTrue(flow.endingSession())
    XCTAssertEqual(flow.sessionEnded(), .byDew,
                   "the session end isn't the ready update going: the card isn't dropped and added again under the click")
    XCTAssertEqual(flow.card, .restarting)
    XCTAssertNil(flow.readEnded(asked: .restart, newer: "0.0.5", stillReady: false))
    XCTAssertEqual(flow.card, .downloading(version: "0.0.5"))
    XCTAssertTrue(flow.keepsCard, "the card stays while the newer build downloads")
    XCTAssertTrue(flow.ready(), "the newer build installs once it's ready")
    XCTAssertEqual(flow.card, .restarting)
    XCTAssertEqual(flow.sessionEnded(), .bySparkle, "a session end Dew didn't cause takes the ready update")

    var kept = ReadyUpdateFlow()
    XCTAssertTrue(kept.endingSession())
    XCTAssertFalse(kept.sessionNotEnded(), "the installer couldn't be stopped and the session goes on: the ready update stays")
    XCTAssertEqual(kept.sessionEnded(), .bySparkle, "the installer couldn't be stopped: the session goes on as Sparkle's")
    var gone = ReadyUpdateFlow()
    XCTAssertTrue(gone.endingSession())
    XCTAssertEqual(gone.sessionEnded(), .byDew)
    XCTAssertTrue(gone.sessionNotEnded(),
                  "the installer couldn't be stopped but its session ended meanwhile: the ready update is gone after all")
    var stopped = ReadyUpdateFlow()
    XCTAssertTrue(stopped.endingSession())
    XCTAssertFalse(stopped.endingSession(), "already ending (its installer stopped): a failed replace leaves that be")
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

  private let key = Curve25519.Signing.PrivateKey()
  private var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

  private func xml(_ items: String) -> Data {
    Data("""
    <?xml version="1.0" encoding="utf-8" standalone="yes"?><rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
      <channel>
        <title>Dew</title>
    \(items)
      </channel>
    </rss>
    """.utf8)
  }

  /// Signed the way `sign_update` signs a feed.
  private func signed(_ content: Data, by signer: Curve25519.Signing.PrivateKey? = nil, length: Int? = nil) -> Data {
    let signature = try! (signer ?? key).signature(for: content).base64EncodedString()
    return content + Data("<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(length ?? content.count)\n-->\n".utf8)
  }

  private func feed(_ items: String) -> Data { signed(xml(items)) }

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

  private func newest(_ data: Data, key: String? = nil, now: Date = Date(), group: Int = 0, userInitiated: Bool = false,
                      hostBuild: Int? = 10, system: OperatingSystemVersion? = nil, appleSilicon: Bool = true) -> AppcastFeed.Release? {
    AppcastFeed.newestRelease(in: data, publicKey: key ?? publicKey, now: now, updateGroup: group, userInitiated: userInitiated,
                              hostBuild: hostBuild, systemVersion: system ?? sequoia, appleSilicon: appleSilicon)
  }

  func testReadsThePublishedBuildFromTheSignedFeed() {
    XCTAssertEqual(newest(feed(item(build: 12))), .init(build: 12, version: "0.0.12"))
  }

  func testTakesTheNewestBuildThisMacCanRun() {
    let items = [item(build: 12), item(build: 14), item(build: 15, minimumSystem: "26.1")].joined(separator: "\n")
    XCTAssertEqual(newest(feed(items))?.build, 14)
    XCTAssertEqual(newest(feed(items), system: .init(majorVersion: 26, minorVersion: 1, patchVersion: 0))?.build, 15)
  }

  func testSkipsWhatSparkleWouldTurnDown() {
    let items = [item(build: 12), item(build: 13, extra: "<sparkle:informationalUpdate/>")].joined(separator: "\n")
    XCTAssertEqual(newest(feed(items))?.build, 12)
    // The publisher's items need arm64; an Intel feed's have no hardware requirement.
    XCTAssertNil(newest(feed(items), appleSilicon: false))
    XCTAssertEqual(newest(feed(item(build: 12).replacingOccurrences(of: "<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>", with: "")),
                          appleSilicon: false)?.build, 12)
  }

  // MARK: A release's floor (updating through an in-between release)

  private func floored(build: Int, floor: Int) -> String {
    item(build: build, extra: "\n      <sparkle:minimumUpdateVersion>\(floor)</sparkle:minimumUpdateVersion>")
  }

  func testABuildBelowAReleasesFloorTakesTheInBetweenRelease() {
    // 30 needs 20 or later; 25 is the in-between release, with its own floor of 15.
    let data = feed([floored(build: 30, floor: 20), floored(build: 25, floor: 15), item(build: 14)].joined(separator: "\n"))
    XCTAssertEqual(newest(data, hostBuild: 10)?.build, 14, "below every floor: only the release with none")
    XCTAssertEqual(newest(data, hostBuild: 15)?.build, 25, "at a floor counts")
    XCTAssertEqual(newest(data, hostBuild: 19)?.build, 25)
    XCTAssertEqual(newest(data, hostBuild: 20)?.build, 30)
    XCTAssertEqual(newest(data, hostBuild: nil)?.build, 14, "no build to compare: a floor isn't passed, as Sparkle compares a build of 0")
    XCTAssertEqual(newest(feed(item(build: 12, extra: "<sparkle:minimumUpdateVersion> </sparkle:minimumUpdateVersion>")),
                          hostBuild: 10)?.build, 12, "an empty floor is none")
  }

  func testNoWayUpOnlyWhenEveryNewerReleaseSkipsThisBuild() {
    let chain: [(build: String, floor: String?)] = [("30", "20"), ("25", nil)]
    XCTAssertNil(AppcastFeed.floorInTheWay(items: chain, hostBuild: 10), "the in-between release is a way up")
    XCTAssertEqual(AppcastFeed.floorInTheWay(items: [("30", "20"), ("28", "22")], hostBuild: 10), 20)
    XCTAssertNil(AppcastFeed.floorInTheWay(items: [("30", "20")], hostBuild: 20), "at the floor")
    XCTAssertNil(AppcastFeed.floorInTheWay(items: [("30", "20"), ("9", nil)], hostBuild: 30), "nothing newer: up to date")
    XCTAssertNil(AppcastFeed.floorInTheWay(items: [], hostBuild: 10))
  }

  func testReadsTheVersionFromAnOlderStyleEnclosure() {
    let old = #"<item><enclosure url="https://u/a.zip" sparkle:version="9" length="1"/></item>"#
    XCTAssertEqual(newest(feed(old)), .init(build: 9, version: "9"))
  }

  func testAnEmptyOrBrokenFeedHasNoBuild() {
    XCTAssertNil(newest(feed("")))
    XCTAssertNil(newest(Data("<html><body>502 Bad Gateway".utf8)))
    XCTAssertNil(newest(signed(Data("<html><body>502 Bad Gateway".utf8))))
  }

  // MARK: The feed's signature

  func testAValidSignatureIsRead() {
    let content = xml(item(build: 12))
    XCTAssertEqual(AppcastFeed.verifiedContent(of: signed(content), publicKey: publicKey), content)
  }

  func testATamperedByteFailsTheSignature() {
    var data = feed(item(build: 12))
    let at = data.range(of: Data("<sparkle:version>12".utf8))!.upperBound - 1
    data[at] = UInt8(ascii: "9")
    XCTAssertNil(newest(data))
  }

  func testAnotherKeysSignatureFails() {
    XCTAssertNil(newest(signed(xml(item(build: 12)), by: Curve25519.Signing.PrivateKey())))
    // Nor does a key that isn't Ed25519's 32 bytes, or none.
    XCTAssertNil(newest(feed(item(build: 12)), key: "abc"))
    XCTAssertNil(AppcastFeed.newestRelease(in: feed(item(build: 12)), publicKey: nil, updateGroup: 0, userInitiated: false,
                                           systemVersion: sequoia, appleSilicon: true))
  }

  func testAFeedWithoutItsSignatureCommentIsNotRead() {
    XCTAssertNil(newest(xml(item(build: 12))))
    // Without the comment's end, or with no signature in it.
    let content = xml(item(build: 12))
    XCTAssertNil(newest(content + Data("<!-- sparkle-signatures:\nedSignature: abc\nlength: \(content.count)\n".utf8)))
    XCTAssertNil(newest(content + Data("<!-- sparkle-signatures:\nlength: \(content.count)\n-->\n".utf8)))
  }

  func testALengthThatIsNotTheSignedPartFails() {
    let content = xml(item(build: 12))
    XCTAssertNil(newest(signed(content, length: content.count + 1)))
    XCTAssertNil(newest(signed(content, length: content.count + 10_000)))
    XCTAssertNil(newest(signed(content, length: content.count - 1)))
  }

  func testOnlyTheSignedPartIsRead() {
    // An item added after the signature isn't signed, so it isn't there.
    let data = feed(item(build: 12)) + Data(item(build: 99).utf8)
    XCTAssertEqual(newest(data)?.build, 12)
  }

  // MARK: Channels

  func testAnItemInAChannelIsIgnored() {
    let items = [item(build: 12), item(build: 13, extra: "<sparkle:channel>beta</sparkle:channel>")].joined(separator: "\n")
    XCTAssertEqual(newest(feed(items))?.build, 12)
    // Sparkle drops an empty channel or one with other characters, and the item is then in none.
    let dropped = [item(build: 13, extra: "<sparkle:channel></sparkle:channel>"),
                   item(build: 14, extra: "<sparkle:channel>be ta</sparkle:channel>")].joined(separator: "\n")
    XCTAssertEqual(newest(feed(dropped))?.build, 14)
    // Sparkle trims the element first: a pretty-printed channel is still a channel.
    let padded = [item(build: 12), item(build: 15, extra: "<sparkle:channel>\n  beta\n</sparkle:channel>")].joined(separator: "\n")
    XCTAssertEqual(newest(feed(padded))?.build, 12)
  }

  // MARK: Phased rollout

  /// Released at `released`, Sparkle's 7 groups an hour apart, as the publisher writes it.
  private func phased(build: Int, released: Date, critical: String = "") -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return item(build: build, extra: """

          <pubDate>\(formatter.string(from: released))</pubDate>
          <sparkle:phasedRolloutInterval>3600</sparkle:phasedRolloutInterval>\(critical)
    """)
  }

  func testThePublishersDateIsRead() {
    XCTAssertEqual(AppcastFeed.releaseDate("Tue, 17 Nov 2026 23:17:38 GMT"), Date(timeIntervalSince1970: 1_794_957_458))
    XCTAssertEqual(AppcastFeed.releaseDate("Tue, 17 Nov 2026 23:17:38 +0000"), Date(timeIntervalSince1970: 1_794_957_458))
  }

  func testAPhasedBuildWaitsForThisMacsGroup() {
    let released = Date(timeIntervalSince1970: 1_794_957_458)
    let data = feed([item(build: 12), phased(build: 13, released: released)].joined(separator: "\n"))
    // Group 0 gets it at once; group 3 three hours after it's out.
    XCTAssertEqual(newest(data, now: released, group: 0)?.build, 13)
    XCTAssertEqual(newest(data, now: released + 3 * 3600 - 1, group: 3)?.build, 12)
    XCTAssertEqual(newest(data, now: released + 3 * 3600, group: 3)?.build, 13)
    XCTAssertEqual(newest(data, now: released + 6 * 3600, group: 6)?.build, 13)
  }

  func testACriticalUpdateSkipsPhasing() {
    let released = Date(timeIntervalSince1970: 1_794_957_458)
    let critical = feed(phased(build: 13, released: released, critical: "\n      <sparkle:criticalUpdate/>"))
    XCTAssertEqual(newest(critical, now: released, group: 6)?.build, 13)
    // Older feeds tag it.
    let tagged = feed(phased(build: 13, released: released, critical: "\n      <sparkle:tags><sparkle:criticalUpdate/></sparkle:tags>"))
    XCTAssertEqual(newest(tagged, now: released, group: 6)?.build, 13)
    // Critical only for builds before the one it names.
    let below = feed(phased(build: 13, released: released, critical: #"<sparkle:criticalUpdate sparkle:version="11"/>"#))
    XCTAssertEqual(newest(below, now: released, group: 6, hostBuild: 10)?.build, 13)
    XCTAssertNil(newest(below, now: released, group: 6, hostBuild: 11))
  }

  func testRestartOrCheckForUpdatesIgnoresPhasing() {
    // Sparkle passes a group only to background checks.
    let released = Date(timeIntervalSince1970: 1_794_957_458)
    XCTAssertEqual(newest(feed(phased(build: 13, released: released)), now: released, group: 6, userInitiated: true)?.build, 13)
  }

  func testThisMacsGroupIsSparklesIdentifierModSeven() {
    let defaults = UserDefaults(suiteName: TestDefaults.name("UpdatesTests.group."))!
    XCTAssertEqual(AppcastFeed.updateGroup(defaults: defaults), 6, "before Sparkle picked one: the last group")
    defaults.set(NSNumber(value: UInt32(4_000_000_005)), forKey: "SUUpdateGroupIdentifier")
    XCTAssertEqual(AppcastFeed.updateGroup(defaults: defaults), Int(4_000_000_005 % 7))
  }

  // MARK: Nightly updates

  private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: TestDefaults.name("UpdatesTests.nightly."))! }

  func testNightlyIsOffForAFreshInstallAndKeepsAnInstallsStoredValue() {
    let defaults = freshDefaults()
    XCTAssertFalse(NightlyUpdates.isOn(defaults: defaults), "a fresh install: stable")
    XCTAssertEqual(defaults.object(forKey: NightlyUpdates.key) as? Bool, false, "stored")
    // An install that stored a value keeps it (earlier builds started fresh installs on nightly).
    let earlier = freshDefaults()
    earlier.set(true, forKey: NightlyUpdates.key)
    XCTAssertTrue(NightlyUpdates.isOn(defaults: earlier))
    XCTAssertFalse(NightlyUpdates.isChosen(defaults: earlier), "installs from before count as not chosen")
  }

  /// The server's channel moves a Mac nobody chose on, both ways, telling the updater; nil or an unknown channel moves
  /// nothing; once someone flips the switch in Settings, the server never moves it again, even to the same value.
  func testTheServersChannelMovesOnlyAMacNobodyChoseOn() {
    let defaults = freshDefaults()
    var told = 0
    let observer = NotificationCenter.default.addObserver(forName: NightlyUpdates.didChange, object: nil, queue: nil) { _ in told += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }
    XCTAssertTrue(NightlyUpdates.applyServerChannel("nightly", defaults: defaults))
    XCTAssertTrue(NightlyUpdates.isOn(defaults: defaults))
    XCTAssertFalse(NightlyUpdates.applyServerChannel("nightly", defaults: defaults), "already there")
    XCTAssertFalse(NightlyUpdates.applyServerChannel(nil, defaults: defaults))
    XCTAssertFalse(NightlyUpdates.applyServerChannel("weekly", defaults: defaults))
    XCTAssertTrue(NightlyUpdates.isOn(defaults: defaults))
    XCTAssertTrue(NightlyUpdates.applyServerChannel("stable", defaults: defaults))
    XCTAssertFalse(NightlyUpdates.isOn(defaults: defaults))
    XCTAssertEqual(told, 2)
    NightlyUpdates.set(false, defaults: defaults)
    XCTAssertTrue(NightlyUpdates.isChosen(defaults: defaults), "a flip that keeps the value is still a choice")
    XCTAssertFalse(NightlyUpdates.applyServerChannel("nightly", defaults: defaults))
    XCTAssertFalse(NightlyUpdates.isOn(defaults: defaults))
    NightlyUpdates.set(true, defaults: defaults)
    XCTAssertFalse(NightlyUpdates.applyServerChannel("stable", defaults: defaults))
    XCTAssertTrue(NightlyUpdates.isOn(defaults: defaults))
    XCTAssertEqual(told, 3)
  }

  func testTheFeedFollowsTheSwitchOnlyWithABetaFeed() {
    let defaults = freshDefaults()
    defaults.set(true, forKey: NightlyUpdates.key)
    let stableOnly: [String: Any] = ["SUFeedURL": "https://updates.example/appcast.xml", "DewBetaFeedURL": "$(DEW_UPDATE_BETA_FEED_URL)"]
    XCTAssertFalse(NightlyUpdates.isAvailable(info: stableOnly))
    XCTAssertNil(NightlyUpdates.feedURL(info: stableOnly, defaults: defaults))
    XCTAssertNil(NightlyUpdates.feedURL(info: ["SUFeedURL": "https://updates.example/appcast.xml", "DewBetaFeedURL": ""], defaults: defaults))
    let both: [String: Any] = ["SUFeedURL": "https://updates.example/stable/appcast.xml",
                               "DewBetaFeedURL": "https://updates.example/beta/appcast.xml"]
    XCTAssertTrue(NightlyUpdates.isAvailable(info: both))
    XCTAssertEqual(NightlyUpdates.feedURL(info: both, defaults: defaults), "https://updates.example/beta/appcast.xml")
    NightlyUpdates.set(false, defaults: defaults)
    XCTAssertNil(NightlyUpdates.feedURL(info: both, defaults: defaults))
  }

  /// A fix got early reads the beta feed while it's out on Nightly only and this build is lower, without touching the
  /// switch; then the feed is the person's own again. Following moves nothing; neither does a development build.
  func testAFixGotEarlyReadsNightlyUntilThisBuildHasIt() {
    let defaults = freshDefaults()
    NightlyUpdates.set(false, defaults: defaults)
    var info: [String: Any] = ["SUFeedURL": "https://updates.example/stable/appcast.xml",
                               "DewBetaFeedURL": "https://updates.example/beta/appcast.xml", "CFBundleVersion": "190"]
    var told = 0
    let observer = NotificationCenter.default.addObserver(forName: NightlyUpdates.didChange, object: nil, queue: nil) { _ in told += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }
    func feed() -> String? { NightlyUpdates.feedURL(info: info, defaults: defaults, appleSilicon: true) }

    let waiting = DewFix(token: "K7Q2M9XR4T", title: "Pages slow after sleep", state: .waiting)
    FixWatches.update(account: "a", fixes: [with(waiting, .early)], currentBuild: 190, defaults: defaults)
    XCTAssertNil(feed(), "not out yet: nothing to get")
    var out = waiting
    out.state = .nightly; out.build = 200; out.version = "0.0.160"; out.note = "Pages stay fast after waking from sleep"
    FixWatches.update(account: "a", fixes: [with(out, .follow)], currentBuild: 190, defaults: defaults)
    XCTAssertNil(feed(), "following waits for the usual updates")
    FixWatches.update(account: "a", fixes: [with(out, .early)], currentBuild: 190, defaults: defaults)
    XCTAssertEqual(feed(), "https://updates.example/beta/appcast.xml")
    XCTAssertEqual(told, 1, "the updater is told once")
    XCTAssertFalse(NightlyUpdates.isOn(defaults: defaults), "the switch is the person's")
    for local in ["0", nil] as [String?] {
      XCTAssertNil(NightlyUpdates.feedURL(info: info.merging(["CFBundleVersion": local as Any]) { $1 }, defaults: defaults, appleSilicon: true),
                   "a local build: none")
    }

    info["CFBundleVersion"] = "200"
    XCTAssertNil(feed(), "this build has it: back to stable")
    info["CFBundleVersion"] = "190"
    var stable = out
    stable.state = .stable
    FixWatches.update(account: "a", fixes: [with(stable, .early)], currentBuild: 190, defaults: defaults)
    XCTAssertNil(feed(), "stable has it: the usual feed brings it")
    FixWatches.update(account: "a", fixes: [with(out, .early)], currentBuild: 190, defaults: defaults)
    FixWatches.remove(account: "a", currentBuild: 190, defaults: defaults)
    XCTAssertNil(feed(), "signed out: the account's follows leave this Mac")
  }

  private func with(_ fix: DewFix, _ mode: DewFix.Mode) -> DewFix {
    var copy = fix
    copy.mode = mode
    return copy
  }

  /// Each chip reads its own feeds: an Intel Mac Intel's (when the build has them), an Apple silicon Mac (an Intel copy
  /// under Rosetta too) `SUFeedURL` and `DewBetaFeedURL`.
  func testTheFeedFollowsTheChip() {
    let nightly = freshDefaults(), stable = freshDefaults()
    nightly.set(true, forKey: NightlyUpdates.key)
    stable.set(false, forKey: NightlyUpdates.key)
    let arm = (stable: "https://updates.example/stable/appcast.xml", beta: "https://updates.example/beta/appcast.xml")
    let intel = (stable: "https://updates.example/x86_64/stable/appcast.xml", beta: "https://updates.example/x86_64/beta/appcast.xml")
    let all: [String: Any] = ["SUFeedURL": arm.stable, "DewBetaFeedURL": arm.beta,
                              UpdateFeeds.intelKey: intel.stable, UpdateFeeds.intelBetaKey: intel.beta]
    let intelStableOnly: [String: Any] = ["SUFeedURL": arm.stable, "DewBetaFeedURL": arm.beta, UpdateFeeds.intelKey: intel.stable,
                                          UpdateFeeds.intelBetaKey: "$(DEW_UPDATE_BETA_FEED_URL_X86_64)"]
    let noIntel: [String: Any] = ["SUFeedURL": arm.stable, "DewBetaFeedURL": arm.beta, UpdateFeeds.intelKey: ""]
    // (build, Apple silicon, nightly on) → the feed Sparkle reads (nil: SUFeedURL), and whether the switch shows.
    let rows: [(String, [String: Any], Bool, UserDefaults, String?, Bool)] = [
      ("Apple silicon, stable", all, true, stable, nil, true),
      ("Apple silicon, nightly", all, true, nightly, arm.beta, true),
      ("Intel, stable", all, false, stable, intel.stable, true),
      ("Intel, nightly", all, false, nightly, intel.beta, true),
      ("Intel, no Intel nightly: stable, no switch", intelStableOnly, false, nightly, intel.stable, false),
      ("Intel, a build without Intel feeds: as before", noIntel, false, nightly, arm.beta, true),
    ]
    for (name, info, appleSilicon, defaults, feed, available) in rows {
      XCTAssertEqual(NightlyUpdates.feedURL(info: info, defaults: defaults, appleSilicon: appleSilicon), feed, name)
      XCTAssertEqual(NightlyUpdates.isAvailable(info: info, appleSilicon: appleSilicon), available, name)
    }
  }

  /// A copy under Rosetta: a release of its own build is newer (Sparkle asks with the running build on the left); a
  /// floor of its own build still takes it; other orders are Sparkle's.
  func testATranslatedCopyMovesToItsOwnBuild() {
    func order(_ a: String, _ b: String) -> ComparisonResult {
      let standard: ComparisonResult = Int(a)! == Int(b)! ? .orderedSame : Int(a)! < Int(b)! ? .orderedAscending : .orderedDescending
      return UpdateFeeds.translatedOrder(a, b, host: "245", standard: standard)
    }
    XCTAssertEqual(order("245", "245"), .orderedAscending, "the same release is newer")
    XCTAssertEqual(order("245", "246"), .orderedAscending)
    XCTAssertEqual(order("245", "244"), .orderedDescending, "an older one is still older")
    XCTAssertNotEqual(order("245", "245"), .orderedDescending, "a floor of 245 takes it (floor ≤ build)")
    XCTAssertEqual(order("246", "246"), .orderedSame)
  }

  @MainActor
  func testDewUpdatesFrameworkLoadsLazily() throws {
    let factory = try XCTUnwrap(DewUpdatesLoader.loadFactory(), "DewUpdates.framework loads on demand")
    let driver = factory.makeUpdater()
    XCTAssertNil(driver.readyVersion)
  }
}
