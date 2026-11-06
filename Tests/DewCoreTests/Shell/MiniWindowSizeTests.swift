import CoreGraphics
import XCTest
@testable import DewCore

/// `MiniWindowSize.initial`: the size a new mini-window opens at.
final class MiniWindowSizeTests: XCTestCase {
  private let macBook = CGSize(width: 1512, height: 982)
  private let macBookVisible = CGSize(width: 1512, height: 875)
  private let external = CGSize(width: 2560, height: 1440)

  func testNothingKeptOpensAtTheDefault() {
    XCTAssertEqual(MiniWindowSize.initial(saved: nil, visible: macBookVisible, displays: [macBook]), Metrics.miniWindowDefault)
  }

  func testAKeptSizeIsUsed() {
    let saved = CGSize(width: 640, height: 520)
    XCTAssertEqual(MiniWindowSize.initial(saved: saved, visible: macBookVisible, displays: [macBook]), saved)
  }

  func testAScreenSizedKeptSizeOpensAtTheDefault() {
    // Saved while a mini-window was in full screen on this display.
    XCTAssertEqual(MiniWindowSize.initial(saved: macBook, visible: macBookVisible, displays: [macBook]),
                   Metrics.miniWindowDefault)
    XCTAssertEqual(MiniWindowSize.initial(saved: CGSize(width: 5000, height: 5000), visible: macBookVisible,
                                          displays: [macBook]), Metrics.miniWindowDefault)
  }

  func testAnotherDisplaysFullScreenSizeOpensAtTheDefault() {
    XCTAssertEqual(MiniWindowSize.initial(saved: external, visible: macBookVisible, displays: [macBook, external]),
                   Metrics.miniWindowDefault)
  }

  func testABigSizeFromABiggerDisplayFitsThisOne() {
    // Chosen on the external display (smaller than it), opened on the MacBook.
    let saved = CGSize(width: 1800, height: 900)
    XCTAssertEqual(MiniWindowSize.initial(saved: saved, visible: macBookVisible, displays: [macBook, external]),
                   CGSize(width: 1512, height: 875))
  }

  func testATallOrWideSizeUnderAWholeDisplayIsKept() {
    // As wide as the display but not as tall: the person could have dragged it there.
    let saved = CGSize(width: 1512, height: 700)
    XCTAssertEqual(MiniWindowSize.initial(saved: saved, visible: macBookVisible, displays: [macBook]), saved)
  }

  func testNeverUnderTheMinimum() {
    XCTAssertEqual(MiniWindowSize.initial(saved: CGSize(width: 100, height: 100), visible: macBookVisible, displays: [macBook]),
                   Metrics.miniWindowMin)
  }
}
