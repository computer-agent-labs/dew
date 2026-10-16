import CoreGraphics
import XCTest
@testable import DewCore

/// Section labels stay on the top edge of their part of the list (2026-10-16).
final class StickySectionHeaderTests: XCTestCase {
  /// Shared's label at 0, Main's at 34 + 3 pages + its drop area = 234 (34 pt labels).
  private let headers: [(index: Int, top: CGFloat)] = [(0, 0), (5, 234)]

  private func pin(_ offset: CGFloat) -> StickySectionHeader.Pin? {
    StickySectionHeader.pin(headers: headers, height: 34, offset: offset)
  }

  func testALabelInItsPlaceIsntPinned() {
    XCTAssertNil(pin(0), "at the top of the list")
    XCTAssertNil(pin(-20), "pulled past the top")
    XCTAssertNil(StickySectionHeader.pin(headers: [], height: 34, offset: 500), "no labels (no side pages, not dragging)")
    XCTAssertNil(StickySectionHeader.pin(headers: [(3, 600)], height: 34, offset: 100), "the first label still below")
  }

  func testAScrolledPastLabelStaysOnTheTopEdge() {
    XCTAssertEqual(pin(1), .init(index: 0, top: 0), "its row a point past the edge")
    XCTAssertEqual(pin(150), .init(index: 0, top: 0))
    XCTAssertEqual(pin(1000), .init(index: 5, top: 0), "deep in Main: Main's label")
  }

  func testTheNextLabelPushesItOut() {
    XCTAssertEqual(pin(200), .init(index: 0, top: 0), "Main's label 34 pt under the edge: touching")
    XCTAssertEqual(pin(210), .init(index: 0, top: -10), "10 pt pushed")
    XCTAssertEqual(pin(233), .init(index: 0, top: -33))
    XCTAssertNil(pin(234), "Main's label on the edge, in its place")
    XCTAssertEqual(pin(235), .init(index: 5, top: 0), "then Main's stays")
  }
}
