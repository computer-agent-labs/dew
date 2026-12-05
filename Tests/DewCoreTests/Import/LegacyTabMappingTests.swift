import XCTest
@testable import DewCore

final class LegacyTabMappingTests: XCTestCase {

  func testHistoryRestoreURLForms() {
    typealias Mapping = LegacyTabMapping
    XCTAssertEqual(Mapping.unwrapHistoryRestoreURL("https://example.com/"), .notWrapped)
    XCTAssertEqual(
      Mapping.unwrapHistoryRestoreURL("sigmaos-history://restore?urls=https%3A%2F%2Fa.example%2F&urls=https%3A%2F%2Fb.example%2F&current=0"),
      .unwrapped("https://a.example/")
    )
    XCTAssertEqual(Mapping.unwrapHistoryRestoreURL("sigmaos-history://restore?url=https%3A%2F%2Fc.example%2F"), .unwrapped("https://c.example/"))
    // Out-of-range index: fall back to the last URL of the stack.
    XCTAssertEqual(
      Mapping.unwrapHistoryRestoreURL("sigmaos-history://restore?urls=https%3A%2F%2Fa.example%2F&urls=https%3A%2F%2Fb.example%2F&current=7"),
      .unwrapped("https://b.example/")
    )
    XCTAssertEqual(Mapping.unwrapHistoryRestoreURL("SIGMAOS-HISTORY://restore"), .unresolvable)
    XCTAssertEqual(Mapping.unwrapHistoryRestoreURL("sigmaos-history://restore?urls=&current=0"), .unresolvable)
  }

  func testFreshNewPageAndListPrecedence() {
    XCTAssertTrue(LegacyTabMapping.isFreshNewPage(url: "sigma://newpage", hasReportData: false))
    XCTAssertTrue(LegacyTabMapping.isFreshNewPage(url: "sigma://newpage?x=1", hasReportData: false))
    XCTAssertFalse(LegacyTabMapping.isFreshNewPage(url: "sigma://newpage", hasReportData: true))
    XCTAssertFalse(LegacyTabMapping.isFreshNewPage(url: nil, hasReportData: false))
    XCTAssertFalse(LegacyTabMapping.isFreshNewPage(url: "https://dew.example/newpage", hasReportData: false))
    XCTAssertEqual(LegacyTabMapping.sigmaOSPage("SIGMA://newpage?id=1"), .newPage)
    XCTAssertEqual(LegacyTabMapping.sigmaOSPage("sigma://settings"), .unknown)
    XCTAssertEqual(LegacyTabMapping.sigmaOSPage("sigmaos://open"), .notSigmaOS, "SigmaOS's link scheme isn't a page")
    XCTAssertEqual(LegacyTabMapping.sigmaOSPage("sigmaos-history://restore?url=x"), .notSigmaOS)
    XCTAssertEqual(LegacyTabMapping.sigmaOSPage("https://example.com/sigma://newpage"), .notSigmaOS)

    XCTAssertEqual(LegacyTabMapping.list(isShared: true, displayInSideView: true), .shared)
    XCTAssertEqual(LegacyTabMapping.list(isShared: false, displayInSideView: true), .side)
    XCTAssertEqual(LegacyTabMapping.list(isShared: false, displayInSideView: false), .primary)
  }

  func testSelfParentAndMissingParentAreDetached() {
    let raws = [
      LegacyRawTab(pk: 1, id: legacyTestUUID(1), url: "https://a.example/", parentPK: 1),
      LegacyRawTab(pk: 2, id: legacyTestUUID(2), url: "https://b.example/", parentPK: 99),
      LegacyRawTab(pk: 3, id: legacyTestUUID(3), url: "https://c.example/", parentPK: 2),
    ]
    let output = LegacyTabMapping.map(raws)
    XCTAssertEqual(output.tabs.map(\.parentID), [nil, nil, legacyTestUUID(2)])
    XCTAssertEqual(output.detachedChildren, 2)
    XCTAssertEqual(output.reorderedChildren, 0)
  }

  func testLongChainIsFlattenedToRoot() {
    let raws = (1...5).map { index in
      LegacyRawTab(pk: Int64(index), id: legacyTestUUID(index), url: "https://\(index).example/", parentPK: index == 1 ? nil : Int64(index - 1))
    }
    let output = LegacyTabMapping.map(raws)
    XCTAssertEqual(output.tabs.map(\.parentID), [nil] + Array(repeating: legacyTestUUID(1), count: 4))
    XCTAssertEqual(output.flattenedChildren, 3)
    assertLegacyTabInvariants(LegacyWorkspace(id: legacyTestUUID(100), tabs: output.tabs))
  }
}
