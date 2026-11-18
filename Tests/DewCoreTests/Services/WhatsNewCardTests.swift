import XCTest
@testable import DewCore

/// What the update card holds (`WhatsNewHistory.card(afterUpdateFrom:…)`, `menuCard`).
final class WhatsNewCardTests: XCTestCase {
  private func release(_ build: Int, notes: Bool = true) -> WhatsNewHistory.Release {
    .init(build: build, version: "0.0.\(build)", notes: notes ? ["Change in \(build)"] : [])
  }

  func testAfterAnUpdateTheCardHoldsTheNewReleaseAndNamesWhereItCameFrom() {
    let history = WhatsNewHistory(releases: [release(96), release(95), release(94)])
    let card = history.card(afterUpdateFrom: 95, currentBuild: 96, currentVersion: "0.0.96")
    XCTAssertEqual(card.version, "0.0.96")
    XCTAssertEqual(card.releases.map(\.build), [96])
    XCTAssertEqual(card.earlier.map(\.build), [95, 94])
    XCTAssertEqual(card.fromVersion, "0.0.95")
    XCTAssertEqual(card.fixesAfter, 95)
    XCTAssertEqual(card.fixesThrough, 96)
    XCTAssertFalse(card.releasesNeedHeadings)
    XCTAssertEqual(card.alsoLabel, "Also in this update")
    XCTAssertEqual(card.earlierBoundary, "0.0.96")
  }

  func testARunningBuildWithoutNotesKeepsItsOwnTitleAndHeadsTheSkippedRelease() {
    let history = WhatsNewHistory(releases: [release(96, notes: false), release(95), release(94)])
    let card = history.card(afterUpdateFrom: 94, currentBuild: 96, currentVersion: "0.0.96")
    XCTAssertEqual(card.version, "0.0.96", "never an older version in the title")
    XCTAssertEqual(card.releases.map(\.build), [95])
    XCTAssertTrue(card.releasesNeedHeadings, "the skipped release isn't the title's version")
    XCTAssertEqual(card.alsoLabel, "Also since your last update")
    XCTAssertEqual(card.earlierBoundary, "0.0.95")
  }

  func testUpdatedFromNamesTheExactBuildEvenWhenItHadNoNotes() {
    let history = WhatsNewHistory(releases: [release(96), release(95, notes: false), release(94)])
    let card = history.card(afterUpdateFrom: 95, currentBuild: 96, currentVersion: "0.0.96")
    XCTAssertEqual(card.fromVersion, "0.0.95", "looked up by build in the whole history, not the noted releases")
    XCTAssertEqual(card.earlier.map(\.build), [94])
  }

  func testUpdatedFromIsLeftOutWhenTheBuildIsUnknown() {
    let history = WhatsNewHistory(releases: [release(96)])
    XCTAssertNil(history.card(afterUpdateFrom: 90, currentBuild: 96, currentVersion: "0.0.96").fromVersion)
  }

  func testAGapOfElevenReleasesIsAllOnTheCardAndEarlierIsCapped() {
    let history = WhatsNewHistory(releases: (70...96).map { release($0) })
    let card = history.card(afterUpdateFrom: 84, currentBuild: 96, currentVersion: "0.0.96")
    XCTAssertEqual(card.releases.map(\.build), Array((85...96).reversed()), "every newly shown release, uncapped")
    XCTAssertEqual(card.releases.map(\.build),
                   history.releases(after: 84, upTo: 96).map(\.build), "the builds the gate expects in the log")
    XCTAssertEqual(card.earlier.map(\.build), Array((75...84).reversed()), "ten older ones")
  }

  func testAFixesOnlyUpdateHasNoReleasesAndKeepsItsRange() {
    let history = WhatsNewHistory(releases: [release(96, notes: false), release(95, notes: false), release(94)])
    let card = history.card(afterUpdateFrom: 95, currentBuild: 96, currentVersion: "0.0.96")
    XCTAssertTrue(card.releases.isEmpty)
    XCTAssertEqual(card.fixesAfter, 95)
    XCTAssertEqual(card.fixesThrough, 96)
    XCTAssertEqual(card.earlierBoundary, "0.0.96")
    XCTAssertEqual(card.fromVersion, "0.0.95")
  }

  func testTheMenuShowsTheNewestNotedReleaseAndItsOwnFixes() {
    let history = WhatsNewHistory(releases: [release(96), release(95), release(94)])
    let card = history.menuCard(currentBuild: 96, currentVersion: "0.0.96")
    XCTAssertEqual(card?.releases.map(\.build), [96])
    XCTAssertEqual(card?.earlier.map(\.build), [95, 94])
    XCTAssertEqual(card?.fixesAfter, 95, "after the release before it, not the oldest of ten")
    XCTAssertEqual(card?.fixesThrough, 96)
    XCTAssertNil(card?.fromVersion)
    XCTAssertEqual(card?.alsoLabel, "Also in this update")
  }

  func testTheMenuWithOneNotedReleaseStillShowsItsFixes() {
    let card = WhatsNewHistory(releases: [release(96)]).menuCard(currentBuild: 96, currentVersion: "0.0.96")
    XCTAssertEqual(card?.fixesAfter, 95)
    XCTAssertEqual(card?.fixesThrough, 96)
    XCTAssertEqual(card?.earlier, [])
  }

  func testTheMenuWithANotesFreeRunningBuildTitlesTheRunningVersion() {
    let history = WhatsNewHistory(releases: [release(97, notes: false), release(96), release(95)])
    let card = history.menuCard(currentBuild: 97, currentVersion: "0.0.97")
    XCTAssertEqual(card?.version, "0.0.97")
    XCTAssertEqual(card?.releases.map(\.build), [96])
    XCTAssertEqual(card?.releasesNeedHeadings, true)
    XCTAssertEqual(card?.fixesThrough, 96, "fixes up to the selected release, not newer ones")
    XCTAssertEqual(card?.alsoLabel, "Also in this update", "from the menu: not since your last update")
  }

  func testTheMenuHasNoCardWithoutNotes() {
    XCTAssertNil(WhatsNewHistory(releases: [release(96, notes: false)]).menuCard(currentBuild: 96, currentVersion: "0.0.96"))
  }
}
