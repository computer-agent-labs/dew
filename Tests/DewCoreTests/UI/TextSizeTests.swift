import AppKit
@testable import DewCore
import XCTest

/// Text size's sizes (`DewType`): Default leaves every size as asked (half points too), other stops round to whole
/// points and never go under 11 (or under a size already smaller), and a tracked label follows a change.
@MainActor
final class TextSizeTests: XCTestCase {
  override func tearDown() {
    DewType.apply(.default)
    super.tearDown()
  }

  func testSizesAtEachStop() {
    // (stop, asked, expected)
    let table: [(TextSize, CGFloat, CGFloat)] = [
      (.default, 13, 13), (.default, 13.5, 13.5), (.default, 8.5, 8.5), (.default, 20, 20),
      (.largest, 13, 17), (.largest, 12, 16), (.largest, 20, 26),
      (.large, 13, 14), (.larger, 13, 15),
      (.smaller, 13, 12), (.smaller, 12, 11),
      (.smaller, 11, 11),  // 10.15 would be off the ladder
      (.smaller, 8.5, 8.5),  // a badge already under 11 keeps its size
    ]
    for (stop, asked, expected) in table {
      DewType.apply(stop)
      XCTAssertEqual(DewType.size(asked), expected, "\(asked) pt at \(stop)")
    }
  }

  func testATrackedLabelFollowsTheSize() {
    let label = NSTextField(labelWithString: "Text size")
    DewType.track(label, 13, weight: .semibold)
    XCTAssertEqual(label.font?.pointSize, 13)
    DewType.apply(.largest)
    XCTAssertEqual(label.font?.pointSize, 17)
    DewType.apply(.default)
    XCTAssertEqual(label.font?.pointSize, 13)
  }
}
