import XCTest
@testable import DewCore

final class SigmaOSTabMappingTests: XCTestCase {

  func testHistoryRestoreURLForms() {
    typealias Mapping = SigmaOSTabMapping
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
    XCTAssertTrue(SigmaOSTabMapping.isFreshNewPage(url: "sigma://newpage", hasReportData: false))
    XCTAssertTrue(SigmaOSTabMapping.isFreshNewPage(url: "sigma://newpage?x=1", hasReportData: false))
    XCTAssertFalse(SigmaOSTabMapping.isFreshNewPage(url: "sigma://newpage", hasReportData: true))
    XCTAssertFalse(SigmaOSTabMapping.isFreshNewPage(url: nil, hasReportData: false))
    XCTAssertFalse(SigmaOSTabMapping.isFreshNewPage(url: "https://dew.example/newpage", hasReportData: false))
    XCTAssertEqual(SigmaOSTabMapping.sigmaOSPage("SIGMA://newpage?id=1"), .newPage)
    XCTAssertEqual(SigmaOSTabMapping.sigmaOSPage("sigma://settings"), .unknown)
    XCTAssertEqual(SigmaOSTabMapping.sigmaOSPage("sigmaos://open"), .notSigmaOS, "SigmaOS's link scheme isn't a page")
    XCTAssertEqual(SigmaOSTabMapping.sigmaOSPage("sigmaos-history://restore?url=x"), .notSigmaOS)
    XCTAssertEqual(SigmaOSTabMapping.sigmaOSPage("https://example.com/sigma://newpage"), .notSigmaOS)

    XCTAssertEqual(SigmaOSTabMapping.list(isShared: true, displayInSideView: true), .shared)
    XCTAssertEqual(SigmaOSTabMapping.list(isShared: false, displayInSideView: true), .side)
    XCTAssertEqual(SigmaOSTabMapping.list(isShared: false, displayInSideView: false), .primary)
  }

  func testSelfParentAndMissingParentAreDetached() {
    let raws = [
      SigmaOSRawTab(pk: 1, id: sigmaOSTestUUID(1), url: "https://a.example/", parentPK: 1),
      SigmaOSRawTab(pk: 2, id: sigmaOSTestUUID(2), url: "https://b.example/", parentPK: 99),
      SigmaOSRawTab(pk: 3, id: sigmaOSTestUUID(3), url: "https://c.example/", parentPK: 2),
    ]
    let output = SigmaOSTabMapping.map(raws)
    XCTAssertEqual(output.tabs.map(\.parentID), [nil, nil, sigmaOSTestUUID(2)])
    XCTAssertEqual(output.detachedChildren, 2)
    XCTAssertEqual(output.reorderedChildren, 0)
  }

  func testLongChainIsFlattenedToRoot() {
    let raws = (1...5).map { index in
      SigmaOSRawTab(pk: Int64(index), id: sigmaOSTestUUID(index), url: "https://\(index).example/", parentPK: index == 1 ? nil : Int64(index - 1))
    }
    let output = SigmaOSTabMapping.map(raws)
    XCTAssertEqual(output.tabs.map(\.parentID), [nil] + Array(repeating: sigmaOSTestUUID(1), count: 4))
    XCTAssertEqual(output.flattenedChildren, 3)
    assertSigmaOSTabInvariants(SigmaOSWorkspace(id: sigmaOSTestUUID(100), tabs: output.tabs))
  }
}
