import CoreGraphics
import XCTest
@testable import DewCore

/// Section labels stay on the top edge of their part of the list.
final class StickySectionHeaderTests: XCTestCase {
  /// Shared's label at 0, Main's at 34 + 3 pages + its drop area = 234 (34 pt labels).
  private let headers: [(index: Int, top: CGFloat)] = [(0, 0), (5, 234)]

  private func sticky(_ offset: CGFloat) -> StickySectionHeader.StickyPlace? {
    StickySectionHeader.sticky(headers: headers, height: 34, offset: offset)
  }

  func testALabelInItsPlaceIsntPinned() {
    XCTAssertNil(sticky(0), "at the top of the list")
    XCTAssertNil(sticky(-20), "pulled past the top")
    XCTAssertNil(StickySectionHeader.sticky(headers: [], height: 34, offset: 500), "no labels (no side pages, not dragging)")
    XCTAssertNil(StickySectionHeader.sticky(headers: [(3, 600)], height: 34, offset: 100), "the first label still below")
  }

  func testAScrolledPastLabelStaysOnTheTopEdge() {
    XCTAssertEqual(sticky(1), .init(index: 0, top: 0), "its row a point past the edge")
    XCTAssertEqual(sticky(150), .init(index: 0, top: 0))
    XCTAssertEqual(sticky(1000), .init(index: 5, top: 0), "deep in Main: Main's label")
  }

  func testTheNextLabelPushesItOut() {
    XCTAssertEqual(sticky(200), .init(index: 0, top: 0), "Main's label 34 pt under the edge: touching")
    XCTAssertEqual(sticky(210), .init(index: 0, top: -10), "10 pt pushed")
    XCTAssertEqual(sticky(233), .init(index: 0, top: -33))
    XCTAssertNil(sticky(234), "Main's label on the edge, in its place")
    XCTAssertEqual(sticky(235), .init(index: 5, top: 0), "then Main's stays")
  }
}
